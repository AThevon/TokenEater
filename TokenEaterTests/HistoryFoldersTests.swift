import Testing
import Foundation
import Combine

/// Extra History folders: an account's History also reads the synced copy of
/// another machine's transcripts.
@Suite("History folders", .serialized)
@MainActor
struct HistoryFoldersTests {

    private static let suiteName = "HistoryFoldersTests"
    private let home = "/Users/tester"

    private func cleanDefaults() -> UserDefaults {
        let defaults = UserDefaults(suiteName: Self.suiteName)!
        defaults.removePersistentDomain(forName: Self.suiteName)
        return defaults
    }

    // MARK: - Fixtures

    private struct Folders {
        let base: URL
        func url(_ path: String) -> URL { base.appendingPathComponent(path, isDirectory: true) }
        var cache: URL { base.appendingPathComponent("history-cache.json") }
        func cleanup() { try? FileManager.default.removeItem(at: base) }
    }

    private func makeFolders() throws -> Folders {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("te-history-folders-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return Folders(base: base)
    }

    private static func line(session: String, cwd: String, input: Int, at date: Date = Date().addingTimeInterval(-60)) -> String {
        let timestamp = ISO8601DateFormatter().string(from: date)
        return """
        {"timestamp":"\(timestamp)","type":"assistant","sessionId":"\(session)","cwd":"\(cwd)","message":{"model":"claude-opus-5","usage":{"input_tokens":\(input),"output_tokens":0}}}
        """
    }

    /// Writes `<root>/<project>/<session>.jsonl` and returns its URL.
    @discardableResult
    private func transcript(
        in root: URL,
        project: String,
        session: String,
        cwd: String,
        input: Int,
        contents: String? = nil,
        modified: Date? = nil
    ) throws -> URL {
        let dir = root.appendingPathComponent(project, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(session).jsonl")
        try (contents ?? Self.line(session: session, cwd: cwd, input: input) + "\n")
            .write(to: file, atomically: true, encoding: .utf8)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        }
        return file
    }

    private func load(_ roots: [URL], cache: URL) async throws -> [HistoryBucket] {
        try await SessionHistoryService(cacheURL: cache, rootsProvider: { roots }).loadHistory(range: .sevenDays)
    }

    private func total(_ buckets: [HistoryBucket]) -> Int {
        buckets.reduce(0) { $0 + $1.totalActive }
    }

    // MARK: - Record

    @Test("a record with no extra folder encodes without the key, byte for byte as before")
    func encodingAbsentWhenEmpty() throws {
        let record = ClaudeAccountRecord(
            id: AccountID(rawValue: "acct-a"),
            configDir: "/Users/tester/.claude-a",
            service: "Claude Code-credentials-a",
            name: "Work",
            colorHex: "#6366F1",
            addedAt: Date(timeIntervalSince1970: 100)
        )
        // Sorted keys: a plain encoder's key order is not stable from one
        // call to the next, which would make the byte comparison flaky.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(record)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("extraHistoryDirs"))

        let decoded = try JSONDecoder().decode(ClaudeAccountRecord.self, from: data)
        #expect(decoded.extraHistoryDirs.isEmpty)
        #expect(try encoder.encode(decoded) == data)
    }

    @Test("extra folders round trip, and an unreadable value decodes as none")
    func encodingRoundTrip() throws {
        var record = ClaudeAccountRecord.defaultMain()
        record.extraHistoryDirs = ["/Volumes/sync/homie/projects", "/Users/tester/sync/box"]
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(ClaudeAccountRecord.self, from: data)
        #expect(decoded.extraHistoryDirs == record.extraHistoryDirs)
        #expect(decoded == record)

        let broken = Data(#"{"id":"main","extraHistoryDirs":"nope"}"#.utf8)
        #expect(try JSONDecoder().decode(ClaudeAccountRecord.self, from: broken).extraHistoryDirs.isEmpty)
    }

    @Test("History reads the account's own folder first, never twice, then each extra once")
    func historyURLsSkipOwnAndRepeats() {
        var record = ClaudeAccountRecord.defaultMain()
        record.extraHistoryDirs = [
            "/Volumes/sync/projects",
            "~/.claude/projects/",
            "/Volumes/sync/projects/",
            "/Users/tester/remote/projects",
        ]
        #expect(record.historyProjectsURLs(home: home).map(\.path) == [
            "/Users/tester/.claude/projects",
            "/Volumes/sync/projects",
            "/Users/tester/remote/projects",
        ])
    }

    // MARK: - Reading several folders

