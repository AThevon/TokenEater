import Combine
import SwiftUI

/// Stats space -> tile-based dashboard.
///
/// Layout follows the CleanMyMac X language : a prominent hero tile carrying
/// the dominant session metric, a grid of secondary metric tiles, a pacing
/// signal row, and an optional extra-usage card. Every surface uses
/// `dsGlass` and pulls colors from `DS` tokens for chrome, while the
/// gauge/pacing colors continue to flow from `ThemeStore` so user themes
/// (default / neon / pastel / monochrome) stay in control of the data hue.
struct MonitoringView: View {
    @EnvironmentObject private var providersStore: ProvidersStore
    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var sessionStore: SessionStore
    @EnvironmentObject private var vendorStatusStore: VendorStatusStore
    @EnvironmentObject private var accountsStore: AccountsStore

    /// Set when this view draws one added Claude account as a column of the
    /// All dashboard: only that account's notice and Claude blocks, over the
    /// account's own `UsageStore`, which the caller injects into the
    /// environment. No header and no scroll view, since the page around it
    /// has both.
    var embeddedAccount: AccountID? = nil
    /// Whether an embedded copy lays its pacing cards side by side, which a
    /// column does once it has the page's width to itself.
    var embeddedPacingAbreast: Bool = false

    /// Lightweight 7d daily-buckets store for the back-of-card stats.
    /// Loaded once on appear, refreshed if older than 60s. The main
    /// account's is owned by `MainAppView` so the cache survives navigation
    /// between spaces; an added account's lives on its `AccountRuntime`, and
    /// reads that account's own folder.
    @ObservedObject var insightsStore: MonitoringInsightsStore

