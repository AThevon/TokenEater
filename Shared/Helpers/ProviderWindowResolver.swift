import Foundation

/// Turns a provider's raw windows into ordered, formatted snapshots, for any
/// provider.
///
/// The generalisation of `CodexWindowResolver`, with the same choices: a
/// session window reads as a countdown and every other one as a weekday and
/// time, pacing runs on the calendar clock only for the session window, and
/// the order is session, weekly, then the rest by duration. Fed a payload
/// adapted from Codex, it gives exactly the windows `CodexWindowResolver`
/// gives; the tests hold that, so Codex can move onto it without a change.
enum ProviderWindowResolver {

    /// The account-wide windows of a payload, sorted. Model and additional
    /// pools are left out, as `CodexWindowResolver` leaves out Codex's
    /// `additional_rate_limits`: they are not the provider's own gauges.
    ///
    /// - Parameters:
    ///   - keepOrder: the payload's order instead, for a provider whose order
    ///     means something (`ProviderWindowPolicy.classifiedAsListed`).
    ///   - wordedPools: daily and monthly windows draw their pacing message
    ///     from their own families (`WindowCadence.messagePool(worded:)`);
    ///     every provider but Codex (`DashboardWindowWords.applies`).
    static func windows(
        in payload: ProviderPayload,
        margin: Double = 10,
        schedule: PacingSchedule = .rolling,
        now: Date = Date(),
        keepOrder: Bool = false,
        wordedPools: Bool = false
    ) -> [ProviderWindowSnapshot] {
        windows(payload.accountWideWindows, margin: margin, schedule: schedule, now: now,
                keepOrder: keepOrder, wordedPools: wordedPools)
    }

    /// Any list of windows (one model's pool, say), sorted the same way.
    static func windows(
        _ windows: [ProviderWindow],
        margin: Double = 10,
        schedule: PacingSchedule = .rolling,
        now: Date = Date(),
        keepOrder: Bool = false,
        wordedPools: Bool = false
    ) -> [ProviderWindowSnapshot] {
        let snapshots = windows.map {
            snapshot(for: $0, margin: margin, schedule: schedule, now: now, wordedPools: wordedPools)
        }
        guard !keepOrder else { return snapshots }
        return snapshots
            .sorted { lhs, rhs in
                if lhs.cadence.displayOrder != rhs.cadence.displayOrder {
                    return lhs.cadence.displayOrder < rhs.cadence.displayOrder
                }
                return lhs.windowDuration < rhs.windowDuration
            }
    }

    static func snapshot(
        for window: ProviderWindow,
        margin: Double = 10,
        schedule: PacingSchedule = .rolling,
        now: Date = Date(),
        wordedPools: Bool = false
    ) -> ProviderWindowSnapshot {
        let cadence = window.cadence
        let resetDate = window.resetsAt

        // A session reset is hours away and reads best as a countdown; anything
        // longer reads best as the day it lands on, like Claude's 7d bucket.
        let formatted = cadence == .session
            ? ResetCountdownFormatter.session(from: resetDate, now: now)
            : ResetCountdownFormatter.weekly(from: resetDate, now: now)

        let pacing: PacingResult? = resetDate.flatMap { reset in
            PacingCalculator.calculate(
                utilization: window.usedPercent,
                resetsAt: reset,
                windowDuration: window.duration,
                isIntraday: cadence.isIntraday,
                messagePool: cadence.messagePool(worded: wordedPools),
                margin: margin,
                now: now,
                activeDays: schedule.effectiveActiveDays,
                activeHours: schedule.effectiveHours
            )
        }

        return ProviderWindowSnapshot(
            id: window.id,
            title: window.title,
            cadence: cadence,
            pct: window.pct,
            utilization: window.usedPercent,
            resetDate: resetDate,
            windowDuration: window.duration,
            isIdle: window.isIdle,
            relativeReset: formatted.relative,
            absoluteReset: formatted.absolute,
            pacing: pacing
        )
    }
}
