import Foundation

/// One leg of History for a provider other than Claude: whose it is, and the
/// service that reads it.
struct ProviderHistoryLeg {
    let provider: ProviderID
    let service: SessionHistoryServiceProtocol
}

/// The transcripts every provider's store points History at, published by
/// the app (`StatusBarController`, from `ProviderUsageStore.transcriptSource`)
/// so the History services, built where no store is at hand, read the same
/// folders the stores' sources name. Thread safe: History loads off the main
/// actor.
final class ProviderTranscriptSources: @unchecked Sendable {
    static let shared = ProviderTranscriptSources()

    private let lock = NSLock()
    private var sources: [ProviderTranscriptSource] = []

    var current: [ProviderTranscriptSource] {
        lock.lock(); defer { lock.unlock() }
        return sources
    }

    func update(_ sources: [ProviderTranscriptSource]) {
        lock.lock(); defer { lock.unlock() }
        self.sources = sources
    }
}

/// Claude history, every tracked account's, plus the history of every other
/// provider the user tracks whose tool keeps transcripts (Codex today).
///
/// Three rules the legs do not share. The Claude legs are one per tracked
/// account, paused ones included since their transcripts are local, and are
/// read again at every load, so adding, removing or moving an account reaches
/// the next reload without rebuilding anything; `accountFilter` narrows them
/// to one account. The other providers' legs follow their tracking switch
/// and their store's transcript folders, read at load time rather than at
/// construction, for the same reason; a provider with no transcripts adds
/// none. And a failing leg never takes the others with it: local log parsing
/// can fail on a malformed file, and a user who does not even use Codex, or
/// one account's unreadable folder, should not cost the rest of the History
/// screen.
final class CombinedSessionHistoryService: SessionHistoryServiceProtocol {
    private let claudeLegs: @Sendable () -> [SessionHistoryServiceProtocol]
    private let providerLegs: @Sendable () -> [ProviderHistoryLeg]

    /// Whether the user tracks a provider: its descriptor's switch, read
    /// straight from the defaults (`codexEnabled` for Codex).
    static func isTracked(_ provider: ProviderID) -> Bool {
        guard let key = ProviderRegistry.descriptor(for: provider)?.storage.enabled else { return false }
        return UserDefaults.standard.object(forKey: key) as? Bool ?? false
    }

    static let codexEnabledDefault: @Sendable () -> Bool = { isTracked(.codex) }

    /// One leg per tracked provider whose store published transcript folders,
    /// in registry order.
    static let registeredProviderLegs: @Sendable () -> [ProviderHistoryLeg] = {
        ProviderTranscriptSources.shared.current
            .filter { $0.provider != .claude && isTracked($0.provider) && !$0.roots.isEmpty }
            .map { ProviderHistoryLeg(provider: $0.provider, service: SessionHistoryService(provider: $0)) }
    }

    /// - Parameters:
    ///   - claudeRoots: the Claude folders to read, evaluated at every load.
    ///     Every tracked account by default.
    ///   - accountFilter: one account's folder only, or nil for all of them.
    ///   - providerLegs: the other providers' legs, evaluated at every load.
    init(
        claudeRoots: @escaping @Sendable () -> [ClaudeHistoryRoot] = { CombinedSessionHistoryService.trackedClaudeRoots() },
        accountFilter: AccountID? = nil,
        providerLegs: @escaping @Sendable () -> [ProviderHistoryLeg] = CombinedSessionHistoryService.registeredProviderLegs
    ) {
        self.claudeLegs = {
            claudeRoots()
                .filter { accountFilter == nil || $0.account == accountFilter }
                .map { root in
                    let urls = root.projectsURLs
                    return SessionHistoryService(cacheURL: root.cacheURL, rootsProvider: { urls })
                }
        }
        self.providerLegs = providerLegs
    }

    /// The Claude folders given, and one fixed Codex leg read while
    /// `isCodexEnabled` says so, for tests and callers that hold one.
    convenience init(
        claudeRoots: @escaping @Sendable () -> [ClaudeHistoryRoot] = { CombinedSessionHistoryService.trackedClaudeRoots() },
        accountFilter: AccountID? = nil,
        codex: SessionHistoryServiceProtocol? = nil,
        isCodexEnabled: @escaping @Sendable () -> Bool
    ) {
        self.init(
            claudeRoots: claudeRoots,
            accountFilter: accountFilter,
            providerLegs: Self.fixedCodexLeg(codex, isCodexEnabled)
        )
    }

