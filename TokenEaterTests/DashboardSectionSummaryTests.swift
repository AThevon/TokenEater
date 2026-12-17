import Testing
import Foundation

@Suite("All dashboard rows")
struct DashboardSectionSummaryTests {

    private let now = Date()

    private func window(_ id: String, pct: Double, duration: TimeInterval, resetIn: TimeInterval, title: String? = nil) -> ProviderWindow {
        ProviderWindow(id: id, title: title, usedPercent: pct, resetsAt: now.addingTimeInterval(resetIn), duration: duration)
    }

    /// The row of Codex over these windows, built the way the dashboard
    /// builds it from Codex's store.
    private func codexRow(
        _ windows: [ProviderWindow],
        lastNumbersDate: Date? = nil,
        hasProblem: Bool = false
    ) -> DashboardSectionSummary {
        let snapshots = ProviderWindowResolver.windows(windows, now: now)
        return DashboardSectionSummary.provider(
            ProviderRegistry.codex,
            windows: snapshots,
            resolve: { ref in ref.map { $0.pick(from: snapshots) } ?? snapshots.first },
            lastNumbersDate: lastNumbersDate,
            hasNumbers: true,
            hasProblem: hasProblem
        )
    }

    @Test("Rows start at three sections, in All only")
    func rowsFromThree() {
        #expect(!MonitoringColumns.usesRows(mode: .all, sections: 1))
        #expect(!MonitoringColumns.usesRows(mode: .all, sections: 2))
        #expect(MonitoringColumns.usesRows(mode: .all, sections: 3))
        #expect(MonitoringColumns.usesRows(mode: .all, sections: 5))
        #expect(!MonitoringColumns.usesRows(mode: .claude, sections: 3))
        #expect(!MonitoringColumns.usesRows(mode: .codex, sections: 3))
    }

    @Test("A Codex row takes the session, the week and the week's pace")
    func codexRow() throws {
        let summary = codexRow([
            window("weekly", pct: 55, duration: 7 * 86_400, resetIn: 3 * 86_400),
            window("session", pct: 38, duration: 5 * 3600, resetIn: 2 * 3600),
        ])
        #expect(summary.cells.map(\.label) == [
            String(localized: "dashboard.row.session"),
            String(localized: "metric.weekly"),
        ])
        #expect(summary.cells.map(\.window?.pct) == [38, 55])
        // The week's pace, not the session's.
        let weekly = ProviderWindowResolver.snapshot(
            for: window("weekly", pct: 55, duration: 7 * 86_400, resetIn: 3 * 86_400), now: now
        )
        #expect(summary.pace != nil)
        #expect(summary.pace?.delta == weekly.pacing?.delta)
        // The countdown is the window that resets first.
        #expect(summary.nextReset?.pct == 38)
    }

    @Test("Kept numbers have no pace, a weekly-only plan keeps its empty session cell and falls back to its week")
    func staleAndWeeklyOnly() {
        let weekly = window("weekly", pct: 70, duration: 7 * 86_400, resetIn: 86_400)
        let stale = codexRow([weekly], lastNumbersDate: Date(), hasProblem: true)
        #expect(stale.pace == nil)
        #expect(stale.hasProblem)
        let live = codexRow([weekly])
        #expect(live.cells.count == 2)
        #expect(live.cells[0].window == nil)
        #expect(live.cells[0].label == String(localized: "dashboard.row.session"))
        #expect(live.nextReset?.pct == 70)
        #expect(live.pace != nil)
    }

    @Test("A Codex 30-day window stays out of the row, as it always has")
    func codexOtherWindow() {
        let summary = codexRow([
            window("session", pct: 10, duration: 5 * 3600, resetIn: 3600),
            window("monthly", pct: 90, duration: 30 * 86_400, resetIn: 10 * 86_400),
        ])
        #expect(summary.cells.map(\.window?.pct) == [10, nil])
    }
}
