import Foundation

enum PacingCalculator {
    /// Messages cycle through 3 variants per zone, picked deterministically from
    /// the absolute delta so the same metric does not flip wording on every refresh.
    /// Two surface families: short (5h session, sprint feel) and long (weekly,
    /// marathon feel). Per-model weekly buckets (Fable, Sonnet when present) reuse the long set.
    private static let sessionMessages: [PacingZone: [String]] = [
        .chill:   ["pacing.session.chill.1", "pacing.session.chill.2", "pacing.session.chill.3"],
        .onTrack: ["pacing.session.ontrack.1", "pacing.session.ontrack.2", "pacing.session.ontrack.3"],
        .warning: ["pacing.session.warning.1", "pacing.session.warning.2", "pacing.session.warning.3"],
        .hot:     ["pacing.session.hot.1", "pacing.session.hot.2", "pacing.session.hot.3"],
    ]
    private static let weeklyMessages: [PacingZone: [String]] = [
        .chill:   ["pacing.weekly.chill.1", "pacing.weekly.chill.2", "pacing.weekly.chill.3"],
        .onTrack: ["pacing.weekly.ontrack.1", "pacing.weekly.ontrack.2", "pacing.weekly.ontrack.3"],
        .warning: ["pacing.weekly.warning.1", "pacing.weekly.warning.2", "pacing.weekly.warning.3"],
        .hot:     ["pacing.weekly.hot.1", "pacing.weekly.hot.2", "pacing.weekly.hot.3"],
    ]

    private static let dailyMessages: [PacingZone: [String]] = [
        .chill:   ["pacing.daily.chill.1", "pacing.daily.chill.2", "pacing.daily.chill.3"],
        .onTrack: ["pacing.daily.ontrack.1", "pacing.daily.ontrack.2", "pacing.daily.ontrack.3"],
        .warning: ["pacing.daily.warning.1", "pacing.daily.warning.2", "pacing.daily.warning.3"],
        .hot:     ["pacing.daily.hot.1", "pacing.daily.hot.2", "pacing.daily.hot.3"],
    ]
    private static let monthlyMessages: [PacingZone: [String]] = [
        .chill:   ["pacing.monthly.chill.1", "pacing.monthly.chill.2", "pacing.monthly.chill.3"],
        .onTrack: ["pacing.monthly.ontrack.1", "pacing.monthly.ontrack.2", "pacing.monthly.ontrack.3"],
        .warning: ["pacing.monthly.warning.1", "pacing.monthly.warning.2", "pacing.monthly.warning.3"],
        .hot:     ["pacing.monthly.hot.1", "pacing.monthly.hot.2", "pacing.monthly.hot.3"],
    ]

    /// The message keys of a pool, per zone.
    static func messageKeys(_ pool: PacingMessagePool) -> [PacingZone: [String]] {
        switch pool {
        case .session: return sessionMessages
        case .weekly: return weeklyMessages
        case .daily: return dailyMessages
        case .monthly: return monthlyMessages
        }
    }

    static func calculate(from usage: UsageResponse, margin: Double = 10, now: Date = Date(), activeDays: Set<Int> = PacingSchedule.allDays, activeHours: (start: Int, end: Int)? = nil) -> PacingResult? {
        calculate(from: usage, bucket: .sevenDay, margin: margin, now: now, activeDays: activeDays, activeHours: activeHours)
    }

    static func calculate(from usage: UsageResponse, bucket: PacingBucket, margin: Double = 10, now: Date = Date(), activeDays: Set<Int> = PacingSchedule.allDays, activeHours: (start: Int, end: Int)? = nil) -> PacingResult? {
        let usageBucket: UsageBucket?
        switch bucket {
        case .fiveHour: usageBucket = usage.fiveHour
        case .sevenDay: usageBucket = usage.sevenDay
        case .sonnet: usageBucket = usage.sevenDaySonnet
        case .fable: usageBucket = usage.sevenDayFable
        }
        return calculateForBucket(usageBucket, bucket: bucket, margin: margin, now: now, activeDays: activeDays, activeHours: activeHours)
    }

