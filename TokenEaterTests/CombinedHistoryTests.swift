import Foundation
import Testing

@Suite("Combined Claude and Codex history")
struct CombinedHistoryTests {
    // MARK: - Tests

    @Test("Both providers merge by date, model, project and previous-period total")
    func aggregation() async throws {
        let day = Calendar.current.startOfDay(for: Date())
        let model = ModelKind.codex(model: "gpt-6-astra")
        let claude = Stub(buckets: [bucket(day, .opus5, 100)], previous: 20)
        let codex = Stub(buckets: [bucket(day, model, 200)], previous: 30, provider: .codex)
        let service = CombinedSessionHistoryService(claude: claude, codex: codex, isCodexEnabled: { true })
        let combined = try await service.loadHistory(range: .sevenDays)
        #expect(combined.count == 1)
        #expect(combined.first?.totalActive == 300)
        #expect(combined.first?.tokensByProject["/repo"] == 300)
        #expect(combined.first?.sessionsCount == 2)
        // Split rather than summed: History gates the current total by
        // provider mode, so the delta needs the same axis to compare on.
        #expect(try await service.loadPreviousPeriodActiveTokens(range: .sevenDays)
                == [.claude: 20, .codex: 30])
        #expect(HistoryStore.bucketsForChart(combined, filter: .family(model.family)).first?.totalActive == 200)
    }

    @Test("Codex is excluded from history when tracking is off")
    func codexGatedOnToggle() async throws {
        let day = Calendar.current.startOfDay(for: Date())
        let service = CombinedSessionHistoryService(
            claude: Stub(buckets: [bucket(day, .opus5, 100)], previous: 20),
            codex: Stub(buckets: [bucket(day, .codex(model: "gpt-6-astra"), 200)], previous: 30, provider: .codex),
            isCodexEnabled: { false }
        )
        let combined = try await service.loadHistory(range: .sevenDays)
        #expect(combined.first?.totalActive == 100)
        #expect(try await service.loadPreviousPeriodActiveTokens(range: .sevenDays) == [.claude: 20])
    }

    @Test("A failing Codex leg never takes Claude history down with it")
    func codexFailureIsolated() async throws {
        let day = Calendar.current.startOfDay(for: Date())
        let service = CombinedSessionHistoryService(
            claude: Stub(buckets: [bucket(day, .opus5, 100)], previous: 20),
            codex: Stub(provider: .codex, fails: true),
            isCodexEnabled: { true }
        )
        let combined = try await service.loadHistory(range: .sevenDays)
        #expect(combined.first?.totalActive == 100)
        #expect(try await service.loadPreviousPeriodActiveTokens(range: .sevenDays) == [.claude: 20])
    }

    @Test("The previous-period total follows the provider mode the buckets are gated to")
    @MainActor func previousPeriodFollowsProviderMode() async throws {
        let day = Calendar.current.startOfDay(for: Date())
        let service = CombinedSessionHistoryService(
            claude: Stub(buckets: [bucket(day, .opus5, 100)], previous: 20),
            codex: Stub(buckets: [bucket(day, .codex(model: "gpt-6-astra"), 200)],
                        previous: 30, provider: .codex),
            isCodexEnabled: { true }
        )
        let store = HistoryStore(service: service)
        store.reload()
        for _ in 0..<200 where !store.hasLoadedOnce {
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        #expect(store.summary.totalActive == 300)
        #expect(store.summary.previousPeriodActive == 50)

        // 30 rather than 50: the buckets are gated to Codex, so comparing them
        // against both providers' previous total reported a collapse in usage
        // that never happened.
        store.providerMode = .codex
        #expect(store.summary.totalActive == 200)
        #expect(store.summary.previousPeriodActive == 30)

        store.providerMode = .claude
        #expect(store.summary.totalActive == 100)
        #expect(store.summary.previousPeriodActive == 20)
    }

    @Test("Missing Claude history still shows Codex")
    func codexOnly() async throws {
        let service = CombinedSessionHistoryService(
            claude: Stub(), codex: Stub(buckets: [bucket(Date(), .codex(model: "future"), 200)]),
            isCodexEnabled: { true }
        )
        #expect(try await service.loadHistory(range: .sevenDays).first?.totalActive == 200)
    }

    @Test("Widget receives combined calendar-day totals without Claude authentication")
    @MainActor func widgetSnapshot() async throws {
        let day = Calendar.current.startOfDay(for: Date())
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: day))
        let service = CombinedSessionHistoryService(
            claude: Stub(buckets: [bucket(day, .opus5, 100)]),
            codex: Stub(buckets: [bucket(day, .codex(model: "future"), 200), bucket(yesterday, .codex(model: "future"), 50)]),
            isCodexEnabled: { true }
        )
        let shared = MockSharedFileService()
        var reloads = 0
        let store = HistoryWidgetStore(service: service, sharedFile: shared, reloadWidget: { reloads += 1 })
        await store.refresh()
        #expect(shared.lastWeekDailyTotals == [0, 0, 0, 0, 0, 50, 300])
        #expect(reloads == 1)
        await store.refresh()
        #expect(reloads == 1)
        #expect(shared.isConfigured == false)
    }

    @Test("Failed refresh preserves the widget's last successful totals")
    @MainActor func failedWidgetRefresh() async {
        let shared = MockSharedFileService()
        shared._lastWeekDailyTotals = [1, 2, 3, 4, 5, 6, 7]
        let store = HistoryWidgetStore(service: Stub(fails: true), sharedFile: shared, reloadWidget: {})
        await store.refresh()
        #expect(shared.lastWeekDailyTotals == [1, 2, 3, 4, 5, 6, 7])
    }

    @Test("Discovery includes archives, deduplicates sessions, and refreshes changed files")
    func discoveryAndCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("sessions/2026/09/08")
        let archives = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archives, withIntermediateDirectories: true)
        let live = sessions.appendingPathComponent("rollout.jsonl")
        let archive = archives.appendingPathComponent("rollout.jsonl")
        let timestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60))
        let lines = """
        {"timestamp":"\(timestamp)","type":"session_meta","payload":{"id":"s","cwd":"/repo"}}
        {"timestamp":"\(timestamp)","type":"turn_context","payload":{"model":"gpt-6-astra"}}
        {"timestamp":"\(timestamp)","type":"token_usage_record","payload":{"thread_id":"s","response_id":"r1","usage":{"input_tokens":100,"output_tokens":20}}}
        """
        try lines.write(to: live, atomically: true, encoding: .utf8)
        try lines.write(to: archive, atomically: true, encoding: .utf8)
        let service = SessionHistoryService(source: .codex, rootURL: root, cacheURL: root.appendingPathComponent("cache.json"))
        #expect(try await service.loadHistory(range: .sevenDays).reduce(0) { $0 + $1.totalActive } == 120)
        #expect(try await service.loadHistory(range: .sevenDays).reduce(0) { $0 + $1.totalActive } == 120)
        try FileManager.default.removeItem(at: archive)
        let extra = "\n" + """
        {"timestamp":"\(timestamp)","type":"token_usage_record","payload":{"thread_id":"s","response_id":"r2","usage":{"input_tokens":50,"output_tokens":10}}}
        """
        try (lines + extra).write(to: live, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: live.path)
        #expect(try await service.loadHistory(range: .sevenDays).reduce(0) { $0 + $1.totalActive } == 180)
    }

    @Test("A parent and its subagents count as separate sessions (#356)")
    func subagentRollouts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("sessions/2026/12/20")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let start = Date().addingTimeInterval(-60)
        func at(_ offset: TimeInterval) -> String { formatter.string(from: start.addingTimeInterval(offset)) }

        let parentID = "00000000-0000-7000-8000-000000000001"
        func parentMeta(_ offset: TimeInterval) -> String {
            """
            {"timestamp":"\(at(offset))","type":"session_meta","payload":{"id":"\(parentID)","cwd":"/tmp/demo","source":"cli"}}
            """
        }
        func subagentMetas(_ id: String) -> [String] {
            ["""
            {"timestamp":"\(at(0))","type":"session_meta","payload":{"id":"\(id)","cwd":"/tmp/demo","source":{"subagent":{"thread_spawn":{"parent_thread_id":"\(parentID)","depth":1}}}}}
            """, parentMeta(0.1)]
        }
        func write(_ id: String, metas: [String], output: Int) throws {
            let usage = #"{"input_tokens":0,"cached_input_tokens":0,"output_tokens":\#(output)}"#
            let lines = metas + ["""
            {"timestamp":"\(at(1))","type":"turn_context","payload":{"turn_id":"t1","cwd":"/tmp/demo","model":"gpt-demo"}}
            """, """
            {"timestamp":"\(at(2))","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":\(usage),"last_token_usage":\(usage)}}}
            """]
            try lines.joined(separator: "\n").write(
                to: sessions.appendingPathComponent("rollout-2026-12-20T10-00-00-\(id).jsonl"),
                atomically: true, encoding: .utf8
            )
        }
        let subagentA = "00000000-0000-7000-8000-00000000000a"
        let subagentB = "00000000-0000-7000-8000-00000000000b"
        try write(parentID, metas: [parentMeta(0)], output: 1000)
        try write(subagentA, metas: subagentMetas(subagentA), output: 2000)
        try write(subagentB, metas: subagentMetas(subagentB), output: 3000)

        let service = SessionHistoryService(source: .codex, rootURL: root, cacheURL: root.appendingPathComponent("cache.json"))
        let buckets = try await service.loadHistory(range: .sevenDays)
        #expect(buckets.reduce(0) { $0 + $1.sessionsCount } == 3)
        #expect(buckets.reduce(0) { $0 + $1.outputTokens } == 6000)
        #expect(buckets.reduce(0) { $0 + $1.totalActive } == 6000)
    }

    @Test("A Claude reply written on several lines counts once (#358)")
    func claudeReplyOnSeveralLines() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

        let timestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60))
        func line(_ id: String?, output: Int) -> String {
            let idField = id.map { #""id":"\#($0)","# } ?? ""
            return """
            {"type":"assistant","timestamp":"\(timestamp)","sessionId":"s","cwd":"/tmp/demo","message":{\(idField)"role":"assistant","model":"claude-opus-5-6","usage":{"input_tokens":0,"cache_creation_input_tokens":1000,"cache_read_input_tokens":10000,"output_tokens":\(output)}}}
            """
        }
        // One reply on three lines, a second reply, then two lines without an
        // id, which still count one by one.
        let lines = [
            line("msg_1", output: 500), line("msg_1", output: 500), line("msg_1", output: 500),
            line("msg_2", output: 20), line(nil, output: 3), line(nil, output: 3)
        ]
        try lines.joined(separator: "\n").write(
            to: project.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8
        )

        let service = SessionHistoryService(source: .claude, rootURL: root, cacheURL: root.appendingPathComponent("cache.json"))
        let buckets = try await service.loadHistory(range: .sevenDays)
        #expect(buckets.reduce(0) { $0 + $1.outputTokens } == 526)
        #expect(buckets.reduce(0) { $0 + $1.cacheCreateTokens } == 4000)
        #expect(buckets.reduce(0) { $0 + $1.cacheReadTokens } == 40000)
        #expect(buckets.reduce(0) { $0 + $1.totalActive } == 4526)
        #expect(buckets.reduce(0) { $0 + $1.sessionsCount } == 1)
    }

    @Test("Claude cache writes contribute to active tokens and are not cache hits")
    func claudeCacheWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let timestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60))
        let line = """
        {"timestamp":"\(timestamp)","type":"assistant","sessionId":"s","cwd":"/repo","message":{"model":"claude-opus-5","usage":{"input_tokens":100,"output_tokens":50,"cache_creation_input_tokens":200,"cache_read_input_tokens":650}}}
        """
        try line.write(to: root.appendingPathComponent("session.jsonl"), atomically: true, encoding: .utf8)
        let service = SessionHistoryService(rootURL: root, cacheURL: root.appendingPathComponent("cache.json"))
        let result = try await service.loadHistory(range: .sevenDays)
        let bucket = try #require(result.first)
        #expect(bucket.totalActive == 350)
        #expect(bucket.tokensByProject["/repo"] == 350)
        #expect(bucket.cachedTokens == 650)
        #expect(bucket.totalIncludingCache == 1000)
        #expect(bucket.totalActive + bucket.cachedTokens == bucket.totalIncludingCache)
        #expect(bucket.cacheHitRate == 0.65)
    }

    // MARK: - Claude accounts

    /// Two Claude config folders with one transcript each: the main
    /// account's 100 active tokens on /main-repo, Work's 40 on /work-repo.
    private struct TwoRoots {
        let base: URL
        let main: ClaudeHistoryRoot
        let work: ClaudeHistoryRoot
        func cleanup() { try? FileManager.default.removeItem(at: base) }
    }

    private func makeTwoRoots() throws -> TwoRoots {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("te-accounts-\(UUID().uuidString)")
        let timestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60))
        func root(_ name: String, account: AccountID, cwd: String, input: Int) throws -> ClaudeHistoryRoot {
            let projects = base.appendingPathComponent("\(name)/projects")
            let dir = projects.appendingPathComponent("-repo")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let session = "\(account.rawValue)-session"
            let line = """
            {"timestamp":"\(timestamp)","type":"assistant","sessionId":"\(session)","cwd":"\(cwd)","message":{"model":"claude-opus-5","usage":{"input_tokens":\(input),"output_tokens":0}}}
            """
            try line.write(to: dir.appendingPathComponent("\(session).jsonl"), atomically: true, encoding: .utf8)
            return ClaudeHistoryRoot(
                account: account,
                projectsURL: projects,
                cacheURL: base.appendingPathComponent("history-cache\(account.storageSuffix).json")
            )
        }
        return TwoRoots(
            base: base,
            main: try root(".claude", account: .main, cwd: "/main-repo", input: 100),
            work: try root(".claude-work", account: AccountID(rawValue: "acct-work"), cwd: "/work-repo", input: 40)
        )
    }

    private func total(_ service: SessionHistoryServiceProtocol) async throws -> Int {
        try await service.loadHistory(range: .sevenDays).reduce(0) { $0 + $1.totalActive }
    }

    @Test("History adds every tracked account up, and narrows to one on request")
    func accountsSumAndFilter() async throws {
        let roots = try makeTwoRoots()
        defer { roots.cleanup() }
        let both: @Sendable () -> [ClaudeHistoryRoot] = { [roots.main, roots.work] }
        let service = { (filter: AccountID?) in
            CombinedSessionHistoryService(claudeRoots: both, accountFilter: filter, isCodexEnabled: { false })
        }

        #expect(try await total(service(nil)) == 140)
        #expect(try await total(service(AccountID(rawValue: "acct-work"))) == 40)
        #expect(try await total(service(.main)) == 100)

        let projects = try await service(nil).loadHistory(range: .sevenDays).first?.tokensByProject
        #expect(projects?["/main-repo"] == 100)
        #expect(projects?["/work-repo"] == 40)
    }

    @Test("each account's folder keeps its own history cache")
    func accountsKeepTheirCaches() async throws {
        let roots = try makeTwoRoots()
        defer { roots.cleanup() }
        let service = CombinedSessionHistoryService(
            claudeRoots: { [roots.main, roots.work] },
            isCodexEnabled: { false }
        )
        _ = try await service.loadHistory(range: .sevenDays)

        let mainCache = try String(contentsOf: roots.main.cacheURL, encoding: .utf8)
        let workCache = try String(contentsOf: roots.work.cacheURL, encoding: .utf8)
        #expect(mainCache.contains("main-session.jsonl"))
        #expect(!mainCache.contains("acct-work-session"))
        #expect(workCache.contains("acct-work-session.jsonl"))
        #expect(!workCache.contains("main-session"))
    }

    @Test("an account's previous-period total adds into Claude's")
    func accountsPreviousTotals() async throws {
        let service = CombinedSessionHistoryService(
            claude: Stub(previous: 20),
            codex: Stub(previous: 30, provider: .codex),
            isCodexEnabled: { true }
        )
        #expect(try await service.loadPreviousPeriodActiveTokens(range: .sevenDays) == [.claude: 20, .codex: 30])
    }

    @Test("the main account's cache keeps its historical name, an added one gets its own")
    func cacheNames() {
        #expect(SessionHistoryService.cacheURL(for: .main).lastPathComponent == "history-cache.json")
        #expect(SessionHistoryService.cacheURL(for: AccountID(rawValue: "acct-x")).lastPathComponent
                == "history-cache.acct-x.json")
    }

    @Test("History reloads with the account the filter names")
    @MainActor func storeReloadsWithFilter() async throws {
        let day = Calendar.current.startOfDay(for: Date())
        var asked: [AccountID?] = []
        let store = HistoryStore(serviceFactory: { filter in
            asked.append(filter)
            let tokens = filter == nil ? 140 : 40
            return CombinedSessionHistoryService(
                claude: Stub(buckets: [self.bucket(day, .opus5, tokens)]),
                codex: Stub(),
                isCodexEnabled: { false }
            )
        })
        store.reload()
        for _ in 0..<200 where !store.hasLoadedOnce { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(store.summary.totalActive == 140)

        store.accountFilter = AccountID(rawValue: "acct-work")
        for _ in 0..<200 where store.summary.totalActive != 40 { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(store.summary.totalActive == 40)
        #expect(asked == [nil, AccountID(rawValue: "acct-work")])

        // Setting the same account again does not rebuild anything.
        store.accountFilter = AccountID(rawValue: "acct-work")
        #expect(asked.count == 2)
    }

    // MARK: - Helpers

    private func bucket(_ date: Date, _ model: ModelKind, _ tokens: Int) -> HistoryBucket {
        var bucket = HistoryBucket.merging(.empty, .empty, date: date)
        bucket.tokensByModel = [model: tokens]
        bucket.tokensByProject = ["/repo": tokens]
        bucket.inputTokens = tokens
        bucket.sessionsCount = 1
        return bucket
    }

    private struct Stub: SessionHistoryServiceProtocol {
        var buckets: [HistoryBucket] = []
        var previous: Int = 0
        var provider: MetricProvider = .claude
        var fails = false

        func loadHistory(range: HistoryRange) async throws -> [HistoryBucket] {
            if fails { throw CocoaError(.fileReadUnknown) }
            return buckets
        }

        func loadPreviousPeriodActiveTokens(range: HistoryRange) async throws -> [MetricProvider: Int] {
            if fails { throw CocoaError(.fileReadUnknown) }
            return [provider: previous]
        }
    }
}