    @State private var heroHover = false
    @State private var refreshHovering = false
    // Hero flip state lives at the parent because `heroTile` is a
    // computed var (not its own struct).
    @State private var heroFlipped: Bool = false
    @State private var heroBlurProgress: CGFloat = 0
    @State private var heroFlipping: Bool = false
    /// The rows of All that show their cards (from three sections, see
    /// `MonitoringColumns.usesRows`). Not stored: every visit starts folded.
    @State private var openRows: Set<HomeSection> = []
    /// Whether the page is wide enough for two sections abreast. Written
    /// only when the width crosses `MonitoringColumns.twoAbreastMinimumWidth`,
    /// so a resize changes it once, not on every frame.
    @State private var pageFitsTwoAbreast = true
    /// Repaints the page when any provider's store changes: the page reads
    /// their windows, plans and dates, and `ProvidersStore` does not relay
    /// its children.
    @StateObject private var providerStores = ProviderStoresFollower()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.glowIntensity) private var glowIntensity

    var body: some View {
        if embeddedAccount != nil {
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                ProviderStatusNotice(provider: .claude)
                blocks(for: .claude, pacingAbreast: embeddedPacingAbreast)
            }
            .onAppear { insightsStore.warmIfStale() }
        } else {
            page
        }
    }

    private var page: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                header

                // One ordered list of blocks drives all three modes. A
                // provider mode renders it once; All renders it once per
                // section, each section a stack of its own, laid out as
                // Studio's Layout and Section order say.
                if isComparing {
                    comparison
                } else if let column = columns.first {
                    VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                        ProviderStatusNotice(provider: column.provider)
                        blocks(for: column.provider, pacingAbreast: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.glanceCard)
                }
                ProviderInvitationRows()
            }
            // The whole block changes shape on a mode switch, not just the
            // band it used to live on, so the animation moved up with it. One
            // value drives it, and `glide` has no overshoot because these
            // cards are expensive to rasterise at a new size.
            .animation(reduceMotion ? nil : DS.Motion.glide, value: columns)
            .padding(DS.Spacing.md)
        }
        .onAppear {
            insightsStore.warmIfStale()
            providerStores.track(providersStore.orderedStores)
        }
        .onChange(of: providersStore.orderedStores.map(\.descriptor.id)) { _, _ in
            providerStores.track(providersStore.orderedStores)
        }
        // Claude mode moving to another account hands this page that
        // account's insights; the view stays, so appear does not fire again.
        .onChange(of: ObjectIdentifier(insightsStore)) { _, _ in insightsStore.warmIfStale() }
    }

    /// Maps a tile id to the matching `ModelFamily` (nil = all-models).
    /// `cowork` maps to nil because it's not present in the JSONL stream
    /// that `SessionHistoryService` aggregates - it falls back to the
    /// minimal back-of-card content.
    private func tileFamily(for id: String) -> ModelFamily? {
        switch id {
        case "sonnet": return .sonnet
        case "opus":   return .opus
        case "weekly": return nil
        default:       return nil
        }
    }

    /// True only for tiles whose family is represented in the JSONL data
    /// (weekly, sonnet, opus). Cowork gets the simple back.
    private func hasRichBack(tileId: String) -> Bool {
        ["weekly", "sonnet", "opus"].contains(tileId)
    }

    // MARK: - Glance window

    /// Which Claude window the glance card shows. Automatic means the shortest
    /// window the plan actually has: the 5-hour one, the window that blocks
    /// you in the next ten minutes, or the week on a plan without it (Claude
    /// Ultra). The same rule drives the Codex card, which is what stops the
    /// two cards from quietly answering different questions.
    enum ClaudeHeroWindow: String, CaseIterable {
        case session
        case weekly

        /// Literal keys rather than an interpolated one: a dynamic key is not
        /// a `LocalizationValue`, and it also hides the string from every tool
        /// that extracts them.
        var localizedLabel: String {
            switch self {
            case .session: return String(localized: "dashboard.hero.window.session")
            case .weekly:  return String(localized: "dashboard.hero.window.weekly")
            }
        }
        var duration: TimeInterval { self == .session ? 5 * 3600 : 7 * 86_400 }

        /// The window drawn for a stored choice (nil is automatic). Without
        /// a session window the week is drawn whatever was chosen, and the
        /// choice is kept as it is: the day the window comes back (Ultra to
        /// Max), the card shows what the user picked.
        static func resolve(pinned: String?, hasSessionWindow: Bool) -> ClaudeHeroWindow {
            guard hasSessionWindow else { return .weekly }
            return pinned.flatMap(ClaudeHeroWindow.init(rawValue:)) ?? .session
        }
    }

    /// The account whose glance card this view draws: the embedded one, the
    /// one Claude mode is focused on, or the main account.
    private var heroAccount: AccountID {
        if let embeddedAccount { return embeddedAccount }
        return settingsStore.activeProviderMode == .claude ? settingsStore.focusedClaudeAccount : .main
    }

    var claudeHeroWindow: ClaudeHeroWindow {
        ClaudeHeroWindow.resolve(
            pinned: settingsStore.heroWindow(for: .claude, account: heroAccount),
            hasSessionWindow: usageStore.hasSessionWindow
        )
    }

    /// The window picker lives in a context menu rather than on the card.
    /// The card is a Button that flips on click, and a menu nested in a
    /// Button's label does not reliably receive its own clicks; right-click is
    /// the macOS gesture for "what else can this do" anyway.
    /// `unavailable` maps an option the plan does not have to the reason,
    /// shown beside it on a disabled line; a stored choice of such an option
    /// draws as automatic, so the checkmark goes there.
    @ViewBuilder
    private func heroWindowMenu(
        for provider: MetricProvider,
        options: [(id: String, label: String)],
        unavailable: [String: String] = [:]
    ) -> some View {
        Section(String(localized: "dashboard.hero.window.menu")) {
            let account = provider == .claude ? heroAccount : .main
            let stored = settingsStore.heroWindow(for: provider, account: account)
            let effective = stored.flatMap { unavailable[$0] == nil ? $0 : nil }
            Button {
                settingsStore.setHeroWindow(nil, for: provider, account: account)
            } label: {
                Label(String(localized: "dashboard.hero.window.auto"),
                      systemImage: effective == nil ? "checkmark" : "")
            }
            ForEach(options, id: \.id) { option in
                let reason = unavailable[option.id]
                Button {
                    settingsStore.setHeroWindow(option.id, for: provider, account: account)
                } label: {
                    Label(reason.map { "\(option.label) (\($0))" } ?? option.label,
                          systemImage: effective == option.id ? "checkmark" : "")
                }
                .disabled(reason != nil)
            }
        }
    }

    // MARK: - Glance band

    /// The providers this page is rendering right now, in declaration order.
    /// Everything that used to ask "Claude and/or Codex?" asks this instead,
    /// so adding a third provider changes `activeProviders` and nothing here.
    var visibleProviders: [MetricProvider] {
        settingsStore.activeProviders.filter { settingsStore.activeProviderMode.shows($0) }
    }

    var showsClaude: Bool { visibleProviders.contains(.claude) }

    /// The plan of each provider on the page but Claude, in display order,
    /// for the header's badges. A provider that names no plan has no badge.
    private var providerPlans: [DashboardProviderPlan] {
        visibleProviders.compactMap { provider in
            guard provider != .claude,
                  let plan = providersStore.store(for: provider)?.dashboardPlanLabel else { return nil }
            return DashboardProviderPlan(provider: provider, plan: plan)
        }
    }

    /// The page's sections: in All, every running Claude account and every
    /// other running provider in the section order of Studio; in a provider
    /// mode, the one it shows.
    private var columns: [HomeSection] {
        MonitoringColumns.columns(
            mode: settingsStore.activeProviderMode,
            focused: settingsStore.focusedClaudeAccount,
            sections: settingsStore.runningSections
        )
    }

    /// True when the page has two sections or more. A provider mode, or a
    /// single active provider with a single account, gets that provider's
    /// own full page instead, with nothing to tell apart. An embedded
    /// account section is always part of several.
    private var isComparing: Bool {
        embeddedAccount != nil || columns.count > 1
    }

    /// The sections All shows. An added account whose store is not there
    /// yet (just added, or resumed) is left out rather than drawn empty.
    private var comparisonColumns: [HomeSection] {
        columns.filter { column in
            guard case .claude(let account) = column, !account.isMain else { return true }
            return accountsStore.usageStore(for: account) != nil
        }
    }

    /// All's sections, laid out as Studio's Arrangement asks (see
    /// `MonitoringColumns.perRow`): stacked full width, or two per row.
    /// Two per row only where two fit side by side; a narrower page stacks
    /// them in every layout.
    ///
    /// The width decides through a yes or no that changes only when the
    /// page crosses the threshold, not through `ViewThatFits`: that one
    /// measured every card of both sections at the threshold width before
    /// laying them out at the real one, on every frame of a resize, and
    /// the two-per-row page dropped a frame in three.
    @ViewBuilder
    private var comparison: some View {
        let shown = comparisonColumns
        if embeddedAccount == nil, MonitoringColumns.usesRows(mode: settingsStore.activeProviderMode, sections: shown.count) {
            sectionRowsFolded(shown)
        } else if MonitoringColumns.perRow(layout: settingsStore.homeLayout, sections: shown.count) > 1 {
            let minimum = MonitoringColumns.twoAbreastMinimumWidth(spacing: DS.Spacing.md)
            sectionRows(shown, perRow: pageFitsTwoAbreast ? 2 : 1)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: TwoAbreastFitKey.self, value: proxy.size.width >= minimum)
                    }
                )
                .onPreferenceChange(TwoAbreastFitKey.self) { fits in
                    if let fits, fits != pageFitsTwoAbreast { pageFitsTwoAbreast = fits }
                }
        } else {
            sectionRows(shown, perRow: 1)
        }
    }

    private func sectionRows(_ sections: [HomeSection], perRow: Int) -> some View {
        let sideBySide = perRow > 1
        // A header names every section once two Claude accounts share the
        // page, and whenever the sections stack, where a section's cards
        // would otherwise run into the next one's with only a name in front
        // of some labels to tell them apart. Claude and Codex side by side
        // keep 6.0's look: no header, the provider's name in front of each
        // card's label.
        let headed = settingsStore.showsAccountMarkers || !sideBySide
        // Rows sit further apart than cards, so a section reads as a unit
        // and the next header starts a new one.
        return VStack(alignment: .leading, spacing: DS.Spacing.xl) {
            ForEach(MonitoringColumns.rows(sections, perRow: perRow), id: \.self) { row in
                // Each section is its own top-aligned stack, at one shared
                // width. A last row with one section left keeps the width of
                // the ones above, so its cards never spread to the full page.
                // The next row starts under the taller section.
                EqualWidthRow(spacing: DS.Spacing.md) {
                    ForEach(row) { section in
                        sectionView(section, pacingAbreast: !sideBySide, headed: headed)
                    }
                    if row.count < perRow {
                        Color.clear.frame(height: 0)
                    }
                }
            }
        }
        // Two small cards per row at most in a section that shares its row,
        // three where it has the page (and only when three fit).
        .environment(\.dashboardTilesPerRow, MetricsGridLayout.maxPerRow(sideBySide: sideBySide))
        // Under a header the cards drop the name in front of their labels.
        .environment(\.dashboardColumnHeaded, headed)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// From three sections, one row per section, each opening on its cards.
    /// An open section takes the page's width, so its pacing cards sit side
    /// by side and its small cards three to a row, as in a provider mode.
    private func sectionRowsFolded(_ sections: [HomeSection]) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            ForEach(sections) { section in
                let open = openRows.contains(section)
                VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                    sectionRow(section, open: open)
                    if open {
                        sectionView(section, pacingAbreast: true, headed: false)
                            .padding(.bottom, DS.Spacing.sm)
                    }
                }
            }
        }
        .environment(\.dashboardTilesPerRow, MetricsGridLayout.maxPerRow(sideBySide: false))
        // The row above names the section, so its cards drop the name.
        .environment(\.dashboardColumnHeaded, true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: sections) { _, now in openRows.formIntersection(now) }
    }

    @ViewBuilder
    private func sectionRow(_ section: HomeSection, open: Bool) -> some View {
        let toggle = {
            withAnimation(reduceMotion ? nil : DS.Motion.glide) {
                if openRows.contains(section) { openRows.remove(section) } else { openRows.insert(section) }
            }
        }
        switch section {
        case .claude(let account):
            if let store = account.isMain ? usageStore : accountsStore.usageStore(for: account) {
                ClaudeSectionRow(store: store, expanded: open, header: { columnHeader(section) }, onToggle: toggle)
            }
        case .provider(let id):
            if let store = providersStore.store(for: id) {
                ProviderSectionRow(store: store, expanded: open, header: { columnHeader(section) }, onToggle: toggle)
            }
        }
    }

    /// One section, top to bottom: its header, its notice, then its blocks.
    /// The main account and every other provider draw here; an added
    /// account draws through an embedded copy of this view over its own
    /// `UsageStore`.
    private func sectionView(_ section: HomeSection, pacingAbreast: Bool, headed: Bool) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            if headed {
                columnHeader(section)
            }
            switch section {
            case .claude(let account) where !account.isMain:
                if let store = accountsStore.usageStore(for: account) {
                    MonitoringView(
                        embeddedAccount: account,
                        embeddedPacingAbreast: pacingAbreast,
                        insightsStore: accountsStore.insightsStore(for: account) ?? insightsStore
                    )
                        .environmentObject(store)
                }
            default:
                ProviderStatusNotice(provider: section.provider)
                blocks(for: section.provider, pacingAbreast: pacingAbreast)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .transition(.glanceCard)
    }

    /// What a section is: the account's identity dot and full name over a
    /// Claude section once several accounts share the page, the provider's
    /// mark and name otherwise ("Claude", or "Codex" as on its mode pill).
    /// The dot only names the account; the values keep their risk colours.
    @ViewBuilder
    private func columnHeader(_ column: HomeSection) -> some View {
        switch column {
        case .claude(let account):
            if settingsStore.showsAccountMarkers {
                let summary = settingsStore.claudeAccount(account)
                DashboardColumnHeader(
                    accountName: summary?.name ?? MetricProvider.claude.displayName,
                    colorHex: summary?.colorHex ?? AccountPalette.presets[0]
                )
            } else {
                DashboardColumnHeader(title: ProviderMode.claude.localizedLabel) {
                    ProviderGlyph(provider: .claude, size: 11)
                        .foregroundStyle(DS.Palette.textTertiary)
                }
            }
        case .provider(let id):
            DashboardColumnHeader(title: ProviderMode.provider(id).localizedLabel) {
                ProviderGlyph(provider: id, size: 11)
                    .foregroundStyle(DS.Palette.textTertiary)
            }
        }
    }


    /// Renders one provider's blocks, in the order Studio put them.
    @ViewBuilder
    private func blocks(for provider: MetricProvider, pacingAbreast: Bool) -> some View {
        ForEach(settingsStore.dashboardComposition.visibleBlocks) { block in
            if block.providers.contains(provider) {
                blockContent(block, for: provider, pacingAbreast: pacingAbreast)
            }
        }
    }

    /// Two paths, like every screen: Claude's blocks over `UsageStore`, and
    /// every other provider's over its own store. A provider with no store
    /// (not registered yet) draws nothing.
    @ViewBuilder
    private func blockContent(_ block: DashboardBlock, for provider: MetricProvider, pacingAbreast: Bool) -> some View {
        if provider == .claude {
            claudeBlockContent(block, pacingAbreast: pacingAbreast)
        } else if let store = providersStore.store(for: provider) {
            providerBlockContent(block, store: store, pacingAbreast: pacingAbreast)
        }
    }

    @ViewBuilder
    private func claudeBlockContent(_ block: DashboardBlock, pacingAbreast: Bool) -> some View {
        switch block {
        case .hero:
            heroTile
                .contextMenu {
                    heroWindowMenu(
                        for: .claude,
                        options: ClaudeHeroWindow.allCases.map { (id: $0.rawValue, label: $0.localizedLabel) },
                        unavailable: usageStore.hasSessionWindow ? [:] : [
                            ClaudeHeroWindow.session.rawValue: EditorUnavailability.noSessionWindow(
                                EditorUnavailability.planName(of: usageStore)
                            ).label,
                        ]
                    )
                }

        case .windows:
            // The hero already shows one window, so the grid never repeats it.
            // On a plan with only the week and no per-model limit that leaves
            // nothing, and an empty grid would only add a gap.
            if !claudeGridTiles.isEmpty {
                grid(of: claudeGridTiles
                    .map { tile in
                        var copy = labelled(tile, for: .claude)
                        copy.lastNumbersDate = usageStore.lastNumbersDate
                        copy.hasNumbers = !usageStore.hasNoNumbers
                        return copy
                    })
            }

        case .pacing:
            // A pace measures frozen numbers against a clock that kept
            // running: meaningless once the login stopped answering.
            if usageStore.lastNumbersDate == nil, !usageStore.hasNoNumbers {
                claudePacing(abreast: pacingAbreast)
            }

        case .extraCredits:
            if let extra = usageStore.extraUsage, extra.isEnabled {
                extraUsageTile(extra)
            }

        case .footer:
            footerPills
        }
    }

    /// Any provider but Claude, Codex included. Which blocks it reaches is
    /// already decided by its capabilities (`DashboardBlock.providers`).
    @ViewBuilder
    private func providerBlockContent(_ block: DashboardBlock, store: ProviderUsageStore, pacingAbreast: Bool) -> some View {
        let provider = store.descriptor.id
        switch block {
        case .hero:
            ProviderHeroCard(store: store)
                .contextMenu {
                    heroWindowMenu(for: provider, options: heroCandidates(of: store)
                        .sorted { $0.windowDuration < $1.windowDuration }
                        .map { (id: ProviderHeroWindow.optionID($0, provider: provider),
                                label: $0.dashboardName(for: provider)) })
                }

        case .windows:
            grid(of: providerGridTiles(of: store))

        case .pacing:
            if store.lastNumbersDate == nil {
                providerPacing(of: store, abreast: pacingAbreast)
            }

        // Claude's paid pool; no other provider declares one.
        case .extraCredits:
            EmptyView()

        case .footer:
            ProviderFooterPills(store: store)
        }
    }

    /// Side by side when the column has the page's width (a single-provider
    /// page, or a column stacked alone on its row), one under the other in a
    /// column that shares the page: the pacing row has always been two cards
    /// abreast where there was room for it.
    @ViewBuilder
    private func claudePacing(abreast: Bool) -> some View {
        // No session card on a plan without the window (it has no pace).
        let cards = [
            (usageStore.hasSessionWindow ? usageStore.fiveHourPacing : nil).map {
                (pacing: $0, label: String(localized: "pacing.session.label"),
                 icon: "clock.fill", workweek: false, cooldown: false)
            },
            usageStore.pacingResult.map {
                (pacing: $0, label: String(localized: "pacing.weekly.label"),
                 icon: "calendar.badge.clock", workweek: true, cooldown: true)
            },
        ].compactMap { $0 }
        let prefix = labelPrefix(for: .claude)

        if cards.isEmpty {
            EmptyView()
        } else if abreast {
            HStack(spacing: DS.Spacing.sm) {
                ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                    pacingCard(pacing: card.pacing, label: card.label, prefix: prefix, icon: card.icon,
                               showWorkweekBadge: card.workweek, showCooldown: card.cooldown)
                        .frame(maxWidth: .infinity)
                }
            }
        } else {
            VStack(spacing: DS.Spacing.sm) {
                ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                    pacingCard(pacing: card.pacing, label: card.label, prefix: prefix, icon: card.icon,
                               showWorkweekBadge: card.workweek, showCooldown: card.cooldown)
                }
            }
        }
    }

    /// One card per window that has a pace, shortest first, abreast or
    /// stacked like Claude's. Only the provider's own windows: a model's
    /// window has a small card, not a pace, as Claude's per-model limits.
    @ViewBuilder
    private func providerPacing(of store: ProviderUsageStore, abreast: Bool) -> some View {
        let provider = store.descriptor.id
        let windows = store.windowSnapshots
            .sorted { $0.windowDuration < $1.windowDuration }
            .filter { $0.pacing != nil }
        if abreast {
            HStack(spacing: DS.Spacing.sm) {
                ForEach(windows) { window in
                    ProviderPacingCard(
                        pacing: window.pacing!,
                        windowLabel: window.dashboardPacingLabel(for: provider),
                        isSession: window.cadence == .session,
                        labelPrefix: labelPrefix(for: provider)
                    )
                    .frame(maxWidth: .infinity)
                }
            }
        } else {
            VStack(spacing: DS.Spacing.sm) {
                ForEach(windows) { window in
                    ProviderPacingCard(
                        pacing: window.pacing!,
                        windowLabel: window.dashboardPacingLabel(for: provider),
                        isSession: window.cadence == .session,
                        labelPrefix: labelPrefix(for: provider)
                    )
                }
            }
        }
    }

    /// Which tile the Claude hero is already showing, so the grid can skip it.
    /// Nil when the hero shows the 5-hour window, which has no tile of its own
    /// in the grid, so nothing is filtered out.
    private var claudeHeroTileID: String? {
        claudeHeroWindow == .weekly ? "weekly" : nil
    }

    /// The small cards of a Claude column: every window but the one its hero
    /// already shows. In every mode: the duplicate showed up as soon as the
    /// hero was pinned to Weekly, which a Claude-only user can do as well.
    private var claudeGridTiles: [TileDescriptor] {
        secondaryTiles.filter { $0.id != claudeHeroTileID }
    }

    /// The windows a provider's glance card can show (see
    /// `ProviderHeroWindow.candidates`).
    private func heroCandidates(of store: ProviderUsageStore) -> [ProviderWindowSnapshot] {
        ProviderHeroWindow.candidates(windows: store.windowSnapshots, modelWindows: store.dashboardModelWindows)
    }

    /// The window a provider's glance card shows, by the card's own rule.
    private func heroWindow(of store: ProviderUsageStore) -> ProviderWindowSnapshot? {
        let provider = store.descriptor.id
        return ProviderHeroWindow.resolve(
            pinned: settingsStore.heroWindow(for: provider),
            candidates: heroCandidates(of: store),
            provider: provider
        )
    }

    /// A provider's small cards: every window but the hero's, shortest
    /// first, then each model's windows for a provider that declares them
    /// (Claude's Sonnet and Fable cards, for any provider).
    private func providerGridTiles(of store: ProviderUsageStore) -> [TileDescriptor] {
        let provider = store.descriptor.id
        let heroID = heroWindow(of: store)?.id
        let accountWide = store.windowSnapshots.sorted { $0.windowDuration < $1.windowDuration }
        let models = store.dashboardModelWindows
        return (accountWide + models)
            .filter { $0.id != heroID }
            .map { window in
                var tile = labelled(TileDescriptor(
                    id: provider.rawValue + "-" + window.id,
                    label: tileName(of: window, among: models, for: provider),
                    icon: window.isAccountWide ? (window.cadence == .session ? "timer" : "calendar") : "cpu",
                    pct: window.pct,
                    resetText: window.relativeReset,
                    resetDate: window.resetDate,
                    windowDuration: window.windowDuration
                ), for: provider)
                tile.lastNumbersDate = store.lastNumbersDate
                return tile
            }
    }

    /// A window's name on its small card. A model with several windows
    /// says which one ("Fake Pro · 5h").
    private func tileName(of window: ProviderWindowSnapshot, among models: [ProviderWindowSnapshot], for provider: ProviderID) -> String {
        let name = window.dashboardName(for: provider)
        guard !window.isAccountWide else { return name }
        let siblings = models.filter { $0.title == window.title }
        return siblings.count > 1 ? name + " · " + window.label : name
    }

    /// The name a card label starts with while several sections share the
    /// page: the provider's, as in 6.0, or the account's. The card drops it
    /// when a header above the section already names it
    /// (`dashboardColumnHeaded`, which the page sets per arrangement): "WORK ·
    /// WEEKLY" under "Work" only costs the label its room.
    private func labelPrefix(for provider: MetricProvider) -> String? {
        isComparing ? columnName(for: provider) : nil
    }

    /// The name a card label gives its column: the provider, or once two
    /// Claude accounts run, the account's own name, since every Claude
    /// column draws with Claude's provider.
    private func columnName(for provider: MetricProvider) -> String {
        guard provider == .claude, let name = accountName else { return provider.displayName }
        return name
    }

    /// The name of the account this view draws, once there are several to
    /// tell apart.
    private var accountName: String? {
        guard settingsStore.showsAccountMarkers else { return nil }
        return settingsStore.claudeAccount(heroAccount)?.name
    }

    /// A tile keeps the name apart, so it can drop it when it runs short.
    private func labelled(_ tile: TileDescriptor, for provider: MetricProvider) -> TileDescriptor {
        var copy = tile
        copy.prefix = labelPrefix(for: provider)
        return copy
    }

    // MARK: - Header

    @ViewBuilder
    private var providerBadges: some View {
        if settingsStore.showsAccountMarkers && showsClaude {
            DashboardAccountPlanBadges(
                columns: columns,
                providerPlans: Dictionary(providerPlans.map { ($0.provider, $0.plan) }, uniquingKeysWith: { first, _ in first })
            )
        } else {
            HStack(spacing: 5) {
                if showsClaude, usageStore.planType != .unknown {
                    DashboardPlanBadge(provider: .claude, plan: usageStore.planType.displayLabel, tint: DS.Palette.planBadge)
                }
                ForEach(providerPlans) { entry in
                    DashboardPlanBadge(provider: entry.provider, plan: entry.plan, tint: DS.Palette.planBadge)
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: DS.Spacing.sm) {
            HStack(spacing: 8) {
                Image("Logo")
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 26, height: 26)
                Text("TokenEater")
                    .font(DS.Typography.title1)
                    .foregroundStyle(DS.Palette.textPrimary)
            }

            // The plan badge, the freshness and the refresh button used to sit
            // here, which quietly made this Claude's header as well as the
            // app's. They now live in each provider's section header.

            // The plan badges used to live in a per-provider section bar that
            // only existed in a provider mode, so switching modes added and
            // removed a whole row and shifted the page. They sit here in every
            // mode instead, and the refresh stays far right in all three.
            providerBadges

            if vendorStatusStore.isDegraded, let status = vendorStatusStore.claudeStatus {
                statusPill(status)
            }

            Spacer()

            // Always present now. It was gated on having two providers back
            // when each provider's own bar carried a refresh of its own; those
            // bars are gone, so gating it left a provider mode with no way to
            // refresh at all. It refreshes whatever is visible, which in a
            // provider mode is that one provider.
            if !visibleProviders.isEmpty {
                // When the numbers on screen were fetched, said like the
                // popover's line, next to the button that fetches them again.
                // Below the plan badges in priority: in a narrow window the
                // line goes before the badges lose their names.
                ViewThatFits(in: .horizontal) {
                    DashboardUpdatedLabel(date: oldestUpdate)
                    Color.clear.frame(width: 0, height: 0)
                }
                .layoutPriority(-1)

                Button {
                    // Every column on the page: each Claude account's own
                    // store, and each other provider's. In Claude mode the page's store is
                    // the focused account's.
                    for column in columns {
                        switch column {
                        case .claude(let account):
                            let store = settingsStore.activeProviderMode == .claude
                                ? usageStore
                                : (accountsStore.usageStore(for: account) ?? usageStore)
                            Task { await store.refresh(force: true) }
                        case .provider(let id):
                            if let store = providersStore.store(for: id) {
                                Task { await store.refresh(force: true) }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(refreshHovering ? DS.Palette.accentHistory : DS.Palette.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(
                            Circle()
                                .fill(refreshHovering
                                      ? DS.Palette.accentHistory.opacity(0.18)
                                      : DS.Palette.glassFill)
                                .overlay(
                                    Circle().stroke(
                                        refreshHovering
                                            ? DS.Palette.accentHistory.opacity(0.55)
                                            : DS.Palette.glassBorder,
                                        lineWidth: 1
                                    )
                                )
                        )
                        .shadow(color: refreshHovering ? DS.Palette.accentHistory.opacity(0.55) : .clear,
                                radius: refreshHovering ? 8 : 0)
                        .scaleEffect(refreshHovering && !reduceMotion ? 1.05 : 1.0)
                }
                .buttonStyle(.plain)
                .help(String(localized: "dashboard.refreshAll"))
                .onHover { hovering in
                    withAnimation(DS.Motion.springSnap) { refreshHovering = hovering }
                }
            }
        }
        .padding(.horizontal, DS.Spacing.xs)
    }

    /// When the oldest numbers on the page were fetched: one stale column
    /// is enough to make the page stale.
    private var oldestUpdate: Date? {
        columns.compactMap { column -> Date? in
            switch column {
            case .claude(let account):
                let store = settingsStore.activeProviderMode == .claude
                    ? usageStore
                    : (accountsStore.usageStore(for: account) ?? usageStore)
                return store.lastUpdate
            case .provider(let id):
                return providersStore.store(for: id)?.lastUpdate
            }
        }.min()
    }

    /// Compact Claude service-status pill, shown inline in the header only when
    /// Claude is degraded/down. Living in the header (instead of a full-width
    /// card below it) keeps it from adding a row that could push the dashboard
    /// into scrolling. Links to the status page; the incident name is in the
    /// tooltip, and the tint scales orange (degraded) -> red (down).
    @ViewBuilder
    private func statusPill(_ status: VendorStatus) -> some View {
        let tint = status.health == .down ? DS.Palette.semanticError : DS.Palette.semanticWarning
        let label = status.health == .down
            ? String(localized: "dashboard.status.down")
            : String(localized: "dashboard.status.degraded")
        Link(destination: status.statusPageURL) {
            HStack(spacing: 5) {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(DS.Palette.textSecondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(0.12))
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(tint.opacity(0.35), lineWidth: 0.6)
                    )
            )
        }
        .buttonStyle(.plain)
        .help(status.activeIncidents.first?.name ?? label)
    }

    // MARK: - Hero tile

    private var heroTile: some View {
        let window = claudeHeroWindow
        let isSession = window == .session
        let pct = isSession ? usageStore.fiveHourPct : usageStore.sevenDayPct
        let resetDate = isSession
            ? usageStore.lastUsage?.fiveHour?.resetsAtDate
            : usageStore.lastUsage?.sevenDay?.resetsAtDate
        let resetText = isSession ? usageStore.fiveHourReset : usageStore.sevenDayReset
        // A login that no longer answers keeps its last numbers, greyed and
        // dated: no risk colour, no pace, no countdown that may have passed.
        // One that never had any reads "--", greyed the same way.
        let lastNumbers = usageStore.lastNumbersDate
        let hasNumbers = !usageStore.hasNoNumbers
        let muted = lastNumbers != nil || !hasNumbers
        let gaugeColor = muted
            ? DS.Palette.textSecondary
            : gaugeColor(pct: pct, resetDate: resetDate, windowDuration: window.duration)
        let gaugeGradient = muted
            ? LinearGradient(colors: [DS.Palette.textSecondary, DS.Palette.textTertiary],
                             startPoint: .topLeading, endPoint: .bottomTrailing)
            : gaugeGradient(pct: pct, resetDate: resetDate, windowDuration: window.duration)
        let zone = muted ? nil : (isSession ? usageStore.fiveHourPacing?.zone : usageStore.pacingResult?.zone)
        let pacing = muted ? nil : (isSession ? usageStore.fiveHourPacing : usageStore.pacingResult)
        // Ambient tint follows the gauge color so the wash, the big
        // number, and the ring all read as a single signal.
        let accent = gaugeColor

        // The back face plots the window's recorded trajectory: the 5-hour
        // readings, or on a plan without a session window, whose card always
        // shows the week, the weekly ones (`UsageStore.weeklySamples`), so
        // such an account keeps its pace graph and live column. A card merely
        // pinned to Weekly keeps 6.1's front-only behaviour.
        let hasBack = isSession || !usageStore.hasSessionWindow
        return Button {
            guard hasBack else { return }
            triggerHeroFlip()
        } label: {
            ZStack {
                if heroFlipped && hasBack {
                    heroBackContent(
                        gaugeColor: gaugeColor,
                        zone: zone,
                        pacing: pacing,
                        window: window
                    )
                } else {
                    heroFrontContent(
                        pct: pct,
                        gaugeColor: gaugeColor,
                        gaugeGradient: gaugeGradient,
                        zone: zone,
                        window: window,
                        resetText: resetText,
                        resetDate: resetDate,
                        lastNumbers: lastNumbers,
                        hasNumbers: hasNumbers
                    )
                }
            }
            // Snap swap (no implicit animation) so the new face is in
            // place at the blur peak rather than crossfading.
            .animation(nil, value: heroFlipped)
            .padding(DS.Spacing.lg)
            .frame(height: 200)
            .blur(radius: heroBlurProgress * 14.0)
            .background(
                ZStack {
                    // No `.ultraThinMaterial` here, deliberately, and it is
                    // not an oversight to fix. The two glance cards are the
                    // only ones in the app whose width animates, and a
                    // material re-blurs its backdrop on every frame of that
                    // resize, which is what made a mode switch feel like it
                    // was stuttering. It was also buying nothing: behind it
                    // sits `dsWindowBackground`, a two-stop linear gradient,
                    // and a blurred linear gradient is the same gradient. The
                    // 15% the fill lets through shows it directly now.
                    RoundedRectangle(cornerRadius: DS.Radius.cardLg)
                        .fill(DS.Palette.bgElevated.opacity(0.85))
                        .dsShadow(heroHover ? DS.Shadow.lift : DS.Shadow.subtle)
                    RoundedRectangle(cornerRadius: DS.Radius.cardLg)
                        .fill(
                            LinearGradient(
                                colors: [accent.opacity(heroHover ? 0.10 : 0.05), .clear],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.cardLg)
                    .stroke(accent.opacity(heroHover ? 0.40 : 0.18), lineWidth: 1)
            )
        }
        .buttonStyle(CardPressStyle(isHovered: heroHover, accent: accent, cornerRadius: DS.Radius.cardLg))
        .help(hasBack ? String(localized: "dashboard.flip.hint") : "")
        .accessibilityHint(hasBack ? Text("dashboard.flip.hint") : Text(verbatim: ""))
        .onHover { hovering in
            withAnimation(DS.Motion.springSnap) { heroHover = hovering }
        }
        // A card that changes window (a choice, or the plan losing its
        // session window) shows its new front, not the old window's back.
        .onChange(of: window) { _, _ in heroFlipped = false }
    }

    @ViewBuilder
    private func heroFrontContent(
        pct: Int, gaugeColor: Color, gaugeGradient: LinearGradient, zone: PacingZone?,
        window: ClaudeHeroWindow, resetText: String, resetDate: Date?, lastNumbers: Date?,
        hasNumbers: Bool
    ) -> some View {
        ProviderHeroFace(
            provider: .claude,
            windowLabel: window.localizedLabel,
            pct: pct,
            gaugeColor: gaugeColor,
            gaugeGradient: gaugeGradient,
            zone: zone,
            resetText: resetText,
            resetDate: resetDate,
            name: accountName,
            lastNumbersDate: lastNumbers,
            hasNumbers: hasNumbers,
            namesResetDay: !usageStore.hasSessionWindow
        )
    }

    /// Hero back face. Left side = pacing graph (equilibrium diagonal +
    /// trajectory + delta fill zone); right side = live session activity.
    /// Reset date stays on the front - no duplication.
    @ViewBuilder
    private func heroBackContent(
        gaugeColor: Color,
        zone: PacingZone?,
        pacing: PacingResult?,
        window: ClaudeHeroWindow
    ) -> some View {
        // The live column gives way before the graph does: full, then
        // without its caption, then gone, so a narrow column keeps a graph
        // wide enough to read and a header that is not cut.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: DS.Spacing.lg) {
                heroBackPacing(gaugeColor: gaugeColor, zone: zone, pacing: pacing, window: window)
                    .frame(minWidth: 170, maxWidth: .infinity, alignment: .leading)
                heroBackLive(gaugeColor: gaugeColor, compact: false)
            }
            HStack(alignment: .center, spacing: DS.Spacing.md) {
                heroBackPacing(gaugeColor: gaugeColor, zone: zone, pacing: pacing, window: window)
                    .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
                heroBackLive(gaugeColor: gaugeColor, compact: true)
            }
            heroBackPacing(gaugeColor: gaugeColor, zone: zone, pacing: pacing, window: window)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }


    @ViewBuilder
    private func heroBackPacing(gaugeColor: Color, zone: PacingZone?, pacing: PacingResult?, window: ClaudeHeroWindow) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack(spacing: DS.Spacing.xs) {
                ProviderGlyph(provider: .claude, size: 11)
                    .foregroundStyle(gaugeColor)
                    .dsGlow(gaugeColor, radius: 4, opacity: 0.6)
                HeroPacingTitle(name: columnName(for: .claude), window: window)
                    .lineLimit(1)
                    .font(DS.Typography.micro)
                    .tracking(1.5)
                    .foregroundStyle(DS.Palette.textSecondary)
                Spacer(minLength: 0)
                if let pacing {
                    // Same number and colour as the pacing card: the zone's,
                    // never orange over an "on track" one.
                    Text("\(pacing.delta >= 0 ? "+" : "")\(Int(pacing.delta))%")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(themeStore.current.pacingColor(for: pacing.zone))
                        .monospacedDigit()
                }
            }

            if let pacing {
                HeroPacingGraph(
                    actualUsage: pacing.actualUsage,
                    expectedUsage: pacing.expectedUsage,
                    deltaColor: themeStore.current.pacingColor(for: pacing.zone),
                    trajectoryColor: gaugeColor,
                    trajectory: window == .session
                        ? PacingSampleBuffer.trajectory(
                            usageStore.sessionSamples,
                            resetDate: usageStore.lastUsage?.fiveHour?.resetsAtDate,
                            windowDuration: window.duration
                        )
                        : PacingSampleBuffer.trajectory(
                            usageStore.weeklySamples,
                            resetDate: usageStore.lastUsage?.sevenDay?.resetsAtDate,
                            windowDuration: window.duration,
                            // The week's pace counts active time only when
                            // a schedule is set; the curve follows it.
                            activeDays: usageStore.pacingSchedule.effectiveActiveDays,
                            activeHours: usageStore.pacingSchedule.effectiveHours
                        )
                )
                .frame(maxWidth: .infinity)
                .frame(height: 92)
            } else {
                Spacer(minLength: 0)
                Text(String(localized: "dashboard.hero.back.noPacing"))
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Palette.textTertiary)
                Spacer(minLength: 0)
            }

            if let zone {
                HStack(spacing: 6) {
                    Image(systemName: zoneGlyph(for: zone))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(themeStore.current.pacingColor(for: zone))
                    Text(zoneLabel(zone).uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(themeStore.current.pacingColor(for: zone))
                }
            }
        }
    }

    /// Right column: live session activity. Sessions count is the headline
    /// number; top model fills the line below. Pulls from SessionStore (kept
    /// in sync by the overlay watcher), narrowed to the sessions running in
    /// this card's account folder.
    private func heroBackLive(gaugeColor: Color, compact: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text(String(localized: "dashboard.hero.back.live"))
                .font(DS.Typography.micro)
                .tracking(1.2)
                .foregroundStyle(DS.Palette.textTertiary)

            let count = sessionStore.activeSessions(for: heroAccount).count
            Text("\(count)")
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .foregroundStyle(count > 0 ? DS.Palette.textPrimary : DS.Palette.textTertiary)
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(count)))
                .animation(DS.Motion.springLiquid, value: count)
            if !compact {
                Text(count == 1
                     ? String(localized: "dashboard.hero.back.activeSession")
                     : String(localized: "dashboard.hero.back.activeSessions"))
                    .font(.system(size: 9, weight: .medium))
                    .tracking(0.8)
                    .foregroundStyle(DS.Palette.textTertiary)
                    .textCase(.uppercase)
            }

            if let topModel = sessionStore.topActiveModelName(for: heroAccount) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(gaugeColor)
                        .frame(width: 5, height: 5)
                    Text(topModel)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(DS.Palette.textSecondary)
                        .lineLimit(1)
                }
                .padding(.top, 2)
            }
        }
        .frame(width: compact ? 84 : 160, height: 160)
    }

    private func statValue(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 8, weight: .bold))
                .tracking(1)
                .foregroundStyle(DS.Palette.textTertiary)
            Text(value)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(color)
                .monospacedDigit()
        }
    }

    private func triggerHeroFlip() {
        guard !heroFlipping else { return }
        heroFlipping = true
        withAnimation(.easeIn(duration: 0.16)) { heroBlurProgress = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            heroFlipped.toggle()
            withAnimation(.easeOut(duration: 0.24)) { heroBlurProgress = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                heroFlipping = false
            }
        }
    }

    // MARK: - Metrics grid

    private func grid(of tiles: [TileDescriptor]) -> some View {
        // Width-filling rows instead of a fixed 3-column grid: the number of
        // secondary tiles varies (Opus/Cowork are shown only when their
        // API bucket exists), so a fixed grid left an empty trailing cell when
        // the count was not a multiple of 3. Each row's tiles stretch to fill
        // the full width, so there is never a hole regardless of tile count.
        // Two per row at most in a column that shares the page, see
        // `DashboardTileGrid`.
        DashboardTileGrid(tiles: tiles) { tile in
            metricTile(tile)
        }
    }

    private func metricTile(_ tile: TileDescriptor) -> some View {
        MetricTile(
            id: tile.id,
            label: tile.label,
            labelPrefix: tile.prefix,
            icon: tile.icon,
            pct: tile.pct,
            resetText: tile.resetText,
            resetDate: tile.resetDate,
            windowDuration: tile.windowDuration,
            smartEnabled: settingsStore.smartColorEnabled,
            pacingMargin: Double(settingsStore.pacingMargin),
            smartProfile: settingsStore.smartColorProfile,
            themeStore: themeStore,
            insights: hasRichBack(tileId: tile.id)
                ? insightsStore.snapshot(for: tileFamily(for: tile.id))
                : nil,
            insightsLoaded: insightsStore.hasLoaded,
            lastNumbersDate: tile.lastNumbersDate,
            hasNumbers: tile.hasNumbers
        )
    }

    /// The Opus weekly countdown, nil when the limit carries no reset.
    private var opusResetText: String? {
        guard let reset = usageStore.lastUsage?.sevenDayOpus?.resetsAtDate else { return nil }
        let relative = ResetCountdownFormatter.weekly(from: reset).relative
        return relative.isEmpty ? nil : relative
    }

    private var secondaryTiles: [TileDescriptor] {
        let weekWindow: TimeInterval = 7 * 86_400
        var tiles: [TileDescriptor] = [
            TileDescriptor(
                id: "weekly",
                label: String(localized: "metric.weekly"),
                icon: "calendar",
                pct: usageStore.sevenDayPct,
                resetText: usageStore.sevenDayReset,
                resetDate: usageStore.lastUsage?.sevenDay?.resetsAtDate,
                windowDuration: weekWindow
            )
        ]
        // Sonnet only exists as a dedicated weekly pool on some plans; on the
        // others the API returns no bucket and the tile would sit at a
        // meaningless permanent 0%. Gate it like Opus/Cowork/Fable below.
        if usageStore.hasSonnet {
            tiles.append(TileDescriptor(
                id: "sonnet",
                label: String(localized: "metric.sonnet"),
                icon: "text.quote",
                pct: usageStore.sonnetPct,
                resetText: usageStore.sonnetReset.isEmpty ? nil : usageStore.sonnetReset,
                resetDate: usageStore.lastUsage?.sevenDaySonnet?.resetsAtDate,
                windowDuration: weekWindow
            ))
        }
        if usageStore.hasOpus {
            tiles.append(TileDescriptor(
                id: "opus",
                label: "Opus",
                icon: "brain.head.profile",
                pct: usageStore.opusPct,
                resetText: opusResetText,
                resetDate: usageStore.lastUsage?.sevenDayOpus?.resetsAtDate,
                windowDuration: weekWindow
            ))
        }
        if usageStore.hasCowork {
            tiles.append(TileDescriptor(
                id: "cowork",
                label: "Cowork",
                icon: "person.2.fill",
                pct: usageStore.coworkPct,
                resetText: nil,
                resetDate: nil,
                windowDuration: weekWindow
            ))
        }
        if usageStore.hasFable {
            tiles.append(TileDescriptor(
                id: "fable",
                label: String(localized: "metric.fable"),
                icon: "books.vertical.fill",
                pct: usageStore.fablePct,
                resetText: usageStore.fableReset.isEmpty ? nil : usageStore.fableReset,
                resetDate: usageStore.lastUsage?.sevenDayFable?.resetsAtDate,
                windowDuration: weekWindow
            ))
        }
        return tiles
    }

    // MARK: - Pacing row

    private func pacingCard(pacing: PacingResult, label: String, prefix: String?, icon: String, showWorkweekBadge: Bool = false, showCooldown: Bool = false) -> some View {
        let tint = themeStore.current.pacingColor(for: pacing.zone)
        let sign = pacing.delta >= 0 ? "+" : ""
        // "back to 0% in 3d 14h" when ahead of pace (#245). Takes the caption
        // line in place of the flavor message: when you're over, the ETA to
        // catch back down is the more useful signal. nil when at/under pace.
        let cooldownText: String? = {
            guard showCooldown, let cooling = pacing.coolingDate else { return nil }
            let relative = ResetCountdownFormatter.weekly(from: cooling).relative
            return relative.isEmpty ? nil : String(format: String(localized: "pacing.cooldown"), relative)
        }()
        let schedule = settingsStore.pacingSchedule
        let offRanges: [ClosedRange<Double>] = (showWorkweekBadge && schedule.isActive)
            ? (pacing.resetDate.map { schedule.offDayRanges(resetDate: $0) } ?? [])
            : []
        let nowInOffDay = showWorkweekBadge && schedule.isOffDay(Date())
        // Calendar-time position for the "now" marker so it aligns with the
        // off-day hatch (#194). nil keeps the active-time expected position.
        let markerFraction: Double? = (showWorkweekBadge && schedule.isActive)
            ? pacing.resetDate.map { schedule.nowFraction(resetDate: $0) }
            : nil
        return VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack(alignment: .top, spacing: DS.Spacing.xs) {
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    HStack(spacing: DS.Spacing.xs) {
                        Image(systemName: icon)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tint)
                        DashboardCardLabel(label: label, prefix: prefix)
                        if showWorkweekBadge {
                            WorkweekBadge(schedule: settingsStore.pacingSchedule, tint: DS.Palette.textTertiary)
                        }
                    }
                    HStack(spacing: DS.Spacing.xxs) {
                        Circle()
                            .fill(tint)
                            .frame(width: 5, height: 5)
                            .dsGlow(tint, radius: 3, opacity: 1.0)
                        Text(zoneLabel(pacing.zone))
                            .font(.system(size: 9, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(tint)
                    }
                }
                Spacer()
                Text("\(sign)\(Int(pacing.delta))%")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .dsGlow(tint, radius: 5, opacity: 0.45)
                    .contentTransition(.numericText(value: pacing.delta))
                    .animation(DS.Motion.springLiquid, value: pacing.delta)
            }

            DashboardPacingTrack(actual: pacing.actualUsage, expected: pacing.expectedUsage, tint: tint, offDayRanges: offRanges, nowInOffDay: nowInOffDay, markerFraction: markerFraction)

            if let cooldownText {
                Text(cooldownText)
                    .font(DS.Typography.label)
                    .foregroundStyle(tint.opacity(0.85))
                    .lineLimit(1)
            } else if !pacing.message.isEmpty {
                Text(pacing.message)
                    .font(DS.Typography.label)
                    .foregroundStyle(tint.opacity(0.85))
                    .lineLimit(1)
            } else {
                Text(" ")
                    .font(DS.Typography.label)
                    .foregroundStyle(.clear)
                    .lineLimit(1)
            }
        }
        .padding(DS.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: DS.Radius.card)
                    .fill(DS.Palette.bgElevated.opacity(0.85))
                    .dsShadow(DS.Shadow.subtle)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.card))
                RoundedRectangle(cornerRadius: DS.Radius.card)
                    .fill(LinearGradient(colors: [tint.opacity(0.06), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card)
                .stroke(tint.opacity(0.2), lineWidth: 1)
        )
    }

    // MARK: - Service status

    // MARK: - Extra usage

    private func extraUsageTile(_ extra: ExtraUsage) -> some View {
        let used = extra.usedCredits ?? 0
        let limit = extra.monthlyLimit ?? 0
        let pct = extra.utilization.map { Int($0) } ?? (limit > 0 ? Int(used / limit * 100) : 0)
        let currency = extra.currency ?? "USD"
        // Same threshold ladder + theme palette as the menu bar / popover /
        // widgets. Extra Credits has no reset window, so it never uses Smart
        // Color; the static gauge thresholds keep every surface in agreement.
        // No monthly limit: a percentage of nothing would read as a reassuring
        // 0 %. Show the amount actually spent instead: neutral while nothing is
        // spent, in the warning colour once something is.
        let uncapped = extra.isUncapped
        let spent = CurrencyFormatter.formatMinorUnits(used, currencyCode: currency, locale: .current)
        // Grey while these are the last numbers of a login that no longer
        // answers: a frozen amount carries no risk colour.
        let tint: Color = usageStore.lastNumbersDate != nil ? DS.Palette.textTertiary : uncapped
            ? (used > 0
                ? themeStore.current.gaugeColor(for: Double(themeStore.thresholds.warningPercent), thresholds: themeStore.thresholds)
                : DS.Palette.textSecondary)
            : themeStore.current.gaugeColor(for: Double(pct), thresholds: themeStore.thresholds)

        return VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            // The small cards' header (icon, small capitals): a 17 pt title
            // made this one card read as a section heading among them.
            HStack(spacing: DS.Spacing.xs) {
                Image(systemName: "creditcard")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint.opacity(0.8))
                    .frame(width: 14)
                DashboardCardLabel(label: String(localized: "dashboard.extra.title"))
                Spacer()
                Text(uncapped ? spent : "\(pct)%")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .dsGlow(tint, radius: 4, opacity: 0.45)
            }
            if limit > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(DS.Palette.glassFillHi)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(LinearGradient(colors: [tint.opacity(0.7), tint], startPoint: .leading, endPoint: .trailing))
                            .frame(width: geo.size.width * CGFloat(min(max(pct, 0), 100)) / 100)
                    }
                }
                .frame(height: 6)
                HStack(spacing: DS.Spacing.xs) {
                    Text(CurrencyFormatter.formatMinorUnits(used, currencyCode: currency, locale: .current))
                        .font(DS.Typography.label)
                        .foregroundStyle(DS.Palette.textSecondary)
                    Text(String(localized: "dashboard.extra.separator"))
                        .font(DS.Typography.label)
                        .foregroundStyle(DS.Palette.textTertiary)
                    Text(CurrencyFormatter.formatMinorUnits(limit, currencyCode: currency, locale: .current))
                        .font(DS.Typography.label)
                        .foregroundStyle(DS.Palette.textSecondary)
                    Spacer()
                    Text(String(localized: "dashboard.extra.monthly"))
                        .font(DS.Typography.label)
                        .foregroundStyle(DS.Palette.textTertiary)
                }
            } else {
                // The tile only shows while the pool is enabled, so no limit here
                // always means uncapped. Where the bar would be: an open dotted
                // line, the same shape the popover and the widgets draw.
                DottedBar(lineWidth: 6, color: tint)
                    .frame(height: 6)
                Text(String(localized: "dashboard.extra.uncapped"))
                    .font(DS.Typography.label)
                    .foregroundStyle(tint)
            }
        }
        .padding(DS.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsGlass(radius: DS.Radius.card, shadow: DS.Shadow.subtle)
    }

    // MARK: - Footer pills

    private var footerPills: some View {
        DashboardPillRow(pills: claudePills)
    }

    private var claudePills: [DashboardPill] {
        var pills: [DashboardPill] = []
        if let tier = usageStore.rateLimitTier {
            // Ultra reports Max 20x's tier: the plan's own name says it right.
            let value = usageStore.planType == .ultra ? "Ultra" : tier.formattedRateLimitTier
            pills.append(DashboardPill(id: "tier", icon: "sparkles", label: String(localized: "dashboard.tier"),
                                       value: value, tint: DS.Palette.planBadge))
        }
        if let org = usageStore.organizationName {
            pills.append(DashboardPill(id: "org", icon: "building.2.fill", label: String(localized: "dashboard.org"),
                                       value: org, tint: DS.Palette.accentHistory))
        }
        return pills
    }

    // MARK: - Helpers

    /// Smart-aware gauge color helper. When the user enabled "Smart Color" in
    /// Themes, uses the risk-aware formula (utilization x time-to-reset);
    /// otherwise falls back to the static threshold ramp.
    private func gaugeColor(pct: Int, resetDate: Date?, windowDuration: TimeInterval) -> Color {
        GaugeColorResolver.color(
            mode: GaugeColorResolver.mode(smartColorEnabled: settingsStore.smartColorEnabled, windowDuration: windowDuration),
            utilization: pct,
            resetDate: resetDate,
            windowDuration: windowDuration,
            theme: themeStore.current,
            thresholds: themeStore.thresholds,
            pacingMargin: Double(settingsStore.pacingMargin),
            profile: settingsStore.smartColorProfile
        )
    }

    private func gaugeGradient(pct: Int, resetDate: Date?, windowDuration: TimeInterval) -> LinearGradient {
        GaugeColorResolver.gradient(
            mode: GaugeColorResolver.mode(smartColorEnabled: settingsStore.smartColorEnabled, windowDuration: windowDuration),
            utilization: pct,
            resetDate: resetDate,
            windowDuration: windowDuration,
            theme: themeStore.current,
            thresholds: themeStore.thresholds,
            pacingMargin: Double(settingsStore.pacingMargin),
            profile: settingsStore.smartColorProfile,
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private func zoneGlyph(for zone: PacingZone?) -> String {
        ProviderHeroFace.zoneGlyph(for: zone)
    }

    private func zoneLabel(_ zone: PacingZone) -> String {
        switch zone {
        case .chill:   String(localized: "pacing.zone.chill")
        case .onTrack: String(localized: "pacing.zone.ontrack")
        case .warning: String(localized: "pacing.zone.warning")
        case .hot:     String(localized: "pacing.zone.hot")
        }
    }

}

// MARK: - Plan badges

/// A plan badge of the dashboard header: whose plan (the provider's mark, or
/// an account's dot and name) and which.
private struct DashboardPlanBadge: View {
    let provider: MetricProvider
    let plan: String
    let tint: Color
    var account: ClaudeAccountSummary? = nil
    /// How much an account's badge says when the header runs short of room:
    /// its name and plan, then its plan, then its dot alone (the rest in the
    /// tooltip).
    var detail: Detail = .full

    enum Detail { case full, plan, dot }

    var body: some View {
        HStack(spacing: 4) {
            if let account {
                AccountDot(colorHex: account.colorHex, size: 7)
                if detail == .full {
                    Text(account.name)
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(DS.Palette.textSecondary)
                }
            } else {
                ProviderGlyph(provider: provider, size: 10)
            }
            if detail != .dot {
                Text(plan)
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.5)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(DS.Palette.textPrimary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.input, style: .continuous)
                .fill(tint.opacity(0.22))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.input, style: .continuous)
                        .stroke(tint.opacity(0.45), lineWidth: 0.6)
                )
        )
        .help(account.map { $0.name + " · " + plan } ?? plan)
    }
}