    static func calculateAll(from usage: UsageResponse, margin: Double = 10, now: Date = Date(), activeDays: Set<Int> = PacingSchedule.allDays, activeHours: (start: Int, end: Int)? = nil) -> [PacingBucket: PacingResult] {
        var results: [PacingBucket: PacingResult] = [:]
        for bucket in PacingBucket.allCases {
            if let result = calculate(from: usage, bucket: bucket, margin: margin, now: now, activeDays: activeDays, activeHours: activeHours) {
                results[bucket] = result
            }
        }
        return results
    }

    /// Active sub-intervals within `[from, to]`: the day-sized segments that fall
    /// on an active weekday, clipped to the active hours window when `hours` is
    /// set. `activeDays` uses Gregorian weekday numbers (1=Sunday ... 7=Saturday);
    /// `hours` is `(start, end)` in 24h local time (end == 24 means midnight).
    /// Hour bounds are resolved with `date(bySettingHour:)` so DST days (23h/25h)
    /// stay correct. Single source of truth for both `activeSeconds` and the
    /// off-time hatch ranges.
    static func activeIntervals(from: Date, to: Date, activeDays: Set<Int>, hours: (start: Int, end: Int)? = nil, calendar: Calendar = .current) -> [(start: Date, end: Date)] {
        guard to > from else { return [] }
        var out: [(start: Date, end: Date)] = []
        var cursor = from
        // A 7-day window spans ~8 day-segments; the cap is a defensive backstop.
        var guardCount = 0
        while cursor < to && guardCount < 400 {
            guardCount += 1
            let dayStart = calendar.startOfDay(for: cursor)
            let nextMidnight = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? to
            let segmentEnd = min(nextMidnight, to)
            if activeDays.contains(calendar.component(.weekday, from: cursor)) {
                if let hours {
                    let hStart = calendar.date(bySettingHour: hours.start, minute: 0, second: 0, of: dayStart) ?? dayStart
                    let hEnd = hours.end >= 24
                        ? nextMidnight
                        : (calendar.date(bySettingHour: hours.end, minute: 0, second: 0, of: dayStart) ?? nextMidnight)
                    let lo = max(cursor, hStart)
                    let hi = min(segmentEnd, hEnd)
                    if hi > lo { out.append((lo, hi)) }
                } else {
                    out.append((cursor, segmentEnd))
                }
            }
            cursor = segmentEnd
        }
        return out
    }

    /// Total active seconds within `[from, to]` (sum of `activeIntervals`).
    static func activeSeconds(from: Date, to: Date, activeDays: Set<Int>, hours: (start: Int, end: Int)? = nil, calendar: Calendar = .current) -> TimeInterval {
        activeIntervals(from: from, to: to, activeDays: activeDays, hours: hours, calendar: calendar)
            .reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
    }

    private static func calculateForBucket(_ usageBucket: UsageBucket?, bucket: PacingBucket, margin: Double = 10, now: Date = Date(), activeDays: Set<Int> = PacingSchedule.allDays, activeHours: (start: Int, end: Int)? = nil) -> PacingResult? {
        guard let usageBucket, let resetsAt = usageBucket.resetsAtDate else { return nil }
        return calculate(
            utilization: usageBucket.utilization,
            resetsAt: resetsAt,
            windowDuration: bucket.periodDuration,
            isIntraday: bucket == .fiveHour,
            messagePool: bucket == .fiveHour ? .session : .weekly,
            margin: margin,
            now: now,
            activeDays: activeDays,
            activeHours: activeHours
        )
    }

