import Foundation

/// Which of Gemini's two ways in a reading came through.
enum GeminiSourceKind: String, Equatable, Sendable {
    /// `agy usage --json`: a personal Google account signed in to the
    /// Antigravity CLI. 5-hour and weekly windows per model family.
    case antigravity
    /// Gemini CLI's login and Code Assist's quota call: a Standard or
    /// Enterprise licence. A daily window per model.
    case codeAssist

    var displayName: String {
        switch self {
        case .antigravity: return GeminiText.get("gemini.source.antigravity", "Antigravity")
        case .codeAssist: return GeminiText.get("gemini.source.codeAssist", "Gemini CLI (Code Assist)")
        }
    }
}

/// Gemini as a `UsageSource`, over its two ways in, picked on their own:
///
/// 1. **Antigravity** when `agy` is installed and has not just said it
///    cannot report (signed out, an API key, too old). The source runs
///    `agy usage --json` (`ProcessRunner`: stdin closed, no browser, auto
///    update off, a timeout, off the main thread) at most once a minute and
///    never faster than the store's regular tick, since the store never
///    switches a local source to its fast poll (`readsLocally`).
/// 2. **Code Assist** when Gemini CLI's login file exists
///    (`~/.gemini/oauth_creds.json`, read silently): `loadCodeAssist` then
///    `retrieveUserQuota`, and only while the token's `expiry_date` is in
///    the future. The token is never refreshed: Gemini CLI renews it when
///    it runs, an hour at a time, so a lapsed one is routine. The store
///    keeps the last numbers, calm for an hour then greyed and dated, the
///    notice says to run `gemini` once (`expiredLoginHint`), and no alert
///    fires (`sendsLoginAlerts`).
///
/// A run of agy that ends in a login problem while a Code Assist login sits
/// next to it falls through to Code Assist in the same refresh, and agy is
/// asked again an hour later, or when the user checks the connection.
/// Nothing here reads the Keychain, and nothing names the account.
final class GeminiUsageSource: UsageSource, @unchecked Sendable {

    /// The Google Cloud project a Standard or Enterprise licence bills its
    /// quota to, set on the Gemini card. A GUI app does not see the shell's
    /// `GOOGLE_CLOUD_PROJECT`.
    static let cloudProjectKey = "provider.gemini.cloudProject"

    /// How long agy's login problem is believed before agy is asked again.
    static let antigravityRetryDelay: TimeInterval = 3600
    /// The shortest gap between two runs of agy, whatever asks.
    static let antigravityMinimumGap: TimeInterval = 60
    static let antigravityTimeout: TimeInterval = 60

    // MARK: - Dependencies

    private let loginReader: GeminiLoginReaderProtocol
    private let runner: ProcessRunnerProtocol
    private let client: CodeAssistAPIClientProtocol
    private let sharedFile: ProviderSharedFileServiceProtocol
    private let cloudProject: @Sendable () -> String?
    private let now: @Sendable () -> Date

    // MARK: - State

    private struct AntigravityRun {
        let at: Date
        let outcome: AntigravityOutcome
    }

    private struct CodeAssistContext {
        let tokenIdentity: String
        let configuredProject: String?
        let project: String
        let plan: String?
        let refusesClient: Bool
    }

    private let lock = NSLock()
    private var lastRun: AntigravityRun?
    private var cachedLogin: GeminiCLILogin?
    private var context: CodeAssistContext?
    private var refusal: CodeAssistRefusal?
    /// The token and project setting the refusal was given for: asking
    /// again with the same ones would only hear it again.
    private var refusedFor: (identity: String, project: String?)?
    private var lastIdentity: String?
    /// The way in the last look at the login picked, so the words the
    /// screens read on the main actor (`loginCommand`, the card's source
    /// line) never touch the disk.
    private var knownSource: GeminiSourceKind?

    // MARK: - Initializers

    init(
        loginReader: GeminiLoginReaderProtocol = GeminiLoginReader(),
        runner: ProcessRunnerProtocol = ProcessRunner(),
        client: CodeAssistAPIClientProtocol = CodeAssistAPIClient(),
        sharedFile: ProviderSharedFileServiceProtocol? = nil,
        cloudProject: @escaping @Sendable () -> String? = { GeminiUsageSource.storedCloudProject() },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.loginReader = loginReader
        self.runner = runner
        self.client = client
        self.sharedFile = sharedFile ?? ProviderSharedFileService(fileName: ProviderRegistry.gemini.storage.sharedFile)
        self.cloudProject = cloudProject
        self.now = now
    }

