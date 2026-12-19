import Foundation

enum PacingZone: String, Equatable {
    case chill    // safely below the ideal pace
    case onTrack  // within ±margin of the ideal pace
    case warning  // running ahead by more than the margin but below the hot threshold
    case hot      // running ahead by more than 2x the margin
}

/// Which set of pacing quips a window draws its message from. Short windows get
/// the sprint-flavoured copy, long ones the marathon-flavoured copy. Decoupled
/// from `PacingBucket` so provider-neutral windows (Codex) can pick a pool
/// without inventing a fake bucket.
enum PacingMessagePool {
    case session
    case weekly
    /// A day-long window: "Easy day", "Steady day".
    case daily
    /// A month-long window: "Steady month", "Easy month".
    case monthly
}

enum PacingBucket: String, CaseIterable {
    case fiveHour
    case sevenDay
    case sonnet
    case fable

    var periodDuration: TimeInterval {
        switch self {
        case .fiveHour: return 5 * 3600
        case .sevenDay, .sonnet, .fable: return 7 * 24 * 3600
        }
    }

    var metricID: MetricID {
        switch self {
        case .fiveHour: return .fiveHour
        case .sevenDay: return .sevenDay
        case .sonnet: return .sonnet
        case .fable: return .fable
        }
    }
}

struct PacingResult: Equatable {
    let delta: Double
    let expectedUsage: Double
    let actualUsage: Double
    let zone: PacingZone
    let message: String
    let resetDate: Date?
    /// When (in real calendar time) the steady-pace line catches up to the
    /// current usage, i.e. the delta returns to 0 if the user stops now (#245).
    /// nil when already at/under pace (delta <= 0) or there is no window.
    /// Honors the workweek schedule: off time is not counted, so the date lands
    /// on the next active moment when pacing is schedule-adjusted.
    let coolingDate: Date?

    init(
        delta: Double,
        expectedUsage: Double,
        actualUsage: Double,
        zone: PacingZone,
        message: String,
        resetDate: Date?,
        coolingDate: Date? = nil
    ) {
        self.delta = delta
        self.expectedUsage = expectedUsage
        self.actualUsage = actualUsage
        self.zone = zone
        self.message = message
        self.resetDate = resetDate
        self.coolingDate = coolingDate
    }
}

/// One dated utilization reading, accumulated over a reset window so the hero
/// pacing graph can draw the *real* cumulative trajectory (the "hockey stick"
/// #240 asked for) instead of a single straight origin->now segment. Persisted
/// app-side; the buffering/windowing lives in `PacingSampleBuffer`.
struct PacingSample: Codable, Equatable {
    let date: Date
    /// Whole-window utilization percentage (0...100) at `date`.
    let utilization: Double
}

/// A sampled point mapped into the hero graph's chart coordinates: `expected`
/// is the elapsed fraction of the window (x, 0...100), `actual` the utilization
/// at that moment (y, 0...100).
struct PacingTrajectoryPoint: Equatable {
    let expected: Double
    let actual: Double
}

/// Workweek pacing configuration. When `enabled`, the pacing "expected" line
/// only advances over the user's active days (Gregorian weekday numbers, 1=Sun
/// ... 7=Sat), so off-days (weekends by default) don't push the expected pace
/// forward - a Mon-Fri user no longer looks "hot" just because the calendar
/// week elapsed while they rested. Disabled = every day counts (classic rolling
/// window). Applies to the 7-day buckets only; the 5h session is an
/// intraday window and is never schedule-adjusted.
struct PacingSchedule: Equatable, Sendable {
    var enabled: Bool
    /// Gregorian weekday numbers considered active (1=Sunday ... 7=Saturday).
    var activeDays: Set<Int>
    /// When true, the active days are further narrowed to `[startHour, endHour)`
    /// in local time - the off-hours of an active day don't advance the pace
    /// either. Same hours apply to every active day (no per-day schedules).
    var hoursEnabled: Bool = false
    var startHour: Int = 9
    var endHour: Int = 18

    static let allDays: Set<Int> = [1, 2, 3, 4, 5, 6, 7]
    /// Monday through Friday - the default selection when the user enables it.
    static let workweek: Set<Int> = [2, 3, 4, 5, 6]
    /// Classic behaviour: feature off, every day counts.
    static let rolling = PacingSchedule(enabled: false, activeDays: workweek)

