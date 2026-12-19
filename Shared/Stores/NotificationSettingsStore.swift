import Foundation

/// Notification-domain slice of the user settings. Extracted from SettingsStore
/// as part of the fat-store split, same pattern as `PacingSettingsStore`. Owns
/// the master switch + every per-event toggle and its own UserDefaults
/// persistence. No shared-file mirror: the widget doesn't render notifications.
///
/// `enabled` is the master switch: when off, `NotificationService.evaluate`
/// bails out before touching the per-event toggles, so the user keeps their
/// granular config while silencing the whole pipeline.
@MainActor
final class NotificationSettingsStore: ObservableObject {
    @Published var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: "notificationsEnabled") }
    }
    @Published var trackFiveHour: Bool {
        didSet { UserDefaults.standard.set(trackFiveHour, forKey: "notifTrackFiveHour") }
    }
    @Published var trackWeekly: Bool {
        didSet { UserDefaults.standard.set(trackWeekly, forKey: "notifTrackWeekly") }
    }
    @Published var trackSonnet: Bool {
        didSet { UserDefaults.standard.set(trackSonnet, forKey: "notifTrackSonnet") }
    }
    @Published var trackFable: Bool {
        didSet { UserDefaults.standard.set(trackFable, forKey: "notifTrackFable") }
    }
    /// When false, only escalations (orange / red) fire. Recovery to green stays silent.
    @Published var sendRecovery: Bool {
        didSet { UserDefaults.standard.set(sendRecovery, forKey: "notifSendRecovery") }
    }
    /// Pacing zone transitions
    @Published var pacingHot: Bool {
        didSet { UserDefaults.standard.set(pacingHot, forKey: "notifPacingHot") }
    }
    @Published var pacingWarning: Bool {
        didSet { UserDefaults.standard.set(pacingWarning, forKey: "notifPacingWarning") }
    }
    /// Scheduled reminders (user-configurable offset before reset).
    @Published var resetReminderSession: Bool {
        didSet { UserDefaults.standard.set(resetReminderSession, forKey: "notifResetReminderSession") }
    }
    @Published var resetReminderWeekly: Bool {
        didSet { UserDefaults.standard.set(resetReminderWeekly, forKey: "notifResetReminderWeekly") }
    }
    /// Minutes before the 5h session resets at which to fire the reminder.
    /// Defaults to 15. Allowed values are validated by the picker, not enforced here.
    @Published var resetReminderSessionOffset: Int {
        didSet { UserDefaults.standard.set(resetReminderSessionOffset, forKey: "notifResetReminderSessionOffset") }
    }
    /// Minutes before the weekly bucket resets at which to fire the reminder.
    /// Defaults to 60.
    @Published var resetReminderWeeklyOffset: Int {
        didSet { UserDefaults.standard.set(resetReminderWeeklyOffset, forKey: "notifResetReminderWeeklyOffset") }
    }
    /// Paid extra credits pool transitions
    @Published var extraCredits: Bool {
        didSet { UserDefaults.standard.set(extraCredits, forKey: "notifExtraCredits") }
    }
    /// Token expired / authentication issues
    @Published var tokenExpired: Bool {
        didSet { UserDefaults.standard.set(tokenExpired, forKey: "notifTokenExpired") }
    }
    /// Vendor outage: notify when a monitored vendor goes degraded/down.
    @Published var vendorDegraded: Bool {
        didSet { UserDefaults.standard.set(vendorDegraded, forKey: "notifVendorDegraded") }
    }
    /// Vendor outage: notify when a monitored vendor recovers.
    @Published var vendorRestored: Bool {
        didSet { UserDefaults.standard.set(vendorRestored, forKey: "notifVendorRestored") }
    }

    // MARK: - Per-provider masters

    /// Claude sub-master, the mirror of `codexEnabled`. Both sit under
    /// `enabled`, which still silences everything. Without this one, muting a
    /// single provider was something only OpenAI could do.
    @Published var claudeEnabled: Bool {
        didSet { UserDefaults.standard.set(claudeEnabled, forKey: "notifClaudeEnabled") }
    }

    /// Codex sub-master. Independent of `enabled`, which still gates everything.
    @Published var codexEnabled: Bool {
        didSet { UserDefaults.standard.set(codexEnabled, forKey: "notifCodexEnabled") }
    }
    @Published var codexTrackSession: Bool {
        didSet { UserDefaults.standard.set(codexTrackSession, forKey: "notifCodexTrackSession") }
    }
    @Published var codexTrackWeekly: Bool {
        didSet { UserDefaults.standard.set(codexTrackWeekly, forKey: "notifCodexTrackWeekly") }
    }
    /// The "quota is back" alert. On by default: it is the reason most people
    /// track a rate-limited tool in the first place.
    @Published var codexWindowReset: Bool {
        didSet { UserDefaults.standard.set(codexWindowReset, forKey: "notifCodexWindowReset") }
    }
    @Published var codexResetReminderSession: Bool {
        didSet { UserDefaults.standard.set(codexResetReminderSession, forKey: "notifCodexResetReminderSession") }
    }
    @Published var codexResetReminderWeekly: Bool {
        didSet { UserDefaults.standard.set(codexResetReminderWeekly, forKey: "notifCodexResetReminderWeekly") }
    }
    @Published var codexTokenExpired: Bool {
        didSet { UserDefaults.standard.set(codexTokenExpired, forKey: "notifCodexTokenExpired") }
    }

    init() {
        // Defaults below apply only on first launch (no value yet in
        // UserDefaults) - per `SettingsDefaults.bool/int` semantics.
        self.enabled = SettingsDefaults.bool(key: "notificationsEnabled", default: true)
        self.trackFiveHour = SettingsDefaults.bool(key: "notifTrackFiveHour", default: true)
        self.trackWeekly = SettingsDefaults.bool(key: "notifTrackWeekly", default: true)
        self.trackSonnet = SettingsDefaults.bool(key: "notifTrackSonnet", default: false)
        self.trackFable = SettingsDefaults.bool(key: "notifTrackFable", default: true)
        self.sendRecovery = SettingsDefaults.bool(key: "notifSendRecovery", default: true)
        self.pacingHot = SettingsDefaults.bool(key: "notifPacingHot", default: true)
        self.pacingWarning = SettingsDefaults.bool(key: "notifPacingWarning", default: false)
        self.resetReminderSession = SettingsDefaults.bool(key: "notifResetReminderSession", default: false)
        self.resetReminderWeekly = SettingsDefaults.bool(key: "notifResetReminderWeekly", default: false)
        self.resetReminderSessionOffset = SettingsDefaults.int(key: "notifResetReminderSessionOffset", default: 15)
        self.resetReminderWeeklyOffset = SettingsDefaults.int(key: "notifResetReminderWeeklyOffset", default: 60)
        self.extraCredits = SettingsDefaults.bool(key: "notifExtraCredits", default: true)
        self.tokenExpired = Self.seededTokenExpired()
        self.vendorDegraded = SettingsDefaults.bool(key: "notifVendorDegraded", default: true)
        self.vendorRestored = SettingsDefaults.bool(key: "notifVendorRestored", default: true)
        self.claudeEnabled = SettingsDefaults.bool(key: "notifClaudeEnabled", default: true)
        self.codexEnabled = SettingsDefaults.bool(key: "notifCodexEnabled", default: true)
        self.codexTrackSession = SettingsDefaults.bool(key: "notifCodexTrackSession", default: true)
        self.codexTrackWeekly = SettingsDefaults.bool(key: "notifCodexTrackWeekly", default: true)
        self.codexWindowReset = SettingsDefaults.bool(key: "notifCodexWindowReset", default: true)
        self.codexResetReminderSession = SettingsDefaults.bool(key: "notifCodexResetReminderSession", default: false)
        self.codexResetReminderWeekly = SettingsDefaults.bool(key: "notifCodexResetReminderWeekly", default: false)
        self.codexTokenExpired = SettingsDefaults.bool(key: "notifCodexTokenExpired", default: false)
    }

    /// The Claude login-expired alert is on for new installs and stays off
    /// for anyone who had the app before, whether or not they ever touched
    /// the toggle. It used to default to off, which suited an alert repeated
    /// every hour for as long as the token failed. Both of its forms now fire
    /// once: the expired-login alert once per expiry, an hour after the login
    /// expired, and the generic one once per run of failures, until a refresh
    /// succeeds. It is also the only way someone who lives in the Claude
    /// desktop app learns that the numbers stopped moving (#268), which is
    /// what tips the default to on. The resolved value is written back
    /// on first read so the decision is taken once, not on every launch: an
    /// unsaved default would otherwise flip to "existing install" the moment
    /// onboarding completes.
    private static func seededTokenExpired(defaults: UserDefaults = .standard) -> Bool {
        if let saved = defaults.object(forKey: "notifTokenExpired") as? Bool { return saved }
        let value = tokenExpiredDefault(
            isExistingInstall: defaults.object(forKey: "hasCompletedOnboarding") != nil
        )
        defaults.set(value, forKey: "notifTokenExpired")
        return value
    }

    static func tokenExpiredDefault(isExistingInstall: Bool) -> Bool { !isExistingInstall }

    // MARK: - Other providers

    /// Bumped on every write of another provider's switch, so a view reading
    /// them through `toggles(for:)` repaints.
    @Published private(set) var providerTogglesRevision = 0

    /// Every switch of `ProviderNotificationToggles`, with the name its key
    /// ends in and its first-launch default. Codex's keep their 6.x keys
    /// (`notifCodex*`, the properties above) and never read this.
    static let providerSwitches: [(path: WritableKeyPath<ProviderNotificationToggles, Bool>, name: String, default: Bool)] = [
        (\.enabled, "enabled", true),
        (\.trackSession, "trackSession", true),
        (\.trackDaily, "trackDaily", true),
        (\.trackWeekly, "trackWeekly", true),
        (\.trackMonthly, "trackMonthly", true),
        (\.trackModels, "trackModels", true),
        (\.windowReset, "windowReset", true),
        (\.resetReminderSession, "resetReminderSession", false),
        (\.resetReminderDaily, "resetReminderDaily", false),
        (\.resetReminderWeekly, "resetReminderWeekly", false),
        (\.resetReminderMonthly, "resetReminderMonthly", false),
        // Off, like Codex's: the alert repeats every hour while the login fails.
        (\.tokenExpired, "tokenExpired", false),
    ]

    /// Where one switch of a provider added after Codex is stored: its
    /// descriptor's `notificationsEnabled` for the sub-master
    /// (`provider.<id>.notifications.enabled`), siblings of it for the rest.
    static func key(_ name: String, for provider: ProviderID) -> String {
        let enabledKey = ProviderRegistry.descriptor(for: provider)?.storage.notificationsEnabled
            ?? ProviderStorageKeys.namespaced(provider).notificationsEnabled
        guard name != "enabled" else { return enabledKey }
        let base = enabledKey.hasSuffix(".enabled") ? String(enabledKey.dropLast(".enabled".count)) : enabledKey
        return base + "." + name
    }

    /// One provider's switches as stored: Codex's properties, or the keys
    /// of a provider added after it. Not for Claude.
    func toggles(for provider: ProviderID) -> ProviderNotificationToggles {
        if provider == .codex { return codexToggles }
        var toggles = ProviderNotificationToggles()
        for entry in Self.providerSwitches {
            toggles[keyPath: entry.path] = SettingsDefaults.bool(key: Self.key(entry.name, for: provider), default: entry.default)
        }
        return toggles
    }

    /// Writes one switch of a provider: through Codex's own property, or
    /// under the provider's key.
    func setToggle(_ path: WritableKeyPath<ProviderNotificationToggles, Bool>, to value: Bool, for provider: ProviderID) {
        if provider == .codex {
            var toggles = codexToggles
            toggles[keyPath: path] = value
            applyCodex(toggles)
            return
        }
        guard let entry = Self.providerSwitches.first(where: { $0.path == path }) else { return }
        UserDefaults.standard.set(value, forKey: Self.key(entry.name, for: provider))
        providerTogglesRevision += 1
    }

    /// Every registered provider's switches but Claude's and Codex's, for
    /// `NotificationToggles.providers`.
    func otherProviderToggles() -> [ProviderID: ProviderNotificationToggles] {
        var all: [ProviderID: ProviderNotificationToggles] = [:]
        for descriptor in ProviderRegistry.others where descriptor.id != .codex {
            all[descriptor.id] = toggles(for: descriptor.id)
        }
        return all
    }

    /// Back to the first-launch defaults, for every provider added after Codex.
    func resetOtherProviderToggles() {
        for descriptor in ProviderRegistry.others where descriptor.id != .codex {
            for entry in Self.providerSwitches {
                UserDefaults.standard.set(entry.default, forKey: Self.key(entry.name, for: descriptor.id))
            }
        }
        providerTogglesRevision += 1
    }

    private func applyCodex(_ toggles: ProviderNotificationToggles) {
        if codexEnabled != toggles.enabled { codexEnabled = toggles.enabled }
        if codexTrackSession != toggles.trackSession { codexTrackSession = toggles.trackSession }
        if codexTrackWeekly != toggles.trackWeekly { codexTrackWeekly = toggles.trackWeekly }
        if codexWindowReset != toggles.windowReset { codexWindowReset = toggles.windowReset }
        if codexResetReminderSession != toggles.resetReminderSession { codexResetReminderSession = toggles.resetReminderSession }
        if codexResetReminderWeekly != toggles.resetReminderWeekly { codexResetReminderWeekly = toggles.resetReminderWeekly }
        if codexTokenExpired != toggles.tokenExpired { codexTokenExpired = toggles.tokenExpired }
    }

    /// Bundle handed to `NotificationService` on every Codex refresh.
    var codexToggles: CodexNotificationToggles {
        CodexNotificationToggles(
            enabled: codexEnabled,
            trackSession: codexTrackSession,
            trackWeekly: codexTrackWeekly,
            windowReset: codexWindowReset,
            resetReminderSession: codexResetReminderSession,
            resetReminderWeekly: codexResetReminderWeekly,
            tokenExpired: codexTokenExpired
        )
    }
}
