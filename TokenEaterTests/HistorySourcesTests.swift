import Testing
import Foundation

/// The History page's sources: the folders it suggests, when it offers to
/// add one, which account gets it, and the progress of a big first read.
@Suite("History sources")
struct HistorySourcesTests {

    // MARK: - Fixtures

    /// A throwaway home directory.
    private struct Home {
        let path: String
        var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

        /// Writes `<home>/<folder>/projects/<project>/<session>.jsonl`.
        @discardableResult
        func transcript(_ folder: String, project: String, session: String = "s1", modified: Date? = nil) throws -> URL {
            let dir = url.appendingPathComponent("\(folder)/projects/\(project)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("\(session).jsonl")
            let timestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60))
            let line = """
            {"timestamp":"\(timestamp)","type":"assistant","sessionId":"\(session)","cwd":"/home/me/repo","message":{"model":"claude-opus-5","usage":{"input_tokens":10,"output_tokens":0}}}
            """
            try (line + "\n").write(to: file, atomically: true, encoding: .utf8)
            if let modified {
                try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
            }
            return file
        }

        func folder(_ relative: String) throws {
            try FileManager.default.createDirectory(
                at: url.appendingPathComponent(relative, isDirectory: true),
                withIntermediateDirectories: true
            )
        }

        func projects(_ folder: String) -> String {
            ClaudeConfigDirResolver.normalize(path + "/" + folder + "/projects", home: path)
        }

