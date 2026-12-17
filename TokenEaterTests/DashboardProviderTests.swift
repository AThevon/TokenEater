import Foundation
import Testing

/// The dashboard of a provider that is neither Claude nor Codex: the fake of
/// `FakeProviderTests`, which meters by month and has a per-model window.
/// Its glance card, small cards, pacing labels, row of All and sections are
/// read off the same generic path as Codex's, and Codex's stay what they were.
@Suite("Dashboard of any provider", .serialized)
@MainActor
struct DashboardProviderTests {

    private static let fake = FakeProviderTests.fake
    private static let fakeID = FakeProviderTests.fakeID
    private static let modelID = "model:fake-pro/monthly"

    private let now = Date()

    private func withFake<R>(_ body: () throws -> R) rethrows -> R {
        try ProviderRegistry.$current.withValue(ProviderRegistry(registering: [Self.fake]), operation: body)
    }

    private func fakePayload(plan: String? = "Fake Max") -> ProviderPayload {
        ProviderPayload(
            windows: [
                ProviderWindow(id: "monthly", usedPercent: 30, resetsAt: now.addingTimeInterval(20 * 86_400), duration: 30 * 86_400),
                ProviderWindow(id: Self.modelID, title: "Fake Pro", usedPercent: 70,
                               resetsAt: now.addingTimeInterval(5 * 86_400), duration: 30 * 86_400),
            ],
            planLabel: plan,
            footerFacts: [FooterFact(id: "overage", symbol: "creditcard", value: "$4 over", tone: .attention)]
        )
    }

    private func store(_ descriptor: ProviderDescriptor, payload: ProviderPayload, plan: String? = nil) -> ProviderUsageStore {
        let source = MockUsageSource(descriptor: descriptor)
        let reading = UsageReading(payload: payload, plan: plan)
        source.stubbedReading = reading
        source.cached = CachedUsageReading(reading: reading, fetchDate: now)
        let store = ProviderUsageStore(source: source, notificationService: MockNotificationService())
        store.setEnabled(true)
        return store
    }

    // MARK: - Names

    @Test("a monthly window is called Monthly on any provider, 30d on Codex as before")
    func windowNames() {
        let monthly = ProviderWindowResolver.snapshot(
            for: ProviderWindow(id: "monthly", usedPercent: 30, resetsAt: now.addingTimeInterval(86_400), duration: 30 * 86_400),
            now: now
        )
        #expect(monthly.dashboardName(for: Self.fakeID) == String(localized: "dashboard.window.monthly"))
        #expect(monthly.dashboardRowLabel(for: Self.fakeID) == String(localized: "dashboard.window.monthly"))
        #expect(monthly.dashboardPacingLabel(for: Self.fakeID) == String(localized: "dashboard.pacing.monthly"))
        #expect(monthly.dashboardName(for: .codex) == "30d")
        #expect(monthly.dashboardPacingLabel(for: .codex) == "30d · " + String(localized: "pacing.label"))

        let model = ProviderWindowResolver.snapshot(
            for: ProviderWindow(id: Self.modelID, title: "Fake Pro", usedPercent: 70, resetsAt: nil, duration: 30 * 86_400),
            now: now
        )
        #expect(!model.isAccountWide)
        #expect(model.dashboardName(for: Self.fakeID) == "Fake Pro")
        #expect(model.dashboardRowLabel(for: Self.fakeID) == "Fake Pro")

        // Session and week keep the words every provider's cards use.
        let session = ProviderWindowResolver.snapshot(
            for: ProviderWindow(id: "session", usedPercent: 1, resetsAt: nil, duration: 5 * 3600), now: now
        )
        #expect(session.dashboardName(for: Self.fakeID) == String(localized: "dashboard.hero.window.session"))
        #expect(session.dashboardName(for: .codex) == String(localized: "dashboard.hero.window.session"))
        #expect(session.dashboardPacingLabel(for: Self.fakeID) == String(localized: "pacing.session.label"))
        #expect(WindowRef.id(Self.modelID).dashboardFallbackLabel(for: Self.fakeID) == "fake-pro")
        #expect(WindowRef.cadence(.monthly).dashboardFallbackLabel(for: Self.fakeID) == String(localized: "dashboard.window.monthly"))
    }

