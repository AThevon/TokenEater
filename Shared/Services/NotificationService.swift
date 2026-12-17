import Foundation
import UserNotifications

// MARK: - Usage Level

enum UsageLevel: Int, Comparable {
    case green = 0
    case orange = 1
    case red = 2

    static func < (lhs: UsageLevel, rhs: UsageLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Threshold-only level. Used as fallback and when smart color is disabled.
    static func from(pct: Int, thresholds: UsageThresholds = .default) -> UsageLevel {
        if pct >= thresholds.criticalPercent { return .red }
        if pct >= thresholds.warningPercent { return .orange }
        return .green
    }

    /// Mirrors `ThemeColors.smartLevel` so notifications align with the gauge
    /// color the user actually sees. Couples threshold severity with pacing
    /// severity, applies the reset-imminent override, and falls back to the
    /// pure threshold path when no resetDate / windowDuration is available.
    static func from(
        smartUtilization utilization: Double,
        resetDate: Date?,
        windowDuration: TimeInterval,
        thresholds: UsageThresholds = .default,
        pacingMargin: Double = 10,
        now: Date = Date(),
        profile: SmartColorProfile = .default
    ) -> UsageLevel {
        // Reuse the same decision tree as the gauge so the user-visible
        // signals stay in sync. We use the default theme since the threshold
        // logic only depends on `thresholds`, not on the colour palette.
        let level = ThemeColors.default.smartLevel(
            utilization: utilization,
            resetDate: resetDate,
            windowDuration: windowDuration,
            thresholds: thresholds,
            pacingMargin: pacingMargin,
            now: now,
            profile: profile
        )
        switch level {
        case .critical: return .red
        case .warning:  return .orange
        case .normal:   return .green
        }
    }
}

// MARK: - Notification Delegate

/// Allows notifications to display as banners even when the app is in the foreground.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

// MARK: - Surface

/// One metric the service tracks: Claude's buckets, and each alerting window
/// of the other providers. Its `name` keys the state machines
/// (`lastLevel_<name>`, `lastPacing_<name>`, `lastResetsAt_<name>`) and ends
/// the alert identifiers (`escalation_<name>`), so it never changes once
/// shipped.
private struct Surface {
    let name: String
    /// Which provider the alert is about. It goes in the banner subtitle and
    /// in the thread identifier, so macOS groups each provider's alerts
    /// together and every banner says who it is about.
    let provider: ProviderID
    let copy: AlertCopy

    /// Only Claude surfaces belong to an account: their identifiers carry the
    /// account the service speaks for. Every other provider keeps the
    /// identifiers its surfaces were born with.
    var isAccountScoped: Bool { provider == .claude }

    static let fiveHour = Surface(name: "fiveHour", provider: .claude, copy: .fiveHour)
    static let weekly = Surface(name: "weekly", provider: .claude, copy: .weekly)
    static let sonnet = Surface(name: "sonnet", provider: .claude, copy: .named("sonnet"))
    static let fable = Surface(name: "fable", provider: .claude, copy: .named("fable"))
}

/// Which strings an alert reads, and how its dates are written.
///
/// Deliberately shared between providers: a session window is a session
/// window whoever serves it, and the provider is named in the subtitle rather
/// than baked into every title. The Codex family used to duplicate all of
/// this with a "Codex " prefix, which meant Claude's alerts were the
/// anonymous ones and a third provider would have cost twenty more strings
/// to translate.
private struct AlertCopy {
    /// `notif.title.<titleFamily>.<level>`.
    let titleFamily: String
    /// `notif.body.<bodyFamily>.<level>`.
    let bodyFamily: String
    /// The window's own name, for the titles written around one ("%@ almost
    /// gone"): a model's name, or a short session's length.
    let subject: String?
    /// Windows shorter than a day render a countdown ("2h 15min left");
    /// longer ones render a weekday and time.
    let countdown: Bool
    /// The 5-hour window's orange title names the pace ("Burning the 5h").
    let pacingTitle: Bool
    /// `notif.title.reset.<resetFamily>`, the "your quota is back" alert.
    let resetFamily: String

    static let fiveHour = AlertCopy(
        titleFamily: "fivehour", bodyFamily: "fivehour", subject: nil,
        countdown: true, pacingTitle: true, resetFamily: "session"
    )
    static let weekly = named("weekly")

    /// A family whose every string is its own and whose dates are days.
    static func named(_ family: String, subject: String? = nil) -> AlertCopy {
        AlertCopy(
            titleFamily: family, bodyFamily: family, subject: subject,
            countdown: false, pacingTitle: false, resetFamily: family
        )
    }

