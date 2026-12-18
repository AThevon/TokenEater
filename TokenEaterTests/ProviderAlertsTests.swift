import Combine
import Foundation
import Testing
import UserNotifications

/// A provider added after Codex, through the three places that used to know
/// only Codex: its alerts, its login file watcher and its History leg. The
/// fake meters by month and has a per-model window, which Codex never had,
/// so nothing here can pass by borrowing Codex's names or copy.
///
/// It is `FakeProviderTests.fake` with notifications and per-model limits
/// declared (that suite is main-actor bound, so its values are restated
/// here), registered in a registry bound to each test.
@Suite("A provider added after Codex: alerts, login watcher, History", .serialized)
struct ProviderAlertsTests {

    static let fakeID = ProviderID(rawValue: "fake-monthly")!
    static let modelWindowID = ProviderWindow.modelScopedID(model: "fake-pro", window: "monthly")

    static let fake = describe(notifications: .full, perModel: .full)

    /// The same provider declaring no alerts, as `FakeProviderTests.fake` does.
    static let quiet = describe(notifications: .none, perModel: .full)

    static func describe(
        notifications: ProviderDescriptor.DeclaredSupport,
        perModel: ProviderDescriptor.DeclaredSupport
    ) -> ProviderDescriptor { ProviderDescriptor(
        id: fakeID,
        displayNameKey: "provider.fake-monthly.name",
        fallbackName: "Fake",
        glyph: .rosette,
        capabilities: [
            .usageWindows: .full, .smartColor: .full, .pacing: .full, .notifications: notifications,
            .surfaces: .full, .history: .full, .perModel: perModel, .extraCredits: .none,
            .agentWatchers: .none, .outageDetection: .none, .widgets: .none,
        ],
        windowPolicy: .classifiedByDuration,
        setup: ProviderSetup(loginCommand: "fake login", helpURL: nil),
        storage: .namespaced(fakeID),
        seeds: ProviderSeeds(windows: [.cadence(.monthly), .id(modelWindowID)])
    ) }

    private static let suiteName = "ProviderAlertsTests"
    private static let month: TimeInterval = 30 * 86_400

    private func withFake<R>(_ descriptor: ProviderDescriptor = ProviderAlertsTests.fake, _ body: () throws -> R) rethrows -> R {
        try ProviderRegistry.$current.withValue(ProviderRegistry(registering: [descriptor]), operation: body)
    }

    private func makeSUT() -> (NotificationService, MockNotificationCenter, UserDefaults) {
        let defaults = UserDefaults(suiteName: Self.suiteName)!
        defaults.removePersistentDomain(forName: Self.suiteName)
        let center = MockNotificationCenter()
        let service = NotificationService(
            center: center,
            stateStore: UserDefaultsNotificationStateStore(defaults: defaults)
        )
        return (service, center, defaults)
    }

    private func storedKeys(_ defaults: UserDefaults) -> Set<String> {
        Set((defaults.persistentDomain(forName: Self.suiteName) ?? [:]).keys)
    }

    private func toggles(_ fake: ProviderNotificationToggles = ProviderNotificationToggles(tokenExpired: true)) -> NotificationToggles {
        NotificationToggles(
            masterEnabled: true,
            trackFiveHour: false, trackWeekly: false, trackSonnet: false, trackFable: false,
            sendRecovery: true, pacingHot: true, pacingWarning: true,
            resetReminderSession: false, resetReminderWeekly: false,
            resetReminderSessionOffsetMinutes: 15, resetReminderWeeklyOffsetMinutes: 60,
            extraCredits: false, tokenExpired: false,
            smartColorEnabled: false, smartColorProfile: .default,
            pacingMargin: 10, thresholds: .default,
            vendorDegraded: false, vendorRestored: false,
            providers: [Self.fakeID: fake]
        )
    }

    private func windows(monthly: Double, model: Double, resetIn: TimeInterval = 20 * 86_400) -> [ProviderWindowSnapshot] {
        let reset = Date().addingTimeInterval(resetIn)
        return [
            ProviderWindow(id: "monthly", usedPercent: monthly, resetsAt: reset, duration: Self.month),
            ProviderWindow(id: Self.modelWindowID, title: "Fake Pro", usedPercent: model, resetsAt: reset, duration: Self.month),
        ].map { ProviderWindowResolver.snapshot(for: $0) }
    }

    // MARK: - Alerts

