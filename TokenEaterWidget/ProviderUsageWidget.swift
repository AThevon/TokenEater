import SwiftUI
import WidgetKit

/// Small and medium widget for any provider but Claude: Codex, or one of the
/// user's own sources, picked in Edit Widget. Reads only the shared folder:
/// the index, then the provider's own cache. The kind string is frozen once
/// shipped; the Codex widget stays as it is.
struct ProviderUsageWidget: Widget {
    let kind: String = "ProviderUsageWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: SelectProviderIntent.self,
            provider: ProviderUsageTimelineProvider()
        ) { entry in
            ProviderUsageWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "widget.gallery.provider"))
        .description(String(localized: "widget.description.provider"))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct ProviderUsageEntry: TimelineEntry {
    enum State: Equatable {
        /// No provider to show: the index lists none.
        case nothing
        /// The provider chosen is gone.
        case removed
        /// Tracked off in the app.
        case off
        case ready
    }

    let date: Date
    let state: State
    let name: String
    let glyph: ProviderGlyphShape?
    let windows: [ProviderWindowSnapshot]
    let plan: String?
    let facts: [FooterFact]
    let problem: String?
    let lastUpdate: Date?
    let isLate: Bool
    var pacingMargin: Double = 10

    static var placeholder: ProviderUsageEntry {
        let now = Date()
        let windows = [
            ProviderWindow(id: "monthly", title: "Credits", usedPercent: 42, resetsAt: now.addingTimeInterval(12 * 86_400), duration: 30 * 86_400),
            ProviderWindow(id: "weekly", title: "Fast model", usedPercent: 18, resetsAt: now.addingTimeInterval(3 * 86_400), duration: 7 * 86_400),
        ]
        return ProviderUsageEntry(
            date: now, state: .ready, name: "Amp", glyph: .symbol("bolt.fill"),
            windows: ProviderWindowResolver.windows(windows, now: now, keepOrder: true),
            plan: "Pro", facts: [], problem: nil, lastUpdate: now, isLate: false
        )
    }

    static func empty(_ state: State, name: String = "", glyph: ProviderGlyphShape? = nil) -> ProviderUsageEntry {
        ProviderUsageEntry(
            date: Date(), state: state, name: name, glyph: glyph, windows: [], plan: nil,
            facts: [], problem: nil, lastUpdate: nil, isLate: false
        )
    }
}

/// Reads one provider's numbers from the shared folder.
enum ProviderUsageWidgetData {
    /// The first provider whose cache says it is tracked, else the first.
    static func defaultEntry(index: [ProviderIndexEntry] = ProvidersIndexService().entries) -> ProviderIndexEntry? {
        index.first(where: isTracked) ?? index.first
    }

    private static func isTracked(_ entry: ProviderIndexEntry) -> Bool {
        switch entry.format {
        case .codex: return CodexSharedFileService().isEnabled
        case .payload: return ProviderSharedFileService(fileName: entry.cacheFile).isEnabled
        }
    }

    static func entry(for id: String?, now: Date = Date()) -> ProviderUsageEntry {
        WidgetTheme.invalidate()
        let index = ProvidersIndexService().entries
        let chosen = id.map { id in index.first { $0.id == id } } ?? defaultEntry(index: index)
        guard let entry = chosen else {
            return .empty(id == nil ? .nothing : .removed)
        }
        let glyph = ProviderGlyphShape(indexValue: entry.glyph)
        let schedule = WidgetTheme.pacingSchedule

        switch entry.format {
        case .codex:
            let file = CodexSharedFileService()
            file.invalidateCache()
            guard file.isEnabled else { return .empty(.off, name: entry.name, glyph: glyph) }
            let margin = file.pacingMargin
            guard let cached = file.cachedUsage else {
                return ProviderUsageEntry(
                    date: now, state: .ready, name: entry.name, glyph: glyph, windows: [], plan: nil, facts: [],
                    problem: String(localized: "error.nodata"), lastUpdate: nil, isLate: false
                )
            }
            let payload = ProviderPayload(codex: cached.usage)
            let lastSync = file.lastSyncDate
            return ProviderUsageEntry(
                date: now, state: .ready, name: entry.name, glyph: glyph,
                windows: ProviderWindowResolver.windows(in: payload, margin: margin, schedule: schedule, now: now),
                plan: ProviderConnectionSummary.planLabel(cached.usage.planType),
                facts: payload.footerFacts, problem: nil, lastUpdate: lastSync,
                isLate: lastSync.map { now.timeIntervalSince($0) > 900 } ?? true,
                pacingMargin: margin
            )
        case .payload:
            let file = ProviderSharedFileService(fileName: entry.cacheFile)
            guard file.isEnabled else { return .empty(.off, name: entry.name, glyph: glyph) }
            let margin = file.pacingMargin
            let cached = file.cachedReading
            let measured = cached.map { $0.measuredAt ?? $0.fetchDate }
            let isLate: Bool = {
                guard let cached, let measured else { return false }
                return now.timeIntervalSince(measured) > (cached.staleAfter ?? 900)
            }()
            return ProviderUsageEntry(
                date: now, state: .ready, name: entry.name, glyph: glyph,
                // Custom sources and the built-in providers after Codex write this
                // format, each listing its windows in the order to show them.
                windows: cached.map {
                    ProviderWindowResolver.windows(in: $0.payload, margin: margin, schedule: schedule, now: now,
                                                   keepOrder: true, wordedPools: true)
                } ?? [],
                plan: ProviderConnectionSummary.planLabel(cached?.plan ?? cached?.payload.planLabel),
                facts: cached?.payload.footerFacts ?? [],
                problem: file.problem ?? (cached == nil ? String(localized: "error.nodata") : nil),
                lastUpdate: measured, isLate: isLate, pacingMargin: margin
            )
        }
    }
}

