import Foundation

// MARK: - Element vocabulary
//
// The composable popover model (v5.9+). A popover is a single ordered list of
// elements; each element = a data source (kind) + a rendering style + a grid
// width. Replaces the per-variant block system in `PopoverLayoutModels.swift`,
// which is kept only to decode the legacy `popoverConfig` blob at migration
// time (see `PopoverConfigMigrator`).

/// What an element shows.
enum PopoverElementKind: String, Codable, CaseIterable, Identifiable {
    // Usage metrics (percentage + reset window)
    case session, weekly, sonnet, fable, extraCredits
    // Codex usage metrics. Additive raw values: an older build decodes a
    // composition containing them by dropping the elements it does not know,
    // so no schema version bump and no migrator.
    case codexSession, codexWeekly
    // Pacing metrics (delta vs linear pace)
    case sessionPacing, weeklyPacing, fablePacing
    case codexSessionPacing, codexWeeklyPacing
    // Utility rows
    case watchers, timestamp, planBadge, providerSwitch
    // Action buttons
    case openButton, quitButton, refreshButton
    // Any provider but Claude, any window: the element names both
    // (`PopoverElement.source`, `.window`). Codex keeps its four kinds above,
    // which an older build can read; these are what every later provider
    // (and a Codex window the four do not cover) is written with.
    case providerUsage, providerPacing

    /// The fixed vocabulary, in the order 6.x listed it: every kind whose
    /// meaning is complete without a source and a window. The two generic
    /// kinds are left out on purpose: an editor offers them once per
    /// provider and window (`PopoverElement.metric(_:style:width:options:)`),
    /// never as a bare entry, and this list is the one the frozen 6.x tests
    /// pin.
    static let allCases: [PopoverElementKind] = [
        .session, .weekly, .sonnet, .fable, .extraCredits,
        .codexSession, .codexWeekly,
        .sessionPacing, .weeklyPacing, .fablePacing,
        .codexSessionPacing, .codexWeeklyPacing,
        .watchers, .timestamp, .planBadge, .providerSwitch,
        .openButton, .quitButton, .refreshButton,
    ]

    /// The kinds that carry their provider and window on the element.
    static let genericCases: [PopoverElementKind] = [.providerUsage, .providerPacing]

    var isGeneric: Bool { self == .providerUsage || self == .providerPacing }

    var id: String { rawValue }

    enum Family { case usage, pacing, utility, action }

    var family: Family {
        switch self {
        case .session, .weekly, .sonnet, .fable, .extraCredits,
             .codexSession, .codexWeekly, .providerUsage:
            return .usage
        case .sessionPacing, .weeklyPacing, .fablePacing,
             .codexSessionPacing, .codexWeeklyPacing, .providerPacing:
            return .pacing
        case .watchers, .timestamp, .planBadge, .providerSwitch:
            return .utility
        case .openButton, .quitButton, .refreshButton:
            return .action
        }
    }

    /// Which provider this kind reads from, or nil for chrome, utilities and
    /// actions, which belong to every mode.
    ///
    /// Nil for the generic kinds too, whose provider is on the element: read
    /// `PopoverElement.provider` wherever an element is at hand, or a generic
    /// element passes for chrome.
    var provider: MetricProvider? {
        switch self {
        case .codexSession, .codexWeekly, .codexSessionPacing, .codexWeeklyPacing:
            return .codex
        case .session, .weekly, .sonnet, .fable, .extraCredits,
             .sessionPacing, .weeklyPacing, .fablePacing:
            return .claude
        case .watchers, .timestamp, .planBadge, .providerSwitch,
             .openButton, .quitButton, .refreshButton,
             .providerUsage, .providerPacing:
            return nil
        }
    }

    /// What a fixed kind shows, as a reference. Nil for the generic kinds
    /// (read `PopoverElement.metricRef`), for Extra Credits (a paid pool,
    /// not a window) and for chrome, utilities and actions.
    var fixedMetricRef: MetricRef? {
        switch self {
        case .session: return .usage(.claude, .cadence(.session))
        case .weekly: return .usage(.claude, .cadence(.weekly))
        case .sonnet: return .usage(.claude, MetricRef.claudeSonnetWindow)
        case .fable: return .usage(.claude, MetricRef.claudeFableWindow)
        case .sessionPacing: return .pacing(.claude, .cadence(.session))
        case .weeklyPacing: return .pacing(.claude, .cadence(.weekly))
        case .fablePacing: return .pacing(.claude, MetricRef.claudeFableWindow)
        case .codexSession: return .usage(.codex, .cadence(.session))
        case .codexWeekly: return .usage(.codex, .cadence(.weekly))
        case .codexSessionPacing: return .pacing(.codex, .cadence(.session))
        case .codexWeeklyPacing: return .pacing(.codex, .cadence(.weekly))
        case .extraCredits, .watchers, .timestamp, .planBadge, .providerSwitch,
             .openButton, .quitButton, .refreshButton, .providerUsage, .providerPacing:
            return nil
        }
    }

