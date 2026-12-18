import Combine
import Foundation
import Testing

@Suite("Custom sources folder watcher", .serialized)
@MainActor
struct CustomSourceFolderWatcherTests {

    private final class Received {
        var batches: [Set<String>] = []
    }

    private func makeFolder() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("te-sources-\(UUID().uuidString)", isDirectory: true)
    }

    private func wait(until condition: () -> Bool, timeout: TimeInterval = 4) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("creates the folder, and reports a burst of writes once, by slug")
    func burstIsDebounced() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let watcher = CustomSourceFolderWatcher(folder: folder, debounceInterval: 0.25)
        let received = Received()
        let subscription = watcher.changes.sink { received.batches.append($0) }
        defer { subscription.cancel(); watcher.stop() }

        watcher.start()
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(watcher.isWatching)

        // The way the prompt asks scripts to write: a temp file, then a rename.
        for slug in ["amp", "cursor"] {
            let tmp = folder.appendingPathComponent("\(slug).json.tmp")
            try Data(#"{"updatedAt": 1}"#.utf8).write(to: tmp)
            try FileManager.default.moveItem(at: tmp, to: folder.appendingPathComponent("\(slug).json"))
        }
        try await wait { !received.batches.isEmpty }
        try await Task.sleep(for: .milliseconds(400))
        #expect(received.batches == [["amp", "cursor"]])
    }

    @Test("an atomic rewrite and a deletion each report their slug; other files are ignored")
    func rewriteAndDelete() async throws {
        let folder = makeFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("amp.json")
        try Data("{}".utf8).write(to: file)

        let watcher = CustomSourceFolderWatcher(folder: folder, debounceInterval: 0.15)
        let received = Received()
        let subscription = watcher.changes.sink { received.batches.append($0) }
        defer { subscription.cancel(); watcher.stop() }
        watcher.start()

        try Data(#"{"updatedAt": 2}"#.utf8).write(to: file, options: .atomic)
        try await wait { received.batches.count == 1 }
        #expect(received.batches.last == ["amp"])

        try Data("x".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        try await Task.sleep(for: .milliseconds(400))
        #expect(received.batches.count == 1, "a file that is not a source wakes nobody")

        try FileManager.default.removeItem(at: file)
        try await wait { received.batches.count == 2 }
        #expect(received.batches.last == ["amp"])
    }

    @Test("stopped, it reports nothing")
    func stopped() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let watcher = CustomSourceFolderWatcher(folder: folder, debounceInterval: 0.1)
        let received = Received()
        let subscription = watcher.changes.sink { received.batches.append($0) }
        defer { subscription.cancel() }
        watcher.start()
        watcher.stop()
        #expect(!watcher.isWatching)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("amp.json"), options: .atomic)
        try await Task.sleep(for: .milliseconds(400))
        #expect(received.batches.isEmpty)
    }
}
