import SwiftUI

// MARK: - Element cell dispatch
//
// One small view per element style, all sharing the same card language
// (radius 12, white 3% fill, hairline border) and the same color pipeline
// (`PopoverColors` -> `GaugeColorResolver`). The dispatcher below is the only
// place that knows which style maps to which cell.

struct PopoverElementCellView: View {
    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var providersStore: ProvidersStore

    let element: PopoverElement

    var body: some View {
        // `ProvidersStore` does not relay its stores' changes, so a cell of
        // a provider other than Claude observes its own provider's store.
        if let store = PopoverMetricResolver.providerStore(for: element, providers: providersStore) {
            PopoverProviderStoreView(store: store) { content }
        } else {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        switch element.style {
        case .gaugeRing:
            if let snapshot = PopoverMetricResolver.usageSnapshot(for: element, usage: usageStore, providers: providersStore) {
                GaugeRingCell(snapshot: snapshot, width: element.effectiveWidth, showReset: element.options.showReset)
            }
        case .chip:
            if let snapshot = PopoverMetricResolver.usageSnapshot(for: element, usage: usageStore, providers: providersStore) {
                ChipCell(snapshot: snapshot, width: element.effectiveWidth, showReset: element.options.showReset)
            }
        case .arc:
            if let snapshot = PopoverMetricResolver.usageSnapshot(for: element, usage: usageStore, providers: providersStore) {
                ArcCell(snapshot: snapshot, content: element.options.content)
            }
        case .bigText:
            if let snapshot = PopoverMetricResolver.usageSnapshot(for: element, usage: usageStore, providers: providersStore) {
                BigTextCell(snapshot: snapshot, width: element.effectiveWidth, content: element.options.content)
            }
        case .paceBar:
            if let pacing = PopoverMetricResolver.pacing(for: element, usage: usageStore, providers: providersStore) {
                PopoverPacingRow(
                    label: paceLabel,
                    pacing: pacing,
                    // The workweek schedule adjusts every weekly bucket (weekly +
                    // per-model Fable); only the intraday session is never adjusted.
                    showWorkweekBadge: PopoverMetricResolver.showsWorkweekBadge(for: element, providers: providersStore)
                )
            } else {
                // Idle: the bucket exists (the cell only renders for available
                // kinds) but has no active window yet -> muted "-" placeholder.
                PaceIdleRow(label: paceLabel, provider: element.provider)
            }
        case .paceTile:
            if let pacing = PopoverMetricResolver.pacing(for: element, usage: usageStore, providers: providersStore) {
                PaceTileCell(label: paceShortLabel, provider: element.provider, pacing: pacing)
            } else {
                PaceIdleCardCell(label: paceShortLabel, provider: element.provider, verticalPadding: 10)
            }
        case .paceText:
            if let pacing = PopoverMetricResolver.pacing(for: element, usage: usageStore, providers: providersStore) {
                PaceTextCell(label: paceShortLabel, provider: element.provider, pacing: pacing)
            } else {
                PaceIdleCardCell(label: paceShortLabel, provider: element.provider, verticalPadding: 8)
            }
        case .utilityRow:
            switch element.kind {
            case .watchers: PopoverWatchersToggle()
            case .timestamp: PopoverTimestamp()
            case .providerSwitch:
                // Wordless and centred: the popover is 300 points wide and the
                // marks say which provider on their own.
                HStack {
                    Spacer(minLength: 0)
                    ProviderModeSwitcher(size: .dots)
                    Spacer(minLength: 0)
                }
            default: EmptyView()
            }
        case .actionButton:
            switch element.kind {
            case .openButton: PopoverOpenButton()
            case .quitButton: PopoverQuitButtonCell(width: element.effectiveWidth)
            case .refreshButton: PopoverRefreshButtonCell()
            default: EmptyView()
            }
        case .badge:
            if element.kind == .planBadge {
                PlanBadgeCell()
            }
        }
    }

    /// The name of a generic element's window, read off the live window when
    /// the provider reports it.
    private var genericWindowName: PopoverWindowNames.Name? {
        guard element.kind.isGeneric, let ref = element.metricRef else { return nil }
        return PopoverWindowNames.name(for: ref.window, snapshot: providersStore.resolve(ref)?.window)
    }

    private var paceLabel: String {
        if let name = genericWindowName { return name.pacing(full: false) }
        switch element.kind {
        // `.codexWeeklyPacing` used to fall through to `default` and label
        // itself "Session", which was simply the wrong word on the cell.
        case .weeklyPacing, .codexWeeklyPacing: return String(localized: "pacing.weekly.label")
        case .fablePacing: return String(localized: "pacing.fable.label")
        default: return String(localized: "pacing.session.label")
        }
    }

    private var paceShortLabel: String {
        if let name = genericWindowName { return name.short }
        switch element.kind {
        case .weeklyPacing, .codexWeeklyPacing: return String(localized: "pacing.weekly.label.short")
        case .fablePacing: return String(localized: "pacing.fable.label.short")
        default: return String(localized: "pacing.session.label.short")
        }
    }
}

/// Re-renders `content` whenever `store` changes. The popover reads a
/// provider's store through `ProvidersStore`, which does not relay its
/// stores, so whatever draws one provider's numbers sits inside one of these.
struct PopoverProviderStoreView<Content: View>: View {
    @ObservedObject var store: ProviderUsageStore
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

// MARK: - Gauge ring (full = hero 100px, half = 70px, third = satellite 46px)

private struct GaugeRingCell: View {
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var settingsStore: SettingsStore

