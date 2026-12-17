import Foundation

/// Reads and writes `providers-index.json` (see `ProvidersIndexServiceProtocol`).
/// Decoding never throws: an unreadable index lists nothing, and the widget
/// then says so instead of failing.
final class ProvidersIndexService: ProvidersIndexServiceProtocol, @unchecked Sendable {
    static let fileName = "providers-index.json"

    private struct Stored: Codable {
        var schemaVersion: Int
        var providers: [ProviderIndexEntry]
    }

    private let fileURL: URL

    init(rootDirectoryURL: URL? = nil) {
        fileURL = (rootDirectoryURL ?? ProviderSharedFileService.sharedDirectory())
            .appendingPathComponent(Self.fileName)
    }

    var entries: [ProviderIndexEntry] {
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.schemaVersion <= 1 else { return [] }
        return stored.providers
    }

    func write(_ entries: [ProviderIndexEntry]) {
        guard entries != self.entries else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stored = Stored(schemaVersion: 1, providers: entries)
        try? JSONEncoder().encode(stored).write(to: fileURL, options: .atomic)
    }
}