    static let defaultStartHour = 9
    static let defaultEndHour = 18
    /// Canonical first-launch / fallback schedule, shared by SettingsStore and
    /// SharedFileService so the three default sites can never drift: feature off
    /// (rolling), Mon-Fri active days, full days, 9-18 hours.
    static let `default` = PacingSchedule(
        enabled: false,
        activeDays: workweek,
        hoursEnabled: false,
        startHour: defaultStartHour,
        endHour: defaultEndHour
    )

    /// Days the calculator actually uses. Falls back to all seven days when the
    /// feature is off or the selection is empty - the empty-set guard keeps the
    /// active-seconds denominator from ever hitting zero.
    var effectiveActiveDays: Set<Int> {
        guard enabled, !activeDays.isEmpty else { return Self.allDays }
        return activeDays
    }

    /// Active-hours window `(start, end)` in 24h local time, or nil for full
    /// days. nil whenever the feature is off, hours are off, or the range is
    /// degenerate (so the calculator never divides by an empty window).
    var effectiveHours: (start: Int, end: Int)? {
        guard enabled, hoursEnabled, endHour > startHour else { return nil }
        return (startHour, endHour)
    }

    /// True when the schedule meaningfully restricts time - at least one day
    /// excluded OR the hours narrowed. Drives the workweek badge + off hatch.
    var isActive: Bool {
        guard enabled, !activeDays.isEmpty else { return false }
        return activeDays.count < 7 || effectiveHours != nil
    }

    /// Whether `date` is outside the active time - an excluded day, or an off
    /// hour of an active day. False unless active. Drives the "resting" badge
    /// variant + the muted pace marker.
    func isOffDay(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard isActive else { return false }
        if !effectiveActiveDays.contains(calendar.component(.weekday, from: date)) { return true }
        if let h = effectiveHours {
            let hour = calendar.component(.hour, from: date)
            if hour < h.start || hour >= h.end { return true }
        }
        return false
    }

    /// Off-time spans within the window `[resetDate - period, resetDate]`, as
    /// x-fractions (0...1), computed as the complement of the active intervals so
    /// it honors both excluded days and off-hours. Empty unless active.
    func offDayRanges(resetDate: Date, period: TimeInterval = 7 * 24 * 3600, calendar: Calendar = .current) -> [ClosedRange<Double>] {
        guard isActive else { return [] }
        let windowStart = resetDate.addingTimeInterval(-period)
        let active = PacingCalculator.activeIntervals(
            from: windowStart, to: resetDate,
            activeDays: effectiveActiveDays, hours: effectiveHours, calendar: calendar
        )
        func frac(_ d: Date) -> Double { min(max(d.timeIntervalSince(windowStart) / period, 0), 1) }
        var ranges: [ClosedRange<Double>] = []
        var prevEnd = windowStart
        for iv in active {
            if iv.start > prevEnd {
                let lo = frac(prevEnd), hi = frac(iv.start)
                if hi > lo { ranges.append(lo...hi) }
            }
            if iv.end > prevEnd { prevEnd = iv.end }
        }
        if prevEnd < resetDate {
            let lo = frac(prevEnd), hi = frac(resetDate)
            if hi > lo { ranges.append(lo...hi) }
        }
        return ranges
    }

    /// Linear calendar-time x-fraction (0...1) of `now` within the window
    /// `[resetDate - period, resetDate]`. Same coordinate space as
    /// `offDayRanges`, so a "now" marker drawn at this fraction always sits on
    /// the correct solid (active) / dashed (off) segment. This is deliberately
    /// NOT `expectedUsage`: that is an active-time fraction (off-days compressed
    /// out) driving the delta/zone math, and using it to place the marker is the
    /// bug behind #194: on a restricted schedule the two spaces diverge, so the
    /// marker drifts onto a hatched off-day segment while `now` is an active day.
    func nowFraction(resetDate: Date, now: Date = Date(), period: TimeInterval = 7 * 24 * 3600) -> Double {
        let windowStart = resetDate.addingTimeInterval(-period)
        return min(max(now.timeIntervalSince(windowStart) / period, 0), 1)
    }
}