    let snapshot: PopoverMetricResolver.UsageSnapshot
    let width: PopoverElementWidth
    let showReset: Bool

    var body: some View {
        let unscaled = snapshot.unscaledValue != nil
        let color = unscaled
            ? PopoverColors.unscaled(hasSpend: snapshot.unscaledHasSpend, theme: themeStore)
            : PopoverColors.gauge(
                pct: snapshot.pct, resetDate: snapshot.resetDate,
                windowDuration: snapshot.windowDuration,
                theme: themeStore, settings: settingsStore
            )
        let gradient = PopoverColors.gaugeGradient(
            pct: snapshot.pct, resetDate: snapshot.resetDate,
            windowDuration: snapshot.windowDuration,
            theme: themeStore, settings: settingsStore
        )
        // An uncapped pool with nothing spent: neutral, so drawn without glow.
        let quiet = unscaled && !snapshot.unscaledHasSpend
        // An amount is wider than "67%": keep it inside the ring's hole.
        let innerWidth = ringSize - 2 * max(ringSize * 0.08, 4) - 4

        VStack(spacing: width == .third ? 4 : 8) {
            ZStack {
                if unscaled {
                    DottedRing(lineWidth: max(ringSize * 0.08, 4), color: color)
                        .frame(width: ringSize, height: ringSize)
                } else {
                    RingGauge(
                        percentage: snapshot.pct,
                        gradient: gradient,
                        size: ringSize,
                        glowColor: color,
                        glowRadius: glowRadius
                    )
                }
                if width == .third {
                    GlowText(
                        snapshot.valueText,
                        font: .system(size: 11, weight: .black, design: .rounded),
                        color: color,
                        // Nothing spent is plain information, so no halo: a
                        // glow would make $0 louder than the coloured gauges.
                        glowRadius: quiet ? 0 : 2
                    )
                    .modifier(UnscaledFit(active: unscaled, width: innerWidth))
                } else {
                    VStack(spacing: 2) {
                        GlowText(
                            snapshot.valueText,
                            font: .system(size: valueFontSize, weight: .black, design: .rounded),
                            color: color,
                            glowRadius: quiet ? 0 : (width == .full ? 4 : 3)
                        )
                        .modifier(UnscaledFit(active: unscaled, width: innerWidth))
                        ProviderMetricLabel(provider: snapshot.provider, text: snapshot.label)
                    }
                }
            }
            if width == .third {
                ProviderMetricLabel(provider: snapshot.provider, text: snapshot.label, size: 9)
            }
            if let note = snapshot.unscaledNote, width != .third {
                // Where the reset line would be (Extra Credits has none): say
                // why an amount stands where a percentage usually does.
                Text(note)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.35))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showReset && !snapshot.resetText.isEmpty {
                // Only the full-width card has room for the sentence. At half
                // and third the countdown stands on its own: "Resets in 2h14"
                // truncated to "Resets in…", which is the one word the reader
                // could already infer and none of the number they could not.
                // An abbreviation would fit and read like a licence plate.
                PopoverResetLine(
                    countdown: snapshot.resetText,
                    sentence: width == .full,
                    wordsFont: .system(size: 9, weight: .medium),
                    wordsColor: .white.opacity(0.35),
                    countdownSize: width == .third ? 10 : 11
                )
            }
        }
        .padding(.vertical, width == .full ? 8 : 2)
        // Fill the grid cell so the ring sits centered in its column. Without
        // this the VStack is only as wide as the ring and the layout pins it
        // to the cell's leading edge (visibly off-centre for half / third).
        .frame(maxWidth: .infinity)
        .unscaledHelp(snapshot.unscaledNote)
    }