    /// The copy a provider's window reads, nil for a window with none
    /// written for it (an unfamiliar length), which is tracked on screen but
    /// never alerted about.
    ///
    /// A short window that is not five hours keeps the 5-hour bodies (they
    /// never name the length) under a title that names its own; a daily one
    /// does the same with its own titles. Per-model windows name the model.
    ///
    /// - Parameter legacy: Codex, whose session window reads the 5-hour copy
    ///   whatever length it declares, as it always has.
    static func window(_ window: ProviderWindowSnapshot, legacy: Bool = false) -> AlertCopy? {
        if let model = window.modelID {
            return .named("model", subject: window.title ?? model)
        }
        switch window.cadence {
        case .session:
            guard !legacy, Int(window.windowDuration) != 5 * 3600 else { return .fiveHour }
            return AlertCopy(
                titleFamily: "session", bodyFamily: "fivehour", subject: window.label,
                countdown: true, pacingTitle: false, resetFamily: "session"
            )
        case .daily:
            return AlertCopy(
                titleFamily: "daily", bodyFamily: "fivehour", subject: nil,
                countdown: true, pacingTitle: false, resetFamily: "daily"
            )
        case .weekly: return .weekly
        case .monthly: return .named("monthly")
        case .other:
            // A window of no familiar length that has a name of its own (a
            // custom source's "Orb credits") reads like a model's pool.
            guard !legacy, let title = window.title, !title.isEmpty else { return nil }
            return .named("model", subject: title)
        }
    }
}

/// Where a provider's alerts live: their identifiers and state keys.
///
/// Codex's names are the ones 6.x shipped, frozen by
/// `CodexNotificationCharacterizationTests`: a renamed identifier doubles
/// banners, a renamed state key forgets every baseline and fires again. Its
/// two surfaces are named after the window (`codexSession`, `codexWeekly`),
/// and only those two alert. A provider added later gets names built from
/// its id and the window's (`<id>:<window id>`), which `ProviderID` and
/// `ProviderWindow` keep stable and unique, so no name is invented per
/// provider.
struct ProviderAlertNaming: Equatable {
    let provider: ProviderID
    /// True for Codex: the table of names 6.x shipped.
    let isLegacy: Bool

    init(_ provider: ProviderID) {
        self.provider = provider
        self.isLegacy = provider == .codex
    }

    /// The surface a window alerts under; nil when it never alerts.
    func surfaceName(for window: ProviderWindowSnapshot) -> String? {
        guard isLegacy else { return "\(provider.rawValue):\(window.id)" }
        guard window.isAccountWide else { return nil }
        switch window.cadence {
        case .session: return "codexSession"
        case .weekly: return "codexWeekly"
        case .daily, .monthly, .other: return nil
        }
    }

    /// The cadences that have a reminder, in the order they are scheduled.
    var reminderCadences: [WindowCadence] {
        isLegacy ? [.session, .weekly] : [.session, .daily, .weekly, .monthly]
    }

    func reminderID(_ cadence: WindowCadence) -> String {
        "reminder_\(provider.rawValue)_\(cadence.rawValue)"
    }

    func resetID(_ surface: String) -> String {
        isLegacy ? "codex_reset_\(surface)" : "reset_\(surface)"
    }

    func resetAtKey(_ surface: String) -> String {
        isLegacy ? "codexResetAt_\(surface)" : "resetAt_\(surface)"
    }

    func utilizationKey(_ surface: String) -> String {
        isLegacy ? "codexUtilization_\(surface)" : "utilization_\(surface)"
    }

    var tokenExpiredID: String { "\(provider.rawValue)_token_expired" }

    var tokenAlertFiredKey: String {
        isLegacy ? "lastCodexTokenExpiredFiredAt" : "lastTokenExpiredFiredAt_\(provider.rawValue)"
    }
}

private extension ProviderWindowSnapshot {
    /// The model a `model:` window meters (see `ProviderWindow.modelID`).
    var modelID: String? {
        ProviderWindow(id: id, usedPercent: 0, resetsAt: nil, duration: 0).modelID
    }

    // `isAccountWide` comes from the shared extension in DashboardSectionSummary.swift.
}

// MARK: - Notification Service

final class NotificationService: NotificationServiceProtocol {
    private let center: NotificationCenterProtocol
    private let state: NotificationStateStore
    /// The Claude account this service speaks for. Its suffix goes on every
    /// Claude identifier and thread, and its name in the subtitle, so two
    /// accounts crossing the same threshold post two banners instead of one
    /// replacing the other. Settable after init because the main account's
    /// service exists before the account list that names it. Codex and
    /// vendor alerts ignore it.
    var scope: NotificationScope

    init(
        center: NotificationCenterProtocol = LiveNotificationCenter(),
        stateStore: NotificationStateStore = UserDefaultsNotificationStateStore(),
        scope: NotificationScope = .main
    ) {
        self.center = center
        self.state = stateStore
        self.scope = scope
    }

    func setupDelegate() {
        center.setDelegate(NotificationDelegate.shared)
    }

    func requestPermission() {
        setupDelegate()
        center.requestAuthorization()
    }

    func checkAuthorizationStatus() async -> UNAuthorizationStatus {
        await center.authorizationStatus()
    }

    func sendTest(for provider: MetricProvider?) {
        let content = content(for: provider)
        content.title = String(localized: "notif.title.test")
        content.body = String(localized: "notif.body.test")
        send(id: "test_\(Date().timeIntervalSince1970)", content: content)
    }

    func sendTest(forClaudeAccount account: NotificationScope) {
        let content = content(for: .claude, scope: account)
        content.title = String(localized: "notif.title.test")
        content.body = String(localized: "notif.body.test")
        send(id: "test\(account.account.storageSuffix)_\(Date().timeIntervalSince1970)", content: content)
    }

