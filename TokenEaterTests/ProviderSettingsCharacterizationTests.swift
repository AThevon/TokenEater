import Testing
import Foundation

/// Characterization of what `SettingsStore` makes of the provider
/// preferences a 6.x install has stored: the active mode, the section order,
/// and Codex's one-time place in the All layouts. Frozen before the provider
/// foundation turns `ProviderMode` and the Codex kinds into data, so the
/// refactor can prove an existing install restores exactly what it did.
///
/// Some of what was pinned here was surprising rather than designed. It was
/// pinned anyway: changing it is a decision for its own PR, not a side effect
/// of the refactor. The provider identity PR made two such decisions, marked
/// where they changed an expectation.
@Suite("Provider characterization: settings", .serialized)
@MainActor
struct ProviderSettingsCharacterizationTests {

    private static let keys = [
        "popoverComposition", "popoverComposition.claude", "popoverComposition.codex",
        "menuBarComposition", "menuBarComposition.claude", "menuBarComposition.codex",
        "dashboardComposition", "dashboardComposition.claude", "dashboardComposition.codex",
        "activeProviderMode", "codexEnabled", "claudeEnabled",
        "claudeAccounts.v1", "focusedClaudeAccount", "heroWindows",
        "sectionOrder", "dashboardLayout", SettingsStore.codexSeededInAllKey,
        "popoverConfig",
    ]

    private static let work = AccountID(rawValue: "acct-work")

    /// Clean before each test, never after (the suite convention).
    private func clean() {
        let defaults = UserDefaults.standard
        for key in Self.keys { defaults.removeObject(forKey: key) }
        for key in defaults.dictionaryRepresentation().keys
        where key.contains(".acct-") || key.hasSuffix(".claudeWork") {
            defaults.removeObject(forKey: key)
        }
    }

    private func makeStore(codexLogin: Bool = false) -> SettingsStore {
        SettingsStore(
            notificationService: MockNotificationService(),
            tokenProvider: MockTokenProvider(),
            sharedFileService: MockSharedFileService(),
            codexAuthStateProvider: {
                codexLogin ? .chatgpt(accountId: "a", planType: "plus", expiresAt: nil) : .notInstalled
            }
        )
    }

    private func save<T: Encodable>(_ value: T, forKey key: String) {
        UserDefaults.standard.set(try! JSONEncoder().encode(value), forKey: key)
    }

