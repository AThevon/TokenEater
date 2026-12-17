import Testing
import Foundation
import UserNotifications

/// Characterization of every string the Codex alerts leave behind: the
/// notification identifiers (a banner with the same identifier replaces the
/// previous one, so a renamed identifier doubles banners), the thread and
/// subtitle (how Notification Center groups and labels them), and the
/// `UserDefaults` keys of their state machines (a renamed key forgets every
/// baseline and re-fires on the next refresh).
///
/// Frozen before the provider foundation generalises the Codex surfaces. The
/// real `NotificationService` runs over the real
/// `UserDefaultsNotificationStateStore`, on a private defaults suite, so the
/// key names asserted here are the ones written to disk.
@Suite("Provider characterization: Codex notifications", .serialized)
struct CodexNotificationCharacterizationTests {

    private static let suiteName = "CodexNotificationCharacterizationTests"

    /// A clean private domain, so the keys it holds afterwards are exactly
    /// the ones the service wrote.
    private func makeSUT(scope: NotificationScope = .main) -> (NotificationService, MockNotificationCenter, UserDefaults) {
        let defaults = UserDefaults(suiteName: Self.suiteName)!
        defaults.removePersistentDomain(forName: Self.suiteName)
        let center = MockNotificationCenter()
        let service = NotificationService(
            center: center,
            stateStore: UserDefaultsNotificationStateStore(defaults: defaults),
            scope: scope
        )
        return (service, center, defaults)
    }

    private func storedKeys(_ defaults: UserDefaults) -> Set<String> {
        Set((defaults.persistentDomain(forName: Self.suiteName) ?? [:]).keys)
    }

    private func toggles(
        masterEnabled: Bool = true,
        pacingWarning: Bool = true,
        codex: CodexNotificationToggles = CodexNotificationToggles(
            resetReminderSession: true, resetReminderWeekly: true, tokenExpired: true
        )
    ) -> NotificationToggles {
        NotificationToggles(
            masterEnabled: masterEnabled,
            trackFiveHour: false, trackWeekly: false, trackSonnet: false, trackFable: false,
            sendRecovery: true, pacingHot: true, pacingWarning: pacingWarning,
            resetReminderSession: false, resetReminderWeekly: false,
            resetReminderSessionOffsetMinutes: 15, resetReminderWeeklyOffsetMinutes: 60,
            extraCredits: false, tokenExpired: false,
            smartColorEnabled: false, smartColorProfile: .default,
            pacingMargin: 10, thresholds: .default,
            vendorDegraded: false, vendorRestored: false,
            codex: codex
        )
    }

    private static func pacing(_ zone: PacingZone) -> PacingResult {
        PacingResult(delta: 0, expectedUsage: 20, actualUsage: 20, zone: zone, message: "", resetDate: nil)
    }

    private func window(
        _ kind: CodexWindowKind,
        pct: Int,
        resetDate: Date,
        pacing: PacingZone? = .onTrack
    ) -> CodexWindowSnapshot {
        CodexWindowSnapshot(
            kind: kind,
            pct: pct,
            utilization: Double(pct),
            resetDate: resetDate,
            windowDuration: kind == .session ? 18_000 : 604_800,
            isIdle: false,
            relativeReset: "1h00",
            absoluteReset: "20:30",
            pacing: pacing.map(Self.pacing)
        )
    }

    private static let stateKeys: Set<String> = [
        "lastLevel_codexSession", "lastLevel_codexWeekly",
        "lastResetsAt_codexSession", "lastResetsAt_codexWeekly",
        "codexResetAt_codexSession", "codexResetAt_codexWeekly",
        "codexUtilization_codexSession", "codexUtilization_codexWeekly",
        "lastPacing_codexSession", "lastPacing_codexWeekly",
    ]

    private static let reminderIDs = ["reminder_codex_session", "reminder_codex_weekly"]

    // MARK: - Level and pacing machines

