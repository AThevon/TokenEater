import Foundation
import Testing

/// The tracking switch of GitHub Copilot and Gemini across launches (#361):
/// both are built in, like Claude and Codex, but their switch is stored under
/// their descriptor's key and has to be read back like a custom source's.
@Suite("Provider switches across launches", .serialized)
@MainActor
struct ProviderSwitchRelaunchTests {

    private static let keys = [
        "popoverComposition", "popoverComposition.claude", "popoverComposition.codex",
        "popoverComposition.copilot", "popoverComposition.gemini",
        "menuBarComposition", "menuBarComposition.claude", "menuBarComposition.codex",
        "menuBarComposition.copilot", "menuBarComposition.gemini",
        "dashboardComposition", "dashboardComposition.claude", "dashboardComposition.codex",
        "dashboardComposition.copilot", "dashboardComposition.gemini",
        "activeProviderMode", "codexEnabled", "claudeEnabled", "claudeAccounts.v1", "focusedClaudeAccount",
        "sectionOrder", SettingsStore.codexSeededInAllKey, "popoverConfig",
        "provider.copilot.enabled", "provider.copilot.seededInAllMode",
        "provider.gemini.enabled", "provider.gemini.seededInAllMode",
    ]

    private func clean() {
        for key in Self.keys { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// Cleans before, like the other suites, and after too: a switch left on
    /// for a built-in provider would show up in every store the next suites
    /// build. The body never suspends, so no other main actor suite sees it.
    private func withCleanDefaults(_ body: () throws -> Void) rethrows {
        clean()
        defer { clean() }
        try body()
    }

    /// Each call reads the stored preferences from scratch, as a launch does.
    private func launch() -> SettingsStore {
        SettingsStore(
            notificationService: MockNotificationService(),
            tokenProvider: MockTokenProvider(),
            sharedFileService: MockSharedFileService(),
            codexAuthStateProvider: { .notInstalled }
        )
    }

    private func descriptor(_ id: ProviderID) throws -> ProviderDescriptor {
        try #require(ProviderRegistry.descriptor(for: id))
    }

    @Test("stored on: tracked at launch, and still after the registry changes", arguments: [ProviderID.copilot, .gemini])
    func storedOn(id: ProviderID) throws {
        let key = try descriptor(id).storage.enabled
        withCleanDefaults {
            UserDefaults.standard.set(true, forKey: key)
            let store = launch()
            #expect(store.isProviderEnabled(id))
            #expect(store.activeProviders == [.claude, id])

            store.providersDidChange()
            #expect(store.isProviderEnabled(id))
            #expect(store.otherProvidersEnabled == [id])
        }
    }

    @Test("stored off: stays off at launch and after the registry changes", arguments: [ProviderID.copilot, .gemini])
    func storedOff(id: ProviderID) throws {
        let key = try descriptor(id).storage.enabled
        withCleanDefaults {
            UserDefaults.standard.set(false, forKey: key)
            let store = launch()
            #expect(!store.isProviderEnabled(id))

            store.providersDidChange()
            #expect(!store.isProviderEnabled(id))
            #expect(store.otherProvidersEnabled.isEmpty)
        }
    }

    @Test("switched on or off by the user, the next launch agrees", arguments: [ProviderID.copilot, .gemini])
    func switchedThenRelaunched(id: ProviderID) {
        withCleanDefaults {
            launch().setProviderEnabled(id, true)
            let relaunched = launch()
            #expect(relaunched.isProviderEnabled(id))

            relaunched.setProviderEnabled(id, false)
            #expect(!launch().isProviderEnabled(id))
        }
    }

    @Test("the provider's own mode reopens at the next launch", arguments: [ProviderID.copilot, .gemini])
    func modeRestored(id: ProviderID) {
        withCleanDefaults {
            let store = launch()
            store.setProviderEnabled(id, true)
            store.selectScope(.provider(id))
            #expect(launch().activeProviderMode == .provider(id))
        }
    }

    @Test("Claude and Codex keep their own switch and are never read with the others")
    func claudeAndCodexExcluded() throws {
        let suite = "ProviderSwitchRelaunchTests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(SettingsStore.loadOtherProvidersEnabled(defaults: defaults).isEmpty)

        for provider in ProviderRegistry.builtIn { defaults.set(true, forKey: provider.storage.enabled) }
        #expect(SettingsStore.loadOtherProvidersEnabled(defaults: defaults) == [.copilot, .gemini])
    }

    @Test("already placed in All: a relaunch adds nothing, even once the user removed it", arguments: [ProviderID.copilot, .gemini])
    func seededOnce(id: ProviderID) throws {
        let storage = try descriptor(id).storage
        let flag = try #require(storage.seededInAllMode)
        withCleanDefaults {
            let store = launch()
            store.setProviderEnabled(id, true)
            #expect(UserDefaults.standard.bool(forKey: flag))
            #expect(store.popoverComposition.elements.contains { $0.provider == id })
            #expect(store.menuBarComposition.segments.contains { $0.provider == id })

            let relaunched = launch()
            #expect(relaunched.popoverComposition == store.popoverComposition)
            #expect(relaunched.menuBarComposition == store.menuBarComposition)

            var popover = relaunched.popoverComposition
            popover.elements.removeAll { $0.provider == id }
            relaunched.popoverComposition = popover
            var menuBar = relaunched.menuBarComposition
            menuBar.segments.removeAll { $0.provider == id }
            relaunched.menuBarComposition = menuBar

            let again = launch()
            #expect(again.isProviderEnabled(id))
            #expect(!again.popoverComposition.elements.contains { $0.provider == id })
            #expect(!again.menuBarComposition.segments.contains { $0.provider == id })
        }
    }

    @Test("on but never placed in All: the launch places it once, without doubling what is there", arguments: [ProviderID.copilot, .gemini])
    func seededAtLaunch(id: ProviderID) throws {
        let storage = try descriptor(id).storage
        let flag = try #require(storage.seededInAllMode)
        withCleanDefaults {
            UserDefaults.standard.set(true, forKey: storage.enabled)
            let first = launch()
            let elements = first.popoverComposition.elements.filter { $0.provider == id }.count
            let segments = first.menuBarComposition.segments.filter { $0.provider == id }.count
            #expect(elements > 0)
            #expect(segments > 0)
            #expect(UserDefaults.standard.bool(forKey: flag))

            // Even with the flag lost, a layout showing the provider is left alone.
            UserDefaults.standard.removeObject(forKey: flag)
            let second = launch()
            #expect(second.popoverComposition.elements.filter { $0.provider == id }.count == elements)
            #expect(second.menuBarComposition.segments.filter { $0.provider == id }.count == segments)
        }
    }
}
