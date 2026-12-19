import SwiftUI
import UserNotifications
import os.log

private let logger = Logger(subsystem: "com.tokeneater.app", category: "Onboarding")

enum ClaudeCodeStatus {
    case checking
    case detected
    case notFound
}

enum ConnectionStatus {
    case idle
    case connecting
    case success(UsageResponse)
    case rateLimited
    case failed(String)
}

/// Where a provider is in its setup, whichever provider it is.
///
/// One vocabulary for both, so the card can be one card. The states are about
/// the credential, never about whether the user wants to track that provider:
/// tracking is a switch the user owns, and a provider can be perfectly ready
/// and deliberately off.
enum ProviderSetupState: Equatable {
    /// Looking at the machine.
    case checking
    /// The CLI that produces the credential is not installed.
    case notInstalled
    /// Installed, but something is needed before it works: a Keychain
    /// authorization for Claude, a ChatGPT sign-in for OpenAI.
    case needsAction
    /// Usable right now.
    case ready
    /// Tried and refused, or expired. Carries what to say about it.
    case failed(String)
}

enum NotificationStatus {
    case unknown
    case authorized
    case denied
    case notYetAsked
}

@MainActor
final class OnboardingViewModel: ObservableObject {
    @Published var codexStatus: CodexAuthState
    /// Mirrors of the two tracking switches. The view model owns its own
    /// `SettingsStore` (environment objects are not reachable from a
    /// `@StateObject` initializer), so the cards write to the live store and
    /// mirror back here, and progress stays accurate either way.
    @Published var codexEnabled: Bool
    @Published var claudeEnabled: Bool
    /// The switches of every provider but Claude and Codex that are on,
    /// mirrored the same way (`syncTracking(from:)`).
    @Published var trackedProviders: Set<ProviderID>
    /// What each provider but Claude and Codex reported when last asked
    /// (`checkProvider(_:)`): silently, through its source's `authState()`.
    /// A provider missing here has not answered yet.
    @Published var providerStatuses: [ProviderID: ProviderAuthState] = [:]
    /// Whether each such provider's own tool was found on this Mac
    /// (`UsageSource.suggestsTracking()`), asked with its login. Missing
    /// reads as found, so a provider whose source makes no difference is
    /// offered on its login alone.
    @Published var providerSigns: [ProviderID: Bool] = [:]
    @Published var claudeCodeStatus: ClaudeCodeStatus = .checking
    @Published var connectionStatus: ConnectionStatus = .idle
    @Published var notificationStatus: NotificationStatus = .unknown

    /// Bridges `SettingsStore.overlayEnabled` so the Watchers card can
    /// toggle directly without going through an environment object. Default
    /// reflects the current store value at init time so re-running the
    /// onboarding shows the user's existing preference.
    @Published var watcherEnabled: Bool

    /// The steps the wizard needs: one per provider the user is tracking.
    /// The feature cards (notifications, Agent Watchers) are optional and
    /// never counted: a wizard that said "2 / 4 ready" over a finished setup
    /// read as unfinished.
    ///
    /// A provider switched off is not an unfinished step either. Counting it
    /// left the bar permanently short of full for anyone who only uses one
    /// of the two.
    var totalSteps: Int { ProviderRegistry.ids.filter(isTracked).count }

    /// Whether the user tracks `provider`, as the switches mirrored here say.
    func isTracked(_ provider: ProviderID) -> Bool {
        switch provider {
        case .claude: return claudeEnabled
        case .codex: return codexEnabled
        default: return trackedProviders.contains(provider)
        }
    }

    /// `provider` is usable and tracked: one finished step.
    func isReady(_ provider: ProviderID) -> Bool {
        isTracked(provider) && setupState(for: provider) == .ready
    }

    /// Where each provider stands. One vocabulary, so the two cards are the
    /// same card: see `ProviderSetupState`.
    func setupState(for provider: MetricProvider) -> ProviderSetupState {
        switch provider {
        case .claude:
            switch claudeCodeStatus {
            case .checking:
                return .checking
            case .notFound:
                return .notInstalled
            case .detected:
                switch connectionStatus {
                case .idle:                  return .needsAction
                case .connecting:            return .checking
                // Rate limited counts as connected: the token is fine and the
                // server is throttling.
                case .success, .rateLimited: return .ready
                case .failed(let message):   return .failed(message)
                }
            }

        case .codex:
            // Expiry first: an expired login is still a `.chatgpt` credential,
            // and reporting it as ready would hand the user a card that says
            // connected above an app that cannot read anything.
            if codexStatus.isExpired() {
                return .failed(String(localized: "codex.status.expired"))
            }
            switch codexStatus {
            case .notInstalled:              return .notInstalled
            case .noCredentials, .apiKeyOnly: return .needsAction
            case .chatgpt:                   return .ready
            }

        // Any other provider: what its source reported, in the same five
        // states, read the way Codex's are. Not asked yet reads as checking.
        default:
            guard let auth = providerStatuses[provider] else { return .checking }
            return Self.setupState(of: auth, provider: provider, command: providerCommandReader?(provider))
        }
    }

