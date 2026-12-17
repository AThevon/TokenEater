import Testing

@Suite("WatcherStatus")
struct WatcherStatusTests {
    @Test func simpleModeKeepsNeedsYouApartFromDone() {
        #expect(WatcherStatus(.idle, detailed: false) == .done)
        #expect(WatcherStatus(.waiting, detailed: false) == .needsYou)
        for state in [SessionState.thinking, .toolExec, .subagent, .compacting] {
            #expect(WatcherStatus(state, detailed: false) == .working)
        }
    }

    @Test func detailedModeSplitsWorking() {
        #expect(WatcherStatus(.idle, detailed: true) == .done)
        #expect(WatcherStatus(.waiting, detailed: true) == .needsYou)
        #expect(WatcherStatus(.thinking, detailed: true) == .thinking)
        #expect(WatcherStatus(.toolExec, detailed: true) == .executing)
        #expect(WatcherStatus(.subagent, detailed: true) == .subagent)
        #expect(WatcherStatus(.compacting, detailed: true) == .compacting)
    }

    @Test func legendListsWhatTheCardsCanSay() {
        for detailed in [false, true] {
            let shown = Set([SessionState.idle, .thinking, .toolExec, .waiting, .subagent, .compacting]
                .map { WatcherStatus($0, detailed: detailed) })
            #expect(Set(WatcherStatus.legend(detailed: detailed)) == shown)
        }
    }
}
