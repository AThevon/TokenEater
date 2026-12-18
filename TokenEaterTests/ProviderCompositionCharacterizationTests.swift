import Testing
import Foundation

/// Characterization of the saved layouts as 6.0 and 6.1 wrote them, before
/// the provider foundation replaces the closed `MetricProvider` /
/// `ProviderMode` enums and the four hard-coded Codex kinds.
///
/// These blobs live in every user's preferences. Whatever the model becomes,
/// each one must still decode to the same layout and re-encode to the same
/// JSON, or an upgrade silently rewrites (or loses) somebody's menu bar.
/// The fixtures are literal JSON, written exactly as the current encoders
/// produce them; compare them in a canonical form (keys sorted), since
/// `JSONEncoder` does not promise a key order.
@Suite("Provider characterization: saved compositions")
struct ProviderCompositionCharacterizationTests {

    // MARK: - Helpers

    /// Keys sorted, no whitespace: the form two equal JSON documents share
    /// whatever order their writer used.
    private static func canonical(_ data: Data) throws -> String {
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        let sorted = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])
        return String(decoding: sorted, as: UTF8.self)
    }

    private static func canonical(_ json: String) throws -> String {
        try canonical(Data(json.utf8))
    }

    /// Decodes a fixture with the app's decoder and re-encodes it with the
    /// app's encoder (plain `JSONEncoder()`, as `SettingsStore` uses).
    private static func roundTrip<T: Codable>(_ type: T.Type, _ json: String) throws -> (T, Data) {
        let decoded = try JSONDecoder().decode(T.self, from: Data(json.utf8))
        return (decoded, try JSONEncoder().encode(decoded))
    }

    private static func uuid(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))!
    }

    private static let work = AccountID(rawValue: "acct-3f2a9c1e-7b4d-4e8a-9c2f-1a2b3c4d5e6f")

    // MARK: - Fixtures: menu bar

    /// The All layout of a 6.0 install with Codex on: every Codex kind, a
    /// hidden one, a neutral status segment, non-default options, no
    /// `account` anywhere.
    static let menuBar60 = """
    {"segments":[
      {"id":"00000000-0000-4000-8000-000000000001","isHidden":false,"kind":"session","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"labelValue"},
      {"id":"00000000-0000-4000-8000-000000000002","isHidden":false,"kind":"weekly","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"labelValue"},
      {"id":"00000000-0000-4000-8000-000000000003","isHidden":false,"kind":"sessionPacing","options":{"pacingShape":"diamond","resetFormat":"relative"},"style":"dotDelta"},
      {"id":"00000000-0000-4000-8000-000000000004","isHidden":false,"kind":"sessionReset","options":{"pacingShape":"circle","resetFormat":"both"},"style":"text"},
      {"id":"00000000-0000-4000-8000-000000000005","isHidden":false,"kind":"codexSession","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"labelValue"},
      {"id":"00000000-0000-4000-8000-000000000006","isHidden":false,"kind":"codexWeekly","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"labelValue"},
      {"id":"00000000-0000-4000-8000-000000000007","isHidden":true,"kind":"codexSessionPacing","options":{"pacingShape":"star","resetFormat":"relative"},"style":"dot"},
      {"id":"00000000-0000-4000-8000-000000000008","isHidden":false,"kind":"codexWeeklyPacing","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"delta"},
      {"id":"00000000-0000-4000-8000-000000000009","isHidden":false,"kind":"serviceStatus","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"glyph"}
    ]}
    """

    /// A 6.1 bar with an added account: its segment carries `account`, the
    /// main account's and Codex's do not.
    static let menuBar61 = """
    {"segments":[
      {"id":"00000000-0000-4000-8000-000000000011","isHidden":false,"kind":"session","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"pill"},
      {"id":"00000000-0000-4000-8000-000000000012","isHidden":false,"kind":"weekly","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"pill"},
      {"account":"acct-3f2a9c1e-7b4d-4e8a-9c2f-1a2b3c4d5e6f","id":"00000000-0000-4000-8000-000000000013","isHidden":false,"kind":"session","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"pill"},
      {"id":"00000000-0000-4000-8000-000000000014","isHidden":false,"kind":"codexSession","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"pill"},
      {"id":"00000000-0000-4000-8000-000000000015","isHidden":false,"kind":"codexWeekly","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"pill"}
    ]}
    """

    /// `menuBar61` as a 6.1 pre-release saved it, with its `accountLabel`.
    static let menuBar61PreRelease = """
    {"accountLabel":"dotsAndNames","segments":[
      {"id":"00000000-0000-4000-8000-000000000011","isHidden":false,"kind":"session","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"pill"},
      {"id":"00000000-0000-4000-8000-000000000012","isHidden":false,"kind":"weekly","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"pill"},
      {"account":"acct-3f2a9c1e-7b4d-4e8a-9c2f-1a2b3c4d5e6f","id":"00000000-0000-4000-8000-000000000013","isHidden":false,"kind":"session","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"pill"},
      {"id":"00000000-0000-4000-8000-000000000014","isHidden":false,"kind":"codexSession","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"pill"},
      {"id":"00000000-0000-4000-8000-000000000015","isHidden":false,"kind":"codexWeekly","options":{"pacingShape":"circle","resetFormat":"relative"},"style":"pill"}
    ]}
    """

    // MARK: - Fixtures: popover

    /// A 6.0 All popover built from Side by side, with every Codex kind and
    /// a hidden one. Version 2, both legacy toggles mirrored from the chrome.
    static let popover60 = """
    {"elements":[
      {"id":"00000000-0000-4000-8000-000000000101","isHidden":false,"kind":"planBadge","options":{"content":"percent","showReset":false},"style":"badge","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000102","isHidden":false,"kind":"refreshButton","options":{"content":"percent","showReset":false},"style":"actionButton","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000103","isHidden":false,"kind":"session","options":{"content":"percent","showReset":true},"style":"gaugeRing","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000104","isHidden":false,"kind":"codexSession","options":{"content":"percent","showReset":true},"style":"gaugeRing","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000105","isHidden":false,"kind":"weekly","options":{"content":"percent","showReset":true},"style":"chip","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000106","isHidden":false,"kind":"codexWeekly","options":{"content":"percent","showReset":true},"style":"chip","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000107","isHidden":false,"kind":"sessionPacing","options":{"content":"percent","showReset":false},"style":"paceTile","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000108","isHidden":false,"kind":"codexSessionPacing","options":{"content":"percent","showReset":false},"style":"paceTile","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000109","isHidden":true,"kind":"codexWeeklyPacing","options":{"content":"percent","showReset":false},"style":"paceBar","width":"full"},
      {"id":"00000000-0000-4000-8000-000000000110","isHidden":false,"kind":"timestamp","options":{"content":"percent","showReset":false},"style":"utilityRow","width":"full"},
      {"id":"00000000-0000-4000-8000-000000000111","isHidden":false,"kind":"openButton","options":{"content":"percent","showReset":false},"style":"actionButton","width":"full"},
      {"id":"00000000-0000-4000-8000-000000000112","isHidden":false,"kind":"quitButton","options":{"content":"percent","showReset":false},"style":"actionButton","width":"full"}
    ],"showPlanBadge":true,"showRefreshButton":true,"version":2}
    """

    /// A 6.1 All popover: the added account's compact section (with
    /// `account`), then Codex's, a hidden refresh button (so the mirrored
    /// legacy toggle reads false) and a countdown arc.
    static let popover61 = """
    {"elements":[
      {"id":"00000000-0000-4000-8000-000000000201","isHidden":false,"kind":"planBadge","options":{"content":"percent","showReset":false},"style":"badge","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000202","isHidden":true,"kind":"refreshButton","options":{"content":"percent","showReset":false},"style":"actionButton","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000203","isHidden":false,"kind":"session","options":{"content":"resetCountdown","showReset":false},"style":"arc","width":"full"},
      {"id":"00000000-0000-4000-8000-000000000204","isHidden":false,"kind":"weekly","options":{"content":"percent","showReset":false},"style":"bigText","width":"third"},
      {"account":"acct-3f2a9c1e-7b4d-4e8a-9c2f-1a2b3c4d5e6f","id":"00000000-0000-4000-8000-000000000205","isHidden":false,"kind":"session","options":{"content":"percent","showReset":true},"style":"chip","width":"half"},
      {"account":"acct-3f2a9c1e-7b4d-4e8a-9c2f-1a2b3c4d5e6f","id":"00000000-0000-4000-8000-000000000206","isHidden":false,"kind":"weekly","options":{"content":"percent","showReset":true},"style":"chip","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000207","isHidden":false,"kind":"codexSession","options":{"content":"percent","showReset":true},"style":"chip","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000208","isHidden":false,"kind":"codexWeekly","options":{"content":"percent","showReset":true},"style":"chip","width":"half"},
      {"id":"00000000-0000-4000-8000-000000000209","isHidden":false,"kind":"codexWeeklyPacing","options":{"content":"percent","showReset":false},"style":"paceText","width":"full"}
    ],"showPlanBadge":true,"showRefreshButton":false,"version":2}
    """

    // MARK: - Fixtures: dashboard

    /// A rearranged 6.0 dashboard with a hidden block.
    static let dashboard60 = """
    {"entries":[
      {"block":"hero","isHidden":false},
      {"block":"pacing","isHidden":false},
      {"block":"windows","isHidden":false},
      {"block":"extraCredits","isHidden":true},
      {"block":"footer","isHidden":false}
    ],"version":1}
    """

    // MARK: - Round trips

    @Test("a 6.0 menu bar with Codex kinds decodes to the same layout and re-encodes to the same JSON")
    func menuBar60RoundTrip() throws {
        let (decoded, encoded) = try Self.roundTrip(MenuBarComposition.self, Self.menuBar60)
        #expect(decoded == MenuBarComposition(segments: [
            MenuBarSegment(id: Self.uuid(1), kind: .session, style: .labelValue),
            MenuBarSegment(id: Self.uuid(2), kind: .weekly, style: .labelValue),
            MenuBarSegment(id: Self.uuid(3), kind: .sessionPacing, style: .dotDelta, options: .init(pacingShape: .diamond)),
            MenuBarSegment(id: Self.uuid(4), kind: .sessionReset, style: .text, options: .init(resetFormat: .both)),
            MenuBarSegment(id: Self.uuid(5), kind: .codexSession, style: .labelValue),
            MenuBarSegment(id: Self.uuid(6), kind: .codexWeekly, style: .labelValue),
            MenuBarSegment(id: Self.uuid(7), kind: .codexSessionPacing, style: .dot, isHidden: true, options: .init(pacingShape: .star)),
            MenuBarSegment(id: Self.uuid(8), kind: .codexWeeklyPacing, style: .delta),
            MenuBarSegment(id: Self.uuid(9), kind: .serviceStatus, style: .glyph),
        ]))
        #expect(try Self.canonical(encoded) == Self.canonical(Self.menuBar60))
        // Nil accounts are omitted, never written as null.
        #expect(!String(decoding: encoded, as: UTF8.self).contains("account"))
    }

    @Test("a 6.1 menu bar with an account segment round-trips byte for byte in canonical form")
    func menuBar61RoundTrip() throws {
        let (decoded, encoded) = try Self.roundTrip(MenuBarComposition.self, Self.menuBar61)
        #expect(decoded.segments.map(\.account) == [nil, nil, Self.work, nil, nil])
        #expect(decoded.segments.map(\.kind) == [.session, .weekly, .session, .codexSession, .codexWeekly])
        #expect(try Self.canonical(encoded) == Self.canonical(Self.menuBar61))
    }

    @Test("a 6.1 pre-release bar decodes like 6.1 and drops its accountLabel on the next save")
    func menuBar61PreReleaseDropsAccountLabel() throws {
        let (decoded, encoded) = try Self.roundTrip(MenuBarComposition.self, Self.menuBar61PreRelease)
        let (clean, _) = try Self.roundTrip(MenuBarComposition.self, Self.menuBar61)
        #expect(decoded == clean)
        #expect(try Self.canonical(encoded) == Self.canonical(Self.menuBar61))
    }

    @Test("a 6.0 popover with Codex elements round-trips, legacy toggles included")
    func popover60RoundTrip() throws {
        let (decoded, encoded) = try Self.roundTrip(PopoverComposition.self, Self.popover60)
        #expect(decoded.version == 2)
        #expect(decoded.elements.map(\.kind) == [
            .planBadge, .refreshButton, .session, .codexSession, .weekly, .codexWeekly,
            .sessionPacing, .codexSessionPacing, .codexWeeklyPacing, .timestamp, .openButton, .quitButton,
        ])
        #expect(decoded.elements.map(\.id) == (101...112).map(Self.uuid))
        #expect(decoded.elements.allSatisfy { $0.account == nil })
        #expect(decoded.elements.filter(\.isHidden).map(\.kind) == [.codexWeeklyPacing])
        #expect(try Self.canonical(encoded) == Self.canonical(Self.popover60))
    }

    @Test("a 6.1 popover with account elements round-trips, the mirrored refresh toggle included")
    func popover61RoundTrip() throws {
        let (decoded, encoded) = try Self.roundTrip(PopoverComposition.self, Self.popover61)
        #expect(decoded.elements.map(\.account) == [nil, nil, nil, nil, Self.work, Self.work, nil, nil, nil])
        #expect(decoded.elements[2].options == PopoverElementOptions(content: .resetCountdown))
        #expect(decoded.elements[3].width == .third)
        #expect(try Self.canonical(encoded) == Self.canonical(Self.popover61))
    }

    @Test("a 6.0 dashboard round-trips, order and hidden block kept")
    func dashboard60RoundTrip() throws {
        let (decoded, encoded) = try Self.roundTrip(DashboardComposition.self, Self.dashboard60)
        #expect(decoded.entries.map(\.block) == [.hero, .pacing, .windows, .extraCredits, .footer])
        #expect(decoded.visibleBlocks == [.hero, .pacing, .windows, .footer])
        #expect(DashboardComposition.reconciled(decoded) == decoded)
        #expect(try Self.canonical(encoded) == Self.canonical(Self.dashboard60))
    }

    @Test("the default dashboard encodes as five visible blocks, version 1")
    func defaultDashboardEncoding() throws {
        let encoded = try JSONEncoder().encode(DashboardComposition.default)
        #expect(try Self.canonical(encoded) == Self.canonical("""
        {"entries":[{"block":"hero","isHidden":false},{"block":"windows","isHidden":false},\
        {"block":"pacing","isHidden":false},{"block":"extraCredits","isHidden":false},\
        {"block":"footer","isHidden":false}],"version":1}
        """))
    }

    @Test("saved user templates holding Codex kinds round-trip")
    func userTemplatesRoundTrip() throws {
        let menuBarTemplates = """
        [{"composition":\(Self.menuBar60),"id":"00000000-0000-4000-8000-000000000301","name":"Both"}]
        """
        let (bars, barData) = try Self.roundTrip([MenuBarUserTemplate].self, menuBarTemplates)
        #expect(bars.first?.composition.segments.count == 9)
        #expect(try Self.canonical(barData) == Self.canonical(menuBarTemplates))

        let popoverTemplates = """
        [{"composition":\(Self.popover61),"id":"00000000-0000-4000-8000-000000000302","name":"Work"}]
        """
        let (popovers, popoverData) = try Self.roundTrip([PopoverUserTemplate].self, popoverTemplates)
        #expect(popovers.first?.composition.elements.count == 9)
        #expect(try Self.canonical(popoverData) == Self.canonical(popoverTemplates))
    }

    // MARK: - Lossy decoding

    @Test("the menu bar decoder drops an unknown kind or style and keeps every other segment")
    func menuBarLossy() throws {
        let json = """
        {"segments":[
          {"id":"00000000-0000-4000-8000-000000000401","isHidden":false,"kind":"session","options":{},"style":"labelValue"},
          {"id":"00000000-0000-4000-8000-000000000402","isHidden":false,"kind":"copilotSession","options":{},"style":"labelValue"},
          {"id":"00000000-0000-4000-8000-000000000403","isHidden":false,"kind":"codexSession","options":{},"style":"sparkline"},
          {"account":"Work Laptop","id":"00000000-0000-4000-8000-000000000404","isHidden":false,"kind":"codexWeekly","options":{"pacingShape":"hexagon"},"style":"pill"},
          {"id":"00000000-0000-4000-8000-000000000405","kind":"weekly","style":"valueOnly"}
        ]}
        """
        let decoded = try JSONDecoder().decode(MenuBarComposition.self, from: Data(json.utf8))
        #expect(decoded.segments.map(\.id) == [401, 404, 405].map(Self.uuid))
        #expect(decoded.segments.map(\.kind) == [.session, .codexWeekly, .weekly])
        // An unreadable account falls back to nil rather than dropping the
        // segment; an unreadable option falls back to the whole default set.
        #expect(decoded.segments[1].account == nil)
        #expect(decoded.segments[1].options == MenuBarSegmentOptions())
        #expect(decoded.segments[2].isHidden == false)
    }

    @Test("the popover decoder drops an unknown kind, style or width and keeps the rest")
    func popoverLossy() throws {
        let json = """
        {"elements":[
          {"id":"00000000-0000-4000-8000-000000000501","kind":"planBadge","style":"badge","width":"half"},
          {"id":"00000000-0000-4000-8000-000000000502","kind":"geminiSession","style":"gaugeRing","width":"half"},
          {"id":"00000000-0000-4000-8000-000000000503","kind":"codexSession","style":"hologram","width":"half"},
          {"id":"00000000-0000-4000-8000-000000000504","kind":"codexWeekly","style":"chip","width":"quarter"},
          {"account":"acct-UPPER","id":"00000000-0000-4000-8000-000000000505","kind":"codexWeeklyPacing","style":"paceBar","width":"full"},
          {"id":"00000000-0000-4000-8000-000000000506","kind":"session","style":"gaugeRing","width":"half"}
        ],"version":2}
        """
        let decoded = try JSONDecoder().decode(PopoverComposition.self, from: Data(json.utf8))
        #expect(decoded.elements.map(\.id) == [501, 505, 506].map(Self.uuid))
        #expect(decoded.elements.map(\.kind) == [.planBadge, .codexWeeklyPacing, .session])
        #expect(decoded.elements[1].account == nil)
        // Missing legacy toggles default to true; a missing version reads 1.
        #expect(decoded.showPlanBadge && decoded.showRefreshButton)
        let unversioned = try JSONDecoder().decode(PopoverComposition.self, from: Data(#"{"elements":[]}"#.utf8))
        #expect(unversioned.version == 1)
    }

    @Test("the dashboard decoder drops an unknown block, and reconciling appends the missing ones")
    func dashboardLossy() throws {
        let json = """
        {"entries":[
          {"block":"copilot","isHidden":false},
          {"block":"footer","isHidden":true},
          {"block":"hero","isHidden":false}
        ],"version":1}
        """
        let decoded = try JSONDecoder().decode(DashboardComposition.self, from: Data(json.utf8))
        #expect(decoded.entries.map(\.block) == [.footer, .hero])
        let reconciled = DashboardComposition.reconciled(decoded)
        #expect(reconciled.entries.map(\.block) == [.footer, .hero, .windows, .pacing, .extraCredits])
        #expect(reconciled.entries.map(\.isHidden) == [true, false, false, false, false])
    }

    // MARK: - Raw values and storage keys

    @Test("the persisted raw values of every kind, block, provider and mode")
    func rawValues() {
        // GitHub Copilot (step 7) and Gemini (step 8) joined the built-in
        // providers: the registry lists them, while Claude's and Codex's
        // values stay as shipped.
        #expect(MetricProvider.allCases.map(\.rawValue) == ["claude", "codex", "copilot", "gemini"])
        #expect(MetricProvider.allCases.map(\.displayName) == ["Claude", "Codex", "GitHub Copilot", "Gemini"])
        #expect(ProviderMode.allCases.map(\.rawValue) == ["all", "claude", "codex", "copilot", "gemini"])
        #expect(ProviderMode.allCases.map(\.storageSuffix) == ["", ".claude", ".codex", ".copilot", ".gemini"])
        #expect(ProviderMode.allCases.map { $0.provider?.rawValue } == [nil, "claude", "codex", "copilot", "gemini"])
        #expect(MenuBarSegmentKind.allCases.map(\.rawValue) == [
            "session", "weekly", "sonnet", "fable", "extraCredits",
            "codexSession", "codexWeekly",
            "sessionPacing", "weeklyPacing", "fablePacing",
            "codexSessionPacing", "codexWeeklyPacing",
            "sessionReset", "serviceStatus",
        ])
        #expect(PopoverElementKind.allCases.map(\.rawValue) == [
            "session", "weekly", "sonnet", "fable", "extraCredits",
            "codexSession", "codexWeekly",
            "sessionPacing", "weeklyPacing", "fablePacing",
            "codexSessionPacing", "codexWeeklyPacing",
            "watchers", "timestamp", "planBadge", "providerSwitch",
            "openButton", "quitButton", "refreshButton",
        ])
        #expect(DashboardBlock.allCases.map(\.rawValue) == ["hero", "windows", "pacing", "extraCredits", "footer"])
    }

    @Test("which provider each kind and block belongs to")
    func providerOfEachKind() {
        let menuBar = Dictionary(uniqueKeysWithValues: MenuBarSegmentKind.allCases.map { ($0.rawValue, $0.provider?.rawValue ?? "-") })
        #expect(menuBar == [
            "session": "claude", "weekly": "claude", "sonnet": "claude", "fable": "claude",
            "extraCredits": "claude", "sessionPacing": "claude", "weeklyPacing": "claude",
            "fablePacing": "claude", "sessionReset": "claude",
            "codexSession": "codex", "codexWeekly": "codex",
            "codexSessionPacing": "codex", "codexWeeklyPacing": "codex",
            "serviceStatus": "-",
        ])
        let popover = Dictionary(uniqueKeysWithValues: PopoverElementKind.allCases.map { ($0.rawValue, $0.provider?.rawValue ?? "-") })
        #expect(popover == [
            "session": "claude", "weekly": "claude", "sonnet": "claude", "fable": "claude",
            "extraCredits": "claude", "sessionPacing": "claude", "weeklyPacing": "claude",
            "fablePacing": "claude",
            "codexSession": "codex", "codexWeekly": "codex",
            "codexSessionPacing": "codex", "codexWeeklyPacing": "codex",
            "watchers": "-", "timestamp": "-", "planBadge": "-", "providerSwitch": "-",
            "openButton": "-", "quitButton": "-", "refreshButton": "-",
        ])
        #expect(PopoverElementKind.allCases.compactMap { kind in kind.codexCounterpart.map { "\(kind.rawValue)>\($0.rawValue)" } } == [
            "session>codexSession", "weekly>codexWeekly",
            "sessionPacing>codexSessionPacing", "weeklyPacing>codexWeeklyPacing",
        ])
        #expect(DashboardBlock.allCases.map { $0.providers.map(\.rawValue).sorted() } == [
            ["claude", "codex", "copilot", "gemini"], ["claude", "codex", "copilot", "gemini"],
            ["claude", "codex", "copilot", "gemini"], ["claude"], ["claude", "codex", "copilot", "gemini"],
        ])
    }

    @Test("the Codex kinds' families, styles and presence gating")
    func codexKindShapes() {
        let codexBar: [MenuBarSegmentKind] = [.codexSession, .codexWeekly, .codexSessionPacing, .codexWeeklyPacing]
        #expect(codexBar.map(\.isPacing) == [false, false, true, true])
        #expect(codexBar.allSatisfy { $0.isPresenceGated })
        #expect(codexBar.map(\.allowedStyles) == [
            [.labelValue, .valueOnly, .mono, .pill], [.labelValue, .valueOnly, .mono, .pill],
            [.dot, .dotDelta, .delta, .pill], [.dot, .dotDelta, .delta, .pill],
        ])
        let codexPopover: [PopoverElementKind] = [.codexSession, .codexWeekly, .codexSessionPacing, .codexWeeklyPacing]
        #expect(codexPopover.map(\.allowedStyles) == [
            [.gaugeRing, .chip, .arc, .bigText], [.gaugeRing, .chip, .arc, .bigText],
            [.paceBar, .paceTile, .paceText], [.paceBar, .paceTile, .paceText],
        ])
    }

    @Test("the composition keys of every scope")
    @MainActor
    func compositionKeySuffixes() {
        #expect(SettingsStore.compositionSuffix(mode: .all, account: .main) == "")
        #expect(SettingsStore.compositionSuffix(mode: .claude, account: .main) == ".claude")
        #expect(SettingsStore.compositionSuffix(mode: .codex, account: .main) == ".codex")
        #expect(SettingsStore.compositionSuffix(mode: .claude, account: Self.work) == ".claude.\(Self.work.rawValue)")
        // Only Claude mode carries the account.
        #expect(SettingsStore.compositionSuffix(mode: .codex, account: Self.work) == ".codex")
        #expect(SettingsStore.compositionSuffix(mode: .all, account: Self.work) == "")
    }

    @Test("the mode filter: each mode shows its provider and every neutral kind")
    func modeFilter() {
        #expect(ProviderMode.all.shows(.claude) && ProviderMode.all.shows(.codex) && ProviderMode.all.shows(nil))
        #expect(ProviderMode.claude.shows(.claude) && !ProviderMode.claude.shows(.codex) && ProviderMode.claude.shows(nil))
        #expect(!ProviderMode.codex.shows(.claude) && ProviderMode.codex.shows(.codex) && ProviderMode.codex.shows(nil))
        #expect(ProviderMode(rawValue: "windsurf") == nil)
    }

    @Test("Codex mode's first popover is Classic drawn from Codex's windows")
    func codexClassicShape() {
        let shape = PopoverComposition.codexClassic.elements.map {
            "\($0.kind.rawValue)/\($0.style.rawValue)/\($0.width.rawValue)/\($0.options.showReset)"
        }
        #expect(shape == [
            "planBadge/badge/half/false", "refreshButton/actionButton/half/false",
            "codexSession/gaugeRing/half/true", "codexWeekly/gaugeRing/half/true",
            "codexSessionPacing/paceBar/full/false", "codexWeeklyPacing/paceBar/full/false",
            "watchers/utilityRow/full/false", "timestamp/utilityRow/full/false",
            "openButton/actionButton/full/false", "quitButton/actionButton/full/false",
        ])
        #expect(PopoverComposition.legacyCodexSeed.elements.map(\.kind) == [
            .planBadge, .refreshButton, .codexSession, .codexWeekly, .codexSessionPacing,
            .timestamp, .openButton, .quitButton,
        ])
    }
}
