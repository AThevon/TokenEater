import Foundation

// MARK: - Range

/// Time window the History view looks back over. The 24h view buckets by hour
/// so the chart still has 24 data points; everything else buckets by day.
enum HistoryRange: String, CaseIterable, Codable, Sendable {
    case twentyFourHours = "24h"
    case sevenDays = "7d"
    case thirtyDays = "30d"
    case ninetyDays = "90d"

    var labelKey: String {
        "history.range.\(rawValue)"
    }

    /// Number of seconds covered by the range.
    var seconds: TimeInterval {
        switch self {
        case .twentyFourHours: return 24 * 3600
        case .sevenDays:       return 7 * 86_400
        case .thirtyDays:      return 30 * 86_400
        case .ninetyDays:      return 90 * 86_400
        }
    }

    /// True when the range is short enough to be displayed at hourly resolution.
    var isHourly: Bool { self == .twentyFourHours }

    /// Bucket size used when aggregating raw events. The cache stores hourly
    /// counts as well, so daily ranges simply roll up multiple hourly buckets.
    var bucketSeconds: TimeInterval {
        isHourly ? 3600 : 86_400
    }
}

// MARK: - Model classification

/// Coarse model identity used for chart colouring + filter chips. Fable is the
/// Mythos-class tier above Opus and gets its own family; Opus 5.5/5/4.8/4.7/4.6
/// and Sonnet 5.5/5 are kept distinct (the user might run several
/// back-to-back), Fable, Haiku and pre-5 Sonnet collapse all their versions,
/// anything unrecognised lands in `.other`.
struct ModelKind: RawRepresentable, CaseIterable, Codable, Hashable, Sendable {
    let rawValue: String

    static let fable = Self(rawValue: "fable")
    static let opus55 = Self(rawValue: "opus55")
    static let opus5 = Self(rawValue: "opus5")
    static let opus48 = Self(rawValue: "opus48")
    static let opus47 = Self(rawValue: "opus47")
    static let opus46 = Self(rawValue: "opus46")
    static let sonnet55 = Self(rawValue: "sonnet55")
    static let sonnet5 = Self(rawValue: "sonnet5")
    static let sonnet = Self(rawValue: "sonnet")
    static let haiku = Self(rawValue: "haiku")
    static let other = Self(rawValue: "other")
    static let allCases: [Self] = [
        .fable, .opus55, .opus5, .opus48, .opus47, .opus46, .sonnet55, .sonnet5, .sonnet, .haiku, .other,
    ]

    /// The provider whose model this is. Claude's kinds are bare names
    /// (`opus55`); every other provider's are `<id>:<model>`, the way Codex's
    /// have always been written (`codex:gpt-6`), so a bucket's models say
    /// whose they are without a field of their own.
    var provider: ProviderID { ModelKind.provider(ofRawValue: rawValue) }

    var isCodex: Bool { provider == .codex }

    /// A model of a provider other than Claude, as its history parser records it.
    static func model(_ model: String, of provider: ProviderID) -> Self {
        Self(rawValue: provider.rawValue + ":" + model)
    }

    static func codex(model: String) -> Self {
        .model(model, of: .codex)
    }

    /// The `<id>` of an `<id>:<model>` raw value, Claude for anything else
    /// (a bare name, or a prefix that is not a provider id).
    static func provider(ofRawValue rawValue: String) -> ProviderID {
        guard let colon = rawValue.firstIndex(of: ":"),
              let id = ProviderID(rawValue: String(rawValue[..<colon])) else { return .claude }
        return id
    }

    /// The model name after the provider prefix (`gpt-6` of `codex:gpt-6`).
    static func modelName(ofRawValue rawValue: String) -> String {
        guard let colon = rawValue.firstIndex(of: ":") else { return rawValue }
        return String(rawValue[rawValue.index(after: colon)...])
    }

    init(rawValue: String) { self.rawValue = rawValue }

