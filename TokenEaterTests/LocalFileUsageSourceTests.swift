import Foundation
import Testing

@Suite("Local file usage source", .serialized)
@MainActor
struct LocalFileUsageSourceTests {

    @MainActor
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("te-local-\(UUID().uuidString)", isDirectory: true)
        lazy var paths = CustomSourcePaths(home: root)
        let cache = MockProviderSharedFileService()
        let record = CustomSourceRecord(id: CustomSourceRecord.newID(), slug: "amp", name: "Amp", isPending: false)

        lazy var source = LocalFileUsageSource(record: record, paths: paths, sharedFile: cache)

        func write(_ json: String) throws {
            paths.ensureSourcesFolder()
            try Data(json.utf8).write(to: paths.file(for: "amp"), options: .atomic)
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func fetch(_ source: LocalFileUsageSource) async throws -> UsageReading {
        let credential = try #require(source.currentCredential())
        return try await source.fetch(with: credential, proxy: nil)
    }

    private func problem(_ source: LocalFileUsageSource) async -> String? {
        do {
            _ = try await fetch(source)
            return nil
        } catch let problem as UsageSourceProblem {
            return problem.message
        } catch {
            return "unexpected \(error)"
        }
    }

    @Test("a file has no login: always readable, never asking anyone to sign in, and never a fast poll")
    func noLogin() {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        #expect(fixture.source.authState().isTrackable)
        #expect(fixture.source.currentCredential() != nil)
        #expect(!fixture.source.credentialsChanged())
        #expect(fixture.source.watchedPaths.isEmpty, "the folder has its own watcher")
        #expect(fixture.source.readsLocally)
        #expect(fixture.source.transcriptFormat == nil)

        let store = ProviderUsageStore(source: fixture.source, notificationService: MockNotificationService())
        store.switchToFastMode()
        #expect(store.currentSpeed == .normal)
    }

    @Test("a valid file becomes a reading dated by the file, and fills the widget's cache")
    func validFile() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("""
        { "updatedAt": 1797501600, "plan": "Pro", "refreshSeconds": 900,
          "windows": [ { "id": "orbs", "label": "Orbs", "percent": 85 } ], "balance": { "value": 2 } }
        """)
        let reading = try await fetch(fixture.source)
        #expect(reading.payload.windows.map(\.id) == ["orbs"])
        #expect(reading.plan == "Pro")
        #expect(reading.measuredAt == Date(timeIntervalSince1970: 1_797_501_600))
        #expect(reading.staleAfter == 1800)
        #expect(fixture.cache.cachedReading?.payload == reading.payload)
        #expect(fixture.cache.cachedReading?.measuredAt == reading.measuredAt)
        #expect(fixture.source.cachedReading()?.reading.staleAfter == 1800)
        let check = await fixture.source.testConnection(proxy: nil)
        #expect(check.success)
    }

    @Test("a missing file, a malformed one and the script's own error are problems in plain words")
    func problems() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        #expect(await problem(fixture.source) != nil)
        #expect(fixture.cache.problem != nil)

        try fixture.write(#"{ "updatedAt": 1797501600, "windows": [ { "percent": 120 } ] }"#)
        #expect(await problem(fixture.source) != nil)
        #expect(!(await fixture.source.testConnection(proxy: nil)).success)

        try fixture.write(#"{ "updatedAt": 1797501600, "error": "Not logged in: run amp login" }"#)
        let scriptSays = try #require(await problem(fixture.source))
        #expect(scriptSays.contains("Not logged in: run amp login"))

        try fixture.write(#"{ "updatedAt": 1797501600, "windows": [ { "percent": 1 } ] }"#)
        #expect(await problem(fixture.source) == nil)
        #expect(fixture.cache.problem == nil, "a good read clears the problem")
    }

    @Test("the store shows the problem, keeps the last numbers, dates them by the file and greys them once late")
    func storeBehaviour() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let registry = ProviderRegistry(registering: [.customSource(fixture.record)])
        try await ProviderRegistry.$current.withValue(registry) {
            let measured = Date().addingTimeInterval(-120)
            try fixture.write(#"{ "updatedAt": \#(Int(measured.timeIntervalSince1970)), "windows": [ { "id": "orbs", "percent": 40 } ] }"#)
            let store = ProviderUsageStore(source: fixture.source, notificationService: MockNotificationService())
            store.setEnabled(true)
            try await waitFor { store.lastReading != nil }
            #expect(store.errorState == .none)
            #expect(abs((store.lastUpdate ?? .distantPast).timeIntervalSince(measured)) < 1)
            #expect(store.lastNumbersDate == nil)
            #expect(store.lateSince() == nil)

            try fixture.write(#"{ "updatedAt": \#(Int(Date().timeIntervalSince1970)), "error": "Offline" }"#)
            await store.refresh(force: true)
            #expect(store.errorState == .networkError)
            #expect(store.sourceProblem?.contains("Offline") == true)
            #expect(store.windowSnapshots.first?.pct == 40, "the last numbers stay")
            #expect(store.lateSince(now: Date().addingTimeInterval(3 * 3600)) != nil, "an hour late by default")

            try fixture.write(#"{ "updatedAt": \#(Int(Date().timeIntervalSince1970)), "windows": [ { "id": "orbs", "percent": 41 } ] }"#)
            await store.refresh(force: true)
            #expect(store.sourceProblem == nil)
            #expect(store.errorState == .none)
            #expect(store.windowSnapshots.first?.pct == 41)
            store.setEnabled(false)
        }
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
