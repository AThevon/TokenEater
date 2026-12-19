import Foundation

/// The what's-new screen's panes, in order, and where each one's action
/// leads. The host (`MainAppView`) leaves the screen for the destination,
/// the way Done would, so the screen is a doorway rather than a poster.
enum WhatsNewPane: Int, CaseIterable, Identifiable {
    /// GitHub Copilot and Gemini join Claude and Codex, on every screen.
    case providers
    /// Any other tool, through a file the user's own script fills.
    case customSource
    /// History folders from another machine, and the smaller changes.
    case history

    var id: Int { rawValue }

    var action: WhatsNewDestination {
        switch self {
        case .providers, .history: return .providers
        case .customSource: return .addCustomSource
        }
    }
}

enum WhatsNewDestination: Equatable {
    /// Settings > Providers, where Copilot and Gemini are switched on and
    /// a Claude account's History folders are added.
    case providers
    /// The same page, with the "Add your own source" sheet open over it.
    case addCustomSource
}

/// Made-up numbers for the screen. Values only: no store, no record, no
/// file, no login read, so nothing here can be mistaken for, or leak into,
/// the user's own providers.
enum WhatsNewSample {
    /// The four built-in providers, in the order the screen shows them.
    static let providers: [ProviderID] = [.claude, .codex, .copilot, .gemini]
    /// The providers the dashboard sample gives a row: the two new ones.
    /// Four rows under the bar pushed the pane's action below the fold at
    /// the window's default size.
    static let rowProviders: [ProviderID] = [.copilot, .gemini]

    /// One provider's sample windows: the first is what the menu bar shows.
    struct Numbers {
        let provider: ProviderID
        /// The bar's window (Claude's session, Copilot's month).
        let barWindow: WindowRef
        let first: Window
        let second: Window?
        let pace: PacingZone
        let paceDelta: Int
    }

    struct Window {
        let pct: Int
        /// From now, so the countdowns read like a live bar.
        let resetIn: TimeInterval
        let duration: TimeInterval
    }

    static let numbers: [Numbers] = [
        Numbers(
            provider: .claude, barWindow: .cadence(.session),
            first: Window(pct: 42, resetIn: 2 * 3600 + 14 * 60, duration: 5 * 3600),
            second: Window(pct: 61, resetIn: 3 * 86_400 + 5 * 3600, duration: 7 * 86_400),
            pace: .onTrack, paceDelta: 4
        ),
        Numbers(
            provider: .codex, barWindow: .cadence(.session),
            first: Window(pct: 18, resetIn: 3 * 3600 + 40 * 60, duration: 5 * 3600),
            second: Window(pct: 33, resetIn: 4 * 86_400 + 2 * 3600, duration: 7 * 86_400),
            pace: .chill, paceDelta: -12
        ),
        Numbers(
            provider: .copilot, barWindow: .cadence(.monthly),
            first: Window(pct: 57, resetIn: 12 * 86_400 + 6 * 3600, duration: 30 * 86_400),
            second: nil,
            pace: .onTrack, paceDelta: 3
        ),
        Numbers(
            provider: .gemini, barWindow: .cadence(.session),
            first: Window(pct: 25, resetIn: 65 * 60, duration: 5 * 3600),
            second: Window(pct: 47, resetIn: 2 * 86_400 + 9 * 3600, duration: 7 * 86_400),
            pace: .onTrack, paceDelta: -2
        ),
    ]

    /// How the user has the bar and the gauges set, so the samples look
    /// like their own app.
    struct Look {
        var themeColors: ThemeColors = .default
        var thresholds: UsageThresholds = .default
        var monochrome = false
        var resetTextColorHex = ""
        var sessionPeriodColorHex = ""
        var smartColor = true
        var smartColorProfile: SmartColorProfile = .default
        var pacingMargin: Double = 10

        @MainActor
        init(theme: ThemeStore, settings: SettingsStore) {
            themeColors = theme.current
            thresholds = theme.thresholds
            monochrome = theme.menuBarMonochrome
            resetTextColorHex = settings.resetTextColorHex
            sessionPeriodColorHex = settings.sessionPeriodColorHex
            smartColor = settings.smartColorEnabled
            smartColorProfile = settings.smartColorProfile
            pacingMargin = Double(settings.pacingMargin)
        }

        init() {}
    }

    // MARK: - Menu bar

    /// One usage segment per provider, in the classic style, so the bar puts
    /// each provider's mark ahead of its number the way the real one does
    /// once it shows two providers or more.
    static var menuBarComposition: MenuBarComposition {
        MenuBarComposition(segments: numbers.compactMap { sample in
            MenuBarSegment.metric(.usage(sample.provider, sample.barWindow), style: .labelValue)
        })
    }

