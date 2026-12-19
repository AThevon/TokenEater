import Foundation

/// The provider cache in memory.
final class MockProviderSharedFileService: ProviderSharedFileServiceProtocol, @unchecked Sendable {
    var fileURL = URL(fileURLWithPath: "/tmp/mock-provider.json")
    var isEnabled = false
    var pacingMargin: Double = 10
    var cachedReading: ProviderCachedReading?
    var problem: String?
    var windowMemory = CustomSourceCadence.Memory()
    private(set) var removeCount = 0

    func invalidateCache() {}

    func update(reading: ProviderCachedReading) {
        cachedReading = reading
        problem = nil
    }

    func updateProblem(_ problem: String?) {
        self.problem = problem
    }

    func updateWindowMemory(_ memory: CustomSourceCadence.Memory) {
        windowMemory = memory
    }

    func updatePacingMargin(_ margin: Double) {
        pacingMargin = margin
    }

    func updateEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled {
            cachedReading = nil
            problem = nil
        }
    }

    func clear() {
        cachedReading = nil
        problem = nil
    }

    func remove() {
        removeCount += 1
        clear()
    }
}