    /// Every notification the app sends is built here, so none can ship
    /// without saying who it is about. The subtitle is the line macOS renders
    /// under the title; the thread identifier is what makes Notification
    /// Center stack a provider's alerts together instead of interleaving two
    /// providers' windows in one undifferentiated pile.
    ///
    /// A Claude alert carries the account it is about: its thread is the
    /// account's own (`claude.acct-<uuid>`), and once two accounts run, its
    /// subtitle names it ("Claude · Work"). The main account alone reads
    /// "Claude" in the "claude" thread, as it always has.
    private func content(
        for provider: MetricProvider?,
        scoped: Bool = true,
        scope explicitScope: NotificationScope? = nil
    ) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.sound = .default
        if let provider {
            content.subtitle = provider.displayName
            content.threadIdentifier = provider.rawValue
            if scoped, provider == .claude {
                let scope = explicitScope ?? self.scope
                content.threadIdentifier += scope.account.storageSuffix
                if let name = scope.displayName() {
                    content.subtitle = "\(provider.displayName) · \(name)"
                }
            }
        }
        return content
    }

    /// A Claude identifier as this service's account posts it: unchanged for
    /// the main account, suffixed with `.acct-<uuid>` for an added one.
    private func claudeID(_ base: String) -> String {
        base + scope.account.storageSuffix
    }

    /// The identifier of a surface's alert. Only Claude surfaces belong to an
    /// account; every other provider's keep the identifiers they were born with.
    private func surfaceID(_ base: String, _ surface: Surface) -> String {
        surface.isAccountScoped ? claudeID(base) : base
    }

    /// Every identifier an account's Claude alerts can use, pending reminders
    /// included. What `purge` sweeps, so a removed account leaves nothing
    /// behind in Notification Center.
    static func claudeIdentifiers(for account: AccountID) -> [String] {
        let surfaces: [Surface] = [.fiveHour, .weekly, .sonnet, .fable]
        let bases = surfaces.flatMap { ["escalation_\($0.name)", "recovery_\($0.name)"] }
            + [PacingZone.hot, .warning].map { "pacing_claude_\($0.rawValue)" }
            + ["escalation_extra", "recovery_extra", "reminder_session", "reminder_weekly", "token_expired"]
        return bases.map { $0 + account.storageSuffix }
    }

    func purge(account: AccountID, includingDelivered: Bool) {
        let ids = Self.claudeIdentifiers(for: account)
        center.removePending(identifiers: ids)
        if includingDelivered { center.removeDelivered(identifiers: ids) }
    }

    /// Prefixes an account-specific body with the account's name once
    /// several accounts run ("Work: ..."), so the line that says what to do
    /// also says where.
    private func named(_ body: String) -> String {
        guard let name = scope.displayName() else { return body }
        return String(format: NSLocalizedString("notif.body.account.prefix", comment: ""), name, body)
    }

    // MARK: - Main evaluation

    func evaluate(
        fiveHour: MetricSnapshot?,
        sevenDay: MetricSnapshot,
        sonnet: MetricSnapshot?,
        fable: MetricSnapshot?,
        sessionPacing: PacingZone?,
        weeklyPacing: PacingZone?,
        extraUsage: ExtraUsage?,
        toggles: NotificationToggles
    ) {
        // Master switch. When the user flipped notifications off in Settings,
        // we skip every per-event check (and also drop any pending scheduled
        // reminders so a switch-back doesn't fire stale ones).
        guard toggles.masterEnabled, toggles.claudeEnabled else {
            center.removePending(identifiers: [claudeID("reminder_session"), claudeID("reminder_weekly")])
            return
        }

        // Threshold / smart-aware notifications, one surface at a time.
        // No snapshot on a plan without the 5-hour window (Claude Ultra):
        // nothing to alert on, and the stored level stays as it was.
        if toggles.trackFiveHour, let fiveHour {
            checkSurface(.fiveHour, snapshot: fiveHour, pacing: sessionPacing, toggles: toggles)
        }
        if toggles.trackWeekly {
            checkSurface(.weekly, snapshot: sevenDay, pacing: weeklyPacing, toggles: toggles)
        }
        // Sonnet and Fable are model-scoped limits an account may not get:
        // with no limit in the response there is nothing to alert on.
        if toggles.trackSonnet, let sonnet {
            checkSurface(.sonnet, snapshot: sonnet, pacing: weeklyPacing, toggles: toggles)
        }
        if toggles.trackFable, let fable {
            checkSurface(.fable, snapshot: fable, pacing: weeklyPacing, toggles: toggles)
        }

        // Pacing zone transitions, gated independently from threshold alerts.
        if let zone = sessionPacing {
            checkPacingTransition(zone, surface: .fiveHour, toggles: toggles)
        }
        if let zone = weeklyPacing {
            checkPacingTransition(zone, surface: .weekly, toggles: toggles)
        }

        // Extra credits pool.
        if toggles.extraCredits, let extra = extraUsage, extra.isEnabled {
            checkExtraCredits(extra, toggles: toggles)
        }
    }

    // MARK: - Surface check

