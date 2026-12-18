import Foundation
import Testing

// MARK: - agy usage --json

@Suite("Antigravity usage report")
struct AntigravityUsageReportTests {

    private func payload(_ json: String) throws -> ProviderPayload {
        guard case .usage(let payload) = AntigravityUsageReport.outcome(of: Data(json.utf8)) else {
            Issue.record("expected usage")
            throw CancellationError()
        }
        return payload
    }

    private func date(_ text: String) -> Date? { GeminiDecoding.date(text) }

    @Test("snake_case: Gemini's limits are the account's session and week, Claude and GPT's a pool of their own")
    func snakeReport() throws {
        let payload = try payload(GeminiFixtures.agySnakeJSON)
        #expect(payload.windows.map(\.id) == ["weekly", "session", "model:claude-gpt/weekly", "model:claude-gpt/session"])
        let week = try #require(payload.windows.first { $0.id == "weekly" })
        #expect(abs(week.usedPercent - 14) < 0.001)
        #expect(week.cadence == .weekly)
        #expect(week.title == nil)
        #expect(week.resetsAt == date("2026-12-24T18:40:27Z"))
        let session = try #require(payload.windows.first { $0.id == "session" })
        #expect(session.pct == 5)
        #expect(session.duration == 5 * 3600)
        let pool = try #require(payload.windows.first { $0.id == "model:claude-gpt/session" })
        #expect(pool.title == "Claude/GPT")
        #expect(pool.modelID == "claude-gpt")
        #expect(pool.usedPercent == 0)
        #expect(pool.isIdle, "a whole window ahead slides its reset")
        #expect(!payload.limitReached)
        #expect(payload.planLabel == nil, "the report names no plan")
    }

    @Test("camelCase with no window field: the length comes from the bucket's id; a versioned model keeps its own name")
    func camelReport() throws {
        let payload = try payload(GeminiFixtures.agyCamelJSON)
        #expect(payload.windows.map(\.id) == ["session", "weekly", "model:gemini-4-argon/weekly"])
        #expect(payload.windows[0].pct == 60)
        #expect(payload.windows[0].resetsAt == date("2026-12-18T15:00:00.250Z"))
        #expect(payload.windows[2].title == "Gemini 4 Argon")
        #expect(payload.windows[2].pct == 47)
    }

    @Test("groups at the root, the share as a oneof or wrapped, a reset as epoch seconds")
    func oneofReport() throws {
        let payload = try payload(GeminiFixtures.agyOneofJSON)
        #expect(payload.windows.map(\.id) == ["session", "weekly"])
        #expect(payload.windows[0].pct == 80)
        #expect(payload.windows[1].pct == 10)
        #expect(payload.windows[1].resetsAt == Date(timeIntervalSince1970: 1_798_106_400))
    }

    @Test("a disabled limit, an unknown share, an unnamed length and an empty family draw nothing, never 0%")
    func disabledBuckets() throws {
        let payload = try payload(GeminiFixtures.agyDisabledJSON)
        #expect(payload.windows.map(\.id) == ["session"])
        #expect(payload.windows[0].pct == 50)
    }

    @Test("a spent Gemini session blocks the account")
    func exhausted() throws {
        let payload = try payload(GeminiFixtures.agyExhaustedJSON)
        #expect(payload.limitReached)
        #expect(payload.windows.first?.pct == 100)
    }

    @Test("an error status is a failure, a sign-in one when its words say so; its words are never kept")
    func errorStatus() {
        #expect(AntigravityUsageReport.outcome(of: Data(GeminiFixtures.agySignedOutJSON.utf8)) == .failed(.signedOut))
        #expect(AntigravityUsageReport.outcome(of: Data(GeminiFixtures.agyErrorJSON.utf8)) == .failed(.unsuccessful(status: "ERROR")))
        #expect(AntigravityUsageReport.outcome(of: Data("not json".utf8)) == .failed(.unreadable))
        let otherCommand = #"{"status":"SUCCESS","command":{"name":"models","data":{"groups":[]}}}"#
        #expect(AntigravityUsageReport.outcome(of: Data(otherCommand.utf8)) == .failed(.unreadable))
    }

