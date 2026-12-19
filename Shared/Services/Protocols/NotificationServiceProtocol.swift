import Foundation
import UserNotifications

struct MetricSnapshot {
    let pct: Int
    /// Floating-point utilization as returned by the API (0..100). Kept alongside
    /// `pct` so the smart-color formula can avoid double-rounding.
    let utilization: Double
    let resetsAt: Date?
    /// Total length of the rolling window (5h for session, 7d for weekly buckets).
    /// Required for the smart risk computation: smaller window -> different timing.
    let windowDuration: TimeInterval

    init(pct: Int, resetsAt: Date?, windowDuration: TimeInterval = 0, utilization: Double? = nil) {
        self.pct = pct
        self.resetsAt = resetsAt
        self.windowDuration = windowDuration
        self.utilization = utilization ?? Double(pct)
    }
}

/// One provider's notification switches, for every provider but Claude
/// (whose switches are the flat fields of `NotificationToggles`). Grouped in
/// their own struct, with defaults, so adding one never breaks the
/// memberwise initialiser every call site uses.
///
/// The first seven are Codex's, in the order 6.x declared them. The rest only
/// matter to a provider that reports such windows: Codex has no daily,
/// monthly or per-model alert, so they never reach its section in Settings.
struct ProviderNotificationToggles: Equatable {
    /// The provider's sub-master. The global `masterEnabled` still wins over it.
    var enabled: Bool = true
    var trackSession: Bool = true
    var trackWeekly: Bool = true
    /// The "your quota is back" alert, fired when a window actually rolls over
    /// rather than when usage merely eases off.
    var windowReset: Bool = true
    var resetReminderSession: Bool = false
    var resetReminderWeekly: Bool = false
    var tokenExpired: Bool = true
    var trackDaily: Bool = true
    var trackMonthly: Bool = true
    /// The limits that meter one model rather than the whole account.
    var trackModels: Bool = true
    var resetReminderDaily: Bool = false
    var resetReminderMonthly: Bool = false

    static let `default` = ProviderNotificationToggles()

    /// Whether a usage window of this cadence alerts. A window of an
    /// unfamiliar length (`other`) has no copy written for it and never does.
    func tracks(_ cadence: WindowCadence) -> Bool {
        switch cadence {
        case .session: return trackSession
        case .daily: return trackDaily
        case .weekly: return trackWeekly
        case .monthly: return trackMonthly
        case .other: return false
        }
    }

    /// Whether the reminder before a window of this cadence resets is on.
    func remindsBefore(_ cadence: WindowCadence) -> Bool {
        switch cadence {
        case .session: return resetReminderSession
        case .daily: return resetReminderDaily
        case .weekly: return resetReminderWeekly
        case .monthly: return resetReminderMonthly
        case .other: return false
        }
    }
}

/// Codex's switches are one provider's switches; the name stays for the
/// call sites and tests written against it.
typealias CodexNotificationToggles = ProviderNotificationToggles

/// Bundle of every per-event toggle and the global behaviour flags the service
/// needs to decide whether (and how) to fire a notification. Built from
/// `SettingsStore` and re-built on every refresh so toggle changes are
/// reflected without restarting.
struct NotificationToggles {
    /// Master gate. When false, every per-event toggle is ignored and no
    /// notification fires. Lets the user silence everything without losing
    /// their per-event configuration.
    let masterEnabled: Bool
    /// Claude sub-master, the mirror of `codex.enabled`. Without it the only
    /// provider that could be silenced on its own was OpenAI, which made
    /// "mute one provider" a feature of one provider.
    var claudeEnabled: Bool = true
    let trackFiveHour: Bool
    let trackWeekly: Bool
    let trackSonnet: Bool
    let trackFable: Bool
    let sendRecovery: Bool
    let pacingHot: Bool
    let pacingWarning: Bool
    let resetReminderSession: Bool
    let resetReminderWeekly: Bool
    /// Minutes before the 5h reset that the session reminder should fire.
    let resetReminderSessionOffsetMinutes: Int
    /// Minutes before the weekly reset that the weekly reminder should fire.
    let resetReminderWeeklyOffsetMinutes: Int
    let extraCredits: Bool
    let tokenExpired: Bool
    let smartColorEnabled: Bool
    let smartColorProfile: SmartColorProfile
    let pacingMargin: Double
    let thresholds: UsageThresholds
    /// Fire a notification when a monitored vendor goes degraded/down.
    let vendorDegraded: Bool
    /// Fire a notification when a monitored vendor recovers to healthy.
    let vendorRestored: Bool
    /// Codex switches. A `var` with a default so existing call sites keep
    /// compiling unchanged.
    var codex: CodexNotificationToggles = .default
    /// The switches of every other provider but Claude, by id. A provider
    /// missing here alerts with the defaults.
    var providers: [ProviderID: ProviderNotificationToggles] = [:]

    /// One provider's switches: Codex's own field, or its entry in
    /// `providers`. Claude's are the flat fields above, never read here.
    func toggles(for provider: ProviderID) -> ProviderNotificationToggles {
        provider == .codex ? codex : (providers[provider] ?? .default)
    }
}