struct ProviderUsageTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ProviderUsageEntry { .placeholder }

    func snapshot(for configuration: SelectProviderIntent, in context: Context) async -> ProviderUsageEntry {
        context.isPreview ? .placeholder : ProviderUsageWidgetData.entry(for: configuration.provider?.id)
    }

    func timeline(for configuration: SelectProviderIntent, in context: Context) async -> Timeline<ProviderUsageEntry> {
        let entry = ProviderUsageWidgetData.entry(for: configuration.provider?.id)
        let next = Calendar.current.date(byAdding: .minute, value: 5, to: Date()) ?? Date()
        return Timeline(entries: [entry], policy: .after(next))
    }
}

struct ProviderUsageWidgetView: View {
    let entry: ProviderUsageEntry
    @Environment(\.widgetFamily) private var family

    private var textColor: Color { Color(hex: WidgetTheme.theme.widgetText) }

    var body: some View {
        Group {
            switch entry.state {
            case .nothing:
                ErrorContent(message: String(localized: "widget.provider.none"))
            case .removed:
                ErrorContent(message: String(localized: "widget.provider.removed"))
            case .off:
                ErrorContent(message: String(format: String(localized: "widget.provider.off"), entry.name))
            case .ready:
                if entry.windows.isEmpty && entry.facts.isEmpty {
                    ErrorContent(message: entry.problem ?? String(localized: "error.nodata"))
                } else {
                    content
                }
            }
        }
        .widgetURL(URL(string: "tokeneater://open?section=monitoring"))
        .modifier(WidgetBackgroundModifier())
    }

    private var content: some View {
        VStack(spacing: 5) {
            header
            Spacer(minLength: 0)
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(entry.windows.prefix(family == .systemSmall ? 1 : 3))) { window in
                    ring(window)
                }
                if entry.windows.isEmpty, let fact = entry.facts.first {
                    VStack(spacing: 2) {
                        Text(fact.value)
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(textColor)
                        if let label = fact.label {
                            Text(label)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(textColor.opacity(0.7))
                        }
                    }
                }
            }
            if let problem = entry.problem {
                Text(problem)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            } else if family == .systemMedium, !entry.windows.isEmpty, let fact = entry.facts.first {
                Text([fact.label, fact.value].compactMap { $0 }.joined(separator: " "))
                    .font(WidgetTokens.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            HStack {
                if let lastUpdate = entry.lastUpdate {
                    Text(String(format: String(localized: "widget.updated"), lastUpdate.relativeFormatted))
                        .font(.system(size: 8, design: .rounded))
                        .foregroundStyle(textColor.opacity(0.4))
                }
                Spacer(minLength: 0)
                if entry.isLate {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                        .accessibilityLabel(String(localized: "widget.provider.late"))
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            ProviderGlyphMark(glyph: entry.glyph, size: 12)
                .foregroundStyle(textColor.opacity(WidgetTokens.secondary))
            Text(verbatim: entry.name)
                .font(WidgetTokens.header)
                .tracking(WidgetTokens.headerTracking)
                .foregroundStyle(textColor.opacity(WidgetTokens.secondary))
                .textCase(.uppercase)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let plan = entry.plan {
                Text(verbatim: plan)
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(textColor.opacity(0.55))
                    .lineLimit(1)
            }
        }
    }

    private func ring(_ window: ProviderWindowSnapshot) -> some View {
        let pct = window.pct
        let dimmed = entry.isLate
        let gradient = pct >= 100
            ? LinearGradient(colors: [.red], startPoint: .top, endPoint: .bottom)
            : GaugeColorResolver.gradient(
                mode: GaugeColorResolver.mode(smartColorEnabled: WidgetTheme.smartColorEnabled, windowDuration: window.windowDuration),
                utilization: pct, resetDate: window.resetDate, windowDuration: window.windowDuration,
                theme: WidgetTheme.theme, thresholds: WidgetTheme.thresholds,
                pacingMargin: entry.pacingMargin, now: entry.date,
                profile: WidgetTheme.smartColorProfile, startPoint: .topLeading, endPoint: .bottomTrailing
            )
        let label = window.title ?? window.label
        return VStack(spacing: 4) {
            ZStack {
                Circle().stroke(.white.opacity(0.08), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: CGFloat(min(max(pct, 0), 100)) / 100)
                    .stroke(gradient, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .opacity(dimmed ? 0.45 : 1)
                Text("\(pct)%")
                    .font(.system(size: family == .systemSmall ? 20 : 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(textColor.opacity(dimmed ? 0.6 : 1))
            }
            .frame(width: family == .systemSmall ? 64 : 50, height: family == .systemSmall ? 64 : 50)
            Text(verbatim: label)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(textColor.opacity(0.85))
                .lineLimit(1)
            if window.resetDate != nil {
                Text(window.relativeReset)
                    .font(DS.Typography.countdown(10))
                    .foregroundStyle(textColor.opacity(0.45))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.name) \(label)")
        .accessibilityValue("\(pct)%")
    }
}