    init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    init(rawModel: String) {
        let lower = rawModel.lowercased()
        if lower.contains("fable") {
            // Every Fable release ("claude-fable-5", "claude-fable-5-1", any
            // future minor) maps to the single Fable kind.
            self = .fable
        } else if lower.contains("opus-5-5") || lower.contains("opus-5.5") {
            // Checked before the plain "opus-5" below, which it contains.
            self = .opus55
        } else if lower.contains("opus-5") || lower.contains("opus-4-8") || lower.contains("opus-4.8") {
            // Claude 5 shipped without a minor suffix ("claude-opus-5"), so a
            // plain "opus-5" check is enough and cannot collide with the 4.x
            // checks below ("opus-4-5" does not contain "opus-5") (#259). A
            // 5.x minor without its own case above lands here too.
            self = lower.contains("opus-5") ? .opus5 : .opus48
        } else if lower.contains("opus-4-7") || lower.contains("opus-4.7") {
            self = .opus47
        } else if lower.contains("opus-4-6") || lower.contains("opus-4.6") {
            self = .opus46
        } else if lower.contains("opus-4") {
            // A 4.x minor without an explicit case above stays in its own
            // generation instead of inflating a Claude 5 bucket.
            self = .opus48
        } else if lower.contains("opus") {
            // Bare "opus" alias and any unversioned Opus string map to the
            // current shipping version. Future versions need their own
            // explicit case above to get a distinct label and color.
            self = .opus55
        } else if lower.contains("sonnet-5-5") || lower.contains("sonnet-5.5") {
            self = .sonnet55
        } else if lower.contains("sonnet-5") {
            self = .sonnet5
        } else if lower.contains("sonnet") {
            self = .sonnet
        } else if lower.contains("haiku") {
            self = .haiku
        } else {
            self = .other
        }
    }

    var displayName: String {
        switch self {
        // One kind covers every Fable release, so the label names no version
        // (Haiku and pre-5 Sonnet work the same way).
        case .fable:    return "Fable"
        case .opus55:   return "Opus 5.5"
        case .opus5:    return "Opus 5"
        case .opus48:   return "Opus 4.8"
        case .opus47:   return "Opus 4.7"
        case .opus46:   return "Opus 4.6"
        case .sonnet55: return "Sonnet 5.5"
        case .sonnet5:  return "Sonnet 5"
        case .sonnet:   return "Sonnet"
        case .haiku:    return "Haiku"
        default:        return provider != .claude ? family.displayName : "Other"
        }
    }

    /// Family used by the filter chips. Opus 5.5, 5, 4.8, 4.7 and 4.6 fold
    /// into `.opus` since users typically think "Opus" not "Opus 5.5 vs 5";
    /// Sonnet 5.5 and 5 fold into `.sonnet` the same way. Fable is its own
    /// family (no minor-version split yet).
    var family: ModelFamily {
        switch self {
        case .fable:                                     return .fable
        case .opus55, .opus5, .opus48, .opus47, .opus46: return .opus
        case .sonnet55, .sonnet5, .sonnet:               return .sonnet
        case .haiku:                                     return .haiku
        // Another provider's models are each their own family: the chips
        // name the model, the way Codex's always have.
        default:                                         return provider != .claude ? ModelFamily(rawValue: rawValue) : .other
        }
    }

    /// Stable order for chart stacking (`.other` stays on top as the catch-all).
    /// Fable sits with the Opus tier. Not a strict weight ordering; only the
    /// `stackOrderContainsEveryCase` test guards completeness (the array is not
    /// compiler-checked for missing cases).
    static var stackOrder: [ModelKind] {
        [.haiku, .opus46, .opus47, .opus48, .opus5, .opus55, .fable, .sonnet, .sonnet5, .sonnet55, .other]
    }
}

struct ModelFamily: RawRepresentable, CaseIterable, Codable, Hashable, Sendable {
    let rawValue: String

