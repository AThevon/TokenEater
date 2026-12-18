import Testing
import Foundation

// MARK: - Decoding and payload

@Suite("Copilot usage: decoding and payload")
struct CopilotUsageDecodingTests {

    private let january = CopilotFixtures.januaryFirst
    private let januaryFifth = Date(timeIntervalSince1970: 1_799_107_200)

    @Test("Every fixture decodes, the malformed one included", arguments: CopilotFixtures.all.map(\.name))
    func everyFixtureDecodes(name: String) throws {
        let json = try #require(CopilotFixtures.all.first { $0.name == name }?.json)
        #expect(throws: Never.self) {
            try JSONDecoder().decode(CopilotUsageResponse.self, from: Data(json.utf8))
        }
    }

    @Test("The account's login is never decoded")
    func loginNeverDecoded() {
        let usage = CopilotFixtures.decode(CopilotFixtures.proCreditsJSON)
        let labels = Mirror(reflecting: usage).children.compactMap(\.label)
        #expect(!labels.contains { $0.lowercased().contains("login") })
        #expect(!String(describing: usage).contains("redacted-login"))
        #expect(!String(describing: usage.payload()).contains("redacted-login"))
    }

    @Test("Pro on AI credits: one monthly window, its count as a pill, chat and completions unlimited")
    func proCredits() throws {
        let usage = CopilotFixtures.decode(CopilotFixtures.proCreditsJSON)
        let payload = usage.payload()

        #expect(payload.windows.map(\.id) == ["premium"])
        let premium = try #require(payload.windows.first)
        #expect(premium.title == "AI credits")
        #expect(premium.pct == 21)
        #expect(premium.resetsAt == january)
        #expect(premium.cadence == .monthly)
        #expect(premium.duration == 31 * 86_400)
        #expect(payload.planLabel == "Pro")
        #expect(!payload.limitReached)
        #expect(payload.footerFacts.map(\.id) == ["used"])
        #expect(payload.footerFacts.first?.label == "Credits")
        #expect(payload.footerFacts.first?.value.contains("315") == true)
        #expect(payload.footerFacts.first?.tone == .neutral)
    }

    @Test("Free: premium requests, chat and completions, the last two on their own reset")
    func free() {
        let payload = CopilotFixtures.decode(CopilotFixtures.freeJSON).payload()

        #expect(payload.windows.map(\.id) == ["premium", "chat", "completions"])
        #expect(payload.windows.map(\.title) == ["Premium requests", "Chat", "Code completions"])
        #expect(payload.windows.map(\.pct) == [0, 76, 10])
        #expect(payload.windows.map(\.resetsAt) == [january, januaryFifth, januaryFifth])
        #expect(payload.windows.allSatisfy { $0.cadence == .monthly && $0.isAccountWide })
        #expect(payload.planLabel == "Free")
        #expect(payload.footerFacts.map(\.label) == ["Requests"])
        #expect(!payload.limitReached)
    }

    @Test("Free, older shape: the windows come from the two counts")
    func freeLegacy() {
        let payload = CopilotFixtures.decode(CopilotFixtures.freeLegacyJSON).payload()

        #expect(payload.windows.map(\.id) == ["chat", "completions"])
        #expect(payload.windows.map(\.pct) == [20, 75])
        #expect(payload.windows.map(\.resetsAt) == [januaryFifth, januaryFifth])
        #expect(payload.footerFacts.isEmpty)
    }

    @Test("Unlimited: no window at all, so no gauge reads 0%")
    func unlimited() {
        let payload = CopilotFixtures.decode(CopilotFixtures.unlimitedJSON).payload()
        #expect(payload.windows.isEmpty)
        #expect(payload.planLabel == "Business")
        #expect(payload.footerFacts.isEmpty)
        #expect(!payload.limitReached)
    }

    @Test("Overage: the gauge stops at 100%, the requests over it are an orange pill, nothing is blocked")
    func overage() {
        let payload = CopilotFixtures.decode(CopilotFixtures.overageJSON).payload()
        #expect(payload.windows.map(\.pct) == [100])
        #expect(payload.windows.first?.title == "Premium requests")
        #expect(payload.planLabel == "Pro+")
        let overage = payload.footerFacts.first { $0.id == "overage" }
        #expect(overage?.value == "12")
        #expect(overage?.tone == .attention)
        #expect(!payload.limitReached)
    }

    @Test("Allowance spent with overage off: GitHub blocks, and the payload says so")
    func blocked() {
        let payload = CopilotFixtures.decode(CopilotFixtures.blockedJSON).payload()
        #expect(payload.limitReached)
        #expect(payload.windows.map(\.pct) == [100])
    }

    @Test("Subscription ended: no windows, an orange pill, blocked")
    func subscriptionEnded() {
        let usage = CopilotFixtures.decode(CopilotFixtures.subscriptionEndedJSON)
        let payload = usage.payload()
        #expect(usage.subscriptionEnded)
        #expect(payload.windows.isEmpty)
        #expect(payload.limitReached)
        #expect(payload.footerFacts.map(\.id) == ["subscription"])
        #expect(payload.footerFacts.first?.tone == .attention)
    }

    @Test("Malformed: every field drops alone, nothing is invented")
    func malformed() {
        let usage = CopilotFixtures.decode(CopilotFixtures.malformedJSON)
        let payload = usage.payload()
        #expect(usage.copilotPlan == nil)
        #expect(usage.tokenBasedBilling == nil)
        #expect(usage.monthlyReset == nil)
        #expect(payload.windows.isEmpty)
        #expect(payload.footerFacts.isEmpty)
        #expect(payload.planLabel == nil)
    }

    @Test("Plan names", arguments: [
        ("free", "Free"), ("individual", "Pro"), ("individual_pro", "Pro+"), ("business", "Business"),
        ("enterprise", "Enterprise"), ("some_new_plan", "Some new plan"), ("", nil),
    ] as [(String, String?)])
    func planNames(raw: String, expected: String?) {
        #expect(CopilotUsageResponse.planName(raw) == expected)
    }

    @Test("Dates: an instant with or without fractions, or a plain day at midnight UTC")
    func dates() {
        #expect(CopilotUsageResponse.date("2027-01-01T00:00:00.000Z") == january)
        #expect(CopilotUsageResponse.date("2027-01-01T00:00:00Z") == january)
        #expect(CopilotUsageResponse.date("2027-01-01") == january)
        #expect(CopilotUsageResponse.date("soon") == nil)
        #expect(CopilotUsageResponse.monthDuration(endingAt: nil) == 30 * 86_400)
        // February 2027 has 28 days: the month ending on March 1st is short.
        let marchFirst = Date(timeIntervalSince1970: 1_803_859_200)
        #expect(CopilotUsageResponse.monthDuration(endingAt: marchFirst) == 28 * 86_400)
    }

    @Test("The generic resolver words the windows by their titles and their month")
    func resolvedSnapshots() {
        let payload = CopilotFixtures.decode(CopilotFixtures.freeJSON).payload()
        let snapshots = ProviderWindowResolver.windows(in: payload, margin: 10, schedule: .rolling,
                                                       now: Date(timeIntervalSince1970: 1_797_000_000),
                                                       keepOrder: true, wordedPools: true)
        #expect(snapshots.map(\.id) == ["premium", "chat", "completions"])
        #expect(snapshots.map(\.title) == ["Premium requests", "Chat", "Code completions"])
        #expect(snapshots.allSatisfy { $0.cadence == .monthly })
    }
}