    @Test("a failed run is sorted by what it printed")
    func classifyRuns() {
        func classify(_ stderr: String, code: Int32 = 1) -> AntigravityFailure {
            AntigravityFailure.classify(exitCode: code, stdout: Data(), stderr: Data(stderr.utf8))
        }
        #expect(classify("Select login method:\n> Google") == .signedOut)
        #expect(classify("usage is unavailable with Gemini API key authentication") == .apiKey)
        #expect(classify("Error: unknown command \"usage\" for \"agy\"") == .outdated)
        #expect(classify("eligibility check failed: unsupported country") == .ineligible)
        #expect(classify("dial tcp: lookup example: no such host") == .network)
        #expect(classify("panic: something", code: 2) == .exited(code: 2))
        #expect(AntigravityFailure.signedOut.isLoginProblem)
        #expect(!AntigravityFailure.network.isLoginProblem)
    }
}

// MARK: - Code Assist

@Suite("Code Assist payloads")
struct CodeAssistPayloadTests {

    @Test("one daily window per model, the tightest bucket winning, an unknown share left out")
    func quota() throws {
        let response: CodeAssistQuotaResponse = GeminiFixtures.decode(GeminiFixtures.quotaJSON)
        let payload = response.payload(plan: "Standard")
        #expect(payload.windows.map(\.id) == ["model:gemini-2.5-pro/daily", "model:gemini-2.5-flash/daily"])
        let pro = payload.windows[0]
        #expect(pro.pct == 40)
        #expect(pro.cadence == .daily)
        #expect(pro.title == "Gemini 2.5 Pro")
        #expect(pro.modelID == "gemini-2.5-pro")
        #expect(pro.resetsAt == GeminiDecoding.date("2026-12-19T00:00:00Z"))
        #expect(payload.windows[1].isIdle)
        #expect(payload.planLabel == "Standard")
        #expect(payload.accountWideWindows.isEmpty, "Code Assist meters models, not the account")
    }

    @Test("loadCodeAssist: the plan in a word, the project as a string or an object, a refused client")
    func load() {
        let standard: CodeAssistLoadResponse = GeminiFixtures.decode(GeminiFixtures.loadStandardJSON)
        #expect(standard.planLabel == "Standard")
        #expect(standard.cloudaicompanionProject == "acme-gemini-prod")
        #expect(!standard.refusesThisClient)

        let enterprise: CodeAssistLoadResponse = GeminiFixtures.decode(GeminiFixtures.loadProjectObjectJSON)
        #expect(enterprise.planLabel == "Enterprise")
        #expect(enterprise.cloudaicompanionProject == "acme-enterprise")

        let personal: CodeAssistLoadResponse = GeminiFixtures.decode(GeminiFixtures.loadUnsupportedJSON)
        #expect(personal.currentTier == nil)
        #expect(personal.refusesThisClient)
        #expect(personal.cloudaicompanionProject == nil)
    }

    @Test("the login file: the access token and its expiry in milliseconds, nothing else; no expiry is not usable")
    func credentials() throws {
        let expiry = Date(timeIntervalSince1970: 1_798_000_000)
        let login = try #require(GeminiLoginReader.login(from: Data(GeminiFixtures.credsJSON(expiresAt: expiry).utf8)))
        #expect(login.accessToken == "ya29.fixture-access-token")
        #expect(login.expiresAt == expiry)
        #expect(login.isUsable(now: expiry.addingTimeInterval(-60)))
        #expect(!login.isUsable(now: expiry.addingTimeInterval(1)))

        let undated = try #require(GeminiLoginReader.login(from: Data(GeminiFixtures.credsJSON(expiresAt: nil).utf8)))
        #expect(undated.expiresAt == nil)
        #expect(!undated.isUsable())
        #expect(GeminiLoginReader.login(from: Data(#"{"refresh_token":"x"}"#.utf8)) == nil)
    }