    private func stored<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func uuid(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))!
    }

    /// Classic with fixed ids, so the ids that survive a seeding can be checked.
    private static var classicPopover: PopoverComposition {
        var composition = PopoverBuiltinTemplate.classic.composition
        for index in composition.elements.indices { composition.elements[index].id = uuid(100 + index) }
        return composition
    }

    private static func classicBar(style: MenuBarSegmentStyle = .labelValue) -> MenuBarComposition {
        MenuBarComposition(segments: [
            MenuBarSegment(id: uuid(1), kind: .session, style: style),
            MenuBarSegment(id: uuid(2), kind: .weekly, style: style),
        ])
    }

    private static func shape(_ composition: PopoverComposition) -> [String] {
        composition.elements.map {
            "\($0.kind.rawValue)/\($0.style.rawValue)/\($0.width.rawValue)"
                + "/\($0.isHidden ? "hidden" : "shown")/\($0.options.content.rawValue)"
                + "/\($0.options.showReset ? "reset" : "-")/\($0.account?.rawValue ?? "-")"
        }
    }

    private static func shape(_ composition: MenuBarComposition) -> [String] {
        composition.segments.map {
            "\($0.kind.rawValue)/\($0.style.rawValue)/\($0.isHidden ? "hidden" : "shown")"
                + "/\($0.options.pacingShape.rawValue)/\($0.options.resetFormat.rawValue)/\($0.account?.rawValue ?? "-")"
        }
    }

    private static let classicWithCodexShape = [
        "planBadge/badge/half/shown/percent/-/-",
        "refreshButton/actionButton/half/shown/percent/-/-",
        "session/gaugeRing/half/shown/percent/reset/-",
        "weekly/gaugeRing/half/shown/percent/reset/-",
        "sessionPacing/paceBar/full/shown/percent/-/-",
        "weeklyPacing/paceBar/full/shown/percent/-/-",
        "codexSession/chip/half/shown/percent/reset/-",
        "codexWeekly/chip/half/shown/percent/reset/-",
        "watchers/utilityRow/full/shown/percent/-/-",
        "timestamp/utilityRow/full/shown/percent/-/-",
        "openButton/actionButton/full/shown/percent/-/-",
        "quitButton/actionButton/full/shown/percent/-/-",
    ]

    // MARK: - activeProviderMode

    @Test("a stored mode is restored as is, with its key suffix", arguments: [
        ("all", ProviderMode.all, ""),
        ("claude", ProviderMode.claude, ".claude"),
        ("codex", ProviderMode.codex, ".codex"),
    ])
    func storedModeIsRestored(raw: String, mode: ProviderMode, suffix: String) {
        clean()
        UserDefaults.standard.set(true, forKey: "codexEnabled")
        UserDefaults.standard.set(raw, forKey: "activeProviderMode")
        let store = makeStore()
        #expect(store.activeProviderMode == mode)
        #expect(store.compositionSuffix == suffix)
        #expect(UserDefaults.standard.string(forKey: "activeProviderMode") == raw)
    }

    // Changed on purpose by the provider identity refactor: an unknown
    // stored mode used to read as All while the stored string stayed until
    // the next switch. A launch now writes All back, as a switch would.
    @Test("an unknown mode reads as All and is written back as All; a missing one stays missing")
    func unknownModeReadsAll() {
        for raw in ["windsurf", "Codex", "", "claudeWork"] {
            clean()
            UserDefaults.standard.set(true, forKey: "codexEnabled")
            UserDefaults.standard.set(raw, forKey: "activeProviderMode")
            let store = makeStore()
            #expect(store.activeProviderMode == .all, "raw \(raw)")
            #expect(store.compositionSuffix == "", "raw \(raw)")
            #expect(UserDefaults.standard.string(forKey: "activeProviderMode") == "all", "raw \(raw)")
        }

        clean()
        let store = makeStore()
        #expect(store.activeProviderMode == .all)
        #expect(UserDefaults.standard.object(forKey: "activeProviderMode") == nil)
    }

    @Test("the next switch overwrites an unknown stored mode")
    func switchOverwritesUnknownMode() {
        clean()
        UserDefaults.standard.set(true, forKey: "codexEnabled")
        UserDefaults.standard.set("windsurf", forKey: "activeProviderMode")
        let store = makeStore()
        store.activeProviderMode = .codex
        #expect(UserDefaults.standard.string(forKey: "activeProviderMode") == "codex")
        store.activeProviderMode = .all
        #expect(UserDefaults.standard.string(forKey: "activeProviderMode") == "all")
    }

    @Test("the prototype migration turns claudeWork into all and leaves every other value alone")
    func prototypeMigrationOfTheMode() {
        let suite = "ProviderSettingsCharacterization.prototype"
        let defaults = UserDefaults(suiteName: suite)!
        for (raw, expected, changed) in [
            ("claudeWork", "all", true), ("codex", "codex", false), ("claude", "claude", false),
            ("all", "all", false), ("windsurf", "windsurf", false),
        ] {
            defaults.removePersistentDomain(forName: suite)
            defaults.set(raw, forKey: "activeProviderMode")
            #expect(PrototypeAccountMigration.run(defaults: defaults) == changed, "raw \(raw)")
            #expect(defaults.string(forKey: "activeProviderMode") == expected, "raw \(raw)")
        }
        defaults.removePersistentDomain(forName: suite)
    }

    // Changed on purpose by the provider identity refactor: this used to
    // restore Codex mode with Codex off, until the next write to a provider
    // switch. A launch now reconciles the mode the way that write did.
    @Test("a stored Codex mode falls back to All at launch when Codex is off")
    func codexModeRestoredWithCodexOff() {
        clean()
        UserDefaults.standard.set(false, forKey: "codexEnabled")
        UserDefaults.standard.set("codex", forKey: "activeProviderMode")
        let store = makeStore()
        #expect(store.activeProviderMode == .all)
        #expect(store.compositionSuffix == "")
        #expect(store.activeProviders == [.claude])
        #expect(UserDefaults.standard.string(forKey: "activeProviderMode") == "all")

        // Claude mode with Claude off is the same case.
        clean()
        UserDefaults.standard.set(true, forKey: "codexEnabled")
        UserDefaults.standard.set(false, forKey: "claudeEnabled")
        UserDefaults.standard.set("claude", forKey: "activeProviderMode")
        #expect(makeStore().activeProviderMode == .all)
        #expect(UserDefaults.standard.string(forKey: "activeProviderMode") == "all")
    }

    @Test("a restored provider mode loads that mode's own stored layout")
    func restoredModeLoadsItsLayout() {
        clean()
        UserDefaults.standard.set(true, forKey: "codexEnabled")
        UserDefaults.standard.set(true, forKey: SettingsStore.codexSeededInAllKey)
        let codexLayout = PopoverComposition(elements: [
            PopoverElement(id: Self.uuid(900), kind: .codexWeekly, style: .arc, width: .full),
        ])
        save(Self.classicPopover, forKey: "popoverComposition")
        save(codexLayout, forKey: "popoverComposition.codex")
        UserDefaults.standard.set("codex", forKey: "activeProviderMode")
        let store = makeStore()
        #expect(store.popoverComposition.elements == codexLayout.elements)
    }

    // MARK: - sectionOrder

    @Test("the stored section order: known ids in their order, unknown and untracked ones dropped, missing ones appended")
    func storedSectionOrder() {
        clean()
        UserDefaults.standard.set(ClaudeAccountsStorage.encode([
            .defaultMain(),
            ClaudeAccountRecord(id: Self.work, configDir: "/tmp/te-characterization-work", name: "Work", colorHex: "#6366F1"),
        ]), forKey: "claudeAccounts.v1")
        let raw = ["acct-work", "windsurf", "codex", "acct-gone", "Codex", "main", "codex"]
        UserDefaults.standard.set(raw, forKey: "sectionOrder")

        let store = makeStore()
        // GitHub Copilot and Gemini (built in since steps 7 and 8) are sections
        // the stored list does not name yet, so they go at the end.
        #expect(store.orderedSections == [.claude(Self.work), .codex, .claude(.main), .provider(.copilot), .provider(.gemini)])
        #expect(store.orderedSections.map(\.storageID) == ["acct-work", "codex", "main", "copilot", "gemini"])
        // Reading never rewrites the stored list.
        #expect(UserDefaults.standard.stringArray(forKey: "sectionOrder") == raw)
    }

    @Test("with nothing stored the order is main, Codex, then the added accounts, then the other providers")
    func defaultSectionOrder() {
        clean()
        UserDefaults.standard.set(ClaudeAccountsStorage.encode([
            .defaultMain(),
            ClaudeAccountRecord(id: Self.work, configDir: "/tmp/te-characterization-work", name: "Work", colorHex: "#6366F1"),
        ]), forKey: "claudeAccounts.v1")
        let store = makeStore()
        #expect(store.orderedSections == [.claude(.main), .codex, .claude(Self.work), .provider(.copilot), .provider(.gemini)])
        #expect(UserDefaults.standard.object(forKey: "sectionOrder") == nil)
    }

    @Test("section ids: codex, main and acct-<id> only, case sensitive")
    func sectionStorageIDs() {
        #expect(HomeSection.codexID == "codex")
        #expect(HomeSection(storageID: "codex") == .codex)
        #expect(HomeSection(storageID: "main") == .claude(.main))
        #expect(HomeSection(storageID: "acct-work") == .claude(Self.work))
        for raw in ["Codex", "claude", "all", "windsurf", "acct-UPPER", "acct-", ""] {
            #expect(HomeSection(storageID: raw) == nil, "raw \(raw)")
        }
        #expect(HomeSection.codex.provider == .codex)
        #expect(HomeSection.claude(Self.work).provider == .claude)
        #expect(HomeSectionOrder.reconciled(["codex"], accounts: [.main, Self.work])
                == [.codex, .claude(.main), .claude(Self.work), .provider(.copilot), .provider(.gemini)])
        #expect(HomeSectionOrder.reconciled([], accounts: [.main])
                == [.claude(.main), .codex, .provider(.copilot), .provider(.gemini)])
    }

    // MARK: - seedCodexInAllMode

    @Test("turning Codex on in All adds two chips after the last provider element and two segments at the end")
    func seedInAllMode() {
        clean()
        save(Self.classicPopover, forKey: "popoverComposition")
        save(Self.classicBar(), forKey: "menuBarComposition")
        let store = makeStore()
        #expect(!store.codexEnabled)
        #expect(!UserDefaults.standard.bool(forKey: SettingsStore.codexSeededInAllKey))

        store.codexEnabled = true

        #expect(Self.shape(store.popoverComposition) == Self.classicWithCodexShape)
        // The user's own elements keep their ids; the new ones get fresh ids.
        let kept = store.popoverComposition.elements.filter { $0.kind.provider != .codex }.map(\.id)
        #expect(kept == Self.classicPopover.elements.map(\.id))
        #expect(Self.shape(store.menuBarComposition) == [
            "session/labelValue/shown/circle/relative/-",
            "weekly/labelValue/shown/circle/relative/-",
            "codexSession/labelValue/shown/circle/relative/-",
            "codexWeekly/labelValue/shown/circle/relative/-",
        ])
        #expect(store.menuBarComposition.segments.prefix(2).map(\.id) == [Self.uuid(1), Self.uuid(2)])

        // Saved under the All keys, flag set.
        #expect(UserDefaults.standard.bool(forKey: SettingsStore.codexSeededInAllKey))
        #expect(stored(PopoverComposition.self, forKey: "popoverComposition") == store.popoverComposition)
        #expect(stored(MenuBarComposition.self, forKey: "menuBarComposition") == store.menuBarComposition)
    }

    @Test("the Codex segments copy the style of the first Claude usage segment")
    func seedCopiesStyle() {
        clean()
        save(Self.classicPopover, forKey: "popoverComposition")
        save(MenuBarComposition(segments: [
            MenuBarSegment(id: Self.uuid(1), kind: .sessionPacing, style: .dot),
            MenuBarSegment(id: Self.uuid(2), kind: .weekly, style: .mono),
            MenuBarSegment(id: Self.uuid(3), kind: .session, style: .pill),
        ]), forKey: "menuBarComposition")
        let store = makeStore()
        store.codexEnabled = true
        #expect(Self.shape(store.menuBarComposition).suffix(2) == [
            "codexSession/mono/shown/circle/relative/-",
            "codexWeekly/mono/shown/circle/relative/-",
        ])
    }

    @Test("seeding runs once: after the flag, turning Codex on adds nothing")
    func seedRunsOnce() {
        clean()
        save(Self.classicPopover, forKey: "popoverComposition")
        save(Self.classicBar(), forKey: "menuBarComposition")
        UserDefaults.standard.set(true, forKey: SettingsStore.codexSeededInAllKey)
        let store = makeStore()
        store.codexEnabled = true
        #expect(store.popoverComposition == Self.classicPopover)
        #expect(store.menuBarComposition == Self.classicBar())

        // Called again directly: still nothing.
        store.seedCodexInAllMode()
        #expect(store.popoverComposition == Self.classicPopover)
    }

    @Test("a layout that already shows Codex, hidden included, gets nothing more but the flag is set")
    func seedSkipsLayoutWithCodex() {
        clean()
        var popover = Self.classicPopover
        popover.elements.append(PopoverElement(id: Self.uuid(500), kind: .codexWeeklyPacing, style: .paceText, width: .full, isHidden: true))
        var bar = Self.classicBar()
        bar.segments.append(MenuBarSegment(id: Self.uuid(501), kind: .codexWeeklyPacing, style: .delta, isHidden: true))
        save(popover, forKey: "popoverComposition")
        save(bar, forKey: "menuBarComposition")
        let store = makeStore()
        store.codexEnabled = true
        #expect(store.popoverComposition == popover)
        #expect(store.menuBarComposition == bar)
        #expect(UserDefaults.standard.bool(forKey: SettingsStore.codexSeededInAllKey))
    }

    @Test("turning Codex on in Claude mode updates the stored All layouts and leaves the screen alone")
    func seedFromClaudeMode() {
        clean()
        save(Self.classicPopover, forKey: "popoverComposition")
        save(Self.classicBar(), forKey: "menuBarComposition")
        let store = makeStore()
        store.activeProviderMode = .claude
        let onScreenPopover = store.popoverComposition
        let onScreenBar = store.menuBarComposition

        store.codexEnabled = true

        #expect(store.activeProviderMode == .claude)
        #expect(store.popoverComposition == onScreenPopover)
        #expect(store.menuBarComposition == onScreenBar)
        let allPopover = stored(PopoverComposition.self, forKey: "popoverComposition")
        #expect(allPopover.map(Self.shape) == Self.classicWithCodexShape)
        let allBar = stored(MenuBarComposition.self, forKey: "menuBarComposition")
        #expect(allBar.map(Self.shape) == [
            "session/labelValue/shown/circle/relative/-",
            "weekly/labelValue/shown/circle/relative/-",
            "codexSession/labelValue/shown/circle/relative/-",
            "codexWeekly/labelValue/shown/circle/relative/-",
        ])
        #expect(UserDefaults.standard.bool(forKey: SettingsStore.codexSeededInAllKey))
    }

    @Test("an install that had Codex on before the seeding existed gets it at launch, saved")
    func seedAtLaunch() {
        clean()
        UserDefaults.standard.set(true, forKey: "codexEnabled")
        save(Self.classicPopover, forKey: "popoverComposition")
        save(Self.classicBar(style: .pill), forKey: "menuBarComposition")
        let store = makeStore()
        #expect(Self.shape(store.popoverComposition) == Self.classicWithCodexShape)
        #expect(Self.shape(store.menuBarComposition) == [
            "session/pill/shown/circle/relative/-",
            "weekly/pill/shown/circle/relative/-",
            "codexSession/pill/shown/circle/relative/-",
            "codexWeekly/pill/shown/circle/relative/-",
        ])
        #expect(UserDefaults.standard.bool(forKey: SettingsStore.codexSeededInAllKey))
        #expect(stored(PopoverComposition.self, forKey: "popoverComposition") == store.popoverComposition)
        #expect(stored(MenuBarComposition.self, forKey: "menuBarComposition") == store.menuBarComposition)
    }

    @Test("Codex mode's first visit: Classic from Codex's windows, and the bar's Codex segments")
    func codexModeFirstVisit() {
        clean()
        save(Self.classicPopover, forKey: "popoverComposition")
        save(Self.classicBar(), forKey: "menuBarComposition")
        let store = makeStore()
        store.codexEnabled = true
        store.activeProviderMode = .codex
        #expect(Self.shape(store.popoverComposition) == Self.shape(.codexClassic))
        #expect(Self.shape(store.menuBarComposition) == [
            "codexSession/labelValue/shown/circle/relative/-",
            "codexWeekly/labelValue/shown/circle/relative/-",
        ])
        #expect(stored(PopoverComposition.self, forKey: "popoverComposition.codex") == store.popoverComposition)
        #expect(stored(MenuBarComposition.self, forKey: "menuBarComposition.codex") == store.menuBarComposition)
    }

    @Test("Codex mode's first visit with no Codex segment in All: the two windows as label and value")
    func codexModeFirstVisitWithoutCodexInAll() {
        clean()
        UserDefaults.standard.set(true, forKey: SettingsStore.codexSeededInAllKey)
        save(Self.classicPopover, forKey: "popoverComposition")
        save(Self.classicBar(style: .pill), forKey: "menuBarComposition")
        let store = makeStore()
        store.codexEnabled = true
        store.activeProviderMode = .codex
        #expect(Self.shape(store.menuBarComposition) == [
            "codexSession/labelValue/shown/circle/relative/-",
            "codexWeekly/labelValue/shown/circle/relative/-",
        ])
    }
}
