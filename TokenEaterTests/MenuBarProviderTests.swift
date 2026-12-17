import Foundation
import Testing

extension MenuBarRenderer.ProviderRenderData {
    /// Codex's data with its session and weekly windows, as the frozen
    /// tests built it field by field before every provider shared one shape.
    static func codex(
        session: MenuBarRenderer.WindowSegmentData?,
        weekly: MenuBarRenderer.WindowSegmentData?
    ) -> MenuBarRenderer.ProviderRenderData {
        var data = MenuBarRenderer.ProviderRenderData()
        data.windows[.cadence(.session)] = session
        data.windows[.cadence(.weekly)] = weekly
        return data
    }
}

/// The menu bar with a provider that is neither Claude nor Codex: the fake
/// of `FakeProviderTests`, which meters by month and has a per-model window,
/// so nothing here can pass by borrowing Codex's shape.
@Suite("Menu bar: a provider added after Codex", .serialized)
struct MenuBarProviderTests {

    private static let fakeID = FakeProviderTests.fakeID
    private static let modelWindow = FakeProviderTests.modelWindow

    private func withFake<R>(_ body: () throws -> R) rethrows -> R {
        try ProviderRegistry.$current.withValue(ProviderRegistry(registering: [FakeProviderTests.fake]), operation: body)
    }

    private static let monthly = MenuBarRenderer.WindowSegmentData(
        pct: 30, resetDate: Date().addingTimeInterval(1_000_000), windowDuration: 30 * 86_400,
        hasPacing: true, pacingZone: .chill, pacingDelta: -12
    )

    private static let model = MenuBarRenderer.WindowSegmentData(
        pct: 70, resetDate: Date().addingTimeInterval(1_000_000), windowDuration: 30 * 86_400,
        hasPacing: false, pacingZone: .onTrack, pacingDelta: 0, label: "Fake Pro"
    )

    private static func fakeData(
        monthly: MenuBarRenderer.WindowSegmentData? = monthly,
        model: MenuBarRenderer.WindowSegmentData? = model
    ) -> MenuBarRenderer.ProviderRenderData {
        var data = MenuBarRenderer.ProviderRenderData()
        data.windows[.cadence(.monthly)] = monthly
        data.windows[modelWindow] = model
        return data
    }

    private static func bar(
        _ segments: [MenuBarSegment],
        fake: MenuBarRenderer.ProviderRenderData? = fakeData(),
        codex: MenuBarRenderer.CodexSegmentData? = nil
    ) -> MenuBarRenderer.RenderData {
        var data = MenuBarOutageBadgeTests.sampleRenderData(segments: segments, codex: codex)
        data.visibleProviders = [.claude, .codex, fakeID]
        data.providerData[fakeID] = fake
        return data
    }

    /// A bar whose Claude was never set up, tracking the fake alone.
    private static func withoutClaude(_ segments: [MenuBarSegment]) -> MenuBarRenderer.RenderData {
        var data = MenuBarRenderer.RenderData(
            composition: MenuBarComposition(segments: segments),
            fiveHourPct: 0, sevenDayPct: 0, sonnetPct: 0,
            weeklyPacingDelta: 0, weeklyPacingZone: .onTrack, hasWeeklyPacing: false,
            sessionPacingDelta: 0, sessionPacingZone: .onTrack, hasSessionPacing: false,
            fablePacingDelta: 0, fablePacingZone: .onTrack, hasFablePacing: false,
            hasConfig: false, hasError: true, isAwaitingRefresh: false,
            themeColors: .default, thresholds: .default, menuBarMonochrome: false,
            fiveHourReset: "", fiveHourResetAbsolute: "",
            fiveHourResetDate: nil, sevenDayResetDate: nil, sonnetResetDate: nil,
            hasFiveHourBucket: false,
            resetTextColorHex: "", sessionPeriodColorHex: "",
            smartResetColor: false, smartColorProfile: .balanced, pacingMargin: 10,
            fablePct: 0, hasFable: false, fableResetDate: nil,
            outageActive: false, outageHealth: .healthy, nextPollSeconds: nil,
            extraCreditsPct: 0, hasExtraCredits: false, extraCreditsUncappedSpend: nil,
            extraCreditsUncappedHasSpend: false,
            visibleProviders: [fakeID]
        )
        data.hasNumbers = false
        return data
    }

    private static func usage(_ window: WindowRef?, style: MenuBarSegmentStyle = .labelValue) -> MenuBarSegment {
        MenuBarSegment.metric(.usage(fakeID, window), style: style)!
    }

    private static func pacing(_ window: WindowRef?) -> MenuBarSegment {
        MenuBarSegment.metric(.pacing(fakeID, window), style: .dotDelta)!
    }