// MARK: - API client

@Suite("Copilot API client: status codes")
struct CopilotAPIClientTests {

    private func response(_ status: Int, headers: [String: String] = [:]) -> HTTPURLResponse? {
        HTTPURLResponse(url: URL(string: "https://api.github.com/copilot_internal/user")!,
                        statusCode: status, httpVersion: nil, headerFields: headers)
    }

    @Test("200 decodes")
    func ok() throws {
        let usage = try CopilotAPIClient.decode(status: 200, headers: response(200), data: Data(CopilotFixtures.freeJSON.utf8))
        #expect(usage.copilotPlan == "free")
    }

    @Test("200 that is not JSON is an invalid response")
    func notJSON() {
        #expect(throws: APIError.self) {
            try CopilotAPIClient.decode(status: 200, headers: response(200), data: Data("<html>".utf8))
        }
    }

    @Test("401 is a refused login, which the store rereads once")
    func unauthorized() {
        do {
            _ = try CopilotAPIClient.decode(status: 401, headers: response(401), data: Data())
            Issue.record("expected a throw")
        } catch APIError.tokenExpired(_, let status) {
            #expect(status == 401)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test("429, and 403 with rate-limit headers, are rate limits")
    func rateLimits() {
        for (status, headers) in [(429, ["Retry-After": "60"]), (403, ["X-RateLimit-Remaining": "0"]), (403, ["Retry-After": "30"])] {
            do {
                _ = try CopilotAPIClient.decode(status: status, headers: response(status, headers: headers), data: Data())
                Issue.record("expected a throw")
            } catch APIError.rateLimited {
            } catch {
                Issue.record("\(status) \(headers): unexpected \(error)")
            }
        }
    }

    @Test("A plain 403 or 404 says the account has no Copilot, not that the login expired")
    func noCopilot() {
        for status in [403, 404] {
            #expect(throws: UsageSourceProblem.self) {
                try CopilotAPIClient.decode(status: status, headers: response(status), data: Data())
            }
        }
    }

    @Test("The endpoint: api.github.com, or api.<host> for GitHub Enterprise")
    func endpoint() {
        #expect(CopilotCredentials(token: "t", source: .ghKeychain).usageURL?.absoluteString
                == "https://api.github.com/copilot_internal/user")
        #expect(CopilotCredentials(token: "t", host: "octo.ghe.com", source: .ghHostsFile).usageURL?.absoluteString
                == "https://api.octo.ghe.com/copilot_internal/user")
    }

    @Test("A credential's description never carries its token")
    func redacted() {
        let credentials = CopilotCredentials(token: "gho_secret", source: .ghKeychain)
        #expect(!String(describing: credentials).contains("gho_secret"))
    }
}

