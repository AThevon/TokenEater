import Foundation
import UserNotifications

final class MockNotificationService: NotificationServiceProtocol {
    var permissionRequested = false
    var lastEvaluation: (
        fiveHour: MetricSnapshot?,
        sevenDay: MetricSnapshot,
        sonnet: MetricSnapshot?,
        fable: MetricSnapshot?,
        sessionPacing: PacingZone?,
        weeklyPacing: PacingZone?,
        extraUsage: ExtraUsage?,
        toggles: NotificationToggles
    )?
    var lastTokenExpiredFire: NotificationToggles?
    var testedProviders: [MetricProvider?] = []
    var lastReminderSchedule: (
        sessionResetsAt: Date?,
        weeklyResetsAt: Date?,
        toggles: NotificationToggles
    )?
    var stubbedAuthStatus: UNAuthorizationStatus = .notDetermined
    var testSent = false
    var vendorHealthChecks: [(status: VendorStatus, toggles: NotificationToggles)] = []

    func setupDelegate() {}
    func requestPermission() { permissionRequested = true }
    func checkAuthorizationStatus() async -> UNAuthorizationStatus { stubbedAuthStatus }
    func sendTest(for provider: MetricProvider?) {
        testSent = true
        testedProviders.append(provider)
    }

    var testedAccounts: [AccountID] = []

    func sendTest(forClaudeAccount account: NotificationScope) {
        testSent = true
        testedAccounts.append(account.account)
    }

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
        lastEvaluation = (fiveHour, sevenDay, sonnet, fable, sessionPacing, weeklyPacing, extraUsage, toggles)
    }

    func notifyTokenExpired(toggles: NotificationToggles) {
        lastTokenExpiredFire = toggles
    }

    var tokenAlertEpisodesEnded = 0

    func endTokenAlertEpisode() {
        tokenAlertEpisodesEnded += 1
    }

    var loginExpiredFires: [Date] = []

    func notifyLoginExpired(since expiredAt: Date, toggles: NotificationToggles) {
        loginExpiredFires.append(expiredAt)
    }

    func scheduleResetReminders(
        sessionResetsAt: Date?,
        weeklyResetsAt: Date?,
        toggles: NotificationToggles
    ) {
        lastReminderSchedule = (sessionResetsAt, weeklyResetsAt, toggles)
    }

    var providerEvaluations: [(provider: ProviderID, windows: [ProviderWindowSnapshot], toggles: NotificationToggles)] = []
    var providerTokenExpiredFires: [ProviderID] = []
    var providerRemindersCancelled: [ProviderID] = []

    func evaluate(provider: ProviderID, windows: [ProviderWindowSnapshot], toggles: NotificationToggles) {
        providerEvaluations.append((provider, windows, toggles))
    }

    func notifyTokenExpired(provider: ProviderID, toggles: NotificationToggles) {
        providerTokenExpiredFires.append(provider)
    }

    func cancelReminders(provider: ProviderID) {
        providerRemindersCancelled.append(provider)
    }

    /// Codex's share of the calls above, for the tests written against it.
    var codexEvaluations: [(windows: [ProviderWindowSnapshot], toggles: NotificationToggles)] {
        providerEvaluations.filter { $0.provider == .codex }.map { (windows: $0.windows, toggles: $0.toggles) }
    }
    var codexTokenExpiredFires: Int { providerTokenExpiredFires.filter { $0 == .codex }.count }
    var codexRemindersCancelled: Int { providerRemindersCancelled.filter { $0 == .codex }.count }

    func checkVendorHealth(_ status: VendorStatus, toggles: NotificationToggles) {
        vendorHealthChecks.append((status, toggles))
    }

    var purges: [(account: AccountID, includingDelivered: Bool)] = []

    func purge(account: AccountID, includingDelivered: Bool) {
        purges.append((account, includingDelivered))
    }

    var providerPurges: [(provider: ProviderID, windowIDs: [String])] = []

    func purge(provider: ProviderID, windowIDs: [String]) {
        providerPurges.append((provider, windowIDs))
    }
}