    /// The fixed kind that already spells `ref`, so a layout keeps writing
    /// what an older build can read. Nil when only a generic kind can say it.
    static func fixedKind(for ref: MetricRef) -> PopoverElementKind? {
        allCases.first { $0.fixedMetricRef == ref }
    }

    /// The ex-header chrome (plan badge + refresh button). These pack into
    /// their own full-width row and never merge with the metric grid, so
    /// hiding one leaves the other on its own line rather than pairing it
    /// with the next metric.
    var isChrome: Bool {
        self == .planBadge || self == .refreshButton
    }

    /// Styles this kind can render as. The editor filters its style menu with
    /// this; `PopoverCompositionModelsTests` asserts the matrix stays sane.
    var allowedStyles: [PopoverElementStyle] {
        switch self {
        case .planBadge:
            return [.badge]
        default:
            switch family {
            case .usage: return [.gaugeRing, .chip, .arc, .bigText]
            case .pacing: return [.paceBar, .paceTile, .paceText]
            case .utility: return [.utilityRow]
            case .action: return [.actionButton]
            }
        }
    }
}

/// How an element renders.
enum PopoverElementStyle: String, Codable, CaseIterable, Identifiable {
    /// Circular gauge. Size scales with width: full = hero (100px),
    /// half = medium (70px), third = satellite (46px).
    case gaugeRing
    /// Card with a mini trimmed ring + label + value. Full / half only:
    /// at a third of the row the card crushes its label, use `.gaugeRing`
    /// for small satellites instead.
    case chip
    /// The open half-arc hero (ex-Focus). Full width only.
    case arc
    /// Big value + small label in a card.
    case bigText
    /// Label + pacing bar + signed delta (ex-Classic pacing row).
    case paceBar
    /// Carded pacing bar + delta (ex-Compact tile).
    case paceTile
    /// Delta text only (ex-Focus mini row).
    case paceText
    /// Fixed style for watchers / timestamp.
    case utilityRow
    /// Fixed style for Open / Quit / Refresh.
    case actionButton
    /// Small centered capsule (the plan badge, ex-header chrome).
    case badge

    var id: String { rawValue }

    /// Widths at which this style stays legible.
    var allowedWidths: [PopoverElementWidth] {
        switch self {
        case .gaugeRing, .bigText:
            return [.full, .half, .third]
        case .arc, .paceBar, .utilityRow:
            return [.full]
        case .chip, .paceTile, .paceText, .actionButton, .badge:
            return [.full, .half]
        }
    }

    /// The width a freshly-added element of this style starts at.
    var defaultWidth: PopoverElementWidth {
        switch self {
        case .gaugeRing, .chip, .bigText, .paceTile, .badge:
            return .half
        case .arc, .paceBar, .paceText, .utilityRow, .actionButton:
            return .full
        }
    }

    /// Whether the element options row exposes the percent / reset-countdown
    /// content picker.
    var supportsContentChoice: Bool {
        self == .arc || self == .bigText
    }

    /// Whether the element options row exposes the "show reset" toggle
    /// (caption under the ring, subtitle inside the chip).
    var supportsResetToggle: Bool {
        self == .gaugeRing || self == .chip
    }
}

/// How much of a grid row an element occupies. Consecutive elements of the
/// same width share a row (see `PopoverRowPacker`).
enum PopoverElementWidth: String, Codable, CaseIterable, Identifiable {
    case full, half, third

    var id: String { rawValue }

    var fraction: Double {
        switch self {
        case .full: return 1
        case .half: return 1.0 / 2.0
        case .third: return 1.0 / 3.0
        }
    }

    /// Max elements per row at this width.
    var rowCapacity: Int {
        switch self {
        case .full: return 1
        case .half: return 2
        case .third: return 3
        }
    }
}

/// What a usage-metric element displays as its main value.
enum PopoverMetricContent: String, Codable, CaseIterable {
    case percent, resetCountdown
}

// MARK: - Element

struct PopoverElementOptions: Codable, Equatable {
    /// Main value for `.arc` / `.bigText` styles.
    var content: PopoverMetricContent
    /// Reset caption under `.gaugeRing`, reset subtitle inside `.chip`.
    var showReset: Bool

    init(content: PopoverMetricContent = .percent, showReset: Bool = false) {
        self.content = content
        self.showReset = showReset
    }

    // Tolerant decoding so future option fields never break old blobs.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        content = (try? c.decodeIfPresent(PopoverMetricContent.self, forKey: .content)) ?? .percent
        showReset = (try? c.decodeIfPresent(Bool.self, forKey: .showReset)) ?? false
    }
}