    // MARK: - Settings

    /// The project set on the card, trimmed; nil when none is.
    static func storedCloudProject(_ defaults: UserDefaults = .standard) -> String? {
        let value = defaults.string(forKey: cloudProjectKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    static func storeCloudProject(_ project: String?, _ defaults: UserDefaults = .standard) {
        let value = project?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.isEmpty {
            defaults.removeObject(forKey: cloudProjectKey)
        } else {
            defaults.set(value, forKey: cloudProjectKey)
        }
    }

    // MARK: - Which source

    /// The way in the next refresh takes, nil when neither is on this Mac.
    /// Looks at the disk (file attributes, the login file): the store calls
    /// it off the main actor, through `authState()` and `currentCredential()`.
    func activeSource() -> GeminiSourceKind? {
        let kind = resolveSource()
        lock.lock()
        knownSource = kind
        lock.unlock()
        return kind
    }

    /// What the last look at the login found, from memory only: safe on the
    /// main actor. Nil until the store first read the login.
    var lastKnownSource: GeminiSourceKind? {
        lock.lock(); defer { lock.unlock() }
        return knownSource
    }

    private func resolveSource() -> GeminiSourceKind? {
        let hasAgy = loginReader.antigravityExecutable() != nil
        if hasAgy, !antigravityRecentlyUnusable() { return .antigravity }
        if login() != nil { return .codeAssist }
        return hasAgy ? .antigravity : nil
    }

    /// True while agy's last answer was a login problem, for an hour.
    private func antigravityRecentlyUnusable() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let lastRun, case .failed(let failure) = lastRun.outcome, failure.isLoginProblem else { return false }
        return now().timeIntervalSince(lastRun.at) < Self.antigravityRetryDelay
    }

    private var antigravityFailure: AntigravityFailure? {
        lock.lock(); defer { lock.unlock() }
        guard let lastRun, case .failed(let failure) = lastRun.outcome else { return nil }
        return failure
    }

    private func login() -> GeminiCLILogin? {
        lock.lock()
        if let cachedLogin {
            lock.unlock()
            return cachedLogin
        }
        lock.unlock()
        let fresh = loginReader.cliLogin()
        lock.lock()
        cachedLogin = fresh
        lock.unlock()
        return fresh
    }

    // MARK: - UsageSource

    var descriptor: ProviderDescriptor { ProviderRegistry.gemini }

    func authState() -> ProviderAuthState {
        switch activeSource() {
        case .antigravity:
            switch antigravityFailure {
            case .signedOut?: return .noCredentials
            case .apiKey?: return .untrackableLogin(kind: "apiKey")
            default: return .signedIn(accountID: nil, planType: nil, expiresAt: nil)
            }
        case .codeAssist:
            if currentRefusal == .personalAccount { return .untrackableLogin(kind: "personal") }
            let login = login()
            return .signedIn(accountID: nil, planType: currentPlan, expiresAt: login?.expiresAt ?? .distantPast)
        case nil:
            return loginReader.hasGeminiFolder() ? .noCredentials : .notInstalled
        }
    }

    func currentCredential() -> UsageCredential? {
        switch activeSource() {
        case .antigravity:
            guard let executable = loginReader.antigravityExecutable() else { return nil }
            return UsageCredential(identity: "agy:" + executable.path, expiresAt: nil, material: GeminiMaterial.antigravity(executable))
        case .codeAssist:
            guard let login = login() else { return nil }
            return Self.credential(login)
        case nil:
            return nil
        }
    }

    func invalidateCredentials() {
        lock.lock()
        cachedLogin = nil
        lock.unlock()
    }

    func credentialsChanged() -> Bool {
        invalidateCredentials()
        let credential = currentCredential()
        lock.lock()
        let previous = lastIdentity
        lastIdentity = credential?.identity
        lock.unlock()
        guard let credential, previous != nil, credential.identity != previous else { return false }
        return !credential.isExpired(now: now())
    }

    var watchedPaths: [URL] { [loginReader.credentialsFileURL] }

    /// A real sign of Gemini on this Mac: Antigravity's `agy`, or the
    /// `~/.gemini` folder Gemini CLI (and agy's settings) live in. File
    /// attributes only.
    func suggestsTracking() -> Bool {
        loginReader.antigravityExecutable() != nil || loginReader.hasGeminiFolder()
    }

    /// agy runs on this Mac, and a new Code Assist token shows up as a
    /// change of its file, which the watcher catches and refreshes at once:
    /// the store's fast poll would only run agy more often.
    var readsLocally: Bool { true }

    var loginCommand: String {
        if lastKnownSource == .codeAssist, currentRefusal != .personalAccount { return "gemini" }
        return descriptor.setup.loginCommand
    }

    var expiredLoginHint: String? {
        guard lastKnownSource == .codeAssist else { return nil }
        return GeminiText.get(
            "gemini.notice.cliLapsed",
            "Gemini CLI's login has lapsed, as it does an hour after Gemini CLI last ran. Run gemini once to renew it."
        )
    }

    var sendsLoginAlerts: Bool { false }

    func fetch(with credential: UsageCredential, proxy: ProxyConfig?) async throws -> UsageReading {
        lock.lock()
        lastIdentity = credential.identity
        lock.unlock()
        switch credential.material as? GeminiMaterial {
        case .antigravity(let executable)?:
            return try await fetchAntigravity(executable, proxy: proxy)
        case .codeAssist(let login)?:
            return try await fetchCodeAssist(login, proxy: proxy)
        case nil:
            throw APIError.noToken
        }
    }

    func testConnection(proxy: ProxyConfig?) async -> ConnectionTestResult {
        // The user asked: agy gets another chance, whatever it said last.
        lock.lock()
        lastRun = nil
        refusal = nil
        refusedFor = nil
        context = nil
        cachedLogin = nil
        lock.unlock()
        guard let credential = currentCredential(), let kind = activeSource() else {
            return ConnectionTestResult(success: false, message: GeminiText.get(
                "gemini.test.notFound",
                "Neither Antigravity nor Gemini CLI is signed in on this Mac."
            ))
        }
        if credential.isExpired(now: now()) {
            return ConnectionTestResult(success: false, message: expiredLoginHint ?? String(localized: "provider.status.expired"))
        }
        do {
            let reading = try await fetch(with: credential, proxy: proxy)
            let count = reading.payload.windows.count
            let source = (reading.raw as? GeminiReadingInfo)?.source ?? kind
            let message = count == 1
                ? String(format: GeminiText.get("gemini.test.success.one", "Connected through %@, 1 limit to track"), source.displayName)
                : String(format: GeminiText.get("gemini.test.success", "Connected through %1$@, %2$d limits to track"), source.displayName, count)
            return ConnectionTestResult(success: true, message: message)
        } catch let problem as UsageSourceProblem {
            return ConnectionTestResult(success: false, message: problem.message)
        } catch let error as APIError {
            if case .rateLimited = error {
                return ConnectionTestResult(success: true, message: String(localized: "test.ratelimited"))
            }
            if case .tokenExpired = error {
                return ConnectionTestResult(success: false, message: expiredLoginHint ?? String(localized: "provider.status.expired"))
            }
            return ConnectionTestResult(success: false, message: error.localizedDescription)
        } catch {
            return ConnectionTestResult(success: false, message: error.localizedDescription)
        }
    }

    var usageEndpoint: String {
        lastKnownSource == .codeAssist ? "/v1internal:retrieveUserQuota" : "agy usage --json"
    }

    func cachedReading() -> CachedUsageReading? {
        guard let cached = sharedFile.cachedReading else { return nil }
        return CachedUsageReading(
            reading: UsageReading(payload: cached.payload, plan: cached.plan),
            fetchDate: cached.fetchDate
        )
    }

    func invalidateCache() { sharedFile.invalidateCache() }
    func setCacheEnabled(_ enabled: Bool) { sharedFile.updateEnabled(enabled) }
    func setCachePacingMargin(_ margin: Double) { sharedFile.updatePacingMargin(margin) }
    func clearCache() { sharedFile.clear() }

    var transcriptRoots: [URL] { [] }

    // MARK: - Antigravity

    private func fetchAntigravity(_ executable: URL, proxy: ProxyConfig?) async throws -> UsageReading {
        let outcome = await runAntigravity(executable)
        switch outcome {
        case .usage(let payload):
            return finish(payload: payload, plan: nil, source: .antigravity)
        case .failed(let failure):
            // agy cannot report, but Gemini CLI's login can: same refresh.
            if failure.isLoginProblem, let login = login() {
                return try await fetchCodeAssist(login, proxy: proxy)
            }
            throw fail(Self.problem(for: failure))
        }
    }

    /// One run, or the last one's outcome when it is less than a minute old.
    private func runAntigravity(_ executable: URL) async -> AntigravityOutcome {
        lock.lock()
        if let lastRun, now().timeIntervalSince(lastRun.at) < Self.antigravityMinimumGap {
            lock.unlock()
            return lastRun.outcome
        }
        lock.unlock()

        let outcome: AntigravityOutcome
        do {
            let output = try await runner.run(
                executable,
                arguments: ["usage", "--json"],
                environment: Self.antigravityEnvironment(),
                timeout: Self.antigravityTimeout
            )
            if output.exitCode == 0 {
                let read = AntigravityUsageReport.outcome(of: output.stdout)
                // A run that printed no report but said why on stderr.
                if case .failed(.unreadable) = read,
                   let said = AntigravityFailure.classify(text: String(decoding: output.stderr.prefix(65_536), as: UTF8.self)) {
                    outcome = .failed(said)
                } else {
                    outcome = read
                }
            } else {
                let read = AntigravityUsageReport.outcome(of: output.stdout)
                if case .failed(let reported) = read, reported != .unreadable {
                    outcome = read
                } else {
                    outcome = .failed(AntigravityFailure.classify(exitCode: output.exitCode, stdout: output.stdout, stderr: output.stderr))
                }
            }
        } catch ProcessRunFailure.timedOut {
            outcome = .failed(.timedOut)
        } catch ProcessRunFailure.outputTooLarge {
            outcome = .failed(.unreadable)
        } catch {
            outcome = .failed(.launchFailed)
        }
        lock.lock()
        lastRun = AntigravityRun(at: now(), outcome: outcome)
        lock.unlock()
        return outcome
    }

    /// What agy runs with: the app's environment, without any credential
    /// override, with its auto-update off (agy reads `true`, not `1`), a
    /// plain terminal, and the folders installers use on the `PATH`.
    static func antigravityEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base.filter { !$0.key.hasPrefix("ANTIGRAVITY_OAUTH") }
        let home = ClaudeConfigDirResolver.realHome()
        environment["HOME"] = home
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        environment["NO_COLOR"] = "1"
        environment["TERM"] = "dumb"
        environment["PATH"] = ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            .joined(separator: ":")
        return environment
    }

