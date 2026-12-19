import Combine
import Foundation
import Testing

/// A provider that is neither Claude nor Codex, made up for the tests, taken
/// through every model the screens build on: the registry, the mode, the
/// compositions (generic kinds, references, lossy decoding), the seeds, the
/// dashboard blocks and the home sections. It meters by month and has a
/// per-model window, which Codex never had, so nothing here can pass by
/// borrowing Codex's shape.
///
/// The fake is registered in a registry bound to each test
/// (`ProviderRegistry.$current.withValue`), never in the shared one, so a
/// suite running next to these never sees it.
@Suite("A provider added after Codex", .serialized)
@MainActor
struct FakeProviderTests {

    static let fakeID = ProviderID(rawValue: "fake-monthly")!
    static let modelWindow = WindowRef.id(ProviderWindow.modelScopedID(model: "fake-pro", window: "monthly"))

    static let fake = ProviderDescriptor(
        id: fakeID,
        displayNameKey: "provider.fake-monthly.name",
        fallbackName: "Fake",
        glyph: .rosette,
        capabilities: [
            .usageWindows: .full, .smartColor: .full, .pacing: .full, .notifications: .none,
            .surfaces: .full, .history: .none, .perModel: .full, .extraCredits: .none,
            .agentWatchers: .none, .outageDetection: .none, .widgets: .none,
        ],
        windowPolicy: .classifiedByDuration,
        setup: ProviderSetup(loginCommand: "fake login", helpURL: nil),
        storage: .namespaced(fakeID),
        seeds: ProviderSeeds(windows: [.cadence(.monthly), modelWindow])
    )

    private static let work = AccountID(rawValue: "acct-work")

    /// Runs `body` with the fake registered, in a registry of its own.
    private func withFake<R>(_ body: () throws -> R) rethrows -> R {
        try ProviderRegistry.$current.withValue(ProviderRegistry(registering: [Self.fake]), operation: body)
    }