    /// The setup state a provider's login puts it in, for every provider but
    /// Claude and Codex. Expiry first, as for Codex: an expired login is
    /// still a signed-in one, and calling it ready would put "signed in"
    /// over an app that cannot read anything.
    /// `command` is the one the provider's source names for the login it
    /// reads now (`UsageSource.loginCommand`), nil for its descriptor's.
    static func setupState(of auth: ProviderAuthState, provider: ProviderID, command: String? = nil, now: Date = Date()) -> ProviderSetupState {
        if auth.isExpired(now: now) {
            let hint = ProviderRegistry.descriptor(for: provider).map { ProviderConnectionSummary.expiredHint(for: $0, command: command) }
            return .failed(hint ?? String(localized: "provider.status.expired"))
        }
        switch auth {
        case .notInstalled:                       return .notInstalled
        case .noCredentials, .untrackableLogin:   return .needsAction
        case .signedIn:                           return .ready
        }
    }

    /// The providers' setup cards in rows: every provider in one row up to
    /// three, two rows of two for four (three and one would leave a lone
    /// card under a full row), rows of three after that.
    static func setupRows(_ providers: [ProviderID]) -> [[ProviderID]] {
        let perRow = providers.count == 4 ? 2 : 3
        return stride(from: 0, to: providers.count, by: perRow).map {
            Array(providers[$0..<min($0 + perRow, providers.count)])
        }
    }

    /// Claude is usable and tracked.
    var claudeReady: Bool { claudeEnabled && setupState(for: .claude) == .ready }

    /// Codex is usable and tracked.
    var codexReady: Bool { codexEnabled && setupState(for: .codex) == .ready }

    /// Pulls every switch back from the live store after a card wrote to it.
    func syncTracking(from store: SettingsStore) {
        claudeEnabled = store.claudeEnabled
        codexEnabled = store.codexEnabled
        let tracked = Self.trackedOthers(in: store)
        if tracked != trackedProviders { trackedProviders = tracked }
    }

    private static func trackedOthers(in store: SettingsStore) -> Set<ProviderID> {
        Set(ProviderRegistry.ids.filter { $0 != .claude && $0 != .codex && store.isProviderEnabled($0) })
    }

    private let codexAuthStateProvider: () -> CodexAuthState
    /// Reads a provider's login silently, for every provider but Claude and
    /// Codex; nil when the provider has no store to ask. Given by a test, or
    /// bound to the app's `ProvidersStore` by the first card that appears
    /// (`useProviders(_:)`), since a `@StateObject` initializer cannot reach
    /// an environment object.
    private var providerAuthReader: ((ProviderID) -> ProviderAuthState?)?
    /// The login command each provider's source names now, bound with the
    /// reader (`useProviders(_:)`).
    private var providerCommandReader: ((ProviderID) -> String?)?
    /// The app's reader, bound by `useProviders(_:)`: each provider's store,
    /// asked off the main actor.
    private var backgroundAuthReader: (@MainActor (ProviderID) async -> (ProviderAuthState, Bool)?)?
    /// A test's answer to "is the provider's own tool here"; nil reads as
    /// yes. The app's comes with each store's login (`backgroundAuthReader`).
    private let providerSignReader: ((ProviderID) -> Bool)?
    private let readerWasInjected: Bool
    /// Builds the main account's provider. Asked again on every detection,
    /// so pointing the main account at a custom config folder from the
    /// Claude card (#294) is followed by the next check and the next connect.
    private let makeTokenProvider: () -> TokenProviderProtocol
    private let mainScope: () -> CredentialScope
    private var tokenProvider: TokenProviderProtocol
    private let repository: UsageRepositoryProtocol
    private let notificationService: NotificationServiceProtocol
    private let settingsStore: SettingsStore