    @Test("its windows alert under its own identifiers, thread, subtitle and state keys")
    func ownNames() {
        withFake {
            let (service, center, defaults) = makeSUT()
            service.evaluate(provider: Self.fakeID, windows: windows(monthly: 10, model: 10), toggles: toggles())
            // A first reading is a baseline, never an alert.
            #expect(center.addedIDs.isEmpty)
            #expect(storedKeys(defaults).isSuperset(of: [
                "lastLevel_fake-monthly:monthly",
                "lastLevel_fake-monthly:\(Self.modelWindowID)",
                "resetAt_fake-monthly:monthly",
                "utilization_fake-monthly:monthly",
            ]))

            service.evaluate(provider: Self.fakeID, windows: windows(monthly: 96, model: 97), toggles: toggles())
            #expect(center.addedIDs.prefix(2) == [
                "escalation_fake-monthly:monthly",
                "escalation_fake-monthly:\(Self.modelWindowID)",
            ])
            for request in center.added {
                #expect(request.content.threadIdentifier == "fake-monthly", "\(request.identifier)")
                #expect(request.content.subtitle == "Fake", "\(request.identifier)")
            }
            // Nothing of Codex's: no identifier, no state key.
            #expect(!center.addedIDs.contains { $0.contains("codex") })
            #expect(!storedKeys(defaults).contains { $0.lowercased().contains("codex") })
        }
    }

    @Test("a monthly window reads the monthly copy, a model's window names the model")
    func copy() throws {
        try withFake {
            let (service, center, _) = makeSUT()
            service.evaluate(provider: Self.fakeID, windows: windows(monthly: 10, model: 10), toggles: toggles())
            service.evaluate(provider: Self.fakeID, windows: windows(monthly: 96, model: 97), toggles: toggles())

            let monthly = try #require(center.content(for: "escalation_fake-monthly:monthly"))
            // The catalog is not loaded in the test bundle: the key comes back
            // as it is, and with it, the family the alert read.
            #expect(monthly.title == "notif.title.monthly.red" || !monthly.title.contains("notif."))
            #expect(monthly.body == "notif.body.monthly.red" || !monthly.body.contains("notif."))
            let model = try #require(center.content(for: "escalation_fake-monthly:\(Self.modelWindowID)"))
            #expect(model.title == "notif.title.model.red" || model.title.contains("Fake Pro"))
        }
    }

    @Test("a rollover fires its own reset alert; reminders use its ids and the weekly offset")
    func resetAndReminders() {
        withFake {
            let (service, center, defaults) = makeSUT()
            defaults.set(Date().addingTimeInterval(-60), forKey: "resetAt_fake-monthly:monthly")
            defaults.set(88.0, forKey: "utilization_fake-monthly:monthly")
            var fake = ProviderNotificationToggles(tokenExpired: true)
            fake.resetReminderMonthly = true

            service.evaluate(provider: Self.fakeID, windows: windows(monthly: 1, model: 1, resetIn: Self.month), toggles: toggles(fake))

            #expect(center.addedIDs.first == "reset_fake-monthly:monthly")
            #expect(center.addedIDs.contains("reminder_fake-monthly_monthly"))
            #expect(center.removedIDs == ["session", "daily", "weekly", "monthly"].map { "reminder_fake-monthly_\($0)" })
            let reminder = center.added.first { $0.identifier == "reminder_fake-monthly_monthly" }
            let trigger = reminder?.trigger as? UNCalendarNotificationTrigger
            let fireDate = trigger.flatMap { Calendar.current.date(from: $0.dateComponents) }
            let expected = Date().addingTimeInterval(Self.month - 3_600)
            #expect(fireDate.map { abs($0.timeIntervalSince(expected)) < 120 } == true)
        }
    }

    @Test("its switches gate it: tracking per model, the cadence, and its own sub-master")
    func switches() {
        withFake {
            let (service, center, _) = makeSUT()
            var fake = ProviderNotificationToggles()
            fake.trackModels = false
            fake.trackMonthly = false
            service.evaluate(provider: Self.fakeID, windows: windows(monthly: 10, model: 10), toggles: toggles(fake))
            service.evaluate(provider: Self.fakeID, windows: windows(monthly: 96, model: 97), toggles: toggles(fake))
            #expect(!center.addedIDs.contains { $0.hasPrefix("escalation_") })

            fake.enabled = false
            service.evaluate(provider: Self.fakeID, windows: windows(monthly: 96, model: 97), toggles: toggles(fake))
            #expect(center.removedIDs.suffix(4) == ["session", "daily", "weekly", "monthly"].map { "reminder_fake-monthly_\($0)" })
        }
    }

    @Test("the token alert: its own id and key, the descriptor's login command, once an hour")
    func tokenAlert() throws {
        try withFake {
            let (service, center, defaults) = makeSUT()
            service.notifyTokenExpired(provider: Self.fakeID, toggles: toggles())
            service.notifyTokenExpired(provider: Self.fakeID, toggles: toggles())

            #expect(center.addedIDs == ["fake-monthly_token_expired"])
            let content = try #require(center.content(for: "fake-monthly_token_expired"))
            #expect(content.subtitle == "Fake")
            #expect(content.threadIdentifier == "fake-monthly")
            // The command reaches the body once the catalog's "%@" is there.
            #expect(content.body.contains("fake login") || content.body == "notif.body.login.expired.dir")
            #expect(storedKeys(defaults) == ["lastTokenExpiredFiredAt_fake-monthly"])
        }
    }

    @Test("nothing for a provider declaring no notifications, for Claude, or for an unknown id")
    func silentProviders() {
        withFake(Self.quiet) {
            let (service, center, defaults) = makeSUT()
            for provider in [Self.fakeID, .claude, ProviderID(rawValue: "unknown")!] {
                service.evaluate(provider: provider, windows: windows(monthly: 10, model: 10), toggles: toggles())
                service.evaluate(provider: provider, windows: windows(monthly: 96, model: 97), toggles: toggles())
                service.notifyTokenExpired(provider: provider, toggles: toggles())
            }
            #expect(center.addedIDs.isEmpty)
            #expect(storedKeys(defaults).isEmpty)
        }
    }

    @Test("the naming table keeps Codex's shipped names and derives the others'")
    func naming() {
        let codex = ProviderAlertNaming(.codex)
        #expect(codex.isLegacy)
        #expect(codex.reminderCadences.map(codex.reminderID) == ["reminder_codex_session", "reminder_codex_weekly"])
        #expect(codex.resetID("codexWeekly") == "codex_reset_codexWeekly")
        #expect(codex.resetAtKey("codexSession") == "codexResetAt_codexSession")
        #expect(codex.utilizationKey("codexSession") == "codexUtilization_codexSession")
        #expect(codex.tokenExpiredID == "codex_token_expired")
        #expect(codex.tokenAlertFiredKey == "lastCodexTokenExpiredFiredAt")

        let fake = ProviderAlertNaming(Self.fakeID)
        #expect(!fake.isLegacy)
        #expect(fake.tokenExpiredID == "fake-monthly_token_expired")
        #expect(fake.resetID("fake-monthly:monthly") == "reset_fake-monthly:monthly")
    }

    // MARK: - Store

    @Test("the store hands every provider's windows to the generic calls, model windows included")
    @MainActor func storeCallsGenericAPI() async {
        let source = MockUsageSource(descriptor: Self.fake)
        let reset = Date().addingTimeInterval(20 * 86_400)
        source.stubbedReading = UsageReading(payload: ProviderPayload(
            windows: [
                ProviderWindow(id: "monthly", usedPercent: 40, resetsAt: reset, duration: Self.month),
                ProviderWindow(id: Self.modelWindowID, title: "Fake Pro", usedPercent: 70, resetsAt: reset, duration: Self.month),
            ],
            planLabel: nil,
            limitReached: false
        ))
        let notif = MockNotificationService()
        let store = ProviderUsageStore(source: source, notificationService: notif)
        store.notifTogglesProvider = { self.toggles() }
        store.setEnabled(true)
        await store.refresh(force: true)

        let evaluation = notif.providerEvaluations.last
        #expect(evaluation?.provider == Self.fakeID)
        #expect(evaluation?.windows.map(\.id) == ["monthly", Self.modelWindowID])
        #expect(notif.codexEvaluations.isEmpty)

        source.stubbedError = APIError.tokenExpired(endpoint: "/mock/usage", statusCode: 401)
        await store.refresh(force: true)
        #expect(notif.providerTokenExpiredFires == [Self.fakeID])

        store.setEnabled(false)
        #expect(notif.providerRemindersCancelled.last == Self.fakeID)
    }

    @Test("a provider without per-model limits passes its account-wide windows only")
    @MainActor func storeWithoutPerModel() async {
        let source = MockUsageSource(descriptor: Self.describe(notifications: .full, perModel: .none))
        let reset = Date().addingTimeInterval(20 * 86_400)
        source.stubbedReading = UsageReading(payload: ProviderPayload(
            windows: [
                ProviderWindow(id: "monthly", usedPercent: 40, resetsAt: reset, duration: Self.month),
                ProviderWindow(id: Self.modelWindowID, usedPercent: 70, resetsAt: reset, duration: Self.month),
            ],
            planLabel: nil,
            limitReached: false
        ))
        let notif = MockNotificationService()
        let store = ProviderUsageStore(source: source, notificationService: notif)
        store.notifTogglesProvider = { self.toggles() }
        store.setEnabled(true)
        await store.refresh(force: true)
        #expect(notif.providerEvaluations.last?.windows.map(\.id) == ["monthly"])
    }

    // MARK: - Login watcher

    private final class IDs: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [ProviderID] = []
        var value: [ProviderID] { lock.withLock { ids } }
        func record(_ id: ProviderID) { lock.withLock { ids.append(id) } }
    }

    private func wait(_ ids: IDs, count: Int) async throws {
        let deadline = Date().addingTimeInterval(4)
        while ids.value.count < count, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("a provider's login file reports that provider, and survives a swap of Claude's files")
    func loginWatcher() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fakeHome = home.appendingPathComponent(".fake")
        let codexHome = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let monitor = TokenFileMonitor(debounceInterval: 0.05, homeDirectory: home)
        let events = IDs()
        let subscription = monitor.providerAuthChanged.sink { events.record($0) }
        defer { subscription.cancel(); monitor.stopMonitoring() }
        monitor.setProviderFiles([
            Self.fakeID: [fakeHome.appendingPathComponent("login.json")],
            .codex: [codexHome.appendingPathComponent("auth.json")],
        ])
        monitor.startMonitoring()
        // Swapping Claude's files keeps the providers' watched.
        monitor.setClaudeCredentialFiles(
            main: home.appendingPathComponent(".claude/.credentials.json"),
            includeDesktopConfig: false,
            extras: [:]
        )

        try Data("fake login".utf8).write(to: fakeHome.appendingPathComponent("login.json"), options: .atomic)
        try await wait(events, count: 1)
        #expect(events.value == [Self.fakeID])

        try Data("codex login".utf8).write(to: codexHome.appendingPathComponent("auth.json"), options: .atomic)
        try await wait(events, count: 2)
        #expect(events.value == [Self.fakeID, .codex])

        // Dropped from the set, the fake's file is no longer reported.
        monitor.setProviderFiles([.codex: [codexHome.appendingPathComponent("auth.json")]])
        try Data("fake again".utf8).write(to: fakeHome.appendingPathComponent("login.json"), options: .atomic)
        try await Task.sleep(for: .milliseconds(400))
        #expect(events.value == [Self.fakeID, .codex])
    }

    // MARK: - History

    @Test("a provider with no transcripts, or none the app can parse, adds no History leg")
    @MainActor func transcriptSource() {
        let source = MockUsageSource(descriptor: Self.fake)
        let store = ProviderUsageStore(source: source, notificationService: MockNotificationService())
        #expect(store.transcriptSource == nil)

        source.stubbedTranscriptRoots = [URL(fileURLWithPath: "/tmp/fake/sessions")]
        #expect(store.transcriptSource == nil)

        source.stubbedTranscriptFormat = .codexRollout
        #expect(store.transcriptSource == ProviderTranscriptSource(
            provider: Self.fakeID, roots: [URL(fileURLWithPath: "/tmp/fake/sessions")], format: .codexRollout
        ))

        // Codex's own source names its two folders, in its rollout format.
        let codex = ProviderUsageStore(source: CodexUsageSource(), notificationService: MockNotificationService())
        #expect(codex.transcriptSource?.format == .codexRollout)
        #expect(codex.transcriptSource?.roots.map(\.lastPathComponent) == ["sessions", "archived_sessions"])
        #expect(SessionHistoryService.cacheURL(for: .codex).lastPathComponent == "codex-history-cache.json")
        #expect(SessionHistoryService.cacheURL(for: Self.fakeID).lastPathComponent == "provider-fake-monthly-history-cache.json")
    }

    @Test("History adds a provider's leg as given, and splits its previous total under its id")
    func historyLeg() async throws {
        let day = Calendar.current.startOfDay(for: Date())
        let model = ModelKind.model("fake-pro", of: Self.fakeID)
        let service = CombinedSessionHistoryService(
            claude: HistoryStub(buckets: [Self.bucket(day, .opus5, 100)], previous: 20, provider: .claude),
            providerLegs: {
                [ProviderHistoryLeg(provider: Self.fakeID, service: HistoryStub(
                    buckets: [Self.bucket(day, model, 50)], previous: 5, provider: Self.fakeID
                ))]
            }
        )
        #expect(try await service.loadHistory(range: .sevenDays).first?.totalActive == 150)
        #expect(try await service.loadPreviousPeriodActiveTokens(range: .sevenDays) == [.claude: 20, Self.fakeID: 5])

        let none = CombinedSessionHistoryService(
            claude: HistoryStub(buckets: [Self.bucket(day, .opus5, 100)], previous: 20, provider: .claude),
            providerLegs: { [] }
        )
        #expect(try await none.loadPreviousPeriodActiveTokens(range: .sevenDays) == [.claude: 20])
    }

    @Test("another provider's models are read from their <id>: prefix")
    func modelKinds() {
        let fakeModel = ModelKind.model("fake-pro", of: Self.fakeID)
        #expect(fakeModel.rawValue == "fake-monthly:fake-pro")
        #expect(fakeModel.provider == Self.fakeID)
        #expect(!fakeModel.isCodex)
        #expect(fakeModel.family.provider == Self.fakeID)
        #expect(fakeModel.displayName == "fake-pro")
        #expect(ModelKind.codex(model: "gpt-6").rawValue == "codex:gpt-6")
        #expect(ModelKind.codex(model: "gpt-6").family.displayName == "GPT-6")
        #expect(ModelKind.opus5.provider == .claude)
        #expect(ModelKind.other.family == .other)
        // A prefix that is no provider id is a Claude name, never a provider.
        #expect(ModelKind(rawValue: "Not An Id:x").provider == .claude)
        withFake {
            #expect(ModelFamily(rawValue: "fake-monthly:").displayName == "Fake")
        }
    }

    @Test("History in the fake's mode keeps its models only")
    func gate() {
        let day = Calendar.current.startOfDay(for: Date())
        var bucket = Self.bucket(day, .opus5, 100)
        bucket.tokensByModel[.codex(model: "gpt-6")] = 30
        bucket.tokensByModel[.model("fake-pro", of: Self.fakeID)] = 50
        withFake {
            let gated = HistoryStore.gate([bucket], to: .provider(Self.fakeID))
            #expect(gated.first?.tokensByModel.keys.map(\.rawValue) == ["fake-monthly:fake-pro"])
            let codex = HistoryStore.gate([bucket], to: .codex)
            #expect(codex.first?.tokensByModel.keys.map(\.rawValue) == ["codex:gpt-6"])
        }
    }

    private static func bucket(_ date: Date, _ model: ModelKind, _ tokens: Int) -> HistoryBucket {
        HistoryBucket(
            date: date,
            tokensByModel: [model: tokens],
            tokensByProject: ["/repo": tokens],
            sessionsCount: 1,
            inputTokens: tokens,
            outputTokens: 0,
            cacheReadTokens: 0,
            cacheCreateTokens: 0
        )
    }

    private struct HistoryStub: SessionHistoryServiceProtocol {
        var buckets: [HistoryBucket] = []
        var previous: Int = 0
        var provider: ProviderID

        func loadHistory(range: HistoryRange) async throws -> [HistoryBucket] { buckets }

        func loadPreviousPeriodActiveTokens(range: HistoryRange) async throws -> [MetricProvider: Int] {
            [provider: previous]
        }
    }

    // MARK: - Catalogs

    /// Every key the provider path can look up, in both catalogs, with a
    /// placeholder exactly where the code formats one in.
    @Test("every string another provider's alerts and screens read exists in English and French")
    func catalogs() throws {
        let withSubject = [
            "notif.title.session.orange", "notif.title.session.red",
            "notif.title.model.orange", "notif.title.model.red", "notif.title.model.pace",
            "notif.title.reset.model",
            "notif.title.reminder.daily", "notif.title.reminder.monthly",
            "notif.body.monthly.orange", "notif.body.monthly.red",
            "notif.body.model.orange", "notif.body.model.red",
            "notif.body.reset.daily", "notif.body.reset.monthly", "notif.body.reset.model",
            "notif.body.login.expired.dir",
            "history.empty.unsupported.title", "history.empty.unsupported.subtitle",
        ]
        let plain = [
            "notif.title.daily.orange", "notif.title.daily.red",
            "notif.title.monthly.orange", "notif.title.monthly.red", "notif.title.monthly.pace",
            "notif.body.monthly.orange.fallback", "notif.body.monthly.red.fallback", "notif.body.monthly.pace",
            "notif.body.model.orange.fallback", "notif.body.model.red.fallback", "notif.body.model.pace",
            "notif.title.reset.daily", "notif.title.reset.monthly",
            "notif.body.reminder.daily", "notif.body.reminder.monthly",
            "notif.title.provider.token", "notif.body.provider.token.nocommand",
            "settings.notifications.row.daily", "settings.notifications.row.monthly",
            "settings.notifications.row.models", "settings.notifications.row.models.hint",
            "settings.notifications.reset.daily", "settings.notifications.reset.monthly",
            "settings.notifications.group.providers.hint.many",
        ]
        for language in ["en", "fr"] {
            let url = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Shared/\(language).lproj/Localizable.strings")
            let strings = try #require(NSDictionary(contentsOf: url) as? [String: String], "\(language)")
            for key in withSubject {
                let value = strings[key]
                #expect(value?.components(separatedBy: "%@").count == 2, "\(language) \(key)")
            }
            for key in plain {
                let value = strings[key]
                #expect(value != nil && value?.contains("%") == false, "\(language) \(key)")
            }
            for value in (withSubject + plain).compactMap({ strings[$0] }) {
                #expect(!value.contains("\u{2014}"), "\(language) \(value)")
            }
        }
    }
}

