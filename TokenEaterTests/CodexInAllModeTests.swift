import Testing
import Foundation

/// Codex gets its place in the All layouts once, like an added account, and
/// Codex mode starts from Classic.
@Suite("Codex in All mode", .serialized)
@MainActor
struct CodexInAllModeTests {

    private static let keys = [
        "codexEnabled", "claudeEnabled", "activeProviderMode", SettingsStore.codexSeededInAllKey,
        "popoverComposition", "popoverComposition.claude", "popoverComposition.codex",
        "menuBarComposition", "menuBarComposition.claude", "menuBarComposition.codex",
        "claudeAccounts.v1", "focusedClaudeAccount",
    ]

    private func clean() {
        for key in Self.keys { UserDefaults.standard.removeObject(forKey: key) }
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

    private func codexKinds(_ composition: PopoverComposition) -> [PopoverElementKind] {
        composition.elements.map(\.kind).filter { $0.provider == .codex }
    }

    private func codexKinds(_ composition: MenuBarComposition) -> [MenuBarSegmentKind] {
        composition.segments.map(\.kind).filter { $0.provider == .codex }
    }

    // MARK: - Models

    @Test("the Codex section is two chips right after the last provider element")
    func codexSectionAfterClaude() {
        let base = PopoverBuiltinTemplate.classic.composition
        let next = base.addingCodexSection()
        #expect(codexKinds(next) == [.codexSession, .codexWeekly])
        #expect(next.elements.filter { $0.kind.provider == .codex }.allSatisfy { $0.style == .chip && $0.width == .half })
        let lastClaude = next.elements.lastIndex { $0.kind.provider == .claude }!
        #expect(next.elements[lastClaude + 1].kind == .codexSession)
        #expect(next.elements.last?.kind == .quitButton)
    }

    @Test("a layout that already shows Codex is left alone")
    func codexSectionIsAddedOnce() {
        let sideBySide = PopoverBuiltinTemplate.sideBySide.composition
        #expect(sideBySide.addingCodexSection() == sideBySide)
        let bar = MenuBarComposition(segments: [MenuBarSegment(kind: .codexWeekly, style: .labelValue, isHidden: true)])
        #expect(bar.addingCodexSegments() == bar)
    }

    @Test("the Codex segments follow the Claude segments and copy their style")
    func codexSegmentsCopyStyle() {
        let bar = MenuBarComposition(segments: [MenuBarSegment(kind: .session, style: .pill)])
        let next = bar.addingCodexSegments()
        #expect(codexKinds(next) == [.codexSession, .codexWeekly])
        #expect(next.segments.suffix(2).allSatisfy { $0.style == .pill })
        #expect(next.segments.first?.kind == .session)
    }

    @Test("Codex Classic is Classic drawn from Codex's windows")
    func codexClassicMirrorsClassic() {
        let classic = PopoverBuiltinTemplate.classic.composition.elements.map(\.kind)
        let codex = PopoverComposition.codexClassic.elements.map(\.kind)
        #expect(codex == classic.map { $0.codexCounterpart ?? $0 })
        #expect(!codex.contains { $0.provider == .claude })
    }

    // MARK: - Store

    @Test("turning Codex on gives it a place in the All popover and bar, once")
    func turningCodexOnSeedsOnce() {
        clean()
        defer { clean() }
        let store = makeStore()
        #expect(!store.codexEnabled)
        #expect(codexKinds(store.popoverComposition).isEmpty)

        store.codexEnabled = true
        #expect(codexKinds(store.popoverComposition) == [.codexSession, .codexWeekly])
        #expect(codexKinds(store.menuBarComposition) == [.codexSession, .codexWeekly])

        // The user takes them out; switching Codex off and on keeps them out.
        store.popoverComposition.elements.removeAll { $0.kind.provider == .codex }
        store.menuBarComposition.segments.removeAll { $0.kind.provider == .codex }
        store.codexEnabled = false
        store.codexEnabled = true
        #expect(codexKinds(store.popoverComposition).isEmpty)
        #expect(codexKinds(store.menuBarComposition).isEmpty)
    }

    @Test("an install that already had Codex on gets its place at launch, and keeps it")
    func launchSeedsExistingInstall() {
        clean()
        defer { clean() }
        UserDefaults.standard.set(true, forKey: "codexEnabled")
        let custom = PopoverComposition(elements: [
            PopoverElement(kind: .weekly, style: .bigText, width: .full),
        ])
        UserDefaults.standard.set(try! JSONEncoder().encode(custom), forKey: "popoverComposition")

        let store = makeStore()
        #expect(store.popoverComposition.elements.first?.kind == .weekly)
        #expect(store.popoverComposition.elements.first?.style == .bigText)
        #expect(codexKinds(store.popoverComposition) == [.codexSession, .codexWeekly])

        // Saved, so the next launch reads the same layout and adds nothing.
        let again = makeStore()
        #expect(again.popoverComposition.elements.count == 3)
    }

    @Test("Codex mode starts from Classic")
    func codexModeSeedsClassic() {
        clean()
        defer { clean() }
        let store = makeStore()
        store.codexEnabled = true
        store.activeProviderMode = .codex
        #expect(store.popoverComposition.isEquivalent(to: .codexClassic))
    }

    @Test("an untouched Codex layout from the old seed moves to Classic, a changed one stays")
    func legacyCodexSeedMigrates() {
        clean()
        defer { clean() }
        UserDefaults.standard.set(true, forKey: "codexEnabled")
        UserDefaults.standard.set(try! JSONEncoder().encode(PopoverComposition.legacyCodexSeed), forKey: "popoverComposition.codex")
        let store = makeStore()
        store.activeProviderMode = .codex
        #expect(store.popoverComposition.isEquivalent(to: .codexClassic))

        clean()
        UserDefaults.standard.set(true, forKey: "codexEnabled")
        var changed = PopoverComposition.legacyCodexSeed
        changed.elements.removeLast()
        UserDefaults.standard.set(try! JSONEncoder().encode(changed), forKey: "popoverComposition.codex")
        let kept = makeStore()
        kept.activeProviderMode = .codex
        #expect(kept.popoverComposition.isEquivalent(to: changed))
    }
}
