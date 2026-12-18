import SwiftUI
import Charts

/// History space -> tokens-over-time browser sourced from local Claude Code and Codex sessions.
/// Mirrors the Monitoring layout (header + cards) but pivots around a stacked
/// bar chart by model with model-family filter chips. Performance-sensitive:
/// the underlying service caches per-file aggregates so repeat opens stay fast.
struct HistoryView: View {
    /// Owned by `MainAppView` so the buckets survive navigation away
    /// and re-entries hit warm data.
    @ObservedObject var store: HistoryStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var accountsStore: AccountsStore
    @StateObject private var sources = HistorySourcesModel()
    /// Suggestions waved away on this page, one path per line. The sheet
    /// still offers them.
    @AppStorage("historyFolderSuggestionsDismissed") private var dismissedSuggestions = ""
    @AppStorage("historyFewSessionsNudgeDismissed") private var fewSessionsNudgeDismissed = false
    @State private var hoveredBucket: HistoryBucket?
    @State private var chartReveal: Double = 1.0
    @State private var topProjectHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Single source of truth for the page-level progress bar. Mirrors the
    /// roles of the two old in-place spinners (sessions badge + chart card
    /// overlay) so the user sees ONE clear indicator across cold loads,
    /// range changes, filter changes, and bucket reveals.
    private var isLoaderActive: Bool {
        store.isLoading || chartReveal < 1
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                heroCard
                toolbar
                if let nudge = sourcesNudge {
                    HistorySourcesNudgeBanner(
                        nudge: nudge,
                        onAdd: addSuggestion,
                        onManage: openHistoryFolders,
                        onDismiss: { dismiss(nudge) }
                    )
                    .transition(.opacity)
                }
                chartCard
                footerChips
            }
            .padding(DS.Spacing.md)
        }
        .overlay(alignment: .top) {
            if isLoaderActive {
                LoadingProgressBar(reduceMotion: reduceMotion, tint: DS.Palette.accentHistory)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(DS.Motion.easeInOut, value: isLoaderActive)
        .onAppear {
            store.providerMode = settingsStore.activeProviderMode
            syncAccountFilter(modeChanged: false)
            // Refresh on every entry to the tab, not just the first. The
            // store is hoisted in `MainAppView`, so it survives navigation
            // and would otherwise keep showing the last load until the user
            // changed the range. Previously loaded buckets stay visible while
            // the reload runs, so there's no flash of empty state.
            store.reload()
        }
        .onReceive(accountsStore.$records) { records in
            // On appear, and whenever a History folder or an account comes
            // or goes: a folder just added stops being suggested.
            sources.scan(records: records)
        }
        .onDisappear { sources.stop() }
        .sheet(isPresented: $sources.showsSheet) {
            HistoryFoldersSheet(
                accountID: sources.sheetAccount,
                isPresented: $sources.showsSheet,
                choosesAccount: sources.sheetChoosesAccount
            )
        }
        .animation(DS.Motion.easeInOut, value: sourcesNudge)
        .onChange(of: settingsStore.activeProviderMode) { _, mode in
            store.providerMode = mode
            syncAccountFilter(modeChanged: true)
            triggerChartReveal()
        }
        .onChange(of: settingsStore.focusedClaudeAccount) { _, _ in
            syncAccountFilter(modeChanged: false)
        }
        .onChange(of: accounts.map(\.id)) { _, _ in
            // An account added or removed changes what "all accounts" adds
            // up, and a removed one cannot stay selected.
            let before = store.accountFilter
            syncAccountFilter(modeChanged: false)
            if store.accountFilter == before { store.reload() }
        }
        .onChange(of: store.accountFilter) { _, _ in
            triggerChartReveal()
        }
        .onChange(of: store.filter) { _, _ in
            triggerChartReveal()
        }
        .onChange(of: store.buckets.count) { _, _ in
            triggerChartReveal()
        }
        .onChange(of: store.statsTab) { _, _ in
            // No reveal replay here: the tab crossfade carries the entrance,
            // and replaying `chartReveal` would flash the page loading bar
            // (isLoaderActive) for 0.6s on a switch where nothing loads.
            clearHover()
        }
    }

    /// Drives the per-bar staggered fade-in. Resets `chartReveal` to 0 then
    /// ramps it back to 1 with an easeOut curve. `barOpacity` then samples
    /// progress relative to its own index so bars appear left-to-right.
    /// Reduce-motion users get a single global crossfade with no stagger.
    private func triggerChartReveal() {
        if reduceMotion {
            chartReveal = 0
            withAnimation(.easeInOut(duration: 0.25)) {
                chartReveal = 1
            }
            return
        }
        chartReveal = 0
        withAnimation(.easeOut(duration: 0.6)) {
            chartReveal = 1
        }
    }

    /// Computes the opacity of bar at `index` out of `count`. The animation
    /// budget is split so each bar gets a 50% window to fade in, sliced
    /// progressively along the timeline. Result: leftmost bar starts at
    /// progress 0 and finishes at 0.5, rightmost finishes at 1.0.
    private func barOpacity(at index: Int, of count: Int) -> Double {
        guard count > 1 else { return chartReveal }
        let stagger = Double(index) / Double(count - 1) * 0.5
        return min(max((chartReveal - stagger) * 2.0, 0), 1)
    }

    // MARK: - Hero card

    private var heroCard: some View {
        let total = store.summary.totalActive
        let cached = store.summary.totalCached
        let cacheHit = store.summary.cacheHitRate
        let delta = store.summary.deltaPercent

        return HStack(alignment: .center, spacing: DS.Spacing.lg) {
            VStack(alignment: .leading, spacing: 4) {
                Text(TokenFormatter.compact(total))
                    .font(.system(size: 36, weight: .heavy, design: .rounded))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .monospacedDigit()
                Text(String(localized: "history.hero.label"))
                    .font(DS.Typography.micro)
                    .tracking(0.8)
                    .foregroundStyle(DS.Palette.textTertiary)
            }

            VStack(alignment: .leading, spacing: 6) {
                // The total is the big number on the left: no second copy
                // of it here.
                breakdownLine(label: "history.hero.cached", value: cached)
                breakdownLine(label: "history.hero.cacheHit", percent: cacheHit)
                breakdownLine(label: "history.hero.perSession", value: store.summary.averagePerSession)
            }
            .font(DS.Typography.label)

            if let delta {
                deltaBadge(delta, previous: store.summary.previousPeriodActive)
            }

            Spacer(minLength: DS.Spacing.sm)

            sessionsBadge
        }
        .padding(DS.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsGlass(radius: DS.Radius.card)
    }

    /// Right-anchored badge inside the hero card carrying the sessions
    /// count. The page-level `LoadingProgressBar` covers the loading
    /// signal for the whole view.
    private var sessionsBadge: some View {
        HStack(spacing: 10) {
            Image(systemName: "circle.dashed")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DS.Palette.accentHistory)
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text("\(store.summary.sessionsCount)")
                    .font(.system(size: 18, weight: .heavy, design: .rounded))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(String(localized: "history.sessions.label"))
                    .font(DS.Typography.micro)
                    .tracking(0.8)
                    .foregroundStyle(DS.Palette.textTertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(DS.Palette.accentHistory.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(DS.Palette.accentHistory.opacity(0.30), lineWidth: 0.8)
                )
        )
        .animation(DS.Motion.easeInOut, value: store.summary.sessionsCount)
    }

    private func deltaBadge(_ percent: Double, previous: Int) -> some View {
        let positive = percent >= 0
        let symbol = positive ? "arrow.up.right" : "arrow.down.right"
        // Neutral either way: more tokens is neither good nor bad in itself,
        // and green or orange here read as a verdict.
        let color = DS.Palette.textSecondary
        let sign = positive ? "+" : ""
        return HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
            Text(String(format: "%@%.0f%%", sign, percent))
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
            Text(String(format: String(localized: "history.hero.deltaSuffix"), TokenFormatter.compact(previous)))
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .opacity(0.65)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(color.opacity(0.16))
                .overlay(Capsule().stroke(color.opacity(0.4), lineWidth: 0.6))
        )
    }

    private func breakdownLine(label: String.LocalizationValue, value: Int) -> some View {
        HStack(spacing: 6) {
            Text(TokenFormatter.compact(value))
                .foregroundStyle(DS.Palette.textPrimary)
                .fontWeight(.semibold)
                .monospacedDigit()
            Text(String(localized: label))
                .foregroundStyle(DS.Palette.textTertiary)
        }
    }

    private func breakdownLine(label: String.LocalizationValue, percent: Double) -> some View {
        HStack(spacing: 6) {
            Text(formatPercent(percent * 100))
                .foregroundStyle(DS.Palette.textPrimary)
                .fontWeight(.semibold)
                .monospacedDigit()
            Text(String(localized: label))
                .foregroundStyle(DS.Palette.textTertiary)
        }
    }

    /// Avoid the "100%" rounding artefact when the actual rate is e.g. 99.6%.
    /// We show one decimal whenever the value is in the 99-100 range; below 99
    /// the integer reading is honest enough.
    private func formatPercent(_ value: Double) -> String {
        if value >= 99 && value < 100 {
            return String(format: "%.1f%%", value)
        }
        return String(format: "%.0f%%", value)
    }

    // MARK: - Toolbar (range + filter chips)

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            // The account comes from the window bar's mode switcher: a
            // second account picker here used to say the same thing.
            HStack(spacing: DS.Spacing.sm) {
                rangePicker
                Spacer(minLength: DS.Spacing.sm)
                if showsClaude {
                    HistorySourcesButton(
                        extraFolders: HistorySources.extraFolderCount(
                            records: accountsStore.records,
                            accountFilter: store.accountFilter,
                            home: ClaudeConfigDirResolver.realHome()
                        ),
                        hasSuggestion: !sources.suggestions.isEmpty,
                        action: openHistoryFolders
                    )
                }
            }
            filterChips
        }
    }

    // MARK: - Sources (History folders)

    /// Claude is on screen: All, or Claude mode. Another provider's mode has
    /// no Claude folder to add.
    private var showsClaude: Bool {
        let provider = settingsStore.activeProviderMode.provider
        return provider == nil || provider == .claude
    }

    private var sourcesNudge: HistorySources.Nudge? {
        HistorySources.nudge(
            showsClaude: showsClaude,
            hasLoaded: store.hasLoadedOnce && !store.isLoading,
            sessions: store.summary.sessionsCount,
            range: store.range,
            suggestions: sources.suggestions,
            dismissed: HistorySources.dismissedPaths(from: dismissedSuggestions),
            fewSessionsDismissed: fewSessionsNudgeDismissed
        )
    }

    private var sheetTarget: (account: AccountID, picks: Bool) {
        HistorySources.sheetTarget(accountFilter: store.accountFilter, accounts: accounts.map(\.id))
    }

    private func openHistoryFolders() {
        sources.presentSheet(for: sheetTarget)
    }

    /// One click when the page reads one account; the sheet, to pick the
    /// account, when it adds several up. The add reaches `MainAppView`,
    /// which reloads History.
    private func addSuggestion(_ suggestion: HistoryFolderSuggestion) {
        let target = sheetTarget
        guard !target.picks else { return sources.presentSheet(for: target) }
        if case .some(.added) = accountsStore.addHistoryFolder(suggestion.path, for: target.account) { return }
        sources.presentSheet(for: target)
    }

    private func dismiss(_ nudge: HistorySources.Nudge) {
        switch nudge {
        case .suggestion(let suggestion):
            dismissedSuggestions = HistorySources.dismissing(suggestion.path, in: dismissedSuggestions)
        case .fewSessions:
            fewSessionsNudgeDismissed = true
        }
    }

    // MARK: - Claude accounts

    /// Every tracked Claude account, paused ones included: their transcripts
    /// are on disk whether or not their usage is being polled.
    private var accounts: [ClaudeAccountSummary] { settingsStore.claudeAccounts }

    /// Points History at the right Claude folders: the account Claude mode
    /// shows, and every account in All and in another provider's mode (whose
    /// Claude half is gated off anyway). The window bar's mode is the only picker.
    private func syncAccountFilter(modeChanged: Bool) {
        let target: AccountID?
        switch settingsStore.activeProviderMode {
        case .claude:
            target = accounts.count >= 2 ? settingsStore.focusedClaudeAccount : nil
        // All reads every account; any other provider's mode has no Claude
        // half to narrow.
        default:
            target = nil
        }
        if store.accountFilter != target { store.accountFilter = target }
    }

    private var rangePicker: some View {
        HStack(spacing: 2) {
            ForEach(HistoryRange.allCases, id: \.rawValue) { r in
                Button {
                    store.range = r
                } label: {
                    Text(String(localized: String.LocalizationValue(r.labelKey)))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(r == store.range ? DS.Palette.textPrimary : DS.Palette.textTertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(rangeBackground(active: r == store.range))
                        // Without an explicit `.contentShape`, the plain
                        // button only hit-tests where pixels are actually
                        // drawn (the text). The padding becomes a dead
                        // zone, so clicks just below the glyph silently
                        // fail. Forcing a rectangular hit shape extends
                        // the click target to the whole padded surface.
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(DS.Palette.glassFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(DS.Palette.glassBorderLo, lineWidth: 1)
                )
        )
    }

    /// Background for each range pill. Always returns a concrete shape
    /// (transparent fill when inactive) so the button has a hit-testable
    /// surface across the full padded rectangle.
    private func rangeBackground(active: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(active ? DS.Palette.glassFillHi : Color.clear)
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(active ? DS.Palette.glassBorder : .clear, lineWidth: 1)
            )
    }

    private var filterChips: some View {
        HistoryFilterLayout() {
            filterChip(filter: .all,
                       label: String(localized: "history.filter.all"),
                       total: store.buckets.reduce(0) { $0 + $1.totalActive },
                       color: DS.Palette.accentHistory,
                       isPresent: true)
            // A family with nothing in the range is left out rather than
            // drawn as a dimmed "0" next to the others.
            ForEach(store.availableFamilies.filter { store.activeFamilies.contains($0) || store.filter == .family($0) }, id: \.self) { family in
                filterChip(
                    filter: .family(family),
                    label: family.displayName,
                    total: store.familyTotals[family] ?? 0,
                    color: legendColor(for: family),
                    isPresent: store.activeFamilies.contains(family)
                )
            }
        }
    }

    private func filterChip(
        filter: HistoryFilter,
        label: String,
        total: Int,
        color: Color,
        isPresent: Bool
    ) -> some View {
        let isActive = store.filter == filter
        return Button {
            guard isPresent else { return }
            store.setFilter(filter)
        } label: {
            HStack(spacing: 6) {
                if filter.isAll == false {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color)
                        .frame(width: 7, height: 7)
                }
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                Text(TokenFormatter.compact(total))
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isPresent ? DS.Palette.textPrimary : DS.Palette.textTertiary.opacity(0.5))
            }
            .foregroundStyle(isActive ? DS.Palette.textPrimary : DS.Palette.textSecondary)
            .opacity(isPresent ? 1.0 : 0.4)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isActive ? DS.Palette.glassFillHi : DS.Palette.glassFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(isActive ? DS.Palette.glassBorder : DS.Palette.glassBorderLo, lineWidth: 1)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isPresent)
    }

    // MARK: - Stats card (tabbed)

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            statsTabBar
            ZStack {
                switch store.statsTab {
                case .tokens:
                    chart
                        .transition(tabTransition)
                case .projects:
                    projectsTab
                        .transition(tabTransition)
                case .sessions:
                    sessionsTab
                        .transition(tabTransition)
                case .cache:
                    cacheTab
                        .transition(tabTransition)
                }
            }
            .frame(height: 268)
            .frame(maxWidth: .infinity)
            .overlay {
                if let progress = store.parseProgress {
                    HistoryParseProgressBox(progress: progress)
                        .transition(.opacity)
                }
            }
            .animation(DS.Motion.easeInOut, value: store.parseProgress == nil)
        }
        .padding(DS.Spacing.md)
        .frame(maxWidth: .infinity)
        .dsGlass(radius: DS.Radius.card)
    }

    /// Crossfade + a slight rise for the incoming tab, plain fade out for the
    /// leaving one. Reduce-motion collapses to fade-only.
    private var tabTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 6)),
            removal: .opacity
        )
    }

    /// Same pill language as the range picker, one pill per stats tab.
    private var statsTabBar: some View {
        HStack(spacing: 2) {
            ForEach(HistoryStatsTab.allCases, id: \.rawValue) { tab in
                statsTabPill(tab)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(DS.Palette.glassFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(DS.Palette.glassBorderLo, lineWidth: 1)
                )
        )
    }

    private func statsTabPill(_ tab: HistoryStatsTab) -> some View {
        let active = tab == store.statsTab
        return Button {
            selectTab(tab)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.icon)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(active ? DS.Palette.accentHistory : DS.Palette.textTertiary)
                Text(String(localized: String.LocalizationValue(tab.labelKey)))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(active ? DS.Palette.textPrimary : DS.Palette.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(rangeBackground(active: active))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func selectTab(_ tab: HistoryStatsTab) {
        guard store.statsTab != tab else { return }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : DS.Motion.springLiquid) {
            store.statsTab = tab
        }
    }

    // MARK: - Chart (Tokens tab)

    @ViewBuilder
    private var chart: some View {
        if store.buckets.isEmpty && !store.isLoading {
            emptyState
        } else {
            chartContent
        }
    }

    private var chartContent: some View {
        let visibleKinds = store.sortedModelKinds.filter { kind in
            !filteredOut(kind) && store.totalsByKind[kind] != nil
        }
        let bucketsArray = store.filteredBuckets
        let count = bucketsArray.count
        let filteredTotal = bucketsArray.reduce(0) { $0 + $1.totalActive }
        let domain = ChartDomainCalculator.domain(range: store.range)

        return ZStack {
            Chart {
                ForEach(Array(bucketsArray.enumerated()), id: \.element.id) { index, bucket in
                    ForEach(visibleKinds, id: \.self) { kind in
                        if let value = bucket.tokensByModel[kind], value > 0 {
                            BarMark(
                                x: .value("date", bucket.date, unit: store.range.isHourly ? .hour : .day),
                                y: .value("tokens", value)
                            )
                            .foregroundStyle(by: .value("Model", kind.displayName))
                            .cornerRadius(3)
                            .opacity(barOpacity(at: index, of: count))
                        }
                    }
                }

                // Vertical guideline through the hovered bucket. Spans the
                // full chart so the alignment stays obvious from any bar
                // height. The tooltip itself is anchored elsewhere so it
                // can sit near the bar instead of pinned to the chart top.
                if let bucket = hoveredBucket {
                    RuleMark(x: .value("date", bucket.date, unit: store.range.isHourly ? .hour : .day))
                        .foregroundStyle(DS.Palette.textPrimary.opacity(0.18))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    // Invisible anchor for the tooltip. We blend the bar's
                    // own peak with a floor at 60% of the chart's max value
                    // so short bars don't drag the tooltip down to the
                    // baseline. Tall bars stay glued to their peak.
                    PointMark(
                        x: .value("date", bucket.date, unit: store.range.isHourly ? .hour : .day),
                        y: .value("tokens", tooltipAnchorY(for: bucket, in: bucketsArray))
                    )
                    .opacity(0)
                    .annotation(
                        position: .top,
                        spacing: 10,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) {
                        tooltipCard(for: bucket, visibleKinds: visibleKinds)
                    }
                }
            }
            .chartXScale(domain: domain.start...domain.end)
            .animation(DS.Motion.springLiquid, value: store.filter)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                handleChartHover(at: location, proxy: proxy, geo: geo, in: bucketsArray)
                            case .ended:
                                clearHover()
                            }
                        }
                }
            }

            if filteredTotal == 0 && store.parseProgress == nil {
                filterEmptyOverlay
            }
        }
        .chartForegroundStyleScale(domain: visibleKinds.map { $0.displayName },
                                   range: visibleKinds.map { gradient(for: $0) })
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisValueLabel {
                    if let intValue = value.as(Int.self) {
                        Text(TokenFormatter.compact(intValue))
                            .font(.system(size: 10))
                            .foregroundStyle(DS.Palette.textTertiary)
                            .monospacedDigit()
                    }
                }
                AxisGridLine()
                    .foregroundStyle(DS.Palette.glassBorderLo)
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 7)) { _ in
                AxisValueLabel(format: store.range.isHourly ? .dateTime.hour() : .dateTime.month(.abbreviated).day(),
                               centered: true)
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Palette.textTertiary)
            }
        }
        .chartLegend(.hidden)
        .onChange(of: store.filter) { _, _ in clearHover() }
        .onChange(of: store.range)  { _, _ in clearHover() }
    }

    // MARK: - Hover tooltip

    /// Picks the bucket whose interval contains the cursor's X position.
    /// `bucket.date` marks the start of the interval, so we match against
    /// `[bucket.date, bucket.date + bucketSeconds)` rather than nearest
    /// center. Falls back to the closest bucket if no interval matches
    /// (cursor outside any data range, e.g. between buckets due to gaps).
    private func handleChartHover(
        at location: CGPoint,
        proxy: ChartProxy,
        geo: GeometryProxy,
        in buckets: [HistoryBucket]
    ) {
        guard !buckets.isEmpty,
              let plotFrameAnchor = proxy.plotFrame else {
            clearHover()
            return
        }
        let plotRect = geo[plotFrameAnchor]
        let xInPlot = location.x - plotRect.origin.x
        guard xInPlot >= 0, xInPlot <= plotRect.size.width,
              let cursorDate: Date = proxy.value(atX: xInPlot) else {
            clearHover()
            return
        }
        let bucketSeconds = store.range.bucketSeconds
        let containing = buckets.first { bucket in
            let start = bucket.date
            let end = start.addingTimeInterval(bucketSeconds)
            return cursorDate >= start && cursorDate < end
        }
        let resolved = containing ?? buckets.min { lhs, rhs in
            abs(lhs.date.timeIntervalSince(cursorDate)) < abs(rhs.date.timeIntervalSince(cursorDate))
        }
        guard let resolved else { return }
        if hoveredBucket?.id != resolved.id {
            withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.18)) {
                hoveredBucket = resolved
            }
        }
    }

    /// Computes the Y anchor (in tokens) for the tooltip. Returns the bar's
    /// own peak when it's tall enough, otherwise lifts to 60% of the chart's
    /// max bar so short bars don't pull the tooltip to the baseline. Result:
    /// the tooltip sits in a comfortable upper-middle band regardless of which
    /// bar is hovered.
    private func tooltipAnchorY(for bucket: HistoryBucket, in buckets: [HistoryBucket]) -> Int {
        let max = buckets.map(\.totalActive).max() ?? 0
        let floor = Int(Double(max) * 0.6)
        return Swift.max(bucket.totalActive, floor)
    }

    private func clearHover() {
        guard hoveredBucket != nil else { return }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.18)) {
            hoveredBucket = nil
        }
    }

    /// Floating tooltip rendered above the hovered bar. Carries:
    /// - the bucket date (formatted for the active resolution),
    /// - the total active tokens of the bucket as the headline number,
    /// - per-model breakdown limited to the visibleKinds (so filters stay honest),
    /// - a footer line with sessions count when present.
    @ViewBuilder
    private func tooltipCard(for bucket: HistoryBucket, visibleKinds: [ModelKind]) -> some View {
        let kinds = visibleKinds.filter { (bucket.tokensByModel[$0] ?? 0) > 0 }
        let total = kinds.reduce(0) { $0 + (bucket.tokensByModel[$1] ?? 0) }

        VStack(alignment: .leading, spacing: 8) {
            Text(formatTooltipDate(bucket.date))
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(DS.Palette.textTertiary)
                .textCase(.uppercase)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(TokenFormatter.compact(total))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .monospacedDigit()
                Text("history.tooltip.tokens")
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Palette.textTertiary)
            }

            if !kinds.isEmpty {
                Rectangle()
                    .fill(DS.Palette.glassBorderLo)
                    .frame(height: 1)
                    .padding(.vertical, 1)

                VStack(alignment: .leading, spacing: 5) {
                    ForEach(kinds, id: \.self) { kind in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(gradient(for: kind))
                                .frame(width: 6, height: 6)
                                .shadow(color: gradient(for: kind).opacity(0.6), radius: 3)
                            Text(kind.displayName)
                                .font(.system(size: 11))
                                .foregroundStyle(DS.Palette.textSecondary)
                            Spacer(minLength: 16)
                            Text(TokenFormatter.compact(bucket.tokensByModel[kind] ?? 0))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(DS.Palette.textPrimary)
                                .monospacedDigit()
                        }
                    }
                }
            }

            if bucket.sessionsCount > 0 {
                HStack(spacing: 5) {
                    Image(systemName: "circle.dashed")
                        .font(.system(size: 9))
                        .foregroundStyle(DS.Palette.textTertiary)
                    Text(String(format: String(localized: "history.tooltip.sessions"), bucket.sessionsCount))
                        .font(.system(size: 10))
                        .foregroundStyle(DS.Palette.textTertiary)
                        .monospacedDigit()
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minWidth: 170, maxWidth: 240)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(DS.Palette.bgElevated)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(DS.Palette.glassBorder, lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.42), radius: 18, x: 0, y: 8)
        .shadow(color: .black.opacity(0.22), radius: 4, x: 0, y: 2)
        .transition(
            .asymmetric(
                insertion: .scale(scale: 0.96, anchor: .bottom).combined(with: .opacity),
                removal: .opacity
            )
        )
    }

    /// Tooltip date format -> "TUE, 14 APR" for daily, "14 APR · 14:00" for hourly.
    private func formatTooltipDate(_ date: Date) -> String {
        if store.range.isHourly {
            return date.formatted(.dateTime.day().month(.abbreviated).hour(.defaultDigits(amPM: .omitted)).minute())
        }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    /// Centered overlay shown when the active filter zeroes out every bucket
    /// in the range. Keeps the empty axes visible behind so the user
    /// understands the chart frame is intact.
    private var filterEmptyOverlay: some View {
        emptyOverlayBox(message: filterEmptyMessage)
    }

    /// Range-scoped empty overlay for the non-token tabs: the model filter
    /// does not apply to them, so always use the "nothing logged" wording.
    private var rangeEmptyOverlay: some View {
        let rangeLabel = String(localized: String.LocalizationValue(store.range.labelKey))
        return emptyOverlayBox(message: String(format: String(localized: "history.empty.filter.all"), rangeLabel))
    }

    private func emptyOverlayBox(message: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "tray")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(DS.Palette.textTertiary.opacity(0.5))
            Text(message)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(DS.Palette.textTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 240)
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 22)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(DS.Palette.glassFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(DS.Palette.glassBorderLo, lineWidth: 1)
                )
        )
    }

    private var filterEmptyMessage: String {
        let rangeLabel = String(localized: String.LocalizationValue(store.range.labelKey))
        switch store.filter {
        case .all:
            return String(format: String(localized: "history.empty.filter.all"), rangeLabel)
        case .family(let family):
            return String(format: String(localized: "history.empty.filter.model"), family.displayName, rangeLabel)
        }
    }

    /// The provider whose mode is on screen when its tool keeps no
    /// transcripts History can read: its page can only ever be empty, and
    /// says why rather than inviting the user to go and use it.
    private var providerWithoutHistory: ProviderID? {
        guard let provider = settingsStore.activeProviderMode.provider, provider != .claude,
              let descriptor = ProviderRegistry.descriptor(for: provider),
              !descriptor.supports(.history) else { return nil }
        return provider
    }

    private var emptyState: some View {
        let unsupported = providerWithoutHistory
        return VStack(spacing: DS.Spacing.sm) {
            Image(systemName: "tray")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(DS.Palette.textTertiary.opacity(0.5))
            Text(unsupported.map {
                String(format: String(localized: "history.empty.unsupported.title"), $0.displayName)
            } ?? String(localized: "history.empty.title"))
                .font(DS.Typography.body)
                .foregroundStyle(DS.Palette.textSecondary)
            Text(unsupported.map {
                String(format: String(localized: "history.empty.unsupported.subtitle"), $0.displayName)
            } ?? String(localized: "history.empty.subtitle"))
                .font(DS.Typography.label)
                .foregroundStyle(DS.Palette.textTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            // No sessions here does not have to be the end: Claude Code may
            // run on another machine whose transcripts are synced here.
            if unsupported == nil && showsClaude {
                HistoryEmptySourcesPrompt(
                    suggestion: sources.suggestions.first,
                    onAdd: addSuggestion,
                    onManage: openHistoryFolders
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Projects tab (#248)

    @ViewBuilder
    private var projectsTab: some View {
        if store.buckets.isEmpty && !store.isLoading {
            emptyState
        } else if store.projectTotals.isEmpty {
            rangeEmptyOverlay
        } else {
            // `.id(range)` remounts the list when the window changes so the
            // deploy choreography replays on fresh data.
            ProjectsStatsList(projects: store.projectTotals, reduceMotion: reduceMotion)
                .id(store.range)
        }
    }

    // MARK: - Sessions tab

    @ViewBuilder
    private var sessionsTab: some View {
        if store.buckets.isEmpty && !store.isLoading {
            emptyState
        } else {
            sessionsChart
        }
    }

    private var sessionsChart: some View {
        let buckets = store.buckets
        let count = buckets.count
        let domain = ChartDomainCalculator.domain(range: store.range)
        let unit: Calendar.Component = store.range.isHourly ? .hour : .day
        let hasAny = buckets.contains { $0.sessionsCount > 0 }

        return ZStack {
            Chart {
                ForEach(Array(buckets.enumerated()), id: \.element.id) { index, bucket in
                    if bucket.sessionsCount > 0 {
                        BarMark(
                            x: .value("date", bucket.date, unit: unit),
                            y: .value("sessions", bucket.sessionsCount)
                        )
                        .foregroundStyle(DS.Palette.accentHistory.gradient)
                        .cornerRadius(3)
                        .opacity(barOpacity(at: index, of: count))
                    }
                }

                if let bucket = hoveredBucket {
                    RuleMark(x: .value("date", bucket.date, unit: unit))
                        .foregroundStyle(DS.Palette.textPrimary.opacity(0.18))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    PointMark(
                        x: .value("date", bucket.date, unit: unit),
                        y: .value("sessions", sessionsTooltipAnchorY(for: bucket, in: buckets))
                    )
                    .opacity(0)
                    .annotation(
                        position: .top,
                        spacing: 10,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) {
                        sessionsTooltipCard(for: bucket)
                    }
                }
            }
            .chartXScale(domain: domain.start...domain.end)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                handleChartHover(at: location, proxy: proxy, geo: geo, in: buckets)
                            case .ended:
                                clearHover()
                            }
                        }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisValueLabel {
                        if let intValue = value.as(Int.self) {
                            Text("\(intValue)")
                                .font(.system(size: 9))
                                .foregroundStyle(DS.Palette.textTertiary.opacity(0.5))
                                .monospacedDigit()
                        }
                    }
                    AxisGridLine()
                        .foregroundStyle(DS.Palette.glassBorderLo)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 7)) { _ in
                    AxisValueLabel(format: store.range.isHourly ? .dateTime.hour() : .dateTime.month(.abbreviated).day(),
                                   centered: true)
                        .font(.system(size: 9))
                        .foregroundStyle(DS.Palette.textTertiary.opacity(0.5))
                }
            }

            if !hasAny {
                rangeEmptyOverlay
            }
        }
    }

    /// Same anchoring idea as the tokens tooltip: peak of the hovered bar,
    /// lifted to 60% of the tallest bar so short bars keep the tooltip high.
    private func sessionsTooltipAnchorY(for bucket: HistoryBucket, in buckets: [HistoryBucket]) -> Int {
        let max = buckets.map(\.sessionsCount).max() ?? 0
        let floor = Int(Double(max) * 0.6)
        return Swift.max(bucket.sessionsCount, floor)
    }

    private func sessionsTooltipCard(for bucket: HistoryBucket) -> some View {
        tooltipShell {
            Text(formatTooltipDate(bucket.date))
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(DS.Palette.textTertiary)
                .textCase(.uppercase)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(bucket.sessionsCount)")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .monospacedDigit()
                Text(String(localized: bucket.sessionsCount == 1
                    ? "history.sessions.label.singular"
                    : "history.sessions.label"))
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Palette.textTertiary)
            }

            Rectangle()
                .fill(DS.Palette.glassBorderLo)
                .frame(height: 1)
                .padding(.vertical, 1)

            VStack(alignment: .leading, spacing: 5) {
                tooltipStatLine(
                    value: TokenFormatter.compact(bucket.totalActive),
                    label: String(localized: "history.tooltip.tokens")
                )
                tooltipStatLine(
                    value: TokenFormatter.compact(bucket.sessionsCount == 0 ? 0 : bucket.totalActive / bucket.sessionsCount),
                    label: String(localized: "history.tooltip.avgPerSession")
                )
            }
        }
    }

    // MARK: - Cache tab

    @ViewBuilder
    private var cacheTab: some View {
        if store.buckets.isEmpty && !store.isLoading {
            emptyState
        } else {
            cacheChart
        }
    }

    private var cacheChart: some View {
        // Buckets with zero traffic have no meaningful hit rate; dropping
        // them keeps the curve from crashing to 0% on quiet days.
        let buckets = store.buckets.filter { $0.totalIncludingCache > 0 }
        let domain = ChartDomainCalculator.domain(range: store.range)
        let unit: Calendar.Component = store.range.isHourly ? .hour : .day

        return ZStack {
            Chart {
                ForEach(buckets) { bucket in
                    AreaMark(
                        x: .value("date", bucket.date, unit: unit),
                        y: .value("hit", bucket.cacheHitRate * 100)
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [DS.Palette.accentHistory.opacity(0.25), DS.Palette.accentHistory.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value("date", bucket.date, unit: unit),
                        y: .value("hit", bucket.cacheHitRate * 100)
                    )
                    .foregroundStyle(DS.Palette.accentHistory)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                    .interpolationMethod(.monotone)
                    .symbol(.circle)
                    .symbolSize(18)
                }

                if let bucket = hoveredBucket, bucket.totalIncludingCache > 0 {
                    RuleMark(x: .value("date", bucket.date, unit: unit))
                        .foregroundStyle(DS.Palette.textPrimary.opacity(0.18))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    PointMark(
                        x: .value("date", bucket.date, unit: unit),
                        y: .value("hit", bucket.cacheHitRate * 100)
                    )
                    .symbolSize(50)
                    .foregroundStyle(DS.Palette.accentHistory)
                    .annotation(
                        position: .top,
                        spacing: 10,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) {
                        cacheTooltipCard(for: bucket)
                    }
                }
            }
            .chartXScale(domain: domain.start...domain.end)
            .chartYScale(domain: 0...100)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                handleChartHover(at: location, proxy: proxy, geo: geo, in: buckets)
                            case .ended:
                                clearHover()
                            }
                        }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 50, 100]) { value in
                    AxisValueLabel {
                        if let intValue = value.as(Int.self) {
                            Text("\(intValue)%")
                                .font(.system(size: 9))
                                .foregroundStyle(DS.Palette.textTertiary.opacity(0.5))
                                .monospacedDigit()
                        }
                    }
                    AxisGridLine()
                        .foregroundStyle(DS.Palette.glassBorderLo)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 7)) { _ in
                    AxisValueLabel(format: store.range.isHourly ? .dateTime.hour() : .dateTime.month(.abbreviated).day(),
                                   centered: true)
                        .font(.system(size: 9))
                        .foregroundStyle(DS.Palette.textTertiary.opacity(0.5))
                }
            }
            .opacity(chartReveal)

            if buckets.isEmpty {
                rangeEmptyOverlay
            }
        }
    }

    private func cacheTooltipCard(for bucket: HistoryBucket) -> some View {
        tooltipShell {
            Text(formatTooltipDate(bucket.date))
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(DS.Palette.textTertiary)
                .textCase(.uppercase)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(formatPercent(bucket.cacheHitRate * 100))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .monospacedDigit()
                Text(String(localized: "history.hero.cacheHit"))
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Palette.textTertiary)
            }

            Rectangle()
                .fill(DS.Palette.glassBorderLo)
                .frame(height: 1)
                .padding(.vertical, 1)

            VStack(alignment: .leading, spacing: 5) {
                tooltipStatLine(
                    value: TokenFormatter.compact(bucket.cachedTokens),
                    label: String(localized: "history.hero.cached")
                )
                tooltipStatLine(
                    value: TokenFormatter.compact(bucket.totalActive),
                    label: String(localized: "history.hero.active")
                )
            }
        }
    }

    // MARK: - Shared tooltip chrome

    private func tooltipShell<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minWidth: 150, maxWidth: 240)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(DS.Palette.bgElevated)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(DS.Palette.glassBorder, lineWidth: 1)
                    )
            )
            .shadow(color: .black.opacity(0.42), radius: 18, x: 0, y: 8)
            .shadow(color: .black.opacity(0.22), radius: 4, x: 0, y: 2)
            .transition(
                .asymmetric(
                    insertion: .scale(scale: 0.96, anchor: .bottom).combined(with: .opacity),
                    removal: .opacity
                )
            )
    }

    private func tooltipStatLine(value: String, label: String) -> some View {
        HStack(spacing: 6) {
            Text(value)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(DS.Palette.textPrimary)
                .monospacedDigit()
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textSecondary)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Footer chips

    private var footerChips: some View {
        HStack(spacing: 8) {
            chipCard(
                label: store.range.isHourly ? "history.chip.avgPerHour" : "history.chip.avgPerDay",
                value: TokenFormatter.compact(store.summary.averagePerPeriod),
                sub: averagePeriodSub
            )
            chipCard(
                label: "history.chip.heaviest",
                value: heaviestLabel,
                sub: heaviestSub
            )
            topProjectChip
            chipCard(
                label: "history.chip.topModel",
                value: topModelLabel,
                sub: topModelSub
            )
            chipCard(
                label: "history.chip.inputOutput",
                value: inputOutputValue,
                sub: String(format: String(localized: "history.chip.inputOutput.sub"),
                            TokenFormatter.compact(store.summary.inputTokens),
                            TokenFormatter.compact(store.summary.outputTokens)),
                shortSub: TokenFormatter.compact(store.summary.inputTokens) + " · "
                    + TokenFormatter.compact(store.summary.outputTokens)
            )
        }
    }

    /// "over 7 days": how many days (hours on 24h) the average divides by.
    private var averagePeriodSub: String {
        let count = store.summary.periodCount
        let format: String
        switch (store.range.isHourly, count == 1) {
        case (true, true): format = String(localized: "history.chip.avgPerHour.sub.one")
        case (true, false): format = String(localized: "history.chip.avgPerHour.sub")
        case (false, true): format = String(localized: "history.chip.avgPerDay.sub.one")
        case (false, false): format = String(localized: "history.chip.avgPerDay.sub")
        }
        return String(format: format, count)
    }

    /// "71% / 29%": input then output, as shares of the active tokens.
    private var inputOutputValue: String {
        guard let share = store.summary.inputShare else { return String(localized: "history.empty.dash") }
        let input = Int((share * 100).rounded())
        return String(format: String(localized: "history.chip.inputOutput.value"), input, 100 - input)
    }

    private func chipSub(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(DS.Palette.textTertiary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    /// `shortSub` replaces `sub` when the chip is too narrow for it, before
    /// anything would be cut.
    private func chipCard(label: String.LocalizationValue, value: String, sub: String, shortSub: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            // One line, so the chips of a row stay level in a narrow window.
            Text(String(localized: label))
                .font(DS.Typography.micro)
                .tracking(0.8)
                .foregroundStyle(DS.Palette.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(value)
                .font(.system(size: 14, weight: .heavy, design: .rounded))
                .foregroundStyle(DS.Palette.textPrimary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            ViewThatFits(in: .horizontal) {
                chipSub(sub)
                if let shortSub { chipSub(shortSub) }
            }
        }
        .padding(DS.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsGlass(radius: DS.Radius.card)
    }

    /// The "Top project" chip doubles as a shortcut to the Projects stats tab
    /// (#248). Same visual language as its `chipCard` siblings, plus a hover
    /// affordance and an active border while the Projects tab is showing.
    private var topProjectChip: some View {
        let isActive = store.statsTab == .projects
        return Button {
            selectTab(.projects)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(String(localized: "history.chip.topProject"))
                        .font(DS.Typography.micro)
                        .tracking(0.8)
                        .foregroundStyle(DS.Palette.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 0)
                    Image(systemName: "list.bullet")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(DS.Palette.accentHistory)
                        .opacity(topProjectHovered || isActive ? 1 : 0.35)
                }
                Text(topProjectLabel)
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(topProjectSub)
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Palette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(DS.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.card)
                    .fill(DS.Palette.bgElevated.opacity(0.72))
                    .background(
                        .ultraThinMaterial,
                        in: RoundedRectangle(cornerRadius: DS.Radius.card)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card)
                    .stroke(
                        topProjectHovered || isActive
                            ? DS.Palette.accentHistory.opacity(0.45)
                            : DS.Palette.glassBorder,
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.projectTotals.isEmpty)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                topProjectHovered = hovering && !store.projectTotals.isEmpty
            }
        }
        .help(String(localized: "history.projects.help"))
    }

    // MARK: - Computed presentation helpers

    private func filteredOut(_ kind: ModelKind) -> Bool {
        switch store.filter {
        case .all: return false
        case .family(let family): return kind.family != family
        }
    }

    private var heaviestLabel: String {
        guard let bucket = store.summary.heaviestBucket else {
            return String(localized: "history.empty.dash")
        }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(store.range.isHourly ? "MMMd, h a" : "MMMd")
        return formatter.string(from: bucket.date)
    }

    private var heaviestSub: String {
        guard let bucket = store.summary.heaviestBucket else { return String(localized: "history.empty.dash") }
        return String(format: String(localized: "history.chip.heaviest.sub"), TokenFormatter.compact(bucket.totalActive))
    }

    private var topProjectLabel: String {
        guard let project = store.summary.topProject else {
            return String(localized: "history.empty.dash")
        }
        return ProjectTotal.displayName(for: project.path)
    }

    private var topProjectSub: String {
        guard let project = store.summary.topProject else { return String(localized: "history.empty.dash") }
        return String(format: String(localized: "history.chip.topProject.sub"), TokenFormatter.compact(project.tokens))
    }

    private var topModelLabel: String {
        guard let model = store.summary.topModel else {
            return String(localized: "history.empty.dash")
        }
        return model.kind.displayName
    }

    private var topModelSub: String {
        guard let model = store.summary.topModel else { return String(localized: "history.empty.dash") }
        let total = store.summary.totalActive
        let pct = total == 0 ? 0 : Int(Double(model.tokens) / Double(total) * 100)
        return String(format: String(localized: "history.chip.topModel.sub"), pct)
    }

    // MARK: - Color helpers

    /// Refined model palette - lower saturation than the brand pacing scale,
    /// better readability for back-to-back stacked segments.
    private func gradient(for kind: ModelKind) -> Color {
        switch kind {
        case .fable:    return Color(hex: "#E86FC4")
        case .opus55:   return Color(hex: "#E5683F")
        case .opus5:    return Color(hex: "#EF8E52")
        case .opus48:   return Color(hex: "#F2B968")
        case .opus47:   return Color(hex: "#E8A24A")
        case .opus46:   return Color(hex: "#C2792B")
        case .sonnet55: return Color(hex: "#B9D65A")
        case .sonnet5:  return Color(hex: "#8CCF5F")
        case .sonnet:   return Color(hex: "#5BC489")
        case .haiku:    return Color(hex: "#4FB7B0")
        default:        return chipColor(for: kind.family)
        }
    }

    /// The chip is the chart's only key, so it wears the colour of the
    /// family's bars: the version that weighs most in the range.
    private func legendColor(for family: ModelFamily) -> Color {
        var totals: [ModelKind: Int] = [:]
        for bucket in store.buckets {
            for (kind, tokens) in bucket.tokensByModel where kind.family == family { totals[kind, default: 0] += tokens }
        }
        guard let top = totals.max(by: { $0.value < $1.value })?.key else { return chipColor(for: family) }
        return gradient(for: top)
    }

    private func chipColor(for family: ModelFamily) -> Color {
        switch family {
        case .fable:  return Color(hex: "#E86FC4")
        case .opus:   return Color(hex: "#E8A24A")
        case .sonnet: return Color(hex: "#5BC489")
        case .haiku:  return Color(hex: "#4FB7B0")
        default:
            guard family.provider != .claude else { return Color(hex: "#9B8BD9") }
            let palette = ["#6AAEF5", "#B695F5", "#55C8D9", "#E58FAD", "#80A8E8"]
            let hash = family.rawValue.utf8.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
            return Color(hex: palette[Int(hash % UInt64(palette.count))])
        }
    }
}

// MARK: - Projects stats list (#248)
//
// Full-card ranked project list, the Projects tab of the stats card. Each row
// carries a share bar scaled against the heaviest project (relative bars stay
// readable even when one project dominates) plus the absolute tokens and the
// percent of the range total. The bars deploy left-to-right with a short
// capped stagger when the tab (or the range) changes; reduce-motion renders
// everything at rest. All motion is transform/opacity only.

private struct ProjectsStatsList: View {
    let projects: [ProjectTotal]
    let reduceMotion: Bool

    @State private var revealed = false
    @State private var hoveredPath: String?

    var body: some View {
        // Computed once per body evaluation and passed down: as computed
        // properties these reductions would re-run for every row (O(n²)).
        let total = projects.reduce(0) { $0 + $1.tokens }
        let top = projects.first?.tokens ?? 0

        return VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            header(total: total)
            ScrollView(.vertical) {
                LazyVStack(spacing: 3) {
                    ForEach(Array(projects.enumerated()), id: \.element.id) { index, project in
                        row(project, rank: index + 1, total: total, top: top)
                    }
                }
                .padding(.trailing, 2)
            }
        }
        .onAppear { revealed = true }
    }

    private func header(total: Int) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(String(localized: "history.projects.caption"))
                .font(.system(size: 10))
                .foregroundStyle(DS.Palette.textTertiary)
            Spacer(minLength: DS.Spacing.sm)
            Text(String(format: String(localized: "history.projects.footer"),
                        projects.count, TokenFormatter.compact(total)))
                .font(.system(size: 10))
                .foregroundStyle(DS.Palette.textTertiary)
                .monospacedDigit()
        }
    }

    private func row(_ project: ProjectTotal, rank: Int, total: Int, top: Int) -> some View {
        let share = total == 0 ? 0 : Double(project.tokens) / Double(total)
        let barFraction = top == 0 ? 0 : CGFloat(project.tokens) / CGFloat(top)
        let isHovered = hoveredPath == project.path

        return HStack(alignment: .center, spacing: 12) {
            Text(String(format: "%02d", rank))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(rank == 1 ? DS.Palette.accentHistory : DS.Palette.textTertiary)
                .frame(width: 20, alignment: .trailing)

            VStack(alignment: .leading, spacing: 5) {
                Text(project.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                shareBar(fraction: barFraction, rank: rank)
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 2) {
                Text(TokenFormatter.compact(project.tokens))
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .monospacedDigit()
                Text(sharePercentLabel(share))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(DS.Palette.textTertiary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, DS.Spacing.xs)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .fill(isHovered ? DS.Palette.glassFillHi : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hoveredPath = hovering ? project.path : nil
            }
        }
        .help(project.paths.joined(separator: "\n"))
        .opacity(reduceMotion || revealed ? 1 : 0)
        .animation(rowAnimation(rank: rank), value: revealed)
    }

    /// Relative share bar. The fill has its final width from layout; the
    /// reveal animates `scaleEffect(x:)` from near-zero anchored leading, so
    /// the deploy is compositor-only (no per-frame layout pass).
    private func shareBar(fraction: CGFloat, rank: Int) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(DS.Palette.glassFill)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [DS.Palette.accentHistory, DS.Palette.accentHistory.opacity(0.55)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(geo.size.width * fraction, fraction > 0 ? 3 : 0))
                    .scaleEffect(x: revealed || reduceMotion ? 1 : 0.02, anchor: .leading)
                    .animation(rowAnimation(rank: rank), value: revealed)
            }
        }
        .frame(height: 4)
    }

    /// Spring deploy with a capped stagger: the last row starts at 0.15s and
    /// the 0.35s-response spring settles the tail right around the 500ms
    /// interaction budget. Reduce-motion users get static rows (opacity and
    /// bars render at rest), so no animation is returned for them.
    private func rowAnimation(rank: Int) -> Animation? {
        guard !reduceMotion else { return nil }
        let delay = min(Double(rank - 1) * 0.03, 0.15)
        return .spring(response: 0.35, dampingFraction: 0.85).delay(delay)
    }

    private func sharePercentLabel(_ share: Double) -> String {
        let percent = share * 100
        if percent > 0 && percent < 1 { return "<1%" }
        return String(format: "%.0f%%", percent)
    }
}

