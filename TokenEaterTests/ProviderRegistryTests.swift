import Testing
import Foundation

/// The provider identity: what a `ProviderID` may be, how a `ProviderMode`
/// is stored, and what every registered provider has to declare. A provider
/// added later must pass the same checks, which is what keeps a `default:`
/// in a switch from hiding a provider nobody described.
@Suite("Provider identity and registry")
@MainActor
struct ProviderRegistryTests {

    // MARK: - ProviderID

    @Test("Valid ids: lowercase ASCII, digits and dashes, up to 64 characters", arguments: [
        "claude", "codex", "copilot", "gemini", "custom-0f8fad5b-d9cb-469f-a165-70867728950e",
        "a", "x1", String(repeating: "a", count: 64),
    ])
    func acceptsValidIDs(raw: String) {
        #expect(ProviderID(rawValue: raw)?.rawValue == raw)
    }

    @Test("Refused: the mode and account vocabularies, uppercase, too long, empty, other characters", arguments: [
        "all", "main", "acct-x", "acct-", "acct-work",
        "Claude", "CODEX", "claudeWork",
        String(repeating: "a", count: 65), "",
        "co dex", "codex.json", "co_dex", "../x", "codex/", "é",
    ])
    func refusesInvalidIDs(raw: String) {
        #expect(ProviderID(rawValue: raw) == nil)
        #expect(!ProviderID.isValid(raw))
    }

