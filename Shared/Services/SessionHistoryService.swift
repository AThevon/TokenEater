import Foundation

/// JSONL aggregator backing the History view. Designed to scale to hundreds of
/// session files without freezing the UI:
/// - mtime filter -> only scan files that could possibly contain data in the
///   requested range
/// - per-file persisted cache keyed by path + mtime -> repeated opens after
///   the first cold scan re-use the previous result and only re-parse the
///   handful of files that changed since
/// - block-by-block streaming (`forEachLine`) + an `input_tokens` byte
///   pre-filter -> a transcript is never held whole in memory, and only the
///   assistant turns that actually carry token usage are JSON-parsed
/// - TaskGroup with concurrency cap -> uses cores without saturating
/// - cooperative cancellation via `Task.checkCancellation()`
final class SessionHistoryService: SessionHistoryServiceProtocol {

    /// Cache file path. Same dir as the shared usage file so it's easy
    /// to nuke during dev. Falls back to `NSHomeDirectory()` when the
    /// user domain isn't fully resolved (some CI / sandboxed envs).
    private static var cacheURL: URL { cacheURL(for: .main) }

    /// The cache of one Claude account's transcripts: `history-cache.json`
    /// for the main account, as it has always been, and
    /// `history-cache.acct-<uuid>.json` for an added one, so two folders
    /// never prune each other's entries. Paths and token counts only.
    static func cacheURL(for account: AccountID) -> URL {
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return support
            .appendingPathComponent("com.tokeneater.shared", isDirectory: true)
            .appendingPathComponent("history-cache\(account.storageSuffix).json")
    }

    /// Where the main Claude account keeps its transcripts: `<dir>/projects`
    /// of the config folder the user chose for it, `~/.claude/projects` when
    /// they never chose one (#294), then its extra History folders. Real
    /// home, not the sandbox container, via `getpwuid` (same trick as
    /// `SharedFileService`). Read on every load, so moving the main account
    /// or editing its History folders takes effect on the next History
    /// refresh without rebuilding anything.
    private static func mainProjectsURLs() -> [URL] {
        ClaudeAccountsStorage.mainHistoryURLs()
    }

    /// 4 files in parallel keeps the work tight without saturating the IO
    /// queue or starving the rest of the app of cores.
    private static let concurrencyCap = 4

    /// Whose transcripts a service reads, and how they are written.
    struct Source: Sendable, Equatable {
        let provider: ProviderID
        let format: TranscriptFormat

        static let claude = Source(provider: .claude, format: .claudeCode)
        static let codex = Source(provider: .codex, format: .codexRollout)
    }

    private let source: Source
    /// The directories to scan, evaluated at every load. Only the files under
    /// them are aggregated, so entries the persisted cache still holds for a
    /// previous root never leak into the totals.
    private let rootsProvider: @Sendable () -> [URL]
    private let persistedCacheURL: URL

    /// - Parameters:
    ///   - rootURL: a fixed root (tests, or a known folder): Claude's
    ///     `projects` folder, or the home of a Codex-format provider (its
    ///     `sessions` and `archived_sessions` are read). Without it, Claude
    ///     follows the main account's config folder; any other provider
    ///     reads the roots it is handed and nothing else.
    ///   - rootsProvider: roots computed at each load, for tests that move
    ///     the root between two loads. Wins over `rootURL`.
    init(
        source: Source = .claude,
        rootURL: URL? = nil,
        cacheURL: URL? = nil,
        rootsProvider: (@Sendable () -> [URL])? = nil
    ) {
        self.source = source
        switch source.format {
        case .claudeCode:
            if let rootsProvider {
                self.rootsProvider = rootsProvider
            } else if let rootURL {
                self.rootsProvider = { [rootURL] }
            } else {
                self.rootsProvider = { Self.mainProjectsURLs() }
            }
            persistedCacheURL = cacheURL ?? Self.cacheURL
        case .codexRollout:
            let roots = rootURL.map(TranscriptFormat.codexRoots(home:)) ?? []
            self.rootsProvider = rootsProvider ?? { roots }
            persistedCacheURL = cacheURL ?? Self.cacheURL(for: source.provider)
        }
    }

