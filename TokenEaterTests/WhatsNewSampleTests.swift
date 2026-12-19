import Testing
import Foundation

/// The release screen's panes and the made-up numbers it draws with.
@Suite("What's new screen")
struct WhatsNewSampleTests {

    @Test("Providers, then your own source, then History, each with its way out")
    func panesAndActions() {
        #expect(WhatsNewPane.allCases == [.providers, .customSource, .history])
        #expect(WhatsNewPane.providers.action == .providers)
        #expect(WhatsNewPane.customSource.action == .addCustomSource)
        #expect(WhatsNewPane.history.action == .providers)
    }

    @Test("The sample bar marks Codex, Copilot and Gemini ahead of their numbers")
    func menuBarMarksEveryProvider() {
        let data = WhatsNewSample.menuBar(look: .init())
        let plan = MenuBarRenderer.layoutPlan(data)
        let marks = plan.compactMap { visual -> ProviderID? in
            if case .providerMark(let id) = visual { return id }
            return nil
        }
        #expect(marks == [.codex, .copilot, .gemini])
        // Claude is told apart by accounts, never by a mark, and one account
        // draws none.
        #expect(!plan.contains { if case .marker = $0 { return true } else { return false } })
    }

    @Test("Every segment of the sample bar draws, one per provider")
    func menuBarDrawsEverySegment() {
        let data = WhatsNewSample.menuBar(look: .init())
        let segments = data.composition.segments
        #expect(segments.compactMap(\.provider) == WhatsNewSample.providers)
        for segment in segments {
            #expect(MenuBarRenderer.isSegmentAvailable(segment, data: data))
        }
    }

    @Test("Dashboard rows for the new providers with numbers, Copilot's month alone")
    func dashboardRows() {
        let rows = WhatsNewSample.rows()
        #expect(rows.map(\.provider) == [.copilot, .gemini])
        for row in rows {
            #expect(row.summary.hasNumbers)
            #expect(row.summary.pace != nil)
            #expect(row.summary.cells.allSatisfy { $0.window != nil })
            #expect(row.summary.nextReset != nil)
        }
        #expect(rows.first { $0.provider == .copilot }?.summary.cells.count == 1)
        #expect(rows.first { $0.provider == .gemini }?.summary.cells.count == 2)
    }

    @Test("The sample source file has numbers and reads as fresh")
    func customSourceSample() {
        let now = Date()
        let document = WhatsNewSample.customSourceDocument(now: now)
        #expect(document.hasNumbers)
        #expect(!document.isStale(now: now))
        #expect(document.balance != nil)
        #expect(CustomSourceDecoder.payload(from: document).windows.count == 2)
    }
}