    @Test("the reader finds the login file and agy in a home folder, and reads nothing else")
    func readerOnDisk() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("te-gemini-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let reader = GeminiLoginReader(home: home)
        #expect(!reader.hasGeminiFolder())
        #expect(reader.cliLogin() == nil)

        try FileManager.default.createDirectory(at: home.appendingPathComponent(".gemini"), withIntermediateDirectories: true)
        try Data(GeminiFixtures.credsJSON(expiresAt: Date().addingTimeInterval(600)).utf8).write(to: reader.credentialsFileURL)
        #expect(reader.hasGeminiFolder())
        #expect(reader.cliLogin()?.accessToken == "ya29.fixture-access-token")

        let bin = home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let agy = bin.appendingPathComponent("agy")
        FileManager.default.createFile(atPath: agy.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        #expect(reader.antigravityExecutable() == agy)
    }
}

// MARK: - The source

@Suite("Gemini usage source")
struct GeminiUsageSourceTests {

    private final class Fixture: @unchecked Sendable {
        let reader: MockGeminiLoginReader
        let runner = MockProcessRunner()
        let client = MockCodeAssistAPIClient()
        let cache = MockProviderSharedFileService()
        var project: String?
        var clock = Date(timeIntervalSince1970: 1_797_000_000)
        lazy var source = GeminiUsageSource(
            loginReader: reader,
            runner: runner,
            client: client,
            sharedFile: cache,
            cloudProject: { [unowned self] in self.project },
            now: { [unowned self] in self.clock }
        )

        init(agy: Bool, login: GeminiCLILogin? = nil, hasFolder: Bool = false) {
            reader = MockGeminiLoginReader(executable: agy ? GeminiFixtures.agyPath : nil, login: login, hasFolder: hasFolder)
            runner.result = MockProcessRunner.printing(GeminiFixtures.agySnakeJSON)
        }

        func usableLogin() -> GeminiCLILogin { GeminiFixtures.login(expiresIn: 1800, now: clock) }

        func fetch() async throws -> UsageReading {
            let credential = try #require(source.currentCredential())
            return try await source.fetch(with: credential, proxy: nil)
        }

        func problem() async -> String? {
            do {
                _ = try await fetch()
                return nil
            } catch let problem as UsageSourceProblem {
                return problem.message
            } catch {
                return "unexpected \(error)"
            }
        }
    }

    @Test("which source: agy when installed, else Gemini CLI's login, else not on this Mac")
    func choice() {
        let both = Fixture(agy: true, login: GeminiFixtures.login(expiresIn: 600))
        #expect(both.source.activeSource() == .antigravity)
        #expect(both.source.authState() == .signedIn(accountID: nil, planType: nil, expiresAt: nil))
        #expect(both.source.loginCommand == "agy")

        let cli = Fixture(agy: false, login: GeminiFixtures.login(expiresIn: 600))
        #expect(cli.source.activeSource() == .codeAssist)
        #expect(cli.source.loginCommand == "gemini")
        #expect(cli.source.authState().isTrackable)

        #expect(Fixture(agy: false, hasFolder: true).source.authState() == .noCredentials)
        let none = Fixture(agy: false)
        #expect(none.source.activeSource() == nil)
        #expect(none.source.authState() == .notInstalled)
        #expect(none.source.currentCredential() == nil)
    }