    private var ringSize: CGFloat {
        switch width {
        case .full: return 100
        case .half: return 70
        case .third: return 46
        }
    }

    private var valueFontSize: CGFloat {
        width == .full ? 24 : 16
    }

    private var glowRadius: CGFloat {
        switch width {
        case .full: return 6
        case .half: return 4
        case .third: return 3
        }
    }
}

// MARK: - Chip (card + mini trimmed ring; full / half only)

private struct ChipCell: View {
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var settingsStore: SettingsStore

    let snapshot: PopoverMetricResolver.UsageSnapshot
    let width: PopoverElementWidth
    let showReset: Bool

    var body: some View {
        let unscaled = snapshot.unscaledValue != nil
        let color = unscaled
            ? PopoverColors.unscaled(hasSpend: snapshot.unscaledHasSpend, theme: themeStore)
            : PopoverColors.gauge(
                pct: snapshot.pct, resetDate: snapshot.resetDate,
                windowDuration: snapshot.windowDuration,
                theme: themeStore, settings: settingsStore
            )

        HStack(spacing: 10) {
            if unscaled {
                DottedRing(lineWidth: 4, color: color)
                    .frame(width: 38, height: 38)
            } else {
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.06), lineWidth: 4)
                        .frame(width: 38, height: 38)
                    Circle()
                        .trim(from: 0, to: CGFloat(min(max(snapshot.pct, 0), 100)) / 100.0)
                        .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .frame(width: 38, height: 38)
                        .rotationEffect(.degrees(-90))
                        .dsGlow(color, radius: 3, opacity: 0.4)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                ProviderMetricLabel(
                    provider: snapshot.provider, text: snapshot.label,
                    size: 9, weight: .semibold, uppercased: true,
                    tracking: 0.5, opacity: 0.45
                )
                Text(snapshot.valueText)
                    .font(.system(size: 18, weight: .black, design: .rounded))
                    .foregroundStyle(color)
                    .modifier(UnscaledFit(active: unscaled, width: nil))
                if let note = snapshot.unscaledNote {
                    Text(note)
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showReset && !snapshot.resetText.isEmpty {
                    PopoverResetLine(
                        countdown: snapshot.resetText,
                        sentence: width == .full,
                        wordsFont: .system(size: 9),
                        wordsColor: .white.opacity(0.5),
                        countdownSize: 11
                    )
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .popoverCard()
        .unscaledHelp(snapshot.unscaledNote)
    }
}

// MARK: - Reset line (ring and chip cells)

/// The time left before a reset under a ring or in a chip: bold, a step or
/// two above the words and in a softened primary text colour: it reads before
/// the caption without being the brightest thing in the popover (#295). With `sentence` the localized "Resets in" words stand
/// before it in the caption's own style, a little further off than a plain
/// space so the two do not run together.
private struct PopoverResetLine: View {
    let countdown: String
    let sentence: Bool
    let wordsFont: Font
    let wordsColor: Color
    let countdownSize: CGFloat

    var body: some View {
        let format = String(localized: "metric.reset")
        Group {
            if sentence, let parts = ResetCountdownFormatter.sentenceParts(format) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    if !parts.before.isEmpty { words(parts.before) }
                    value.padding(.leading, parts.before.isEmpty ? 0 : Self.gap)
                    if !parts.after.isEmpty {
                        // Punctuation stays against the value ("in 2h14.").
                        words(parts.after)
                            .padding(.leading, parts.after.first?.isPunctuation == true ? 0 : Self.gap)
                    }
                }
            } else if sentence {
                words(String(format: format, countdown))
            } else {
                value
            }
        }
        .lineLimit(1)
        .allowsTightening(true)
        .minimumScaleFactor(0.85)
        .help(String(format: format, countdown))
        // One VoiceOver element reading the whole sentence, not its pieces.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: format, countdown))
    }