    @Test("the first reading writes exactly these state keys and schedules the two reminders")
    func firstReading() {
        let (service, center, defaults) = makeSUT()
        let sessionReset = Date().addingTimeInterval(3 * 3_600)
        let weeklyReset = Date().addingTimeInterval(3 * 86_400)

        service.evaluateCodex(windows: [
            window(.session, pct: 10, resetDate: sessionReset),
            window(.weekly, pct: 10, resetDate: weeklyReset),
        ], toggles: toggles())

        #expect(storedKeys(defaults) == Self.stateKeys)
        #expect(defaults.object(forKey: "lastLevel_codexSession") as? Int == UsageLevel.green.rawValue)
        #expect(defaults.object(forKey: "lastLevel_codexWeekly") as? Int == UsageLevel.green.rawValue)
        #expect(defaults.string(forKey: "lastPacing_codexSession") == "onTrack")
        #expect(defaults.object(forKey: "codexUtilization_codexWeekly") as? Double == 10)
        #expect(defaults.object(forKey: "codexResetAt_codexWeekly") as? Date == weeklyReset)
        #expect(defaults.object(forKey: "lastResetsAt_codexSession") as? Date == sessionReset)

        // Only the two pending reminders, each cancelled first.
        #expect(center.addedIDs == Self.reminderIDs)
        #expect(center.removedIDs == Self.reminderIDs)
        for request in center.added {
            #expect(request.trigger is UNCalendarNotificationTrigger)
            #expect(request.content.threadIdentifier == "codex")
            #expect(request.content.subtitle == "Codex")
        }
    }

    @Test("escalations and pacing alerts: identifiers, thread, subtitle and stored values")
    func escalationAndPacing() {
        let (service, center, defaults) = makeSUT()
        let sessionReset = Date().addingTimeInterval(3 * 3_600)
        let weeklyReset = Date().addingTimeInterval(3 * 86_400)
        service.evaluateCodex(windows: [
            window(.session, pct: 10, resetDate: sessionReset),
            window(.weekly, pct: 10, resetDate: weeklyReset),
        ], toggles: toggles())
        let firstCount = center.addedIDs.count

        service.evaluateCodex(windows: [
            window(.session, pct: 96, resetDate: sessionReset, pacing: .hot),
            window(.weekly, pct: 70, resetDate: weeklyReset, pacing: .warning),
        ], toggles: toggles())

        #expect(Array(center.addedIDs.dropFirst(firstCount)) == [
            "escalation_codexSession", "escalation_codexWeekly",
            "pacing_codex_hot", "pacing_codex_warning",
        ] + Self.reminderIDs)
        for request in center.added {
            #expect(request.content.threadIdentifier == "codex", "\(request.identifier)")
            #expect(request.content.subtitle == "Codex", "\(request.identifier)")
        }
        #expect(defaults.object(forKey: "lastLevel_codexSession") as? Int == UsageLevel.red.rawValue)
        #expect(defaults.object(forKey: "lastLevel_codexWeekly") as? Int == UsageLevel.orange.rawValue)
        #expect(defaults.string(forKey: "lastPacing_codexSession") == "hot")
        #expect(defaults.string(forKey: "lastPacing_codexWeekly") == "warning")
        #expect(storedKeys(defaults) == Self.stateKeys)
    }

    @Test("Codex never fires a recovery: going back to green writes the level and sends nothing")
    func noRecovery() {
        let (service, center, defaults) = makeSUT()
        let reset = Date().addingTimeInterval(3 * 86_400)
        defaults.set(UsageLevel.red.rawValue, forKey: "lastLevel_codexWeekly")
        defaults.set(Date().addingTimeInterval(-7 * 86_400), forKey: "lastResetsAt_codexWeekly")

        service.evaluateCodex(windows: [window(.weekly, pct: 0, resetDate: reset)], toggles: toggles())

        #expect(!center.addedIDs.contains("recovery_codexWeekly"))
        #expect(center.addedIDs.allSatisfy { $0.hasPrefix("reminder_codex_") })
        #expect(defaults.object(forKey: "lastLevel_codexWeekly") as? Int == UsageLevel.green.rawValue)
    }

    // MARK: - Window reset alert

    @Test("a rollover reads codexResetAt_ and codexUtilization_ and fires codex_reset_<surface>")
    func resetAlerts() {
        let (service, center, defaults) = makeSUT()
        for surface in ["codexSession", "codexWeekly"] {
            defaults.set(Date().addingTimeInterval(-60), forKey: "codexResetAt_\(surface)")
            defaults.set(88.0, forKey: "codexUtilization_\(surface)")
        }

        service.evaluateCodex(windows: [
            window(.session, pct: 1, resetDate: Date().addingTimeInterval(18_000)),
            window(.weekly, pct: 1, resetDate: Date().addingTimeInterval(604_800)),
        ], toggles: toggles())

        #expect(center.addedIDs.prefix(2) == ["codex_reset_codexSession", "codex_reset_codexWeekly"])
        for id in ["codex_reset_codexSession", "codex_reset_codexWeekly"] {
            #expect(center.content(for: id)?.threadIdentifier == "codex")
            #expect(center.content(for: id)?.subtitle == "Codex")
        }
        #expect(defaults.object(forKey: "codexUtilization_codexWeekly") as? Double == 1)
    }

    // MARK: - Token, reminders, gating

    @Test("the token alert: codex_token_expired, once an hour, under lastCodexTokenExpiredFiredAt")
    func tokenExpired() {
        let (service, center, defaults) = makeSUT()
        service.notifyCodexTokenExpired(toggles: toggles())
        service.notifyCodexTokenExpired(toggles: toggles())

        #expect(center.addedIDs == ["codex_token_expired"])
        #expect(center.content(for: "codex_token_expired")?.threadIdentifier == "codex")
        #expect(center.content(for: "codex_token_expired")?.subtitle == "Codex")
        #expect(storedKeys(defaults) == ["lastCodexTokenExpiredFiredAt"])
    }

    @Test("cancelling, or the master switch off, removes exactly the two Codex reminders")
    func cancelReminders() {
        let (service, center, defaults) = makeSUT()
        service.cancelCodexReminders()
        #expect(center.removedIDs == Self.reminderIDs)

        service.evaluateCodex(
            windows: [window(.weekly, pct: 99, resetDate: Date().addingTimeInterval(86_400))],
            toggles: toggles(masterEnabled: false)
        )
        #expect(center.removedIDs == Self.reminderIDs + Self.reminderIDs)
        #expect(center.addedIDs.isEmpty)
        #expect(storedKeys(defaults).isEmpty)
    }

    @Test("an account scope changes nothing for Codex: same identifiers, thread, subtitle and keys")
    func accountScopeLeavesCodexAlone() {
        let work = AccountID(rawValue: "acct-work")
        let (service, center, defaults) = makeSUT(scope: NotificationScope(account: work, displayName: { "Work" }))
        let reset = Date().addingTimeInterval(3 * 86_400)
        defaults.set(UsageLevel.green.rawValue, forKey: "lastLevel_codexWeekly")

        service.evaluateCodex(windows: [window(.weekly, pct: 96, resetDate: reset)], toggles: toggles())
        service.notifyCodexTokenExpired(toggles: toggles())

        #expect(center.addedIDs == ["escalation_codexWeekly", "reminder_codex_weekly", "codex_token_expired"])
        for request in center.added {
            #expect(request.content.threadIdentifier == "codex")
            #expect(request.content.subtitle == "Codex")
        }
        #expect(storedKeys(defaults).allSatisfy { !$0.contains("acct-") })
        // The account purge never reaches a Codex identifier.
        #expect(NotificationService.claudeIdentifiers(for: work).allSatisfy { !$0.contains("codex") })
    }

    @Test("a Codex test notification is threaded and labelled like the real ones")
    func testNotification() {
        let (service, center, _) = makeSUT()
        service.sendTest(for: .codex)
        #expect(center.addedIDs.count == 1)
        #expect(center.addedIDs.first?.hasPrefix("test_") == true)
        #expect(center.added.first?.content.threadIdentifier == "codex")
        #expect(center.added.first?.content.subtitle == "Codex")
    }
}

