import Testing
import Foundation

@Suite("Why a tile is orange or red")
struct TileColorReasonTests {
    private let week: TimeInterval = 7 * 86_400
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    private func reason(_ mode: GaugeColorMode, _ pct: Int, remaining: TimeInterval?, window: TimeInterval? = nil,
                        thresholds: UsageThresholds = .default) -> String? {
        GaugeColorResolver.reason(
            mode: mode, utilization: pct,
            resetDate: remaining.map { now.addingTimeInterval($0) },
            windowDuration: window ?? week,
            thresholds: thresholds, pacingMargin: 10, now: now, profile: .default
        )
    }

    @Test func calmGaugeSaysNothing() {
        // 48% with 3 days 7 hours left: under the pace, green.
        #expect(reason(.smart, 48, remaining: 79 * 3600) == nil)
        #expect(reason(.threshold, 40, remaining: nil) == nil)
    }

    @Test func aheadOfPaceSaysByHowMuch() {
        // 90% with 35% of the week left: 65% gone, 25 points ahead, and the
        // pace is what drives the colour.
        #expect(reason(.smart, 90, remaining: 0.35 * week) == "+25% ahead of pace")
    }

    @Test func projectionSaysWhereThePaceLeads() {
        // 71% with 79 h of 168 left: at this rate the week ends at 134%,
        // which is what turns the card red.
        #expect(reason(.smart, 71, remaining: 79 * 3600) == "At this pace, 134% by the reset")
    }

    @Test func fullGaugeSaysTheLimitIsReached() {
        #expect(reason(.smart, 100, remaining: 3600) == "Limit reached")
        #expect(reason(.threshold, 100, remaining: nil) == "Limit reached")
    }

    @Test func thresholdModeNamesTheCrossedThreshold() {
        #expect(reason(.threshold, 70, remaining: nil) == "Over your 60% threshold")
        #expect(reason(.threshold, 90, remaining: nil) == "Over your 85% threshold")
    }

    @Test func noWindowFallsBackToTheLimit() {
        #expect(reason(.smart, 95, remaining: nil) == "Close to the limit")
    }

    @Test func dominantSourceFollowsTheStrongestComponent() {
        // Way ahead of a young window: the pace drives the risk.
        #expect(SmartColor.dominantSource(u: 0.90, e: 0.65, m: 0.10) == .pacing)
        // Early in the window and far over the line: the projection leads.
        #expect(SmartColor.dominantSource(u: 0.71, e: 0.53, m: 0.10) == .projection)
        // Near the end of the window, close to the limit, on pace.
        #expect(SmartColor.dominantSource(u: 0.97, e: 0.96, m: 0.10) == .absolute)
        #expect(SmartColor.dominantSource(u: 1.0, e: 0.5, m: 0.10) == .full)
    }

    @Test func reasonAppearsOnlyWhereTheColourTurns() {
        // The reason shows from the orange band, the same risk the colour uses.
        let theme = ThemeColors.default
        for pct in stride(from: 0, through: 99, by: 3) {
            let risk = theme.smartRisk(utilization: Double(pct), resetDate: now.addingTimeInterval(79 * 3600),
                                       windowDuration: week, thresholds: .default, pacingMargin: 10, now: now)
            #expect((reason(.smart, pct, remaining: 79 * 3600) != nil) == (risk >= 0.5))
        }
    }
}
