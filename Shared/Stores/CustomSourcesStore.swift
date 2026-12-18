import AppKit
import Combine
import Foundation

/// The user's own sources ("Add your own source"): their records, one
/// `ProviderUsageStore` over a `LocalFileUsageSource` per added source,
/// registered in `ProvidersStore` like any provider, and the one folder
/// watcher that wakes them.
///
/// Built before `SettingsStore` and registers every added source in its
/// initializer, so a stored mode, section or layout naming a custom source
/// is known when the settings are read (see `ProvidersStore.register`).
/// A pending record (the guided screen is still waiting for its file) is
/// kept but not registered: it has nothing to show yet.
///
/// Removing a source forgets everything the app kept about it (its store,
/// its keys, its layouts' elements through `sourceRemoved`, its alerts, its
/// caches and icon in the shared folder) and leaves the user's file, script
/// and LaunchAgent alone: they are the user's.
@MainActor
final class CustomSourcesStore: ObservableObject {

    // MARK: - Published Properties

    /// Every record, pending ones included, in the order they were added.
    @Published private(set) var records: [CustomSourceRecord] = []

    // MARK: - Public Properties

    static let storageKey = "customSources.v1"

    let paths: CustomSourcePaths

    /// The slugs whose file changed, after the watcher settled: the guided
    /// screen and the Settings rows re-read their file on it.
    var fileChanges: AnyPublisher<Set<String>, Never> { watcher.changes }

    /// A source removed: `StatusBarController` purges its layouts.
    let sourceRemoved = PassthroughSubject<ProviderID, Never>()

    var activeRecords: [CustomSourceRecord] { records.filter { !$0.isPending } }
    var pendingRecords: [CustomSourceRecord] { records.filter(\.isPending) }

    // MARK: - Private Properties

    private let providersStore: ProvidersStore
    private let defaults: UserDefaults
    private let watcher: CustomSourceFolderWatcherProtocol
    private let sharedDirectory: URL
    private let indexService: ProvidersIndexServiceProtocol
    private let notificationService: NotificationServiceProtocol
    private let makeStore: (CustomSourceRecord, ProviderDescriptor) -> ProviderUsageStore
    private var watcherCancellable: AnyCancellable?

    // MARK: - Initializers

    init(
        providersStore: ProvidersStore,
        defaults: UserDefaults = .standard,
        paths: CustomSourcePaths = CustomSourcePaths(),
        watcher: CustomSourceFolderWatcherProtocol? = nil,
        sharedDirectory: URL = ProviderSharedFileService.sharedDirectory(),
        indexService: ProvidersIndexServiceProtocol? = nil,
        notificationService: NotificationServiceProtocol = NotificationService(),
        makeStore: ((CustomSourceRecord, ProviderDescriptor) -> ProviderUsageStore)? = nil
    ) {
        self.providersStore = providersStore
        self.defaults = defaults
        self.paths = paths
        self.watcher = watcher ?? CustomSourceFolderWatcher(folder: paths.sources)
        self.sharedDirectory = sharedDirectory
        self.indexService = indexService ?? ProvidersIndexService(rootDirectoryURL: sharedDirectory)
        self.notificationService = notificationService
        self.makeStore = makeStore ?? { record, descriptor in
            ProviderUsageStore(source: LocalFileUsageSource(
                record: record,
                paths: paths,
                sharedFile: ProviderSharedFileService(fileName: descriptor.storage.sharedFile, rootDirectoryURL: sharedDirectory),
                descriptor: descriptor
            ))
        }
        self.records = Self.load(from: defaults)
        for record in records where !record.isPending {
            register(record)
        }
    }

    // MARK: - Lifecycle

    /// Starts the folder watcher while there is a source to watch, and
    /// routes its changes to the sources' stores. Called once the app's
    /// wiring is done; the guided screen calls it too.
    func start() {
        if watcherCancellable == nil {
            watcherCancellable = watcher.changes.sink { [weak self] slugs in
                self?.filesChanged(slugs)
            }
        }
        if !records.isEmpty || !watcher.isWatching { watcher.start() }
        writeIndex()
    }

    /// Re-reads the changed files of the added sources. No fast mode: the
    /// next tick is the regular one.
    private func filesChanged(_ slugs: Set<String>) {
        for record in activeRecords where slugs.contains(record.slug) {
            guard let store = providersStore.store(for: record.id), store.isEnabled else { continue }
            Task { await store.refresh(force: true) }
        }
    }

    // MARK: - Lookups

    func record(for id: ProviderID) -> CustomSourceRecord? {
        records.first { $0.id == id }
    }

    func fileURL(for record: CustomSourceRecord) -> URL {
        paths.file(for: record.slug)
    }

    func displayPath(for record: CustomSourceRecord) -> String {
        paths.display(fileURL(for: record))
    }

    func read(_ record: CustomSourceRecord) -> CustomSourceReadResult {
        CustomSourceDecoder.read(contentsOf: fileURL(for: record))
    }

    func prompt(for record: CustomSourceRecord) -> String {
        CustomSourcePrompt.render(.init(record: record, paths: paths))
    }

