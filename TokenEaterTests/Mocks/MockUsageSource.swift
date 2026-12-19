import Foundation

/// A `UsageSource` whose login, answers and cache a test sets by hand. The
/// provider is a made-up one by default, so a test proves the store needs
/// nothing of Codex.
final class MockUsageSource: UsageSource, @unchecked Sendable {
    static let testID = ProviderID(rawValue: "test-source")!

    static let testDescriptor = ProviderDescriptor(
        id: testID,
        displayNameKey: "provider.test-source.name",
        fallbackName: "Test",
        glyph: .rosette,
        capabilities: [:],
        windowPolicy: .classifiedByDuration,
        setup: ProviderSetup(loginCommand: "test login", helpURL: nil),
        storage: .namespaced(testID)
    )

    var descriptor: ProviderDescriptor

    var stubbedAuthState: ProviderAuthState = .signedIn(accountID: nil, planType: nil, expiresAt: nil)
    var credential: UsageCredential? = MockUsageSource.credential("token-1")
    /// Handed out by the next `invalidateCredentials()`, to model the tool
    /// rotating the token underneath the store.
    var credentialAfterInvalidate: UsageCredential?
    var credentialsChangedResult = false

    var stubbedReading = UsageReading(payload: MockUsageSource.payload())
    var stubbedError: Error?
    /// Consumed by the first fetch, so a test can fail once then succeed.
    var stubbedErrorOnce: Error?
    var stubbedTestResult = ConnectionTestResult(success: true, message: "OK")
    var onFetch: (() async -> Void)?

    var cached: CachedUsageReading?
    var cacheEnabled = false
    var cachePacingMargin: Double = 10

    private(set) var fetchCredentials: [UsageCredential] = []
    private(set) var invalidateCount = 0
    private(set) var setCacheEnabledCalls: [Bool] = []
    private(set) var clearCacheCount = 0

    init(descriptor: ProviderDescriptor = MockUsageSource.testDescriptor) {
        self.descriptor = descriptor
    }

    /// How long every look at the login takes (`authState()`,
    /// `currentCredential()`, `credentialsChanged()`), to model a slow
    /// `/usr/bin/security`.
    var readDelay: TimeInterval = 0
    private let readLock = NSLock()
    private var _readsOnMainThread: [Bool] = []
    /// For each look at the login, whether it ran on the main thread.
    var readsOnMainThread: [Bool] {
        readLock.lock()
        defer { readLock.unlock() }
        return _readsOnMainThread
    }

    private func noteRead() {
        readLock.lock()
        _readsOnMainThread.append(Thread.isMainThread)
        readLock.unlock()
        if readDelay > 0 { Thread.sleep(forTimeInterval: readDelay) }
    }

    func authState() -> ProviderAuthState {
        noteRead()
        return stubbedAuthState
    }

    func currentCredential() -> UsageCredential? {
        noteRead()
        return credential
    }

    func invalidateCredentials() {
        invalidateCount += 1
        if let credentialAfterInvalidate {
            credential = credentialAfterInvalidate
            self.credentialAfterInvalidate = nil
        }
    }

    func credentialsChanged() -> Bool {
        noteRead()
        return credentialsChangedResult
    }

    var watchedPaths: [URL] { [URL(fileURLWithPath: "/tmp/mock-source/login.json")] }

    func fetch(with credential: UsageCredential, proxy: ProxyConfig?) async throws -> UsageReading {
        fetchCredentials.append(credential)
        await onFetch?()
        if let once = stubbedErrorOnce {
            stubbedErrorOnce = nil
            throw once
        }
        if let stubbedError { throw stubbedError }
        cached = CachedUsageReading(reading: stubbedReading, fetchDate: Date())
        return stubbedReading
    }

    func testConnection(proxy: ProxyConfig?) async -> ConnectionTestResult { stubbedTestResult }

    var usageEndpoint: String { "/mock/usage" }

    func cachedReading() -> CachedUsageReading? { cached }

    func invalidateCache() {}

    func setCacheEnabled(_ enabled: Bool) {
        setCacheEnabledCalls.append(enabled)
        cacheEnabled = enabled
        if !enabled { cached = nil }
    }

    func setCachePacingMargin(_ margin: Double) { cachePacingMargin = margin }

    func clearCache() {
        clearCacheCount += 1
        cached = nil
    }

    var stubbedTranscriptRoots: [URL] = []
    var stubbedTranscriptFormat: TranscriptFormat?

    var transcriptRoots: [URL] { stubbedTranscriptRoots }
    var transcriptFormat: TranscriptFormat? { stubbedTranscriptFormat }

    // MARK: - Builders

    static func credential(_ token: String, expiresAt: Date? = nil) -> UsageCredential {
        UsageCredential(identity: UsageCredential.identity(ofToken: token), expiresAt: expiresAt, material: token)
    }

    /// A 5 h window and a weekly one, weekly first, as a source may list them.
    static func payload(
        sessionUsed: Double = 42,
        weeklyUsed: Double = 63,
        limitReached: Bool = false,
        now: Date = Date()
    ) -> ProviderPayload {
        ProviderPayload(
            windows: [
                ProviderWindow(id: "weekly", usedPercent: weeklyUsed, resetsAt: now.addingTimeInterval(300_000), duration: 604_800),
                ProviderWindow(id: "session", usedPercent: sessionUsed, resetsAt: now.addingTimeInterval(9_000), duration: 18_000),
            ],
            planLabel: "TEAM",
            limitReached: limitReached
        )
    }
}