    static func problem(for failure: AntigravityFailure) -> String {
        switch failure {
        case .notInstalled:
            return GeminiText.get("gemini.problem.agy.notInstalled", "Antigravity's agy isn't installed where TokenEater can find it.")
        case .signedOut:
            return GeminiText.get("gemini.problem.agy.signedOut", "Antigravity isn't signed in. Run agy once in a terminal to sign in.")
        case .apiKey:
            return GeminiText.get(
                "gemini.problem.agy.apiKey",
                "Antigravity is signed in with an API key, which has no usage limits to read. Sign in to agy with your Google account to track it."
            )
        case .outdated:
            return GeminiText.get("gemini.problem.agy.outdated", "This agy is too old to report usage. Update it to 1.5.22 or later.")
        case .ineligible:
            return GeminiText.get("gemini.problem.agy.ineligible", "Antigravity says this account isn't eligible for it.")
        case .timedOut:
            return GeminiText.get("gemini.problem.agy.timedOut", "agy took too long to answer. TokenEater tries again at the next refresh.")
        case .network, .launchFailed, .unsuccessful, .exited, .unreadable:
            return GeminiText.get("gemini.problem.agy.failed", "agy couldn't report your usage this time. TokenEater tries again at the next refresh.")
        }
    }

    // MARK: - Code Assist