    private static let gap: CGFloat = 4

    private var value: some View {
        Text(countdown)
            .font(DS.Typography.countdown(countdownSize))
            .foregroundStyle(DS.Palette.textPrimary.opacity(0.65))
    }

    private func words(_ text: String) -> some View {
        Text(text)
            .font(wordsFont)
            .foregroundStyle(wordsColor)
    }
}

// MARK: - Arc (open half-arc hero, ex-Focus)

private struct ArcCell: View {
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var settingsStore: SettingsStore

    let snapshot: PopoverMetricResolver.UsageSnapshot
    let content: PopoverMetricContent

    var body: some View {
        ZStack {
            arc
            VStack(spacing: 4) {
                Text(displayValue)
                    .font(.system(size: 38, weight: .black, design: .rounded))
                    .foregroundStyle(color)
                    .modifier(UnscaledFit(active: isUnscaled, width: nil))
                    .dsGlow(color, radius: 10, opacity: isUnscaled && !snapshot.unscaledHasSpend ? 0 : 0.35)
                Text(label.uppercased())
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .tracking(1)
            }
        }
        .frame(height: 150)
        .unscaledHelp(isUnscaled ? snapshot.unscaledNote : nil)
    }

    /// The cell shows an amount with no scale (uncapped Extra Credits).
    private var isUnscaled: Bool {
        content == .percent && snapshot.unscaledValue != nil
    }

    private var displayValue: String {
        switch content {
        case .percent: return snapshot.valueText
        case .resetCountdown: return snapshot.resetText.isEmpty ? "-" : snapshot.resetText
        }
    }

    private var label: String {
        switch content {
        case .percent: return snapshot.label
        case .resetCountdown: return String(format: String(localized: "popover.cell.resetLabel"), snapshot.label)
        }
    }

    private var color: Color {
        switch content {
        case .resetCountdown:
            return PopoverCellPalette.countdown
        case .percent:
            if isUnscaled { return PopoverColors.unscaled(hasSpend: snapshot.unscaledHasSpend, theme: themeStore) }
            return PopoverColors.gauge(
                pct: snapshot.pct, resetDate: snapshot.resetDate,
                windowDuration: snapshot.windowDuration,
                theme: themeStore, settings: settingsStore
            )
        }
    }

    private var progress: Double {
        switch content {
        case .percent:
            return Double(min(max(snapshot.pct, 0), 100)) / 100.0
        case .resetCountdown:
            guard let date = snapshot.resetDate, snapshot.windowDuration > 0 else { return 0 }
            let remaining = max(date.timeIntervalSinceNow, 0)
            let elapsed = max(snapshot.windowDuration - remaining, 0)
            return min(elapsed / snapshot.windowDuration, 1)
        }
    }