    /// `tokenProvider` pins one provider for good (tests); without it,
    /// `tokenProviderFactory` (the main account's provider by default) is
    /// asked again whenever the main account's folder (`mainScope`) moved
    /// since the provider in hand was built.
    init(
        tokenProvider: TokenProviderProtocol? = nil,
        tokenProviderFactory: (() -> TokenProviderProtocol)? = nil,
        mainScope: @escaping () -> CredentialScope = { ClaudeAccountsStorage.mainScope() },
        repository: UsageRepositoryProtocol = UsageRepository(),
        notificationService: NotificationServiceProtocol = NotificationService(),
        settingsStore: SettingsStore? = nil,
        codexAuthStateProvider: @escaping () -> CodexAuthState = { CodexAuthReader().authState() },
        providerAuthReader: ((ProviderID) -> ProviderAuthState?)? = nil,
        providerSignReader: ((ProviderID) -> Bool)? = nil
    ) {
        self.providerSignReader = providerSignReader
        let factory: () -> TokenProviderProtocol = tokenProviderFactory
            ?? tokenProvider.map { pinned in { pinned } }
            ?? { TokenProvider.forMainAccount() }
        let tokenProvider = factory()
        self.makeTokenProvider = factory
        self.mainScope = mainScope
        self.codexAuthStateProvider = codexAuthStateProvider
        self.codexStatus = codexAuthStateProvider()
        self.tokenProvider = tokenProvider
        self.repository = repository
        self.notificationService = notificationService
        let store = settingsStore ?? SettingsStore(
            notificationService: notificationService,
            tokenProvider: tokenProvider
        )
        self.settingsStore = store
        self.watcherEnabled = store.overlayEnabled
        self.codexEnabled = store.codexEnabled
        self.claudeEnabled = store.claudeEnabled
        self.trackedProviders = Self.trackedOthers(in: store)
        self.providerAuthReader = providerAuthReader
        self.readerWasInjected = providerAuthReader != nil
        if providerAuthReader != nil {
            for descriptor in ProviderRegistry.others where descriptor.id != .codex {
                checkProvider(descriptor.id)
            }
        }
    }

    /// Reads the other providers' logins through the app's stores, unless a
    /// test already gave its own reader. Holds the stores weakly: the
    /// wizard never outlives them, and must not keep them alive if it did.
    func useProviders(_ providers: ProvidersStore) {
        guard !readerWasInjected else { return }
        let firstUse = backgroundAuthReader == nil
        // The app's stores read off the main actor: a source may ask the
        // Keychain, and the wizard must not freeze while it answers.
        backgroundAuthReader = { [weak providers] id in
            guard let store = providers?.store(for: id) else { return nil }
            let state = await store.detectAuthStateInBackground()
            return (state, store.suggestsTracking)
        }
        providerCommandReader = { [weak providers] id in
            providers?.store(for: id)?.loginCommand
        }
        // A provider offered on detection has no card until its login is
        // found, so nothing else would ask: look for each one now.
        if firstUse {
            for descriptor in ProviderRegistry.others where ProviderOffer.isOfferedOnDetection(descriptor.id) {
                checkProvider(descriptor.id)
            }
        }
    }

    /// The providers that get a setup card: Claude, Codex and the user's
    /// own sources always, a later built-in provider (GitHub Copilot) once
    /// its login and its own tool are found, or while it is tracked.
    var offeredProviders: [ProviderID] {
        ProviderRegistry.ids.filter {
            ProviderOffer.offersSetup(
                provider: $0,
                auth: providerStatuses[$0],
                suggests: providerSigns[$0] ?? true,
                isTracked: isTracked($0)
            )
        }
    }

    /// Looks at one provider again: Claude's Keychain-free detection,
    /// Codex's file read, or any other provider's source, all silent.
    func checkProvider(_ provider: ProviderID) {
        switch provider {
        case .claude: checkClaudeCode()
        case .codex: checkCodex()
        default:
            // A provider with no store to ask is not on this Mac as far as
            // the app can tell: say so rather than spin forever.
            if let providerAuthReader {
                let state = providerAuthReader(provider) ?? .notInstalled
                publish(provider, state: state, sign: providerSignReader?(provider) ?? true)
            } else if let backgroundAuthReader {
                Task { @MainActor [weak self] in
                    let found = await backgroundAuthReader(provider)
                    self?.publish(provider, state: found?.0 ?? .notInstalled, sign: found?.1 ?? true)
                }
            } else {
                publish(provider, state: .notInstalled, sign: true)
            }
        }
    }