    @Test("agy runs headless: the usage command, auto update off, no credential override, a timeout")
    func agyRun() async throws {
        let fixture = Fixture(agy: true)
        let reading = try await fixture.fetch()
        let call = try #require(fixture.runner.calls.first)
        #expect(call.executable == GeminiFixtures.agyPath)
        #expect(call.arguments == ["usage", "--json"])
        #expect(call.environment["AGY_CLI_DISABLE_AUTO_UPDATE"] == "true")
        #expect(call.environment["PATH"]?.contains("/opt/homebrew/bin") == true)
        #expect(call.timeout == GeminiUsageSource.antigravityTimeout)
        #expect(reading.payload.windows.count == 4)
        #expect((reading.raw as? GeminiReadingInfo)?.source == .antigravity)
        #expect(fixture.cache.cachedReading?.payload == reading.payload, "the widget reads the same windows")
        #expect(fixture.source.readsLocally, "the store never polls agy faster than its tick")
        #expect(!fixture.source.sendsLoginAlerts)

        let environment = GeminiUsageSource.antigravityEnvironment(base: ["ANTIGRAVITY_OAUTH_CLIENT_ID": "x", "LANG": "fr_FR"])
        #expect(environment["ANTIGRAVITY_OAUTH_CLIENT_ID"] == nil)
        #expect(environment["LANG"] == "fr_FR")
    }

    @Test("agy runs at most once a minute, whatever asks")
    func agyThrottle() async throws {
        let fixture = Fixture(agy: true)
        _ = try await fixture.fetch()
        fixture.clock = fixture.clock.addingTimeInterval(30)
        _ = try await fixture.fetch()
        #expect(fixture.runner.calls.count == 1)
        fixture.clock = fixture.clock.addingTimeInterval(31)
        _ = try await fixture.fetch()
        #expect(fixture.runner.calls.count == 2)
    }

    @Test("agy signed out with no Gemini CLI login: a clear state, the command to run, no loop")
    func agySignedOut() async {
        let fixture = Fixture(agy: true)
        fixture.runner.result = MockProcessRunner.failing("You are not logged into Antigravity.")
        let problem = await fixture.problem()
        #expect(problem == GeminiUsageSource.problem(for: .signedOut))
        #expect(fixture.source.authState() == .noCredentials)
        #expect(fixture.source.loginCommand == "agy")
        #expect(fixture.cache.problem == problem)
        // The next tick inside the minute asks nobody.
        _ = await fixture.problem()
        #expect(fixture.runner.calls.count == 1)
    }

    @Test("agy signed in with an API key: a login with no limits to read")
    func agyAPIKey() async {
        let fixture = Fixture(agy: true)
        fixture.runner.result = MockProcessRunner.failing("Error: usage is not available when authenticated with an API key")
        #expect(await fixture.problem() == GeminiUsageSource.problem(for: .apiKey))
        #expect(fixture.source.authState() == .untrackableLogin(kind: "apiKey"))
    }

    @Test("agy that cannot report falls through to Gemini CLI's login in the same refresh, and is asked again an hour later")
    func fallsThroughToCodeAssist() async throws {
        let fixture = Fixture(agy: true)
        fixture.reader.login = fixture.usableLogin()
        fixture.runner.result = MockProcessRunner.failing("Select login method:")
        let reading = try await fixture.fetch()
        #expect((reading.raw as? GeminiReadingInfo)?.source == .codeAssist)
        #expect(reading.payload.windows.first?.id == "model:gemini-2.5-pro/daily")
        #expect(fixture.source.activeSource() == .codeAssist)
        #expect(fixture.source.loginCommand == "gemini")

        fixture.clock = fixture.clock.addingTimeInterval(600)
        _ = try await fixture.fetch()
        #expect(fixture.runner.calls.count == 1, "agy is not asked again within the hour")

        fixture.clock = fixture.clock.addingTimeInterval(GeminiUsageSource.antigravityRetryDelay)
        #expect(fixture.source.activeSource() == .antigravity)
    }

    @Test("an agy that failed on the network keeps Antigravity and says it will try again")
    func agyNetwork() async {
        let fixture = Fixture(agy: true, login: GeminiFixtures.login(expiresIn: 600))
        fixture.runner.result = .failure(.timedOut)
        #expect(await fixture.problem() == GeminiUsageSource.problem(for: .timedOut))
        #expect(fixture.source.activeSource() == .antigravity)
        #expect(fixture.client.loadCalls.isEmpty)
    }