    /// One provider's leg, as its store describes it
    /// (`ProviderUsageStore.transcriptSource`): its folders, its format and
    /// its own cache file next to `shared.json`.
    convenience init(provider transcripts: ProviderTranscriptSource, cacheURL: URL? = nil) {
        let roots = transcripts.roots
        self.init(
            source: Source(provider: transcripts.provider, format: transcripts.format),
            cacheURL: cacheURL,
            rootsProvider: { roots }
        )
    }

    /// The History cache of a provider other than Claude: its descriptor's
    /// `historyCache` (`codex-history-cache.json` for Codex), next to
    /// `shared.json`.
    static func cacheURL(for provider: ProviderID) -> URL {
        let name = ProviderRegistry.descriptor(for: provider)?.storage.historyCache
            ?? ProviderStorageKeys.namespaced(provider).historyCache
        return cacheURL.deletingLastPathComponent().appendingPathComponent(name)
    }

    // MARK: - Public

    func loadHistory(range: HistoryRange) async throws -> [HistoryBucket] {
        try await loadAggregates(rangeStart: rangeStart(for: range), bucketing: range)
    }

    func loadPreviousPeriodActiveTokens(range: HistoryRange) async throws -> [MetricProvider: Int] {
        let now = Date()
        let currentStart = range == .sevenDays
            ? ChartDomainCalculator.domain(range: range, now: now).start
            : now.addingTimeInterval(-range.seconds)
        // Both windows must span the same duration or the delta reports a
        // decline that is only a difference in length. The 7-day domain starts
        // at midnight six days ago, so the current window runs 6.0 to 7.0 days
        // depending on the time of day; a flat -7d previous window made the
        // hero card read about -14% at 00:30 on perfectly steady usage.
        let previousStart = range == .sevenDays
            ? currentStart.addingTimeInterval(-now.timeIntervalSince(currentStart))
            : currentStart.addingTimeInterval(-range.seconds)
        let buckets = try await loadAggregates(
            rangeStart: previousStart,
            rangeEnd: currentStart,
            bucketing: range
        )
        return [source.provider: buckets.reduce(0) { $0 + $1.totalActive }]
    }

    // MARK: - Aggregation pipeline

    private func loadAggregates(
        rangeStart: Date,
        rangeEnd: Date = Date(),
        bucketing: HistoryRange
    ) async throws -> [HistoryBucket] {
        // 1. List candidate files via FileManager + mtime filter.
        let files = try candidateFiles(rangeStart: rangeStart)
        try Task.checkCancellation()

        // 2. Load existing cache off the main queue (small JSON, cheap).
        let cache = loadCache()
        let source = self.source

        // 3. Parse each candidate file in a TaskGroup, hitting the cache when
        //    mtime matches. We collect cache entries so we can persist them
        //    back at the end of the run.
        //    A load the History page follows (`HistoryParseProgress.current`)
        //    counts the files it has to parse, the cache misses, and ticks
        //    each one off as it lands: a big folder added for the first time
        //    shows how far it is instead of an empty page.
        let progress = HistoryParseProgress.current
        let misses: Set<String> = progress == nil ? [] : Set(files.lazy.filter { url in
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return mtime == nil || cache.entries[url.path]?.mtime != mtime
        }.map(\.path))
        progress?.expect(misses.count)
        let parse: @Sendable (URL) async throws -> HistoryFileCacheEntry? = { url in
            let entry = try await Self.parseOrReuse(url: url, cache: cache, source: source)
            if misses.contains(url.path) { progress?.advance() }
            return entry
        }

        var newEntries: [String: HistoryFileCacheEntry] = [:]
        try await withThrowingTaskGroup(of: HistoryFileCacheEntry?.self) { group in
            var inFlight = 0
            var iterator = files.makeIterator()

            // Prime the pump up to the concurrency cap.
            while inFlight < Self.concurrencyCap, let url = iterator.next() {
                group.addTask { try await parse(url) }
                inFlight += 1
            }

            while let result = try await group.next() {
                inFlight -= 1
                if let entry = result {
                    newEntries[entry.path] = entry
                }
                if let url = iterator.next() {
                    group.addTask { try await parse(url) }
                    inFlight += 1
                }
                try Task.checkCancellation()
            }
        }

        // 4. Merge new entries back into the cache and persist.
        //
        //    This used to be `cache.entries = newEntries`, which looked tidy
        //    and quietly evicted every file the current range could not see.
        //    The mtime filter in step 1 drops anything older than rangeStart,
        //    so a 7-day scan rewrote the cache with only the last week's
        //    files and a following 30-day scan re-parsed everything from
        //    scratch. Since `MonitoringInsightsStore` (current window plus
        //    previous window), `HistoryWidgetStore` and the History view all
        //    scan with different ranges, the cache spent its life being
        //    rebuilt and the expensive cold parse never stopped happening.
        //
        //    Re-read immediately before writing rather than reusing the copy
        //    taken in step 2: several scans run concurrently, and the shared
        //    file next door needs the same read-modify-write discipline for
        //    the same reason. Then merge, and prune only what has actually
        //    disappeared from disk, so the cache still cannot grow forever.
        var persisted = loadCache()
        persisted.entries.merge(newEntries) { _, fresh in fresh }
        persisted.entries = persisted.entries.filter {
            FileManager.default.fileExists(atPath: $0.key)
        }
        saveCache(persisted)

        // A scan frees its read buffers at once, but malloc keeps the large
        // ones dirty for tens of seconds before handing them back, which is
        // what Activity Monitor shows. Give them back now.
        malloc_zone_pressure_relief(nil, 0)

        // 5. Aggregate across files into the requested bucketing.
        return Self.aggregate(
            entries: deduplicatedEntries(Array(newEntries.values)),
            rangeStart: rangeStart,
            rangeEnd: rangeEnd,
            bucketing: bucketing
        )
    }