    private func fetchCodeAssist(_ login: GeminiCLILogin, proxy: ProxyConfig?) async throws -> UsageReading {
        // Never call with a token past its expiry: Gemini CLI renews it.
        guard login.isUsable(now: now()) else {
            throw APIError.tokenExpired(endpoint: "~/.gemini/oauth_creds.json", statusCode: 401)
        }
        let identity = UsageCredential.identity(ofToken: login.accessToken)
        let configured = cloudProject()
        let context = try await codeAssistContext(login, identity: identity, configured: configured, proxy: proxy)
        let quota: CodeAssistQuotaResponse
        do {
            quota = try await client.retrieveUserQuota(accessToken: login.accessToken, project: context.project, proxyConfig: proxy)
        } catch CodeAssistRefusal.personalAccount {
            throw refuse(.personalAccount, for: (identity, configured))
        } catch APIError.httpError(let status, _) where status == 403 && context.refusesClient {
            throw refuse(.personalAccount, for: (identity, configured))
        }
        lock.lock()
        refusal = nil
        refusedFor = nil
        lock.unlock()
        return finish(payload: quota.payload(plan: context.plan), plan: context.plan, source: .codeAssist)
    }

    /// The tier and the project, asked once per token and project setting.
    private func codeAssistContext(
        _ login: GeminiCLILogin,
        identity: String,
        configured: String?,
        proxy: ProxyConfig?
    ) async throws -> CodeAssistContext {
        lock.lock()
        if let context, context.tokenIdentity == identity, context.configuredProject == configured {
            lock.unlock()
            return context
        }
        if let refusal, let refusedFor, refusedFor.identity == identity, refusedFor.project == configured {
            lock.unlock()
            throw fail(Self.problem(for: refusal))
        }
        lock.unlock()

        let load: CodeAssistLoadResponse
        do {
            load = try await client.loadCodeAssist(accessToken: login.accessToken, project: configured, proxyConfig: proxy)
        } catch CodeAssistRefusal.personalAccount {
            throw refuse(.personalAccount, for: (identity, configured))
        }
        guard load.currentTier != nil else {
            throw refuse(load.refusesThisClient ? .personalAccount : .notSetUp, for: (identity, configured))
        }
        guard let project = configured ?? load.cloudaicompanionProject else {
            throw refuse(.needsProject, for: (identity, configured))
        }
        let context = CodeAssistContext(
            tokenIdentity: identity,
            configuredProject: configured,
            project: project,
            plan: load.planLabel,
            refusesClient: load.refusesThisClient && load.currentTier?.id != "standard-tier"
        )
        lock.lock()
        self.context = context
        lock.unlock()
        return context
    }