    /// Open arc drawn from bottom-left to bottom-right of the cell.
    private var arc: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let strokeW: CGFloat = 8
            let inset: CGFloat = strokeW / 2 + 4
            let rect = CGRect(x: inset, y: inset, width: w - inset * 2, height: (h - inset) * 2)
            let path = Path { p in
                p.addArc(
                    center: CGPoint(x: rect.midX, y: rect.midY),
                    radius: rect.width / 2,
                    startAngle: .degrees(180),
                    endAngle: .degrees(360),
                    clockwise: false
                )
            }
            ZStack {
                if isUnscaled {
                    // No limit, so no fill: an open dotted arc, not a 0 % one.
                    // Half a circle long, with a dot on each end.
                    path
                        .stroke(
                            color.opacity(DottedTrack.opacity),
                            style: DottedTrack.style(lineWidth: strokeW, length: .pi * rect.width / 2, closed: false)
                        )
                } else {
                    path
                        .stroke(Color.white.opacity(0.06), style: StrokeStyle(lineWidth: strokeW, lineCap: .round))
                    path
                        .trim(from: 0, to: progress)
                        .stroke(color, style: StrokeStyle(lineWidth: strokeW, lineCap: .round))
                        .dsGlow(color, radius: 8, opacity: 0.5)
                }
            }
        }
    }
}

// MARK: - Big text (value + label card, ex-Focus satellite)

private struct BigTextCell: View {
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var settingsStore: SettingsStore

    let snapshot: PopoverMetricResolver.UsageSnapshot
    let width: PopoverElementWidth
    let content: PopoverMetricContent

    var body: some View {
        VStack(spacing: 4) {
            Text(displayValue)
                .font(.system(size: valueFontSize, weight: .black, design: .rounded))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
                .tracking(0.6)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .popoverCard()
        .unscaledHelp(content == .percent ? snapshot.unscaledNote : nil)
    }

    private var valueFontSize: CGFloat {
        switch width {
        case .full: return 24
        case .half: return 20
        case .third: return 16
        }
    }

    private var displayValue: String {
        switch content {
        case .percent: return snapshot.valueText
        case .resetCountdown: return snapshot.resetText.isEmpty ? "-" : snapshot.resetText
        }
    }

    private var label: String {
        switch content {
        case .percent: return snapshot.label
        case .resetCountdown: return String(format: String(localized: "popover.cell.resetLabel"), snapshot.label)
        }
    }

    private var color: Color {
        switch content {
        case .resetCountdown:
            return PopoverCellPalette.countdown
        case .percent:
            if snapshot.unscaledValue != nil {
                return PopoverColors.unscaled(hasSpend: snapshot.unscaledHasSpend, theme: themeStore)
            }
            return PopoverColors.gauge(
                pct: snapshot.pct, resetDate: snapshot.resetDate,
                windowDuration: snapshot.windowDuration,
                theme: themeStore, settings: settingsStore
            )
        }
    }
}

// MARK: - Pace idle (bucket present, no active window yet -> muted "-")

/// Idle paceBar: the label with a muted dash where the bar + delta would be.
/// No card, matching the active paceBar row's chrome-free layout.
private struct PaceIdleRow: View {
    let label: String
    var provider: MetricProvider? = nil

    var body: some View {
        HStack(spacing: 10) {
            ProviderMetricLabel(provider: provider, text: label, size: 10, weight: .medium, opacity: 0.6)
                .foregroundStyle(.white.opacity(0.4))
            Spacer(minLength: 0)
            Text("-")
                .font(.system(size: 12, weight: .black, design: .rounded))
                .foregroundStyle(.white.opacity(0.3))
                .frame(width: 48, alignment: .trailing)
        }
    }
}

/// Idle paceTile / paceText: the carded label with a muted dash instead of the
/// bar / delta. Shared by both carded styles (they differ only in padding).
private struct PaceIdleCardCell: View {
    let label: String
    var provider: MetricProvider? = nil
    let verticalPadding: CGFloat

    var body: some View {
        HStack {
            ProviderMetricLabel(provider: provider, text: label, size: 10, weight: .medium, opacity: 0.6)
                .foregroundStyle(.white.opacity(0.55))
            Spacer()
            Text("-")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.35))
        }
        .padding(.vertical, verticalPadding)
        .padding(.horizontal, 10)
        .popoverCard()
    }
}