// MARK: - Login discovery

@Suite("Copilot login discovery")
struct CopilotAuthReaderTests {

    private final class Home {
        let url: URL
        let keychain = MockCopilotKeychainReader()
        lazy var reader = CopilotAuthReader(home: url, keychain: keychain, binDirectories: [url.appendingPathComponent("bin").path])

        init() {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("copilot-home-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        func write(_ path: String, _ text: String) {
            let file = url.appendingPathComponent(path)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: file)
        }
    }

    @Test("Nothing at all is not installed; an empty gh folder is installed and signed out")
    func emptyStates() {
        let home = Home()
        #expect(home.reader.authState() == .notInstalled)
        #expect(home.reader.readCredentials() == nil)
        home.write(".config/gh/config.yml", "git_protocol: https\n")
        #expect(home.reader.authState() == .noCredentials)
    }

    @Test("gh's Keychain item comes first, its active slot before the user's, decoded from go-keyring")
    func keychainFirst() throws {
        let home = Home()
        home.write(".config/gh/hosts.yml", """
        github.com:
            users:
                octocat:
                    oauth_token: gho_fromfile
            git_protocol: https
            user: octocat
        """)
        // The reader hands values back already decoded from go-keyring.
        home.keychain.store(service: "gh:github.com", account: "octocat", value: "gho_user")
        home.keychain.store(service: "gh:github.com", account: "", value: "gho_active")

        let credentials = try #require(home.reader.readCredentials())
        #expect(credentials.token == "gho_active")
        #expect(credentials.source == .ghKeychain)
        #expect(credentials.host == "github.com")
        #expect(home.keychain.reads == ["gh:github.com|"])
    }

    @Test("The auth state lists Keychain items by their attributes and never reads a secret")
    func authStateReadsNoSecret() {
        let home = Home()
        home.keychain.store(service: "gh:github.com", account: "octocat", value: "gho_user")
        #expect(home.reader.authState() == .signedIn(accountID: nil, planType: nil, expiresAt: nil))
        _ = home.reader.fingerprint()
        #expect(home.keychain.reads.isEmpty)
        #expect(home.keychain.listings.contains("gh:github.com"))
    }