    @Test("Code Assist: loadCodeAssist once per token, then the quota of its project")
    func codeAssist() async throws {
        let fixture = Fixture(agy: false)
        fixture.reader.login = fixture.usableLogin()
        let reading = try await fixture.fetch()
        _ = try await fixture.fetch()
        #expect(fixture.client.loadCalls.count == 1)
        #expect(fixture.client.loadCalls.first?.project == nil)
        #expect(fixture.client.quotaCalls.map(\.project) == ["acme-gemini-prod", "acme-gemini-prod"])
        #expect(fixture.client.quotaCalls.first?.token == "ya29.fixture-access-token")
        #expect(reading.plan == "Standard")
        #expect(reading.payload.windows.map(\.cadence) == [.daily, .daily])
        #expect(fixture.source.authState().planType == "Standard")
        #expect(fixture.source.usageEndpoint == "/v1internal:retrieveUserQuota")
    }

    @Test("an expired Code Assist login is never sent: the source says to run gemini once, and sends no alert")
    func codeAssistExpired() async throws {
        let fixture = Fixture(agy: false)
        fixture.reader.login = GeminiFixtures.login(expiresIn: -60, now: fixture.clock)
        let credential = try #require(fixture.source.currentCredential())
        #expect(credential.isExpired(now: fixture.clock))
        await #expect(throws: APIError.self) {
            _ = try await fixture.source.fetch(with: credential, proxy: nil)
        }
        #expect(fixture.client.loadCalls.isEmpty && fixture.client.quotaCalls.isEmpty)
        #expect(fixture.source.expiredLoginHint?.contains("gemini") == true)
        #expect(!fixture.source.sendsLoginAlerts)

        fixture.reader.login = GeminiCLILogin(accessToken: "ya29.fixture-access-token", expiresAt: nil)
        fixture.source.invalidateCredentials()
        #expect(fixture.source.currentCredential()?.isExpired() == true, "no expiry counts as expired")
    }

    @Test("a personal account: Antigravity's way named once, then no call until the token or the project changes")
    func personalAccount() async {
        let fixture = Fixture(agy: false)
        fixture.reader.login = fixture.usableLogin()
        fixture.client.loadResult = .success(GeminiFixtures.decode(GeminiFixtures.loadUnsupportedJSON))
        #expect(await fixture.problem() == GeminiUsageSource.problem(for: .personalAccount))
        #expect(fixture.source.authState() == .untrackableLogin(kind: "personal"))
        #expect(fixture.source.loginCommand == "agy")
        _ = await fixture.problem()
        #expect(fixture.client.loadCalls.count == 1)

        fixture.project = "my-own"
        _ = await fixture.problem()
        #expect(fixture.client.loadCalls.count == 2)
    }

    @Test("a 403 SUBSCRIPTION_REQUIRED on the quota call is a personal account too")
    func subscriptionRequired() async {
        let fixture = Fixture(agy: false)
        fixture.reader.login = fixture.usableLogin()
        fixture.client.quotaResult = .failure(CodeAssistRefusal.personalAccount)
        #expect(await fixture.problem() == GeminiUsageSource.problem(for: .personalAccount))
    }

    @Test("a licence with no project asks for one; the project set on the card goes to both calls")
    func project() async throws {
        let fixture = Fixture(agy: false)
        fixture.reader.login = fixture.usableLogin()
        fixture.client.loadResult = .success(GeminiFixtures.decode(GeminiFixtures.loadNoProjectJSON))
        #expect(await fixture.problem() == GeminiUsageSource.problem(for: .needsProject))

        fixture.project = "acme-billing"
        _ = try await fixture.fetch()
        #expect(fixture.client.loadCalls.last?.project == "acme-billing")
        #expect(fixture.client.quotaCalls.last?.project == "acme-billing")
    }

