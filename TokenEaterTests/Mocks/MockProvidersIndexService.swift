import Foundation

/// The widget's provider index in memory.
final class MockProvidersIndexService: ProvidersIndexServiceProtocol, @unchecked Sendable {
    private(set) var entries: [ProviderIndexEntry] = []
    private(set) var writeCount = 0

    func write(_ entries: [ProviderIndexEntry]) {
        writeCount += 1
        self.entries = entries
    }
}
