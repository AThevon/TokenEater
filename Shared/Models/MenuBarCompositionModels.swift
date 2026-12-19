import Foundation

// MARK: - Segment vocabulary
//
// The composable menu bar model (v5.10+). The status-bar item is an ordered
// list of segments drawn left to right; each segment = a metric kind + a
// visual style + options. Replaces the fixed hardcoded segment order + the
// single global `menuBarStyle`, so segments become reorderable and each one
// carries its own look.
//
// Rendered in AppKit by MenuBarRenderer (NSImage), so there is no grid / width
// concept like the popover: a segment sizes to its content. Shares the tolerant
// Codable helper and the `UserTemplate` container with the popover.

// `MetricProvider` (now `ProviderID`) and `ProviderMode` live in
// ProviderModels.swift, the provider vocabulary every surface shares.

/// What a menu bar segment shows.
enum MenuBarSegmentKind: String, Codable, CaseIterable, Identifiable {
    // Usage metrics (percentage)
    case session, weekly, sonnet, fable, extraCredits
    // Codex usage. Additive raw values, same lossy-decode property as the
    // popover kinds: an older build drops what it does not recognise.
    case codexSession, codexWeekly
    // Pacing (delta vs linear pace)
    case sessionPacing, weeklyPacing, fablePacing
    case codexSessionPacing, codexWeeklyPacing
    // Status / time
    case sessionReset, serviceStatus
    // Any provider but Claude, any window: the segment names both
    // (`MenuBarSegment.source`, `.window`). Codex keeps its four kinds above,
    // which an older build can read; these are what every later provider
    // (and a Codex window the four do not cover) is written with.
    case providerUsage, providerPacing

    /// The fixed vocabulary, in the order 6.x listed it: every kind whose
    /// meaning is complete without a source and a window. The two generic
    /// kinds are left out on purpose: an editor offers them once per
    /// provider and window (`MenuBarSegment.metric(_:style:)`), never as a
    /// bare entry, and this list is the one the frozen 6.x tests pin.
    static let allCases: [MenuBarSegmentKind] = [
        .session, .weekly, .sonnet, .fable, .extraCredits,
        .codexSession, .codexWeekly,
        .sessionPacing, .weeklyPacing, .fablePacing,
        .codexSessionPacing, .codexWeeklyPacing,
        .sessionReset, .serviceStatus,
    ]

    /// The kinds that carry their provider and window on the segment.
    static let genericCases: [MenuBarSegmentKind] = [.providerUsage, .providerPacing]

    var isGeneric: Bool { self == .providerUsage || self == .providerPacing }

    /// Pacing segments read a rate rather than a level. The editors group by
    /// provider first and family second, and this is the family split.
    var isPacing: Bool {
        switch self {
        case .sessionPacing, .weeklyPacing, .fablePacing,
             .codexSessionPacing, .codexWeeklyPacing, .providerPacing:
            return true
        default:
            return false
        }
    }

    var id: String { rawValue }

    enum Family { case usage, pacing, status }

    var family: Family {
        switch self {
        case .session, .weekly, .sonnet, .fable, .extraCredits,
             .codexSession, .codexWeekly, .providerUsage:
            return .usage
        case .sessionPacing, .weeklyPacing, .fablePacing,
             .codexSessionPacing, .codexWeeklyPacing, .providerPacing:
            return .pacing
        case .sessionReset, .serviceStatus:
            return .status
        }
    }

    /// Styles this kind can render as. The editor filters its style menu with
    /// this; `MenuBarCompositionModelsTests` asserts the matrix stays sane.
    var allowedStyles: [MenuBarSegmentStyle] {
        switch family {
        case .usage: return [.labelValue, .valueOnly, .mono, .pill]
        case .pacing: return [.dot, .dotDelta, .delta, .pill]
        case .status:
            switch self {
            case .sessionReset: return [.text, .pill]
            case .serviceStatus: return [.glyph, .pill]
            default: return [.text]
            }
        }
    }

    /// Presence-gated kinds render nothing (and the editor greys them) when the
    /// account lacks the metric, matching the pre-5.10 menu bar.
    var isPresenceGated: Bool {
        switch self {
        case .sonnet, .fable, .extraCredits, .fablePacing,
             .codexSession, .codexWeekly, .codexSessionPacing, .codexWeeklyPacing,
             .providerUsage, .providerPacing:
            return true
        default:
            return false
        }
    }

