import Foundation

/// One section of the All dashboard folded into a row: the session and week
/// used, the week's pace and the next reset. From three sections All shows
/// these rows instead of every section's cards, so the whole page fits on
/// one screen; a click opens a row's cards (`MonitoringColumns.usesRows`).
struct DashboardSectionSummary: Equatable {
    struct Window: Equatable {
        let pct: Int
        let resetDate: Date?
        let duration: TimeInterval
        /// The countdown as the section's own cards write it ("2h11").
        let resetText: String
    }

    var session: Window?
    var weekly: Window?
    /// The week's pace, or the session's when the plan has no week. Nil while
    /// the numbers are kept from before a failure: a pace measured against a
    /// clock that kept running means nothing.
    var pace: PacingResult?
    /// Set while the numbers are kept from before a failure: drawn greyed.
    var lastNumbersDate: Date?
    /// False for a login that never answered: every cell reads "--".
    var hasNumbers: Bool = true
    /// The section has something to say (an expired login, a network error):
    /// a mark on the row, the explanation once it is open.
    var hasProblem: Bool = false

    /// The countdown the row shows: the window that resets next.
    var nextReset: Window? {
        [session, weekly].compactMap { $0 }.min { lhs, rhs in
            (lhs.resetDate ?? .distantFuture) < (rhs.resetDate ?? .distantFuture)
        }
    }

    @MainActor
    static func claude(_ store: UsageStore) -> DashboardSectionSummary {
        let usage = store.lastUsage
        let session = store.hasSessionWindow
            ? Window(pct: store.fiveHourPct, resetDate: usage?.fiveHour?.resetsAtDate,
                     duration: 5 * 3600, resetText: store.fiveHourReset)
            : nil
        let weekly = Window(pct: store.sevenDayPct, resetDate: usage?.sevenDay?.resetsAtDate,
                            duration: 7 * 86_400, resetText: store.sevenDayReset)
        let live = store.lastNumbersDate == nil && !store.hasNoNumbers
        return DashboardSectionSummary(
            session: session,
            weekly: weekly,
            pace: live ? (store.pacingResult ?? store.fiveHourPacing) : nil,
            lastNumbersDate: store.lastNumbersDate,
            hasNumbers: !store.hasNoNumbers,
            hasProblem: store.errorState != .none
        )
    }

    static func codex(
        windows: [CodexWindowSnapshot],
        lastNumbersDate: Date?,
        hasNumbers: Bool,
        hasProblem: Bool
    ) -> DashboardSectionSummary {
        func window(_ snapshot: CodexWindowSnapshot?) -> Window? {
            snapshot.map {
                Window(pct: $0.pct, resetDate: $0.resetDate, duration: $0.windowDuration, resetText: $0.relativeReset)
            }
        }
        let session = windows.first { $0.kind == .session }
        let weekly = windows.first { $0.kind == .weekly }
        let live = lastNumbersDate == nil && hasNumbers
        return DashboardSectionSummary(
            session: window(session),
            weekly: window(weekly),
            pace: live ? (weekly?.pacing ?? session?.pacing) : nil,
            lastNumbersDate: lastNumbersDate,
            hasNumbers: hasNumbers,
            hasProblem: hasProblem
        )
    }
}