struct PopoverElement: Codable, Equatable, Identifiable {
    var id: UUID
    var kind: PopoverElementKind
    var style: PopoverElementStyle
    var width: PopoverElementWidth
    /// Kept in the list but not rendered (the editor's eye toggle).
    var isHidden: Bool
    var options: PopoverElementOptions
    /// The Claude account a Claude element reads. Nil is the account the mode
    /// shows (the main one, or the focused one in Claude mode), so every
    /// element written before accounts existed keeps meaning what it meant.
    /// Ignored by Codex and neutral kinds. Encoded only when set, so a layout
    /// that never targets an account stays byte for byte what 6.0 wrote.
    var account: AccountID?
    /// The provider a generic kind (`providerUsage`, `providerPacing`) reads.
    /// Never Claude, and nil on every fixed kind. Encoded only when set, like
    /// `account`, so a 6.0 or 6.1 layout re-encodes byte for byte.
    var source: ProviderID?
    /// The window a generic kind reads; nil is the provider's first window.
    /// Nil on every fixed kind. Encoded only when set.
    var window: WindowRef?

    /// The synthesized encoder writes an optional only when it is set.
    enum CodingKeys: String, CodingKey {
        case id, kind, style, width, isHidden, options, account, source, window
    }

    init(
        id: UUID = UUID(),
        kind: PopoverElementKind,
        style: PopoverElementStyle,
        width: PopoverElementWidth,
        isHidden: Bool = false,
        options: PopoverElementOptions = PopoverElementOptions(),
        account: AccountID? = nil,
        source: ProviderID? = nil,
        window: WindowRef? = nil
    ) {
        self.id = id
        self.kind = kind
        self.style = style
        self.width = width
        self.isHidden = isHidden
        self.options = options
        self.account = account
        self.source = kind.isGeneric ? source : nil
        self.window = kind.isGeneric ? window : nil
    }

    /// An element showing `ref`: the fixed kind that already spells it when
    /// there is one (Claude's, and Codex's session and weekly windows), so
    /// the layout stays readable by an older build; a generic kind otherwise.
    /// Nil for a Claude reference no fixed kind covers.
    static func metric(
        _ ref: MetricRef,
        style: PopoverElementStyle,
        width: PopoverElementWidth,
        options: PopoverElementOptions = PopoverElementOptions()
    ) -> PopoverElement? {
        if let kind = PopoverElementKind.fixedKind(for: ref) {
            return PopoverElement(kind: kind, style: style, width: width, options: options)
        }
        guard ref.provider != .claude else { return nil }
        return PopoverElement(
            kind: ref.measure == .usage ? .providerUsage : .providerPacing,
            style: style,
            width: width,
            options: options,
            source: ref.provider,
            window: ref.window
        )
    }

    /// The provider this element reads: the kind's, or `source` for a
    /// generic kind. Nil for chrome, utilities and actions. Use this rather
    /// than `kind.provider` wherever an element is at hand.
    var provider: MetricProvider? { source ?? kind.provider }

    /// The provider, window and measure this element shows, or nil for what
    /// is not a window. Resolve it against the provider's store with
    /// `ProvidersStore.resolve(_:)`; Claude references stay on Claude's path.
    var metricRef: MetricRef? {
        guard kind.isGeneric else { return kind.fixedMetricRef }
        guard let source else { return nil }
        return MetricRef(provider: source, window: window, measure: kind == .providerUsage ? .usage : .pacing)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Unknown kind/style/width raw values (blob written by a newer app
        // version) throw here; the composition decoder drops the element
        // instead of failing the whole blob.
        kind = try c.decode(PopoverElementKind.self, forKey: .kind)
        style = try c.decode(PopoverElementStyle.self, forKey: .style)
        width = try c.decode(PopoverElementWidth.self, forKey: .width)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        isHidden = (try? c.decodeIfPresent(Bool.self, forKey: .isHidden)) ?? false
        options = (try? c.decodeIfPresent(PopoverElementOptions.self, forKey: .options)) ?? PopoverElementOptions()
        // An unreadable account falls back to the mode's account rather than
        // dropping the element.
        account = (try? c.decodeIfPresent(AccountID.self, forKey: .account)) ?? nil
        // Same rule as `MenuBarSegment`: a generic element with no readable
        // provider, Claude as its provider, or an unreadable window throws,
        // and the composition drops that element alone; a well-formed
        // provider that is not registered (yet) is kept and draws nothing.
        if kind.isGeneric {
            let source = try c.decode(ProviderID.self, forKey: .source)
            guard source != .claude else {
                throw DecodingError.dataCorruptedError(forKey: .source, in: c, debugDescription: "Claude has no generic element")
            }
            self.source = source
            window = try c.decodeIfPresent(WindowRef.self, forKey: .window)
        } else {
            source = nil
            window = nil
        }
    }

    /// Width clamped to what the style allows - a decoded or programmatic
    /// mismatch renders at the closest legal width instead of breaking rows
    /// (e.g. a chip stored at .third before chips lost that width renders
    /// at .half, not .full).
    var effectiveWidth: PopoverElementWidth {
        let allowed = style.allowedWidths
        if allowed.contains(width) { return width }
        return allowed.min { abs($0.fraction - width.fraction) < abs($1.fraction - width.fraction) } ?? .full
    }
}

// MARK: - Composition

struct PopoverComposition: Codable, Equatable {
    /// Schema version written by this build. v1 = fixed header chrome driven
    /// by the two legacy toggles below; v2 = the plan badge and the refresh
    /// button are regular elements (see `PopoverChromeMigrator`).
    static let currentVersion = 2