    @Test("An id decodes from one string and refuses an invalid one")
    func idCoding() throws {
        let data = try JSONEncoder().encode([ProviderID.claude, .codex])
        #expect(String(data: data, encoding: .utf8) == #"["claude","codex"]"#)
        #expect(try JSONDecoder().decode([ProviderID].self, from: data) == [.claude, .codex])
        for raw in ["main", "all", "Codex", ""] {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(ProviderID.self, from: Data("\"\(raw)\"".utf8))
            }
        }
    }

    @Test("An unregistered id names itself and supports nothing")
    func unregisteredID() throws {
        let windsurf = try #require(ProviderID(rawValue: "windsurf"))
        #expect(ProviderRegistry.descriptor(for: windsurf) == nil)
        #expect(windsurf.displayName == "windsurf")
        for capability in ProviderCapability.allCases {
            #expect(capability.support(for: windsurf) == .none)
        }
    }

    // MARK: - ProviderMode

    @Test("A mode round-trips through its raw value", arguments: ["all", "claude", "codex"])
    func modeRoundTrip(raw: String) throws {
        let mode = try #require(ProviderMode(rawValue: raw))
        #expect(mode.rawValue == raw)
        #expect(mode.id == raw)
        #expect(mode.provider?.rawValue == (raw == "all" ? nil : raw))
        #expect(mode.storageSuffix == (raw == "all" ? "" : "." + raw))
        let data = try JSONEncoder().encode(mode)
        #expect(String(data: data, encoding: .utf8) == "\"\(raw)\"")
        #expect(try JSONDecoder().decode(ProviderMode.self, from: data) == mode)
    }

    @Test("A valid id no descriptor registers is a mode in code, but not one read back")
    func unregisteredProviderMode() throws {
        let windsurf = try #require(ProviderID(rawValue: "windsurf"))
        let mode = ProviderMode.provider(windsurf)
        #expect(mode.rawValue == "windsurf")
        #expect(mode.storageSuffix == ".windsurf")
        #expect(mode.shows(windsurf) && !mode.shows(.claude) && mode.shows(nil))
        #expect(mode.localizedLabel == "windsurf")
        // Stored by a newer build and read after a downgrade: no mode.
        #expect(ProviderMode(rawValue: "windsurf") == nil)
        #expect(ProviderMode(rawValue: "custom-1") == nil)
    }

    @Test("Anything that is neither all nor a registered id is no mode", arguments: [
        "claudeWork", "Codex", "ALL", "", "main", "acct-work", "co dex", "windsurf",
    ])
    func unknownModeIsNil(raw: String) {
        #expect(ProviderMode(rawValue: raw) == nil)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ProviderMode.self, from: Data("\"\(raw)\"".utf8))
        }
    }

    @Test("The named modes are the provider modes of the built-in ids")
    func namedModes() throws {
        #expect(ProviderMode.claude == .provider(.claude))
        #expect(ProviderMode.codex == .provider(.codex))
        #expect(ProviderMode.all.provider == nil)
        #expect(ProviderMode.allCases == [.all, .claude, .codex, .provider(.copilot), .provider(.gemini)])
    }

    @Test("A launch reopens a stored mode only while its provider is on")
    func restorableMode() {
        let both: [ProviderID] = [.claude, .codex]
        #expect(SettingsStore.restorableMode(nil, activeProviders: both) == .all)
        #expect(SettingsStore.restorableMode("all", activeProviders: both) == .all)
        #expect(SettingsStore.restorableMode("codex", activeProviders: both) == .codex)
        #expect(SettingsStore.restorableMode("claude", activeProviders: both) == .claude)
        #expect(SettingsStore.restorableMode("codex", activeProviders: [.claude]) == .all)
        #expect(SettingsStore.restorableMode("claude", activeProviders: [.codex]) == .all)
        #expect(SettingsStore.restorableMode("windsurf", activeProviders: both) == .all)
        #expect(SettingsStore.restorableMode("claudeWork", activeProviders: both) == .all)
        #expect(SettingsStore.restorableMode("all", activeProviders: []) == .all)
    }

    // MARK: - Registry

    @Test("Claude, Codex, GitHub Copilot, then Gemini, ids unique, the old allCases follow the registry")
    func registryOrder() {
        #expect(ProviderRegistry.ids == [.claude, .codex, .copilot, .gemini])
        #expect(Set(ProviderRegistry.ids).count == ProviderRegistry.all.count)
        #expect(ProviderID.allCases == ProviderRegistry.ids)
        #expect(ProviderRegistry.descriptor(for: .claude)?.id == .claude)
        #expect(ProviderRegistry.descriptor(for: .codex)?.id == .codex)
    }

    @Test("Every descriptor is complete: a name in both catalogs, its own glyph, every capability declared")
    func descriptorsAreComplete() throws {
        let english = try Self.catalog("en")
        let french = try Self.catalog("fr")
        var glyphs: [String] = []
        for descriptor in ProviderRegistry.all {
            let id = descriptor.id.rawValue
            #expect(english[descriptor.displayNameKey] != nil, "\(id): no English name")
            #expect(french[descriptor.displayNameKey] != nil, "\(id): no French name")
            #expect(english[descriptor.displayNameKey] == descriptor.fallbackName, "\(id): fallback differs")
            #expect(!descriptor.fallbackName.isEmpty)
            #expect(descriptor.displayName == descriptor.fallbackName)
            glyphs.append(String(describing: descriptor.glyph))

            #expect(Set(descriptor.capabilities.keys) == Set(ProviderCapability.allCases),
                    "\(id): every capability must be declared, none included")
            for case .partial(let key) in descriptor.capabilities.values {
                #expect(english[key] != nil, "\(id): no English reason \(key)")
                #expect(french[key] != nil, "\(id): no French reason \(key)")
            }

            #expect(!descriptor.setup.loginCommand.isEmpty, "\(id): no login command")
            #expect(!descriptor.storage.enabled.isEmpty)
            #expect(!descriptor.storage.sharedFile.isEmpty)
        }
        #expect(Set(glyphs).count == glyphs.count, "two providers share a mark")
    }

    @Test("Codex keeps every name it shipped with")
    func codexStorageKeysUnchanged() {
        let codex = ProviderRegistry.codex.storage
        #expect(codex.enabled == "codexEnabled")
        #expect(codex.seededInAllMode == "codexSeededInAllMode")
        #expect(codex.seededInAllMode == SettingsStore.codexSeededInAllKey)
        #expect(codex.sharedFile == "codex.json")
        #expect(codex.historyCache == "codex-history-cache.json")
        #expect(codex.notificationsEnabled == "notifCodexEnabled")
        #expect(codex.alertSurfaces == ["codexSession", "codexWeekly"])
        #expect(ProviderRegistry.codex.setup.loginCommand == "codex login")
    }

    @Test("Claude keeps every name it shipped with")
    func claudeStorageKeysUnchanged() {
        let claude = ProviderRegistry.claude.storage
        #expect(claude.enabled == "claudeEnabled")
        #expect(claude.seededInAllMode == nil)
        #expect(claude.sharedFile == "shared.json")
        #expect(claude.historyCache == "history-cache.json")
        #expect(claude.notificationsEnabled == "notifClaudeEnabled")
        #expect(claude.alertSurfaces == ["fiveHour", "weekly", "sonnet", "fable"])
    }

    @Test("The capability table reads the same as before the registry")
    func capabilityTable() {
        #expect(ProviderCapability.history.support(for: .claude) == .full)
        #expect(ProviderCapability.history.support(for: .codex)
                == .partial(String(localized: "capability.history.partial")))
        #expect(ProviderCapability.widgets.support(for: .claude)
                == .partial(String(localized: "capability.widgets.claude")))
        #expect(ProviderCapability.widgets.support(for: .codex)
                == .partial(String(localized: "capability.widgets.codex")))
        for capability in [ProviderCapability.perModel, .extraCredits, .agentWatchers, .outageDetection] {
            #expect(capability.support(for: .claude) == .full)
            #expect(capability.support(for: .codex) == .none)
        }
    }

    @Test("A provider added later gets keys derived from its id, clear of every built-in one")
    func namespacedKeys() throws {
        let windsurf = try #require(ProviderID(rawValue: "windsurf"))
        let keys = ProviderStorageKeys.namespaced(windsurf)
        #expect(keys.enabled == "provider.windsurf.enabled")
        #expect(keys.seededInAllMode == "provider.windsurf.seededInAllMode")
        #expect(keys.sharedFile == "provider-windsurf.json")
        #expect(keys.historyCache == "provider-windsurf-history-cache.json")
        let builtIn = ProviderRegistry.all.flatMap { descriptor -> [String] in
            let s = descriptor.storage
            return [s.enabled, s.sharedFile, s.historyCache, s.notificationsEnabled] + [s.seededInAllMode].compactMap { $0 }
        }
        let derived = [keys.enabled, keys.sharedFile, keys.historyCache, keys.notificationsEnabled, keys.seededInAllMode]
            .compactMap { $0 }
        #expect(Set(builtIn).isDisjoint(with: derived))
    }

    // MARK: - Helpers

    /// The catalog as shipped, read from the source tree: the test bundle
    /// runs without the app's localizations loaded.
    private static func catalog(_ language: String) throws -> [String: String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Shared/\(language).lproj/Localizable.strings")
        let dictionary = try #require(NSDictionary(contentsOf: url) as? [String: String], "unreadable \(url.path)")
        return dictionary
    }
}
