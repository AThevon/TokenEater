import Foundation
import Testing

/// The popover reads every provider but Claude through one path: an element's
/// `metricRef` resolved against its provider's store. These hold that path on
/// the fake provider of `FakeProviderTests` (a monthly window and a per-model
/// one, which Codex never had) and hold Codex's cells to what they always
/// drew.
@Suite("Popover: providers other than Claude", .serialized)
@MainActor
struct PopoverProviderTests {

    private let fakeID = FakeProviderTests.fakeID
    private let modelWindow = FakeProviderTests.modelWindow

    private func withFake<R>(_ body: () throws -> R) rethrows -> R {
        try ProviderRegistry.$current.withValue(ProviderRegistry(registering: [FakeProviderTests.fake]), operation: body)
    }

    private static func fakePayload(now: Date = Date()) -> ProviderPayload {
        ProviderPayload(
            windows: [
                ProviderWindow(id: "monthly", usedPercent: 30, resetsAt: now.addingTimeInterval(1_000_000), duration: 30 * 86_400),
                ProviderWindow(id: "model:fake-pro/monthly", title: "Fake Pro", usedPercent: 70,
                               resetsAt: now.addingTimeInterval(1_000_000), duration: 30 * 86_400),
            ],
            planLabel: "Fake Max"
        )
    }

    /// A store over `source` with `reading` already cached, switched on.
    private func store(_ source: MockUsageSource, reading: UsageReading?) -> ProviderUsageStore {
        source.cached = reading.map { CachedUsageReading(reading: $0, fetchDate: Date()) }
        if let reading { source.stubbedReading = reading }
        let store = ProviderUsageStore(source: source, notificationService: MockNotificationService())
        store.setEnabled(true)
        return store
    }

    /// Codex's store and the fake's, registered, both with numbers.
    private func makeProviders(fakeHasNumbers: Bool = true) -> (ProvidersStore, codex: ProviderUsageStore, fake: ProviderUsageStore) {
        let fakeReading = fakeHasNumbers ? UsageReading(payload: Self.fakePayload()) : nil
        let codex = store(
            MockUsageSource(descriptor: ProviderRegistry.codex),
            reading: UsageReading(payload: MockUsageSource.payload(), plan: "plus")
        )
        let providers = ProvidersStore(codex: codex)
        let fakeSource = MockUsageSource(descriptor: FakeProviderTests.fake)
        if fakeReading == nil { fakeSource.credential = nil }
        let fake = store(fakeSource, reading: fakeReading)
        providers.register(fake)
        return (providers, codex, fake)
    }

    private func usage() -> UsageStore {
        UsageStore(
            repository: MockUsageRepository(),
            tokenProvider: MockTokenProvider(),
            sharedFileService: MockSharedFileService(),
            notificationService: MockNotificationService(),
            sessionSamplesKey: "PopoverProviderTests.main",
            reloadWidgets: {}
        )
    }

    private func element(_ ref: MetricRef, style: PopoverElementStyle = .chip) -> PopoverElement {
        PopoverElement.metric(ref, style: style, width: .half)!
    }

    // MARK: - The fake

    @Test("a generic element reads its own provider's window: the account-wide one by cadence, the model's by id")
    func fakeSnapshots() throws {
        try withFake {
            let (providers, _, fake) = makeProviders()
            defer { fake.setEnabled(false) }
            let usage = usage()

            let monthly = try #require(PopoverMetricResolver.usageSnapshot(
                for: element(.usage(fakeID, .cadence(.monthly))), usage: usage, providers: providers))
            #expect(monthly.pct == 30)
            #expect(monthly.label == "30d")
            #expect(monthly.provider == fakeID)
            #expect(monthly.windowDuration == 30 * 86_400)
            #expect(!monthly.resetText.isEmpty)

