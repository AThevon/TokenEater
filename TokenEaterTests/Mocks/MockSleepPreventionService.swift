import Foundation

final class MockSleepPreventionService: SleepPreventionServiceProtocol {
    private(set) var preventsSleep = false
    /// Every change of state, in order.
    private(set) var changes: [Bool] = []

    func setPreventsSleep(_ prevents: Bool) {
        guard prevents != preventsSleep else { return }
        preventsSleep = prevents
        changes.append(prevents)
    }
}