    private static func uuid(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))!
    }

    private static func canonical(_ data: Data) throws -> String {
        let object = try JSONSerialization.jsonObject(with: data)
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    private static func canonical(_ json: String) throws -> String {
        try canonical(Data(json.utf8))
    }

    // MARK: - Registry and mode

    @Test("registered in a bound registry: listed after the built-in providers, its mode round-trips")
    func registryAndMode() throws {
        try withFake {
            #expect(ProviderRegistry.ids == [.claude, .codex, .copilot, .gemini, Self.fakeID])
            #expect(ProviderRegistry.others.map(\.id) == [.codex, .copilot, .gemini, Self.fakeID])
            #expect(Self.fakeID.displayName == "Fake")
            let mode = try #require(ProviderMode(rawValue: "fake-monthly"))
            #expect(mode == .provider(Self.fakeID))
            #expect(mode.storageSuffix == ".fake-monthly")
            let data = try JSONEncoder().encode(mode)
            #expect(String(decoding: data, as: UTF8.self) == #""fake-monthly""#)
            #expect(try JSONDecoder().decode(ProviderMode.self, from: data) == mode)
            #expect(ProviderMode.allCases.map(\.rawValue) == ["all", "claude", "codex", "copilot", "gemini", "fake-monthly"])
            // Still only registered ids.
            #expect(ProviderMode(rawValue: "windsurf") == nil)
        }
        // Gone once the binding ends: nothing leaked into the shared registry.
        #expect(ProviderRegistry.ids == [.claude, .codex, .copilot, .gemini])
        #expect(ProviderMode(rawValue: "fake-monthly") == nil)
    }

    @Test("runtime registration: once per id, never a built-in, removable, announced")
    func runtimeRegistration() {
        let registry = ProviderRegistry()
        var changes = 0
        let subscription = registry.changes.sink { changes += 1 }
        #expect(registry.register(Self.fake))
        #expect(!registry.register(Self.fake))
        #expect(!registry.register(ProviderRegistry.codex))
        #expect(registry.descriptors.map(\.id) == [.claude, .codex, .copilot, .gemini, Self.fakeID])
        #expect(registry.descriptor(for: Self.fakeID)?.fallbackName == "Fake")
        #expect(!registry.unregister(.codex))
        #expect(registry.unregister(Self.fakeID))
        #expect(registry.descriptors.map(\.id) == [.claude, .codex, .copilot, .gemini])
        #expect(changes == 2)
        subscription.cancel()
        // The shared registry never saw it.
        #expect(ProviderRegistry.shared.descriptor(for: Self.fakeID) == nil)
    }

    @Test("capabilities give the fake its dashboard blocks and its place in each block's providers")
    func dashboardBlocks() {
        withFake {
            #expect(Self.fake.dashboardBlocks == [.hero, .windows, .pacing, .footer])
            #expect(Set(DashboardBlock.hero.providers) == [.claude, .codex, .copilot, .gemini, Self.fakeID])
            #expect(DashboardBlock.extraCredits.providers == [.claude])
            #expect(ProviderRegistry.codex.dashboardBlocks == [.hero, .windows, .pacing, .footer])
            #expect(ProviderRegistry.claude.dashboardBlocks == DashboardBlock.allCases)
        }
    }

    // MARK: - References

    @Test("a window reference is one string: a cadence name or a window id")
    func windowRefCoding() throws {
        #expect(WindowRef(rawValue: "monthly") == .cadence(.monthly))
        #expect(WindowRef(rawValue: "session") == .cadence(.session))
        #expect(WindowRef.window("weekly") == .cadence(.weekly))
        #expect(WindowRef(rawValue: "model:fake-pro/monthly") == Self.modelWindow)
        #expect(WindowRef(rawValue: "other") == .id("other"))
        for bad in ["", "two words", "tab\there", String(repeating: "x", count: 257)] {
            #expect(WindowRef(rawValue: bad) == nil, "\(bad)")
        }
        let data = try JSONEncoder().encode([WindowRef.cadence(.daily), Self.modelWindow])
        #expect(String(decoding: data, as: UTF8.self) == #"["daily","model:fake-pro\/monthly"]"#)
        #expect(try JSONDecoder().decode([WindowRef].self, from: data) == [.cadence(.daily), Self.modelWindow])
    }

    @Test("every fixed kind resolves to its provider, window and measure, Codex's to its four windows")
    func fixedKindRefs() {
        #expect(MenuBarSegmentKind.codexSession.fixedMetricRef == .usage(.codex, .cadence(.session)))
        #expect(MenuBarSegmentKind.codexWeeklyPacing.fixedMetricRef == .pacing(.codex, .cadence(.weekly)))
        #expect(MenuBarSegmentKind.session.fixedMetricRef == .usage(.claude, .cadence(.session)))
        #expect(MenuBarSegmentKind.sessionReset.fixedMetricRef == nil)
        #expect(MenuBarSegmentKind.serviceStatus.fixedMetricRef == nil)
        #expect(PopoverElementKind.codexSessionPacing.fixedMetricRef == .pacing(.codex, .cadence(.session)))
        #expect(PopoverElementKind.timestamp.fixedMetricRef == nil)
        // Each reference names one kind at most, so writing it back is unambiguous.
        let barRefs = MenuBarSegmentKind.allCases.compactMap(\.fixedMetricRef)
        #expect(Set(barRefs).count == barRefs.count)
        let popoverRefs = PopoverElementKind.allCases.compactMap(\.fixedMetricRef)
        #expect(Set(popoverRefs).count == popoverRefs.count)
        // The generic kinds stay out of the fixed vocabulary.
        #expect(!MenuBarSegmentKind.allCases.contains { $0.isGeneric })
        #expect(!PopoverElementKind.allCases.contains { $0.isGeneric })
    }

    @Test("building a metric writes Codex's frozen kind when one spells it, a generic kind otherwise")
    func metricFactory() throws {
        let codex = try #require(MenuBarSegment.metric(.usage(.codex, .cadence(.weekly)), style: .pill))
        #expect(codex.kind == .codexWeekly && codex.source == nil && codex.window == nil)
        // A Codex window the four kinds do not cover goes generic.
        let codexDaily = try #require(PopoverElement.metric(.usage(.codex, .cadence(.daily)), style: .chip, width: .half))
        #expect(codexDaily.kind == .providerUsage && codexDaily.source == .codex && codexDaily.window == .cadence(.daily))

        let fake = try #require(MenuBarSegment.metric(.pacing(Self.fakeID, Self.modelWindow), style: .dot))
        #expect(fake.kind == .providerPacing)
        #expect(fake.provider == Self.fakeID && fake.kind.provider == nil)
        #expect(fake.metricRef == .pacing(Self.fakeID, Self.modelWindow))
        let element = try #require(PopoverElement.metric(.usage(Self.fakeID, nil), style: .gaugeRing, width: .half))
        #expect(element.metricRef == .usage(Self.fakeID, nil))
        #expect(element.provider == Self.fakeID)

        // Claude has no generic metric, and a fixed kind never carries a source.
        #expect(MenuBarSegment.metric(.usage(.claude, .cadence(.monthly)), style: .pill) == nil)
        #expect(MenuBarSegment(kind: .session, style: .pill, source: Self.fakeID).source == nil)
    }

    // MARK: - Compositions

    static let menuBar = """
    {"segments":[
      {"id":"00000000-0000-4000-8000-000000000001","isHidden":false,"kind":"session","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"labelValue"},
      {"id":"00000000-0000-4000-8000-000000000002","isHidden":false,"kind":"providerUsage","options":{"pacingShape":"circle","resetFormat":"relative"},"source":"fake-monthly","style":"pill","window":"monthly"},
      {"id":"00000000-0000-4000-8000-000000000003","isHidden":true,"kind":"providerPacing","options":{"pacingShape":"star","resetFormat":"relative"},"source":"fake-monthly","style":"dot","window":"model:fake-pro/monthly"},
      {"id":"00000000-0000-4000-8000-000000000004","isHidden":false,"kind":"providerUsage","options":{"pacingShape":"circle","resetFormat":"relative"},"source":"fake-monthly","style":"valueOnly"},
      {"id":"00000000-0000-4000-8000-000000000005","isHidden":false,"kind":"codexSession","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"labelValue"}
    ]}
    """

    static let popover = """
    {"elements":[
      {"id":"00000000-0000-4000-8000-000000000101","isHidden":false,"kind":"planBadge","options":{"content":"percent","showReset":false},"style":"badge","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000102","isHidden":false,"kind":"providerUsage","options":{"content":"percent","showReset":true},"source":"fake-monthly","style":"chip","width":"half","window":"monthly"},
      {"id":"00000000-0000-4000-8000-000000000103","isHidden":false,"kind":"providerUsage","options":{"content":"percent","showReset":true},"source":"fake-monthly","style":"chip","width":"half","window":"model:fake-pro/monthly"},
      {"id":"00000000-0000-4000-8000-000000000104","isHidden":false,"kind":"providerPacing","options":{"content":"percent","showReset":false},"source":"fake-monthly","style":"paceBar","width":"full","window":"monthly"}
    ],"showPlanBadge":true,"showRefreshButton":false,"version":2}
    """

    @Test("a menu bar with generic segments round-trips, source and window written only when set")
    func menuBarRoundTrip() throws {
        try withFake {
            let decoded = try JSONDecoder().decode(MenuBarComposition.self, from: Data(Self.menuBar.utf8))
            #expect(decoded.segments.map(\.id) == (1...5).map(Self.uuid))
            #expect(decoded.segments.map(\.provider) == [.claude, Self.fakeID, Self.fakeID, Self.fakeID, .codex])
            #expect(decoded.segments.map(\.metricRef) == [
                .usage(.claude, .cadence(.session)),
                .usage(Self.fakeID, .cadence(.monthly)),
                .pacing(Self.fakeID, Self.modelWindow),
                .usage(Self.fakeID, nil),
                .usage(.codex, .cadence(.session)),
            ])
            let encoded = try JSONEncoder().encode(decoded)
            #expect(try Self.canonical(encoded) == Self.canonical(Self.menuBar))
        }
    }

    @Test("a popover with generic elements round-trips")
    func popoverRoundTrip() throws {
        try withFake {
            let decoded = try JSONDecoder().decode(PopoverComposition.self, from: Data(Self.popover.utf8))
            #expect(decoded.elements.map(\.kind) == [.planBadge, .providerUsage, .providerUsage, .providerPacing])
            #expect(decoded.elements.compactMap(\.window) == [.cadence(.monthly), Self.modelWindow, .cadence(.monthly)])
            let encoded = try JSONEncoder().encode(decoded)
            #expect(try Self.canonical(encoded) == Self.canonical(Self.popover))
        }
    }

    @Test("the decoders drop a generic segment or element with no source, Claude, a bad id or a bad window, and keep the rest")
    func lossyGeneric() throws {
        let json = """
        {"segments":[
          {"id":"00000000-0000-4000-8000-000000000201","kind":"weekly","style":"pill"},
          {"id":"00000000-0000-4000-8000-000000000202","kind":"providerUsage","style":"pill"},
          {"id":"00000000-0000-4000-8000-000000000203","kind":"providerUsage","source":"claude","style":"pill"},
          {"id":"00000000-0000-4000-8000-000000000204","kind":"providerUsage","source":"Fake Monthly","style":"pill"},
          {"id":"00000000-0000-4000-8000-000000000205","kind":"providerUsage","source":"fake-monthly","style":"pill","window":""},
          {"id":"00000000-0000-4000-8000-000000000206","kind":"providerUsage","source":"windsurf","style":"pill","window":"monthly"},
          {"id":"00000000-0000-4000-8000-000000000207","kind":"codexWeekly","source":"fake-monthly","style":"pill","window":"monthly"}
        ]}
        """
        // Read with the shared registry: `windsurf` is well formed but not
        // registered, and is kept for a provider that registers later.
        let decoded = try JSONDecoder().decode(MenuBarComposition.self, from: Data(json.utf8))
        #expect(decoded.segments.map(\.id) == [201, 206, 207].map(Self.uuid))
        #expect(decoded.segments[1].source == ProviderID(rawValue: "windsurf"))
        // A fixed kind never carries a source or a window, even one a blob holds.
        #expect(decoded.segments[2].source == nil && decoded.segments[2].window == nil)

        let popoverJSON = """
        {"elements":[
          {"id":"00000000-0000-4000-8000-000000000301","kind":"providerPacing","style":"paceBar","width":"full"},
          {"id":"00000000-0000-4000-8000-000000000302","kind":"providerPacing","source":"fake-monthly","style":"paceBar","width":"full","window":"two words"},
          {"id":"00000000-0000-4000-8000-000000000303","kind":"providerPacing","source":"fake-monthly","style":"paceBar","width":"full"}
        ],"version":2}
        """
        let popover = try JSONDecoder().decode(PopoverComposition.self, from: Data(popoverJSON.utf8))
        #expect(popover.elements.map(\.id) == [Self.uuid(303)])
    }

    // MARK: - Seeds

    @Test("the All seeds: two chips and two segments read from the fake's seed windows")
    func allModeSeeds() {
        let popover = PopoverComposition.default.addingSection(for: Self.fake)
        let added = popover.elements.filter { $0.provider == Self.fakeID }
        #expect(added.map(\.kind) == [.providerUsage, .providerUsage])
        #expect(added.map(\.window) == [.cadence(.monthly), Self.modelWindow])
        #expect(added.allSatisfy { $0.style == .chip && $0.width == .half && $0.options.showReset })
        // Right after the last provider element, as Codex's section goes.
        let lastClaude = PopoverComposition.default.elements.lastIndex { $0.provider != nil }!
        #expect(popover.elements[lastClaude + 1].provider == Self.fakeID)
        // Once: a layout already showing the fake gets nothing more.
        #expect(popover.addingSection(for: Self.fake) == popover)

        let bar = MenuBarComposition(segments: [MenuBarSegment(kind: .session, style: .mono)])
            .addingSegments(for: Self.fake)
        #expect(bar.segments.map(\.kind) == [.session, .providerUsage, .providerUsage])
        #expect(bar.segments.suffix(2).map(\.style) == [.mono, .mono])
        #expect(bar.segments.suffix(2).map(\.window) == [.cadence(.monthly), Self.modelWindow])
        #expect(bar.addingSegments(for: Self.fake) == bar)

        // Codex's seeds are its frozen kinds.
        #expect(PopoverComposition.default.addingSection(for: ProviderRegistry.codex)
            .elements.compactMap { $0.provider == .codex ? $0.kind : nil } == [.codexSession, .codexWeekly])
    }

    @Test("the fake's mode starts from Classic read from its two windows; one window keeps only the first's cells")
    func modeSeeds() {
        let popover = PopoverComposition.modeSeed(for: Self.fake)
        #expect(popover.elements.map(\.kind) == [
            .planBadge, .refreshButton, .providerUsage, .providerUsage, .providerPacing, .providerPacing,
            .watchers, .timestamp, .openButton, .quitButton,
        ])
        #expect(popover.elements.compactMap(\.window) == [
            .cadence(.monthly), Self.modelWindow, .cadence(.monthly), Self.modelWindow,
        ])
        #expect(popover.elements.compactMap(\.source).allSatisfy { $0 == Self.fakeID })

        let single = ProviderDescriptor(
            id: Self.fakeID, displayNameKey: "x", fallbackName: "Fake", glyph: .rosette, capabilities: [:],
            windowPolicy: .classifiedByDuration, setup: ProviderSetup(loginCommand: "x", helpURL: nil),
            storage: .namespaced(Self.fakeID), seeds: ProviderSeeds(windows: [.cadence(.daily)])
        )
        #expect(PopoverComposition.modeSeed(for: single).elements.filter { $0.provider != nil }.map(\.kind)
                == [.providerUsage, .providerPacing])

        #expect(MenuBarComposition.modeSeed(for: Self.fake).segments.map(\.metricRef) == [
            .usage(Self.fakeID, .cadence(.monthly)), .usage(Self.fakeID, Self.modelWindow),
        ])
        // Codex's mode seed is exactly the Classic it always had.
        #expect(PopoverComposition.modeSeed(for: ProviderRegistry.codex).isEquivalent(to: .codexClassic))
    }

    // MARK: - Sections

    @Test("the fake gets a home section after the added accounts, a section key in the popover, a column in its mode")
    func sections() throws {
        try withFake {
            #expect(HomeSection(storageID: "fake-monthly") == .provider(Self.fakeID))
            #expect(HomeSection(storageID: "claude") == nil)
            #expect(HomeSectionOrder.defaultOrder(accounts: [.main, Self.work])
                    == [.claude(.main), .codex, .claude(Self.work), .provider(.copilot), .provider(.gemini), .provider(Self.fakeID)])
            #expect(HomeSectionOrder.reconciled(["fake-monthly", "main"], accounts: [.main])
                    == [.provider(Self.fakeID), .claude(.main), .codex, .provider(.copilot), .provider(.gemini)])

            let sections: [HomeSection] = [.claude(.main), .codex, .provider(Self.fakeID)]
            #expect(MonitoringColumns.columns(mode: .provider(Self.fakeID), focused: .main, sections: sections)
                    == [.provider(Self.fakeID)])
            #expect(MonitoringColumns.columns(mode: .provider(Self.fakeID), focused: .main, sections: [.claude(.main)])
                    .isEmpty)
            #expect(MonitoringColumns.columns(mode: .codex, focused: .main, sections: sections) == [.codex])

            let composition = PopoverComposition.default.addingSection(for: Self.fake)
            let groups = PopoverSectionGrouping.groups(
                composition.visibleElements, mode: .all, focused: .main, running: [.main],
                order: [.provider(Self.fakeID), .claude(.main), .codex]
            )
            let headed = groups.filter(\.key.hasHeader)
            #expect(headed.map(\.key) == [.provider(Self.fakeID), .claude(.main)])
            #expect(headed.first?.id == "fake-monthly#0")
        }
        // Unregistered: no section, and its elements are left out of the popover's.
        #expect(HomeSection(storageID: "fake-monthly") == nil)
        let groups = PopoverSectionGrouping.groups(
            PopoverComposition.default.addingSection(for: Self.fake).visibleElements,
            mode: .all, focused: .main, running: [.main]
        )
        #expect(!groups.flatMap(\.elements).contains { $0.provider == Self.fakeID })
    }

    // MARK: - Settings

    private static let keys = [
        "popoverComposition", "popoverComposition.claude", "popoverComposition.codex", "popoverComposition.fake-monthly",
        "menuBarComposition", "menuBarComposition.claude", "menuBarComposition.codex", "menuBarComposition.fake-monthly",
        "dashboardComposition", "dashboardComposition.claude", "dashboardComposition.codex",
        "dashboardComposition.fake-monthly",
        "activeProviderMode", "codexEnabled", "claudeEnabled", "claudeAccounts.v1", "focusedClaudeAccount",
        "sectionOrder", SettingsStore.codexSeededInAllKey, "popoverConfig",
        "provider.fake-monthly.enabled", "provider.fake-monthly.seededInAllMode",
    ]

    /// Clean before each test, never after (the suite convention).
    private func makeStore() -> SettingsStore {
        SettingsStore(
            notificationService: MockNotificationService(),
            tokenProvider: MockTokenProvider(),
            sharedFileService: MockSharedFileService(),
            codexAuthStateProvider: { .notInstalled }
        )
    }

    private func clean() {
        for key in Self.keys { UserDefaults.standard.removeObject(forKey: key) }
    }

    @Test("switched on: a mode pill, a running section, its place in All once, its own mode that a relaunch reopens")
    func settingsLifecycle() throws {
        clean()
        try withFake {
            let store = makeStore()
            #expect(!store.isProviderEnabled(Self.fakeID))
            #expect(store.runningSections == [.claude(.main)])
            #expect(store.orderedSections == [.claude(.main), .codex, .provider(.copilot), .provider(.gemini), .provider(Self.fakeID)])

            store.setProviderEnabled(Self.fakeID, true)
            #expect(UserDefaults.standard.bool(forKey: "provider.fake-monthly.enabled"))
            #expect(store.activeProviders == [.claude, Self.fakeID])
            #expect(store.runningSections == [.claude(.main), .provider(Self.fakeID)])
            #expect(store.modeChoices.map(\.id) == ["all", "claude", "fake-monthly"])

            // Seeded in All, once, under its own flag.
            #expect(UserDefaults.standard.bool(forKey: "provider.fake-monthly.seededInAllMode"))
            #expect(store.popoverComposition.elements.filter { $0.provider == Self.fakeID }.count == 2)
            #expect(store.menuBarComposition.segments.filter { $0.provider == Self.fakeID }.count == 2)
            var trimmed = store.popoverComposition
            trimmed.elements.removeAll { $0.provider == Self.fakeID }
            store.popoverComposition = trimmed
            store.setProviderEnabled(Self.fakeID, false)
            store.setProviderEnabled(Self.fakeID, true)
            #expect(!store.popoverComposition.elements.contains { $0.provider == Self.fakeID })

            // Its own mode: Classic from its windows, saved under its key.
            store.selectScope(.provider(Self.fakeID))
            #expect(store.popoverComposition.isEquivalent(to: .modeSeed(for: Self.fake)))
            #expect(store.menuBarComposition.segments.contains { $0.provider == Self.fakeID })
            #expect(!store.menuBarComposition.segments.contains { $0.provider == .claude })
            #expect(UserDefaults.standard.data(forKey: "popoverComposition.fake-monthly") != nil)
            #expect(UserDefaults.standard.string(forKey: "activeProviderMode") == "fake-monthly")
            let saved = store.popoverComposition

            let relaunched = makeStore()
            #expect(relaunched.activeProviderMode == .provider(Self.fakeID))
            #expect(relaunched.popoverComposition == saved)

            // Switched off: back to All, the section still ordered, not running.
            relaunched.setProviderEnabled(Self.fakeID, false)
            #expect(relaunched.activeProviderMode == .all)
            #expect(relaunched.runningSections == [.claude(.main)])
        }
    }

    @Test("a provider registered after the store was built is picked up; removed, its mode falls back to All")
    func registeredLater() {
        clean()
        UserDefaults.standard.set(true, forKey: "provider.fake-monthly.enabled")
        let registry = ProviderRegistry()
        ProviderRegistry.$current.withValue(registry) {
            let store = makeStore()
            #expect(!store.isProviderEnabled(Self.fakeID))
            registry.register(Self.fake)
            #expect(store.isProviderEnabled(Self.fakeID))
            #expect(store.runningSections.contains(.provider(Self.fakeID)))
            store.selectScope(.provider(Self.fakeID))
            registry.unregister(Self.fakeID)
            #expect(store.activeProviderMode == .all)
            #expect(!store.orderedSections.contains(.provider(Self.fakeID)))
        }
    }

    // MARK: - Stores

    @Test("ProvidersStore registers the fake's store and resolves a reference to its store and window")
    func providersStoreResolves() {
        let registry = ProviderRegistry()
        ProviderRegistry.$current.withValue(registry) {
            let codexSource = MockUsageSource(descriptor: ProviderRegistry.codex)
            let providers = ProvidersStore(codex: ProviderUsageStore(source: codexSource, notificationService: MockNotificationService()))

            let source = MockUsageSource(descriptor: Self.fake)
            let now = Date()
            let payload = ProviderPayload(windows: [
                ProviderWindow(id: "monthly", usedPercent: 30, resetsAt: now.addingTimeInterval(1_000_000), duration: 30 * 86_400),
                ProviderWindow(id: "model:fake-pro/monthly", title: "Fake Pro", usedPercent: 70,
                               resetsAt: now.addingTimeInterval(1_000_000), duration: 30 * 86_400),
            ])
            source.stubbedReading = UsageReading(payload: payload)
            source.cached = CachedUsageReading(reading: UsageReading(payload: payload), fetchDate: now)
            let store = ProviderUsageStore(source: source, notificationService: MockNotificationService())

            #expect(providers.register(store))
            #expect(!providers.register(store))
            #expect(registry.descriptor(for: Self.fakeID) != nil)
            #expect(providers.orderedStores.map(\.descriptor.id) == [.codex, Self.fakeID])

            store.setEnabled(true)
            let monthly = providers.resolve(.usage(Self.fakeID, .cadence(.monthly)))
            #expect(monthly?.window.pct == 30)
            #expect(monthly?.store === store)
            // A per-model window, not among the account-wide gauges.
            let model = providers.resolve(.pacing(Self.fakeID, Self.modelWindow))
            #expect(model?.window.pct == 70)
            #expect(model?.window.title == "Fake Pro")
            #expect(model?.measure == .pacing)
            #expect(providers.resolve(.usage(Self.fakeID, nil))?.window.id == "monthly")
            #expect(providers.resolve(.usage(Self.fakeID, .cadence(.weekly))) == nil)
            #expect(providers.resolve(.usage(.claude, .cadence(.session))) == nil)

            #expect(providers.unregister(Self.fakeID))
            #expect(!providers.unregister(.codex))
            #expect(providers.store(for: Self.fakeID) == nil)
            #expect(!store.isEnabled)
            #expect(registry.descriptor(for: Self.fakeID) == nil)
        }
    }
}