    @Test("an account Code Assist never set up says to run gemini once")
    func notSetUp() async {
        let fixture = Fixture(agy: false)
        fixture.reader.login = fixture.usableLogin()
        fixture.client.loadResult = .success(CodeAssistLoadResponse(currentTier: nil))
        #expect(await fixture.problem() == GeminiUsageSource.problem(for: .notSetUp))
    }

    @Test("a token Gemini CLI renewed is a change of login, an untouched one is not")
    func credentialsChanged() {
        let fixture = Fixture(agy: false)
        fixture.reader.login = fixture.usableLogin()
        #expect(!fixture.source.credentialsChanged(), "the first look has nothing to compare with")
        #expect(!fixture.source.credentialsChanged())
        fixture.reader.login = GeminiCLILogin(accessToken: "ya29.renewed", expiresAt: fixture.clock.addingTimeInterval(3600))
        #expect(fixture.source.credentialsChanged())
        #expect(fixture.source.watchedPaths == [fixture.reader.credentialsFileURL])
    }

    @Test("Check gives agy another chance and answers in words")
    func check() async {
        let fixture = Fixture(agy: true)
        fixture.runner.answers = [MockProcessRunner.failing("Select login method:")]
        _ = await fixture.problem()
        #expect(fixture.source.authState() == .noCredentials)

        let result = await fixture.source.testConnection(proxy: nil)
        #expect(result.success)
        #expect(result.message.contains("Antigravity"))
        #expect(fixture.runner.calls.count == 2)

        let nothing = await Fixture(agy: false).source.testConnection(proxy: nil)
        #expect(!nothing.success)
    }
}

// MARK: - On the store

@Suite("Gemini on the generic store", .serialized)
@MainActor
struct GeminiStoreTests {

    @Test("an expired Code Assist login keeps the last numbers, calmly, with no alert")
    func expiredKeepsNumbers() async throws {
        let reader = MockGeminiLoginReader(login: GeminiFixtures.login(expiresIn: -120))
        let cache = MockProviderSharedFileService()
        let quota: CodeAssistQuotaResponse = GeminiFixtures.decode(GeminiFixtures.quotaJSON)
        cache.cachedReading = ProviderCachedReading(
            payload: quota.payload(plan: "Standard"), plan: "Standard",
            fetchDate: Date().addingTimeInterval(-600), measuredAt: nil, staleAfter: nil
        )
        let client = MockCodeAssistAPIClient()
        let notifications = MockNotificationService()
        let source = GeminiUsageSource(loginReader: reader, runner: MockProcessRunner(), client: client, sharedFile: cache)
        let store = ProviderUsageStore(source: source, notificationService: notifications)
        store.notifTogglesProvider = {
            NotificationToggles(
                masterEnabled: true,
                trackFiveHour: true, trackWeekly: true, trackSonnet: true, trackFable: true,
                sendRecovery: true, pacingHot: true, pacingWarning: false,
                resetReminderSession: false, resetReminderWeekly: false,
                resetReminderSessionOffsetMinutes: 15, resetReminderWeeklyOffsetMinutes: 60,
                extraCredits: true, tokenExpired: true,
                smartColorEnabled: false,
                smartColorProfile: .default,
                pacingMargin: 10,
                thresholds: .default,
                vendorDegraded: true, vendorRestored: true
            )
        }
        store.setEnabled(true)
        await store.refresh(force: true)
        // The login is read off the main actor: wait for the refresh the
        // switch started, if it was the one reading.
        for _ in 0..<200 where store.errorState != .tokenUnavailable {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(store.errorState == .tokenUnavailable)
        #expect(store.isAwaitingRefresh, "calm: the last numbers stay")
        #expect(store.lastNumbersDate == nil, "within the hour nothing greys")
        #expect(store.dashboardModelWindows.count == 2)
        #expect(notifications.providerTokenExpiredFires.isEmpty)
        #expect(client.loadCalls.isEmpty && client.quotaCalls.isEmpty)
        #expect(store.loginCommand == "gemini")
        #expect(store.expiredLoginHint != nil)
        store.setEnabled(false)
    }

    @Test("the descriptor: namespaced keys, seeds of session and week, no History")
    func descriptor() {
        let gemini = ProviderRegistry.gemini
        #expect(ProviderRegistry.descriptor(for: .gemini)?.id == .gemini)
        #expect(gemini.storage.enabled == "provider.gemini.enabled")
        #expect(gemini.storage.sharedFile == "provider-gemini.json")
        #expect(gemini.seeds.windows == [.cadence(.session), .cadence(.weekly)])
        #expect(!gemini.supports(.history))
        #expect(!gemini.supports(.agentWatchers))
        #expect(gemini.supports(.perModel))
        #expect(gemini.glyph == .twins)
        #expect(ProviderGlyphShape(indexValue: "twins") == .twins)
    }
}

// MARK: - The Code Assist client

/// Answers Code Assist's calls by method, so the client's mapping is
/// testable with no network.
final class GeminiStubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answers: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var requests: [URLRequest] = []

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiStubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(buffer, count: count)
            }
            stream.close()
            recorded.httpBody = data
        }
        Self.requests.append(recorded)
        let method = request.url?.absoluteString.components(separatedBy: ":").last ?? ""
        let (status, body) = Self.answers[method] ?? (404, "")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Code Assist client", .serialized)