    /// Ordered list; order = render order top to bottom.
    var elements: [PopoverElement]
    /// Version of the blob this composition was decoded from (or
    /// `currentVersion` for compositions built in code).
    var version: Int
    /// Legacy header toggle (pre-v2). Only meaningful on version-1
    /// compositions; kept so the migrator and downgraded builds can read it.
    var showPlanBadge: Bool
    /// Legacy header toggle (pre-v2). Same story as `showPlanBadge`.
    var showRefreshButton: Bool

    private enum CodingKeys: String, CodingKey {
        case elements, version, showPlanBadge, showRefreshButton
    }

    init(
        elements: [PopoverElement],
        version: Int = PopoverComposition.currentVersion,
        showPlanBadge: Bool = true,
        showRefreshButton: Bool = true
    ) {
        self.elements = elements
        self.version = version
        self.showPlanBadge = showPlanBadge
        self.showRefreshButton = showRefreshButton
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Lossy element list: an element a newer version wrote with an unknown
        // kind/style is silently dropped, everything else survives.
        elements = c.decodeLossyArray(PopoverElement.self, forKey: .elements)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        showPlanBadge = (try? c.decodeIfPresent(Bool.self, forKey: .showPlanBadge)) ?? true
        showRefreshButton = (try? c.decodeIfPresent(Bool.self, forKey: .showRefreshButton)) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(elements, forKey: .elements)
        try c.encode(version, forKey: .version)
        // On v2 compositions the legacy toggles mirror the chrome elements'
        // visibility, so a downgraded build (which drops the unknown kinds
        // from the element list) still shows the header the user expects.
        try c.encode(
            version >= 2 ? chromeElementVisible(.planBadge) : showPlanBadge,
            forKey: .showPlanBadge
        )
        try c.encode(
            version >= 2 ? chromeElementVisible(.refreshButton) : showRefreshButton,
            forKey: .showRefreshButton
        )
    }

    private func chromeElementVisible(_ kind: PopoverElementKind) -> Bool {
        elements.contains { $0.kind == kind && !$0.isHidden }
    }

    var visibleElements: [PopoverElement] { elements.filter { !$0.isHidden } }

    /// Validation gate used by `SettingsStore.reconcile` - an all-hidden or
    /// empty composition falls back to the default template.
    var hasVisibleContent: Bool { !visibleElements.isEmpty }

    /// Structural match ignoring element UUIDs (and the legacy toggles /
    /// version), so the editor can tell which template the current
    /// composition came from - built-ins mint fresh ids on every access, so
    /// plain `==` would never match.
    func isEquivalent(to other: PopoverComposition) -> Bool {
        guard elements.count == other.elements.count else { return false }
        for (a, b) in zip(elements, other.elements) where
            a.kind != b.kind || a.style != b.style || a.width != b.width
            || a.isHidden != b.isHidden || a.options != b.options
            || a.account != b.account || a.source != b.source || a.window != b.window {
            return false
        }
        return true
    }

    static let `default` = PopoverBuiltinTemplate.classic.composition

    /// The layout with a compact section for an added account: its session
    /// and weekly limits as two half-width chips, right after the last Claude
    /// element so the Claude accounts stay together above Codex. Unchanged
    /// when the account already has an element here. Without a 5-hour window
    /// (Claude Ultra) the pair is the weekly limit and its pace.
    func addingAccountSection(_ id: AccountID, hasSessionWindow: Bool = true) -> PopoverComposition {
        guard !id.isMain, !elements.contains(where: { $0.account == id }) else { return self }
        let added = hasSessionWindow ? [
            PopoverElement(kind: .session, style: .chip, width: .half, options: .init(showReset: true), account: id),
            PopoverElement(kind: .weekly, style: .chip, width: .half, options: .init(showReset: true), account: id),
        ] : [
            PopoverElement(kind: .weekly, style: .chip, width: .half, options: .init(showReset: true), account: id),
            PopoverElement(kind: .weeklyPacing, style: .paceTile, width: .half, account: id),
        ]
        var next = self
        let insertAt = elements.lastIndex { $0.kind.provider == .claude }.map { $0 + 1 } ?? elements.count
        next.elements.insert(contentsOf: added, at: insertAt)
        return next
    }

