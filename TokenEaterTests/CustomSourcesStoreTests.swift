import Combine
import Foundation
import Testing

/// The user's own sources, end to end with a real file in a temporary home:
/// registration at launch, the guided screen's pending record and
/// activation, the watcher waking the right store, and removal.
@Suite("Custom sources", .serialized)
@MainActor
struct CustomSourcesStoreTests {

    @MainActor
    private final class Fixture {
        let root: URL
        let paths: CustomSourcePaths
        let shared: URL
        let defaults: UserDefaults
        let suiteName: String
        let watcher = MockCustomSourceFolderWatcher()
        let index = MockProvidersIndexService()
        let notifications = MockNotificationService()

        init() {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("te-custom-\(UUID().uuidString)", isDirectory: true)
            paths = CustomSourcePaths(home: root.appendingPathComponent("home", isDirectory: true))
            shared = root.appendingPathComponent("shared", isDirectory: true)
            suiteName = "te-custom-tests-\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suiteName)!
            try? FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }

        func providers() -> ProvidersStore {
            ProvidersStore(codex: ProviderUsageStore(
                source: MockUsageSource(descriptor: ProviderRegistry.codex),
                notificationService: MockNotificationService()
            ))
        }

        func store(_ providers: ProvidersStore) -> CustomSourcesStore {
            CustomSourcesStore(
                providersStore: providers,
                defaults: defaults,
                paths: paths,
                watcher: watcher,
                sharedDirectory: shared,
                indexService: index,
                notificationService: notifications,
                makeStore: { [paths, shared] record, descriptor in
                    ProviderUsageStore(
                        source: LocalFileUsageSource(
                            record: record,
                            paths: paths,
                            sharedFile: ProviderSharedFileService(fileName: descriptor.storage.sharedFile, rootDirectoryURL: shared),
                            descriptor: descriptor
                        ),
                        notificationService: MockNotificationService()
                    )
                }
            )
        }

        func save(_ records: [CustomSourceRecord]) {
            defaults.set(try? JSONEncoder().encode(records), forKey: CustomSourcesStore.storageKey)
        }

        func writeFile(_ slug: String, _ json: String) throws {
            paths.ensureSourcesFolder()
            try Data(json.utf8).write(to: paths.file(for: slug), options: .atomic)
        }
    }

    private static func fileJSON(percent: Double, updatedAt: Date = Date()) -> String {
        """
        { "version": 1, "updatedAt": \(Int(updatedAt.timeIntervalSince1970)), "plan": "pro",
          "windows": [
            { "id": "monthly", "label": "Credits", "percent": \(percent), "resetsAt": \(Int(updatedAt.timeIntervalSince1970) + 864000), "windowSeconds": 2592000 },
            { "id": "fast", "label": "Fast", "used": 1, "limit": 4 }
          ] }
        """
    }

    private func wait(until condition: () -> Bool, timeout: TimeInterval = 3) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - Launch

    @Test("added sources are registered when the store is built, so the settings built after know them")
    func registeredAtLaunch() {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let active = CustomSourceRecord(id: CustomSourceRecord.newID(), slug: "amp", name: "Amp", isPending: false, seedWindowIDs: ["monthly"])
        let pending = CustomSourceRecord(id: CustomSourceRecord.newID(), slug: "cursor", name: "Cursor")
        fixture.save([active, pending])

        let registry = ProviderRegistry()
        ProviderRegistry.$current.withValue(registry) {
            UserDefaults.standard.set(true, forKey: ProviderStorageKeys.namespaced(active.id).enabled)
            defer { UserDefaults.standard.removeObject(forKey: ProviderStorageKeys.namespaced(active.id).enabled) }

            let providers = fixture.providers()
            let store = fixture.store(providers)
            #expect(store.records.map(\.id) == [active.id, pending.id])
            #expect(registry.descriptor(for: active.id)?.displayName == "Amp")
            #expect(registry.descriptor(for: pending.id) == nil, "a pending source has nothing to show yet")
            #expect(providers.store(for: active.id) != nil)
            #expect(registry.descriptor(for: active.id)?.seeds.windows == [.id("w.monthly")])

            let settings = SettingsStore(notificationService: MockNotificationService(), tokenProvider: MockTokenProvider())
            #expect(settings.isProviderEnabled(active.id))
            #expect(settings.activeProviders.contains(active.id))
        }
    }