    // MARK: - Marks

    @Test("the fake's run gets its mark next to Claude, one per run, as Codex's does")
    func marksNextToClaude() {
        withFake {
            let s = [
                MenuBarSegment(kind: .session, style: .labelValue),
                Self.usage(.cadence(.monthly)),
                Self.pacing(.cadence(.monthly)),
                MenuBarSegment(kind: .serviceStatus, style: .glyph),
                Self.usage(Self.modelWindow),
            ]
            #expect(MenuBarRenderer.layoutPlan(Self.bar(s)) == [
                .segment(s[0].id),
                .providerMark(Self.fakeID), .segment(s[1].id), .segment(s[2].id),
                .segment(s[3].id),
                .providerMark(Self.fakeID), .segment(s[4].id),
            ])
            // The mark belongs to the segment after it: one hit rect each.
            #expect(MenuBarRenderer.renderWithHitRects(Self.bar(s)).hitRects.map(\.id) == s.map(\.id))
        }
    }

    @Test("alone the fake needs no mark; with Codex and no Claude, each run is marked")
    func marksBetweenProviders() {
        withFake {
            let alone = [Self.usage(.cadence(.monthly)), Self.usage(Self.modelWindow)]
            #expect(MenuBarRenderer.layoutPlan(Self.bar(alone)) == alone.map { .segment($0.id) })

            let mixed = [
                MenuBarSegment(kind: .codexSession, style: .labelValue),
                Self.usage(.cadence(.monthly)),
                MenuBarSegment(kind: .codexWeekly, style: .labelValue),
            ]
            let data = Self.bar(mixed, codex: MenuBarOutageBadgeTests.codexWindow)
            #expect(MenuBarRenderer.layoutPlan(data) == [
                .codexMark, .segment(mixed[0].id),
                .providerMark(Self.fakeID), .segment(mixed[1].id),
                .codexMark, .segment(mixed[2].id),
            ])
            // Two providers marked: hovering the bar names them, in its order.
            #expect(MenuBarRenderer.providersToolTip(data) == "Codex · Fake")
        }
    }

    @Test("Claude and Codex alone keep the bar's tooltip as it was")
    func claudeAndCodexTooltipUnchanged() {
        let s = [
            MenuBarSegment(kind: .session, style: .labelValue),
            MenuBarSegment(kind: .codexSession, style: .labelValue),
        ]
        let data = MenuBarOutageBadgeTests.sampleRenderData(segments: s, codex: MenuBarOutageBadgeTests.codexWindow)
        #expect(MenuBarRenderer.layoutPlan(data).contains(.codexMark))
        #expect(MenuBarRenderer.providersToolTip(data) == nil)
        #expect(MenuBarRenderer.toolTip(data) == nil)
    }

    @Test("the fake's mark draws its glyph between the segments, Codex's too")
    func markWidensTheBar() {
        withFake {
            let s = [MenuBarSegment(kind: .session, style: .labelValue), Self.usage(.cadence(.monthly))]
            let marked = MenuBarRenderer.renderUncached(Self.bar(s)).size.width
            var unmarked = Self.bar(s)
            unmarked.visibleProviders = [Self.fakeID]
            let fakeAlone = MenuBarRenderer.renderUncached(unmarked).size.width
            let claudeAlone = MenuBarRenderer.renderUncached(Self.bar([s[0]])).size.width
            #expect(marked > fakeAlone + claudeAlone)
        }
    }

    // MARK: - Windows

    @Test("a monthly window and a per-model window draw, each with its own label")
    func windowsDraw() {
        withFake {
            let monthly = Self.usage(.cadence(.monthly))
            let model = Self.usage(Self.modelWindow)
            let both = Self.bar([monthly, model])
            #expect(MenuBarRenderer.isSegmentAvailable(monthly, data: both))
            #expect(MenuBarRenderer.isSegmentAvailable(model, data: both))
            #expect(MenuBarRenderer.windowData(for: monthly, data: both)?.pct == 30)
            #expect(MenuBarRenderer.windowData(for: model, data: both)?.label == "Fake Pro")
            #expect(MenuBarRenderer.renderWithHitRects(both).hitRects.map(\.id) == [monthly.id, model.id])

            // The model's name is drawn, wider than the "30d" of the month.
            let labelled = MenuBarRenderer.renderUncached(Self.bar([model])).size.width
            var unlabelled = Self.fakeData()
            unlabelled.windows[Self.modelWindow] = MenuBarRenderer.WindowSegmentData(
                pct: 70, resetDate: nil, windowDuration: 30 * 86_400,
                hasPacing: false, pacingZone: .onTrack, pacingDelta: 0
            )
            #expect(labelled > MenuBarRenderer.renderUncached(Self.bar([model], fake: unlabelled)).size.width)
        }
    }

    @Test("a window's label: its length when account-wide, its model's name when scoped, shortened")
    func windowLabels() {
        let now = Date()
        let monthly = ProviderWindowResolver.snapshot(
            for: ProviderWindow(id: "monthly", usedPercent: 30, resetsAt: now.addingTimeInterval(1_000_000), duration: 30 * 86_400),
            now: now
        )
        #expect(MenuBarRenderer.WindowSegmentData(monthly).label == nil)
        #expect(MenuBarRenderer.durationShortLabel(monthly.windowDuration) == "30d")
        let model = ProviderWindowResolver.snapshot(
            for: ProviderWindow(id: "model:fake-pro/monthly", title: "Fake Pro", usedPercent: 70,
                                resetsAt: now.addingTimeInterval(1_000_000), duration: 30 * 86_400),
            now: now
        )
        #expect(MenuBarRenderer.WindowSegmentData(model).label == "Fake Pro")
        #expect(MenuBarRenderer.WindowSegmentData.scopedLabel(id: "model:gemini-2.5-pro-preview/daily", title: nil) == "gemini-2.5-…")
        #expect(MenuBarRenderer.WindowSegmentData.scopedLabel(id: "additional:spark/session", title: nil) == "spark")
        #expect(MenuBarRenderer.WindowSegmentData.scopedLabel(id: "weekly", title: nil) == nil)

        // A placeholder keeps the label its window will have.
        #expect(MenuBarRenderer.WindowSegmentData.placeholder(for: .cadence(.session)).windowDuration == 5 * 3600)
        #expect(MenuBarRenderer.WindowSegmentData.placeholder(for: .cadence(.weekly)).windowDuration == 7 * 86_400)
        #expect(MenuBarRenderer.WindowSegmentData.placeholder(for: .cadence(.monthly)).windowDuration == 30 * 86_400)
        #expect(MenuBarRenderer.WindowSegmentData.placeholder(for: Self.modelWindow).label == "fake-pro")
    }

    @Test("the fake draws nothing with no data: off, out of the mode, or a window it does not report")
    func unavailableWithoutData() {
        withFake {
            let claude = MenuBarSegment(kind: .session, style: .labelValue)
            let s = [claude, Self.usage(.cadence(.monthly)), Self.pacing(Self.modelWindow)]
            let only = [MenuBarRenderer.PlannedVisual.segment(claude.id)]

            // Switched off: no data at all.
            #expect(MenuBarRenderer.layoutPlan(Self.bar(s, fake: nil)) == only)
            // On, but reporting neither window yet.
            #expect(MenuBarRenderer.layoutPlan(Self.bar(s, fake: MenuBarRenderer.ProviderRenderData())) == only)
            // Out of the mode's scope.
            var claudeMode = Self.bar(s)
            claudeMode.visibleProviders = [.claude]
            #expect(MenuBarRenderer.layoutPlan(claudeMode) == only)
            // A window it does not report: that segment alone steps aside.
            let partial = Self.bar(s, fake: Self.fakeData(model: nil))
            #expect(MenuBarRenderer.layoutPlan(partial) == [
                .segment(claude.id), .providerMark(Self.fakeID), .segment(s[1].id),
            ])
        }
    }

    @Test("failed before it ever answered: \"--\" keeps the fake's place; with nothing else, the logo")
    func failedProvider() {
        withFake {
            let fake = [Self.usage(.cadence(.monthly))]
            var failed = MenuBarRenderer.ProviderRenderData(hasNoNumbers: true)
            failed.windows[.cadence(.monthly)] = .placeholder(for: .cadence(.monthly))
            // Claude never set up and the fake's only numbers "--": nothing
            // usable, the logo, as with Codex.
            var nothing = Self.withoutClaude(fake)
            nothing.providerData[Self.fakeID] = failed
            #expect(MenuBarRenderer.renderUncached(nothing).isTemplate)
            // The fake answering keeps the bar up on its own.
            var alone = Self.withoutClaude(fake)
            alone.providerData[Self.fakeID] = Self.fakeData()
            #expect(!MenuBarRenderer.renderUncached(alone).isTemplate)

            // Next to Claude's numbers it keeps its place as "--".
            let mixed = [MenuBarSegment(kind: .session, style: .labelValue)] + fake
            let withClaude = Self.bar(mixed, fake: failed)
            #expect(MenuBarRenderer.renderWithHitRects(withClaude).hitRects.map(\.id) == mixed.map(\.id))
            #expect(MenuBarRenderer.renderUncached(withClaude).tiffRepresentation
                    != MenuBarRenderer.renderUncached(Self.bar(mixed)).tiffRepresentation)
        }
    }

    // MARK: - From the store

    @Test("the bar's data comes from the fake's store, for the windows the layout names")
    @MainActor
    func liveFromStore() throws {
        try ProviderRegistry.$current.withValue(ProviderRegistry()) {
            let source = MockUsageSource(descriptor: FakeProviderTests.fake)
            let now = Date()
            let payload = ProviderPayload(windows: [
                ProviderWindow(id: "monthly", usedPercent: 30, resetsAt: now.addingTimeInterval(1_000_000), duration: 30 * 86_400),
                ProviderWindow(id: "model:fake-pro/monthly", title: "Fake Pro", usedPercent: 70,
                               resetsAt: now.addingTimeInterval(1_000_000), duration: 30 * 86_400),
            ])
            source.stubbedReading = UsageReading(payload: payload)
            source.cached = CachedUsageReading(reading: UsageReading(payload: payload), fetchDate: now)
            let store = ProviderUsageStore(source: source, notificationService: MockNotificationService())
            let codex = ProviderUsageStore(source: MockUsageSource(descriptor: ProviderRegistry.codex), notificationService: MockNotificationService())
            let providers = ProvidersStore(codex: codex)
            #expect(providers.register(store))

            let layout = MenuBarComposition(segments: [
                Self.usage(.cadence(.monthly)),
                Self.pacing(Self.modelWindow),
                Self.usage(.cadence(.daily)),
                MenuBarSegment(kind: .session, style: .labelValue),
            ])
            // Switched off: nothing.
            #expect(MenuBarRenderer.ProviderRenderData.live(store: store, composition: layout) == nil)

            store.setEnabled(true)
            let data = try #require(MenuBarRenderer.ProviderRenderData.live(store: store, composition: layout))
            #expect(data.windows[.cadence(.monthly)]?.pct == 30)
            #expect(data.windows[Self.modelWindow]?.pct == 70)
            #expect(data.windows[Self.modelWindow]?.label == "Fake Pro")
            // The daily window it does not report draws nothing.
            #expect(Set(data.windows.keys) == [.cadence(.monthly), Self.modelWindow])
            #expect(!data.hasNoNumbers && !data.showsLastNumbers)
        }
    }

    // MARK: - Editor

    @Test("the editor offers a provider's seeds then what it reports; per-model windows only where declared")
    func offeredWindows() {
        // Codex: its two seeds, whatever else it reports scoped to a model.
        #expect(MenuBarSegment.offeredWindows(
            for: ProviderRegistry.codex,
            reportedIDs: ["session", "weekly", "additional:spark/session", "model:gpt-5-codex/weekly"]
        ) == [.cadence(.session), .cadence(.weekly)])
        // Which come out as Codex's own four kinds, in the order 6.x listed them.
        var codexKinds: [MenuBarSegmentKind] = []
        for measure in [MetricMeasure.usage, .pacing] {
            for window in [WindowRef.cadence(.session), .cadence(.weekly)] {
                let ref = MetricRef(provider: .codex, window: window, measure: measure)
                if let kind = MenuBarSegment.metric(ref, style: .labelValue)?.kind { codexKinds.append(kind) }
            }
        }
        let expected: [MenuBarSegmentKind] = [.codexSession, .codexWeekly, .codexSessionPacing, .codexWeeklyPacing]
        #expect(codexKinds == expected)

        // The fake: its seeds (the month and the model), then a daily window
        // it reports, each once.
        #expect(MenuBarSegment.offeredWindows(
            for: FakeProviderTests.fake,
            reportedIDs: ["monthly", "daily", "model:fake-pro/monthly", "model:fake-lite/monthly"]
        ) == [.cadence(.monthly), Self.modelWindow, .cadence(.daily), .id("model:fake-lite/monthly")])
    }

    @Test("the editor names a generic segment by its window, a fixed kind by its own name")
    func editorLabels() {
        let now = Date()
        let model = ProviderWindowResolver.snapshot(
            for: ProviderWindow(id: "model:fake-pro/monthly", title: "Fake Pro", usedPercent: 70,
                                resetsAt: now.addingTimeInterval(1_000_000), duration: 30 * 86_400),
            now: now
        )
        #expect(Self.usage(Self.modelWindow).editorLabel(window: model) == "Fake Pro (30d)")
        #expect(Self.usage(Self.modelWindow).editorLabel(window: nil) == "fake-pro")
        let codex = MenuBarSegment(kind: .codexSession, style: .labelValue)
        #expect(codex.editorLabel(window: nil) == MenuBarSegmentKind.codexSession.localizedLabel)
    }
}