    static let fable = Self(rawValue: "fable")
    static let opus = Self(rawValue: "opus")
    static let sonnet = Self(rawValue: "sonnet")
    static let haiku = Self(rawValue: "haiku")
    static let other = Self(rawValue: "other")
    static let allCases: [Self] = [.fable, .opus, .sonnet, .haiku, .other]

    /// Claude for the five families above, the prefix's provider for a model
    /// of another one (see `ModelKind.provider`).
    var provider: ProviderID { ModelKind.provider(ofRawValue: rawValue) }

    var isCodex: Bool { provider == .codex }

    init(rawValue: String) { self.rawValue = rawValue }

    init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var displayName: String {
        switch self {
        case .fable:  return "Fable"
        case .opus:   return "Opus"
        case .sonnet: return "Sonnet"
        case .haiku:  return "Haiku"
        default:
            guard provider != .claude else { return "Other" }
            let model = ModelKind.modelName(ofRawValue: rawValue)
            guard !model.isEmpty else { return provider.displayName }
            // OpenAI writes its models "gpt-6"; the product says "GPT-6".
            return isCodex ? model.replacingOccurrences(of: "gpt-", with: "GPT-") : model
        }
    }
}

// MARK: - Filter

enum HistoryFilter: Hashable, Sendable {
    case all
    case family(ModelFamily)

    var isAll: Bool { if case .all = self { true } else { false } }
}

// MARK: - Stats tabs

/// Display modes of the History chart card. `tokens` is the original
/// stacked-by-model bar chart; the other tabs pivot the same buckets by
/// project ranking, session count over time, and cache efficiency (#248).
enum HistoryStatsTab: String, CaseIterable, Hashable, Sendable {
    case tokens
    case projects
    case sessions
    case cache

    var labelKey: String { "history.tab.\(rawValue)" }

    var icon: String {
        switch self {
        case .tokens:   return "chart.bar.fill"
        case .projects: return "folder.fill"
        case .sessions: return "circle.dashed"
        case .cache:    return "arrow.triangle.2.circlepath"
        }
    }
}

// MARK: - Aggregates

/// Per-bucket aggregate produced by `SessionHistoryService`. The bucket can be
/// either an hour (24h range) or a day (everything else); the consumer decides
/// based on the active `HistoryRange`.
struct HistoryBucket: Identifiable, Codable, Sendable {
    /// Bucket start instant, normalised to the calendar boundary (start of day
    /// or start of hour depending on resolution).
    let date: Date
    /// Token totals broken down by model so the chart can stack segments and
    /// the filter chips can sum a single family.
    var tokensByModel: [ModelKind: Int]
    /// Active tokens (uncached input + cache writes + output) per project path. Used for the "top
    /// project" chip and any future project drill-down.
    var tokensByProject: [String: Int]
    /// Distinct session count -> drives "avg / session" stat.
    var sessionsCount: Int
    /// Accumulated raw counters for cache hit rate calculation.
    var inputTokens: Int
    var outputTokens: Int
    var cacheReadTokens: Int
    var cacheCreateTokens: Int

    var id: Date { date }

    var totalActive: Int {
        tokensByModel.values.reduce(0, +)
    }

    var totalIncludingCache: Int {
        inputTokens + outputTokens + cacheReadTokens + cacheCreateTokens
    }

    var cachedTokens: Int {
        cacheReadTokens
    }

    /// Share of this bucket's traffic served from cache, 0...1. Zero when the
    /// bucket carried no tokens at all. Powers the Cache stats tab.
    var cacheHitRate: Double {
        let denom = totalIncludingCache
        return denom == 0 ? 0 : Double(cachedTokens) / Double(denom)
    }

    static let empty = HistoryBucket(
        date: .distantPast,
        tokensByModel: [:],
        tokensByProject: [:],
        sessionsCount: 0,
        inputTokens: 0,
        outputTokens: 0,
        cacheReadTokens: 0,
        cacheCreateTokens: 0
    )