    // MARK: - Glance card

    @Test("the fake's glance card shows its month; a model's window only when there is nothing else")
    func heroWindow() {
        let windows = ProviderWindowResolver.windows(in: fakePayload(), now: now)
        let models = [ProviderWindowResolver.snapshot(for: fakePayload().windows[1], now: now)]
        let candidates = ProviderHeroWindow.candidates(windows: windows, modelWindows: models)
        #expect(candidates.map(\.id) == ["monthly"])
        #expect(ProviderHeroWindow.resolve(pinned: nil, candidates: candidates, provider: Self.fakeID)?.id == "monthly")
        // A pin the provider no longer reports falls back to the shortest.
        #expect(ProviderHeroWindow.resolve(pinned: "weekly", candidates: candidates, provider: Self.fakeID)?.id == "monthly")
        #expect(ProviderHeroWindow.optionID(candidates[0], provider: Self.fakeID) == "monthly")
        #expect(ProviderHeroWindow.namesResetDay(candidates[0], provider: Self.fakeID))

        let modelOnly = ProviderHeroWindow.candidates(windows: [], modelWindows: models)
        #expect(ProviderHeroWindow.resolve(pinned: nil, candidates: modelOnly, provider: Self.fakeID)?.id == Self.modelID)
    }

    @Test("Codex's glance card: the shortest window, a pin stored as the window's kind, no day on the reset")
    func codexHeroWindow() {
        let windows = ProviderWindowResolver.windows([
            ProviderWindow(id: "monthly", usedPercent: 80, resetsAt: now.addingTimeInterval(86_400), duration: 30 * 86_400),
            ProviderWindow(id: "weekly", usedPercent: 40, resetsAt: now.addingTimeInterval(86_400), duration: 7 * 86_400),
            ProviderWindow(id: "session", usedPercent: 20, resetsAt: now.addingTimeInterval(3600), duration: 5 * 3600),
        ], now: now)
        #expect(ProviderHeroWindow.resolve(pinned: nil, candidates: windows, provider: .codex)?.id == "session")
        #expect(ProviderHeroWindow.resolve(pinned: "weekly", candidates: windows, provider: .codex)?.id == "weekly")
        // 6.x stored Codex's 30-day window as `other`, its kind.
        #expect(ProviderHeroWindow.resolve(pinned: "other", candidates: windows, provider: .codex)?.id == "monthly")
        #expect(windows.map { ProviderHeroWindow.optionID($0, provider: .codex) } == ["session", "weekly", "other"])
        #expect(!ProviderHeroWindow.namesResetDay(windows[1], provider: .codex))
    }

    // MARK: - Row of All

    @Test("the fake's row: its month and its model's window, the month's pace, the earliest reset")
    func fakeRow() {
        let payload = fakePayload()
        let windows = ProviderWindowResolver.windows(in: payload, now: now)
        let all = ProviderWindowResolver.windows(payload.windows, now: now)
        let summary = DashboardSectionSummary.provider(
            Self.fake,
            windows: windows,
            resolve: { ref in ref.map { $0.pick(from: all) } ?? windows.first },
            lastNumbersDate: nil,
            hasNumbers: true,
            hasProblem: false
        )
        #expect(summary.cells.map(\.label) == [String(localized: "dashboard.window.monthly"), "Fake Pro"])
        #expect(summary.cells.map(\.window?.pct) == [30, 70])
        // The provider's own window paces the row, not the model's.
        #expect(summary.pace?.delta == windows[0].pacing?.delta)
        #expect(summary.nextReset?.pct == 70)

        // Before any number: the seeded cells, named, reading "--".
        let empty = DashboardSectionSummary.provider(
            Self.fake, windows: [], resolve: { _ in nil },
            lastNumbersDate: nil, hasNumbers: false, hasProblem: true
        )
        #expect(empty.cells.map(\.label) == [String(localized: "dashboard.window.monthly"), "fake-pro"])
        #expect(empty.cells.allSatisfy { $0.window == nil })
        #expect(empty.pace == nil && empty.nextReset == nil)
    }