    // MARK: - File discovery

    private func candidateFiles(rangeStart: Date) throws -> [URL] {
        let fm = FileManager.default
        let roots = rootsProvider()
        // Several Claude folders (an account's own and the copies of another
        // machine's transcripts) can hold the same session twice: one copy
        // is kept, the most recently written.
        let deduplicates = source.format == .claudeCode && roots.count > 1
        var results: [URL] = []
        var keyed: [String: (root: Int, url: URL, mtime: Date)] = [:]

        for (rootIndex, root) in roots.enumerated() {
            // A missing folder (a share not mounted, a sync not set up yet)
            // reads as empty, every time, without an error.
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  let enumerator = fm.enumerator(
                    at: root,
                    includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                    options: [.skipsHiddenFiles]
                  ) else {
                continue
            }

            for case let url as URL in enumerator {
                guard url.pathExtension == "jsonl" else { continue }
                let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard attrs?.isRegularFile == true else { continue }
                // mtime filter: a file with mtime older than rangeStart cannot
                // possibly contain events relevant to the requested window. Skip.
                // Synced copies keep this working as long as the sync keeps
                // modification times (`rsync -a`, Syncthing).
                let mtime = attrs?.contentModificationDate
                if let mtime, mtime < rangeStart {
                    continue
                }
                guard deduplicates,
                      let key = Self.transcriptKey(of: url, depth: enumerator.level) else {
                    results.append(url)
                    continue
                }
                let candidate = (root: rootIndex, url: url, mtime: mtime ?? .distantPast)
                guard let existing = keyed[key] else {
                    keyed[key] = candidate
                    continue
                }
                if existing.root == rootIndex {
                    // Two files of one folder are two transcripts, whatever
                    // their names: only copies across folders are merged.
                    results.append(url)
                } else if candidate.mtime > existing.mtime {
                    keyed[key] = candidate
                }
            }
        }
        return results + keyed.values.map(\.url)
    }

    /// What names one transcript across History folders: its path below the
    /// project folder, `<session id>.jsonl` (or `<session id>/subagents/...`).
    /// The project folder is left out because it spells the machine's path
    /// (`-Users-me-repo` on a Mac, `-home-me-repo` on Linux). `depth` is the
    /// file's depth below the folder read, as the enumerator counts it.
    static func transcriptKey(of url: URL, depth: Int) -> String? {
        guard depth >= 1 else { return nil }
        let below = url.pathComponents.suffix(depth)
        let key = depth > 1 ? below.dropFirst() : below[...]
        return key.isEmpty ? nil : key.joined(separator: "/")
    }

