import Foundation

/// How often a provider's usage window comes back, derived from its duration
/// rather than from its position in a payload or its name.
///
/// The provider-neutral successor of `CodexWindowKind`. Its `session` and
/// `weekly` bands are Codex's, to the second, so a window classified here and
/// there always lands in the same place: Codex can move onto this type without
/// a single window changing label, order, pacing or notification cadence.
/// `daily` and `monthly` are carved out of what Codex calls `other`, for the
/// providers that meter by day (Gemini) or by billing month (Copilot).
enum WindowCadence: String, Codable, CaseIterable, Sendable {
    /// Short rolling window, up to 6 h (5 h on every Codex plan seen so far).
    case session
    /// About one day, DST days included.
    case daily
    /// About one week (Codex's 7-day window).
    case weekly
    /// About one month, calendar months of any length included.
    case monthly
    /// Any other length (12 h, 3 days, a year) or an unknown one. Still drawn,
    /// with a duration-derived label, so a new backend window never vanishes.
    case other

    /// Session and weekly are `CodexWindowKind.classify` exactly: wide around
    /// 5 h and 7 days so a backend tweak does not flip them, and the weekly band
    /// closed on both sides because a 30-day window is not a week. The daily
    /// band (20 h to 30 h) covers 23 h and 25 h DST days; the monthly band
    /// (25 to 35 days) covers a 28-day February and a 31-day month. Neither
    /// overlaps the other bands, so the order of the checks does not matter.
    static func classify(seconds: Int) -> WindowCadence {
        if seconds <= 0 { return .other }
        if seconds <= 6 * 3600 { return .session }
        if (20 * 3600)...(30 * 3600) ~= seconds { return .daily }
        if (5 * 86_400)...(10 * 86_400) ~= seconds { return .weekly }
        if (25 * 86_400)...(35 * 86_400) ~= seconds { return .monthly }
        return .other
    }

    static func classify(duration: TimeInterval) -> WindowCadence {
        classify(seconds: Int(duration))
    }

    /// Short label for gauges and tiles: "5h", "Weekly", "12h", "30d". Only
    /// weekly gets a word; every other cadence names its duration, which is
    /// what Codex shows today for its 5 h and "other" windows. A daily or
    /// monthly word would be a visible change for a Codex 30-day window, so it
    /// waits for the screens that need it.
    func label(for duration: TimeInterval) -> String {
        switch self {
        case .weekly:
            return String(localized: "window.weekly")
        case .session, .daily, .monthly, .other:
            let seconds = Int(duration)
            guard seconds > 0 else { return String(localized: "window.unknown") }
            if seconds % 86_400 == 0, seconds >= 86_400 { return "\(seconds / 86_400)d" }
            if seconds >= 3600 { return "\(seconds / 3600)h" }
            return "\(max(1, seconds / 60))min"
        }
    }

    /// The glance card's name for the window: the same word Claude's card uses
    /// for the same window, so two providers' cards read as one design.
    func heroLabel(for duration: TimeInterval) -> String {
        switch self {
        case .session: return String(localized: "dashboard.hero.window.session")
        case .weekly: return String(localized: "dashboard.hero.window.weekly")
        case .daily, .monthly, .other: return label(for: duration)
        }
    }

    /// Whether pacing measures on the calendar clock rather than the workweek
    /// schedule. Only the session window does, as Claude's 5 h bucket and
    /// Codex's session window do. A daily window follows the schedule like
    /// Codex's "other" windows today; revisit with the first daily provider.
    var isIntraday: Bool { self == .session }

    /// Which pacing quip family the window draws from.
    var messagePool: PacingMessagePool { self == .session ? .session : .weekly }

    /// The same, with a family of its own for a day and a month ("Steady
    /// month" rather than a week's words). Codex keeps the week's for its
    /// daily and monthly windows, as `DashboardWindowWords` keeps its "30d".
    func messagePool(worded: Bool) -> PacingMessagePool {
        guard worded else { return messagePool }
        switch self {
        case .session: return .session
        case .daily: return .daily
        case .monthly: return .monthly
        case .weekly, .other: return .weekly
        }
    }

    /// Sort rank: session, then weekly, then everything else by duration. Daily
    /// and monthly share the last rank on purpose: that is where Codex puts a
    /// 24 h or 30-day window today, and the resolver must order Codex's windows
    /// exactly as `CodexWindowResolver` does.
    var displayOrder: Int {
        switch self {
        case .session: return 0
        case .weekly: return 1
        case .daily, .monthly, .other: return 2
        }
    }
}
