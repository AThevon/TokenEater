import Testing
import Foundation

@Suite("HistoryStore derivations")
struct HistoryStoreTests {

    private static func bucket(
        _ y: Int, _ m: Int, _ d: Int,
        byModel: [ModelKind: Int],
        byProject: [String: Int] = [:],
        sessions: Int = 1,
        input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheCreate: Int = 0
    ) -> HistoryBucket {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let date = cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
        return HistoryBucket(
            date: date,
            tokensByModel: byModel,
            tokensByProject: byProject,
            sessionsCount: sessions,
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: cacheRead,
            cacheCreateTokens: cacheCreate
        )
    }

    @Test("totalsByKind sums tokens per ModelKind across buckets")
    func totalsByKindSums() {
        let buckets = [
            Self.bucket(2026, 5, 25, byModel: [.opus48: 100, .sonnet: 50]),
            Self.bucket(2026, 5, 26, byModel: [.opus48: 30, .haiku: 10])
        ]
        let totals = HistoryStore.totalsByKind(in: buckets)
        #expect(totals[.opus48] == 130)
        #expect(totals[.sonnet] == 50)
        #expect(totals[.haiku] == 10)
        #expect(totals[.fable] == nil)
    }

    @Test("totalsByKind is empty for empty input")
    func totalsByKindEmpty() {
        #expect(HistoryStore.totalsByKind(in: []).isEmpty)
    }

    @Test("bucketsForChart with .all returns buckets unchanged")
    func bucketsForChartAll() {
        let buckets = [Self.bucket(2026, 5, 25, byModel: [.opus48: 100, .sonnet: 50])]
        let out = HistoryStore.bucketsForChart(buckets, filter: .all)
        #expect(out.first?.tokensByModel == [.opus48: 100, .sonnet: 50])
    }

    @Test("bucketsForChart with a family keeps only that family's kinds")
    func bucketsForChartFamily() {
        let buckets = [
            Self.bucket(2026, 5, 25, byModel: [.opus48: 100, .opus46: 20, .sonnet: 50, .haiku: 5])
        ]
        let out = HistoryStore.bucketsForChart(buckets, filter: .family(.opus))
        // Opus 4.8 and 4.6 both fold into .opus and survive; sonnet/haiku drop.
        #expect(out.first?.tokensByModel == [.opus48: 100, .opus46: 20])
    }

    @Test("bucketsForChart leaves non-model fields untouched")
    func bucketsForChartPreservesOtherFields() {
        let buckets = [
            Self.bucket(2026, 5, 25, byModel: [.opus48: 100, .sonnet: 50],
                        byProject: ["/p": 150], sessions: 3, input: 10, output: 20)
        ]
        let out = HistoryStore.bucketsForChart(buckets, filter: .family(.opus))
        #expect(out.first?.tokensByProject == ["/p": 150])
        #expect(out.first?.sessionsCount == 3)
        #expect(out.first?.inputTokens == 10)
        #expect(out.first?.outputTokens == 20)
    }

    @Test("rankedProjects sums tokens per project across buckets, highest first")
    func rankedProjectsSumsAndSorts() {
        let buckets = [
            Self.bucket(2026, 5, 25, byModel: [.opus48: 100],
                        byProject: ["/Users/t/small": 40, "/Users/t/big": 100]),
            Self.bucket(2026, 5, 26, byModel: [.sonnet: 80],
                        byProject: ["/Users/t/big": 60, "/Users/t/mid": 90])
        ]
        let ranked = HistoryStore.rankedProjects(in: buckets)
        #expect(ranked.map(\.path) == ["/Users/t/big", "/Users/t/mid", "/Users/t/small"])
        #expect(ranked.map(\.tokens) == [160, 90, 40])
    }

    @Test("rankedProjects breaks token ties on path for a stable order")
    func rankedProjectsTieBreaksOnPath() {
        let buckets = [
            Self.bucket(2026, 5, 25, byModel: [.opus48: 100],
                        byProject: ["/b": 50, "/a": 50])
        ]
        let ranked = HistoryStore.rankedProjects(in: buckets)
        #expect(ranked.map(\.path) == ["/a", "/b"])
    }

