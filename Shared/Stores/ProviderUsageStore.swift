import SwiftUI

/// The usage state of one provider that is not Claude, read through a
/// `UsageSource`: it drives the refresh loop and fires the provider's
/// notifications. Codex runs on it today (`CodexUsageStore` names it while
/// the screens migrate).
///
/// Claude keeps `UsageStore`: its payload is a fixed set of named buckets,
/// with accounts, Extra Credits and outages around them. The refresh, backoff
/// and 401 semantics here are deliberately mirrored step for step on
/// `UsageStore` so the two can never drift in behaviour.
@MainActor
final class ProviderUsageStore: ObservableObject {

    // MARK: - Published Properties

    /// Whether the user tracks the provider at all. Wired from
    /// `SettingsStore` by `StatusBarController`; nothing polls or notifies
    /// while this is false.
    @Published private(set) var isEnabled: Bool = false
    @Published private(set) var auth: ProviderAuthState = .notInstalled
    /// Whether the provider's own tool is on this Mac, enough to offer
    /// tracking unasked (`UsageSource.suggestsTracking()`): the dashboard's
    /// invitation and onboarding's card ask for it on top of a usable login.
    @Published private(set) var suggestsTracking = false
    @Published var hasConfig = false
    @Published var isLoading = false
    @Published var errorState: AppErrorState = .none
    @Published var lastUpdate: Date?

    /// Session window first, then weekly, then anything unfamiliar, by
    /// duration. Account-wide windows only, as the provider's own gauges.
    @Published private(set) var windowSnapshots: [ProviderWindowSnapshot] = []
    /// The plan as the provider spells it: the payload's, or the login's
    /// claim when the payload names none (an offline start).
    @Published private(set) var plan: String?
    @Published private(set) var limitReached: Bool = false
    /// The last reading shown, live or from the cache. Nil means no numbers.
    @Published private(set) var lastReading: UsageReading?
    /// Snapshot of the most recent API failure, for the diagnostic report.
    @Published private(set) var lastAPIError: LastAPIError?
    /// What the source itself said went wrong (`UsageSourceProblem`), in
    /// words the screens show as they are: a custom source's missing or
    /// malformed file, or the error its script wrote. Nil otherwise; the
    /// error state then says what kind of failure it was.
    @Published private(set) var sourceProblem: String?

    // MARK: - Public Properties

    var descriptor: ProviderDescriptor { source.descriptor }

    var payload: ProviderPayload? { lastReading?.payload }

    var hasError: Bool { errorState != .none }

    var isDisconnected: Bool { errorState == .tokenUnavailable }

    /// The token is momentarily unusable but a previous snapshot is still worth
    /// showing. Mirrors `UsageStore.isAwaitingRefresh`: the calm "the tool will
    /// refresh this itself" case rather than the alarming re-auth banner.
    var isAwaitingRefresh: Bool { errorState == .tokenUnavailable && lastReading != nil }

    /// Same meaning as `UsageStore.lastNumbersDate`, by the same rule: set
    /// once the numbers on screen are the old ones of a login that stopped
    /// answering, nil while they are live and through the first hour of calm.
    var lastNumbersDate: Date? {
        if let date = UsageStore.lastNumbersDate(
            isAwaitingRefresh: isAwaitingRefresh,
            lastUpdate: lastUpdate,
            loginExpiredSince: TokenExpiryPolicy.staleSince(expiresAt: auth.expiresAt),
            now: Date()
        ) {
            return date
        }
        return lateSince(now: Date())
    }

    /// When the numbers on screen were measured, once that is longer ago
    /// than the reading allows (`UsageReading.staleAfter`, which only a
    /// source that does not measure itself sets). Nil while they are on
    /// time.
    func lateSince(now: Date = Date()) -> Date? {
        guard let staleAfter = lastReading?.staleAfter, let lastUpdate,
              now.timeIntervalSince(lastUpdate) > staleAfter else { return nil }
        return lastUpdate
    }

    /// Same meaning as `UsageStore.hasNoNumbers`: the provider failed with
    /// nothing to show, so the surfaces draw "--", never a 0% that would
    /// read as a quota left whole.
    var hasNoNumbers: Bool { hasError && lastReading == nil }

    /// Settings-fed knobs, wired by `StatusBarController` through
    /// `forEachProviderStore`, exactly like the Claude stores'.
    var pacingMargin: Int = 10 {
        didSet {
            if isEnabled { source.setCachePacingMargin(Double(pacingMargin)) }
        }
    }
    var pacingSchedule: PacingSchedule = .rolling
    var refreshIntervalSeconds: TimeInterval = 300
    var proxyConfig: ProxyConfig?
    var notifTogglesProvider: (() -> NotificationToggles?)?