    /// How many sessions a History folder holds and when the latest moved,
    /// for Settings. Only top-level transcripts count (`<project>/<id>.jsonl`,
    /// or `<id>.jsonl` straight inside the folder); subagent files and
    /// anything deeper are not opened. Reads names and dates, never contents.
    static func folderSummary(at root: URL) -> HistoryFolderSummary {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
              ) else {
            return .missing
        }
        var count = 0
        var latest: Date?
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isDirectoryKey])
            if values?.isDirectory == true {
                if enumerator.level >= 2 { enumerator.skipDescendants() }
                continue
            }
            guard url.pathExtension == "jsonl", values?.isRegularFile == true else { continue }
            count += 1
            if let mtime = values?.contentModificationDate, latest.map({ mtime > $0 }) ?? true {
                latest = mtime
            }
        }
        return .sessions(count: count, lastActivity: latest)
    }

    // MARK: - Per-file parsing

    private static func parseOrReuse(
        url: URL,
        cache: HistoryCache,
        source: Source
    ) async throws -> HistoryFileCacheEntry? {
        try Task.checkCancellation()

        let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        guard let mtime = attrs?.contentModificationDate else { return nil }

        // Cache hit: same mtime -> reuse without touching disk.
        if let cached = cache.entries[url.path], cached.mtime == mtime {
            return cached
        }

        if source.format == .codexRollout {
            guard let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return try CodexHistoryParser.parse(content, path: url.path, mtime: mtime)
        }

        // Cache miss: stream the file in blocks rather than reading it whole.
        // A Claude Code transcript can weigh tens of megabytes, four parse at
        // once, and a whole-file `String` per file is what pushed a cold
        // launch past 900 MB. Only lines carrying token usage are decoded.
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var bucketsByHour: [Date: HistoryBucket] = [:]
        var sessionIds: Set<String> = []
        var countedReplies: Set<String> = []

        // A read that fails partway (an I/O error, a cloud file not yet
        // downloaded) skips this transcript, as the whole-file read it
        // replaced did, rather than failing the History scan of every file.
        let read: Void? = try skippingUnreadable {
            try forEachLine(in: handle, containing: usageMarker) { data in
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { return }

                // Timestamp -> bucket date (start of hour).
                guard let tsString = obj["timestamp"] as? String,
                      let date = isoDate(tsString) else { return }
                let bucketDate = startOfHour(date)

                // Session id -> contributes to the distinct count.
                if let sessionId = obj["sessionId"] as? String {
                    sessionIds.insert(sessionId)
                }

                // Project path: prefer the per-event `cwd` field. The
                // directory-name decoding fallback is lossy for project paths
                // that contain hyphens (`/` -> `-` collapses `/a/b-c` and
                // `/a/b/c` to the same key).
                let projectPath: String
                if let cwd = obj["cwd"] as? String, !cwd.isEmpty {
                    projectPath = cwd
                } else {
                    projectPath = decodedProject(from: url)
                }

                // Pull message + usage payload.
                guard let message = obj["message"] as? [String: Any],
                      let usage = message["usage"] as? [String: Any] else { return }

                // Claude Code writes one line per content block, and each one
                // repeats the usage of the whole reply: count a reply once
                // (#358). A line without an id has nothing to match on.
                if let replyId = message["id"] as? String, !replyId.isEmpty,
                   !countedReplies.insert(replyId).inserted { return }

                let modelString = (message["model"] as? String) ?? ""
                let kind = ModelKind(rawModel: modelString)

                let input = (usage["input_tokens"] as? Int) ?? 0
                let output = (usage["output_tokens"] as? Int) ?? 0
                let cacheRead = (usage["cache_read_input_tokens"] as? Int) ?? 0
                let cacheCreate = (usage["cache_creation_input_tokens"] as? Int) ?? 0
                let active = input + cacheCreate + output

                var bucket = bucketsByHour[bucketDate] ?? HistoryBucket(
                    date: bucketDate,
                    tokensByModel: [:],
                    tokensByProject: [:],
                    sessionsCount: 0,
                    inputTokens: 0,
                    outputTokens: 0,
                    cacheReadTokens: 0,
                    cacheCreateTokens: 0
                )
                bucket.tokensByModel[kind, default: 0] += active
                bucket.tokensByProject[projectPath, default: 0] += active
                bucket.inputTokens += input
                bucket.outputTokens += output
                bucket.cacheReadTokens += cacheRead
                bucket.cacheCreateTokens += cacheCreate
                bucketsByHour[bucketDate] = bucket
            }
        }
        guard read != nil else { return nil }

        // Each file is a single session. The session-count contribution is 1
        // per *distinct* session id we observed. In practice that's always 1
        // for a JSONL file, but the format technically allows multiple ids
        // (resumes), so count properly.
        let sessions = max(1, sessionIds.count)
        var output = bucketsByHour
        // Distribute the file's session count across its earliest bucket so
        // the daily aggregator can sum without double-counting.
        if let earliest = output.keys.min() {
            output[earliest]?.sessionsCount = sessions
        }

        return HistoryFileCacheEntry(
            path: url.path,
            mtime: mtime,
            buckets: Array(output.values).sorted { $0.date < $1.date },
            sessionIds: Array(sessionIds)
        )
    }

    /// The bytes a JSONL line must hold to be worth decoding: lines without
    /// token usage (prompts, tool calls, system messages) are skipped unread.
    private static let usageMarker = Data("input_tokens".utf8)

    /// Runs one transcript's read, turning any failure but cancellation into
    /// nil, so one unreadable file is skipped instead of ending the scan.
    static func skippingUnreadable<T>(_ read: () throws -> T) throws -> T? {
        do {
            return try read()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    /// Size of each read. Bounds what one file holds in memory at a time,
    /// whatever its length.
    private static let readChunkSize = 1 << 20

    /// Calls `body` with each newline-terminated line of `handle` (the last
    /// one too when it has no newline) that contains `marker`, reading one
    /// block at a time. Lines are split on `\n` only: a JSONL record never
    /// holds a raw newline, while a Unicode line separator can sit inside one
    /// of its strings.
    static func forEachLine(
        in handle: FileHandle,
        containing marker: Data,
        _ body: (Data) throws -> Void
    ) throws {
        var pending = Data()
        // How much of `pending` is already known to hold no newline. A line
        // longer than one block is searched once, not again from its start
        // with each block it grows by: a line of tens of megabytes (a large
        // tool output, an image in base64) then cost quadratic time.
        var scanned = 0
        while true {
            try Task.checkCancellation()
            let chunk = try autoreleasepool { try handle.read(upToCount: readChunkSize) ?? Data() }
            if chunk.isEmpty { break }
            pending.append(chunk)
            var start = 0
            var searchFrom = scanned
            while let newline = newlineOffset(in: pending, from: searchFrom) {
                let line = pending.subdata(in: start..<newline)
                if line.range(of: marker) != nil { try body(line) }
                start = newline + 1
                searchFrom = start
            }
            // Only the unfinished line is carried over, and only copied when
            // something before it was consumed.
            if start > 0 { pending = pending.subdata(in: start..<pending.count) }
            scanned = pending.count
        }
        if !pending.isEmpty, pending.range(of: marker) != nil { try body(pending) }
    }

    /// The offset of the first `\n` in `data` at or after `offset`, found
    /// with `memchr` rather than a byte-by-byte collection walk. `data`
    /// starts at index 0, which `forEachLine` keeps true.
    private static func newlineOffset(in data: Data, from offset: Int) -> Int? {
        guard offset < data.count else { return nil }
        return data.withUnsafeBytes { raw -> Int? in
            guard let base = raw.baseAddress,
                  let hit = memchr(base + offset, 0x0A, raw.count - offset) else { return nil }
            return base.distance(to: UnsafeRawPointer(hit))
        }
    }

    // MARK: - Aggregation across files

    private static func aggregate(
        entries: [HistoryFileCacheEntry],
        rangeStart: Date,
        rangeEnd: Date,
        bucketing: HistoryRange
    ) -> [HistoryBucket] {
        var combined: [Date: HistoryBucket] = [:]

        for entry in entries {
            for hourly in entry.buckets {
                guard hourly.date >= rangeStart, hourly.date < rangeEnd else { continue }
                let key = bucketing.isHourly ? hourly.date : startOfDay(hourly.date)
                let existing = combined[key] ?? HistoryBucket(
                    date: key,
                    tokensByModel: [:],
                    tokensByProject: [:],
                    sessionsCount: 0,
                    inputTokens: 0,
                    outputTokens: 0,
                    cacheReadTokens: 0,
                    cacheCreateTokens: 0
                )
                combined[key] = HistoryBucket.merging(existing, hourly, date: key)
            }
        }

        return combined.values.sorted { $0.date < $1.date }
    }

    private func deduplicatedEntries(_ entries: [HistoryFileCacheEntry]) -> [HistoryFileCacheEntry] {
        guard source.format == .codexRollout else { return entries }
        var sessions: [String: HistoryFileCacheEntry] = [:]
        for entry in entries.sorted(by: { $0.mtime < $1.mtime }) {
            sessions[entry.sessionIds.first ?? entry.path] = entry
        }
        return Array(sessions.values)
    }

    // MARK: - Cache persistence

    private func loadCache() -> HistoryCache {
        guard let data = try? Data(contentsOf: persistedCacheURL),
              let cache = try? JSONDecoder().decode(HistoryCache.self, from: data),
              cache.isCurrentVersion
        else {
            return .empty
        }
        return cache
    }

    private func saveCache(_ cache: HistoryCache) {
        let url = persistedCacheURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Date helpers

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static func isoDate(_ s: String) -> Date? {
        isoFractional.date(from: s) ?? isoPlain.date(from: s)
    }

    private static func startOfHour(_ date: Date) -> Date {
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour], from: date)
        return Calendar.current.date(from: comps) ?? date
    }

    private static func startOfDay(_ date: Date) -> Date {
        Calendar.current.startOfDay(for: date)
    }

    private func rangeStart(for range: HistoryRange) -> Date {
        range == .sevenDays
            ? ChartDomainCalculator.domain(range: range).start
            : Date().addingTimeInterval(-range.seconds)
    }

    // MARK: - Project path decode

    /// Claude Code stores sessions under a directory whose name is the project
    /// path with `/` swapped for `-` (e.g. `/Users/foo/repo` becomes
    /// `-Users-foo-repo`). We re-form the path for display by reversing that
    /// substitution. Fallback to the raw directory name if anything fails.
    private static func decodedProject(from fileURL: URL) -> String {
        let dir = fileURL.deletingLastPathComponent().lastPathComponent
        guard dir.hasPrefix("-") else { return dir }
        let withSlashes = "/" + String(dir.dropFirst()).replacingOccurrences(of: "-", with: "/")
        return withSlashes
    }
}