    /// The layout with a compact Codex section (see `addingSection(for:)`).
    func addingCodexSection() -> PopoverComposition {
        addingSection(for: ProviderRegistry.codex)
    }

    /// The layout with a compact section for a provider, built like an added
    /// account's: its first two seed windows as two half-width chips, right
    /// after the last element that belongs to a provider (Claude's accounts
    /// first, the other providers after them). Unchanged when the layout
    /// already shows that provider anywhere, or when it declares no seed.
    func addingSection(for descriptor: ProviderDescriptor) -> PopoverComposition {
        let id = descriptor.id
        guard id != .claude, !elements.contains(where: { $0.provider == id }) else { return self }
        let added = descriptor.seeds.windows.prefix(2).compactMap {
            PopoverElement.metric(.usage(id, $0), style: .chip, width: .half, options: .init(showReset: true))
        }
        guard !added.isEmpty else { return self }
        var next = self
        // With no provider element at all, just below the chrome row.
        let insertAt = elements.lastIndex { $0.provider != nil }.map { $0 + 1 }
            ?? elements.firstIndex { !$0.kind.isChrome }
            ?? elements.count
        next.elements.insert(contentsOf: added, at: insertAt)
        return next
    }

    /// Codex mode's first layout: Classic, as Claude gets it (two rings, then
    /// both paces), drawn from Codex's windows.
    static var codexClassic: PopoverComposition {
        modeSeed(for: ProviderRegistry.codex)
    }

    /// A provider mode's first layout: Classic, as Claude gets it, with
    /// Claude's session read from the provider's first seed window and its
    /// week from the second (usage and pace alike). A cell with no window to
    /// read (a provider declaring one window has no second ring) is left out;
    /// chrome, utilities and actions stay. Classic itself for Claude.
    static func modeSeed(for descriptor: ProviderDescriptor) -> PopoverComposition {
        var composition = PopoverBuiltinTemplate.classic.composition
        guard descriptor.id != .claude else { return composition }
        let windows = descriptor.seeds.windows
        composition.elements = composition.elements.compactMap { element in
            guard element.kind.provider != nil else { return element }
            guard let slot = element.kind.seedSlot, slot.index < windows.count,
                  var mapped = PopoverElement.metric(
                    MetricRef(provider: descriptor.id, window: windows[slot.index], measure: slot.measure),
                    style: element.style, width: element.width, options: element.options
                  ) else { return nil }
            mapped.id = element.id
            mapped.isHidden = element.isHidden
            return mapped
        }
        return composition
    }

    /// What Codex mode was seeded with before it started from Classic: the
    /// Side by side template with its Claude half taken out. A stored Codex
    /// layout still equivalent to it was never touched by the user, so it
    /// moves to `codexClassic`; any other one is theirs and stays.
    static var legacyCodexSeed: PopoverComposition {
        var composition = PopoverBuiltinTemplate.sideBySide.composition
        composition.elements = composition.elements.filter { ProviderMode.codex.shows($0.kind.provider) }
        return composition
    }
}

extension PopoverElementKind {
    /// The Codex kind that reads the same window as this Claude kind, for the
    /// four Codex has. Nil for everything else (Fable, Sonnet, Extra Credits,
    /// the Codex kinds themselves and chrome).
    var codexCounterpart: PopoverElementKind? {
        switch self {
        case .session: return .codexSession
        case .weekly: return .codexWeekly
        case .sessionPacing: return .codexSessionPacing
        case .weeklyPacing: return .codexWeeklyPacing
        default: return nil
        }
    }

    /// Which of a provider's seed windows this Claude kind stands for when a
    /// provider mode is seeded from a Claude template: the session is the
    /// first window, the week the second. Nil for everything else.
    var seedSlot: (index: Int, measure: MetricMeasure)? {
        switch self {
        case .session: return (0, .usage)
        case .weekly: return (1, .usage)
        case .sessionPacing: return (0, .pacing)
        case .weeklyPacing: return (1, .pacing)
        default: return nil
        }
    }
}

// MARK: - Templates

/// Built-in starting points. Classic / Compact / Focus faithfully recreate the
/// three pre-5.9 layouts (they double as migration reference targets).
enum PopoverBuiltinTemplate: String, CaseIterable, Identifiable {
    // Declaration order is presentation order for a single provider. With
    // both on, `ordered(for:)` floats the paired ones to the top: All is the
    // mode most people land in, and a layout built for two providers sitting
    // last in the list is the one they never find.
    case classic
    case sessionsOnly
    case weeklyOutlook
    case compact
    case pace
    case focus
    case minimalist
    case fableFirst
    case complete
    case sideBySide