    private func publish(_ provider: ProviderID, state: ProviderAuthState, sign: Bool) {
        if providerStatuses[provider] != state { providerStatuses[provider] = state }
        if providerSigns[provider] != sign { providerSigns[provider] = sign }
    }

    /// Whether the user might see a Keychain dialog (first connection attempt)
    var needsBootstrap: Bool { tokenProvider.currentToken() == nil }

    /// Gating rule for the Finish button: at least one provider has to work.
    ///
    /// It used to require Claude specifically, which locked out someone whose
    /// only subscription is ChatGPT. The app tracks whatever the person
    /// actually uses, so one working provider is enough to be useful.
    var canFinish: Bool { ProviderRegistry.ids.contains(where: isReady) }

    /// How many tracked providers are ready, out of `totalSteps`.
    var readyCount: Int { ProviderRegistry.ids.filter(isReady).count }

    /// Finish only stands out once every tracked provider is ready. It stays
    /// usable as soon as one is (`canFinish`), but while another still waits
    /// for its Authorize, the brighter button must be that one.
    var finishIsProminent: Bool { canFinish && readyCount == totalSteps }

    /// Updates `SettingsStore.overlayEnabled` whenever the user flicks the
    /// Watchers toggle. Called from `WatchersCard`.
    func setWatcherEnabled(_ enabled: Bool) {
        watcherEnabled = enabled
        settingsStore.overlayEnabled = enabled
    }

    func checkCodex() {
        codexStatus = codexAuthStateProvider()
    }

    func checkClaudeCode() {
        claudeCodeStatus = .checking
        // A new provider only when the main account's folder moved: each one
        // starts with its once-per-launch Claude Desktop key attempt re-armed,
        // and that attempt can show a Keychain dialog in TokenEater's name
        // (#225), so "Check again" must not bring it back every time.
        if tokenProvider.scope != mainScope() {
            tokenProvider = makeTokenProvider()
        }
        // Detect a token source OFF the main thread: hasTokenSource() can shell
        // out to /usr/bin/security, which may block for up to the reader's
        // watchdog timeout on macOS 26 (see #217). Running it on the main thread
        // froze onboarding and left the menu-bar item stuck.
        let provider = tokenProvider
        DispatchQueue.global(qos: .userInitiated).async {
            let hasSource = provider.hasTokenSource()
            DispatchQueue.main.async { [weak self] in
                self?.claudeCodeStatus = hasSource ? .detected : .notFound
            }
        }
    }

    func checkNotificationStatus() {
        Task {
            let status = await notificationService.checkAuthorizationStatus()
            switch status {
            case .authorized, .provisional, .ephemeral:
                notificationStatus = .authorized
            case .denied:
                notificationStatus = .denied
            case .notDetermined:
                notificationStatus = .notYetAsked
            @unknown default:
                notificationStatus = .unknown
            }
        }
    }

    func requestNotifications() {
        notificationService.requestPermission()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.checkNotificationStatus()
        }
    }

    func sendTestNotification() {
        notificationService.sendTest()
    }

    func connect() {
        connectionStatus = .connecting

        let provider = tokenProvider
        Task {
            // Resolve the token OFF the main thread - currentToken() may shell
            // out to /usr/bin/security, which can block on macOS 26 (see #217).
            // It never reads Claude Code's Keychain item in TokenEater's name,
            // but macOS may show the dialog that names `security` the first
            // time, which the connect card tells the user to allow.
            let token = await Self.tokenOffMain(provider)

            guard let token else {
                connectionStatus = .failed(String(localized: "onboarding.connection.failed.notoken"))
                NSApp.activate(ignoringOtherApps: true)
                return
            }

            do {
                let usage = try await repository.testConnection(token: token, proxyConfig: nil)
                connectionStatus = .success(usage)
            } catch let error as APIError {
                if case .rateLimited = error {
                    connectionStatus = .rateLimited
                } else {
                    connectionStatus = .failed(error.localizedDescription)
                }
            } catch {
                connectionStatus = .failed(error.localizedDescription)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Reads the current token off the main thread. `currentToken()` can spawn
    /// `/usr/bin/security`, which may block, so it must never run on the main
    /// thread during onboarding.
    private static func tokenOffMain(_ provider: TokenProviderProtocol) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: provider.currentToken())
            }
        }
    }

    func completeOnboarding() {
        WidgetReloader.scheduleReload()
    }
}