            let model = try #require(PopoverMetricResolver.usageSnapshot(
                for: element(.usage(fakeID, modelWindow)), usage: usage, providers: providers))
            #expect(model.pct == 70)
            #expect(model.label == "Fake Pro")

            // A pace element is no usage cell, and the reverse.
            #expect(PopoverMetricResolver.usageSnapshot(
                for: element(.pacing(fakeID, .cadence(.monthly)), style: .paceBar), usage: usage, providers: providers) == nil)
            let pace = element(.pacing(fakeID, .cadence(.monthly)), style: .paceBar)
            #expect(PopoverMetricResolver.pacing(for: pace, usage: usage, providers: providers)
                    == providers.resolve(.pacing(fakeID, .cadence(.monthly)))?.pacing)
            #expect(PopoverMetricResolver.showsWorkweekBadge(for: pace, providers: providers))
        }
    }

    @Test("presence: a window the provider reports draws, one it does not recompacts the row, an unknown provider draws nothing")
    func fakePresence() {
        withFake {
            let (providers, _, fake) = makeProviders()
            defer { fake.setEnabled(false) }
            let usage = usage()
            #expect(PopoverMetricResolver.isAvailable(element(.usage(fakeID, .cadence(.monthly))), usage: usage, providers: providers))
            #expect(PopoverMetricResolver.isAvailable(element(.pacing(fakeID, modelWindow), style: .paceBar), usage: usage, providers: providers))
            #expect(!PopoverMetricResolver.isAvailable(element(.usage(fakeID, .cadence(.weekly))), usage: usage, providers: providers))

            let windsurf = ProviderID(rawValue: "windsurf")!
            #expect(!PopoverMetricResolver.isAvailable(element(.usage(windsurf, .cadence(.monthly))), usage: usage, providers: providers))
            #expect(PopoverMetricResolver.usageSnapshot(for: element(.usage(windsurf, nil)), usage: usage, providers: providers) == nil)

            // Switched off: nothing.
            fake.setEnabled(false)
            #expect(!PopoverMetricResolver.isAvailable(element(.usage(fakeID, .cadence(.monthly))), usage: usage, providers: providers))
        }
    }

    @Test("failed before any answer: the cells stay and read --, named after the window they wait for")
    func fakeNoNumbers() throws {
        try withFake {
            let (providers, _, fake) = makeProviders(fakeHasNumbers: false)
            defer { fake.setEnabled(false) }
            // The login is read off the main actor, so the refresh that
            // finds none lands later: set the state it leaves.
            fake.errorState = .tokenUnavailable
            #expect(fake.hasNoNumbers)
            let usage = usage()
            let monthly = element(.usage(fakeID, .cadence(.monthly)))
            #expect(PopoverMetricResolver.isAvailable(monthly, usage: usage, providers: providers))
            let snapshot = try #require(PopoverMetricResolver.usageSnapshot(for: monthly, usage: usage, providers: providers))
            #expect(snapshot.valueText == "--")
            #expect(snapshot.resetText.isEmpty)
            #expect(snapshot.label == "30d")
            #expect(snapshot.windowDuration == 30 * 86_400)
            let model = try #require(PopoverMetricResolver.usageSnapshot(
                for: element(.usage(fakeID, modelWindow)), usage: usage, providers: providers))
            #expect(model.label == "fake-pro")
            #expect(PopoverMetricResolver.pacing(
                for: element(.pacing(fakeID, .cadence(.monthly)), style: .paceBar), usage: usage, providers: providers) == nil)
        }
    }

    @Test("the plan: the payload's label for any provider, Codex's own names for Codex")
    func plans() {
        withFake {
            let (_, codex, fake) = makeProviders()
            defer { fake.setEnabled(false); codex.setEnabled(false) }
            #expect(PopoverMetricResolver.planLabel(of: fake) == "Fake Max")
            #expect(PopoverMetricResolver.planLabel(of: codex) == codex.planType.displayLabel)
            #expect(codex.planType != .unknown)
        }
    }

    @Test("visible only while the provider is on and the mode shows it")
    func visibility() {
        for key in Self.settingsKeys { UserDefaults.standard.removeObject(forKey: key) }
        withFake {
            let (providers, codex, fake) = makeProviders()
            defer { fake.setEnabled(false); codex.setEnabled(false) }
            let usage = usage()
            let settings = SettingsStore(
                notificationService: MockNotificationService(),
                tokenProvider: MockTokenProvider(),
                sharedFileService: MockSharedFileService(),
                codexAuthStateProvider: { .notInstalled }
            )
            let monthly = element(.usage(fakeID, .cadence(.monthly)))
            #expect(!PopoverMetricResolver.isVisible(monthly, usage: usage, providers: providers, settings: settings))
            settings.setProviderEnabled(fakeID, true)
            #expect(PopoverMetricResolver.isVisible(monthly, usage: usage, providers: providers, settings: settings))
            settings.selectScope(.claude)
            #expect(!PopoverMetricResolver.isVisible(monthly, usage: usage, providers: providers, settings: settings))
            settings.selectScope(.provider(fakeID))
            #expect(PopoverMetricResolver.isVisible(monthly, usage: usage, providers: providers, settings: settings))
            // The badge has a plan to show in the fake's mode.
            let badge = PopoverElement(kind: .planBadge, style: .badge, width: .half)
            #expect(PopoverMetricResolver.isVisible(badge, usage: usage, providers: providers, settings: settings))
        }
        for key in Self.settingsKeys { UserDefaults.standard.removeObject(forKey: key) }
    }

    private static let settingsKeys = [
        "popoverComposition", "popoverComposition.claude", "popoverComposition.codex", "popoverComposition.fake-monthly",
        "menuBarComposition", "menuBarComposition.claude", "menuBarComposition.codex", "menuBarComposition.fake-monthly",
        "dashboardComposition", "dashboardComposition.claude", "dashboardComposition.codex",
        "dashboardComposition.fake-monthly",
        "activeProviderMode", "codexEnabled", "claudeEnabled", "claudeAccounts.v1", "focusedClaudeAccount",
        "sectionOrder", SettingsStore.codexSeededInAllKey, "popoverConfig",
        "provider.fake-monthly.enabled", "provider.fake-monthly.seededInAllMode",
    ]

    // MARK: - Codex, unchanged

    @Test("Codex's four kinds draw what they always drew: its session and weekly windows, labels, countdowns and paces")
    func codexUnchanged() throws {
        try withFake { try checkCodexUnchanged() }
    }

    private func checkCodexUnchanged() throws {
        let (providers, codex, fake) = makeProviders()
        defer { fake.setEnabled(false); codex.setEnabled(false) }
        let usage = usage()
        let session = try #require(codex.session)
        let weekly = try #require(codex.weekly)

        for (kind, window) in [(PopoverElementKind.codexSession, session), (.codexWeekly, weekly)] {
            let cell = PopoverElement(kind: kind, style: .gaugeRing, width: .half)
            let snapshot = try #require(PopoverMetricResolver.usageSnapshot(for: cell, usage: usage, providers: providers))
            #expect(snapshot.pct == window.pct)
            #expect(snapshot.resetDate == window.resetDate)
            #expect(snapshot.resetText == window.relativeReset)
            #expect(snapshot.windowDuration == window.windowDuration)
            #expect(snapshot.provider == .codex)
            #expect(snapshot.unscaledValue == nil)
            #expect(PopoverMetricResolver.isAvailable(cell, usage: usage, providers: providers))
        }
        #expect(try #require(PopoverMetricResolver.usageSnapshot(
            for: PopoverElement(kind: .codexSession, style: .chip, width: .half), usage: usage, providers: providers)).label == "5h")

        let sessionPace = PopoverElement(kind: .codexSessionPacing, style: .paceBar, width: .full)
        let weeklyPace = PopoverElement(kind: .codexWeeklyPacing, style: .paceBar, width: .full)
        #expect(PopoverMetricResolver.pacing(for: sessionPace, usage: usage, providers: providers) == session.pacing)
        #expect(PopoverMetricResolver.pacing(for: weeklyPace, usage: usage, providers: providers) == weekly.pacing)
        // Codex's session pace has always worn the workweek badge.
        #expect(PopoverMetricResolver.showsWorkweekBadge(for: sessionPace, providers: providers))
        #expect(!PopoverMetricResolver.showsWorkweekBadge(
            for: PopoverElement(kind: .sessionPacing, style: .paceBar, width: .full), providers: providers))
    }

    @Test("Codex off: its cells draw nothing")
    func codexOff() {
        withFake { checkCodexOff() }
    }

    private func checkCodexOff() {
        let (providers, codex, fake) = makeProviders()
        defer { fake.setEnabled(false) }
        codex.setEnabled(false)
        let cell = PopoverElement(kind: .codexWeekly, style: .chip, width: .half)
        #expect(!PopoverMetricResolver.isAvailable(cell, usage: usage(), providers: providers))
        #expect(PopoverMetricResolver.usageSnapshot(for: cell, usage: usage(), providers: providers) == nil)
    }

    // MARK: - Editor

    @Test("the add menu offers the seed windows first, then the rest; Codex's come out as its frozen kinds")
    func offeredWindows() throws {
        try withFake {
            let (providers, codex, fake) = makeProviders()
            defer { fake.setEnabled(false); codex.setEnabled(false) }
            #expect(PopoverMetricResolver.offeredWindows(for: FakeProviderTests.fake, store: fake)
                    == [.cadence(.monthly), modelWindow])
            // Before any answer, the seeds alone.
            #expect(PopoverMetricResolver.offeredWindows(for: FakeProviderTests.fake, store: nil)
                    == [.cadence(.monthly), modelWindow])
            #expect(PopoverMetricResolver.offeredWindows(for: ProviderRegistry.codex, store: providers.codex)
                    == [.cadence(.session), .cadence(.weekly)])

            for (ref, kind) in [
                (MetricRef.usage(.codex, .cadence(.session)), PopoverElementKind.codexSession),
                (.usage(.codex, .cadence(.weekly)), .codexWeekly),
                (.pacing(.codex, .cadence(.session)), .codexSessionPacing),
                (.pacing(.codex, .cadence(.weekly)), .codexWeeklyPacing),
            ] {
                let offered = try #require(PopoverElement.offered(ref))
                let before = PopoverElement.added(kind: kind, account: nil)
                #expect(offered.kind == kind && offered.style == before.style && offered.width == before.width)
                #expect(offered.options == before.options && offered.source == nil && offered.window == nil)
            }
            let generic = try #require(PopoverElement.offered(.pacing(fakeID, modelWindow)))
            #expect(generic.kind == .providerPacing && generic.style == .paceBar && generic.window == modelWindow)
            #expect(PopoverElement.offered(.usage(.claude, .cadence(.session))) == nil)
        }
    }

    @Test("a window's name: its model and cadence, from the live window or from the reference")
    func windowNames() {
        #expect(PopoverWindowNames.parse(modelWindow) == .init(scope: "fake-pro", cadence: .monthly))
        #expect(PopoverWindowNames.parse(.cadence(.daily)) == .init(scope: nil, cadence: .daily))
        #expect(PopoverWindowNames.parse(.id("monthly-2678400")) == .init(scope: nil, cadence: .monthly))
        #expect(PopoverWindowNames.parse(.id("additional:0/weekly")) == .init(scope: "0", cadence: .weekly))
        #expect(PopoverWindowNames.parse(nil) == .init(scope: nil, cadence: nil))
        withFake {
            let (providers, codex, fake) = makeProviders()
            defer { fake.setEnabled(false); codex.setEnabled(false) }
            let live = providers.resolve(.usage(fakeID, modelWindow))?.window
            #expect(PopoverWindowNames.name(for: modelWindow, snapshot: live) == .init(scope: "Fake Pro", cadence: .monthly))
            // Fixed kinds keep their own names.
            #expect(PopoverElementLabel.text(for: PopoverElement(kind: .codexWeekly, style: .chip, width: .half), providers: providers)
                    == PopoverElementKind.codexWeekly.localizedLabel)
        }
    }

    @Test("templates in a provider's mode: read from its windows, the ones it cannot read left out")
    func templatesInProviderMode() throws {
        withFake {
            let fake = FakeProviderTests.fake
            let classic = PopoverBuiltinTemplate.classic.composition(for: fake)
            #expect(classic?.isEquivalent(to: .modeSeed(for: fake)) == true)
            #expect(PopoverBuiltinTemplate.fableFirst.composition(for: fake) == nil)
            #expect(PopoverBuiltinTemplate.complete.composition(for: fake) == nil)
            // A paired template keeps its Claude half, read from the fake,
            // and drops Codex's.
            let paired = PopoverBuiltinTemplate.sideBySide.composition(for: fake)
            let providers = paired?.elements.compactMap(\.provider) ?? []
            #expect(!providers.isEmpty && providers.allSatisfy { $0 == fakeID })
            #expect(paired?.elements.first { $0.provider != nil }?.window == .cadence(.monthly))
            // Claude's templates are themselves.
            #expect(PopoverBuiltinTemplate.complete.composition(for: ProviderRegistry.claude)?
                .isEquivalent(to: PopoverBuiltinTemplate.complete.composition) == true)
        }
        // Codex's Classic is the layout its mode starts from.
        #expect(PopoverBuiltinTemplate.classic.composition(for: ProviderRegistry.codex)?.isEquivalent(to: .codexClassic) == true)
        let sideBySide = try #require(PopoverBuiltinTemplate.sideBySide.composition(for: ProviderRegistry.codex))
        #expect(sideBySide.elements.compactMap(\.provider).allSatisfy { $0 == .codex })
        #expect(sideBySide.elements.filter { $0.kind == .codexSession }.count == 1)
    }

    // MARK: - Sections

    @Test("with two Claude accounts, the fake gets a headed section of its own, in the section order")
    func sections() {
        withFake {
            let work = AccountID(rawValue: "acct-work")
            var composition = PopoverComposition.default
                .addingSection(for: ProviderRegistry.codex)
                .addingSection(for: FakeProviderTests.fake)
            composition.elements.insert(PopoverElement(kind: .weekly, style: .chip, width: .half, account: work), at: 2)
            let order: [HomeSection] = [.provider(fakeID), .claude(work), .claude(.main), .codex]
            let groups = PopoverSectionGrouping.groups(
                composition.visibleElements, mode: .all, focused: .main, running: [.main, work], order: order
            )
            #expect(groups.filter(\.key.hasHeader).map(\.key) == [.provider(fakeID), .claude(work), .claude(.main), .codex])
            let fakeSection = groups.first { $0.key == .provider(fakeID) }
            #expect(fakeSection?.elements.map(\.window) == [.cadence(.monthly), modelWindow])
            // In the fake's own mode only its cells and the chrome are left.
            let own = PopoverSectionGrouping.groups(
                composition.visibleElements.filter { ProviderMode.provider(fakeID).shows($0.provider) },
                mode: .provider(fakeID), focused: .main, running: [.main, work], order: order
            )
            #expect(Set(own.map(\.key)) == [.neutral, .provider(fakeID)])
        }
    }
}
