import Testing
import Foundation

/// The generic store over a source that is not Codex. `CodexUsageStoreTests`
/// holds Codex's behaviour on the same store; these hold that none of it
/// depends on Codex, and that a provider without alerts sends none of
/// Codex's.
@Suite("ProviderUsageStore")
@MainActor
struct ProviderUsageStoreTests {

    private struct SUT {
        let store: ProviderUsageStore
        let source: MockUsageSource
        let notif: MockNotificationService
    }

    private func makeSUT(enabled: Bool = true) -> SUT {
        let source = MockUsageSource()
        let notif = MockNotificationService()
        let store = ProviderUsageStore(source: source, notificationService: notif)
        store.notifTogglesProvider = { Self.toggles }
        if enabled { store.setEnabled(true) }
        return SUT(store: store, source: source, notif: notif)
    }

    private static let toggles = NotificationToggles(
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

    @Test("a reading publishes its windows sorted, its plan and its limit verdict")
    func readingPopulatesState() async {
        let sut = makeSUT()
        sut.source.stubbedReading = UsageReading(payload: MockUsageSource.payload(limitReached: true), plan: "team")

        await sut.store.refresh(force: true)

        #expect(sut.store.descriptor.id == MockUsageSource.testID)
        #expect(sut.store.windowSnapshots.map(\.id) == ["session", "weekly"])
        #expect(sut.store.windowSnapshots.map(\.pct) == [42, 63])
        #expect(sut.store.plan == "team")
        #expect(sut.store.limitReached)
        #expect(sut.store.payload?.planLabel == "TEAM")
        #expect(sut.store.errorState == .none)
        #expect(sut.store.lastUpdate != nil)
    }

    @Test("a reading that names no plan falls back on the login's claim")
    func planFallsBackOnLogin() async {
        let sut = makeSUT(enabled: false)
        sut.source.stubbedAuthState = .signedIn(accountID: nil, planType: "pro", expiresAt: nil)
        sut.source.stubbedReading = UsageReading(payload: MockUsageSource.payload(), plan: "  ")
        sut.store.setEnabled(true)

        await sut.store.refresh(force: true)

        #expect(sut.store.plan == "pro")
    }

    @Test("a refused token is retried once with the one the tool just wrote")
    func retriesOnceWithRotatedToken() async {
        let sut = makeSUT()
        sut.source.stubbedErrorOnce = APIError.tokenExpired(endpoint: "/mock/usage", statusCode: 401)
        sut.source.credentialAfterInvalidate = MockUsageSource.credential("token-2")

        await sut.store.refresh(force: true)

        #expect(sut.source.fetchCredentials.map { $0.material as? String } == ["token-1", "token-2"])
        #expect(sut.store.errorState == .none)
    }

    @Test("a refused token with nothing newer on disk is not called again")
    func refusedTokenWithoutRotation() async {
        let sut = makeSUT()
        sut.source.stubbedError = APIError.tokenExpired(endpoint: "/mock/usage", statusCode: 401)

        await sut.store.refresh(force: true)

        #expect(sut.source.fetchCredentials.count == 1)
        #expect(sut.store.errorState == .tokenUnavailable)
        #expect(sut.store.lastAPIError?.httpStatusCode == 401)
    }

    @Test("a failure that is not an API error names the source's endpoint")
    func plainFailureNamesEndpoint() async {
        let sut = makeSUT()
        sut.source.stubbedError = URLError(.notConnectedToInternet)

        await sut.store.refresh(force: true)

        #expect(sut.store.errorState == .networkError)
        #expect(sut.store.lastAPIError?.endpoint == "/mock/usage")
        #expect(sut.store.hasNoNumbers)
    }

    @Test("an expired login is reported without a request")
    func expiredLoginSkipsRequest() async {
        let sut = makeSUT()
        sut.source.credential = MockUsageSource.credential("old", expiresAt: Date().addingTimeInterval(-60))

        await sut.store.refresh(force: true)

        #expect(sut.source.fetchCredentials.isEmpty)
        #expect(sut.store.errorState == .tokenUnavailable)
    }

    @Test("an answer that comes back after the switch went off writes nothing and clears the cache")
    func disableDuringFetch() async {
        let sut = makeSUT()
        sut.source.onFetch = { sut.store.setEnabled(false) }

        await sut.store.refresh(force: true)

        #expect(sut.store.windowSnapshots.isEmpty)
        #expect(sut.store.lastReading == nil)
        #expect(sut.source.clearCacheCount == 1)
        #expect(sut.source.setCacheEnabledCalls == [true, false])
    }

    @Test("the cached reading shows before the first answer, dated by its fetch")
    func cachedReadingShowsFirst() {
        let sut = makeSUT(enabled: false)
        let fetched = Date(timeIntervalSince1970: 1_789_000_000)
        sut.source.cached = CachedUsageReading(reading: UsageReading(payload: MockUsageSource.payload(weeklyUsed: 18)), fetchDate: fetched)

        sut.store.setEnabled(true)

        #expect(sut.store.windowSnapshots.last?.pct == 18)
        #expect(sut.store.lastUpdate == fetched)
    }

    @Test("the pacing margin reaches the widget cache while the provider is on")
    func marginReachesCache() {
        let sut = makeSUT()
        sut.store.pacingMargin = 25
        #expect(sut.source.cachePacingMargin == 25)
    }

    @Test("a provider other than Codex alerts under its own id, never Codex's")
    func noCodexAlertsForAnotherProvider() async {
        let sut = makeSUT()
        await sut.store.refresh(force: true)
        sut.source.stubbedError = APIError.tokenExpired(endpoint: "/mock/usage", statusCode: 401)
        await sut.store.refresh(force: true)
        sut.store.refreshNotificationSettings()
        sut.store.setEnabled(false)

        #expect(sut.notif.codexEvaluations.isEmpty)
        #expect(sut.notif.codexTokenExpiredFires == 0)
        #expect(sut.notif.codexRemindersCancelled == 0)
        // The store asks for every provider; the service decides from the
        // descriptor what, if anything, goes out.
        #expect(!sut.notif.providerEvaluations.isEmpty)
        #expect(sut.notif.providerEvaluations.allSatisfy { $0.provider == MockUsageSource.testID })
        #expect(sut.notif.providerTokenExpiredFires == [MockUsageSource.testID])
        #expect(sut.notif.providerRemindersCancelled == [MockUsageSource.testID])
    }

    @Test("Codex's typed accessors read empty on another provider's store")
    func codexAccessorsReadEmpty() async {
        let sut = makeSUT()
        await sut.store.refresh(force: true)

        #expect(sut.store.lastUsage == nil)
        #expect(sut.store.credits == nil)
        #expect(sut.store.additionalLimits.isEmpty)
        // The windows still convert: their cadence maps onto Codex's kinds.
        #expect(sut.store.windows.map(\.kind) == [.session, .weekly])
    }

    @Test("a rotated login clears the backoff and asks for a forced refresh")
    func rotationClearsBackoff() async {
        let sut = makeSUT()
        sut.source.stubbedError = APIError.rateLimited(retryAfter: nil, retryAfterRaw: nil, endpoint: "/mock/usage")
        await sut.store.refresh(force: true)
        #expect(sut.store.retryAfterDate != nil)
        sut.source.credentialsChangedResult = true

        #expect(sut.store.reconcileCredentialsIfChanged())
        #expect(sut.store.retryAfterDate == nil)
        #expect(sut.store.currentSpeed == .fast)
    }
}

@Suite("ProvidersStore")
@MainActor
struct ProvidersStoreTests {