    static func menuBar(look: Look, now: Date = Date()) -> MenuBarRenderer.RenderData {
        let composition = menuBarComposition
        let claude = numbers[0]
        let sessionReset = now.addingTimeInterval(claude.first.resetIn)
        let weeklyReset = claude.second.map { now.addingTimeInterval($0.resetIn) }
        let session = ResetCountdownFormatter.session(from: sessionReset, now: now)
        var data = MenuBarRenderer.RenderData(
            composition: composition,
            fiveHourPct: claude.first.pct,
            sevenDayPct: claude.second?.pct ?? 0,
            sonnetPct: 0,
            weeklyPacingDelta: claude.paceDelta,
            weeklyPacingZone: claude.pace,
            hasWeeklyPacing: true,
            sessionPacingDelta: 0,
            sessionPacingZone: .onTrack,
            hasSessionPacing: true,
            fablePacingDelta: 0,
            fablePacingZone: .onTrack,
            hasFablePacing: false,
            hasConfig: true,
            hasError: false,
            isAwaitingRefresh: false,
            themeColors: look.themeColors,
            thresholds: look.thresholds,
            menuBarMonochrome: look.monochrome,
            fiveHourReset: session.relative,
            fiveHourResetAbsolute: session.absolute,
            fiveHourResetDate: sessionReset,
            sevenDayResetDate: weeklyReset,
            sonnetResetDate: nil,
            hasFiveHourBucket: true,
            resetTextColorHex: look.resetTextColorHex,
            sessionPeriodColorHex: look.sessionPeriodColorHex,
            smartResetColor: look.smartColor,
            smartColorProfile: look.smartColorProfile,
            pacingMargin: look.pacingMargin,
            fablePct: 0,
            hasFable: false,
            fableResetDate: nil,
            outageActive: false,
            outageHealth: .healthy,
            nextPollSeconds: nil,
            extraCreditsPct: 0,
            hasExtraCredits: false,
            extraCreditsUncappedSpend: nil,
            extraCreditsUncappedHasSpend: false,
            visibleProviders: Set(providers)
        )
        // Keyed by the window each segment names, as the live bar keys them.
        for segment in composition.segments {
            guard let ref = segment.metricRef, ref.provider != .claude,
                  let sample = numbers.first(where: { $0.provider == ref.provider }) else { continue }
            data.providerData[ref.provider, default: .init()].windows[ref.window] = MenuBarRenderer.WindowSegmentData(
                pct: sample.first.pct,
                resetDate: now.addingTimeInterval(sample.first.resetIn),
                windowDuration: sample.first.duration,
                hasPacing: true,
                pacingZone: sample.pace,
                pacingDelta: sample.paceDelta
            )
        }
        return data
    }

    // MARK: - Dashboard rows

    /// Rows like the ones the dashboard's All mode folds its sections into,
    /// for the new providers only, with the cell names each provider's own
    /// row uses.
    struct Row: Identifiable {
        let provider: ProviderID
        let summary: DashboardSectionSummary
        var id: ProviderID { provider }
    }

    static func rows(now: Date = Date()) -> [Row] {
        numbers.filter { rowProviders.contains($0.provider) }.map { sample in
            var cells = [
                DashboardSectionSummary.Cell(
                    label: sample.barWindow.dashboardFallbackLabel(for: sample.provider),
                    window: window(sample.first, now: now)
                ),
            ]
            if let second = sample.second {
                cells.append(DashboardSectionSummary.Cell(
                    label: WindowRef.cadence(.weekly).dashboardFallbackLabel(for: sample.provider),
                    window: window(second, now: now)
                ))
            }
            let paced = sample.second ?? sample.first
            let pace = PacingResult(
                delta: Double(sample.paceDelta),
                expectedUsage: Double(paced.pct - sample.paceDelta),
                actualUsage: Double(paced.pct),
                zone: sample.pace,
                message: "",
                resetDate: now.addingTimeInterval(paced.resetIn)
            )
            return Row(provider: sample.provider, summary: DashboardSectionSummary(cells: cells, pace: pace))
        }
    }

    private static func window(_ sample: Window, now: Date) -> DashboardSectionSummary.Window {
        let reset = now.addingTimeInterval(sample.resetIn)
        let text = sample.duration <= 5 * 3600
            ? ResetCountdownFormatter.session(from: reset, now: now).relative
            : ResetCountdownFormatter.weekly(from: reset, now: now).relative
        return DashboardSectionSummary.Window(pct: sample.pct, resetDate: reset, duration: sample.duration, resetText: text)
    }

    // MARK: - Custom source

    /// The file a user's script would write for an in-house tool: a daily
    /// and a monthly window and a balance, fresh as of `now`.
    static func customSourceDocument(now: Date = Date()) -> CustomSourceDocument {
        CustomSourceDocument(
            name: customSourceName,
            icon: nil,
            plan: nil,
            updatedAt: now.addingTimeInterval(-90),
            refreshSeconds: 300,
            windows: [
                CustomSourceWindow(
                    id: "daily", label: nil, percent: 34,
                    resetsAt: now.addingTimeInterval(9 * 3600 + 20 * 60), windowSeconds: 86_400
                ),
                CustomSourceWindow(
                    id: "monthly", label: nil, percent: 58,
                    resetsAt: now.addingTimeInterval(12 * 86_400), windowSeconds: 30 * 86_400
                ),
            ],
            balance: CustomSourceBalance(
                label: String(localized: "whatsNew.sample.credits"), value: 12.4, unit: "$"
            ),
            error: nil
        )
    }

    static var customSourceName: String { String(localized: "whatsNew.sample.source") }
}