    // MARK: - Private Properties

    private let source: any UsageSource
    private let notificationService: NotificationServiceProtocol

    private var refreshGeneration = 0
    /// Bumped by every read of `auth`, so only the latest one is published.
    private var authReadTicket = 0
    /// A refresh is reading the login off the main actor. Not published:
    /// the read is not a request, and the screens show no spinner for it.
    private var isReadingLogin = false
    private var refreshTask: Task<Void, Never>?
    private var autoRefreshTask: Task<Void, Never>?

    private(set) var currentSpeed: RefreshSpeed = .normal
    private var fastModeStart: Date?
    private(set) var retryAfterDate: Date?
    private var consecutiveRateLimits: Int = 0

    var effectiveInterval: TimeInterval {
        RateLimitBackoff.effectiveInterval(speed: currentSpeed, baseInterval: refreshIntervalSeconds)
    }

    // MARK: - Initializers

    init(
        source: any UsageSource,
        notificationService: NotificationServiceProtocol = NotificationService()
    ) {
        self.source = source
        self.notificationService = notificationService
        // Read off the main actor like every other look at the login: a
        // source may ask the Keychain. `auth` reads not installed until then.
        updateAuthInBackground()
    }

    // MARK: - Public Methods

    /// Turns the provider on or off at runtime. Turning it off stops polling,
    /// clears the published state and drops both the widget payload and any
    /// scheduled reminder, so nothing of the provider survives the toggle.
    func setEnabled(_ enabled: Bool, thresholds: UsageThresholds = .default) {
        guard enabled != isEnabled else { return }
        refreshGeneration += 1
        isEnabled = enabled
        source.setCacheEnabled(enabled)

        if enabled {
            source.setCachePacingMargin(Double(pacingMargin))
            reloadConfig(thresholds: thresholds)
            startAutoRefresh(thresholds: thresholds)
        } else {
            stopAutoRefresh()
            refreshTask?.cancel()
            resetState()
            cancelReminders()
        }
        WidgetReloader.scheduleReload()
    }

