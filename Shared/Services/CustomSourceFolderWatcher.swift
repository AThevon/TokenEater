import Combine
import Foundation

/// One `DispatchSource` on the sources folder, never one per file: a folder
/// of ten sources costs one file descriptor and wakes only when something in
/// it changes (#255 was a watcher storm). Each wake is debounced, then the
/// folder's `.json` files are compared with what was seen last (modification
/// date, size, inode), so only the files that really changed are reported,
/// and one burst of writes (a temp file, then the rename over the real one)
/// is reported once.
///
/// A directory reports entries added, removed and renamed. A file rewritten
/// in place (not through a rename) does not touch its directory: the
/// regular refresh tick picks that up, which is why the prompt asks scripts
/// to write atomically.
final class CustomSourceFolderWatcher: CustomSourceFolderWatcherProtocol, @unchecked Sendable {

    // MARK: - Nested Types

    private struct Fingerprint: Equatable {
        let modified: Date?
        let size: UInt64?
        let inode: UInt64?
    }

    // MARK: - Properties

    var changes: AnyPublisher<Set<String>, Never> { subject.eraseToAnyPublisher() }

    var isWatching: Bool {
        queue.sync { source != nil }
    }

    private let folder: URL
    private let debounceInterval: TimeInterval
    private let subject = PassthroughSubject<Set<String>, Never>()
    private let queue = DispatchQueue(label: "com.tokeneater.customsources", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var fingerprints: [String: Fingerprint] = [:]
    private var wanted = false

    // MARK: - Initializers

    init(folder: URL = CustomSourcePaths().sources, debounceInterval: TimeInterval = 0.4) {
        self.folder = folder
        self.debounceInterval = debounceInterval
    }

    deinit {
        source?.cancel()
    }

    // MARK: - CustomSourceFolderWatcherProtocol

    func start() {
        queue.sync {
            wanted = true
            guard source == nil else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            fingerprints = scan()
            attach()
        }
    }

    func stop() {
        queue.sync {
            wanted = false
            pending?.cancel()
            pending = nil
            source?.cancel()
            source = nil
        }
    }

    // MARK: - Private Methods

    /// Runs on `queue`.
    private func attach() {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: queue
        )
        source.setEventHandler { [weak self] in
            guard let self, let current = self.source else { return }
            if !current.data.intersection([.delete, .rename]).isEmpty {
                // The folder itself went away or moved: watch the new one
                // once the dust settles.
                current.cancel()
                self.source = nil
            }
            self.schedule()
        }
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
    }

    /// Runs on `queue`.
    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settle() }
        pending = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    /// Runs on `queue`, once a burst of events is over.
    private func settle() {
        pending = nil
        guard wanted else { return }
        if source == nil {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            attach()
        }
        let next = scan()
        var changed = Set<String>()
        for (slug, print) in next where fingerprints[slug] != print { changed.insert(slug) }
        for slug in fingerprints.keys where next[slug] == nil { changed.insert(slug) }
        fingerprints = next
        guard !changed.isEmpty else { return }
        let subject = self.subject
        DispatchQueue.main.async { subject.send(changed) }
    }

    /// The folder's `.json` files by slug. Temporary files (`amp.json.tmp`)
    /// and anything else are left out.
    private func scan() -> [String: Fingerprint] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [:] }
        var out: [String: Fingerprint] = [:]
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let slug = String(name.dropLast(5))
            let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            out[slug] = Fingerprint(
                modified: attributes?[.modificationDate] as? Date,
                size: (attributes?[.size] as? NSNumber)?.uint64Value,
                inode: (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
            )
        }
        return out
    }
}