/// The switches Settings > Notifications writes for a provider added after
/// Codex: its own keys, derived from its descriptor.
@Suite("Notification switches of a provider added after Codex", .serialized)
@MainActor
struct ProviderNotificationSettingsTests {

    private static let fakeID = ProviderAlertsTests.fakeID

    private func clean() {
        for entry in NotificationSettingsStore.providerSwitches {
            UserDefaults.standard.removeObject(forKey: NotificationSettingsStore.key(entry.name, for: Self.fakeID))
        }
    }

    @Test("its keys sit under the descriptor's, with their first-launch defaults")
    func keysAndDefaults() {
        ProviderRegistry.$current.withValue(ProviderRegistry(registering: [ProviderAlertsTests.fake])) {
            clean()
            #expect(NotificationSettingsStore.key("enabled", for: Self.fakeID) == "provider.fake-monthly.notifications.enabled")
            #expect(NotificationSettingsStore.key("trackMonthly", for: Self.fakeID) == "provider.fake-monthly.notifications.trackMonthly")
            let store = NotificationSettingsStore()
            let toggles = store.toggles(for: Self.fakeID)
            #expect(toggles.enabled && toggles.trackMonthly && toggles.trackModels && toggles.windowReset)
            #expect(!toggles.resetReminderMonthly && !toggles.tokenExpired)
            #expect(Set(store.otherProviderToggles().keys) == [.copilot, .gemini, Self.fakeID])
        }
        // Outside the binding the fake is unknown: only the built-in GitHub Copilot and Gemini.
        #expect(Set(NotificationSettingsStore().otherProviderToggles().keys) == [.copilot, .gemini])
    }