    /// Shows the cached numbers at once and starts a forced refresh, which
    /// reads the login off the main actor and sets `hasConfig` and the
    /// error state from what it finds.
    func reloadConfig(thresholds: UsageThresholds = .default) {
        guard isEnabled else { return }
        loadCached()
        WidgetReloader.scheduleReload()
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            await self?.refresh(thresholds: thresholds, force: true)
        }
    }

    func refresh(thresholds: UsageThresholds = .default, force: Bool = false) async {
        guard isEnabled else { return }
        guard !isLoading, !isReadingLogin else { return }

        // The login is read off the main actor (a source may run
        // `/usr/bin/security`, which can take seconds), flagged so no second
        // refresh starts meanwhile, and dropped when the provider was
        // stopped or its login changed while it was read.
        let generation = refreshGeneration
        isReadingLogin = true
        let source = self.source
        let (readAuth, read) = await Self.offMain { (source.authState(), source.currentCredential()) }
        isReadingLogin = false
        guard isCurrent(generation, thresholds: thresholds) else { return }
        authReadTicket += 1
        auth = readAuth
        guard let credential = read else {
            hasConfig = false
            errorState = .tokenUnavailable
            return
        }
        hasConfig = true

        // Only the provider's own tool can refresh its token. When it has
        // already expired there is nothing to gain from a request that is
        // guaranteed to 401, so surface the state directly.
        if credential.isExpired() {
            source.invalidateCredentials()
            isReadingLogin = true
            let reread = await Self.offMain { source.currentCredential() }
            isReadingLogin = false
            guard isCurrent(generation, thresholds: thresholds) else { return }
            guard let fresh = reread, !fresh.isExpired() else {
                errorState = .tokenUnavailable
                notifyTokenExpired()
                return
            }
            await performRefresh(credential: fresh, thresholds: thresholds)
            return
        }

        if currentSpeed == .fast, let start = fastModeStart, Date().timeIntervalSince(start) > 600 {
            currentSpeed = .normal
            fastModeStart = nil
        }

        if !force, let last = lastUpdate, Date().timeIntervalSince(last) < effectiveInterval {
            return
        }

        if !force, let retryAfter = retryAfterDate, Date() < retryAfter {
            return
        }

        await performRefresh(credential: credential, thresholds: thresholds)
    }

    /// Wake-from-sleep hook, matching `UsageStore.refreshIfStale`.
    func refreshIfStale(thresholds: UsageThresholds = .default) async {
        guard lastUpdate == nil || Date().timeIntervalSince(lastUpdate!) > 120 else { return }
        await refresh(thresholds: thresholds, force: true)
    }

    func startAutoRefresh(thresholds: UsageThresholds = .default) {
        guard isEnabled else { return }
        autoRefreshTask?.cancel()
        let initialDelay = effectiveInterval
        autoRefreshTask = Task { [weak self] in
            // reloadConfig already fired the first refresh.
            try? await Task.sleep(for: .seconds(initialDelay))
            while !Task.isCancelled {
                guard let self else { return }
                // Catches a token the tool refreshed and an account swap,
                // neither of which the file watcher can tell apart on its own.
                let rotated = await self.reconcileCredentialsInBackground()
                await self.refresh(thresholds: thresholds, force: rotated)
                try? await Task.sleep(for: .seconds(self.effectiveInterval))
            }
        }
    }

    func stopAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
    }

    /// Called when the login's file changes on disk or the user hits Retry.
    func handleAuthChange() {
        refreshGeneration += 1
        source.invalidateCredentials()
        retryAfterDate = nil
        consecutiveRateLimits = 0
        updateAuthInBackground()
        switchToFastMode()
    }

    func switchToFastMode() {
        guard !source.readsLocally else { return }
        currentSpeed = .fast
        fastModeStart = Date()
    }

    /// What the source finds right now, read fresh and silently
    /// (`UsageSource.authState()`), and published as `auth`. For the
    /// screens that ask "is it installed, is it signed in" (onboarding):
    /// it drops no cached login and changes nothing about the refresh.
    /// Reads on the caller's thread: the app uses
    /// `detectAuthStateInBackground()`.
    @discardableResult
    func detectAuthState() -> ProviderAuthState {
        authReadTicket += 1
        let state = source.authState()
        publish(auth: state, suggests: source.suggestsTracking())
        return state
    }

    /// `detectAuthState()`, read off the main actor.
    @discardableResult
    func detectAuthStateInBackground() async -> ProviderAuthState {
        authReadTicket += 1
        let ticket = authReadTicket
        let source = self.source
        let (state, suggests) = await Self.offMain { (source.authState(), source.suggestsTracking()) }
        if ticket == authReadTicket { publish(auth: state, suggests: suggests) }
        return state
    }

    /// True when the caller should force a refresh because the credentials
    /// changed under us. Reads on the caller's thread: the refresh loop
    /// uses `reconcileCredentialsInBackground()`.
    func reconcileCredentialsIfChanged() -> Bool {
        guard source.credentialsChanged() else { return false }
        authReadTicket += 1
        applyCredentialChange(auth: source.authState())
        return true
    }

    /// `reconcileCredentialsIfChanged()`, with the source asked off the
    /// main actor (`credentialsChanged()` may read the Keychain).
    func reconcileCredentialsInBackground() async -> Bool {
        authReadTicket += 1
        let ticket = authReadTicket
        let source = self.source
        let (changed, state) = await Self.offMain { () -> (Bool, ProviderAuthState?) in
            source.credentialsChanged() ? (true, source.authState()) : (false, nil)
        }
        guard changed, let state else { return false }
        applyCredentialChange(auth: ticket == authReadTicket ? state : auth)
        return true
    }

    private func applyCredentialChange(auth state: ProviderAuthState) {
        retryAfterDate = nil
        consecutiveRateLimits = 0
        auth = state
        switchToFastMode()
    }

    /// The window a segment, an element or a card points at, formatted:
    /// the first of the cadence among the account-wide windows, or the
    /// window with that id, a model's or pool's included (computed on
    /// demand, with the store's pacing settings). Nil `ref` is the first
    /// window. Nil when the provider does not report it: the surface then
    /// draws nothing, as for any presence-gated metric.
    func snapshot(for ref: WindowRef?) -> ProviderWindowSnapshot? {
        guard let ref else { return windowSnapshots.first }
        if let shown = ref.pick(from: windowSnapshots) { return shown }
        guard case .id = ref, let window = payload.flatMap({ ref.pick(from: $0.windows) }) else { return nil }
        return ProviderWindowResolver.snapshot(
            for: window,
            margin: Double(pacingMargin),
            schedule: pacingSchedule,
            wordedPools: DashboardWindowWords.applies(to: descriptor.id)
        )
    }

    func loadCached() {
        source.invalidateCache()
        guard let cached = source.cachedReading() else { return }
        updateUI(from: cached.reading)
        lastUpdate = cached.reading.measuredAt ?? cached.fetchDate
    }

    /// The provider's half of the connection reset (#268). Same contract as
    /// the Claude one: forget what the app cached about the connection, keep
    /// every preference, read the login again and try.
    func resetConnection(thresholds: UsageThresholds = .default) async -> ConnectionTestResult {
        handleAuthChange()
        errorState = .none
        lastAPIError = nil
        source.invalidateCache()

        let result = await testConnection()
        if result.success {
            await refresh(thresholds: thresholds, force: true)
        }
        return result
    }

    func testConnection() async -> ConnectionTestResult {
        await source.testConnection(proxy: proxyConfig)
    }

    /// Re-renders the countdown strings without refetching. Driven by the same
    /// one-minute timer the menu bar uses for the Claude reset segment.
    func refreshResetCountdown() {
        guard lastReading != nil else { return }
        applyWindows()
    }

    func refreshNotificationSettings() {
        guard isEnabled else { return }
        evaluateNotifications()
    }

    func recalculatePacing() {
        guard lastReading != nil else { return }
        applyWindows()
    }

    // MARK: - Off the main actor

    /// Runs a source call on a background thread. Every look at the login
    /// goes through here (`currentCredential()`, `credentialsChanged()`,
    /// `authState()`): a source may run `/usr/bin/security`, which can block
    /// for seconds, and the main actor must never wait on it.
    /// A dispatch queue rather than a detached task, so a read that blocks
    /// holds a GCD thread and never one of Swift's cooperative ones.
    nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work())
            }
        }
    }

    /// Reads `auth` again off the main actor; a read overtaken by a newer
    /// one is dropped, so an old answer never replaces a fresh one.
    private func updateAuthInBackground() {
        authReadTicket += 1
        let ticket = authReadTicket
        let source = self.source
        Task { [weak self] in
            let (state, suggests) = await Self.offMain { (source.authState(), source.suggestsTracking()) }
            guard let self, ticket == self.authReadTicket else { return }
            self.publish(auth: state, suggests: suggests)
        }
    }

    private func publish(auth state: ProviderAuthState, suggests: Bool) {
        if state != auth { auth = state }
        if suggests != suggestsTracking { suggestsTracking = suggests }
    }

    /// Whether a login read that started at `generation` may still be
    /// used. When the provider was stopped it may not, and nothing is
    /// written. When only the login changed meanwhile (`handleAuthChange`),
    /// a fresh refresh is started, since the one that asked for it found
    /// this one running and gave way.
    private func isCurrent(_ generation: Int, thresholds: UsageThresholds) -> Bool {
        guard generation != refreshGeneration || !isEnabled else { return true }
        if isEnabled {
            refreshTask = Task { [weak self] in
                await self?.refresh(thresholds: thresholds, force: true)
            }
        }
        return false
    }

    // MARK: - Private Methods

    private func performRefresh(credential: UsageCredential, thresholds: UsageThresholds) async {
        let generation = refreshGeneration
        isLoading = true
        defer {
            isLoading = false
            if generation != refreshGeneration {
                source.clearCache()
                if isEnabled {
                    refreshTask = Task { [weak self] in
                        await self?.refresh(thresholds: thresholds, force: true)
                    }
                }
            }
        }

        do {
            let reading = try await source.fetch(with: credential, proxy: proxyConfig)
            guard generation == refreshGeneration, isEnabled, !Task.isCancelled else { return }
            applySuccess(reading: reading)
        } catch let error as APIError {
            guard generation == refreshGeneration, isEnabled, !Task.isCancelled else { return }
            lastAPIError = error.diagnosticSnapshot
            switch error {
            case .tokenExpired, .noToken:
                // The tool may have rotated the token between our cached read
                // and this request; retry once with whatever is on disk now.
                source.invalidateCredentials()
                let source = self.source
                let reread = await Self.offMain { source.currentCredential() }
                guard generation == refreshGeneration, isEnabled, !Task.isCancelled else { return }
                if let fresh = reread, fresh.identity != credential.identity {
                    do {
                        let reading = try await source.fetch(with: fresh, proxy: proxyConfig)
                        guard generation == refreshGeneration, isEnabled, !Task.isCancelled else { return }
                        applySuccess(reading: reading)
                        return
                    } catch {
                        // Fall through to the error state below.
                    }
                }
                guard generation == refreshGeneration, isEnabled, !Task.isCancelled else { return }
                let readAuth = await Self.offMain { source.authState() }
                guard generation == refreshGeneration, isEnabled, !Task.isCancelled else { return }
                authReadTicket += 1
                auth = readAuth
                errorState = .tokenUnavailable
                notifyTokenExpired()
            case .rateLimited(let retryAfter, _, _):
                currentSpeed = .slow
                let result = RateLimitBackoff.nextRetryDate(
                    consecutiveRateLimits: consecutiveRateLimits,
                    serverRetryAfter: retryAfter
                )
                consecutiveRateLimits = result.consecutiveRateLimits
                retryAfterDate = result.date
                errorState = .rateLimited
            default:
                errorState = .networkError
            }
        } catch let problem as UsageSourceProblem {
            guard generation == refreshGeneration, isEnabled, !Task.isCancelled else { return }
            sourceProblem = problem.message
            lastAPIError = LastAPIError(
                httpStatusCode: nil,
                retryAfterHeader: nil,
                endpoint: source.usageEndpoint,
                timestamp: Date(),
                underlyingError: problem.message
            )
            errorState = .networkError
        } catch {
            guard generation == refreshGeneration, isEnabled, !Task.isCancelled else { return }
            lastAPIError = LastAPIError(
                httpStatusCode: nil,
                retryAfterHeader: nil,
                endpoint: source.usageEndpoint,
                timestamp: Date(),
                underlyingError: error.localizedDescription
            )
            errorState = .networkError
        }
    }

    private func applySuccess(reading: UsageReading) {
        updateUI(from: reading)
        errorState = .none
        lastAPIError = nil
        sourceProblem = nil
        lastUpdate = reading.measuredAt ?? Date()
        if currentSpeed == .slow {
            currentSpeed = .normal
        }
        retryAfterDate = nil
        consecutiveRateLimits = 0
        WidgetReloader.scheduleReload()
        evaluateNotifications()
    }

    private func updateUI(from reading: UsageReading) {
        lastReading = reading
        limitReached = reading.payload.limitReached
        // The payload's plan wins; the login's claim only covers an offline start.
        let named = reading.plan?.trimmingCharacters(in: .whitespaces).isEmpty == false
        plan = named ? reading.plan : auth.planType
        applyWindows()
    }

    private func applyWindows() {
        guard let payload = lastReading?.payload else { return }
        windowSnapshots = ProviderWindowResolver.windows(
            in: payload,
            margin: Double(pacingMargin),
            schedule: pacingSchedule,
            keepOrder: descriptor.windowPolicy.keepsListedOrder,
            wordedPools: DashboardWindowWords.applies(to: descriptor.id)
        )
    }

    private func resetState() {
        windowSnapshots = []
        plan = nil
        limitReached = false
        lastReading = nil
        lastUpdate = nil
        lastAPIError = nil
        sourceProblem = nil
        errorState = .none
        hasConfig = false
    }

    // MARK: - Alerts

    // Every provider goes through the same calls; `NotificationService`
    // decides what each one sends from its descriptor (nothing for a provider
    // that declares no notifications) and keeps Codex's identifiers, threads
    // and state keys exactly as 6.x shipped them.

    private func notifyTokenExpired() {
        guard source.sendsLoginAlerts, let toggles = notifTogglesProvider?() else { return }
        notificationService.notifyTokenExpired(provider: descriptor.id, toggles: toggles)
    }

    private func evaluateNotifications() {
        guard let toggles = notifTogglesProvider?() else { return }
        notificationService.evaluate(provider: descriptor.id, windows: alertWindows, toggles: toggles)
    }

    private func cancelReminders() {
        notificationService.cancelReminders(provider: descriptor.id)
    }

    /// The account-wide windows, plus, for a provider that declares per-model
    /// limits, each model's windows, resolved with the same pacing settings.
    private var alertWindows: [ProviderWindowSnapshot] {
        guard descriptor.supports(.perModel), let payload else { return windowSnapshots }
        let models = payload.windows
            .filter { $0.modelID != nil }
            .map {
                ProviderWindowResolver.snapshot(
                    for: $0, margin: Double(pacingMargin), schedule: pacingSchedule,
                    wordedPools: DashboardWindowWords.applies(to: descriptor.id)
                )
            }
        return windowSnapshots + models
    }

    // MARK: - Login words

    /// The command that signs in to the login the source reads now
    /// (`UsageSource.loginCommand`).
    var loginCommand: String { source.loginCommand }

    /// The source's own sentence for an expired login, nil for the shared one.
    var expiredLoginHint: String? { source.expiredLoginHint }

    /// Whether this provider's login problems send a notification.
    var sendsLoginAlerts: Bool { source.sendsLoginAlerts }

    /// The source itself, for a provider's own settings (Gemini's project).
    var usageSource: any UsageSource { source }

    // MARK: - Files

    /// The login files the file watcher follows for this provider
    /// (`TokenFileMonitor.setProviderFiles`).
    var watchedPaths: [URL] { source.watchedPaths }

    /// What History reads of this provider: its transcript folders and their
    /// format. Nil for a provider with no transcripts, which adds no leg.
    var transcriptSource: ProviderTranscriptSource? {
        guard let format = source.transcriptFormat else { return nil }
        let roots = source.transcriptRoots
        guard !roots.isEmpty else { return nil }
        return ProviderTranscriptSource(provider: descriptor.id, roots: roots, format: format)
    }
}