    /// Which provider the segment reads from. The editor groups its add menu
    /// by this, so a Claude-only user is not scrolling past Codex entries.
    ///
    /// Nil for the generic kinds, whose provider is on the segment: read
    /// `MenuBarSegment.provider` wherever a segment is at hand.
    var provider: MetricProvider? {
        switch self {
        case .codexSession, .codexWeekly, .codexSessionPacing, .codexWeeklyPacing:
            return .codex
        case .session, .weekly, .sonnet, .fable, .extraCredits,
             .sessionPacing, .weeklyPacing, .fablePacing, .sessionReset:
            return .claude
        // Service status is about the vendor's own health, and it is rendered
        // for whichever vendors are being watched, so it belongs to no mode.
        case .serviceStatus, .providerUsage, .providerPacing:
            return nil
        }
    }

    /// What a fixed kind shows, as a reference. Nil for the generic kinds
    /// (read `MenuBarSegment.metricRef`) and for what is not a window: Extra
    /// Credits (a paid pool), the reset countdown and the service status.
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
        case .extraCredits, .sessionReset, .serviceStatus, .providerUsage, .providerPacing:
            return nil
        }
    }

    /// The fixed kind that already spells `ref`, so a layout keeps writing
    /// what an older build can read: Codex's session and weekly windows stay
    /// `codexSession` and friends. Nil when only a generic kind can say it.
    static func fixedKind(for ref: MetricRef) -> MenuBarSegmentKind? {
        allCases.first { $0.fixedMetricRef == ref }
    }
}

/// How a segment renders. Plain styles draw as an `NSAttributedString` run;
/// `pill` draws a tinted capsule. Both are mixed freely in one status item.
enum MenuBarSegmentStyle: String, Codable, CaseIterable, Identifiable {
    /// "5h 62%" - short label + colored value (the classic look).
    case labelValue
    /// "62%" - value only, no label.
    case valueOnly
    /// "5h:62" - monospaced, colon separator, no percent sign.
    case mono
    /// Value in a tinted rounded capsule (the badge look). For pacing it shows
    /// the shape + delta; for status the status text.
    case pill
    /// Pacing shape glyph only (colored by zone).
    case dot
    /// Pacing shape glyph + signed delta.
    case dotDelta
    /// Signed delta only.
    case delta
    /// Plain text (session reset countdown).
    case text
    /// Status symbol glyph (+ countdown when down).
    case glyph

    var id: String { rawValue }

    var localizedLabel: String {
        NSLocalizedString("menuBarStyle.segment.\(rawValue)", comment: "")
    }
}

// MARK: - Options

struct MenuBarSegmentOptions: Codable, Equatable {
    /// Shape drawn for pacing dot styles.
    var pacingShape: PacingShape
    /// Relative / absolute / both, for the session reset segment.
    var resetFormat: ResetDisplayFormat

    init(pacingShape: PacingShape = .circle, resetFormat: ResetDisplayFormat = .relative) {
        self.pacingShape = pacingShape
        self.resetFormat = resetFormat
    }

    // Tolerant decoding so future option fields never break old blobs.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pacingShape = (try? c.decodeIfPresent(PacingShape.self, forKey: .pacingShape)) ?? .circle
        resetFormat = (try? c.decodeIfPresent(ResetDisplayFormat.self, forKey: .resetFormat)) ?? .relative
    }
}

// MARK: - Segment