    /// - Parameter allowsRecovery: false for surfaces whose "you are back"
    ///   signal is delivered by a dedicated alert instead. Every provider but
    ///   Claude uses the explicit window-reset notification, so letting this
    ///   fire too would announce the same rollover twice.
    private func checkSurface(
        _ surface: Surface,
        snapshot: MetricSnapshot,
        pacing: PacingZone?,
        toggles: NotificationToggles,
        allowsRecovery: Bool = true
    ) {
        let key = "lastLevel_\(surface.name)"
        let previousRaw = state.lastLevel(forKey: key)
        let previous = UsageLevel(rawValue: previousRaw) ?? .green
        let absoluteLevel: UsageLevel = .from(pct: snapshot.pct, thresholds: toggles.thresholds)
        let current: UsageLevel = toggles.smartColorEnabled
            ? .from(smartUtilization: snapshot.utilization,
                    resetDate: snapshot.resetsAt,
                    windowDuration: snapshot.windowDuration,
                    thresholds: toggles.thresholds,
                    pacingMargin: toggles.pacingMargin,
                    profile: toggles.smartColorProfile)
            : absoluteLevel

        // Track the window reset boundary. A real reset moves `resets_at`
        // meaningfully forward (the window rolled); a mid-window refresh keeps
        // it stable. The recovery ("new cycle") alert is gated on this so it
        // no longer fires just because Smart Color eased the level back to
        // green mid-window (#244) - which produced a false "weekly reset"
        // notification on a random weekday. The baseline updates every call,
        // independent of the level-change guard below.
        let resetKey = "lastResetsAt_\(surface.name)"
        let previousReset = state.lastResetsAt(forKey: resetKey)
        let windowDidReset: Bool = {
            guard let now = snapshot.resetsAt, let previousReset else { return false }
            return now.timeIntervalSince(previousReset) > 3600
        }()
        if let resetsAt = snapshot.resetsAt {
            state.setLastResetsAt(resetsAt, forKey: resetKey)
        }

        // First observation of this surface: record where it stands and stay
        // quiet. A notification reports a transition, and there is nothing to
        // transition from yet. Without this an absent baseline reads as green,
        // so a provider enabled while already past a threshold announces itself
        // seconds later - which for an auto-detected provider is an alert the
        // user never asked for.
        guard state.hasBaseline(forKey: key) else {
            state.setLastLevel(current.rawValue, forKey: key)
            return
        }

        guard current != previous else { return }
        state.setLastLevel(current.rawValue, forKey: key)

        // When Smart Color escalates ABOVE the raw-threshold level, the alert is
        // driven by rate/projection, not by nearing the cap. The copy then says
        // "ahead of pace" instead of "almost capped", so a moderate % doesn't
        // read as a hard ceiling (see issue #187).
        let paceDriven = toggles.smartColorEnabled && current > absoluteLevel

        if current > previous {
            notifyEscalation(surface: surface, level: current, snapshot: snapshot, pacing: pacing, paceDriven: paceDriven)
        } else if current == .green && previous > .green && allowsRecovery && toggles.sendRecovery && windowDidReset {
            notifyRecovery(surface: surface, snapshot: snapshot)
        }
    }

    private func notifyEscalation(
        surface: Surface,
        level: UsageLevel,
        snapshot: MetricSnapshot,
        pacing: PacingZone?,
        paceDriven: Bool
    ) {
        let content = content(for: surface.provider)
        content.title = title(for: surface, level: level, pacing: pacing, paceDriven: paceDriven)
        content.body = body(for: surface, level: level, snapshot: snapshot, pacing: pacing, paceDriven: paceDriven)
        send(id: surfaceID("escalation_\(surface.name)", surface), content: content)
    }

    private func notifyRecovery(surface: Surface, snapshot: MetricSnapshot) {
        let content = content(for: surface.provider)
        content.title = localized("notif.title.\(surface.copy.titleFamily).green", subject: surface.copy.subject)
        content.body = recoveryBody(surface: surface, resetsAt: snapshot.resetsAt)
        send(id: surfaceID("recovery_\(surface.name)", surface), content: content)
    }

    // MARK: - Pacing transitions

    private func checkPacingTransition(_ zone: PacingZone, surface: Surface, toggles: NotificationToggles) {
        let key = "lastPacing_\(surface.name)"
        let previous = state.lastPacing(forKey: key) ?? PacingZone.onTrack.rawValue

        // Only fire on entry to a "loud" zone, and only if the toggle for that
        // zone is on. Recovery to chill / onTrack stays silent (the absence of
        // the alert IS the recovery signal).
        // Same first-observation rule as the level machine above: entering a
        // loud zone is a transition, and the first reading is not one.
        guard state.hasBaseline(forKey: key) else {
            state.setLastPacing(zone.rawValue, forKey: key)
            return
        }

        if zone.rawValue == previous { return }
        state.setLastPacing(zone.rawValue, forKey: key)

        switch zone {
        case .hot:
            guard toggles.pacingHot else { return }
            firePacing(zone: .hot, surface: surface)
        case .warning:
            guard toggles.pacingWarning else { return }
            firePacing(zone: .warning, surface: surface)
        case .chill, .onTrack:
            return
        }
    }

    /// The identifier carries the provider as well as the zone. It used to be
    /// the zone alone, so one provider going hot replaced the other provider's
    /// banner saying the same thing about a different account.
    private func firePacing(zone: PacingZone, surface: Surface) {
        let content = content(for: surface.provider)
        content.title = NSLocalizedString("notif.title.pacing.\(zone.rawValue)", comment: "")
        content.body = NSLocalizedString("notif.body.pacing.\(zone.rawValue)", comment: "")
        send(id: surfaceID("pacing_\(surface.provider.rawValue)_\(zone.rawValue)", surface), content: content)
    }

    // MARK: - Extra credits