// MARK: - Codex

/// The name every Codex screen still uses. The Codex store is a
/// `ProviderUsageStore` over a `CodexUsageSource`; the alias goes once the
/// screens read `ProvidersStore` and the neutral payload.
typealias CodexUsageStore = ProviderUsageStore

/// Codex's own types, read off the generic state, for the screens, the
/// diagnostic and the alerts that still speak them. Each one is exact: the
/// windows are the ones `CodexWindowResolver` gives (held by
/// `ProviderWindowResolverTests`), the auth state maps back losslessly, and
/// the response is the one the source returned. On a store of another
/// provider they read empty.
extension ProviderUsageStore {

    /// The Codex store with its usual services, or the ones a test hands in.
    convenience init(
        repository: CodexUsageRepositoryProtocol = CodexUsageRepository(apiClient: CodexAPIClient()),
        tokenProvider: CodexTokenProviderProtocol = CodexTokenProvider(),
        sharedFileService: CodexSharedFileServiceProtocol = CodexSharedFileService(),
        notificationService: NotificationServiceProtocol = NotificationService()
    ) {
        self.init(
            source: CodexUsageSource(
                repository: repository,
                tokenProvider: tokenProvider,
                sharedFileService: sharedFileService
            ),
            notificationService: notificationService
        )
    }