    /// Provider-neutral pacing for one rolling window. Takes the raw numbers
    /// instead of a `PacingBucket` so non-Anthropic windows (Codex's 5h/weekly
    /// quotas, whose duration comes from the API rather than a fixed enum) go
    /// through the exact same maths as the Claude buckets.
    ///
    /// `isIntraday` marks a window short enough that a workweek schedule makes
    /// no sense for it (the 5h session): it always measures elapsed time on the
    /// calendar clock, never on active days/hours.
    static func calculate(
        utilization: Double,
        resetsAt: Date,
        windowDuration: TimeInterval,
        isIntraday: Bool,
        messagePool: PacingMessagePool,
        margin: Double = 10,
        now: Date = Date(),
        activeDays: Set<Int> = PacingSchedule.allDays,
        activeHours: (start: Int, end: Int)? = nil
    ) -> PacingResult? {
        guard windowDuration > 0 else { return nil }

        let duration = windowDuration
        let startOfPeriod = resetsAt.addingTimeInterval(-duration)

        let clampedElapsed: Double
        // The 5h session is an intraday window (never schedule-adjusted), and a
        // full 7-day set with no hour restriction is identical to the classic
        // calc - keep the cheap path for both. Otherwise measure elapsed over the
        // active days/hours only, so off time doesn't advance the expected pace.
        let isFullWindow = activeDays.count >= 7 && activeHours == nil
        if isIntraday || isFullWindow {
            let elapsed = now.timeIntervalSince(startOfPeriod) / duration
            clampedElapsed = min(max(elapsed, 0), 1)
        } else {
            let total = activeSeconds(from: startOfPeriod, to: resetsAt, activeDays: activeDays, hours: activeHours)
            let elapsedEnd = min(max(now, startOfPeriod), resetsAt)
            let elapsed = activeSeconds(from: startOfPeriod, to: elapsedEnd, activeDays: activeDays, hours: activeHours)
            clampedElapsed = total > 0 ? min(max(elapsed / total, 0), 1) : 0
        }

        let expectedUsage = clampedElapsed * 100
        let delta = utilization - expectedUsage

        // 4-zone pacing -> chill / onTrack (within ±margin) / warning (margin..2*margin)
        // / hot (>2*margin). The pacingMargin slider drives both thresholds so a
        // single user-facing setting controls the whole sensitivity curve.
        let zone: PacingZone
        if delta < -margin {
            zone = .chill
        } else if delta <= margin {
            zone = .onTrack
        } else if delta <= margin * 2 {
            zone = .warning
        } else {
            zone = .hot
        }

        let pool = messageKeys(messagePool)[zone] ?? []
        let index = pool.isEmpty ? 0 : abs(Int(delta)) % pool.count
        let messageKey = pool.isEmpty ? "" : pool[index]
        let message = messageKey.isEmpty ? "" : String(localized: String.LocalizationValue(messageKey))

        let coolingDate = coolingDate(
            delta: delta, now: now, startOfPeriod: startOfPeriod, resetsAt: resetsAt,
            duration: duration, usesCalendarTime: isIntraday || isFullWindow,
            activeDays: activeDays, activeHours: activeHours
        )

        return PacingResult(
            delta: delta,
            expectedUsage: expectedUsage,
            actualUsage: utilization,
            zone: zone,
            message: message,
            resetDate: resetsAt,
            coolingDate: coolingDate
        )
    }

    /// When the steady-pace line catches up to current usage (delta -> 0) if the
    /// user stops now (#245). nil when at/under pace. The delta must be regained
    /// in units of *expected pace*, which advances at `100/duration` per real
    /// second in the rolling case, or only during active time under a workweek
    /// schedule - so the workweek case walks the active intervals and lands the
    /// date on real calendar time (including any off-time it has to wait out).
    /// Always <= resetsAt: at reset the expected pace is 100% >= usage, so the
    /// crossing necessarily happens within the window.
    private static func coolingDate(
        delta: Double, now: Date, startOfPeriod: Date, resetsAt: Date,
        duration: TimeInterval, usesCalendarTime: Bool,
        activeDays: Set<Int>, activeHours: (start: Int, end: Int)?
    ) -> Date? {
        guard delta > 0 else { return nil }
        if usesCalendarTime {
            let secondsNeeded = (delta / 100) * duration
            return min(now.addingTimeInterval(secondsNeeded), resetsAt)
        }
        let totalActive = activeSeconds(from: startOfPeriod, to: resetsAt, activeDays: activeDays, hours: activeHours)
        guard totalActive > 0 else { return nil }
        var needed = (delta / 100) * totalActive
        for iv in activeIntervals(from: now, to: resetsAt, activeDays: activeDays, hours: activeHours) {
            let len = iv.end.timeIntervalSince(iv.start)
            if needed <= len { return iv.start.addingTimeInterval(needed) }
            needed -= len
        }
        return resetsAt
    }
}
