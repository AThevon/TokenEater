import Foundation

/// GitHub Copilot as a `UsageSource`.
///
/// `CopilotAuthReader` finds the login (gh's Keychain item through
/// `/usr/bin/security`, gh's `hosts.yml`, the editor plugins' files, the
/// Copilot CLI's plain-text config), `CopilotAPIClient` calls
/// `copilot_internal/user`, and the answer is mapped onto the neutral payload
/// (`CopilotUsageResponse.payload()`): the monthly premium requests or AI
/// credits, the Free plan's chat and completions, no gauge for an unlimited
/// quota. The widget's cache is `provider-copilot.json`.
///
/// The login is read on a cache miss only. The refresh tick asks the reader
/// for a fingerprint built from Keychain attributes and file dates, and reads
/// the secret again only when that changed, so a tick never spawns
/// `security`. Nothing here writes or refreshes a token, and the account
/// name GitHub returns (`login`) is never decoded.
final class CopilotUsageSource: UsageSource, @unchecked Sendable {

    // MARK: - Properties

    private let reader: CopilotAuthReaderProtocol
    private let apiClient: CopilotAPIClientProtocol
    private let sharedFile: ProviderSharedFileServiceProtocol

    private let lock = NSLock()
    private var cached: CopilotCredentials?
    private var lastFingerprint: String?

    // MARK: - Initializers

    init(
        reader: CopilotAuthReaderProtocol = CopilotAuthReader(),
        apiClient: CopilotAPIClientProtocol = CopilotAPIClient(),
        sharedFile: ProviderSharedFileServiceProtocol? = nil
    ) {
        self.reader = reader
        self.apiClient = apiClient
        self.sharedFile = sharedFile ?? ProviderSharedFileService(fileName: ProviderRegistry.copilot.storage.sharedFile)
    }

    // MARK: - UsageSource

    var descriptor: ProviderDescriptor { ProviderRegistry.copilot }

    func authState() -> ProviderAuthState {
        reader.authState()
    }

    func currentCredential() -> UsageCredential? {
        lock.lock()
        if let cached {
            lock.unlock()
            return Self.credential(cached)
        }
        lock.unlock()
        let fingerprint = reader.fingerprint()
        let fresh = reader.readCredentials()
        lock.lock()
        cached = fresh
        lastFingerprint = fingerprint
        lock.unlock()
        return fresh.map(Self.credential)
    }

    func invalidateCredentials() {
        lock.lock()
        cached = nil
        lock.unlock()
    }

    /// True only when a usable token replaced another one. A first read and
    /// a read that found nothing both answer false, so a working token is
    /// never dropped because a file was mid-write.
    func credentialsChanged() -> Bool {
        let fingerprint = reader.fingerprint()
        lock.lock()
        let unchanged = fingerprint == lastFingerprint
        lastFingerprint = fingerprint
        lock.unlock()
        guard !unchanged, let fresh = reader.readCredentials() else { return false }
        lock.lock()
        defer { lock.unlock() }
        let previous = cached
        cached = fresh
        guard let previous else { return false }
        return previous.token != fresh.token || previous.host != fresh.host
    }

    var watchedPaths: [URL] { reader.watchedPaths }

    /// Only a Copilot-specific tool: a gh login alone is shared by every
    /// GitHub user, most of whom have no Copilot plan to track.
    func suggestsTracking() -> Bool { reader.hasCopilotSign() }

    func fetch(with credential: UsageCredential, proxy: ProxyConfig?) async throws -> UsageReading {
        guard let credentials = credential.material as? CopilotCredentials else { throw APIError.noToken }
        let usage = try await apiClient.fetchUsage(credentials: credentials, proxyConfig: proxy)
        let reading = Self.reading(from: usage)
        sharedFile.update(reading: ProviderCachedReading(
            payload: reading.payload,
            plan: reading.plan,
            fetchDate: Date(),
            measuredAt: nil,
            staleAfter: nil
        ))
        return reading
    }

