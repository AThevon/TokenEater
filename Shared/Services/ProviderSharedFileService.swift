import Foundation

/// `provider-<id>.json` in the shared folder: the cache a provider added after
/// Codex writes for the widget (see `ProviderSharedFileServiceProtocol`).
/// Same rules as `CodexSharedFileService`: one file per provider, so a
/// provider can be cleared without touching another; read-modify-write
/// through `loadFresh()`; the real home, never the sandbox container.
final class ProviderSharedFileService: ProviderSharedFileServiceProtocol, @unchecked Sendable {

    // MARK: - Nested Types

    private struct SharedData: Codable {
        var schemaVersion: Int?
        var enabled: Bool?
        var pacingMargin: Double?
        var reading: ProviderCachedReading?
        var problem: String?
        var windowMemory: CustomSourceCadence.Memory?
    }

    // MARK: - Type Properties

    static let directoryName = "com.tokeneater.shared"
    private static let currentSchemaVersion = 1

    /// The shared folder, `~/Library/Application Support/com.tokeneater.shared`.
    static func sharedDirectory() -> URL {
        let home: String
        if let pw = getpwuid(getuid()) {
            home = String(cString: pw.pointee.pw_dir)
        } else {
            home = NSHomeDirectory()
        }
        return URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Application Support")
            .appendingPathComponent(directoryName)
    }

    // MARK: - Private Properties

    private let rootDirectoryURL: URL
    private let fileName: String
    private let lock = NSLock()
    private var cachedData: SharedData?

    // MARK: - Initializers

    /// - Parameter fileName: the descriptor's `storage.sharedFile`.
    init(fileName: String, rootDirectoryURL: URL? = nil) {
        self.fileName = fileName
        self.rootDirectoryURL = rootDirectoryURL ?? Self.sharedDirectory()
    }

    // MARK: - ProviderSharedFileServiceProtocol

    var fileURL: URL { rootDirectoryURL.appendingPathComponent(fileName) }

    var isEnabled: Bool { load().enabled ?? false }

    var pacingMargin: Double { load().pacingMargin ?? 10 }

    var cachedReading: ProviderCachedReading? {
        let data = load()
        guard (data.schemaVersion ?? Self.currentSchemaVersion) <= Self.currentSchemaVersion else { return nil }
        return data.reading
    }

    var problem: String? { load().problem }

    var windowMemory: CustomSourceCadence.Memory { load().windowMemory ?? CustomSourceCadence.Memory() }

    func invalidateCache() {
        lock.lock()
        cachedData = nil
        lock.unlock()
    }

    func update(reading: ProviderCachedReading) {
        var data = loadFresh()
        data.reading = reading
        data.problem = nil
        save(data)
    }

    func updateProblem(_ problem: String?) {
        var data = loadFresh()
        guard data.problem != problem else { return }
        data.problem = problem
        save(data)
    }

    func updateWindowMemory(_ memory: CustomSourceCadence.Memory) {
        var data = loadFresh()
        guard data.windowMemory != memory else { return }
        data.windowMemory = memory
        save(data)
    }

    func updatePacingMargin(_ margin: Double) {
        var data = loadFresh()
        guard data.pacingMargin != margin else { return }
        data.pacingMargin = margin
        save(data)
    }

    func updateEnabled(_ enabled: Bool) {
        var data = loadFresh()
        data.enabled = enabled
        if !enabled {
            data.reading = nil
            data.problem = nil
        }
        save(data)
    }

    func clear() {
        var data = loadFresh()
        data.reading = nil
        data.problem = nil
        save(data)
    }

    func remove() {
        try? FileManager.default.removeItem(at: fileURL)
        invalidateCache()
    }

    // MARK: - Private Methods

    private func load() -> SharedData {
        lock.lock()
        if let cachedData {
            lock.unlock()
            return cachedData
        }
        lock.unlock()

        var result = SharedData()
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder.iso.decode(SharedData.self, from: data) {
            result = decoded
        }

        lock.lock()
        cachedData = result
        lock.unlock()
        return result
    }

    private func loadFresh() -> SharedData {
        invalidateCache()
        return load()
    }

    private func save(_ shared: SharedData) {
        var payload = shared
        payload.schemaVersion = Self.currentSchemaVersion
        try? FileManager.default.createDirectory(at: rootDirectoryURL, withIntermediateDirectories: true)
        try? JSONEncoder.iso.encode(payload).write(to: fileURL, options: .atomic)
        lock.lock()
        cachedData = payload
        lock.unlock()
    }
}

extension JSONEncoder {
    /// Dates as ISO 8601, for the provider files the widget reads.
    static var iso: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var iso: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
