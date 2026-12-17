import SwiftUI

// MARK: - Tile descriptor + MetricTile

struct TileDescriptor {
    let id: String
    var label: String
    let icon: String
    let pct: Int
    let resetText: String?
    let resetDate: Date?
    let windowDuration: TimeInterval
    /// The column's name ("Claude", "Codex") when the tile has to say whose
    /// it is, dropped first when the tile runs short of room.
    var prefix: String? = nil
    /// Set while the numbers are the last known ones of a login that no
    /// longer answers: see `MetricTile.lastNumbersDate`.
    var lastNumbersDate: Date? = nil
    /// False for a login that failed with nothing to show: see
    /// `MetricTile.hasNumbers`.
    var hasNumbers: Bool = true
}

struct MetricTile: View {
    let id: String
    var label: String
    /// See `TileDescriptor.prefix`.
    var labelPrefix: String? = nil
    let icon: String
    let pct: Int
    let resetText: String?
    let resetDate: Date?
    let windowDuration: TimeInterval
    let smartEnabled: Bool
    let pacingMargin: Double
    let smartProfile: SmartColorProfile
    let themeStore: ThemeStore
    /// 7d insights snapshot when the tile family has data. Nil for
    /// cowork tiles where the JSONL feed has nothing relevant.
    let insights: TileInsightsSnapshot?
    /// True once the insights store has done its first load. Lets the
    /// back face show a "loading..." placeholder vs a "no data" one.
    let insightsLoaded: Bool
    /// Set while the numbers are the last known ones of a login that no
    /// longer answers: the tile turns grey and says how old they are instead
    /// of counting down to a reset that may already have passed.
    var lastNumbersDate: Date? = nil
    /// False for a login that failed with nothing to show: the tile reads
    /// "--" in grey, never a 0% that would pass for a fresh reading.
    var hasNumbers: Bool = true

    /// Set by the grid for all its cards at once; nil lets this card shed
    /// words on its own.
    @Environment(\.dashboardTileStyle) private var style
    /// A header above the section names it: the label drops the prefix.
    @Environment(\.dashboardColumnHeaded) private var columnHeaded

    @State private var isHovered: Bool = false
    @State private var showBack: Bool = false
    @State private var blurProgress: CGFloat = 0
    @State private var isFlipping: Bool = false