    /// The slug a new source called `name` would get.
    func proposedSlug(for name: String, excluding id: ProviderID? = nil) -> String {
        let taken = Set(records.filter { $0.id != id }.map(\.slug))
        return CustomSourceSlug.unique(from: name, taken: taken)
    }

    // MARK: - Adding

    /// The guided screen's first step done: a pending record, its slug
    /// reserved and the folder ready, waiting for its file.
    @discardableResult
    func beginPending(name: String, icon: CustomSourceIcon, kind: CustomSourceKind, note: String) -> CustomSourceRecord {
        let record = CustomSourceRecord(
            id: CustomSourceRecord.newID(),
            slug: proposedSlug(for: name),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            icon: icon,
            kind: kind,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            isPending: true
        )
        records.append(record)
        save()
        paths.ensureSourcesFolder()
        start()
        return record
    }

    /// Back on the first step of a pending source: its name, mark and
    /// prompt inputs change; its slug follows the name while no file exists
    /// under the old one.
    func updatePending(_ id: ProviderID, name: String, icon: CustomSourceIcon, kind: CustomSourceKind, note: String) {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].isPending else { return }
        var record = records[index]
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let slugFree = !FileManager.default.fileExists(atPath: fileURL(for: record).path)
        record = CustomSourceRecord(
            id: record.id,
            slug: slugFree ? proposedSlug(for: trimmed, excluding: id) : record.slug,
            name: trimmed,
            icon: icon,
            kind: kind,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            isPending: true,
            createdAt: record.createdAt
        )
        records[index] = record
        save()
    }

    /// The file is right: the source joins the app. Its first two windows
    /// seed the layouts (`ProviderDescriptor.seeds`); the caller then turns
    /// it on (`SettingsStore.setProviderEnabled`), which places it in the
    /// All layouts.
    @discardableResult
    func activate(_ id: ProviderID, document: CustomSourceDocument) -> CustomSourceRecord? {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return nil }
        var record = records[index]
        guard record.isPending else { return record }
        record.isPending = false
        record.seedWindowIDs = Array(document.windows.prefix(2).map(\.id))
        // The file may bring its own picture while the user kept the letter.
        if record.icon == .initial, let icon = document.icon, icon.hasPrefix("file:") {
            let name = String(icon.dropFirst(5))
            if CustomSourceIcon.safeFileName(name) != nil,
               let file = importIcon(from: paths.sources.appendingPathComponent(name), for: record.id) {
                record.icon = .image(file: file)
            }
        }
        records[index] = record
        save()
        register(record, fileIcon: document.icon)
        writeIndex()
        return record
    }

    /// Renames a source or gives it another mark. Every layout keeps
    /// pointing at it: only its descriptor changes.
    func update(_ id: ProviderID, name: String, icon: CustomSourceIcon) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let old = records[index]
        records[index].name = trimmed
        records[index].icon = icon
        save()
        if case .image(let file) = old.icon, old.icon != icon {
            try? FileManager.default.removeItem(at: sharedDirectory.appendingPathComponent(file))
        }
        guard !records[index].isPending else { return }
        let fileIcon = read(records[index]).document?.icon
        ProviderRegistry.current.replace(.customSource(records[index], fileIcon: fileIcon))
        writeIndex()
        objectWillChange.send()
    }

    // MARK: - Removing

    /// Forgets the source; the user's file, script and LaunchAgent stay.
    func remove(_ id: ProviderID) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let record = records[index]
        let windowIDs = providersStore.store(for: id)?.payload?.windows.map(\.id) ?? []

        if providersStore.store(for: id) != nil {
            providersStore.unregister(id)
        }
        notificationService.purge(provider: id, windowIDs: windowIDs)
        // Layouts first (the settings rewrite them), then every key that
        // names the source.
        sourceRemoved.send(id)
        for key in defaults.dictionaryRepresentation().keys where key.contains(id.rawValue) {
            defaults.removeObject(forKey: key)
        }

        let fm = FileManager.default
        let descriptor = ProviderDescriptor.customSource(record)
        try? fm.removeItem(at: sharedDirectory.appendingPathComponent(descriptor.storage.sharedFile))
        try? fm.removeItem(at: sharedDirectory.appendingPathComponent(descriptor.storage.historyCache))
        removeIcons(for: id)

        records.remove(at: index)
        save()
        writeIndex()
        if records.isEmpty { watcher.stop() }
    }

    // MARK: - Sample

    /// Writes a sample file for a source that has none yet, so the user can
    /// see it live before any script exists. Returns false when a file is
    /// already there: the app never overwrites the user's file.
    @discardableResult
    func writeSample(for record: CustomSourceRecord, now: Date = Date()) -> Bool {
        let url = fileURL(for: record)
        guard !FileManager.default.fileExists(atPath: url.path) else { return false }
        paths.ensureSourcesFolder()
        let json = Self.sampleJSON(name: record.displayName, now: now)
        do {
            try Data(json.utf8).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// A plausible file: a monthly quota and a weekly one, measured now.
    static func sampleJSON(name: String, now: Date) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let calendar = Calendar(identifier: .gregorian)
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        let nextMonth = calendar.date(byAdding: .month, value: 1, to: monthStart) ?? now.addingTimeInterval(30 * 86_400)
        let nextWeek = now.addingTimeInterval(4 * 86_400 + 7 * 3600)
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        {
          "version": 1,
          "name": "\(escaped)",
          "updatedAt": "\(iso.string(from: now))",
          "plan": "Sample",
          "windows": [
            {
              "id": "monthly",
              "label": "Monthly",
              "percent": 42,
              "resetsAt": "\(iso.string(from: nextMonth))",
              "windowSeconds": 2592000
            },
            {
              "id": "weekly",
              "label": "Weekly",
              "used": 180,
              "limit": 1000,
              "resetsAt": "\(iso.string(from: nextWeek))",
              "windowSeconds": 604800
            }
          ],
          "balance": { "label": "Credits left", "value": 12.5, "unit": "$" },
          "sample": "Written by TokenEater to show how a source looks. Replace it with your script's output."
        }

        """
    }

    // MARK: - Icons

    /// Re-encodes a picture as a 64-point PNG in the shared folder, under a
    /// name that changes with the picture, so the widget (which can only
    /// read that folder) and every cache pick the new one up. Returns the
    /// file name, nil for something that is not a picture.
    func importIcon(from url: URL, for id: ProviderID) -> String? {
        guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { return nil }
        let side = 64
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let scale = min(CGFloat(side) / image.size.width, CGFloat(side) / image.size.height)
        let drawn = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: NSRect(
            x: (CGFloat(side) - drawn.width) / 2, y: (CGFloat(side) - drawn.height) / 2,
            width: drawn.width, height: drawn.height
        ))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let digest = UsageCredential.identity(ofToken: png.base64EncodedString()).prefix(8)
        let file = "provider-\(id.rawValue)-icon-\(digest).png"
        try? FileManager.default.createDirectory(at: sharedDirectory, withIntermediateDirectories: true)
        removeIcons(for: id)
        do {
            try png.write(to: sharedDirectory.appendingPathComponent(file), options: .atomic)
            return file
        } catch {
            return nil
        }
    }

    private func removeIcons(for id: ProviderID) {
        let prefix = "provider-\(id.rawValue)-icon-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: sharedDirectory.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: sharedDirectory.appendingPathComponent(name))
        }
    }

    // MARK: - Index

    /// `providers-index.json`: Codex, the other built-in providers, then
    /// every added source, for the "Provider Usage" widget's picker.
    func writeIndex() {
        var entries = [ProviderIndexEntry(
            id: ProviderID.codex.rawValue,
            name: ProviderRegistry.codex.fallbackName,
            glyph: ProviderGlyphShape.rosette.indexValue,
            cacheFile: ProviderRegistry.codex.storage.sharedFile,
            format: .codex
        )]
        for descriptor in ProviderRegistry.builtIn where descriptor.id != .claude && descriptor.id != .codex {
            entries.append(ProviderIndexEntry(
                id: descriptor.id.rawValue,
                name: descriptor.fallbackName,
                glyph: descriptor.glyph.indexValue,
                cacheFile: descriptor.storage.sharedFile,
                format: .payload
            ))
        }
        for record in activeRecords {
            let descriptor = ProviderRegistry.descriptor(for: record.id) ?? .customSource(record)
            entries.append(ProviderIndexEntry(
                id: record.id.rawValue,
                name: record.displayName,
                glyph: descriptor.glyph.indexValue,
                cacheFile: descriptor.storage.sharedFile,
                format: .payload
            ))
        }
        indexService.write(entries)
        WidgetReloader.scheduleProviderReload()
    }

    // MARK: - Private Methods

    private func register(_ record: CustomSourceRecord, fileIcon: String? = nil) {
        let icon = fileIcon ?? (record.icon == .initial ? read(record).document?.icon : nil)
        let descriptor = ProviderDescriptor.customSource(record, fileIcon: icon)
        providersStore.register(makeStore(record, descriptor))
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    private struct Stored: Decodable {
        let records: [CustomSourceRecord]
        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            var out: [CustomSourceRecord] = []
            while !container.isAtEnd {
                // `Lossy` never throws, so every element is read exactly once.
                guard let item = try? container.decode(Lossy<CustomSourceRecord>.self) else { break }
                if let record = item.value { out.append(record) }
            }
            records = out
        }
    }

    /// Lossy: one unreadable record is dropped, its siblings kept. A record
    /// whose id is not a custom one, or whose slug is unsafe, is dropped too:
    /// it could otherwise name a built-in provider or escape the folder.
    static func load(from defaults: UserDefaults) -> [CustomSourceRecord] {
        guard let data = defaults.data(forKey: storageKey),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return [] }
        var seenSlugs = Set<String>()
        var seenIDs = Set<ProviderID>()
        return stored.records.filter { record in
            CustomSourceRecord.isCustom(record.id)
                && CustomSourceSlug.isValid(record.slug)
                && seenSlugs.insert(record.slug).inserted
                && seenIDs.insert(record.id).inserted
        }
    }
}
