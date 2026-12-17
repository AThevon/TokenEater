import SwiftUI

/// One section of the All dashboard as a row: its name, then the session and
/// week used, the week's pace and the next reset. A click opens the section's
/// cards under it (`MonitoringView` keeps which rows are open).
struct DashboardSectionRow<Header: View>: View {
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var settingsStore: SettingsStore

    let summary: DashboardSectionSummary
    let expanded: Bool
    @ViewBuilder let header: () -> Header
    let onToggle: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: DS.Spacing.md) {
                HStack(spacing: DS.Spacing.xs) {
                    header()
                    if summary.hasProblem {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(hex: themeStore.current.gaugeWarning))
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                // The reset leaves first, then the pace, on a narrow page.
                ViewThatFits(in: .horizontal) {
                    cells(showPace: true, showReset: true)
                    cells(showPace: true, showReset: false)
                    cells(showPace: false, showReset: false)
                }
                .layoutPriority(1)

                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DS.Palette.textTertiary)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, DS.Spacing.sm + 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.card)
                .fill(DS.Palette.bgElevated.opacity(hovering ? 0.95 : 0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card)
                .stroke(hovering ? DS.Palette.glassBorderHi : DS.Palette.glassBorder, lineWidth: 1)
        )
        .onHover { hovering = $0 }
        .help(String(localized: expanded ? "dashboard.row.close" : "dashboard.row.open"))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func cells(showPace: Bool, showReset: Bool) -> some View {
        HStack(spacing: DS.Spacing.lg) {
            cell(String(localized: "dashboard.row.session"), window: summary.session)
            cell(String(localized: "metric.weekly"), window: summary.weekly)
            if showPace {
                paceCell
            }
            if showReset {
                resetCell
            }
        }
        .fixedSize()
    }

    private func cell(_ label: String, window: DashboardSectionSummary.Window?) -> some View {
        let text: String
        let color: Color
        if let window, summary.hasNumbers {
            text = "\(window.pct)%"
            color = summary.lastNumbersDate == nil
                ? gaugeColor(window)
                : DS.Palette.textTertiary
        } else {
            text = "--"
            color = DS.Palette.textTertiary
        }
        return stat(label, value: text, color: color)
    }

    private var paceCell: some View {
        let label = String(localized: "pacing.label")
        guard let pace = summary.pace else {
            return stat(label, value: "--", color: DS.Palette.textTertiary)
        }
        let sign = pace.delta >= 0 ? "+" : ""
        return stat(label, value: "\(sign)\(Int(pace.delta))%", color: themeStore.current.pacingColor(for: pace.zone))
    }

    private var resetCell: some View {
        let text = summary.hasNumbers && summary.lastNumbersDate == nil
            ? (summary.nextReset?.resetText).flatMap { $0.isEmpty ? nil : $0 } ?? "--"
            : "--"
        return stat(String(localized: "dashboard.row.reset"), value: text, color: DS.Palette.textPrimary)
    }

    private func stat(_ label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(DS.Typography.micro)
                .tracking(1.2)
                .foregroundStyle(DS.Palette.textTertiary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
        .frame(minWidth: 58, alignment: .leading)
    }

    private func gaugeColor(_ window: DashboardSectionSummary.Window) -> Color {
        GaugeColorResolver.color(
            mode: GaugeColorResolver.mode(smartColorEnabled: settingsStore.smartColorEnabled, windowDuration: window.duration),
            utilization: window.pct,
            resetDate: window.resetDate,
            windowDuration: window.duration,
            theme: themeStore.current,
            thresholds: themeStore.thresholds,
            pacingMargin: Double(settingsStore.pacingMargin),
            profile: settingsStore.smartColorProfile
        )
    }
}

/// A Claude account's row, kept current by its own store: an added account's
/// `UsageStore` is not one the page observes.
struct ClaudeSectionRow<Header: View>: View {
    @ObservedObject var store: UsageStore
    let expanded: Bool
    @ViewBuilder let header: () -> Header
    let onToggle: () -> Void

    var body: some View {
        DashboardSectionRow(summary: .claude(store), expanded: expanded, header: header, onToggle: onToggle)
    }
}

/// Codex's row.
struct CodexSectionRow<Header: View>: View {
    @EnvironmentObject private var codexStore: CodexUsageStore
    let expanded: Bool
    @ViewBuilder let header: () -> Header
    let onToggle: () -> Void

    var body: some View {
        DashboardSectionRow(
            summary: .codex(
                windows: codexStore.windows,
                lastNumbersDate: codexStore.lastNumbersDate,
                hasNumbers: !codexStore.hasNoNumbers,
                hasProblem: codexStore.errorState != .none
            ),
            expanded: expanded,
            header: header,
            onToggle: onToggle
        )
    }
}
