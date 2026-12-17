import Testing
import Foundation

/// Characterization of where the menu bar puts Codex's mark, frozen before
/// the provider foundation generalises it. Today the mark goes ahead of each
/// run of consecutive Codex segments, and only when the bar also draws a
/// Claude segment.
@Suite("Provider characterization: menu bar Codex mark")
struct MenuBarCodexMarkCharacterizationTests {

    private static let codex = MenuBarOutageBadgeTests.codexWindow
    private static let work = "acct-work"

    private func plan(
        _ segments: [MenuBarSegment],
        codex: MenuBarRenderer.CodexSegmentData? = codex,
        visible: Set<MetricProvider> = [.claude, .codex]
    ) -> [MenuBarRenderer.PlannedVisual] {
        var data = MenuBarOutageBadgeTests.sampleRenderData(segments: segments, codex: codex)
        data.visibleProviders = visible
        return MenuBarRenderer.layoutPlan(data)
    }

    @Test("one mark per Codex run; a neutral segment ends the run")
    func markPerRun() {
        let s = [
            MenuBarSegment(kind: .session, style: .labelValue),
            MenuBarSegment(kind: .weekly, style: .pill),
            MenuBarSegment(kind: .codexSession, style: .labelValue),
            MenuBarSegment(kind: .codexSessionPacing, style: .dotDelta),
            MenuBarSegment(kind: .serviceStatus, style: .glyph),
            MenuBarSegment(kind: .codexWeekly, style: .labelValue),
            MenuBarSegment(kind: .sessionPacing, style: .dot),
            MenuBarSegment(kind: .codexWeeklyPacing, style: .delta),
        ]
        #expect(plan(s) == [
            .segment(s[0].id), .segment(s[1].id),
            .codexMark, .segment(s[2].id), .segment(s[3].id),
            .segment(s[4].id),
            .codexMark, .segment(s[5].id),
            .segment(s[6].id),
            .codexMark, .segment(s[7].id),
        ])
    }

    @Test("a bar that leads with Codex is marked from its first segment")
    func leadingCodexRun() {
        let s = [
            MenuBarSegment(kind: .codexSession, style: .pill),
            MenuBarSegment(kind: .codexWeekly, style: .pill),
            MenuBarSegment(kind: .session, style: .pill),
        ]
        #expect(plan(s) == [.codexMark, .segment(s[0].id), .segment(s[1].id), .segment(s[2].id)])
    }

    @Test("no mark without a drawn Claude segment")
    func noMarkWithoutClaude() {
        let codexOnly = [
            MenuBarSegment(kind: .codexSession, style: .labelValue),
            MenuBarSegment(kind: .serviceStatus, style: .glyph),
            MenuBarSegment(kind: .codexWeekly, style: .labelValue),
        ]
        #expect(plan(codexOnly) == codexOnly.map { .segment($0.id) })

        // A hidden Claude segment, or one the account lacks (no Sonnet
        // limit here), is not drawn and so does not count.
        let hidden = [
            MenuBarSegment(kind: .session, style: .labelValue, isHidden: true),
            MenuBarSegment(kind: .sonnet, style: .labelValue),
            MenuBarSegment(kind: .codexSession, style: .labelValue),
        ]
        #expect(plan(hidden) == [.segment(hidden[2].id)])

        // Codex mode filters Claude out before the mark is decided.
        let mixed = [
            MenuBarSegment(kind: .session, style: .labelValue),
            MenuBarSegment(kind: .codexSession, style: .labelValue),
        ]
        #expect(plan(mixed, visible: [.codex]) == [.segment(mixed[1].id)])
    }

    @Test("Codex segments with no Codex numbers are not planned, nor is their mark")
    func noCodexWindow() {
        let s = [
            MenuBarSegment(kind: .session, style: .labelValue),
            MenuBarSegment(kind: .codexSession, style: .labelValue),
            MenuBarSegment(kind: .codexWeeklyPacing, style: .dot),
        ]
        #expect(plan(s, codex: nil) == [.segment(s[0].id)])
        #expect(plan(s, visible: [.claude]) == [.segment(s[0].id)])
    }

    @Test("with two accounts, account markers and the Codex mark each open their own run")
    func accountsThenCodex() {
        let workID = AccountID(rawValue: Self.work)
        let s = [
            MenuBarSegment(kind: .session, style: .labelValue),
            MenuBarSegment(kind: .session, style: .labelValue, account: workID),
            MenuBarSegment(kind: .codexSession, style: .labelValue),
            MenuBarSegment(kind: .weekly, style: .labelValue),
        ]
        var data = MenuBarOutageBadgeTests.sampleRenderData(segments: s, codex: Self.codex)
        var account = data
        account.composition = MenuBarComposition(segments: [])
        data.accountData[Self.work] = account
        data.accountMarkers = [
            AccountID.main.rawValue: MenuBarRenderer.AccountMarker(label: "Perso", colorHex: "#5B8DEF"),
            Self.work: MenuBarRenderer.AccountMarker(label: "Work", colorHex: "#F472B6"),
        ]
        #expect(MenuBarRenderer.layoutPlan(data) == [
            .marker(AccountID.main.rawValue), .segment(s[0].id),
            .marker(Self.work), .segment(s[1].id),
            .codexMark, .segment(s[2].id),
            .marker(AccountID.main.rawValue), .segment(s[3].id),
        ])
        // The marks belong to the segment after them: one hit rect each.
        #expect(MenuBarRenderer.renderWithHitRects(data).hitRects.map(\.id) == s.map(\.id))
    }
}