/// The `UserDefaults` keys behind the Codex switches of Settings >
/// Notifications, and their first-launch defaults.
@Suite("Provider characterization: Codex notification settings", .serialized)
@MainActor
struct CodexNotificationSettingsCharacterizationTests {

    private static let keys = [
        "notifCodexEnabled", "notifCodexTrackSession", "notifCodexTrackWeekly",
        "notifCodexWindowReset", "notifCodexResetReminderSession",
        "notifCodexResetReminderWeekly", "notifCodexTokenExpired",
    ]

    private func cleanDefaults() {
        for key in Self.keys { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func values(_ store: NotificationSettingsStore) -> [Bool] {
        [
            store.codexEnabled, store.codexTrackSession, store.codexTrackWeekly,
            store.codexWindowReset, store.codexResetReminderSession,
            store.codexResetReminderWeekly, store.codexTokenExpired,
        ]
    }

    @Test("first-launch defaults of the Codex switches")
    func firstLaunchDefaults() {
        cleanDefaults()
        #expect(values(NotificationSettingsStore()) == [true, true, true, true, false, false, false])
    }

    @Test("each Codex switch reads and writes its own key")
    func switchKeys() {
        cleanDefaults()
        let flipped = [false, false, false, false, true, true, true]
        for (key, value) in zip(Self.keys, flipped) { UserDefaults.standard.set(value, forKey: key) }
        let store = NotificationSettingsStore()
        #expect(values(store) == flipped)

        store.codexEnabled = true
        store.codexTrackSession = true
        store.codexTrackWeekly = true
        store.codexWindowReset = true
        store.codexResetReminderSession = false
        store.codexResetReminderWeekly = false
        store.codexTokenExpired = false
        #expect(Self.keys.map { UserDefaults.standard.object(forKey: $0) as? Bool }
                == [true, true, true, true, false, false, false])
    }
}