// MARK: - Loading Progress Bar
//
// Page-level indeterminate progress bar pinned to the top of the History
// view. Replaces the two in-place spinners (sessions badge + chart card
// overlay) with a single coherent signal. Implementation: a low-opacity
// base track + a translucent gradient band that translates left-to-right
// in a 1.4s loop. Transform-only animation (`.offset(x:)`), so it stays
// at 60fps with zero CPU pressure.
//
// Reduce-motion: the band is replaced by a static accent fill so the
// signal stays visible without any motion.

private struct LoadingProgressBar: View {
    let reduceMotion: Bool
    let tint: Color

    @State private var phase: CGFloat = 0

    private let cycle: Double = 1.4
    private let bandRatio: CGFloat = 0.35

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let bandWidth = width * bandRatio
            let travel = width + bandWidth

            ZStack(alignment: .leading) {
                // Base track - a hairline tinted bed under the moving
                // band so the user sees something even at the edges of
                // the cycle when the band is off-screen.
                Rectangle()
                    .fill(tint.opacity(reduceMotion ? 0.55 : 0.10))

                if !reduceMotion {
                    LinearGradient(
                        colors: [.clear, tint, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: bandWidth)
                    .offset(x: phase * travel - bandWidth)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 1, style: .continuous))
        }
        .frame(height: 2)
        .onAppear {
            guard !reduceMotion else { return }
            // Reset before kicking the loop so a recreated view with a
            // stale `phase = 1` still triggers the animation.
            phase = 0
            withAnimation(.linear(duration: cycle).repeatForever(autoreverses: false)) {
                phase = 1
            }
        }
    }
}