    func testConnection(proxy: ProxyConfig?) async -> ConnectionTestResult {
        guard let credential = currentCredential(),
              let credentials = credential.material as? CopilotCredentials else {
            return ConnectionTestResult(success: false, message: Self.noLoginMessage(for: reader.authState()))
        }
        if credentials.isExpired() {
            return ConnectionTestResult(success: false, message: Self.refusedMessage(for: credentials))
        }
        do {
            let usage = try await apiClient.fetchUsage(credentials: credentials, proxyConfig: proxy)
            return ConnectionTestResult(success: true, message: Self.summary(of: usage))
        } catch let error as APIError {
            switch error {
            case .rateLimited:
                return ConnectionTestResult(success: true, message: String(localized: "test.ratelimited"))
            case .tokenExpired:
                return ConnectionTestResult(success: false, message: Self.refusedMessage(for: credentials))
            default:
                return ConnectionTestResult(success: false, message: error.localizedDescription)
            }
        } catch let problem as UsageSourceProblem {
            return ConnectionTestResult(success: false, message: problem.message)
        } catch {
            return ConnectionTestResult(success: false, message: error.localizedDescription)
        }
    }

    var usageEndpoint: String { CopilotAPIClient.endpointPath }

    func cachedReading() -> CachedUsageReading? {
        guard let cached = sharedFile.cachedReading else { return nil }
        return CachedUsageReading(
            reading: UsageReading(payload: cached.payload, plan: cached.plan),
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

    /// Copilot keeps no transcripts the app can read.
    var transcriptRoots: [URL] { [] }

    // MARK: - Pieces

    static func reading(from usage: CopilotUsageResponse, now: Date = Date()) -> UsageReading {
        UsageReading(
            payload: usage.payload(now: now),
            plan: CopilotUsageResponse.planName(usage.copilotPlan),
            raw: usage
        )
    }

    private static func credential(_ credentials: CopilotCredentials) -> UsageCredential {
        UsageCredential(
            identity: UsageCredential.identity(ofToken: credentials.host + "\n" + credentials.token),
            expiresAt: credentials.expiresAt,
            material: credentials
        )
    }

    /// What the Settings check says when no login could be read.
    static func noLoginMessage(for auth: ProviderAuthState) -> String {
        if case .untrackableLogin(let kind) = auth, kind == CopilotAuthReader.classicTokenLogin {
            return CopilotText.localized(
                "copilot.error.classicToken",
                "Only a classic personal access token was found, and GitHub refuses those for Copilot usage. Run gh auth login."
            )
        }
        return CopilotText.localized("copilot.error.notLoggedIn", "No GitHub Copilot login found. Run gh auth login.")
    }

    /// GitHub turned the login down: say where it was read and what renews
    /// it, since the tool that wrote it is the one that can sign in again.
    static func refusedMessage(for credentials: CopilotCredentials) -> String {
        if let command = credentials.source.renewCommand {
            return String(
                format: CopilotText.localized("copilot.test.refused", "GitHub refused the login read from %1$@. Run %2$@ to sign in again."),
                credentials.source.place, command
            )
        }
        return String(
            format: CopilotText.localized("copilot.test.refused.editor", "GitHub refused the login read from %@. Sign in to Copilot again from your editor."),
            credentials.source.place
        )
    }

    /// "Connected, AI credits at 21%", or that the plan meters nothing.
    static func summary(of usage: CopilotUsageResponse) -> String {
        let payload = usage.payload()
        if usage.subscriptionEnded {
            return CopilotText.localized("copilot.fact.subscriptionEnded", "Subscription ended")
        }
        guard let first = payload.windows.first else {
            return CopilotText.localized("copilot.test.unlimited", "Connected. Your plan has no monthly limit to track.")
        }
        return String(
            format: CopilotText.localized("copilot.test.success", "Connected, %1$@ at %2$d%%"),
            first.title ?? "", first.pct
        )
    }
}
