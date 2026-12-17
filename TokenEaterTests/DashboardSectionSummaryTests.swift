import Testing
import Foundation

@Suite("All dashboard rows")
struct DashboardSectionSummaryTests {

    private func window(_ kind: CodexWindowKind, pct: Int, duration: TimeInterval, resetIn: TimeInterval, pace: Double?) -> CodexWindowSnapshot {
        CodexWindowSnapshot(
            kind: kind, pct: pct, utilization: Double(pct),
            resetDate: Date().addingTimeInterval(resetIn), windowDuration: duration,
            isIdle: false, relativeReset: "\(Int(resetIn / 3600))h", absoluteReset: "",
            pacing: pace.map { PacingResult(delta: $0, expectedUsage: 40, actualUsage: 40 + $0, zone: .onTrack, message: "", resetDate: nil) }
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
    func codexRow() {
        let summary = DashboardSectionSummary.codex(
            windows: [
                window(.weekly, pct: 55, duration: 7 * 86_400, resetIn: 3 * 86_400, pace: -2),
                window(.session, pct: 38, duration: 5 * 3600, resetIn: 2 * 3600, pace: -10),
            ],
            lastNumbersDate: nil, hasNumbers: true, hasProblem: false
        )
        #expect(summary.session?.pct == 38)
        #expect(summary.weekly?.pct == 55)
        #expect(summary.pace?.delta == -2)
        // The countdown is the window that resets first.
        #expect(summary.nextReset?.pct == 38)
    }

    @Test("Kept numbers have no pace, a weekly-only plan falls back to its week")
    func staleAndWeeklyOnly() {
        let weekly = window(.weekly, pct: 70, duration: 7 * 86_400, resetIn: 86_400, pace: 5)
        let stale = DashboardSectionSummary.codex(
            windows: [weekly], lastNumbersDate: Date(), hasNumbers: true, hasProblem: true
        )
        #expect(stale.pace == nil)
        #expect(stale.hasProblem)
        let live = DashboardSectionSummary.codex(
            windows: [weekly], lastNumbersDate: nil, hasNumbers: true, hasProblem: false
        )
        #expect(live.session == nil)
        #expect(live.nextReset?.pct == 70)
        #expect(live.pace?.delta == 5)
    }
}