    static func merging(_ lhs: HistoryBucket, _ rhs: HistoryBucket, date: Date) -> HistoryBucket {
        var byModel = lhs.tokensByModel
        for (k, v) in rhs.tokensByModel { byModel[k, default: 0] += v }
        var byProject = lhs.tokensByProject
        for (k, v) in rhs.tokensByProject { byProject[k, default: 0] += v }
        return HistoryBucket(
            date: date,
            tokensByModel: byModel,
            tokensByProject: byProject,
            sessionsCount: lhs.sessionsCount + rhs.sessionsCount,
            inputTokens: lhs.inputTokens + rhs.inputTokens,
            outputTokens: lhs.outputTokens + rhs.outputTokens,
            cacheReadTokens: lhs.cacheReadTokens + rhs.cacheReadTokens,
            cacheCreateTokens: lhs.cacheCreateTokens + rhs.cacheCreateTokens
        )
    }
}

// MARK: - Project breakdown

/// One row of the ranked project list behind the "Top project" chip. Tokens
/// are active tokens (uncached input + cache writes + output) summed over the visible range. Project
/// attribution is model-agnostic: the JSONL cache does not break projects
/// down per model, so the ranking always reflects all models regardless of
/// the active family filter.
struct ProjectTotal: Identifiable, Equatable, Sendable {
    /// The heaviest of `paths`, what the row's identity and tooltip use.
    let path: String
    let tokens: Int
    /// Every path counted under this project, heaviest first: one project
    /// can sit at `/Users/me/foo` on the Mac and at `/home/me/foo` on a
    /// machine whose transcripts an extra History folder brings in.
    let paths: [String]

    init(path: String, tokens: Int, paths: [String]? = nil) {
        self.path = path
        self.tokens = tokens
        self.paths = paths ?? [path]
    }

    var id: String { path }
    var name: String { Self.displayName(for: path) }

    /// The project's folder name, whichever machine wrote the path: a Mac's
    /// `/Users/me/foo`, a Linux box's `/home/me/foo` (an extra History
    /// folder synced from it) and Windows's `C:\Users\me\foo` all read `foo`.
    static func displayName(for path: String) -> String {
        let separators = CharacterSet(charactersIn: "/\\")
        let parts = path.components(separatedBy: separators).filter { !$0.isEmpty }
        return parts.last ?? path
    }
}

// MARK: - Summary

/// One-line snapshot of the visible range, used to fill the hero card and the
/// footer chips. Computed by `HistoryStore` from the current bucket array
/// after applying the model filter.
struct HistorySummary: Sendable {
    let totalActive: Int
    let totalCached: Int
    /// Active tokens of the equivalent previous period (e.g. `last 7d` -> the
    /// 7d before that), for the hero delta percentage.
    let previousPeriodActive: Int
    let heaviestBucket: HistoryBucket?
    let topModel: (kind: ModelKind, tokens: Int)?
    let topProject: (path: String, tokens: Int)?
    let sessionsCount: Int
    /// Input the models read fresh: uncached input plus cache writes, the
    /// input half of `totalActive`.
    var inputTokens: Int = 0
    /// Tokens the models wrote back, the other half of `totalActive`.
    var outputTokens: Int = 0
    /// Days (hours on the 24h range) the range covers so far, from its first
    /// bucket to now: a range that began yesterday is not averaged over 30.
    var periodCount: Int = 0

    var totalIncludingCache: Int { totalActive + totalCached }

    var cacheHitRate: Double {
        let denom = totalIncludingCache
        return denom == 0 ? 0 : Double(totalCached) / Double(denom)
    }

    var averagePerSession: Int {
        sessionsCount == 0 ? 0 : totalActive / sessionsCount
    }

    /// Active tokens per day (per hour on the 24h range).
    var averagePerPeriod: Int {
        periodCount == 0 ? 0 : totalActive / periodCount
    }

    /// Share of the active tokens that were input, 0...1, nil with no traffic.
    var inputShare: Double? {
        let total = inputTokens + outputTokens
        return total == 0 ? nil : Double(inputTokens) / Double(total)
    }