struct MenuBarSegment: Codable, Equatable, Identifiable {
    var id: UUID
    var kind: MenuBarSegmentKind
    var style: MenuBarSegmentStyle
    var isHidden: Bool
    var options: MenuBarSegmentOptions
    /// The Claude account a Claude segment reads. Nil is the account the mode
    /// shows (the main one, or the focused one in Claude mode), so every
    /// segment written before accounts existed keeps meaning what it meant.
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
        case id, kind, style, isHidden, options, account, source, window
    }

    init(
        id: UUID = UUID(),
        kind: MenuBarSegmentKind,
        style: MenuBarSegmentStyle,
        isHidden: Bool = false,
        options: MenuBarSegmentOptions = MenuBarSegmentOptions(),
        account: AccountID? = nil,
        source: ProviderID? = nil,
        window: WindowRef? = nil
    ) {
        self.id = id
        self.kind = kind
        self.style = style
        self.isHidden = isHidden
        self.options = options
        self.account = account
        self.source = kind.isGeneric ? source : nil
        self.window = kind.isGeneric ? window : nil
    }

    /// A segment showing `ref`: the fixed kind that already spells it when
    /// there is one (Claude's, and Codex's session and weekly windows), so
    /// the layout stays readable by an older build; a generic kind otherwise.
    /// Nil for a Claude reference no fixed kind covers (Claude has no generic
    /// segment: its numbers come from `UsageStore`).
    static func metric(
        _ ref: MetricRef,
        style: MenuBarSegmentStyle,
        options: MenuBarSegmentOptions = MenuBarSegmentOptions()
    ) -> MenuBarSegment? {
        if let kind = MenuBarSegmentKind.fixedKind(for: ref) {
            return MenuBarSegment(kind: kind, style: style, options: options)
        }
        guard ref.provider != .claude else { return nil }
        return MenuBarSegment(
            kind: ref.measure == .usage ? .providerUsage : .providerPacing,
            style: style,
            options: options,
            source: ref.provider,
            window: ref.window
        )
    }

    /// The provider this segment reads: the kind's, or `source` for a
    /// generic kind. Nil for the service status, which belongs to no mode.
    /// Use this rather than `kind.provider` wherever a segment is at hand.
    var provider: MetricProvider? { source ?? kind.provider }

    /// The provider, window and measure this segment shows, or nil for what
    /// is not a window (Extra Credits, the reset countdown, the service
    /// status). Resolve it against the provider's store with
    /// `ProvidersStore.resolve(_:)`; Claude references stay on Claude's path.
    var metricRef: MetricRef? {
        guard kind.isGeneric else { return kind.fixedMetricRef }
        guard let source else { return nil }
        return MetricRef(provider: source, window: window, measure: kind == .providerUsage ? .usage : .pacing)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Unknown kind/style raw values (blob written by a newer app version)
        // throw here; the composition decoder drops the segment instead of
        // failing the whole blob.
        kind = try c.decode(MenuBarSegmentKind.self, forKey: .kind)
        style = try c.decode(MenuBarSegmentStyle.self, forKey: .style)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        isHidden = (try? c.decodeIfPresent(Bool.self, forKey: .isHidden)) ?? false
        options = (try? c.decodeIfPresent(MenuBarSegmentOptions.self, forKey: .options)) ?? MenuBarSegmentOptions()
        // An unreadable account falls back to the mode's account rather than
        // dropping the segment.
        account = (try? c.decodeIfPresent(AccountID.self, forKey: .account)) ?? nil
        let generic = try Self.decodeSource(kind: kind, from: c)
        source = generic.source
        window = generic.window
    }

    /// A generic kind's provider and window, or nil for a fixed kind. A
    /// generic segment with no readable provider, Claude as its provider, or
    /// an unreadable window throws, and the composition decoder drops that
    /// segment alone. A well-formed provider that is not registered is kept:
    /// a provider added at run time may register after the layouts load, and
    /// such a segment draws nothing meanwhile (it is presence gated).
    fileprivate static func decodeSource(
        kind: MenuBarSegmentKind,
        from c: KeyedDecodingContainer<CodingKeys>
    ) throws -> (source: ProviderID?, window: WindowRef?) {
        guard kind.isGeneric else { return (nil, nil) }
        let source = try c.decode(ProviderID.self, forKey: .source)
        guard source != .claude else {
            throw DecodingError.dataCorruptedError(forKey: .source, in: c, debugDescription: "Claude has no generic segment")
        }
        return (source, try c.decodeIfPresent(WindowRef.self, forKey: .window))
    }

    /// Style clamped to what the kind allows - a decoded or programmatic
    /// mismatch renders as the kind's first legal style instead of nothing.
    var effectiveStyle: MenuBarSegmentStyle {
        kind.allowedStyles.contains(style) ? style : (kind.allowedStyles.first ?? .text)
    }
}

// MARK: - Composition

struct MenuBarComposition: Codable, Equatable {
    /// Ordered list; order = left-to-right render order.
    var segments: [MenuBarSegment]

    init(segments: [MenuBarSegment]) {
        self.segments = segments
    }