    var authState: CodexAuthState { CodexAuthState(auth) }

    var windows: [CodexWindowSnapshot] { windowSnapshots.map(CodexWindowSnapshot.init) }

    var session: CodexWindowSnapshot? { windows.first { $0.kind == .session } }
    var weekly: CodexWindowSnapshot? { windows.first { $0.kind == .weekly } }

    var lastUsage: CodexUsageResponse? { lastReading?.raw as? CodexUsageResponse }
    var credits: CodexCredits? { lastUsage?.credits }
    var additionalLimits: [CodexAdditionalRateLimit] { lastUsage?.additionalRateLimits ?? [] }
    var planType: CodexPlanType { CodexPlanType(rawPlan: plan) }

    var connectionStatus: String {
        if authState.isExpired() || (isEnabled && errorState == .tokenUnavailable && authState.isTrackable) {
            return String(localized: "codex.status.expired")
        }
        switch authState {
        case .notInstalled: return String(localized: "codex.status.notInstalled")
        case .noCredentials: return String(localized: "codex.status.noCredentials")
        case .apiKeyOnly: return String(localized: "codex.status.apiKey")
        case .chatgpt(_, _, let expiresAt):
            var status = String(localized: "codex.status.connected")
            let plan = planType == .unknown ? authState.planType : planType
            if plan != .unknown { status += " · " + plan.displayLabel }
            if let expiresAt {
                status += " · " + String(format: String(localized: "codex.status.validUntil"), expiresAt.formatted(date: .abbreviated, time: .omitted))
            }
            return status
        }
    }
}

extension CodexWindowSnapshot {
    /// The Codex snapshot of a resolved window: the same numbers and strings,
    /// with Codex's kind for the cadence.
    init(_ snapshot: ProviderWindowSnapshot) {
        self.init(
            kind: CodexWindowKind(snapshot.cadence),
            pct: snapshot.pct,
            utilization: snapshot.utilization,
            resetDate: snapshot.resetDate,
            windowDuration: snapshot.windowDuration,
            isIdle: snapshot.isIdle,
            relativeReset: snapshot.relativeReset,
            absoluteReset: snapshot.absoluteReset,
            pacing: snapshot.pacing
        )
    }
}