/// A provider's plan, as the header's badge shows it.
private struct DashboardProviderPlan: Identifiable {
    let provider: ProviderID
    let plan: String

    var id: ProviderID { provider }
}

/// The header's badges once two Claude accounts run: one per Claude column,
/// dot and name and plan, and every other provider's in its column's place.
/// It follows the added accounts' stores itself, since their plans arrive
/// with their profiles; the other providers' plans come from the page, which
/// observes their stores.
private struct DashboardAccountPlanBadges: View {
    let columns: [HomeSection]
    let providerPlans: [ProviderID: String]

    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var accountsStore: AccountsStore

    @StateObject private var accountStores = UsageStoresObserver()

    var body: some View {
        // Three accounts and Codex next to the app's name do not always fit
        // a narrow window: the badges shed the names, then the plans.
        ViewThatFits(in: .horizontal) {
            badges(.full)
            badges(.plan)
            badges(.dot)
        }
        .onAppear { accountStores.track(accountsStore.runningExtraStores) }
        .onChange(of: settingsStore.claudeAccounts) { _, _ in
            accountStores.track(accountsStore.runningExtraStores)
        }
    }

    private func badges(_ detail: DashboardPlanBadge.Detail) -> some View {
        HStack(spacing: 5) {
            ForEach(columns) { column in
                switch column {
                case .claude(let account):
                    if let summary = settingsStore.claudeAccount(account),
                       let plan = store(for: account)?.planType, plan != .unknown {
                        DashboardPlanBadge(provider: .claude, plan: plan.displayLabel, tint: DS.Palette.planBadge,
                                           account: summary, detail: detail)
                    }
                case .provider(let id):
                    if let plan = providerPlans[id] {
                        DashboardPlanBadge(provider: id, plan: plan, tint: DS.Palette.planBadge)
                    }
                }
            }
        }
        .fixedSize()
    }

