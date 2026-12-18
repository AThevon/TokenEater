import WidgetKit
import SwiftUI

struct TokenEaterWidget: Widget {
    let kind: String = "TokenEaterWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StaticProvider()) { entry in
            UsageWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "widget.gallery.claude.overview"))
        .description(String(localized: "widget.description.usage"))
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct PacingWidget: Widget {
    let kind: String = "PacingWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StaticProvider()) { entry in
            PacingGlanceWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "widget.gallery.claude.pacingGlance"))
        .description(String(localized: "widget.description.pacing"))
        .supportedFamilies([.systemSmall])
    }
}

/// Small widget : single big ring gauge for the 5h session, Smart Color v2 driven.
/// On a plan with no session window (Ultra) the ring shows the week instead.
/// The kind keeps its "SessionRing" name: kinds are frozen.
struct SessionRingWidget: Widget {
    let kind: String = "SessionRingWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StaticProvider()) { entry in
            SessionRingWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "widget.gallery.claude.sessionRing"))
        .description(String(localized: "widget.description.sessionRing"))
        .supportedFamilies([.systemSmall])
    }
}

/// Medium widget : signature pacing graph (equilibrium diagonal + actual trajectory).
struct PacingGraphWidget: Widget {
    let kind: String = "PacingGraphWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StaticProvider()) { entry in
            PacingGraphWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "widget.gallery.claude.pacingGraph"))
        .description(String(localized: "widget.description.pacingGraph"))
        .supportedFamilies([.systemMedium])
    }
}

/// Small + medium widget : the paid Extra Credits pool on its own, for
/// accounts whose primary signal is overage spend (e.g. Enterprise).
struct ExtraCreditsWidget: Widget {
    let kind: String = "ExtraCreditsWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StaticProvider()) { entry in
            ExtraCreditsWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "widget.gallery.claude.extraCredits"))
        .description(String(localized: "widget.description.extraCredits"))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// Large widget : last 7 days tokens-over-time bar chart with delta vs yesterday.
struct HistorySparklineWidget: Widget {
    let kind: String = "HistorySparklineWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HistoryProvider()) { entry in
            HistorySparklineWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "widget.title.historySparkline"))
        .description(String(localized: "widget.description.historySparkline"))
        .supportedFamilies([.systemLarge])
    }
}

@main
struct TokenEaterWidgetBundle: WidgetBundle {
    var body: some Widget {
        TokenEaterWidget()
        PacingWidget()
        SessionRingWidget()
        PacingGraphWidget()
        HistorySparklineWidget()
        ExtraCreditsWidget()
        CodexUsageWidget()
        ClaudeAccountWidget()
        ProviderUsageWidget()
    }
}
