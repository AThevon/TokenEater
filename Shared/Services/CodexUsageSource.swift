import Foundation

/// Codex as a `UsageSource`: the existing Codex services behind the generic
/// contract, with nothing about them changed.
///
/// `CodexTokenProvider` (over `CodexAuthReader`) reads `auth.json`,
/// `CodexUsageRepository` calls the usage endpoint through `CodexAPIClient`
/// and writes `codex.json`, and `CodexSharedFileService` holds the switch,
/// the margin and the cached reading the widget reads. None of them touches
/// the Keychain.
final class CodexUsageSource: UsageSource, @unchecked Sendable {

    // MARK: - Private Properties

    private let repository: CodexUsageRepositoryProtocol
    private let tokenProvider: CodexTokenProviderProtocol
    private let sharedFileService: CodexSharedFileServiceProtocol

    // MARK: - Initializers

    /// The defaults are the ones `CodexUsageStore` always used: the
    /// repository writes through a file service of its own, a second
    /// instance over the same `codex.json`, which its read-modify-write
    /// keeps consistent.
    init(
        repository: CodexUsageRepositoryProtocol = CodexUsageRepository(apiClient: CodexAPIClient()),
        tokenProvider: CodexTokenProviderProtocol = CodexTokenProvider(),
        sharedFileService: CodexSharedFileServiceProtocol = CodexSharedFileService()
    ) {
        self.repository = repository
        self.tokenProvider = tokenProvider
        self.sharedFileService = sharedFileService
    }

    // MARK: - UsageSource

    var descriptor: ProviderDescriptor { ProviderRegistry.codex }

    func authState() -> ProviderAuthState {
        ProviderAuthState(codex: tokenProvider.authState)
    }

    func currentCredential() -> UsageCredential? {
        tokenProvider.currentCredentials().map(Self.credential)
    }

    func invalidateCredentials() {
        tokenProvider.invalidate()
    }

    func credentialsChanged() -> Bool {
        tokenProvider.refreshIfChanged()
    }

    var watchedPaths: [URL] { [tokenProvider.authFileURL] }

    func fetch(with credential: UsageCredential, proxy: ProxyConfig?) async throws -> UsageReading {
        guard let credentials = credential.material as? CodexCredentials else {
            throw APIError.noToken
        }
        let usage = try await repository.refreshUsage(credentials: credentials, proxyConfig: proxy)
        return UsageReading(codex: usage)
    }

    func testConnection(proxy: ProxyConfig?) async -> ConnectionTestResult {
        guard let credentials = tokenProvider.currentCredentials() else {
            return ConnectionTestResult(success: false, message: String(localized: "codex.error.notLoggedIn"))
        }
        return await repository.testConnection(credentials: credentials, proxyConfig: proxy)
    }

    var usageEndpoint: String { "/backend-api/wham/usage" }

    func cachedReading() -> CachedUsageReading? {
        sharedFileService.cachedUsage.map {
            CachedUsageReading(reading: UsageReading(codex: $0.usage), fetchDate: $0.fetchDate)
        }
    }

    func invalidateCache() {
        sharedFileService.invalidateCache()
    }

    func setCacheEnabled(_ enabled: Bool) {
        sharedFileService.updateEnabled(enabled)
    }

    func setCachePacingMargin(_ margin: Double) {
        sharedFileService.updatePacingMargin(margin)
    }

    func clearCache() {
        sharedFileService.clear()
    }

    var transcriptRoots: [URL] {
        let home = tokenProvider.codexHomeURL
        return [home.appendingPathComponent("sessions"), home.appendingPathComponent("archived_sessions")]
    }

    // MARK: - Private Methods

    private static func credential(_ credentials: CodexCredentials) -> UsageCredential {
        UsageCredential(
            identity: UsageCredential.identity(ofToken: credentials.accessToken),
            expiresAt: credentials.expiresAt,
            material: credentials
        )
    }
}

extension UsageReading {
    /// One Codex answer: the neutral payload, the plan as Codex spells it,
    /// and the response itself for the screens that still read it.
    init(codex usage: CodexUsageResponse) {
        self.init(payload: ProviderPayload(codex: usage), plan: usage.planType, raw: usage)
    }
}