    var body: some View {
        let color = lastNumbersDate != nil || !hasNumbers ? DS.Palette.textTertiary : GaugeColorResolver.color(
            mode: GaugeColorResolver.mode(smartColorEnabled: smartEnabled, windowDuration: windowDuration),
            utilization: pct,
            resetDate: resetDate,
            windowDuration: windowDuration,
            theme: themeStore.current,
            thresholds: themeStore.thresholds,
            pacingMargin: pacingMargin,
            profile: smartProfile
        )
        let clamped = CGFloat(min(max(pct, 0), 100)) / 100

        return Button {
            triggerFlip()
        } label: {
            ZStack {
                if showBack {
                    backContent(color: color)
                } else {
                    frontContent(color: color, clamped: clamped)
                }
            }
            // Snap swap (no implicit animation) so the new face is in
            // place at the blur peak rather than crossfading during it.
            .animation(nil, value: showBack)
            .padding(DS.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 124)
            .blur(radius: blurProgress * 14.0)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: DS.Radius.card)
                        .fill(DS.Palette.bgPanel.opacity(0.92))
                        .dsShadow(isHovered ? DS.Shadow.lift : DS.Shadow.subtle)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.card))
                    RoundedRectangle(cornerRadius: DS.Radius.card)
                        .fill(LinearGradient(colors: [color.opacity(isHovered ? 0.10 : 0.05), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card)
                    .stroke(color.opacity(isHovered ? 0.40 : 0.18), lineWidth: 1)
            )
        }
        .buttonStyle(CardPressStyle(isHovered: isHovered, accent: color, cornerRadius: DS.Radius.card))
        .help(String(localized: "dashboard.flip.hint"))
        .accessibilityHint(Text("dashboard.flip.hint"))
        .onHover { hovering in
            withAnimation(DS.Motion.springSnap) { isHovered = hovering }
        }
    }

    @ViewBuilder
    private func frontContent(color: Color, clamped: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.xs) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(color.opacity(0.8))
                    .frame(width: 14)
                tileLabel(suffix: nil)
                Spacer(minLength: 0)
            }

            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(hasNumbers ? "\(pct)" : "--")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .contentTransition(.numericText(value: Double(pct)))
                    .animation(DS.Motion.springLiquid, value: pct)
                if hasNumbers {
                    Text("%")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(color.opacity(0.8))
                        .baselineOffset(3)
                }
                // Why the card is orange or red, on the number's line so the
                // card keeps its height. Dropped whole rather than cut when
                // the card is too narrow; the tooltip keeps it.
                if let reason = colorReason {
                    Spacer(minLength: DS.Spacing.sm)
                    ViewThatFits(in: .horizontal) {
                        Text(reason)
                            .font(DS.Typography.label)
                            .foregroundStyle(color.opacity(0.9))
                            .lineLimit(1)
                            .fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .help(reason)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(DS.Palette.glassFillHi)
                        .frame(height: 3)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(LinearGradient(colors: [color.opacity(0.65), color], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * clamped, height: 3)
                        .dsGlow(color, radius: 3, opacity: 0.5)
                }
            }
            .frame(height: 3)
            .animation(DS.Motion.springLiquid, value: pct)

            ZStack(alignment: .leading) {
                // Holds the line at the countdown's height whatever it shows
                // ("last numbers", nothing at all), so cards side by side
                // stay level.
                Text(" ")
                    .font(Self.countdownFont)
                    .hidden()
                    .accessibilityHidden(true)
                if let lastNumbersDate, hasNumbers {
                    lastNumbersLine(lastNumbersDate)
                } else if hasNumbers, let resetText, !resetText.isEmpty {
                    if let style {
                        resetLine(resetText, words: style.resetWords, absolute: style.clock)
                    } else {
                        // Sheds the "resets in" words, then the clock time,
                        // before anything would truncate.
                        ViewThatFits(in: .horizontal) {
                            resetLine(resetText, words: true, absolute: true)
                            resetLine(resetText, words: false, absolute: true)
                            resetLine(resetText, words: false, absolute: false)
                        }
                    }
                }
            }
            .lineLimit(1)
        }
    }

    /// Why the tile is orange or red, nil while it is calm or has no live
    /// numbers. Same decision as the colour (`GaugeColorResolver`).
    private var colorReason: String? {
        guard lastNumbersDate == nil, hasNumbers else { return nil }
        return GaugeColorResolver.reason(
            mode: GaugeColorResolver.mode(smartColorEnabled: smartEnabled, windowDuration: windowDuration),
            utilization: pct,
            resetDate: resetDate,
            windowDuration: windowDuration,
            thresholds: themeStore.thresholds,
            pacingMargin: pacingMargin,
            profile: smartProfile
        )
    }

    /// The tile's label, with the column's name in front while it fits and
    /// without it once it does not. The name is what goes first: the tile's
    /// place under its column's hero still says whose it is.
    /// The back face adds its window ("7D"), which goes before the label
    /// would be cut.
    private func tileLabel(suffix: String?) -> some View {
        let named = columnHeaded ? nil : labelPrefix.flatMap { prefix in (style?.prefix ?? true) ? prefix : nil }
        return ViewThatFits(in: .horizontal) {
            if let named {
                tileLabelText(named + " · " + label + (suffix.map { " · " + $0 } ?? ""))
            }
            // With a style set by the grid the name is either always there
            // or never, so cards side by side keep reading alike.
            if named == nil || style == nil {
                tileLabelText(label + (suffix.map { " · " + $0 } ?? ""))
            }
            if suffix != nil {
                tileLabelText(label)
            }
        }
    }

    private func tileLabelText(_ text: String) -> some View {
        Text(text.uppercased())
            .font(DS.Typography.micro)
            .tracking(1.2)
            .foregroundStyle(DS.Palette.textSecondary)
            .lineLimit(1)
    }

    /// The time left on the reset line: two steps above the 10 pt clock time
    /// next to it (#295).
    private static let countdownFont = DS.Typography.countdown(12, monospaced: true)

    /// The countdown is the line's largest text (#295), so the words and the
    /// clock time sit on its baseline rather than on its centre.
    private func resetLine(_ resetText: String, words: Bool, absolute: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(DS.Palette.textTertiary)
            if words {
                Text(String(localized: "dashboard.hero.resetsIn").uppercased())
                    .font(.system(size: 8, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(DS.Palette.textTertiary)
            }
            Text(resetText)
                .font(Self.countdownFont)
                .foregroundStyle(DS.Palette.textPrimary)
            if absolute, let resetDate {
                Text("·")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(DS.Palette.textTertiary.opacity(0.5))
                Text(absoluteResetText(date: resetDate))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(DS.Palette.textSecondary)
            }
        }
        .lineLimit(1)
    }

    /// "LAST NUMBERS 2 days ago", re-read every minute so the age keeps up
    /// with the hero's while the window stays open. The words go first when
    /// room runs out.
    private func lastNumbersLine(_ date: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            let age = date.formatted(.relative(presentation: .named))
            ViewThatFits(in: .horizontal) {
                lastNumbersLine(age: age, words: true)
                lastNumbersLine(age: age, words: false)
            }
        }
    }

    private func lastNumbersLine(age: String, words: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "clock.badge.exclamationmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(DS.Palette.textTertiary)
            if words {
                Text(String(localized: "dashboard.hero.lastNumbers").uppercased())
                    .font(.system(size: 8, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(DS.Palette.textTertiary)
            }
            Text(age)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(DS.Palette.textSecondary)
        }
        .lineLimit(1)
    }

    /// "16:32" for sub-day windows (5h), "Tue 16:32" for multi-day
    /// windows (7d weeklies). Stays compact + monospaced so it sits
    /// discretely next to the countdown without competing for space.
    private func absoluteResetText(date: Date) -> String {
        if windowDuration <= 24 * 3600 {
            return date.formatted(.dateTime.hour().minute())
        }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    /// Back face - "details" view. When `insights` is available (the 7-day
    /// tiles) we show a rich 7d breakdown; otherwise we
    /// fall back to a minimal placeholder. Card dimensions match the
    /// front via the parent's fixed height.
    @ViewBuilder
    private func backContent(color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // Header line: same icon + label structure as the front so
            // the card identity stays anchored across the swap.
            HStack(spacing: DS.Spacing.xs) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(color.opacity(0.8))
                    .frame(width: 14)
                tileLabel(suffix: "7D")
                Spacer(minLength: 0)
                if let delta = insights?.deltaPercent {
                    Text(String(format: "%+.0f%%", delta))
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        // Neutral: a busier week is not a warning by itself.
                        .foregroundStyle(DS.Palette.textSecondary)
                        .monospacedDigit()
                }
            }

            if let snapshot = insights {
                richBackBody(snapshot: snapshot, color: color)
            } else if !insightsLoaded {
                Spacer(minLength: 0)
                Text(String(localized: "metric.back.loading"))
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Palette.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer(minLength: 0)
            } else {
                fallbackBackBody(color: color)
            }
        }
    }

    @ViewBuilder
    private func richBackBody(snapshot: TileInsightsSnapshot, color: Color) -> some View {
        // Mini sparkline of the 7 daily totals.
        sparklineBars(snapshot.sparkline, color: color)

        Spacer(minLength: 0)

        HStack(alignment: .firstTextBaseline, spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(String(localized: "metric.back.total"))
                    .font(.system(size: 8, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(DS.Palette.textTertiary)
                Text(TokenFormatter.compact(snapshot.total))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(color)
                    .monospacedDigit()
            }
            if let heaviest = snapshot.heaviestDay {
                VStack(alignment: .leading, spacing: 1) {
                    Text(String(localized: "metric.back.peak"))
                        .font(.system(size: 8, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(DS.Palette.textTertiary)
                    HStack(spacing: 4) {
                        Text(heaviest.date.formatted(.dateTime.weekday(.abbreviated)))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(DS.Palette.textPrimary)
                        Text(TokenFormatter.compact(heaviest.tokens))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(DS.Palette.textSecondary)
                            .monospacedDigit()
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// Fallback when no JSONL family data exists for this tile (cowork).
    /// Keeps the card useful by surfacing the full reset date instead of
    /// leaving the back empty.
    @ViewBuilder
    private func fallbackBackBody(color: Color) -> some View {
        Spacer(minLength: 0)
        if let resetDate {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "metric.back.resets"))
                    .font(.system(size: 8, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(DS.Palette.textTertiary)
                Text(resetDate.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        Text(windowText)
            .font(.system(size: 9))
            .foregroundStyle(DS.Palette.textTertiary)
    }

    /// 7-bar mini chart showing daily totals. Bars share their height
    /// scale with the maximum value in the series so the relative
    /// distribution reads correctly even when totals are tiny.
    private func sparklineBars(_ values: [Int], color: Color) -> some View {
        let maxValue = max(values.max() ?? 0, 1)
        return HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                let h = CGFloat(value) / CGFloat(maxValue)
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(LinearGradient(
                        colors: [color, color.opacity(0.4)],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                    .frame(maxWidth: .infinity)
                    .frame(height: max(2, 32 * h))
                    .opacity(value > 0 ? 1 : 0.18)
            }
        }
        .frame(height: 32)
        .padding(.top, 2)
    }

    private var windowText: String {
        let hours = Int(windowDuration / 3600)
        if hours <= 24 { return String(format: String(localized: "metric.back.rolling.hours"), hours) }
        let days = Int(windowDuration / 86_400)
        return String(format: String(localized: "metric.back.rolling.days"), days)
    }

    private func triggerFlip() {
        guard !isFlipping else { return }
        isFlipping = true
        withAnimation(.easeIn(duration: 0.16)) { blurProgress = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            // Snap swap (no animation) so the back content appears
            // INSTANTLY at the blur peak. Any animation here would
            // visibly fade the new content while the blur is still
            // dropping, producing the "weird blink" we're avoiding.
            showBack.toggle()
            withAnimation(.easeOut(duration: 0.24)) { blurProgress = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                isFlipping = false
            }
        }
    }
}