// MARK: - Pace tile (carded bar + delta, ex-Compact)

private struct PaceTileCell: View {
    @EnvironmentObject private var themeStore: ThemeStore

    let label: String
    var provider: MetricProvider? = nil
    let pacing: PacingResult

    var body: some View {
        let color = PopoverColors.zone(pacing.zone, theme: themeStore)
        let sign = pacing.delta >= 0 ? "+" : ""
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                ProviderMetricLabel(provider: provider, text: label, size: 10, weight: .medium, opacity: 0.6)
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                Text("\(sign)\(Int(pacing.delta))%")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(color)
            }
            PacingBar(
                actual: pacing.actualUsage,
                expected: pacing.expectedUsage,
                zone: pacing.zone,
                gradient: PopoverColors.zoneGradient(pacing.zone, theme: themeStore),
                compact: true
            )
        }
        .padding(10)
        .popoverCard()
    }
}

// MARK: - Pace text (delta only, ex-Focus mini row)

private struct PaceTextCell: View {
    @EnvironmentObject private var themeStore: ThemeStore

    let label: String
    var provider: MetricProvider? = nil
    let pacing: PacingResult

    var body: some View {
        let color = PopoverColors.zone(pacing.zone, theme: themeStore)
        let sign = pacing.delta >= 0 ? "+" : ""
        HStack {
            ProviderMetricLabel(provider: provider, text: label, size: 10, weight: .medium, opacity: 0.6)
                .foregroundStyle(.white.opacity(0.55))
            Spacer()
            Text("\(sign)\(Int(pacing.delta))%")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(color)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .popoverCard()
    }
}

// MARK: - Quit button (plain text full width for legacy continuity, capsule
// when sharing a row so it visually matches its neighbor)

private struct PopoverQuitButtonCell: View {
    let width: PopoverElementWidth

    var body: some View {
        if width == .full {
            PopoverQuitButton()
                .frame(maxWidth: .infinity)
        } else {
            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "power")
                        .font(.system(size: 8))
                    Text(String(localized: "menubar.quit"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.55))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(.white.opacity(0.05))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.1), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Plan badge (ex-header chrome, v2 composable element)
//
// Deliberately keeps the pre-5.9 header look: a small content-hugging pill,
// pinned to the leading edge of its cell so a badge+refresh row reproduces
// the old header (badge far left, refresh far right).

/// The plan badge, for whichever providers the current mode shows.
///
/// It read `usageStore` unconditionally, so the Codex popover advertised
/// Claude's plan: the one cell on the surface that was wrong rather than
/// merely unlabelled. It follows the mode now, and in All it shows both side
/// by side, because with two providers on there are two plans and picking one
/// to display would be choosing a favourite.
///
/// Once two Claude accounts run, All shows one badge per account, marked
/// with the account's dot instead of the Claude mark, and folds to the dots
/// alone when the row cannot hold every plan.
private struct PlanBadgeCell: View {
    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var providersStore: ProvidersStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var accountsStore: AccountsStore

    /// Follows the added accounts' plans, which arrive with their profile.
    @StateObject private var accountStores = UsageStoresObserver()
    /// Follows the other providers' plans.
    @StateObject private var providerStores = PopoverProviderStoresObserver()

    /// The plan another provider's badge names, nil while it is not known.
    private func providerPlan(_ provider: MetricProvider) -> String? {
        providersStore.store(for: provider).flatMap(PopoverMetricResolver.planLabel(of:))
    }

    private var visible: [MetricProvider] {
        settingsStore.activeProviders.filter { settingsStore.activeProviderMode.shows($0) }
    }

    private var badgesPerAccount: Bool {
        settingsStore.activeProviderMode == .all && settingsStore.showsAccountMarkers
    }