    var id: String { rawValue }

    /// Whether a template is built around having two providers to compare.
    enum Scope {
        /// Reads the same whatever is on. In a provider mode the other
        /// provider's cells gate out and the row recompacts.
        case universal
        /// Pairs each provider with its counterpart. Worth offering first when
        /// both are on, worth offering last when only one is.
        case paired
    }

    var scope: Scope {
        switch self {
        case .sideBySide, .sessionsOnly, .weeklyOutlook: return .paired
        default: return .universal
        }
    }

    /// The list a picker should show, most relevant first.
    static func ordered(for mode: ProviderMode, providerCount: Int) -> [PopoverBuiltinTemplate] {
        let pairedFirst = providerCount > 1 && mode == .all
        return allCases.sorted { lhs, rhs in
            let lk = (lhs.scope == .paired) == pairedFirst ? 0 : 1
            let rk = (rhs.scope == .paired) == pairedFirst ? 0 : 1
            if lk != rk { return lk < rk }
            return lhs.declarationIndex < rhs.declarationIndex
        }
    }

    private var declarationIndex: Int {
        Self.allCases.firstIndex(of: self) ?? 0
    }

    var localizedName: String {
        NSLocalizedString("popoverTemplate.\(rawValue)", comment: "")
    }

    /// The ex-header chrome pair every template starts with -> plan badge on
    /// the left, refresh button on the right (one half+half row).
    /// The row every built-in template opens with.
    ///
    /// The provider switch is deliberately absent: it is pinned chrome above
    /// the composition now, not an element inside it. As an element it lived
    /// inside each mode's layout, so switching into a mode whose layout did
    /// not carry it removed the only way back out.
    private static var chromeRow: [PopoverElement] {
        [
            PopoverElement(kind: .planBadge, style: .badge, width: .half),
            PopoverElement(kind: .refreshButton, style: .actionButton, width: .half),
        ]
    }