    @Test("an account's History adds its extra folder, counting a duplicated session once")
    func extraFolderAddsUpWithDuplicateOnce() async throws {
        let folders = try makeFolders()
        defer { folders.cleanup() }
        let own = folders.url("mac/.claude/projects")
        let remote = folders.url("sync/homie/projects")
        try transcript(in: own, project: "-Users-me-app", session: "s-mac", cwd: "/Users/me/app", input: 100)
        try transcript(in: remote, project: "-home-me-projects-foo", session: "s-linux", cwd: "/home/me/projects/foo", input: 40)
        // The same session in both folders, under each machine's project name.
        try transcript(in: own, project: "-Users-me-app", session: "s-shared", cwd: "/Users/me/app", input: 7)
        try transcript(in: remote, project: "-home-me-app", session: "s-shared", cwd: "/Users/me/app", input: 7)

        let buckets = try await load([own, remote], cache: folders.cache)
        #expect(total(buckets) == 147)
        #expect(buckets.reduce(0) { $0 + $1.sessionsCount } == 3)

        let ranked = HistoryStore.rankedProjects(in: buckets)
        let linux = try #require(ranked.first { $0.path == "/home/me/projects/foo" })
        #expect(linux.tokens == 40)
        #expect(linux.name == "foo")
    }

    @Test("of two copies of one session, the most recently written is the one read")
    func newestCopyWins() async throws {
        let folders = try makeFolders()
        defer { folders.cleanup() }
        let own = folders.url("own")
        let remote = folders.url("remote")
        try transcript(in: own, project: "-a", session: "s", cwd: "/a", input: 10, modified: Date().addingTimeInterval(-600))
        try transcript(in: remote, project: "-a", session: "s", cwd: "/a", input: 30, modified: Date().addingTimeInterval(-30))
        #expect(total(try await load([own, remote], cache: folders.cache)) == 30)
    }

    @Test("two transcripts of one folder are never merged, whatever their names")
    func sameFolderNeverMerged() async throws {
        let folders = try makeFolders()
        defer { folders.cleanup() }
        let own = folders.url("own")
        let remote = folders.url("remote")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try transcript(in: own, project: "-a", session: "s", cwd: "/a", input: 10)
        try transcript(in: own, project: "-b", session: "s", cwd: "/b", input: 20)
        #expect(total(try await load([own, remote], cache: folders.cache)) == 30)
    }

    @Test("a missing extra folder reads as empty, without an error")
    func missingFolderIsQuiet() async throws {
        let folders = try makeFolders()
        defer { folders.cleanup() }
        let own = folders.url("own")
        try transcript(in: own, project: "-a", session: "s", cwd: "/a", input: 25)
        let buckets = try await load([own, folders.url("not/mounted")], cache: folders.cache)
        #expect(total(buckets) == 25)
        #expect(SessionHistoryService.folderSummary(at: folders.url("not/mounted")) == .missing)
    }

    @Test("a transcript whose last line is still being synced keeps its complete lines")
    func truncatedLastLine() async throws {
        let folders = try makeFolders()
        defer { folders.cleanup() }
        let remote = folders.url("remote")
        let complete = Self.line(session: "s", cwd: "/home/me/foo", input: 12)
        let cut = String(Self.line(session: "s", cwd: "/home/me/foo", input: 99).dropLast(8))
        try transcript(in: remote, project: "-home-me-foo", session: "s", cwd: "", input: 0,
                       contents: complete + "\n" + cut)
        #expect(total(try await load([remote], cache: folders.cache)) == 12)
    }

    @Test("the History legs read every folder of each account")
    func combinedLegsReadExtras() async throws {
        let folders = try makeFolders()
        defer { folders.cleanup() }
        let own = folders.url("own")
        let remote = folders.url("remote")
        try transcript(in: own, project: "-a", session: "s1", cwd: "/a", input: 5)
        try transcript(in: remote, project: "-b", session: "s2", cwd: "/home/x/b", input: 6)
        let root = ClaudeHistoryRoot(account: .main, projectsURL: own, extraURLs: [remote], cacheURL: folders.cache)
        let service = CombinedSessionHistoryService(claudeRoots: { [root] }, isCodexEnabled: { false })
        #expect(total(try await service.loadHistory(range: .sevenDays)) == 11)
    }

    @Test("a folder's summary counts its sessions, not their subagents, and dates the latest")
    func folderSummary() throws {
        let folders = try makeFolders()
        defer { folders.cleanup() }
        let root = folders.url("remote")
        let latest = Date(timeIntervalSince1970: 1_800_000_000)
        try transcript(in: root, project: "-a", session: "s1", cwd: "/a", input: 1, modified: latest.addingTimeInterval(-100))
        try transcript(in: root, project: "-b", session: "s2", cwd: "/b", input: 1, modified: latest)
        try transcript(in: root.appendingPathComponent("-b/s2/subagents"), project: "", session: "agent-1",
                       cwd: "/b", input: 1, modified: latest.addingTimeInterval(100))
        #expect(SessionHistoryService.folderSummary(at: root) == .sessions(count: 2, lastActivity: latest))
        #expect(SessionHistoryService.folderSummary(at: folders.url("empty")) == .missing)
    }

    @Test("project names from any machine read as their folder name")
    func projectDisplayNames() {
        #expect(ProjectTotal.displayName(for: "/Users/me/projects/foo") == "foo")
        #expect(ProjectTotal.displayName(for: "/home/me/projects/foo") == "foo")
        #expect(ProjectTotal.displayName(for: "/home/me/projects/foo/") == "foo")
        #expect(ProjectTotal.displayName(for: #"C:\Users\me\foo"#) == "foo")
    }