    /// Unknown keys are ignored: an `accountLabel` written by a 6.1
    /// pre-release (dots, or dots and names) is dropped the next time the
    /// layout is saved, since the bar now marks accounts by colour alone.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        segments = c.decodeLossyArray(MenuBarSegment.self, forKey: .segments)
    }

    var visibleSegments: [MenuBarSegment] { segments.filter { !$0.isHidden } }

    /// Validation gate used by `SettingsStore.reconcile`. Unlike the popover
    /// (which falls back to a template when empty), an empty menu bar is a
    /// legitimate choice - `MenuBarRenderer` already draws the app logo when
    /// no segment is visible - so this only reports emptiness; the store keeps
    /// the composition as-is.
    var hasVisibleContent: Bool { !visibleSegments.isEmpty }

    /// Structural match ignoring segment UUIDs, so the editor can tell which
    /// template the current composition came from (built-ins mint fresh ids).
    func isEquivalent(to other: MenuBarComposition) -> Bool {
        guard segments.count == other.segments.count else { return false }
        for (a, b) in zip(segments, other.segments) where
            a.kind != b.kind || a.style != b.style
            || a.isHidden != b.isHidden || a.options != b.options
            || a.account != b.account || a.source != b.source || a.window != b.window {
            return false
        }
        return true
    }

    static let `default` = MenuBarBuiltinTemplate.classic.composition

    /// The layout with an added account's segments, put right after the
    /// last Claude segment so every Claude account reads as one run before
    /// Codex. They copy the main account's visible Claude usage segments,
    /// kind and style, two at most (the session alone when it shows none),
    /// so the new account reads like the rest of the bar. From the third
    /// account in the bar on, only the first of them: next to the notch a
    /// bar runs out of room fast. Unchanged when the account already has a
    /// segment here. An account whose plan has no 5-hour window (Claude
    /// Ultra, known from its profile at Connect) gets no session segment:
    /// the week takes its place.
    func addingAccountSegments(_ id: AccountID, hasSessionWindow: Bool = true) -> MenuBarComposition {
        guard !id.isMain, !segments.contains(where: { $0.account == id }) else { return self }
        // Sonnet is left out: almost no account gets that limit any more, so
        // a copy would most likely draw nothing and take one of the two
        // places. Fable and Extra Credits are copied as they always were.
        let mainUsage = visibleSegments.filter {
            $0.kind.provider == .claude && $0.kind.family == .usage && $0.kind != .sonnet
                && ($0.account ?? .main).isMain
        }
        var models: [MenuBarSegment] = []
        for var segment in mainUsage {
            if !hasSessionWindow, segment.kind == .session { segment.kind = .weekly }
            guard !models.contains(where: { $0.kind == segment.kind }) else { continue }
            models.append(segment)
        }
        var added = models.prefix(2).map {
            MenuBarSegment(kind: $0.kind, style: $0.effectiveStyle, account: id)
        }
        if added.isEmpty {
            let style = visibleSegments
                .first { $0.kind.provider == .claude && $0.kind.family == .usage }?
                .effectiveStyle ?? .labelValue
            added = [MenuBarSegment(kind: hasSessionWindow ? .session : .weekly, style: style, account: id)]
        }
        let accountsInBar = Set(segments.compactMap(\.account).filter { !$0.isMain })
        if !accountsInBar.isEmpty { added = Array(added.prefix(1)) }
        var next = self
        let insertAt = segments.lastIndex { $0.kind.provider == .claude }.map { $0 + 1 } ?? segments.count
        next.segments.insert(contentsOf: added, at: insertAt)
        return next
    }

    /// The layout with Codex's session and weekly windows at its end (see
    /// `addingSegments(for:)`).
    func addingCodexSegments() -> MenuBarComposition {
        addingSegments(for: ProviderRegistry.codex)
    }

    /// The layout with a provider's first two seed windows at its end, drawn
    /// in the style of the first Claude usage segment so the providers read
    /// alike (the bar puts the provider's mark in front of them). Unchanged
    /// when the layout already has a segment of that provider, hidden ones
    /// included, or when the provider declares no seed.
    func addingSegments(for descriptor: ProviderDescriptor) -> MenuBarComposition {
        let id = descriptor.id
        guard id != .claude, !segments.contains(where: { $0.provider == id }) else { return self }
        let style = visibleSegments
            .first { $0.kind.provider == .claude && $0.kind.family == .usage }?
            .effectiveStyle ?? .labelValue
        let added = descriptor.seeds.windows.prefix(2).compactMap {
            MenuBarSegment.metric(.usage(id, $0), style: style)
        }
        guard !added.isEmpty else { return self }
        var next = self
        next.segments.append(contentsOf: added)
        return next
    }

    /// A provider mode's bar when the All bar gives it nothing to start
    /// from: its seed windows, label and value. Empty for Claude.
    static func modeSeed(for descriptor: ProviderDescriptor) -> MenuBarComposition {
        guard descriptor.id != .claude else { return MenuBarComposition(segments: []) }
        return MenuBarComposition(segments: descriptor.seeds.windows.prefix(2).compactMap {
            MenuBarSegment.metric(.usage(descriptor.id, $0), style: .labelValue)
        })
    }
}