    private func checkExtraCredits(_ extra: ExtraUsage, toggles: NotificationToggles) {
        let pct = Int(extra.utilization ?? 0)
        let level = UsageLevel.from(pct: pct, thresholds: toggles.thresholds)
        let key = "lastLevel_extra"
        let previousRaw = state.lastLevel(forKey: key)
        let previous = UsageLevel(rawValue: previousRaw) ?? .green
        guard level != previous else { return }
        state.setLastLevel(level.rawValue, forKey: key)

        switch level {
        case .orange, .red:
            let content = content(for: .claude)
            let extraKey = level == .red ? "red" : "orange"
            content.title = NSLocalizedString("notif.title.extra.\(extraKey)", comment: "")
            content.body = String(format: NSLocalizedString("notif.body.extra.\(extraKey)", comment: ""), pct)
            send(id: claudeID("escalation_extra"), content: content)
        case .green where previous > .green && toggles.sendRecovery:
            let content = content(for: .claude)
            content.title = String(localized: "notif.title.extra.green")
            content.body = String(localized: "notif.body.extra.green")
            send(id: claudeID("recovery_extra"), content: content)
        default:
            return
        }
    }

    // MARK: - Other providers

    /// Every provider but Claude, read from its windows. Codex runs through
    /// here like any other: its two surfaces, identifiers and state keys come
    /// from its naming table (`ProviderAlertNaming`), so nothing it leaves
    /// behind changed when it stopped having a method of its own.
    func evaluate(provider: ProviderID, windows: [ProviderWindowSnapshot], toggles: NotificationToggles) {
        guard let naming = alertNaming(for: provider) else { return }
        let switches = toggles.toggles(for: provider)
        guard toggles.masterEnabled, switches.enabled else {
            cancelReminders(provider: provider)
            return
        }

        let surfaced: [(window: ProviderWindowSnapshot, surface: Surface)] = windows.compactMap { window in
            guard let name = naming.surfaceName(for: window),
                  let copy = AlertCopy.window(window, legacy: naming.isLegacy) else { return nil }
            if window.modelID != nil, !switches.trackModels { return nil }
            return (window, Surface(name: name, provider: provider, copy: copy))
        }

        // The rollover alert runs before the level machine so a reset is
        // announced as "quota is back", not as a level dip. They keep separate
        // state keys, so the order is a readability choice, not a dependency.
        if switches.windowReset {
            for entry in surfaced {
                checkWindowReset(entry.window, surface: entry.surface, naming: naming)
            }
        }

        // One state machine per surface, fed by its first window: the
        // account-wide ones by cadence (session, daily, weekly, monthly),
        // then the per-model ones in the order the provider listed them.
        var seen = Set<String>()
        let primary = surfaced
            .filter { seen.insert($0.surface.name).inserted }
            .enumerated()
            .sorted { lhs, rhs in
                let l = Self.alertOrder(lhs.element.window), r = Self.alertOrder(rhs.element.window)
                return l != r ? l < r : lhs.offset < rhs.offset
            }
            .map(\.element)

        for entry in primary {
            let namedPool = entry.window.cadence == .other && entry.window.title?.isEmpty == false
            let tracked = entry.window.modelID != nil || switches.tracks(entry.window.cadence)
                || (namedPool && switches.trackModels)
            guard tracked else { continue }
            checkSurface(entry.surface, snapshot: entry.window.metricSnapshot, pacing: entry.window.pacing?.zone,
                         toggles: toggles, allowsRecovery: false)
        }

        // Pacing transitions read the account-wide windows only: a model's
        // pool going hot is already its own escalation.
        for entry in primary where entry.window.isAccountWide {
            if let zone = entry.window.pacing?.zone {
                checkPacingTransition(zone, surface: entry.surface, toggles: toggles)
            }
        }

        scheduleResetReminders(provider: provider, windows: windows, naming: naming, switches: switches, toggles: toggles)
    }

    func notifyTokenExpired(provider: ProviderID, toggles: NotificationToggles) {
        guard let naming = alertNaming(for: provider) else { return }
        let switches = toggles.toggles(for: provider)
        guard toggles.masterEnabled, switches.enabled, switches.tokenExpired else { return }
        let now = Date()
        // Same de-dupe budget as the Claude token alert: at most one per hour,
        // however many refreshes fail in between.
        if let last = state.tokenAlertFiredAt(forKey: naming.tokenAlertFiredKey),
           now.timeIntervalSince(last) < 3600 { return }
        state.setTokenAlertFiredAt(now, forKey: naming.tokenAlertFiredKey)

        let content = content(for: provider)
        if naming.isLegacy {
            content.title = String(localized: "notif.title.codex.token")
            content.body = String(localized: "notif.body.codex.token")
        } else {
            // TokenEater never signs in for a provider: the alert hands over
            // the command that does, the one its descriptor declares.
            content.title = String(localized: "notif.title.provider.token")
            let command = ProviderRegistry.descriptor(for: provider)?.setup.loginCommand ?? ""
            content.body = command.isEmpty
                ? String(localized: "notif.body.provider.token.nocommand")
                : String(format: NSLocalizedString("notif.body.login.expired.dir", comment: ""), command)
        }
        send(id: naming.tokenExpiredID, content: content)
    }

    func cancelReminders(provider: ProviderID) {
        let naming = ProviderAlertNaming(provider)
        center.removePending(identifiers: naming.reminderCadences.map(naming.reminderID))
    }

