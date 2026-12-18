import Foundation

/// A custom source as a `UsageSource`: one JSON file a script of the user's
/// keeps up to date (`~/.tokeneater/sources/<slug>.json`, see
/// `docs/custom-sources.md`), read by `CustomSourceDecoder`.
///
/// There is no login and no network: "fetching" reads the file, which takes
/// microseconds, so the store's refresh tick and the folder watcher
/// (`CustomSourceFolderWatcher`, owned by `CustomSourcesStore`) are all the
/// polling there is. What would be a failed call elsewhere is a
/// `UsageSourceProblem` here, in words that say which field to fix: a missing
/// file, a malformed one, or the `error` the script wrote. The file is never
/// written by the app.
///
/// The numbers are dated by the file's `updatedAt` (`UsageReading.measuredAt`)
/// and go late after `CustomSourceDocument.staleAfter`, so a script that
/// stopped running shows greyed, dated numbers rather than frozen ones that
/// look live.
final class LocalFileUsageSource: UsageSource, @unchecked Sendable {

    // MARK: - Properties

    let fileURL: URL
    private let id: ProviderID
    private let initialDescriptor: ProviderDescriptor
    private let paths: CustomSourcePaths
    private let sharedFile: ProviderSharedFileServiceProtocol

    // MARK: - Initializers

    init(
        record: CustomSourceRecord,
        paths: CustomSourcePaths = CustomSourcePaths(),
        sharedFile: ProviderSharedFileServiceProtocol? = nil,
        descriptor: ProviderDescriptor? = nil
    ) {
        let descriptor = descriptor ?? .customSource(record)
        self.id = record.id
        self.initialDescriptor = descriptor
        self.paths = paths
        self.fileURL = paths.file(for: record.slug)
        self.sharedFile = sharedFile ?? ProviderSharedFileService(fileName: descriptor.storage.sharedFile)
    }

    // MARK: - UsageSource

    /// The registered descriptor, so a rename reaches the store at once;
    /// the one it was built with until it is registered.
    var descriptor: ProviderDescriptor {
        ProviderRegistry.descriptor(for: id) ?? initialDescriptor
    }

    /// Always "signed in": a file has no login. What can go wrong with it is
    /// said by `fetch` instead, so no screen ever asks to sign in.
    func authState() -> ProviderAuthState {
        .signedIn(accountID: nil, planType: nil, expiresAt: nil)
    }

    func currentCredential() -> UsageCredential? {
        UsageCredential(identity: "file:" + fileURL.path, expiresAt: nil, material: fileURL.path)
    }

    func invalidateCredentials() {}

    func credentialsChanged() -> Bool { false }

    /// None: the custom sources' folder has its own watcher.
    var watchedPaths: [URL] { [] }

    var readsLocally: Bool { true }

    func fetch(with credential: UsageCredential, proxy: ProxyConfig?) async throws -> UsageReading {
        switch CustomSourceDecoder.read(contentsOf: fileURL) {
        case .invalid(let issues):
            throw fail(Self.problem(for: issues, file: paths.display(fileURL)))
        case .valid(let document):
            if let error = document.error {
                throw fail(String(format: CustomSourceText.localized("customSource.problem.script", "Its script says: %@"), error))
            }
            let memory = CustomSourceCadence.update(sharedFile.windowMemory, with: document.windows)
            sharedFile.updateWindowMemory(memory)
            let reading = Self.reading(from: document, durations: memory.durations)
            sharedFile.update(reading: ProviderCachedReading(
                payload: reading.payload,
                plan: reading.plan,
                fetchDate: Date(),
                measuredAt: reading.measuredAt,
                staleAfter: reading.staleAfter
            ))
            return reading
        }
    }

    func testConnection(proxy: ProxyConfig?) async -> ConnectionTestResult {
        switch CustomSourceDecoder.read(contentsOf: fileURL) {
        case .invalid(let issues):
            return ConnectionTestResult(success: false, message: Self.problem(for: issues, file: paths.display(fileURL)))
        case .valid(let document):
            if let error = document.error {
                return ConnectionTestResult(
                    success: false,
                    message: String(format: CustomSourceText.localized("customSource.problem.script", "Its script says: %@"), error)
                )
            }
            return ConnectionTestResult(
                success: true,
                message: String(format: String(localized: "customSource.check.result"), Self.summary(of: document))
            )
        }
    }

    var usageEndpoint: String { paths.display(fileURL) }

    func cachedReading() -> CachedUsageReading? {
        guard let cached = sharedFile.cachedReading else { return nil }
        return CachedUsageReading(
            reading: UsageReading(
                payload: cached.payload,
                plan: cached.plan,
                measuredAt: cached.measuredAt,
                staleAfter: cached.staleAfter
            ),
            fetchDate: cached.fetchDate
        )
    }

    func invalidateCache() {
        sharedFile.invalidateCache()
    }

    func setCacheEnabled(_ enabled: Bool) {
        sharedFile.updateEnabled(enabled)
    }

    func setCachePacingMargin(_ margin: Double) {
        sharedFile.updatePacingMargin(margin)
    }

    func clearCache() {
        sharedFile.clear()
    }

    var transcriptRoots: [URL] { [] }

    // MARK: - Pieces

    static func reading(from document: CustomSourceDocument, durations: [String: TimeInterval] = [:]) -> UsageReading {
        UsageReading(
            payload: CustomSourceDecoder.payload(from: document, durations: durations),
            plan: document.plan,
            raw: document,
            measuredAt: document.updatedAt,
            staleAfter: document.staleAfter
        )
    }

    /// The first issue, in a sentence that names the file when it is the
    /// file itself that is missing.
    static func problem(for issues: [CustomSourceIssue], file: String) -> String {
        guard let first = issues.first else { return String(localized: "customSource.issue.unreadable") }
        if first == .missing {
            return String(format: CustomSourceText.localized("customSource.problem.missing", "Waiting for its file at %@."), file)
        }
        return String(format: CustomSourceText.localized("customSource.problem.invalid", "Its file needs a fix. %@"), first.message)
    }

    /// "2 limits and a balance": what the file gives, for the check button
    /// and the guided screen.
    static func summary(of document: CustomSourceDocument) -> String {
        let count = document.windows.count
        let limits = count == 1
            ? String(localized: "customSource.summary.oneLimit")
            : String(format: String(localized: "customSource.summary.limits"), count)
        if document.balance != nil {
            return count == 0
                ? String(localized: "customSource.summary.balanceOnly")
                : String(format: String(localized: "customSource.summary.withBalance"), limits)
        }
        return limits
    }

    private func fail(_ message: String) -> UsageSourceProblem {
        sharedFile.updateProblem(message)
        return UsageSourceProblem(message)
    }
}
