import SwiftUI

struct CodexPacingCard: View {
    @EnvironmentObject private var themeStore: ThemeStore

    let pacing: PacingResult
    /// Which window this pace belongs to, already localized and prefixed.
    var windowLabel: String = ""
    /// Passed rather than derived from `windowLabel`: the label carries a
    /// provider prefix in All mode and a raw duration for an unfamiliar
    /// window, so string-matching it picked the weekly icon for a session
    /// pace exactly when both providers were on screen to compare.
    var isSession: Bool = false
    /// The column's name, said in front of the label while it fits.
    var labelPrefix: String? = nil

    var body: some View {
        let tint = themeStore.current.pacingColor(for: pacing.zone)
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack(alignment: .top, spacing: DS.Spacing.xs) {
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    HStack(spacing: DS.Spacing.xs) {
                        // The icon and the label were hardcoded to weekly, so
                        // a session pace card called itself weekly.
                        Image(systemName: isSession ? "clock.fill" : "calendar.badge.clock")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tint)
                        DashboardCardLabel(
                            label: windowLabel.isEmpty ? String(localized: "pacing.weekly.label") : windowLabel,
                            prefix: labelPrefix
                        )
                    }
                    HStack(spacing: DS.Spacing.xxs) {
                        Circle().fill(tint).frame(width: 5, height: 5)
                        Text(zoneLabel)
                            .font(.system(size: 9, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(tint)
                    }
                }
                Spacer()
                Text("\(pacing.delta >= 0 ? "+" : "")\(Int(pacing.delta))%")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .contentTransition(.numericText(value: pacing.delta))
            }
            PacingBar(
                actual: pacing.actualUsage, expected: pacing.expectedUsage,
                zone: pacing.zone, gradient: themeStore.current.pacingGradient(for: pacing.zone),
                compact: true
            )
            Text(pacing.message)
                .font(DS.Typography.label)
                .foregroundStyle(tint.opacity(0.85))
                .lineLimit(1)
        }
        .padding(DS.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 124)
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
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.card).stroke(tint.opacity(0.2), lineWidth: 1))
    }

    private var zoneLabel: String {
        switch pacing.zone {
        case .chill: String(localized: "pacing.zone.chill")
        case .onTrack: String(localized: "pacing.zone.ontrack")
        case .warning: String(localized: "pacing.zone.warning")
        case .hot: String(localized: "pacing.zone.hot")
        }
    }
}

/// A pacing card's label: one line, the column's name in front of it while
/// it fits and dropped first when it does not, like the small cards. Never
/// under a header that names the section already.
struct DashboardCardLabel: View {
    let label: String
    var prefix: String? = nil
    @Environment(\.dashboardColumnHeaded) private var columnHeaded

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if let prefix, !columnHeaded {
                text(prefix + " · " + label)
            }
            text(label)
        }
    }

    private func text(_ value: String) -> some View {
        Text(value.uppercased())
            .font(DS.Typography.micro)
            .tracking(1.4)
            .foregroundStyle(DS.Palette.textSecondary)
            .lineLimit(1)
    }
}