    // MARK: - Store

    private func makeStore(defaults: UserDefaults, home: String? = nil) -> AccountsStore {
        let main = UsageStore(
            repository: MockUsageRepository(),
            tokenProvider: MockTokenProvider(),
            sharedFileService: MockSharedFileService(),
            notificationService: MockNotificationService(),
            sessionSamplesKey: "HistoryFoldersTests.main",
            reloadWidgets: {}
        )
        let home = home ?? self.home
        return AccountsStore(mainStore: main, defaults: defaults, home: home, notifications: MockNotificationService()) { record in
            let file = MockSharedFileService()
            let usage = UsageStore(
                repository: MockUsageRepository(),
                tokenProvider: MockTokenProvider(),
                sharedFileService: file,
                notificationService: MockNotificationService(),
                sessionSamplesKey: AccountsStore.sessionSamplesKey(for: record.id),
                reloadWidgets: {}
            )
            let history = ClaudeHistoryRoot(
                account: record.id,
                projectsURLs: record.historyProjectsURLs(home: home),
                cacheURL: URL(fileURLWithPath: "/tmp/HistoryFoldersTests-\(record.id.rawValue).json")
            )
            return AccountRuntime(store: usage, sharedFile: file, history: history)
        }
    }

    @Test("adding a folder refuses the account's own, a repeat and another account's")
    func addRefusals() {
        let defaults = cleanDefaults()
        let store = makeStore(defaults: defaults)
        let work = ClaudeAccountRecord(
            id: AccountID(rawValue: "acct-w"),
            configDir: "/Users/tester/.claude-work",
            service: "Claude Code-credentials-w",
            name: "Work",
            colorHex: "#6366F1"
        )
        #expect(store.add(work))

        #expect(store.addHistoryFolder("~/.claude/projects/", for: .main) == .ownFolder)
        #expect(store.addHistoryFolder("/Volumes/sync/homie/projects", for: .main) == .added("/Volumes/sync/homie/projects"))
        #expect(store.addHistoryFolder("/Volumes/sync/homie/projects/", for: .main) == .alreadyAdded)
        #expect(store.addHistoryFolder("/Users/tester/.claude-work/projects", for: .main) == .otherAccount("Work"))
        #expect(store.addHistoryFolder("/Volumes/sync/homie/projects", for: work.id) == .otherAccount(store.mainRecord.name))

        let reloaded = ClaudeAccountsStorage.load(from: defaults, home: home)
        #expect(reloaded[0].extraHistoryDirs == ["/Volumes/sync/homie/projects"])
        #expect(reloaded[1].extraHistoryDirs.isEmpty)
    }

    @Test("picking a synced config folder reads its projects folder")
    func configFolderPickResolvesToProjects() throws {
        let folders = try makeFolders()
        defer { folders.cleanup() }
        let synced = folders.url("sync/homie/.claude")
        try FileManager.default.createDirectory(at: synced.appendingPathComponent("projects"), withIntermediateDirectories: true)
        let defaults = cleanDefaults()
        let store = makeStore(defaults: defaults)
        let expected = ClaudeConfigDirResolver.normalize(synced.path, home: home) + "/projects"
        #expect(store.addHistoryFolder(synced.path, for: .main) == .added(expected))
    }

    @Test("an added account's insights follow its History folders, and removing one forgets it")
    func runtimeFollowsAndRemove() {
        let defaults = cleanDefaults()
        let store = makeStore(defaults: defaults)
        let id = AccountID(rawValue: "acct-r")
        #expect(store.add(ClaudeAccountRecord(
            id: id,
            configDir: "/Users/tester/.claude-r",
            service: "Claude Code-credentials-r",
            name: "Remote",
            colorHex: "#6366F1"
        )))
        final class Seen { var ids: [AccountID] = [] }
        let seen = Seen()
        let subscription = store.historyFoldersChanged.sink { seen.ids.append($0) }
        defer { subscription.cancel() }

        #expect(store.addHistoryFolder("/Volumes/box/projects", for: id) == .added("/Volumes/box/projects"))
        #expect(store.runtimes[id]?.history?.projectsURLs.map(\.path) == [
            "/Users/tester/.claude-r/projects",
            "/Volumes/box/projects",
        ])
        #expect(seen.ids == [id])

        // Editing the name never touches the folders.
        store.update(id) { $0.name = "Box" }
        #expect(store.record(for: id)?.extraHistoryDirs == ["/Volumes/box/projects"])

        store.removeHistoryFolder("/Volumes/box/projects/", for: id)
        #expect(store.record(for: id)?.extraHistoryDirs.isEmpty == true)
        #expect(store.runtimes[id]?.history?.projectsURLs.map(\.path) == ["/Users/tester/.claude-r/projects"])
        #expect(seen.ids == [id, id])
    }
}