extension NotificationToggles {
    /// The bundle one Claude account's store alerts with: the app's settings,
    /// with the Claude sub-master also off when the user silenced that
    /// account. Thresholds, events and offsets stay global; only the switch
    /// is per account. Codex and the vendor alerts never go through here.
    ///
    /// The switch lives on a card Settings shows only while several accounts
    /// are tracked, so it only counts then: back to one account, a switch
    /// left off there cannot mute every Claude alert with nothing on screen
    /// to turn it back on. A record that is gone (an account removed while
    /// one of its refreshes was out) sends nothing.
    func scoped(to record: ClaudeAccountRecord?, tracksSeveralAccounts: Bool) -> NotificationToggles {
        var copy = self
        guard let record else {
            copy.claudeEnabled = false
            return copy
        }
        if tracksSeveralAccounts {
            copy.claudeEnabled = claudeEnabled && record.notificationsEnabled
        }
        return copy
    }
}

protocol NotificationServiceProtocol {
    func setupDelegate()
    func requestPermission()
    func checkAuthorizationStatus() async -> UNAuthorizationStatus
    /// `provider` names the sender in the banner subtitle, exactly as a real
    /// alert would, so a test verifies what the user will actually see.
    func sendTest(for provider: MetricProvider?)
    /// A Claude test banner as one account's real alerts look: its subtitle
    /// and its thread.
    func sendTest(forClaudeAccount account: NotificationScope)
    func evaluate(
        fiveHour: MetricSnapshot?,
        sevenDay: MetricSnapshot,
        /// Nil when the account's response carries no Sonnet weekly limit:
        /// no alert, and the surface's baseline is left alone. Same for Fable.
        sonnet: MetricSnapshot?,
        fable: MetricSnapshot?,
        sessionPacing: PacingZone?,
        weeklyPacing: PacingZone?,
        extraUsage: ExtraUsage?,
        toggles: NotificationToggles
    )
    /// Fires once per run of failures, until `endTokenAlertEpisode()`.
    func notifyTokenExpired(toggles: NotificationToggles)
    /// Called on every successful Claude refresh: the failure run is over,
    /// so the next one may alert again.
    func endTokenAlertEpisode()
    /// The escalated form: the login in use has been expired for over an
    /// hour (`TokenExpiryPolicy`). Fires once per expiry episode.
    func notifyLoginExpired(since expiredAt: Date, toggles: NotificationToggles)
    func scheduleResetReminders(
        sessionResetsAt: Date?,
        weeklyResetsAt: Date?,
        toggles: NotificationToggles
    )
    func checkVendorHealth(_ status: VendorStatus, toggles: NotificationToggles)
    /// One call per successful refresh of a provider other than Claude:
    /// threshold escalations, pacing transitions, the window-reset alert and
    /// the reset reminders, for the windows it reports. Per-model windows are
    /// included only for a provider that declares `.perModel`. Does nothing
    /// for a provider that does not declare `.notifications`.
    func evaluate(provider: ProviderID, windows: [ProviderWindowSnapshot], toggles: NotificationToggles)
    /// The provider's login stopped working. At most once an hour.
    func notifyTokenExpired(provider: ProviderID, toggles: NotificationToggles)
    /// Drops the provider's pending reminders, for when it is switched off.
    func cancelReminders(provider: ProviderID)
    /// Drops an account's Claude alerts: its pending reminders, and with
    /// `includingDelivered` the banners already in Notification Center. For
    /// an account paused (pending only) or removed (both).
    func purge(account: AccountID, includingDelivered: Bool)
    /// Drops every alert of a provider that is gone (a custom source
    /// removed): its pending reminders and the banners already delivered,
    /// for the windows it reported.
    func purge(provider: ProviderID, windowIDs: [String])
}

extension NotificationServiceProtocol {
    /// An app-level test, with no provider to name.
    func sendTest() { sendTest(for: nil) }

    // Codex's names for the provider calls, kept for the code and the tests
    // that speak Codex's window type.

    func evaluateCodex(windows: [CodexWindowSnapshot], toggles: NotificationToggles) {
        evaluate(provider: .codex, windows: windows.map(ProviderWindowSnapshot.init(codex:)), toggles: toggles)
    }

    func notifyCodexTokenExpired(toggles: NotificationToggles) {
        notifyTokenExpired(provider: .codex, toggles: toggles)
    }

    func cancelCodexReminders() {
        cancelReminders(provider: .codex)
    }
}

extension ProviderWindowSnapshot {
    /// The generic snapshot of a Codex one: the same numbers and strings,
    /// with the cadence Codex's kind names (its `other` windows keep the
    /// cadence of their length, which is never session or weekly).
    init(codex window: CodexWindowSnapshot) {
        let cadence: WindowCadence
        switch window.kind {
        case .session: cadence = .session
        case .weekly: cadence = .weekly
        case .other: cadence = .classify(duration: window.windowDuration)
        }
        self.init(
            id: cadence.rawValue,
            title: nil,
            cadence: cadence,
            pct: window.pct,
            utilization: window.utilization,
            resetDate: window.resetDate,
            windowDuration: window.windowDuration,
            isIdle: window.isIdle,
            relativeReset: window.relativeReset,
            absoluteReset: window.absoluteReset,
            pacing: window.pacing
        )
    }
}