    @Test("gh's expiring login: the access token and its expiry, never the refresh token")
    func refreshableRecord() throws {
        let home = Home()
        home.write(".config/gh/hosts.yml", "github.com:\n    user: octocat\n")
        home.keychain.store(service: "gh:_refreshable:github.com", account: "octocat", value: """
        {"access_token":"ghu_live","refresh_token":"ghr_secret","expires_at":"2099-01-01T00:00:00Z"}
        """)

        let credentials = try #require(home.reader.readCredentials())
        #expect(credentials.token == "ghu_live")
        #expect(credentials.source == .ghRefreshableKeychain)
        #expect(credentials.expiresAt == CopilotUsageResponse.date("2099-01-01T00:00:00Z"))
    }

    @Test("An expired login gives way to a live one further down, and is used when none is")
    func freshnessWins() throws {
        let home = Home()
        home.write(".config/gh/hosts.yml", "github.com:\n    user: octocat\n")
        home.keychain.store(service: "gh:_refreshable:github.com", account: "octocat", value: """
        {"access_token":"ghu_old","refresh_token":"x","expires_at":"2020-01-01T00:00:00Z"}
        """)
        #expect(home.reader.readCredentials()?.token == "ghu_old")
        #expect(home.reader.readCredentials()?.isExpired() == true)

        home.write(".config/github-copilot/apps.json", #"{"github.com:Iv1.b507a08c87ecfe98":{"user":"x","oauth_token":"ghu_editor"}}"#)
        let credentials = try #require(home.reader.readCredentials())
        #expect(credentials.token == "ghu_editor")
        #expect(credentials.source == .editorApps)
    }

    @Test("hosts.yml with insecure storage, quoted values, the host-level token first")
    func hostsFile() throws {
        let home = Home()
        home.write(".config/gh/hosts.yml", """
        # written by gh
        github.com:
          oauth_token: "gho_hostlevel"
          users:
            octocat:
              oauth_token: 'gho_user'
          user: octocat
        """)
        let credentials = try #require(home.reader.readCredentials())
        #expect(credentials.token == "gho_hostlevel")
        #expect(credentials.source == .ghHostsFile)
    }

    @Test("A classic token is skipped; alone, it makes an untrackable login")
    func classicToken() {
        let home = Home()
        home.write(".config/gh/hosts.yml", "github.com:\n    oauth_token: ghp_classic\n    user: octocat\n")
        #expect(home.reader.readCredentials() == nil)
        #expect(home.reader.authState() == .untrackableLogin(kind: CopilotAuthReader.classicTokenLogin))

        home.write(".config/github-copilot/hosts.json", #"{"github.com":{"oauth_token":"ghu_legacy"}}"#)
        #expect(home.reader.readCredentials()?.source == .editorHosts)
        #expect(home.reader.authState().isTrackable)
    }

    @Test("The Copilot CLI's plain-text config, comment header and all")
    func copilotCLI() throws {
        let home = Home()
        home.write(".copilot/config.json", """
        // User settings belong in settings.json.
        // This file is managed automatically.
        {
          "copilotTokens": { "https://github.com:octocat": "gho_cli" },
          "lastLoggedInUser": { "host": "https://github.com", "login": "octocat" }
        }
        """)
        let credentials = try #require(home.reader.readCredentials())
        #expect(credentials.token == "gho_cli")
        #expect(credentials.host == "github.com")
        #expect(credentials.source == .copilotCLI)
        #expect(home.reader.authState().isTrackable)
    }

    @Test("github.com first, then a GitHub Enterprise host hosts.yml names")
    func enterpriseHost() throws {
        let home = Home()
        home.write(".config/gh/hosts.yml", """
        octo.ghe.com:
            oauth_token: gho_enterprise
            user: me
        """)
        let credentials = try #require(home.reader.readCredentials())
        #expect(credentials.host == "octo.ghe.com")
        #expect(credentials.usageURL?.host == "api.octo.ghe.com")

        home.keychain.store(service: "gh:github.com", account: "", value: "gho_public")
        #expect(home.reader.readCredentials()?.host == "github.com")
    }

    @Test("The fingerprint moves when gh rewrites its item or a file changes")
    func fingerprint() {
        let home = Home()
        let empty = home.reader.fingerprint()
        home.keychain.store(service: "gh:github.com", account: "", value: "gho_a", modified: Date(timeIntervalSince1970: 1))
        let one = home.reader.fingerprint()
        home.keychain.store(service: "gh:github.com", account: "", value: "gho_b", modified: Date(timeIntervalSince1970: 2))
        let two = home.reader.fingerprint()
        home.write(".config/github-copilot/apps.json", "{}")
        let three = home.reader.fingerprint()
        #expect(Set([empty, one, two, three]).count == 4)
        #expect(home.reader.fingerprint() == three)
        #expect(home.keychain.reads.isEmpty)
    }

    @Test("go-keyring's encodings", arguments: [
        ("go-keyring-base64:Z2hvX2FiYw==", "gho_abc"),
        ("go-keyring-encoded:67686f5f616263", "gho_abc"),
        ("gho_plain", "gho_plain"),
    ])
    func keyringDecoding(raw: String, expected: String) {
        #expect(CopilotKeychainReader.decode(raw) == expected)
    }

    @Test("The YAML subset gh writes")
    func yaml() {
        let parsed = CopilotAuthReader.parseYAML("""
        github.com:
            users:
                octocat:
                    oauth_token: gho_x
            user: octocat
            git_protocol: https
        octo.ghe.com:
            user: "me"
        """)
        #expect(parsed.topKeys == ["github.com", "octo.ghe.com"])
        #expect(parsed.values[["github.com", "users", "octocat", "oauth_token"]] == "gho_x")
        #expect(parsed.values[["github.com", "user"]] == "octocat")
        #expect(parsed.values[["octo.ghe.com", "user"]] == "me")
    }

    @Test("A Copilot CLI key names its host", arguments: [
        ("https://github.com:octocat", "github.com"),
        ("https://octo.ghe.com:me", "octo.ghe.com"),
        ("https://github.com", "github.com"),
    ])
    func cliHost(key: String, host: String) {
        #expect(CopilotAuthReader.cliHost(of: key) == host)
    }

    @Test("The watched files are the ones it reads")
    func watched() {
        let home = Home()
        #expect(home.reader.watchedPaths.map(\.lastPathComponent) == ["hosts.yml", "apps.json", "hosts.json", "config.json"])
    }
}

// MARK: - Source

@Suite("CopilotUsageSource")
struct CopilotUsageSourceTests {

    private func makeSource() -> (CopilotUsageSource, MockCopilotAuthReader, MockCopilotAPIClient, MockProviderSharedFileService) {
        let reader = MockCopilotAuthReader()
        let client = MockCopilotAPIClient()
        let file = MockProviderSharedFileService()
        return (CopilotUsageSource(reader: reader, apiClient: client, sharedFile: file), reader, client, file)
    }

    @Test("The login is read once, then served from memory until dropped")
    func caches() {
        let (source, reader, _, _) = makeSource()
        _ = source.currentCredential()
        _ = source.currentCredential()
        #expect(reader.readCount == 1)
        source.invalidateCredentials()
        _ = source.currentCredential()
        #expect(reader.readCount == 2)
    }

    @Test("A credential carries a digest, never the token")
    func digest() throws {
        let (source, _, _, _) = makeSource()
        let credential = try #require(source.currentCredential())
        #expect(!credential.identity.contains("gho_fixture"))
        #expect((credential.material as? CopilotCredentials)?.token == "gho_fixture")
    }

    @Test("The tick reads the login again only when the fingerprint moved, and reports a new token")
    func changeDetection() {
        let (source, reader, _, _) = makeSource()
        _ = source.currentCredential()
        #expect(!source.credentialsChanged())
        #expect(reader.readCount == 1)

        reader.stubbedFingerprint = "2"
        #expect(!source.credentialsChanged())
        #expect(reader.readCount == 2)

        reader.stubbedFingerprint = "3"
        reader.credentials = CopilotCredentials(token: "gho_new", source: .ghKeychain)
        #expect(source.credentialsChanged())
        #expect((source.currentCredential()?.material as? CopilotCredentials)?.token == "gho_new")
    }

    @Test("A fetch maps the answer and writes the widget's cache")
    func fetch() async throws {
        let (source, _, client, file) = makeSource()
        let credential = try #require(source.currentCredential())
        let reading = try await source.fetch(with: credential, proxy: nil)

        #expect(client.credentialsSeen.map(\.token) == ["gho_fixture"])
        #expect(reading.plan == "Pro")
        #expect(reading.payload.windows.map(\.id) == ["premium"])
        #expect(file.cachedReading?.payload == reading.payload)
        #expect(source.cachedReading()?.reading.payload == reading.payload)
    }

    @Test("The check says where a refused login came from and what renews it")
    func refusedMessages() async {
        let (source, reader, client, _) = makeSource()
        client.stubbedError = APIError.tokenExpired(endpoint: "/copilot_internal/user", statusCode: 401)

        let gh = await source.testConnection(proxy: nil)
        #expect(!gh.success)
        #expect(gh.message.contains("gh auth login"))

        reader.credentials = CopilotCredentials(token: "ghu_x", source: .editorApps)
        source.invalidateCredentials()
        let editor = await source.testConnection(proxy: nil)
        #expect(editor.message.contains("apps.json"))
        #expect(editor.message.contains("editor"))
    }

    @Test("The check without a login, and with only a classic token")
    func noLogin() async {
        let (source, reader, _, _) = makeSource()
        reader.credentials = nil
        reader.stubbedAuthState = .noCredentials
        #expect(await source.testConnection(proxy: nil).message.contains("gh auth login"))
        reader.stubbedAuthState = .untrackableLogin(kind: CopilotAuthReader.classicTokenLogin)
        #expect(await source.testConnection(proxy: nil).message.contains("classic"))
    }

    @Test("The check names the first window, or says the plan meters nothing")
    func checkSummary() async {
        let (source, _, client, _) = makeSource()
        let pro = await source.testConnection(proxy: nil)
        #expect(pro.success)
        #expect(pro.message.contains("21"))

        client.stubbedUsage = CopilotFixtures.decode(CopilotFixtures.unlimitedJSON)
        let unlimited = await source.testConnection(proxy: nil)
        #expect(unlimited.success)
        #expect(unlimited.message.contains("no monthly limit"))
    }

    @Test("No History, the Copilot descriptor, gh's files watched")
    func shape() {
        let (source, _, _, _) = makeSource()
        #expect(source.transcriptRoots.isEmpty)
        #expect(source.transcriptFormat == nil)
        #expect(!source.readsLocally)
        #expect(source.descriptor.id == .copilot)
        #expect(source.watchedPaths.map(\.lastPathComponent) == ["hosts.yml"])
        #expect(source.usageEndpoint == "/copilot_internal/user")
    }
}

// MARK: - On the generic store

@Suite("Copilot on the generic store")
@MainActor
struct CopilotOnProviderUsageStoreTests {

    private func makeStore(_ json: String) -> (ProviderUsageStore, MockCopilotAuthReader, MockCopilotAPIClient) {
        let reader = MockCopilotAuthReader()
        let client = MockCopilotAPIClient()
        client.stubbedUsage = CopilotFixtures.decode(json)
        let source = CopilotUsageSource(reader: reader, apiClient: client, sharedFile: MockProviderSharedFileService())
        let store = ProviderUsageStore(source: source, notificationService: MockNotificationService())
        store.setEnabled(true)
        return (store, reader, client)
    }

    @Test("Each fixture reaches the screens as windows in the listed order, titled, with its plan", arguments: [
        (CopilotFixtures.proCreditsJSON, ["premium"], "Pro"),
        (CopilotFixtures.freeJSON, ["premium", "chat", "completions"], "Free"),
        (CopilotFixtures.freeLegacyJSON, ["chat", "completions"], "Free"),
        (CopilotFixtures.unlimitedJSON, [], "Business"),
        (CopilotFixtures.overageJSON, ["premium"], "Pro+"),
        (CopilotFixtures.subscriptionEndedJSON, [], "Pro"),
        (CopilotFixtures.malformedJSON, [], nil),
    ] as [(String, [String], String?)])
    func fixturesOnStore(json: String, ids: [String], plan: String?) async {
        let (store, _, _) = makeStore(json)
        await store.refresh(force: true)

        #expect(store.errorState == .none)
        #expect(store.windowSnapshots.map(\.id) == ids)
        #expect(store.windowSnapshots.allSatisfy { $0.cadence == .monthly && $0.title != nil })
        #expect(store.plan == plan)
        // The monthly seed resolves to the first window, when there is one.
        #expect(store.snapshot(for: .cadence(.monthly))?.id == ids.first)
    }

    @Test("A refused login is read again once, then reported")
    func refusedLogin() async {
        let (store, reader, client) = makeStore(CopilotFixtures.proCreditsJSON)
        client.stubbedError = APIError.tokenExpired(endpoint: "/copilot_internal/user", statusCode: 401)

        await store.refresh(force: true)

        #expect(store.errorState == .tokenUnavailable)
        // The first read, then the one reread after the 401.
        #expect(reader.readCount == 2)
    }

    @Test("An account without Copilot says so in words")
    func noCopilotAccount() async {
        let (store, _, client) = makeStore(CopilotFixtures.proCreditsJSON)
        client.stubbedError = UsageSourceProblem("no copilot")
        await store.refresh(force: true)
        #expect(store.errorState == .networkError)
        #expect(store.sourceProblem == "no copilot")
    }
}

// MARK: - Descriptor and offer

@Suite("Copilot descriptor and offer")
struct CopilotDescriptorTests {

    @Test("Built in after Codex, off by default, monthly seed, namespaced keys, no History nor Agent Watchers")
    func descriptor() throws {
        let copilot = try #require(ProviderRegistry.descriptor(for: .copilot))
        #expect(ProviderRegistry.builtIn.map(\.id) == [.claude, .codex, .copilot, .gemini])
        #expect(copilot.fallbackName == "GitHub Copilot")
        #expect(copilot.glyph == .tandem)
        #expect(copilot.seeds.windows == [.cadence(.monthly)])
        #expect(copilot.setup.loginCommand == "gh auth login")
        #expect(copilot.storage == .namespaced(.copilot))
        #expect(copilot.storage.sharedFile == "provider-copilot.json")
        #expect(copilot.windowPolicy.keepsListedOrder)
        #expect(!copilot.supports(.history))
        #expect(!copilot.supports(.agentWatchers))
        #expect(copilot.supports(.notifications) && copilot.supports(.pacing) && copilot.supports(.widgets))
    }

    @Test("The mark round-trips through the widget's index")
    func glyphIndex() {
        #expect(ProviderGlyphShape.tandem.indexValue == "tandem")
        #expect(ProviderGlyphShape(indexValue: "tandem") == .tandem)
    }

    @Test("The offer rules: a login alone never invites; a sign of Copilot does; tracking is tracking")
    func offerRules() {
        let signedIn = ProviderAuthState.signedIn(accountID: nil, planType: nil, expiresAt: nil)
        // gh only: a login, no sign of Copilot.
        #expect(!ProviderOffer.invites(auth: signedIn, suggests: false, isTracked: false))
        #expect(!ProviderOffer.offersSetup(provider: .copilot, auth: signedIn, suggests: false, isTracked: false))
        // A Copilot tool on this Mac.
        #expect(ProviderOffer.invites(auth: signedIn, suggests: true, isTracked: false))
        #expect(ProviderOffer.offersSetup(provider: .copilot, auth: signedIn, suggests: true, isTracked: false))
        #expect(!ProviderOffer.invites(auth: .noCredentials, suggests: true, isTracked: false))
        #expect(!ProviderOffer.offersSetup(provider: .copilot, auth: nil, suggests: true, isTracked: false))
        // Tracked: no invitation, the setup card stays.
        #expect(!ProviderOffer.invites(auth: signedIn, suggests: true, isTracked: true))
        #expect(ProviderOffer.offersSetup(provider: .copilot, auth: nil, suggests: false, isTracked: true))
        // Claude and Codex are always offered; Codex is invited on its login alone.
        #expect(ProviderOffer.offersSetup(provider: .claude, auth: nil, suggests: false, isTracked: false))
        #expect(ProviderOffer.offersSetup(provider: .codex, auth: nil, suggests: false, isTracked: false))
        #expect(MockUsageSource(descriptor: ProviderRegistry.codex).suggestsTracking())
    }
}

// MARK: - Offered only with a sign of Copilot

/// A gh login is something most developers have without any Copilot plan,
/// so it alone never makes the app offer Copilot: the dashboard's invitation
/// and onboarding's card wait for the Copilot CLI or an editor plugin.
/// Settings always lists the card, so a gh-only Copilot user can still turn
/// it on by hand.
@Suite("Copilot is offered only with a sign of Copilot")
@MainActor
struct CopilotOfferTests {

    private final class Home {
        let url: URL
        let keychain = MockCopilotKeychainReader()

        init() {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("copilot-offer-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            // A gh login, as almost every developer has.
            write(".config/gh/hosts.yml", "github.com:\n    user: octocat\n")
            keychain.store(service: "gh:github.com", account: "", value: "gho_gh")
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        func write(_ path: String, _ text: String) {
            let file = url.appendingPathComponent(path)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: file)
        }

        var reader: CopilotAuthReader {
            CopilotAuthReader(home: url, keychain: keychain, binDirectories: [url.appendingPathComponent("bin").path])
        }

        @MainActor
        func store() -> ProviderUsageStore {
            ProviderUsageStore(
                source: CopilotUsageSource(reader: reader, apiClient: MockCopilotAPIClient(), sharedFile: MockProviderSharedFileService()),
                notificationService: MockNotificationService()
            )
        }
    }

    private func onboarding(_ store: ProviderUsageStore) -> OnboardingViewModel {
        OnboardingViewModel(
            tokenProvider: MockTokenProvider(),
            repository: MockUsageRepository(),
            notificationService: MockNotificationService(),
            settingsStore: SettingsStore(notificationService: MockNotificationService(), tokenProvider: MockTokenProvider()),
            codexAuthStateProvider: { .notInstalled },
            providerAuthReader: { id in id == .copilot ? store.auth : nil },
            providerSignReader: { id in id == .copilot ? store.suggestsTracking : true }
        )
    }

    @Test("gh only: signed in for the Settings card, but no invitation and no onboarding card")
    func ghOnly() async {
        let home = Home()
        let store = home.store()
        await store.detectAuthStateInBackground()

        #expect(store.auth.isTrackable)
        #expect(!store.suggestsTracking)
        // The card Settings always lists says signed in, ready to switch on.
        let summary = ProviderConnectionSummary(descriptor: ProviderRegistry.copilot, auth: store.auth)
        #expect(summary.state == .signedIn)
        #expect(!ProviderOffer.invites(auth: store.auth, suggests: store.suggestsTracking, isTracked: false))
        let vm = onboarding(store)
        #expect(!vm.offeredProviders.contains(.copilot))
        #expect(vm.offeredProviders.prefix(2) == [.claude, .codex])
        // Nothing was read out of the Keychain to decide.
        #expect(home.keychain.reads.isEmpty)
    }

    @Test("The Copilot CLI's folder, its binary or an editor plugin's file is a sign", arguments: [
        ".copilot/config.json", "bin/copilot", ".config/github-copilot/apps.json", ".config/github-copilot/hosts.json",
        ".local/share/gh/extensions/gh-copilot/manifest.yml",
    ])
    func copilotSign(path: String) async {
        let home = Home()
        home.write(path, path.hasSuffix(".json") ? "{}" : "x")
        let store = home.store()
        await store.detectAuthStateInBackground()

        #expect(store.auth.isTrackable)
        #expect(store.suggestsTracking)
        #expect(ProviderOffer.invites(auth: store.auth, suggests: store.suggestsTracking, isTracked: false))
        let vm = onboarding(store)
        #expect(vm.offeredProviders.contains(.copilot))
        #expect(vm.setupState(for: .copilot) == .ready)
        #expect(home.keychain.reads.isEmpty)
    }

    @Test("Tracking on: no invitation, the onboarding card stays, numbers flow as usual")
    func trackingOn() async {
        let home = Home()
        let store = home.store()
        store.setEnabled(true)
        await store.refresh(force: true)
        await store.detectAuthStateInBackground()

        #expect(!store.suggestsTracking)
        #expect(!ProviderOffer.invites(auth: store.auth, suggests: store.suggestsTracking, isTracked: true))
        #expect(ProviderOffer.offersSetup(provider: .copilot, auth: store.auth, suggests: store.suggestsTracking, isTracked: true))
        #expect(store.errorState == .none)
        #expect(store.windowSnapshots.map(\.id) == ["premium"])
        store.setEnabled(false)
    }
}