    @Test("holds Codex's store under its id, in registry order")
    func holdsCodex() {
        let codex = ProviderUsageStore(source: MockUsageSource(descriptor: ProviderRegistry.codex), notificationService: MockNotificationService())
        let providers = ProvidersStore(codex: codex)

        #expect(providers.codex === codex)
        #expect(providers.store(for: .codex) === codex)
        #expect(providers.store(for: .claude) == nil)
        #expect(providers.orderedStores.map(\.descriptor.id) == [.codex])
    }
}

@Suite("CodexUsageSource")
struct CodexUsageSourceTests {

    private func makeSource(
        credentials: CodexCredentials? = CodexFixtures.credentials()
    ) -> (CodexUsageSource, MockCodexUsageRepository, MockCodexTokenProvider, MockCodexSharedFileService) {
        let repo = MockCodexUsageRepository()
        let tokens = MockCodexTokenProvider()
        tokens.credentials = credentials
        let file = MockCodexSharedFileService()
        return (CodexUsageSource(repository: repo, tokenProvider: tokens, sharedFileService: file), repo, tokens, file)
    }

    @Test("a credential carries a digest of the token, never the token itself")
    func credentialIdentityIsDigest() throws {
        let (source, _, _, _) = makeSource(credentials: CodexFixtures.credentials(accessToken: "secret-token", expiresAt: Date(timeIntervalSince1970: 1_800_000_000)))
        let credential = try #require(source.currentCredential())

        #expect(credential.identity != "secret-token")
        #expect(!credential.identity.contains("secret-token"))
        #expect(credential.identity == UsageCredential.identity(ofToken: "secret-token"))
        #expect(credential.expiresAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(UsageCredential.identity(ofToken: "other") != credential.identity)
    }