// MARK: - Provider transcripts

/// How a provider's transcripts are written, which picks the parser. A new
/// provider whose tool keeps transcripts adds a case and its parser; one that
/// keeps none declares no format and adds no History leg.
enum TranscriptFormat: String, Sendable, Equatable {
    /// Claude Code's per-project JSONL transcripts (`JSONLParser`).
    case claudeCode
    /// Codex's rollout JSONL files (`CodexHistoryParser`).
    case codexRollout

    /// Where a Codex-format home keeps its rollouts.
    static func codexRoots(home: URL) -> [URL] {
        [home.appendingPathComponent("sessions"), home.appendingPathComponent("archived_sessions")]
    }
}

/// What History reads of one provider other than Claude: the folders its
/// store's source names, and their format.
struct ProviderTranscriptSource: Sendable, Equatable {
    let provider: ProviderID
    let roots: [URL]
    let format: TranscriptFormat
}

/// How far the History loads under way are through the transcripts they
/// have to parse. The History page binds one to its loads through the task
/// local `current`; `SessionHistoryService` adds its cache misses to
/// `total` and counts each one off as it is parsed. A load nobody follows
/// counts nothing. Thread safe: the parses run in parallel off the main actor.
final class HistoryParseProgress: @unchecked Sendable {
    struct Snapshot: Equatable, Sendable {
        let parsed: Int
        let total: Int

        /// 0 to 1, 0 while nothing is known.
        var fraction: Double { total > 0 ? min(1, Double(parsed) / Double(total)) : 0 }
    }

    @TaskLocal static var current: HistoryParseProgress?

    private let lock = NSLock()
    private var parsed = 0
    private var total = 0

    func expect(_ count: Int) {
        guard count > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        total += count
    }

    func advance() {
        lock.lock(); defer { lock.unlock() }
        parsed += 1
    }

    var snapshot: Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(parsed: parsed, total: total)
    }
}