    @Test("one project on the Mac and on a Linux box is one row, ranked by its summed tokens")
    func rankedProjectsMergeByDisplayedName() {
        let buckets = [
            Self.bucket(2026, 5, 25, byModel: [.opus48: 100],
                        byProject: ["/Users/x/projects/TokenEater": 70, "/Users/x/projects/other": 90]),
            Self.bucket(2026, 5, 26, byModel: [.sonnet: 80],
                        byProject: ["/home/x/projects/TokenEater": 50, "/home/x/projects/TokenEater/": 5])
        ]
        let ranked = HistoryStore.rankedProjects(in: buckets)
        #expect(ranked.map(\.name) == ["TokenEater", "other"])
        #expect(ranked.map(\.tokens) == [125, 90])
        #expect(ranked[0].path == "/Users/x/projects/TokenEater")
        #expect(ranked[0].paths == [
            "/Users/x/projects/TokenEater",
            "/home/x/projects/TokenEater",
            "/home/x/projects/TokenEater/",
        ])
        #expect(ranked[1].paths == ["/Users/x/projects/other"])
    }

    @Test("rankedProjects is empty for empty input")
    func rankedProjectsEmpty() {
        #expect(HistoryStore.rankedProjects(in: []).isEmpty)
        #expect(HistoryStore.rankedProjects(in: [Self.bucket(2026, 5, 25, byModel: [.opus48: 10])]).isEmpty)
    }

    @Test("ProjectTotal.name is the path's last component")
    func projectTotalName() {
        #expect(ProjectTotal(path: "/Users/t/dev/TokenEater", tokens: 1).name == "TokenEater")
    }

    @Test("bucket cacheHitRate is cached over total, 0 when the bucket is empty")
    func bucketCacheHitRate() {
        let bucket = Self.bucket(2026, 5, 25, byModel: [.opus48: 100],
                                 input: 60, output: 40, cacheRead: 250, cacheCreate: 150)
        // cached = 400, total including cache = 500 -> 80%
        #expect(abs(bucket.cacheHitRate - 0.5) < 0.0001)
        #expect(Self.bucket(2026, 5, 26, byModel: [:]).cacheHitRate == 0)
    }

    @Test("every stats tab has an icon and a label key")
    func statsTabsAreComplete() {
        for tab in HistoryStatsTab.allCases {
            #expect(!tab.icon.isEmpty)
            #expect(tab.labelKey == "history.tab.\(tab.rawValue)")
        }
        #expect(HistoryStatsTab.allCases.first == .tokens)
    }
    // MARK: - Summary: average per day, input and output

    private static var utc: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }

    @Test("periodCount runs from the first bucket with tokens to today, both counted")
    func periodCountFromFirstBucket() {
        let buckets = [
            Self.bucket(2026, 12, 10, byModel: [:]),
            Self.bucket(2026, 12, 15, byModel: [.opus55: 100]),
            Self.bucket(2026, 12, 16, byModel: [.opus55: 50]),
        ]
        let now = Self.utc.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 9))!
        #expect(HistorySummary.periodCount(of: buckets, range: .thirtyDays, now: now, calendar: Self.utc) == 3)
    }

    @Test("periodCount is capped by the range and zero with no tokens")
    func periodCountCapped() {
        let old = [Self.bucket(2026, 11, 1, byModel: [.opus55: 100])]
        let now = Self.utc.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 9))!
        #expect(HistorySummary.periodCount(of: old, range: .sevenDays, now: now, calendar: Self.utc) == 7)
        #expect(HistorySummary.periodCount(of: [], range: .sevenDays, now: now, calendar: Self.utc) == 0)
    }

    @Test("periodCount counts hours on the 24h range")
    func periodCountHourly() {
        let start = Self.utc.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 6))!
        let bucket = HistoryBucket(date: start, tokensByModel: [.opus55: 10], tokensByProject: [:], sessionsCount: 1,
                                   inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheCreateTokens: 0)
        let now = Self.utc.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 9, minute: 30))!
        #expect(HistorySummary.periodCount(of: [bucket], range: .twentyFourHours, now: now, calendar: Self.utc) == 4)
    }

    @Test("averagePerPeriod divides the active total by the days covered")
    func averagePerPeriod() {
        let summary = HistorySummary(totalActive: 900, totalCached: 0, previousPeriodActive: 0, heaviestBucket: nil,
                                     topModel: nil, topProject: nil, sessionsCount: 3, periodCount: 3)
        #expect(summary.averagePerPeriod == 300)
        #expect(HistorySummary.empty.averagePerPeriod == 0)
    }

    @Test("inputShare is input over input plus output, nil with no traffic")
    func inputShare() {
        let summary = HistorySummary(totalActive: 100, totalCached: 0, previousPeriodActive: 0, heaviestBucket: nil,
                                     topModel: nil, topProject: nil, sessionsCount: 1, inputTokens: 75, outputTokens: 25)
        #expect(summary.inputShare == 0.75)
        #expect(HistorySummary.empty.inputShare == nil)
    }
}
