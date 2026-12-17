import SwiftUI

/// Single source of truth for "smart vs threshold" gauge coloring, shared by
/// the Monitoring dashboard, the popover layouts, and (later) the widget.
/// Previously this dispatch was copy-pasted in `PopoverColors`,
/// `MonitoringView.gaugeColor/gaugeGradient`, and `MetricTile.body`.
///
/// Pure over `ThemeColors` (not the store) so the decision is unit-testable.
/// The only per-call-site difference is the gradient's start/end points.
enum GaugeColorMode: Equatable {
    case smart
    case threshold
}

enum GaugeColorResolver {
    /// The decision: Smart Color setting on -> risk-aware; off -> static ramp.
    static func mode(smartColorEnabled: Bool, windowDuration: TimeInterval) -> GaugeColorMode {
        // Smart Color is a time-aware risk model; it needs a window to project
        // over (windowDuration > 0). The smart path itself handles a missing
        // reset date (falls back to absolute risk), so metrics like Opus/Cowork
        // that have a week window but no resets_at still colour via smart.
        // Only metrics with no window at all (e.g. the Extra Credits pool,
        // windowDuration 0) fall back to the static threshold ladder.
        (smartColorEnabled && windowDuration > 0) ? .smart : .threshold
    }

    static func color(
        mode: GaugeColorMode,
        utilization: Int,
        resetDate: Date?,
        windowDuration: TimeInterval,
        theme: ThemeColors,
        thresholds: UsageThresholds,
        pacingMargin: Double,
        now: Date = Date(),
        profile: SmartColorProfile
    ) -> Color {
        switch mode {
        case .smart:
            return theme.smartGaugeColor(
                utilization: Double(utilization),
                resetDate: resetDate,
                windowDuration: windowDuration,
                thresholds: thresholds,
                pacingMargin: pacingMargin,
                now: now,
                profile: profile
            )
        case .threshold:
            return theme.gaugeColor(for: Double(utilization), thresholds: thresholds)
        }
    }

    static func gradient(
        mode: GaugeColorMode,
        utilization: Int,
        resetDate: Date?,
        windowDuration: TimeInterval,
        theme: ThemeColors,
        thresholds: UsageThresholds,
        pacingMargin: Double,
        now: Date = Date(),
        profile: SmartColorProfile,
        startPoint: UnitPoint,
        endPoint: UnitPoint
    ) -> LinearGradient {
        switch mode {
        case .smart:
            return theme.smartGaugeGradient(
                utilization: Double(utilization),
                resetDate: resetDate,
                windowDuration: windowDuration,
                thresholds: thresholds,
                pacingMargin: pacingMargin,
                now: now,
                startPoint: startPoint,
                endPoint: endPoint,
                profile: profile
            )
        case .threshold:
            return theme.gaugeGradient(
                for: Double(utilization),
                thresholds: thresholds,
                startPoint: startPoint,
                endPoint: endPoint
            )
        }
    }

    /// Why a gauge reads orange or red, in a few words, or nil while it is
    /// calm (and for a login with no live numbers, which the caller skips).
    /// Follows the same decision as `color`: the crossed threshold in
    /// threshold mode, the component that drives the risk in smart mode.
    static func reason(
        mode: GaugeColorMode,
        utilization: Int,
        resetDate: Date?,
        windowDuration: TimeInterval,
        thresholds: UsageThresholds,
        pacingMargin: Double,
        now: Date = Date(),
        profile: SmartColorProfile
    ) -> String? {
        if utilization >= 100 { return String(localized: "tile.reason.full", defaultValue: "Limit reached") }
        switch mode {
        case .threshold:
            let crossed: Int
            if utilization >= thresholds.criticalPercent {
                crossed = thresholds.criticalPercent
            } else if utilization >= thresholds.warningPercent {
                crossed = thresholds.warningPercent
            } else {
                return nil
            }
            return String(format: String(localized: "tile.reason.threshold", defaultValue: "Over your %d%% threshold"), crossed)
        case .smart:
            let theme = ThemeColors.default
            let risk = theme.smartRisk(
                utilization: Double(utilization), resetDate: resetDate, windowDuration: windowDuration,
                thresholds: thresholds, pacingMargin: pacingMargin, now: now, profile: profile
            )
            // The orange band: below it the gauge still reads as its calm colour.
            guard risk >= 0.5 else { return nil }
            let u = Double(utilization) / 100
            guard let resetDate, windowDuration > 0 else { return String(localized: "tile.reason.nearLimit", defaultValue: "Close to the limit") }
            let remaining = max(0, resetDate.timeIntervalSince(now))
            let e = max(0, 1 - min(1, remaining / windowDuration))
            switch SmartColor.dominantSource(u: u, e: e, m: pacingMargin / 100, params: profile.parameters) {
            case .full:
                return String(localized: "tile.reason.full", defaultValue: "Limit reached")
            case .pacing:
                return String(format: String(localized: "tile.reason.ahead", defaultValue: "+%d%% ahead of pace"), Int(((u - e) * 100).rounded()))
            case .projection:
                let projected = e > 0.0001 ? Int((u / e * 100).rounded()) : 100
                return String(format: String(localized: "tile.reason.projected", defaultValue: "At this pace, %d%% by the reset"), projected)
            case .absolute:
                return String(localized: "tile.reason.nearLimit", defaultValue: "Close to the limit")
            }
        }
    }
}