    /// Every identifier a provider's alerts can use for `windowIDs`, pending
    /// reminders included. What `purge(provider:windowIDs:)` sweeps.
    static func providerIdentifiers(for provider: ProviderID, windowIDs: [String]) -> [String] {
        let naming = ProviderAlertNaming(provider)
        let surfaces = windowIDs.map { "\(provider.rawValue):\($0)" }
        return surfaces.flatMap { ["escalation_\($0)", "recovery_\($0)", naming.resetID($0)] }
            + [PacingZone.hot, .warning].map { "pacing_\(provider.rawValue)_\($0.rawValue)" }
            + naming.reminderCadences.map(naming.reminderID)
            + [naming.tokenExpiredID]
    }

    func purge(provider: ProviderID, windowIDs: [String]) {
        guard provider != .claude, !ProviderRegistry.isBuiltIn(provider) else { return }
        let ids = Self.providerIdentifiers(for: provider, windowIDs: windowIDs)
        center.removePending(identifiers: ids)
        center.removeDelivered(identifiers: ids)
    }

    /// The naming of a provider that alerts: not Claude (whose alerts are
    /// `evaluate(fiveHour:...)`), registered, and declaring notifications.
    private func alertNaming(for provider: ProviderID) -> ProviderAlertNaming? {
        guard provider != .claude,
              let descriptor = ProviderRegistry.descriptor(for: provider),
              descriptor.supports(.notifications) else { return nil }
        return ProviderAlertNaming(provider)
    }

    /// Session, daily, weekly, monthly, then per-model windows.
    private static func alertOrder(_ window: ProviderWindowSnapshot) -> Int {
        if window.modelID != nil { return 4 }
        switch window.cadence {
        case .session: return 0
        case .daily: return 1
        case .weekly: return 2
        case .monthly: return 3
        case .other: return 5
        }
    }

    /// Fires once when a window genuinely rolls over. The decision itself lives
    /// in `CodexResetDetector`, which reads any provider's windows; this only
    /// persists the two observations it compares. Its state keys are separate
    /// from `checkSurface`'s so the two state machines cannot consume each
    /// other's baseline.
    private func checkWindowReset(_ window: ProviderWindowSnapshot, surface: Surface, naming: ProviderAlertNaming) {
        guard let resetDate = window.resetDate else { return }

        let resetKey = naming.resetAtKey(surface.name)
        let utilizationKey = naming.utilizationKey(surface.name)

        let previous = state.lastResetsAt(forKey: resetKey).map {
            CodexResetDetector.Observation(usedPercent: state.lastUtilization(forKey: utilizationKey) ?? 0, resetAt: $0)
        }
        let current = CodexResetDetector.Observation(usedPercent: window.utilization, resetAt: resetDate)
        let didReset = CodexResetDetector.didReset(
            previous: previous,
            current: current,
            windowDuration: window.windowDuration
        )

        state.setLastResetsAt(resetDate, forKey: resetKey)
        state.setLastUtilization(window.utilization, forKey: utilizationKey)

        guard didReset else { return }

        let family = surface.copy.resetFamily
        let content = content(for: surface.provider)
        content.title = localized("notif.title.reset.\(family)", subject: surface.copy.subject)
        // A session's next reset is hours away: its time of day says it all.
        // Anything longer needs the day.
        let when = family == "session"
            ? NotificationBodyFormatter.formatTime(resetDate)
            : NotificationBodyFormatter.formatDateTime(resetDate)
        content.body = String(format: NSLocalizedString("notif.body.reset.\(family)", comment: ""), when)
        send(id: naming.resetID(surface.name), content: content)
    }

    /// Reminders reuse the Claude offsets so one setting drives every
    /// provider: the session one for windows shorter than a week (session,
    /// daily), the weekly one for the rest. Only the account-wide windows get
    /// one. Idle windows are skipped: their deadline is recomputed as
    /// `now + window` on every poll, so a reminder against it would be
    /// rescheduled forever and never describe a real deadline.
    private func scheduleResetReminders(
        provider: ProviderID,
        windows: [ProviderWindowSnapshot],
        naming: ProviderAlertNaming,
        switches: ProviderNotificationToggles,
        toggles: NotificationToggles
    ) {
        cancelReminders(provider: provider)

        for cadence in naming.reminderCadences where switches.remindsBefore(cadence) {
            guard let window = windows.first(where: { $0.isAccountWide && $0.cadence == cadence }),
                  !window.isIdle else { continue }
            let offset = (cadence == .session || cadence == .daily)
                ? toggles.resetReminderSessionOffsetMinutes
                : toggles.resetReminderWeeklyOffsetMinutes
            guard let target = window.resetDate?.addingTimeInterval(-Double(offset) * 60),
                  target.timeIntervalSinceNow > 0 else { continue }
            let duration = formatReminderDuration(minutes: offset)
            schedule(
                id: naming.reminderID(cadence),
                title: String(format: NSLocalizedString("notif.title.reminder.\(cadence.rawValue)", comment: ""), duration),
                body: NSLocalizedString("notif.body.reminder.\(cadence.rawValue)", comment: ""),
                fireDate: target,
                provider: provider
            )
        }
    }

    // MARK: - Vendor health (outage / restored)