    @Test("a fetch calls the repository with the credential's login and adapts its answer")
    func fetchAdaptsAnswer() async throws {
        let (source, repo, _, _) = makeSource()
        let credential = try #require(source.currentCredential())

        let reading = try await source.fetch(with: credential, proxy: nil)

        #expect(repo.credentialsSeen == [CodexFixtures.credentials()])
        #expect(reading.plan == "plus")
        #expect(reading.payload == ProviderPayload(codex: repo.stubbedUsage))
        #expect((reading.raw as? CodexUsageResponse) == repo.stubbedUsage)
    }

    @Test("the auth state maps Codex's states onto the neutral ones")
    func authStateMaps() {
        let (source, _, tokens, _) = makeSource()
        tokens.stubbedAuthState = .apiKeyOnly
        #expect(source.authState() == .untrackableLogin(kind: ProviderAuthState.codexAPIKeyLogin))
        tokens.stubbedAuthState = .chatgpt(accountId: "a", planType: "pro", expiresAt: nil)
        #expect(source.authState() == .signedIn(accountID: "a", planType: "pro", expiresAt: nil))
    }

    @Test("the connection check without a login says so, with no call")
    func testConnectionWithoutLogin() async {
        let (source, _, _, _) = makeSource(credentials: nil)
        let result = await source.testConnection(proxy: nil)
        #expect(!result.success)
        #expect(result.message == String(localized: "codex.error.notLoggedIn"))
    }

    @Test("the widget cache goes through Codex's own file service")
    func cacheGoesThroughFileService() {
        let (source, _, _, file) = makeSource()
        let usage = CodexFixtures.decode(CodexFixtures.proliteJSON)
        file._cachedUsage = CachedCodexUsage(usage: usage, fetchDate: Date(timeIntervalSince1970: 1_789_000_000))

        let cached = source.cachedReading()
        source.setCacheEnabled(true)
        source.setCachePacingMargin(25)
        source.clearCache()

        #expect(cached?.fetchDate == Date(timeIntervalSince1970: 1_789_000_000))
        #expect(cached?.reading.payload == ProviderPayload(codex: usage))
        #expect(file.updateEnabledCalls == [true])
        #expect(file.pacingMargin == 25)
        #expect(file.clearCallCount == 1)
    }

    @Test("the login file and the transcript folders sit in Codex's home")
    func paths() {
        let (source, _, _, _) = makeSource()
        #expect(source.watchedPaths == [URL(fileURLWithPath: "/tmp/mock-codex/auth.json")])
        #expect(source.transcriptRoots.map(\.lastPathComponent) == ["sessions", "archived_sessions"])
        #expect(source.descriptor.id == .codex)
    }
}

@Suite("Codex on the generic store")
@MainActor
struct CodexOnProviderUsageStoreTests {