    /// Fresh element instances (new UUIDs) on every access, so applying a
    /// template twice never collides ids with a live composition.
    var composition: PopoverComposition {
        switch self {
        case .classic:
            return PopoverComposition(elements: Self.chromeRow + [
                PopoverElement(kind: .session, style: .gaugeRing, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .weekly, style: .gaugeRing, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .sessionPacing, style: .paceBar, width: .full),
                PopoverElement(kind: .weeklyPacing, style: .paceBar, width: .full),
                PopoverElement(kind: .watchers, style: .utilityRow, width: .full),
                PopoverElement(kind: .timestamp, style: .utilityRow, width: .full),
                PopoverElement(kind: .openButton, style: .actionButton, width: .full),
                PopoverElement(kind: .quitButton, style: .actionButton, width: .full),
            ])
        case .compact:
            return PopoverComposition(elements: Self.chromeRow + [
                PopoverElement(kind: .session, style: .chip, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .weekly, style: .chip, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .sessionPacing, style: .paceTile, width: .half),
                PopoverElement(kind: .weeklyPacing, style: .paceTile, width: .half),
                PopoverElement(kind: .watchers, style: .utilityRow, width: .full),
                PopoverElement(kind: .timestamp, style: .utilityRow, width: .full),
                PopoverElement(kind: .openButton, style: .actionButton, width: .full),
                PopoverElement(kind: .quitButton, style: .actionButton, width: .full),
            ])
        case .focus:
            return PopoverComposition(elements: Self.chromeRow + [
                PopoverElement(kind: .session, style: .arc, width: .full, options: .init(content: .resetCountdown)),
                PopoverElement(kind: .session, style: .bigText, width: .half, options: .init(content: .percent)),
                PopoverElement(kind: .weekly, style: .bigText, width: .half, options: .init(content: .percent)),
                PopoverElement(kind: .sessionPacing, style: .paceText, width: .full),
                PopoverElement(kind: .weeklyPacing, style: .paceText, width: .full),
                PopoverElement(kind: .watchers, style: .utilityRow, width: .full),
                PopoverElement(kind: .timestamp, style: .utilityRow, width: .full),
                PopoverElement(kind: .openButton, style: .actionButton, width: .full),
                PopoverElement(kind: .quitButton, style: .actionButton, width: .full),
            ])
        case .minimalist:
            return PopoverComposition(elements: Self.chromeRow + [
                PopoverElement(kind: .session, style: .gaugeRing, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .weekly, style: .gaugeRing, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .timestamp, style: .utilityRow, width: .full),
            ])
        case .fableFirst:
            return PopoverComposition(elements: Self.chromeRow + [
                PopoverElement(kind: .fable, style: .arc, width: .full, options: .init(content: .percent)),
                PopoverElement(kind: .session, style: .bigText, width: .half, options: .init(content: .percent)),
                PopoverElement(kind: .weekly, style: .bigText, width: .half, options: .init(content: .percent)),
                PopoverElement(kind: .timestamp, style: .utilityRow, width: .full),
            ])
        case .sideBySide:
            // Session next to session, weekly next to weekly, so the two
            // providers read as one dashboard rather than two stacked ones.
            // Rings default to half width, so pairing costs no vertical space
            // over a single-provider layout. Whichever side is absent gates
            // itself out and the row recompacts.
            return PopoverComposition(elements: Self.chromeRow + [
                PopoverElement(kind: .session, style: .gaugeRing, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .codexSession, style: .gaugeRing, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .weekly, style: .chip, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .codexWeekly, style: .chip, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .sessionPacing, style: .paceTile, width: .half),
                PopoverElement(kind: .codexSessionPacing, style: .paceTile, width: .half),
                PopoverElement(kind: .timestamp, style: .utilityRow, width: .full),
                PopoverElement(kind: .openButton, style: .actionButton, width: .full),
                PopoverElement(kind: .quitButton, style: .actionButton, width: .full),
            ])
        case .sessionsOnly:
            // One question only: can I keep working right now. Both session
            // windows, full width each so the number is unmissable, and
            // nothing else on the surface to read past.
            return PopoverComposition(elements: Self.chromeRow + [
                PopoverElement(kind: .session, style: .gaugeRing, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .codexSession, style: .gaugeRing, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .openButton, style: .actionButton, width: .full),
            ])
        case .weeklyOutlook:
            // The planning view: the long windows and whether you are ahead of
            // them. Deliberately no session cell, because the thing that
            // blocks you today is not the thing you plan a week around.
            return PopoverComposition(elements: Self.chromeRow + [
                PopoverElement(kind: .weekly, style: .gaugeRing, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .codexWeekly, style: .gaugeRing, width: .half, options: .init(showReset: true)),
                PopoverElement(kind: .weeklyPacing, style: .paceBar, width: .full),
                PopoverElement(kind: .codexWeeklyPacing, style: .paceBar, width: .full),
                PopoverElement(kind: .timestamp, style: .utilityRow, width: .full),
                PopoverElement(kind: .openButton, style: .actionButton, width: .full),
            ])
        case .pace:
            // Rhythm rather than level: how fast you are burning, not how much
            // is left. Percentages are the one thing this layout leaves out.
            return PopoverComposition(elements: Self.chromeRow + [
                PopoverElement(kind: .sessionPacing, style: .paceBar, width: .full),
                PopoverElement(kind: .codexSessionPacing, style: .paceBar, width: .full),
                PopoverElement(kind: .weeklyPacing, style: .paceBar, width: .full),
                PopoverElement(kind: .codexWeeklyPacing, style: .paceBar, width: .full),
                PopoverElement(kind: .timestamp, style: .utilityRow, width: .full),
                PopoverElement(kind: .openButton, style: .actionButton, width: .full),
            ])
        case .complete:
            return PopoverComposition(elements: Self.chromeRow + [
                PopoverElement(kind: .session, style: .gaugeRing, width: .full, options: .init(showReset: true)),
                PopoverElement(kind: .weekly, style: .gaugeRing, width: .third),
                PopoverElement(kind: .fable, style: .gaugeRing, width: .third),
                PopoverElement(kind: .extraCredits, style: .gaugeRing, width: .third),
                PopoverElement(kind: .sessionPacing, style: .paceBar, width: .full),
                PopoverElement(kind: .weeklyPacing, style: .paceBar, width: .full),
                PopoverElement(kind: .watchers, style: .utilityRow, width: .full),
                PopoverElement(kind: .timestamp, style: .utilityRow, width: .full),
                PopoverElement(kind: .openButton, style: .actionButton, width: .half),
                PopoverElement(kind: .quitButton, style: .actionButton, width: .half),
            ])
        }
    }

