import Foundation
import Testing

/// How a custom source reads on the dashboard: the file's order, and pacing
/// words of a day or a month rather than a week's.
@Suite("Custom source display")
@MainActor
struct CustomSourceDisplayTests {

    private static let record = CustomSourceRecord(id: CustomSourceRecord.newID(), slug: "amp", name: "Amp", isPending: false)

    private static func window(_ id: String, pct: Double, days: Double, resetIn: Double, now: Date) -> ProviderWindow {
        ProviderWindow(id: id, title: id, usedPercent: pct, resetsAt: now.addingTimeInterval(resetIn * 86_400), duration: days * 86_400)
    }

    @Test("the glance card shows a custom source's first listed window; Codex keeps the shortest")
    func heroFollowsFileOrder() {
        let now = Date()
        let listed = ProviderWindowResolver.windows([
            Self.window("credits", pct: 62.5, days: 30, resetIn: 12, now: now),
            Self.window("fast", pct: 36, days: 7, resetIn: 3, now: now),
        ], now: now, keepOrder: true)
        ProviderRegistry.$current.withValue(ProviderRegistry(registering: [.customSource(Self.record)])) {
            let hero = ProviderHeroWindow.resolve(pinned: nil, candidates: listed, provider: Self.record.id)
            #expect(hero?.id == "credits")
            #expect(ProviderHeroWindow.ordered(listed, provider: Self.record.id).map { $0.id } == ["credits", "fast"])
            #expect(ProviderHeroWindow.resolve(pinned: "fast", candidates: listed, provider: Self.record.id)?.id == "fast")

            #expect(ProviderHeroWindow.resolve(pinned: nil, candidates: listed, provider: .codex)?.id == "fast")
            #expect(ProviderHeroWindow.ordered(listed, provider: .codex).map { $0.id } == ["fast", "credits"])
        }
    }

    @Test("a monthly or daily window paces in its own words, in every zone; Codex keeps the week's")
    func pacingWords() throws {
        let now = Date()
        let english = try CustomSourceDecoderTests.catalog("en")
        let french = try CustomSourceDecoderTests.catalog("fr")
        // Halfway through each window, so the even pace is 50%.
        let cases: [(PacingZone, Double)] = [(.chill, 20), (.onTrack, 50), (.warning, 65), (.hot, 90)]
        for (cadence, days, prefix) in [(WindowCadence.monthly, 30.0, "pacing.monthly."), (.daily, 1.0, "pacing.daily.")] {
            for (zone, pct) in cases {
                let window = Self.window("w", pct: pct, days: days, resetIn: days / 2, now: now)
                #expect(window.cadence == cadence)
                let worded = try #require(ProviderWindowResolver.snapshot(for: window, now: now, wordedPools: true).pacing)
                #expect(worded.zone == zone, "\(cadence) at \(pct)%")
                #expect(worded.message.hasPrefix(prefix), "\(cadence) \(zone): \(worded.message)")
                let codex = try #require(ProviderWindowResolver.snapshot(for: window, now: now).pacing)
                #expect(codex.message.hasPrefix("pacing.weekly."), "Codex keeps the week's words")
            }
            for keys in PacingCalculator.messageKeys(cadence.messagePool(worded: true)).values {
                for key in keys {
                    #expect(english[key] != nil, "no English \(key)")
                    #expect(french[key] != nil, "no French \(key)")
                }
            }
        }
    }

    @Test("a custom source's store keeps the file's order and paces a month in a month's words")
    func storeUsesBoth() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("te-display-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = CustomSourcePaths(home: root)
        paths.ensureSourcesFolder()
        let now = Int(Date().timeIntervalSince1970)
        try Data("""
        { "updatedAt": \(now), "windows": [
          { "id": "credits", "label": "Credits", "percent": 62.5, "resetsAt": \(now + 15 * 86_400), "windowSeconds": 2592000 },
          { "id": "fast", "label": "Fast model", "used": 180, "limit": 500, "resetsAt": \(now + 3 * 86_400), "windowSeconds": 604800 }
        ] }
        """.utf8).write(to: paths.file(for: "amp"))
        let registry = ProviderRegistry(registering: [.customSource(Self.record)])
        try await ProviderRegistry.$current.withValue(registry) {
            let store = ProviderUsageStore(
                source: LocalFileUsageSource(record: Self.record, paths: paths, sharedFile: MockProviderSharedFileService()),
                notificationService: MockNotificationService()
            )
            store.setEnabled(true)
            let deadline = Date().addingTimeInterval(3)
            while store.windowSnapshots.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
            #expect(store.windowSnapshots.map { $0.title } == ["Credits", "Fast model"])
            let monthly = try #require(store.windowSnapshots.first?.pacing)
            #expect(monthly.message.hasPrefix("pacing.monthly."))
            store.setEnabled(false)
        }
    }
}