/// Widget kind strings are frozen: a kind that changes blanks every widget a
/// user has already placed. The widget target is not compiled into the test
/// bundle, so its sources are read from the checkout, as `ContractCheckTests`
/// reads the contract canary's files.
@Suite("Provider characterization: widget kinds")
struct WidgetKindCharacterizationTests {

    private static let widgetDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("TokenEaterWidget")

    private static func sources() throws -> String {
        let files = try FileManager.default.contentsOfDirectory(at: widgetDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }

    private static func matches(_ pattern: String, in text: String) throws -> [[String]] {
        let regex = try NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (1..<match.numberOfRanges).map { String(text[Range(match.range(at: $0), in: text)!]) }
        }
    }

    @Test("the WidgetBundle lists these widgets, in this order, with these kinds")
    func bundleKinds() throws {
        let text = try Self.sources()
        let body = try #require(try Self.matches(
            #"struct \w+: WidgetBundle \{.*?var body: some Widget \{(.*?)\n    \}"#, in: text
        ).first?.first)
        let listed = body.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.replacingOccurrences(of: "()", with: "") }
        #expect(listed == [
            "TokenEaterWidget", "PacingWidget", "SessionRingWidget", "PacingGraphWidget",
            "HistorySparklineWidget", "ExtraCreditsWidget", "CodexUsageWidget", "ClaudeAccountWidget",
            // Added in step 5 (custom sources): a new kind after the frozen ones.
            "ProviderUsageWidget",
        ])

        let declared = try Self.matches(
            #"struct (\w+): Widget \{\s*(?:let|var) kind(?:: String)? = "([^"]+)""#, in: text
        )
        let kinds = Dictionary(uniqueKeysWithValues: declared.map { ($0[0], $0[1]) })
        #expect(listed.map { kinds[$0] ?? "?" } == [
            "TokenEaterWidget", "PacingWidget", "SessionRingWidget", "PacingGraphWidget",
            "HistorySparklineWidget", "ExtraCreditsWidget", "CodexUsageWidget", "ClaudeAccountWidget",
            // Added in step 5 (custom sources): a new kind after the frozen ones.
            "ProviderUsageWidget",
        ])
    }

    @Test("the kinds the app reloads match the shipped ones")
    @MainActor
    func reloadedKinds() {
        #expect(WidgetReloader.usageKind == "TokenEaterWidget")
        #expect(WidgetReloader.pacingKind == "PacingWidget")
        #expect(WidgetReloader.codexUsageKind == "CodexUsageWidget")
        #expect(WidgetReloader.accountKind == "ClaudeAccountWidget")
    }
}