    /// Whether `composition` is this template, as it ships now or as an
    /// earlier version shipped it: a popover applied from Complete while it
    /// still had a Sonnet ring after the weekly one keeps reading as Complete
    /// in the editor.
    func matches(_ composition: PopoverComposition) -> Bool {
        if self.composition.isEquivalent(to: composition) { return true }
        guard self == .complete else { return false }
        var legacy = self.composition
        guard let weekly = legacy.elements.firstIndex(where: { $0.kind == .weekly }) else { return false }
        legacy.elements.insert(PopoverElement(kind: .sonnet, style: .gaugeRing, width: .third), at: weekly + 1)
        return legacy.isEquivalent(to: composition)
    }
}

/// A popover composition the user saved under a name. Persisted as a JSON blob
/// under the `popoverUserTemplates` UserDefaults key. Backed by the generic
/// `UserTemplate<C>` so the menu bar editor can reuse the same container; the
/// field layout is unchanged, so the stored blob stays compatible.
typealias PopoverUserTemplate = UserTemplate<PopoverComposition>

// MARK: - Labels (editor UI)

extension PopoverElementKind {
    /// NSLocalizedString, not String(localized:) - an interpolated key would
    /// become a "%@" placeholder (same pitfall as PopoverBlockID before it).
    var localizedLabel: String {
        NSLocalizedString("popoverElement.\(rawValue)", comment: "")
    }

    /// SF Symbol shown next to the kind in the editor list and add menu.
    var symbolName: String {
        switch self {
        case .session: return "bolt.fill"
        case .weekly: return "calendar"
        case .sonnet: return "quote.opening"
        case .fable: return "books.vertical.fill"
        case .extraCredits: return "creditcard.fill"
        case .codexSession: return "bolt.horizontal.fill"
        case .codexWeekly: return "calendar.badge.clock"
        case .sessionPacing, .weeklyPacing, .fablePacing: return "speedometer"
        case .codexSessionPacing, .codexWeeklyPacing: return "speedometer"
        case .watchers: return "eye.fill"
        case .timestamp: return "clock"
        case .providerSwitch: return "arrow.left.arrow.right"
        case .planBadge: return "checkmark.seal.fill"
        case .openButton: return "diamond.fill"
        case .quitButton: return "power"
        case .refreshButton: return "arrow.clockwise"
        case .providerUsage: return "gauge.medium"
        case .providerPacing: return "speedometer"
        }
    }
}

extension PopoverElementStyle {
    var localizedLabel: String {
        NSLocalizedString("popoverStyle.\(rawValue)", comment: "")
    }
}

extension PopoverElementWidth {
    var localizedLabel: String {
        NSLocalizedString("popoverWidth.\(rawValue)", comment: "")
    }

    var symbolName: String {
        switch self {
        case .full: return "rectangle.fill"
        case .half: return "rectangle.split.2x1.fill"
        case .third: return "rectangle.split.3x1.fill"
        }
    }
}

// MARK: - Adding from the editor

extension PopoverElement {
    /// A new element as the Studio editor adds it: the kind's first style at
    /// its default width, the reset line on for the two windows that have
    /// one, and the account of the group it was picked from. Only a Claude
    /// kind of an added account carries an account; the main account and
    /// every other kind leave it unset, which is what the mode's default
    /// reads anyway and keeps a layout portable between accounts.
    static func added(kind: PopoverElementKind, account: AccountID?) -> PopoverElement {
        let style = kind.allowedStyles.first ?? .utilityRow
        return PopoverElement(
            kind: kind,
            style: style,
            width: style.defaultWidth,
            options: PopoverElementOptions(showReset: kind == .session || kind == .weekly),
            account: kind.provider == .claude && account?.isMain == false ? account : nil
        )
    }
}

// MARK: - Templates in a provider's mode

extension PopoverBuiltinTemplate {
    /// The template as a provider's own mode applies it: every Claude
    /// window cell read from the provider's seed windows, as its first
    /// layout is (`PopoverComposition.modeSeed(for:)`, which is Classic
    /// mapped this way), and the other providers' half of a paired template
    /// left out. Chrome, utilities and actions stay.
    ///
    /// Nil when the template does not apply: it is built around a Claude
    /// pool no provider window stands for (Fable, Sonnet, Extra Credits), or
    /// nothing but chrome would be left. The template itself for Claude.
    func composition(for descriptor: ProviderDescriptor) -> PopoverComposition? {
        let base = composition
        guard descriptor.id != .claude else { return base }
        let windows = descriptor.seeds.windows
        var elements: [PopoverElement] = []
        for element in base.elements {
            guard let provider = element.provider else {
                elements.append(element)
                continue
            }
            guard provider == .claude else { continue }
            guard let slot = element.kind.seedSlot else { return nil }
            guard slot.index < windows.count,
                  var mapped = PopoverElement.metric(
                    MetricRef(provider: descriptor.id, window: windows[slot.index], measure: slot.measure),
                    style: element.style, width: element.width, options: element.options
                  ) else { continue }
            mapped.isHidden = element.isHidden
            elements.append(mapped)
        }
        guard elements.contains(where: { $0.provider != nil }) else { return nil }
        var mappedComposition = base
        mappedComposition.elements = elements
        return mappedComposition
    }
}