    @Test("a provider with no seeds gets its first two windows")
    func unseededRow() {
        let bare = MockUsageSource.testDescriptor
        let windows = ProviderWindowResolver.windows([
            ProviderWindow(id: "daily", usedPercent: 12, resetsAt: now.addingTimeInterval(3600), duration: 86_400),
            ProviderWindow(id: "monthly", usedPercent: 50, resetsAt: now.addingTimeInterval(9 * 86_400), duration: 30 * 86_400),
            ProviderWindow(id: "other", usedPercent: 5, resetsAt: nil, duration: 400 * 86_400),
        ], now: now)
        let summary = DashboardSectionSummary.provider(
            bare, windows: windows, resolve: { ref in ref.flatMap { $0.pick(from: windows) } },
            lastNumbersDate: nil, hasNumbers: true, hasProblem: false
        )
        #expect(summary.cells.map(\.label) == [String(localized: "dashboard.window.daily"), String(localized: "dashboard.window.monthly")])
        #expect(summary.cells.map(\.window?.pct) == [12, 50])
    }

    // MARK: - Stores

    @Test("the fake's store gives the dashboard its model window and its plan; Codex's never draws a model pool")
    func storeReads() {
        withFake {
            let fake = store(Self.fake, payload: fakePayload())
            #expect(fake.windowSnapshots.map(\.id) == ["monthly"])
            #expect(fake.dashboardModelWindows.map(\.id) == [Self.modelID])
            #expect(fake.dashboardModelWindows.first?.title == "Fake Pro")
            #expect(fake.dashboardPlanLabel == "Fake Max")
            #expect(fake.payload?.footerFacts.map(\.id) == ["overage"])
            let summary = DashboardSectionSummary.provider(fake)
            #expect(summary.cells.map(\.window?.pct) == [30, 70])

            // No plan named anywhere: no badge, no tier pill.
            let unnamed = store(Self.fake, payload: fakePayload(plan: nil), plan: "  ")
            #expect(unnamed.dashboardPlanLabel == nil)

            // Codex declares no per-model limit: its Spark pool stays off the dashboard.
            let codex = store(ProviderRegistry.codex, payload: fakePayload(), plan: "plus")
            #expect(codex.dashboardModelWindows.isEmpty)
            #expect(codex.dashboardPlanLabel == CodexPlanType(rawPlan: "plus").displayLabel)
        }
    }

    // MARK: - Sections

    @Test("the fake gets a section of All after Codex, and its own page in its mode")
    func sections() {
        withFake {
            let sections: [HomeSection] = [.claude(.main), .codex, .provider(Self.fakeID)]
            #expect(MonitoringColumns.columns(mode: .all, focused: .main, sections: sections) == sections)
            #expect(MonitoringColumns.columns(mode: .provider(Self.fakeID), focused: .main, sections: sections)
                    == [.provider(Self.fakeID)])
            // Three sections fold All into rows.
            #expect(MonitoringColumns.usesRows(mode: .all, sections: sections.count))
            // Switched off, its mode has nothing to show.
            #expect(MonitoringColumns.columns(mode: .provider(Self.fakeID), focused: .main, sections: [.claude(.main)]).isEmpty)
            // Its blocks: everything but Claude's paid pool.
            #expect(Self.fake.dashboardBlocks == [.hero, .windows, .pacing, .footer])
        }
    }
}