    @Test("a switch writes its own key, and the reset puts every one back")
    func writes() {
        ProviderRegistry.$current.withValue(ProviderRegistry(registering: [ProviderAlertsTests.fake])) {
            clean()
            let store = NotificationSettingsStore()
            let before = store.providerTogglesRevision
            store.setToggle(\.trackModels, to: false, for: Self.fakeID)
            #expect(UserDefaults.standard.object(forKey: "provider.fake-monthly.notifications.trackModels") as? Bool == false)
            #expect(store.toggles(for: Self.fakeID).trackModels == false)
            #expect(store.providerTogglesRevision == before + 1)

            store.resetOtherProviderToggles()
            #expect(store.toggles(for: Self.fakeID).trackModels == true)
            clean()
        }
    }

    @Test("Codex's switches still go through its own properties and keys")
    func codexRouting() {
        let keys = ["notifCodexTrackWeekly"]
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
        let store = NotificationSettingsStore()
        store.setToggle(\.trackWeekly, to: false, for: .codex)
        #expect(store.codexTrackWeekly == false)
        #expect(UserDefaults.standard.object(forKey: "notifCodexTrackWeekly") as? Bool == false)
        #expect(store.toggles(for: .codex) == store.codexToggles)
        store.codexTrackWeekly = true
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
    }
}