    @Test("records that could escape their folder or pass for a built-in provider are dropped")
    func unsafeRecordsDropped() {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let good = CustomSourceRecord(id: CustomSourceRecord.newID(), slug: "amp", name: "Amp", isPending: false)
        let badSlug = CustomSourceRecord(id: CustomSourceRecord.newID(), slug: "../evil", name: "Evil", isPending: false)
        let builtIn = CustomSourceRecord(id: .codex, slug: "codex", name: "Codex", isPending: false)
        let sameSlug = CustomSourceRecord(id: CustomSourceRecord.newID(), slug: "amp", name: "Amp 2", isPending: false)
        fixture.save([good, badSlug, builtIn, sameSlug])
        #expect(CustomSourcesStore.load(from: fixture.defaults).map(\.id) == [good.id])
    }

    // MARK: - The guided screen

    @Test("pending, then a sample file, then added: seeded from the file's first windows")
    func pendingToActive() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let registry = ProviderRegistry()
        try ProviderRegistry.$current.withValue(registry) {
            let providers = fixture.providers()
            let store = fixture.store(providers)

            let record = store.beginPending(name: "  Meta Muse ", icon: .symbol("cpu"), kind: .website, note: "team plan")
            #expect(record.slug == "meta-muse")
            #expect(record.name == "Meta Muse")
            #expect(record.isPending)
            #expect(fixture.watcher.isWatching)
            #expect(FileManager.default.fileExists(atPath: fixture.paths.sources.path))
            #expect(store.proposedSlug(for: "Meta Muse") == "meta-muse-2")
            #expect(store.prompt(for: record).contains(fixture.paths.file(for: "meta-muse").path))

            #expect(store.read(record) == .invalid([.missing]))
            #expect(store.writeSample(for: record))
            #expect(!store.writeSample(for: record), "never over an existing file")
            let document = try #require(store.read(record).document)
            #expect(document.windows.count == 2)

            let active = try #require(store.activate(record.id, document: document))
            #expect(!active.isPending)
            #expect(active.seedWindowIDs == ["monthly", "weekly"])
            #expect(providers.store(for: record.id) != nil)
            #expect(registry.descriptor(for: record.id)?.glyph == .symbol("cpu"))
            #expect(fixture.index.entries.map(\.id) == ["codex", "copilot", "gemini", record.id.rawValue])
            #expect(CustomSourcesStore.load(from: fixture.defaults).first?.isPending == false)
        }
    }

    @Test("renaming a pending source moves its slug while no file holds the old one")
    func updatePending() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        try ProviderRegistry.$current.withValue(ProviderRegistry()) {
            let store = fixture.store(fixture.providers())
            let record = store.beginPending(name: "Amp", icon: .initial, kind: .cli, note: "")
            store.updatePending(record.id, name: "Ampcode", icon: .initial, kind: .api, note: "x")
            let renamed = try #require(store.record(for: record.id))
            #expect(renamed.slug == "ampcode")
            #expect(renamed.kind == .api)
            try fixture.writeFile("ampcode", "{}")
            store.updatePending(record.id, name: "Something else", icon: .initial, kind: .api, note: "x")
            #expect(store.record(for: record.id)?.slug == "ampcode", "a file already sits under the slug")
        }
    }

    // MARK: - Watching

    @Test("a change to a source's file refreshes that source's store, from the file")
    func fileChangeRefreshes() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let registry = ProviderRegistry()
        let record = CustomSourceRecord(id: CustomSourceRecord.newID(), slug: "amp", name: "Amp", isPending: false)
        fixture.save([record])
        try fixture.writeFile("amp", Self.fileJSON(percent: 20))

        try await ProviderRegistry.$current.withValue(registry) {
            let providers = fixture.providers()
            let store = fixture.store(providers)
            store.start()
            let source = try #require(providers.store(for: record.id))
            source.setEnabled(true)
            try await wait { source.windowSnapshots.first?.pct == 20 }
            #expect(source.windowSnapshots.first?.pct == 20)
            #expect(source.windowSnapshots.first?.title == "Credits")
            #expect(source.plan == "pro")

            try fixture.writeFile("amp", Self.fileJSON(percent: 55))
            fixture.watcher.emit(["amp", "someone-else"])
            try await wait { source.windowSnapshots.first?.pct == 55 }
            #expect(source.windowSnapshots.first?.pct == 55)
            source.setEnabled(false)
        }
    }

    // MARK: - Removing

    @Test("removal forgets the source, its keys, caches, icon and alerts, and leaves the user's file")
    func removal() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let registry = ProviderRegistry()
        let record = CustomSourceRecord(id: CustomSourceRecord.newID(), slug: "amp", name: "Amp", isPending: false)
        fixture.save([record])
        try fixture.writeFile("amp", Self.fileJSON(percent: 20))

        try await ProviderRegistry.$current.withValue(registry) {
            let providers = fixture.providers()
            let store = fixture.store(providers)
            store.start()
            let source = try #require(providers.store(for: record.id))
            source.setEnabled(true)
            try await wait { source.lastReading != nil }

            let descriptor = ProviderDescriptor.customSource(record)
            let cache = fixture.shared.appendingPathComponent(descriptor.storage.sharedFile)
            #expect(FileManager.default.fileExists(atPath: cache.path))
            let icon = fixture.shared.appendingPathComponent("provider-\(record.id.rawValue)-icon-abcd1234.png")
            try Data("png".utf8).write(to: icon)
            fixture.defaults.set(true, forKey: descriptor.storage.enabled)
            fixture.defaults.set(42, forKey: "lastLevel_\(record.id.rawValue):monthly")
            fixture.defaults.set("kept", forKey: "unrelated")

            var removed: [ProviderID] = []
            let subscription = store.sourceRemoved.sink { removed.append($0) }
            defer { subscription.cancel() }

            store.remove(record.id)

            #expect(removed == [record.id])
            #expect(store.records.isEmpty)
            #expect(providers.store(for: record.id) == nil)
            #expect(registry.descriptor(for: record.id) == nil)
            #expect(!source.isEnabled)
            #expect(fixture.notifications.providerPurges.map(\.provider) == [record.id])
            #expect(fixture.notifications.providerPurges.first?.windowIDs.contains("w.monthly") == true)
            #expect(fixture.defaults.object(forKey: descriptor.storage.enabled) == nil)
            #expect(fixture.defaults.object(forKey: "lastLevel_\(record.id.rawValue):monthly") == nil)
            #expect(fixture.defaults.string(forKey: "unrelated") == "kept")
            #expect(!FileManager.default.fileExists(atPath: cache.path))
            #expect(!FileManager.default.fileExists(atPath: icon.path))
            #expect(FileManager.default.fileExists(atPath: fixture.paths.file(for: "amp").path), "the user's file stays")
            #expect(fixture.index.entries.map(\.id) == ["codex", "copilot", "gemini"])
            #expect(!fixture.watcher.isWatching)
            #expect(CustomSourcesStore.load(from: fixture.defaults).isEmpty)
        }
    }

    @Test("the settings purge a removed source's segments, elements and section")
    func settingsPurge() {
        let fake = FakeProviderTests.fake
        let registry = ProviderRegistry(registering: [fake])
        ProviderRegistry.$current.withValue(registry) {
            let keys = ["menuBarComposition", "popoverComposition", "sectionOrder", "provider.fake-monthly.enabled",
                        "provider.fake-monthly.seededInAllMode", "activeProviderMode"]
            for key in keys { UserDefaults.standard.removeObject(forKey: key) }
            defer { for key in keys { UserDefaults.standard.removeObject(forKey: key) } }

            let settings = SettingsStore(notificationService: MockNotificationService(), tokenProvider: MockTokenProvider())
            settings.setProviderEnabled(fake.id, true)
            #expect(settings.menuBarComposition.segments.contains { $0.provider == fake.id })
            #expect(settings.popoverComposition.elements.contains { $0.provider == fake.id })

            settings.purgeProvider(fake.id)
            #expect(!settings.menuBarComposition.segments.contains { $0.provider == fake.id })
            #expect(!settings.popoverComposition.elements.contains { $0.provider == fake.id })

            settings.purgeProvider(.codex)
            #expect(ProviderRegistry.descriptor(for: .codex) != nil, "a built-in provider is never purged")
        }
    }
}