    /// Edge-triggered, exactly mirroring `checkSurface`'s dedup model: persist
    /// the last health under a UserDefaults key, bail when unchanged, then fire
    /// once on healthy->degraded/down and once on ->healthy. Planned maintenance
    /// is shown in the UI but never notified, and is NOT persisted, so it can't
    /// produce a phantom "restored" alert when the window ends.
    func checkVendorHealth(_ status: VendorStatus, toggles: NotificationToggles) {
        // `Vendor` only knows Claude today, and an outage alert is about that
        // provider, so it follows that provider's master.
        guard toggles.masterEnabled, toggles.claudeEnabled else { return }
        let key = "lastVendorHealth_\(status.vendor.rawValue)"
        let previous = VendorHealth(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .healthy
        let current = status.health
        guard current != previous else { return }

        // Planned maintenance: don't advance state, don't notify.
        if current != .healthy, status.isMaintenanceOnly { return }

        UserDefaults.standard.set(current.rawValue, forKey: key)

        if current == .healthy {
            guard toggles.vendorRestored else { return }
            let content = content(for: .claude, scoped: false)
            content.title = NSLocalizedString("notif.title.status.\(status.vendor.rawValue).restored", comment: "")
            content.body = NSLocalizedString("notif.body.status.\(status.vendor.rawValue).restored", comment: "")
            send(id: "vendor_restored_\(status.vendor.rawValue)", content: content)
        } else {
            guard toggles.vendorDegraded else { return }
            let levelKey = current == .down ? "down" : "degraded"
            let content = content(for: .claude, scoped: false)
            content.title = NSLocalizedString("notif.title.status.\(status.vendor.rawValue).\(levelKey)", comment: "")
            // Prefer the live incident headline; fall back to generic copy.
            if let incident = status.activeIncidents.first {
                content.body = incident.name
            } else {
                content.body = NSLocalizedString("notif.body.status.\(status.vendor.rawValue).\(levelKey)", comment: "")
            }
            send(id: "vendor_outage_\(status.vendor.rawValue)", content: content)
        }
    }

    // MARK: - Token expired

    /// A 401 that is not the routine wait for Claude Code's next run: a
    /// refused or timed-out Keychain read, a shadowed item, a revoked token.
    /// These tend to persist, and "reconnect" does not fix most of them, so
    /// the alert fires once per run of failures and points at the popover,
    /// which names the actual cause. `endTokenAlertEpisode()` re-arms it.
    func notifyTokenExpired(toggles: NotificationToggles) {
        guard toggles.masterEnabled, toggles.claudeEnabled, toggles.tokenExpired else { return }
        guard !state.tokenAlertSent() else { return }
        state.setTokenAlertSent(true)

        let content = content(for: .claude)
        content.title = String(localized: "notif.title.token")
        content.body = named(String(localized: "notif.body.token"))
        send(id: claudeID("token_expired"), content: content)
    }

    func endTokenAlertEpisode() {
        // Runs on every successful refresh: write only when there is
        // something to clear.
        if state.tokenAlertSent() { state.setTokenAlertSent(false) }
    }

    /// The Claude Code login has been expired long enough that nothing is
    /// renewing it. One alert per expiry episode, keyed on the expiry date
    /// itself: the same login stays announced across ticks and relaunches,
    /// and a renewed login expires later, which opens the next episode.
    func notifyLoginExpired(since expiredAt: Date, toggles: NotificationToggles) {
        guard toggles.masterEnabled, toggles.claudeEnabled, toggles.tokenExpired else { return }
        if let announced = state.loginExpiredAlertedFor(), announced >= expiredAt { return }
        state.setLoginExpiredAlertedFor(expiredAt)

        let content = content(for: .claude)
        content.title = String(localized: "notif.title.login.expired")
        // A login kept in its own folder is renewed by launching Claude Code
        // on that folder, so the alert hands over that exact command.
        let renew = scope.loginCommand().map {
            String(format: NSLocalizedString("notif.body.login.expired.dir", comment: ""), $0)
        } ?? String(localized: "notif.body.login.expired")
        content.body = named(renew)
        send(id: claudeID("token_expired"), content: content)
    }

    // MARK: - Reset reminders (scheduled)

    func scheduleResetReminders(
        sessionResetsAt: Date?,
        weeklyResetsAt: Date?,
        toggles: NotificationToggles
    ) {
        // Cancel previous schedules so a moving target doesn't pile up. Also
        // the way a muted provider loses its pending reminders.
        center.removePending(identifiers: [claudeID("reminder_session"), claudeID("reminder_weekly")])
        guard toggles.masterEnabled, toggles.claudeEnabled else { return }

        if toggles.resetReminderSession,
           let target = sessionResetsAt?.addingTimeInterval(-Double(toggles.resetReminderSessionOffsetMinutes) * 60),
           target.timeIntervalSinceNow > 0 {
            let duration = formatReminderDuration(minutes: toggles.resetReminderSessionOffsetMinutes)
            let titleTemplate = NSLocalizedString("notif.title.reminder.session", comment: "")
            schedule(
                id: claudeID("reminder_session"),
                title: String(format: titleTemplate, duration),
                body: NSLocalizedString("notif.body.reminder.session", comment: ""),
                fireDate: target,
                provider: .claude
            )
        }
        if toggles.resetReminderWeekly,
           let target = weeklyResetsAt?.addingTimeInterval(-Double(toggles.resetReminderWeeklyOffsetMinutes) * 60),
           target.timeIntervalSinceNow > 0 {
            let duration = formatReminderDuration(minutes: toggles.resetReminderWeeklyOffsetMinutes)
            let titleTemplate = NSLocalizedString("notif.title.reminder.weekly", comment: "")
            schedule(
                id: claudeID("reminder_weekly"),
                title: String(format: titleTemplate, duration),
                body: NSLocalizedString("notif.body.reminder.weekly", comment: ""),
                fireDate: target,
                provider: .claude
            )
        }
    }

    /// Renders a human-readable duration matching the picker labels in the
    /// settings UI: "1 h", "2 h" for round-hour values, "5 min", "30 min" for
    /// minute-resolution offsets.
    private func formatReminderDuration(minutes: Int) -> String {
        if minutes >= 60, minutes % 60 == 0 {
            let hours = minutes / 60
            return String(format: NSLocalizedString("notif.duration.hours", comment: ""), hours)
        }
        return String(format: NSLocalizedString("notif.duration.minutes", comment: ""), minutes)
    }

    private func schedule(id: String, title: String, body: String, fireDate: Date, provider: MetricProvider) {
        let content = content(for: provider)
        content.title = title
        content.body = body

        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        center.add(request)
    }

    // MARK: - Title / body lookups

    private func title(for surface: Surface, level: UsageLevel, pacing: PacingZone?, paceDriven: Bool) -> String {
        // Runtime-composed keys must go through `NSLocalizedString` to actually
        // hit the .strings file. `String(localized: String.LocalizationValue(_))`
        // takes a runtime String as a default value rather than as a key, so it
        // happily returns the literal "notif.title.fivehour.green" if used here.
        // PacingZone.onTrack has rawValue "onTrack" (camelCase) but the strings
        // use lowercase to keep keys stylistically aligned, so we normalise.
        let copy = surface.copy

        // Day-long and longer buckets escalated by pace (not raw usage):
        // rate-oriented title instead of the absolute "almost capped" wording.
        if paceDriven, level != .green, !copy.countdown {
            return localized("notif.title.\(copy.titleFamily).pace", subject: copy.subject)
        }
        // The 5-hour window gets the pacing-qualified title on every provider:
        // the nuance was written for Claude's window, and OpenAI's session
        // window is the same kind of window with the same pacing data.
        if copy.pacingTitle, level == .orange, let pacing {
            return localized("notif.title.\(copy.titleFamily).orange.\(pacing.rawValue.lowercased())", subject: copy.subject)
        }
        let levelKey = level == .red ? "red" : (level == .orange ? "orange" : "green")
        return localized("notif.title.\(copy.titleFamily).\(levelKey)", subject: copy.subject)
    }

    private func body(for surface: Surface, level: UsageLevel, snapshot: MetricSnapshot, pacing: PacingZone?, paceDriven: Bool) -> String {
        let copy = surface.copy
        let family = copy.bodyFamily
        // Pace-driven escalation on a day-long or longer bucket: a
        // rate-oriented body that doesn't imply a hard ceiling. No date arg
        // (format ignores extras). Must match the guard in `title(for:)`
        // exactly. It once read `!= .fiveHour` while the title read the
        // countdown flag, so a pace-driven Codex session escalation looked up
        // a `.pace` body that exists in neither language, and the
        // notification body read as the key itself.
        if paceDriven, level != .green, !copy.countdown {
            return NSLocalizedString("notif.body.\(family).pace", comment: "")
        }
        let resetsAt = snapshot.resetsAt
        if copy.countdown {
            if let resetsAt, resetsAt.timeIntervalSinceNow > 0 {
                let countdown = NotificationBodyFormatter.formatCountdown(from: Date(), to: resetsAt)
                let pacingKey = (level == .orange) ? (pacing?.rawValue.lowercased() ?? "ontrack") : "red"
                let key = level == .red
                    ? "notif.body.\(family).red"
                    : "notif.body.\(family).orange.\(pacingKey)"
                return String(format: NSLocalizedString(key, comment: ""), countdown)
            }
        } else if let resetsAt, resetsAt.timeIntervalSinceNow > 0 {
            let dateTime = NotificationBodyFormatter.formatDateTime(resetsAt)
            let key = level == .red
                ? "notif.body.\(family).red"
                : "notif.body.\(family).orange"
            return String(format: NSLocalizedString(key, comment: ""), dateTime)
        }
        return level == .red
            ? NSLocalizedString("notif.body.\(family).red.fallback", comment: "")
            : NSLocalizedString("notif.body.\(family).orange.fallback", comment: "")
    }

    private func recoveryBody(surface: Surface, resetsAt: Date?) -> String {
        let family = surface.copy.bodyFamily
        guard let resetsAt, resetsAt.timeIntervalSinceNow > 0 else {
            return NSLocalizedString("notif.body.\(family).green.fallback", comment: "")
        }
        let when = surface.copy.countdown
            ? NotificationBodyFormatter.formatTime(resetsAt)
            : NotificationBodyFormatter.formatDateTime(resetsAt)
        return String(format: NSLocalizedString("notif.body.\(family).green", comment: ""), when)
    }

    /// A title that may name its window: "%@ almost gone" reads the model's
    /// name. A title with no placeholder is returned as it is.
    private func localized(_ key: String, subject: String?) -> String {
        let template = NSLocalizedString(key, comment: "")
        guard let subject, template.contains("%@") else { return template }
        return String(format: template, subject)
    }

    // MARK: - Send

    private func send(id: String, content: UNMutableNotificationContent) {
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        center.add(request)
    }
}