    /// Claude mode hands the page the focused account's store already.
    private func store(for account: AccountID) -> UsageStore? {
        settingsStore.activeProviderMode == .claude ? usageStore : accountsStore.usageStore(for: account)
    }
}

/// The hero back's "PACING", with the section's name in front, as the hero's
/// front says it, unless a header above the section names it already.
private struct HeroPacingTitle: View {
    let name: String
    /// The week's back says so: on the session's, "pacing" alone has always
    /// meant the 5-hour window.
    let window: MonitoringView.ClaudeHeroWindow
    @Environment(\.dashboardColumnHeaded) private var columnHeaded

    var body: some View {
        let pacing = (window == .weekly
            ? String(localized: "pacing.weekly.label")
            : String(localized: "pacing.label")).uppercased()
        Text(columnHeaded ? pacing : name.uppercased() + " · " + pacing)
    }
}

/// "Updated 1 min ago" in the dashboard header: the popover's line, kept
/// current every 30 seconds.
private struct DashboardUpdatedLabel: View {
    let date: Date?
    @State private var relative = ""
    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        Text(String(format: String(localized: "menubar.updated"),
                    relative.isEmpty ? String(localized: "menubar.updated.never") : relative))
            .font(DS.Typography.label)
            .foregroundStyle(DS.Palette.textTertiary)
            .lineLimit(1)
            .onAppear { refresh() }
            .onReceive(timer) { _ in refresh() }
            .onChange(of: date) { _, _ in refresh() }
    }

    private func refresh() {
        relative = date?.formatted(.relative(presentation: .named)) ?? ""
    }
}

/// Whether the All page is wide enough for two sections side by side, as
/// the page's own width says. Optional so that the views around it, which
/// carry the default, can never stand in for that measure.
private struct TwoAbreastFitKey: PreferenceKey {
    static let defaultValue: Bool? = nil
    static func reduce(value: inout Bool?, nextValue: () -> Bool?) { value = value ?? nextValue() }
}

/// Lets the page follow every provider's store: `ProvidersStore` publishes
/// the set of stores and never relays their changes, and the page reads
/// several of them at once (windows, plans, when each was updated). The
/// `ProviderUsageStore` counterpart of `UsageStoresObserver`.
@MainActor
private final class ProviderStoresFollower: ObservableObject {
    private var tracked: [ObjectIdentifier] = []
    private var subscriptions: [AnyCancellable] = []

    /// Follows exactly these stores from now on; the same stores again
    /// change nothing.
    func track(_ stores: [ProviderUsageStore]) {
        let ids = stores.map(ObjectIdentifier.init)
        guard ids != tracked else { return }
        tracked = ids
        subscriptions = stores.map { store in
            store.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        }
    }
}