// MARK: - Templates

/// Built-in starting points for the menu bar look.
enum MenuBarBuiltinTemplate: String, CaseIterable, Identifiable {
    // Same rule as the popover templates: declaration order is presentation
    // order with one provider, and `ordered(for:)` floats the paired ones up
    // when both are on.
    case classic
    case minimalist
    case pills
    case pacingFocus
    case resetClock
    case complete
    case duo
    case duoPills

    var id: String { rawValue }

    enum Scope { case universal, paired }

    var scope: Scope {
        switch self {
        case .duo, .duoPills: return .paired
        default: return .universal
        }
    }

    static func ordered(for mode: ProviderMode, providerCount: Int) -> [MenuBarBuiltinTemplate] {
        let pairedFirst = providerCount > 1 && mode == .all
        return allCases.sorted { lhs, rhs in
            let lk = (lhs.scope == .paired) == pairedFirst ? 0 : 1
            let rk = (rhs.scope == .paired) == pairedFirst ? 0 : 1
            if lk != rk { return lk < rk }
            return (allCases.firstIndex(of: lhs) ?? 0) < (allCases.firstIndex(of: rhs) ?? 0)
        }
    }

    var localizedName: String {
        NSLocalizedString("menuBarTemplate.\(rawValue)", comment: "")
    }

    /// Fresh segment instances (new UUIDs) on every access, so applying a
    /// template twice never collides ids with a live composition.
    var composition: MenuBarComposition {
        switch self {
        case .classic:
            return MenuBarComposition(segments: [
                MenuBarSegment(kind: .session, style: .labelValue),
                MenuBarSegment(kind: .weekly, style: .labelValue),
            ])
        case .minimalist:
            return MenuBarComposition(segments: [
                MenuBarSegment(kind: .session, style: .valueOnly),
            ])
        case .pills:
            return MenuBarComposition(segments: [
                MenuBarSegment(kind: .session, style: .pill),
                MenuBarSegment(kind: .weekly, style: .pill),
            ])
        case .pacingFocus:
            return MenuBarComposition(segments: [
                MenuBarSegment(kind: .session, style: .labelValue),
                MenuBarSegment(kind: .sessionPacing, style: .dotDelta),
            ])
        case .resetClock:
            // For the people whose question is when it lifts, not how much is
            // left: the session number and the countdown beside it.
            return MenuBarComposition(segments: [
                MenuBarSegment(kind: .session, style: .labelValue),
                MenuBarSegment(kind: .sessionReset, style: .text),
            ])
        case .duo:
            // Both session windows, nothing else. Two numbers is already a lot
            // of menu bar, so this is the paired layout that still fits.
            return MenuBarComposition(segments: [
                MenuBarSegment(kind: .session, style: .labelValue),
                MenuBarSegment(kind: .codexSession, style: .labelValue),
            ])
        case .duoPills:
            return MenuBarComposition(segments: [
                MenuBarSegment(kind: .session, style: .pill),
                MenuBarSegment(kind: .codexSession, style: .pill),
            ])
        case .complete:
            return MenuBarComposition(segments: [
                MenuBarSegment(kind: .session, style: .labelValue),
                MenuBarSegment(kind: .sessionReset, style: .text),
                MenuBarSegment(kind: .weekly, style: .labelValue),
                MenuBarSegment(kind: .sessionPacing, style: .dotDelta),
                MenuBarSegment(kind: .weeklyPacing, style: .dotDelta),
            ])
        }
    }

    /// Whether `composition` is this template, as it ships now or as an
    /// earlier version shipped it: a bar applied from Complete while it still
    /// ended on a Sonnet segment keeps reading as Complete in the editor.
    func matches(_ composition: MenuBarComposition) -> Bool {
        if self.composition.isEquivalent(to: composition) { return true }
        guard self == .complete else { return false }
        var legacy = self.composition
        legacy.segments.append(MenuBarSegment(kind: .sonnet, style: .labelValue))
        return legacy.isEquivalent(to: composition)
    }
}

/// A menu bar composition the user saved under a name. Persisted as a JSON
/// blob under the `menuBarUserTemplates` UserDefaults key.
typealias MenuBarUserTemplate = UserTemplate<MenuBarComposition>

// MARK: - Labels (editor UI)