    /// One fixed Claude leg, for tests and callers that already hold one.
    init(
        claude: SessionHistoryServiceProtocol,
        codex: SessionHistoryServiceProtocol? = nil,
        isCodexEnabled: @escaping @Sendable () -> Bool = CombinedSessionHistoryService.codexEnabledDefault
    ) {
        self.claudeLegs = { [claude] }
        self.providerLegs = Self.fixedCodexLeg(codex, isCodexEnabled)
    }

    /// One fixed Claude leg and the other providers' legs as given.
    init(claude: SessionHistoryServiceProtocol, providerLegs: @escaping @Sendable () -> [ProviderHistoryLeg]) {
        self.claudeLegs = { [claude] }
        self.providerLegs = providerLegs
    }

    private static func fixedCodexLeg(
        _ codex: SessionHistoryServiceProtocol?,
        _ isEnabled: @escaping @Sendable () -> Bool
    ) -> @Sendable () -> [ProviderHistoryLeg] {
        let leg = codex.map { ProviderHistoryLeg(provider: .codex, service: $0) }
        return { isEnabled() ? (leg.map { [$0] } ?? []) : [] }
    }

    /// Every tracked Claude account's folders, the main one first: its
    /// `<dir>/projects` (`~/.claude/projects` unless moved, #294) and its
    /// extra History folders with `history-cache.json`, then each added
    /// account's, paused or not, with `history-cache.acct-<uuid>.json`. Read
    /// from the stored account list, so it costs one small decode per load,
    /// needs no store, and an added or removed History folder reaches the
    /// next load.
    static func trackedClaudeRoots() -> [ClaudeHistoryRoot] {
        let home = ClaudeConfigDirResolver.realHome()
        return ClaudeAccountsStorage.load(from: .standard, home: home).map {
            ClaudeHistoryRoot(record: $0, home: home)
        }
    }

    func loadHistory(range: HistoryRange) async throws -> [HistoryBucket] {
        let legs = claudeLegs()
        let others = providerLegs()
        async let claudeBuckets = Self.claude(legs) { try await $0.loadHistory(range: range) }
        var providerBuckets: [HistoryBucket] = []
        for leg in others {
            providerBuckets += try await Self.optional { try await leg.service.loadHistory(range: range) } ?? []
        }
        let buckets = try await claudeBuckets.flatMap { $0 } + providerBuckets
        try Task.checkCancellation()
        return Dictionary(buckets.map { ($0.date, $0) }, uniquingKeysWith: {
            HistoryBucket.merging($0, $1, date: $0.date)
        }).values.sorted { $0.date < $1.date }
    }

    func loadPreviousPeriodActiveTokens(range: HistoryRange) async throws -> [MetricProvider: Int] {
        let legs = claudeLegs()
        let others = providerLegs()
        async let claudeTotals = Self.claude(legs) { try await $0.loadPreviousPeriodActiveTokens(range: range) }
        var providerTotals: [MetricProvider: Int] = [:]
        for leg in others {
            let totals = try await Self.optional {
                try await leg.service.loadPreviousPeriodActiveTokens(range: range)
            } ?? [:]
            providerTotals.merge(totals) { $0 + $1 }
        }
        return try await claudeTotals.reduce(providerTotals) { $0.merging($1) { $0 + $1 } }
    }

    /// Runs the Claude legs one after the other: each one already parses its
    /// files in parallel, and stacking N accounts' worth of that on every
    /// reload is the idle-CPU trap of #255. A single leg fails as it always
    /// has; with several, a failing one is left out unless they all fail.
    /// Cancellation always propagates.
    private static func claude<T>(
        _ legs: [SessionHistoryServiceProtocol],
        _ work: (SessionHistoryServiceProtocol) async throws -> T
    ) async throws -> [T] {
        var results: [T] = []
        var firstError: Error?
        for leg in legs {
            do {
                results.append(try await work(leg))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                firstError = firstError ?? error
            }
        }
        if results.isEmpty, let firstError { throw firstError }
        return results
    }

    /// Runs one other provider's leg, swallowing its failure. Only
    /// cancellation propagates, so an aborted reload still aborts.
    private static func optional<T>(_ work: () async throws -> T) async throws -> T? {
        do { return try await work() }
        catch is CancellationError { throw CancellationError() }
        catch { return nil }
    }
}