struct CodeAssistAPIClientTests {

    private func makeSUT(_ answers: [String: (Int, String)]) -> CodeAssistAPIClient {
        GeminiStubURLProtocol.answers = answers
        GeminiStubURLProtocol.requests = []
        return CodeAssistAPIClient(sessionProvider: { _ in GeminiStubURLProtocol.session() })
    }

    @Test("both calls POST to v1internal with the bearer, Gemini CLI's metadata and the project")
    func requests() async throws {
        let sut = makeSUT([
            "loadCodeAssist": (200, GeminiFixtures.loadStandardJSON),
            "retrieveUserQuota": (200, GeminiFixtures.quotaJSON),
        ])
        let load = try await sut.loadCodeAssist(accessToken: "tok", project: "acme", proxyConfig: nil)
        #expect(load.planLabel == "Standard")
        let quota = try await sut.retrieveUserQuota(accessToken: "tok", project: "acme", proxyConfig: nil)
        #expect(quota.buckets.count == 4)

        let first = try #require(GeminiStubURLProtocol.requests.first)
        #expect(first.url?.absoluteString == "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")
        #expect(first.httpMethod == "POST")
        #expect(first.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        let body = try #require(first.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(body["cloudaicompanionProject"] as? String == "acme")
        let metadata = try #require(body["metadata"] as? [String: String])
        #expect(metadata == ["ideType": "IDE_UNSPECIFIED", "platform": "PLATFORM_UNSPECIFIED", "pluginType": "GEMINI", "duetProject": "acme"])
        let second = try #require(GeminiStubURLProtocol.requests.last?.httpBody)
        #expect(try JSONSerialization.jsonObject(with: second) as? [String: String] == ["project": "acme"])
    }

    @Test("403 SUBSCRIPTION_REQUIRED is a personal account; another 403, a 401 and a 429 map like Codex's")
    func refusals() async {
        let sut = makeSUT([
            "retrieveUserQuota": (403, GeminiFixtures.subscriptionRequired403JSON),
            "loadCodeAssist": (401, "{}"),
        ])
        await #expect(throws: CodeAssistRefusal.personalAccount) {
            _ = try await sut.retrieveUserQuota(accessToken: "tok", project: "p", proxyConfig: nil)
        }
        do {
            _ = try await sut.loadCodeAssist(accessToken: "tok", project: nil, proxyConfig: nil)
            Issue.record("expected a 401")
        } catch APIError.tokenExpired(_, let status) {
            #expect(status == 401)
        } catch {
            Issue.record("unexpected \(error)")
        }