    var body: some View {
        Group {
            if badgesPerAccount {
                ViewThatFits(in: .horizontal) {
                    accountBadges(showsPlans: true)
                    accountBadges(showsPlans: false)
                }
            } else {
                HStack(spacing: 4) {
                    ForEach(visible) { provider in
                        switch provider {
                        case .claude:
                            if usageStore.planType != .unknown {
                                badge(provider, usageStore.planType.displayLabel,
                                      DS.Palette.planBadge)
                            }
                        default:
                            if let plan = providerPlan(provider) {
                                badge(provider, plan, DS.Palette.planBadge)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { accountStores.track(accountsStore.runningExtraStores) }
        .onChange(of: settingsStore.claudeAccounts) { _, _ in
            accountStores.track(accountsStore.runningExtraStores)
        }
        .followingProviderStores(providerStores, providers: providersStore)
    }

    private func badge(_ provider: MetricProvider, _ plan: String, _ tint: Color) -> some View {
        HStack(spacing: 3) {
            // The mark only when there are two to tell apart, same rule as
            // every other label on this surface.
            if visible.count > 1 {
                ProviderGlyph(provider: provider, size: 7)
            }
            Text(plan)
        }
        // Several badges can crowd the row: a badge truncates rather than
        // wraps or pushes the row wider than the popover.
        .lineLimit(1)
        .truncationMode(.tail)
        .font(.system(size: 8, weight: .bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(tint.opacity(0.3))
        .clipShape(Capsule())
    }

    /// One badge per running Claude account whose plan is known, and one per
    /// other provider. Without plans, each badge keeps its dot (or mark) and says
    /// the rest in its tooltip.
    private func accountBadges(showsPlans: Bool) -> some View {
        // In the section order, like the mode pills and the sections below.
        HStack(spacing: 4) {
            ForEach(settingsStore.orderedSections) { section in
                switch section {
                case .claude(let id):
                    if let account = settingsStore.activeClaudeAccounts.first(where: { $0.id == id }),
                       let plan = accountsStore.usageStore(for: id)?.planType, plan != .unknown {
                        HStack(spacing: 3) {
                            AccountDot(colorHex: account.colorHex, size: 6)
                            if showsPlans { Text(plan.displayLabel) }
                        }
                        .modifier(PlanCapsule(tint: DS.Palette.planBadge))
                        .help(account.name + " · " + plan.displayLabel)
                    }
                case .provider(let id):
                    if visible.contains(id), let plan = providerPlan(id) {
                        HStack(spacing: 3) {
                            ProviderGlyph(provider: id, size: 7)
                            if showsPlans { Text(plan) }
                        }
                        .modifier(PlanCapsule(tint: DS.Palette.planBadge))
                        .help(id.displayName + " · " + plan)
                    }
                }
            }
        }
        .fixedSize()
    }
}

/// The capsule a plan badge sits in.
private struct PlanCapsule: ViewModifier {
    let tint: Color

    func body(content: Content) -> some View {
        content
            .lineLimit(1)
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(tint.opacity(0.3))
            .clipShape(Capsule())
    }
}

// MARK: - Refresh button (ex-header chrome, v2 composable element)
//
// The exact pre-5.9 22x22 circular icon button, pinned to the trailing edge
// of its cell.

private struct PopoverRefreshButtonCell: View {
    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var accountsStore: AccountsStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var providersStore: ProvidersStore
    /// Spins while any shown provider is loading.
    @StateObject private var providerStores = PopoverProviderStoresObserver()
    @State private var refreshHovering = false

    private func shows(_ provider: MetricProvider) -> Bool {
        settingsStore.activeProviders.contains(provider) && settingsStore.activeProviderMode.shows(provider)
    }

    /// The other providers the popover shows right now.
    private var shownProviderStores: [ProviderUsageStore] {
        providersStore.orderedStores.filter { shows($0.descriptor.id) }
    }

    private var isLoading: Bool {
        (shows(.claude) && usageStore.isLoading) || shownProviderStores.contains { $0.isLoading }
    }

    var body: some View {
        Button {
            // What the popover shows, and nothing else: in Codex mode this
            // used to refresh Claude and leave Codex's numbers alone.
            if shows(.claude) { Task { await usageStore.refresh(force: true) } }
            for store in shownProviderStores {
                Task { await store.refresh(force: true) }
            }
            // All shows every running account, so it refreshes them all.
            if settingsStore.activeProviderMode == .all {
                for store in accountsStore.runningExtraStores {
                    Task { await store.refresh(force: true) }
                }
            }
        } label: {
            Group {
                if isLoading {
                    ProgressView()
                        .scaleEffect(0.5)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(refreshHovering ? Color.blue : .white.opacity(0.55))
                }
            }
            .frame(width: 22, height: 22)
            .background(
                Circle()
                    .fill(refreshHovering ? Color.blue.opacity(0.18) : .white.opacity(0.04))
                    .overlay(
                        Circle().stroke(
                            refreshHovering ? Color.blue.opacity(0.55) : .white.opacity(0.08),
                            lineWidth: 1
                        )
                    )
            )
            .scaleEffect(refreshHovering && !reduceMotion ? 1.05 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .help(String(localized: "contextmenu.refresh"))
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) { refreshHovering = hovering }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .followingProviderStores(providerStores, providers: providersStore)
    }
}

// MARK: - Shared card language

private struct PopoverCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.white.opacity(0.03))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.05), lineWidth: 0.5)
                )
        )
    }
}

private extension View {
    /// The unified cell card: radius 12, white 3% fill, hairline border.
    func popoverCard() -> some View {
        modifier(PopoverCardModifier())
    }
}

enum PopoverCellPalette {
    /// Warm yellow used for reset countdown values (same as the old Focus hero).
    static let countdown = Color(red: 0.99, green: 0.90, blue: 0.54)

    /// Neutral tint for a value with no scale (Extra Credits with no monthly
    /// limit) while nothing is spent: plain information, since there is no
    /// limit to be close to. Once money is spent the cell switches to the
    /// warning colour (`PopoverColors.unscaled`).
    static let unscaled = DS.Palette.textPrimary
}

private extension View {
    /// The tooltip on a cell that shows an amount with no scale, so even the
    /// cells too small for a caption say why there is no percentage.
    @ViewBuilder
    func unscaledHelp(_ note: String?) -> some View {
        if let note {
            help(note)
        } else {
            self
        }
    }
}

/// Lets an amount ("$1,235") shrink to fit where a short percentage always
/// fit. Inactive, it returns the content untouched, so a percentage cell
/// lays out exactly as before.
private struct UnscaledFit: ViewModifier {
    let active: Bool
    let width: CGFloat?

    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            content
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: width)
        } else {
            content
        }
    }
}

/// A metric label with its provider's mark in front of it.
///
/// The mark only appears when there is more than one provider on, because on
/// a Claude-only popover it would disambiguate nothing and cost width the
/// popover does not have. It replaces spelling the provider into the label:
/// "Codex weekly" next to "Weekly" made the two read as different kinds of
/// thing, when they are the same thing for two providers.
struct ProviderMetricLabel: View {
    @EnvironmentObject private var settingsStore: SettingsStore

    let provider: MetricProvider?
    let text: String
    var size: CGFloat = 10
    var weight: Font.Weight = .medium
    var uppercased: Bool = false
    var tracking: CGFloat = 0
    var opacity: Double = 0.5

    var body: some View {
        // The mark costs width in a 300-point popover where a half cell is
        // about 140, and "WEEKLY" was truncating to "WEEK…". It is drawn a
        // point under the text rather than at its size, the gap is tight, and
        // the label is allowed to tighten and scale a little before it ever
        // gets to drop a character.
        HStack(spacing: 2.5) {
            if let provider, settingsStore.activeProviders.count > 1 {
                ProviderGlyph(provider: provider, size: size - 1)
            }
            Text(uppercased ? text.uppercased() : text)
                .tracking(tracking)
                .allowsTightening(true)
                .minimumScaleFactor(0.82)
        }
        .font(.system(size: size, weight: weight))
        .foregroundStyle(.white.opacity(opacity))
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
    }
}