    /// Calendar days (hours on an hourly range) from the first bucket that
    /// carries tokens to `now`, both counted, capped by the range length.
    static func periodCount(of buckets: [HistoryBucket], range: HistoryRange, now: Date = Date(), calendar: Calendar = .current) -> Int {
        let cap = Int(range.seconds / range.bucketSeconds)
        guard let first = buckets.filter({ $0.totalActive > 0 }).map(\.date).min() else { return 0 }
        let component: Calendar.Component = range.isHourly ? .hour : .day
        let start = calendar.dateInterval(of: component, for: first)?.start ?? first
        let end = calendar.dateInterval(of: component, for: now)?.start ?? now
        let elapsed = calendar.dateComponents([component], from: start, to: end).value(for: component) ?? 0
        return min(max(elapsed + 1, 1), cap)
    }

    var deltaPercent: Double? {
        guard previousPeriodActive > 0 else { return nil }
        return (Double(totalActive) - Double(previousPeriodActive)) / Double(previousPeriodActive) * 100
    }

    static let empty = HistorySummary(
        totalActive: 0,
        totalCached: 0,
        previousPeriodActive: 0,
        heaviestBucket: nil,
        topModel: nil,
        topProject: nil,
        sessionsCount: 0
    )
}

// MARK: - Cache entry

/// Per-file cache entry persisted to disk. The aggregator skips re-parsing a
/// file when its mtime matches the cached value -> repeated opens of the
/// History view stay sub-100ms after the first scan.
struct HistoryFileCacheEntry: Codable, Sendable {
    let path: String
    let mtime: Date
    let buckets: [HistoryBucket]
    /// Distinct session ids seen in this file. Used by the merger to compute
    /// `sessionsCount` correctly when aggregating across files (one session
    /// might span multiple JSONL lines but the count is per session, not per
    /// line).
    let sessionIds: [String]
}

struct HistoryCache: Codable, Sendable {
    /// Schema version. Bump when the cache shape changes so old caches are
    /// thrown away cleanly instead of decoded into garbage.
    var version: Int
    var entries: [String: HistoryFileCacheEntry]

    /// v2: bumped so existing caches that bucketed `claude-fable-5` under
    /// `.other` (before Fable had its own `ModelKind`) are discarded and
    /// re-scanned, reclassifying Fable history immediately on update (#199).
    /// v3: same story for the Claude 5 generation: caches that bucketed
    /// `claude-opus-5` under `.opus48` and `claude-sonnet-5` under `.sonnet`
    /// must be re-scanned to pick up the new cases (#259, #261). Side effect,
    /// accepted: legacy rows whose JSONL says just "opus" relabel from
    /// Opus 4.8 to Opus 5 in the re-scan (the bare alias carries no era, and
    /// the fallback tracks the current shipping version by design).
    /// v4: active tokens started counting cache writes, so caches holding the
    /// old input + output totals are re-scanned.
    /// v5: the Claude 5.5 generation. Caches that bucketed `claude-opus-5-5`
    /// under `.opus5` and `claude-sonnet-5-5` under `.sonnet5` are re-scanned
    /// into the new `.opus55` / `.sonnet55` cases. Same accepted side effect
    /// as v3: bare "opus" rows relabel to the new current version, Opus 5.5.
    /// v6: Codex subagent rollouts were stored under their parent's session
    /// id, so all but one were dropped as duplicates (#356). They are
    /// re-scanned under their own id. The version is shared, so Claude's
    /// caches are rebuilt once too.
    /// v7: a Claude reply was counted once per content block line instead of
    /// once per reply (#358), so stored totals were too high.
    static let currentVersion = 7
    static let empty = HistoryCache(version: currentVersion, entries: [:])

    /// True when this cache was written by the current schema. The loader
    /// discards anything else so stale classifications are re-scanned.
    var isCurrentVersion: Bool { version == Self.currentVersion }
}