        func cleanup() { try? FileManager.default.removeItem(atPath: path) }
    }

    private func makeHome() throws -> Home {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("te-history-sources-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return Home(path: ClaudeConfigDirResolver.normalize(url.path, home: url.path))
    }

    private func mainRecordDefault() -> ClaudeAccountRecord { ClaudeAccountRecord.defaultMain() }

    private func added(_ dir: String, extras: [String] = []) -> ClaudeAccountRecord {
        ClaudeAccountRecord(
            id: AccountID(rawValue: "acct-\(UUID().uuidString.lowercased())"),
            configDir: dir,
            name: "Work",
            colorHex: "#6366F1",
            extraHistoryDirs: extras
        )
    }

    private func suggestion(_ path: String, sessions: Int = 3) -> HistoryFolderSuggestion {
        HistoryFolderSuggestion(path: path, sessions: sessions, lastActivity: nil)
    }

    // MARK: - Another machine's project folders

    @Test("a project folder from another machine's home reads as from elsewhere")
    func foreignProjectFolders() {
        let home = "/Users/tester"
        #expect(HistorySources.isFromAnotherMachine(projectFolder: "-home-tester-repo", home: home))
        #expect(HistorySources.isFromAnotherMachine(projectFolder: "-Users-someone-repo", home: home))
        #expect(HistorySources.isFromAnotherMachine(projectFolder: "-Users-testerx-repo", home: home))
        #expect(HistorySources.isFromAnotherMachine(projectFolder: "-root-repo", home: home))
        #expect(HistorySources.isFromAnotherMachine(projectFolder: "C--Users-tester-repo", home: home))
    }

    @Test("this Mac's own projects, and projects outside any home, prove nothing")
    func localProjectFolders() {
        let home = "/Users/tester"
        #expect(!HistorySources.isFromAnotherMachine(projectFolder: "-Users-tester-repo", home: home))
        #expect(!HistorySources.isFromAnotherMachine(projectFolder: "-Users-tester", home: home))
        #expect(!HistorySources.isFromAnotherMachine(projectFolder: "-Volumes-dev-repo", home: home))
        #expect(!HistorySources.isFromAnotherMachine(projectFolder: "-private-tmp-x", home: home))
        // Claude Code turns the dot of a home like `/Users/john.doe` into `-`.
        #expect(!HistorySources.isFromAnotherMachine(projectFolder: "-Users-john-doe-repo", home: "/Users/john.doe"))
    }

    // MARK: - Suggestions

    @Test("a synced copy of another machine's transcripts is suggested, counted and dated")
    func syncedCopySuggested() throws {
        let home = try makeHome()
        defer { home.cleanup() }
        let latest = Date(timeIntervalSince1970: 1_800_000_000)
        try home.transcript(".claude-homie", project: "-home-me-repo", session: "a", modified: latest.addingTimeInterval(-60))
        try home.transcript(".claude-homie", project: "-home-me-repo", session: "b", modified: latest)
        try home.transcript(".claude-homie", project: "-home-me-other", session: "c", modified: latest.addingTimeInterval(-120))
        // A subagent's transcript is not a session.
        let subagents = home.url.appendingPathComponent(".claude-homie/projects/-home-me-repo/b/subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        try "{}\n".write(to: subagents.appendingPathComponent("agent.jsonl"), atomically: true, encoding: .utf8)

        let found = ClaudeConfigDirScanner.historyFolderSuggestions(home: home.path, records: [mainRecordDefault()])
        #expect(found == [HistoryFolderSuggestion(path: home.projects(".claude-homie"), sessions: 3, lastActivity: latest)])
    }

    @Test("a tracked account's folder, an empty one and one without transcripts are not suggested")
    func notSuggested() throws {
        let home = try makeHome()
        defer { home.cleanup() }
        try home.transcript(".claude-work", project: "-home-me-repo")
        try home.folder(".claude-empty/projects")
        try home.folder(".claude-bare")
        try home.folder(".claude-notes/projects/-home-me-repo")
        try "notes".write(
            to: home.url.appendingPathComponent(".claude-notes/projects/-home-me-repo/notes.txt"),
            atomically: true, encoding: .utf8
        )
        let records = [mainRecordDefault(), added(home.path + "/.claude-work")]
        #expect(ClaudeConfigDirScanner.historyFolderSuggestions(home: home.path, records: records).isEmpty)
    }

    @Test("a folder already read as a History folder is not suggested again")
    func alreadyReadNotSuggested() throws {
        let home = try makeHome()
        defer { home.cleanup() }
        try home.transcript(".claude-homie", project: "-home-me-repo")
        var record = mainRecordDefault()
        record.extraHistoryDirs = [home.projects(".claude-homie")]
        #expect(ClaudeConfigDirScanner.historyFolderSuggestions(home: home.path, records: [record]).isEmpty)
        // Read by another account counts too.
        let other = added(home.path + "/.claude-work", extras: [home.projects(".claude-homie")])
        #expect(ClaudeConfigDirScanner.historyFolderSuggestions(home: home.path, records: [mainRecordDefault(), other]).isEmpty)
    }

    @Test("an untracked folder of this Mac's own Claude Code is not taken for a synced copy")
    func localFolderNotSuggested() throws {
        let home = try makeHome()
        defer { home.cleanup() }
        try home.transcript(".claude-perso", project: HistorySources.projectFolderName(for: home.path) + "-repo")
        try home.transcript(".claude-perso", project: "-Volumes-dev-repo", session: "s2")
        // `~/.claude` itself is the main account's place, never a suggestion.
        try home.transcript(".claude", project: "-home-me-repo")
        #expect(ClaudeConfigDirScanner.historyFolderSuggestions(home: home.path, records: [mainRecordDefault()]).isEmpty)
    }

    @Test("several suggestions come the latest first")
    func suggestionsOrder() throws {
        let home = try makeHome()
        defer { home.cleanup() }
        try home.transcript(".claude-old", project: "-home-me-a", modified: Date(timeIntervalSince1970: 1_000))
        try home.transcript(".claude-new", project: "-home-me-b", modified: Date(timeIntervalSince1970: 2_000))
        let found = ClaudeConfigDirScanner.historyFolderSuggestions(home: home.path, records: [mainRecordDefault()])
        #expect(found.map(\.path) == [home.projects(".claude-new"), home.projects(".claude-old")])
    }

    // MARK: - The page's offer

    @Test("the first suggestion not waved away is offered")
    func nudgeSuggestion() {
        let first = suggestion("/h/.claude-a/projects")
        let second = suggestion("/h/.claude-b/projects")
        let nudge = HistorySources.nudge(
            showsClaude: true, hasLoaded: true, sessions: 40, range: .sevenDays,
            suggestions: [first, second], dismissed: [first.path], fewSessionsDismissed: false
        )
        #expect(nudge == .suggestion(second))
    }

    @Test("a few sessions over a long range nudge, unless waved away or on 24 hours")
    func nudgeFewSessions() {
        func nudge(sessions: Int, range: HistoryRange = .sevenDays, dismissed: Bool = false) -> HistorySources.Nudge? {
            HistorySources.nudge(
                showsClaude: true, hasLoaded: true, sessions: sessions, range: range,
                suggestions: [], dismissed: [], fewSessionsDismissed: dismissed
            )
        }
        #expect(nudge(sessions: 2) == .fewSessions)
        #expect(nudge(sessions: 2, range: .thirtyDays) == .fewSessions)
        #expect(nudge(sessions: HistorySources.fewSessionsThreshold) == nil)
        #expect(nudge(sessions: 2, range: .twentyFourHours) == nil)
        #expect(nudge(sessions: 2, dismissed: true) == nil)
    }

    @Test("no offer on an empty page, before a load lands, or without Claude on screen")
    func nudgeSilent() {
        let found = [suggestion("/h/.claude-a/projects")]
        #expect(HistorySources.nudge(showsClaude: true, hasLoaded: true, sessions: 0, range: .sevenDays,
                                     suggestions: found, dismissed: [], fewSessionsDismissed: false) == nil)
        #expect(HistorySources.nudge(showsClaude: true, hasLoaded: false, sessions: 5, range: .sevenDays,
                                     suggestions: found, dismissed: [], fewSessionsDismissed: false) == nil)
        #expect(HistorySources.nudge(showsClaude: false, hasLoaded: true, sessions: 1, range: .sevenDays,
                                     suggestions: found, dismissed: [], fewSessionsDismissed: false) == nil)
    }

    @Test("the sheet opens on the account the page reads, and lets the user pick when it adds several up")
    func sheetTarget() {
        let work = AccountID(rawValue: "acct-work")
        let single = HistorySources.sheetTarget(accountFilter: nil, accounts: [.main])
        #expect(single.account == .main && !single.picks)
        let focused = HistorySources.sheetTarget(accountFilter: work, accounts: [.main, work])
        #expect(focused.account == work && !focused.picks)
        let all = HistorySources.sheetTarget(accountFilter: nil, accounts: [.main, work])
        #expect(all.account == .main && all.picks)
        // A filter naming a removed account falls back to the main one.
        let removed = HistorySources.sheetTarget(accountFilter: work, accounts: [.main])
        #expect(removed.account == .main && !removed.picks)
    }

    @Test("the toolbar counts the extra folders of the accounts on screen")
    func extraFolderCount() {
        var mainRecord = mainRecordDefault()
        mainRecord.extraHistoryDirs = ["/Volumes/box/projects"]
        let work = added("/Users/tester/.claude-work", extras: ["/a/projects", "/b/projects"])
        let records = [mainRecord, work]
        #expect(HistorySources.extraFolderCount(records: records, accountFilter: nil, home: "/Users/tester") == 3)
        #expect(HistorySources.extraFolderCount(records: records, accountFilter: work.id, home: "/Users/tester") == 2)
        #expect(HistorySources.extraFolderCount(records: [mainRecordDefault()], accountFilter: nil, home: "/Users/tester") == 0)
    }

    @Test("waved-away suggestions are kept one per line, without repeats")
    func dismissedPaths() {
        var raw = ""
        raw = HistorySources.dismissing("/b", in: raw)
        raw = HistorySources.dismissing("/a", in: raw)
        raw = HistorySources.dismissing("/b", in: raw)
        #expect(raw == "/a\n/b")
        #expect(HistorySources.dismissedPaths(from: raw) == ["/a", "/b"])
        #expect(HistorySources.dismissedPaths(from: "").isEmpty)
    }

    // MARK: - Progress of a big first read

    @Test("a followed load counts the transcripts it parses, and a warm one counts none")
    func parseProgress() async throws {
        let home = try makeHome()
        defer { home.cleanup() }
        for index in 0..<5 {
            try home.transcript(".claude-homie", project: "-home-me-repo", session: "s\(index)")
        }
        let cache = home.url.appendingPathComponent("history-cache.json")
        let root = URL(fileURLWithPath: home.projects(".claude-homie"), isDirectory: true)
        let service = SessionHistoryService(cacheURL: cache, rootsProvider: { [root] })

        let cold = HistoryParseProgress()
        _ = try await HistoryParseProgress.$current.withValue(cold) {
            try await service.loadHistory(range: .sevenDays)
        }
        #expect(cold.snapshot == HistoryParseProgress.Snapshot(parsed: 5, total: 5))
        #expect(cold.snapshot.fraction == 1)

        let warm = HistoryParseProgress()
        _ = try await HistoryParseProgress.$current.withValue(warm) {
            try await service.loadHistory(range: .sevenDays)
        }
        #expect(warm.snapshot == HistoryParseProgress.Snapshot(parsed: 0, total: 0))
        #expect(warm.snapshot.fraction == 0)
    }

    @Test("only a load with many transcripts to parse shows its progress")
    func progressThreshold() {
        let threshold = HistoryStore.progressThreshold
        #expect(!HistoryStore.showsProgress(.init(parsed: 0, total: threshold - 1)))
        #expect(HistoryStore.showsProgress(.init(parsed: 0, total: threshold)))
    }
}