        let other = makeSUT(["retrieveUserQuota": (403, #"{"error":{"status":"PERMISSION_DENIED"}}"#)])
        do {
            _ = try await other.retrieveUserQuota(accessToken: "tok", project: "p", proxyConfig: nil)
            Issue.record("expected a 403")
        } catch APIError.httpError(let status, _) {
            #expect(status == 403)
        } catch {
            Issue.record("unexpected \(error)")
        }

        let limited = makeSUT(["retrieveUserQuota": (429, "{}")])
        do {
            _ = try await limited.retrieveUserQuota(accessToken: "tok", project: "p", proxyConfig: nil)
            Issue.record("expected a 429")
        } catch APIError.rateLimited {
        } catch {
            Issue.record("unexpected \(error)")
        }
    }
}

// MARK: - Offered only where it is

@Suite("Gemini offered when detected", .serialized)
@MainActor
struct GeminiOfferTests {

    private func viewModel(gemini: ProviderAuthState?, sign: Bool = true) -> OnboardingViewModel {
        OnboardingViewModel(
            tokenProvider: MockTokenProvider(),
            repository: MockUsageRepository(),
            notificationService: MockNotificationService(),
            codexAuthStateProvider: { .notInstalled },
            providerAuthReader: { id in id == .gemini ? gemini : nil },
            providerSignReader: { id in id == .gemini ? sign : false }
        )
    }

    @Test("onboarding gives Gemini a card only on a real Gemini sign with a usable login, like GitHub Copilot")
    func onboarding() {
        for key in ["provider.gemini.enabled", "provider.copilot.enabled", "claudeEnabled", "codexEnabled"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        let signedIn = ProviderAuthState.signedIn(accountID: nil, planType: nil, expiresAt: nil)
        #expect(!viewModel(gemini: .notInstalled).offeredProviders.contains(.gemini))
        #expect(!viewModel(gemini: .noCredentials).offeredProviders.contains(.gemini))
        #expect(!viewModel(gemini: signedIn, sign: false).offeredProviders.contains(.gemini))
        #expect(viewModel(gemini: signedIn).offeredProviders.contains(.gemini))
        #expect(ProviderOffer.isOfferedOnDetection(.gemini))

        let expired = OnboardingViewModel.setupState(
            of: .signedIn(accountID: nil, planType: nil, expiresAt: Date().addingTimeInterval(-60)),
            provider: .gemini, command: "gemini"
        )
        #expect(expired == .failed(ProviderConnectionSummary.expiredHint(for: ProviderRegistry.gemini, command: "gemini")))
    }

    @Test("a real Gemini sign is agy or the ~/.gemini folder, nothing else")
    func sign() {
        #expect(GeminiUsageSource(loginReader: MockGeminiLoginReader(executable: GeminiFixtures.agyPath), sharedFile: MockProviderSharedFileService()).suggestsTracking())
        #expect(GeminiUsageSource(loginReader: MockGeminiLoginReader(hasFolder: true), sharedFile: MockProviderSharedFileService()).suggestsTracking())
        #expect(!GeminiUsageSource(loginReader: MockGeminiLoginReader(), sharedFile: MockProviderSharedFileService()).suggestsTracking())
    }

    @Test("the words the screens read on the main actor come from memory, set by the last look at the login")
    func wordsFromMemory() {
        let reader = MockGeminiLoginReader(login: GeminiFixtures.login(expiresIn: 600))
        let source = GeminiUsageSource(loginReader: reader, runner: MockProcessRunner(), client: MockCodeAssistAPIClient(),
                                       sharedFile: MockProviderSharedFileService())
        #expect(source.lastKnownSource == nil)
        #expect(source.loginCommand == "agy", "before any look, the descriptor's command")
        let reads = reader.loginReads
        _ = source.loginCommand
        _ = source.expiredLoginHint
        #expect(reader.loginReads == reads, "no disk read for the words")
        _ = source.authState()
        #expect(source.lastKnownSource == .codeAssist)
        #expect(source.loginCommand == "gemini")
    }
}