    @Test("the Codex store's windows are the ones CodexWindowResolver gives", arguments: [
        CodexFixtures.plusJSON, CodexFixtures.proliteJSON, CodexFixtures.promaxJSON,
        CodexFixtures.monthlyWindowJSON, CodexFixtures.limitReachedJSON, CodexFixtures.apiKeyJSON,
    ])
    func windowsMatchCodexResolver(_ json: String) async {
        let usage = CodexFixtures.decode(json)
        let repo = MockCodexUsageRepository()
        repo.stubbedUsage = usage
        let tokens = MockCodexTokenProvider()
        tokens.credentials = CodexFixtures.credentials()
        let store = CodexUsageStore(
            repository: repo, tokenProvider: tokens,
            sharedFileService: MockCodexSharedFileService(), notificationService: MockNotificationService()
        )
        store.setEnabled(true)
        await store.refresh(force: true)

        let expected = CodexWindowResolver.windows(in: usage)
        #expect(store.windows.map(\.kind) == expected.map(\.kind))
        #expect(store.windows.map(\.pct) == expected.map(\.pct))
        #expect(store.windows.map(\.utilization) == expected.map(\.utilization))
        #expect(store.windows.map(\.resetDate) == expected.map(\.resetDate))
        #expect(store.windows.map(\.windowDuration) == expected.map(\.windowDuration))
        #expect(store.windows.map(\.isIdle) == expected.map(\.isIdle))
        #expect(store.windows.map(\.absoluteReset) == expected.map(\.absoluteReset))
        #expect(store.windows.map(\.label) == expected.map(\.label))
        #expect(store.lastUsage == usage)
        #expect(store.credits == usage.credits)
        #expect(store.additionalLimits == usage.additionalRateLimits)
        #expect(store.limitReached == usage.isLimitReached)
        store.setEnabled(false)
    }
}

/// Every look at a provider's login runs off the main actor: a source may
/// run `/usr/bin/security` (GitHub Copilot's gh item), which can take
/// seconds, and the UI must not freeze meanwhile. The generation counter
/// still holds across the read.
@Suite("ProviderUsageStore reads the login off the main actor")
@MainActor
struct ProviderUsageStoreOffMainTests {

    private func makeStore(delay: TimeInterval) -> (ProviderUsageStore, MockUsageSource) {
        let source = MockUsageSource()
        source.readDelay = delay
        let store = ProviderUsageStore(source: source, notificationService: MockNotificationService())
        return (store, source)
    }

    /// Waits on the main actor, sleeping, until `done` or two seconds.
    private func wait(until done: () -> Bool) async {
        for _ in 0..<200 where !done() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("a slow login read never blocks the main actor")
    func slowReadDoesNotBlock() async {
        let (store, source) = makeStore(delay: 0.5)

        let before = Date()
        store.setEnabled(true)
        #expect(Date().timeIntervalSince(before) < 0.25, "setEnabled waited on the login")

        // While the read sleeps, the main actor keeps running: a short
        // sleep here comes back on time instead of after the read.
        let tick = Date()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(Date().timeIntervalSince(tick) < 0.35, "the main actor was held by the read")
        #expect(source.fetchCredentials.isEmpty)

        await wait { store.lastUpdate != nil }
        #expect(store.errorState == .none)
        #expect(store.hasConfig)
        #expect(source.fetchCredentials.count == 1)
        #expect(!source.readsOnMainThread.isEmpty)
        #expect(source.readsOnMainThread.allSatisfy { !$0 }, "a login read ran on the main thread")
        store.setEnabled(false)
    }

    @Test("a read that comes back after the provider was stopped writes nothing")
    func stopDuringRead() async {
        let (store, source) = makeStore(delay: 0.3)
        store.setEnabled(true)
        try? await Task.sleep(for: .milliseconds(50))
        store.setEnabled(false)

        try? await Task.sleep(for: .milliseconds(600))
        #expect(!store.isEnabled)
        #expect(source.fetchCredentials.isEmpty)
        #expect(store.lastUpdate == nil)
        #expect(!store.hasConfig)
        #expect(store.windowSnapshots.isEmpty)
    }

    @Test("a login changed during the read starts a fresh refresh rather than losing it")
    func authChangeDuringRead() async {
        let (store, source) = makeStore(delay: 0.2)
        store.setEnabled(true)
        try? await Task.sleep(for: .milliseconds(50))
        source.credential = MockUsageSource.credential("token-2")
        store.handleAuthChange()
        // The refresh the watcher asks for gives way to the read in flight.
        await store.refresh(force: true)

        await wait { store.lastUpdate != nil }
        #expect(source.fetchCredentials.map { $0.material as? String } == ["token-2"])
        #expect(source.readsOnMainThread.allSatisfy { !$0 })
        store.setEnabled(false)
    }

    @Test("the tick's rotation check and the wizard's detection read off the main actor too")
    func reconcileAndDetectOffMain() async {
        let (store, source) = makeStore(delay: 0.05)
        source.credentialsChangedResult = true
        source.stubbedAuthState = .noCredentials

        #expect(await store.reconcileCredentialsInBackground())
        #expect(store.currentSpeed == .fast)
        #expect(await store.detectAuthStateInBackground() == .noCredentials)
        #expect(store.auth == .noCredentials)
        #expect(source.readsOnMainThread.allSatisfy { !$0 })
    }
}