extension MenuBarSegmentKind {
    var localizedLabel: String {
        NSLocalizedString("menuBarSegment.\(rawValue)", comment: "")
    }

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
        case .sessionReset: return "clock.arrow.circlepath"
        case .serviceStatus: return "dot.radiowaves.left.and.right"
        case .providerUsage: return "gauge.medium"
        case .providerPacing: return "speedometer"
        }
    }
}

// MARK: - Adding from the editor

extension MenuBarSegment {
    /// A new segment as the Studio editor adds it: the kind's first style,
    /// and the account of the group it was picked from. Only a Claude kind of
    /// an added account carries an account (see `PopoverElement.added`).
    static func added(kind: MenuBarSegmentKind, account: AccountID?) -> MenuBarSegment {
        MenuBarSegment(
            kind: kind,
            style: kind.allowedStyles.first ?? .text,
            account: kind.provider == .claude && account?.isMain == false ? account : nil
        )
    }
}


// MARK: - Provider windows (editor UI)

extension MenuBarSegment {
    /// The windows the Studio editor offers for a provider other than
    /// Claude, in order: the windows its descriptor seeds (Codex's session
    /// and weekly, which come out as Codex's own kinds), then every other
    /// window its store reports now (`reportedIDs`, the store's order), each
    /// once. A window that meters one model or pool is offered only by a
    /// provider that declares per-model limits, so Codex's add menu stays the
    /// four segments 6.x listed.
    static func offeredWindows(for descriptor: ProviderDescriptor, reportedIDs: [String]) -> [WindowRef] {
        var windows: [WindowRef] = []
        let perModel = descriptor.supports(.perModel)
        for ref in descriptor.seeds.windows where !windows.contains(ref) {
            windows.append(ref)
        }
        for id in reportedIDs {
            guard let ref = WindowRef.window(id), !windows.contains(ref) else { continue }
            guard perModel || !Self.isScoped(id) else { continue }
            windows.append(ref)
        }
        return windows
    }

    /// What the editor calls this segment: a fixed kind's own name, or, for
    /// a generic one, the window it reads (its cadence, its model, its
    /// length) and whether it is the pace. `snapshot` is that window as the
    /// provider reports it now, when it does; it names a model's window and
    /// the provider's first one.
    func editorLabel(window snapshot: ProviderWindowSnapshot?) -> String {
        guard kind.isGeneric else { return kind.localizedLabel }
        let pacing = kind == .providerPacing
        if let cadence = Self.nameableCadence(window, snapshot: snapshot) {
            let key = "menuBarSegment.window.\(cadence.rawValue)" + (pacing ? ".pacing" : "")
            return NSLocalizedString(key, comment: "")
        }
        let name = Self.windowName(window, snapshot: snapshot)
        guard pacing else { return name }
        return String(format: NSLocalizedString("menuBarSegment.window.named.pacing", comment: ""), name)
    }

    /// The cadence a reference is named by: its own, or, for the provider's
    /// first window, the cadence that window turns out to have.
    private static func nameableCadence(_ window: WindowRef?, snapshot: ProviderWindowSnapshot?) -> WindowCadence? {
        switch window {
        case .cadence(let cadence): return cadence
        case nil:
            guard let cadence = snapshot?.cadence, WindowRef.nameableCadences.contains(cadence) else { return nil }
            return cadence
        case .id: return nil
        }
    }

    /// A window named by id: a model's or a pool's by that model or pool
    /// (its title when the provider gives one) and its length, an
    /// account-wide one by its length.
    private static func windowName(_ window: WindowRef?, snapshot: ProviderWindowSnapshot?) -> String {
        guard case .id(let id) = window else {
            // The provider's first window, not reported yet.
            return MenuBarSegmentKind.providerUsage.localizedLabel
        }
        let parsed = ProviderWindow(id: id, title: snapshot?.title, usedPercent: 0, resetsAt: nil, duration: 0)
        let length = snapshot.map { MenuBarRenderer.durationShortLabel($0.windowDuration) } ?? ""
        guard !parsed.isAccountWide else {
            return length.isEmpty ? NSLocalizedString("window.unknown", comment: "") : length
        }
        let name = snapshot?.title ?? parsed.modelID ?? parsed.additionalName ?? id
        return length.isEmpty ? name : "\(name) (\(length))"
    }

    private static func isScoped(_ id: String) -> Bool {
        id.hasPrefix(ProviderWindow.modelPrefix) || id.hasPrefix(ProviderWindow.additionalPrefix)
    }
}