    private var currentRefusal: CodeAssistRefusal? {
        lock.lock(); defer { lock.unlock() }
        return refusal
    }

    private var currentPlan: String? {
        lock.lock(); defer { lock.unlock() }
        return context?.plan
    }

    private func refuse(_ reason: CodeAssistRefusal, for key: (identity: String, project: String?)) -> UsageSourceProblem {
        lock.lock()
        refusal = reason
        refusedFor = key
        lock.unlock()
        return fail(Self.problem(for: reason))
    }

    static func problem(for refusal: CodeAssistRefusal) -> String {
        switch refusal {
        case .personalAccount:
            return GeminiText.get(
                "gemini.problem.personal",
                "This is a personal Google account, and Gemini CLI no longer serves those. Personal accounts go through Antigravity: install it and run agy once to sign in."
            )
        case .notSetUp:
            return GeminiText.get(
                "gemini.problem.notSetUp",
                "Gemini CLI hasn't finished setting up Code Assist for this account. Run gemini once, then check again."
            )
        case .needsProject:
            return GeminiText.get(
                "gemini.problem.needsProject",
                "Your Code Assist licence needs a Google Cloud project. Add it on the Gemini card in Settings > Providers."
            )
        }
    }

    // MARK: - Pieces

    private func finish(payload: ProviderPayload, plan: String?, source: GeminiSourceKind) -> UsageReading {
        sharedFile.update(reading: ProviderCachedReading(
            payload: payload,
            plan: plan,
            fetchDate: now(),
            measuredAt: nil,
            staleAfter: nil
        ))
        return UsageReading(payload: payload, plan: plan, raw: GeminiReadingInfo(source: source))
    }

    private func fail(_ message: String) -> UsageSourceProblem {
        sharedFile.updateProblem(message)
        return UsageSourceProblem(message)
    }

    private static func credential(_ login: GeminiCLILogin) -> UsageCredential {
        UsageCredential(
            identity: UsageCredential.identity(ofToken: login.accessToken),
            // A file with no expiry counts as expired: never call blind.
            expiresAt: login.expiresAt ?? .distantPast,
            material: GeminiMaterial.codeAssist(login)
        )
    }
}

/// The login a Gemini credential carries: agy's executable (agy holds its
/// own login), or Gemini CLI's token.
enum GeminiMaterial: Sendable {
    case antigravity(URL)
    case codeAssist(GeminiCLILogin)
}

/// What a Gemini reading says about itself, in `UsageReading.raw`.
struct GeminiReadingInfo: Equatable, Sendable {
    let source: GeminiSourceKind
}

/// Gemini's sentences, with their English as the fallback so the tests,
/// which run with no catalog, read real words.
enum GeminiText {
    static func get(_ key: String, _ english: String) -> String {
        Bundle.main.localizedString(forKey: key, value: english, table: nil)
    }
}
