import Foundation

/// Single source of truth mapping an element to its live values.
///
/// Before the composable popover, every layout call site hardcoded its own
/// `(pct, resetDate, windowDuration)` tuple; centralising the mapping
/// guarantees every cell feeds `GaugeColorResolver` the same inputs, so Smart
/// Color / threshold coloring can never silently diverge between styles.
///
/// Two paths, as everywhere: Claude's elements read the named buckets of a
/// `UsageStore`; every other provider's elements (Codex's four frozen kinds
/// and the generic `providerUsage` / `providerPacing`) resolve their
/// `metricRef` against the provider's store in `ProvidersStore`. There is no
/// `case` per provider on that second path, so a provider added later draws
/// exactly as Codex does.
@MainActor
enum PopoverMetricResolver {
    struct UsageSnapshot {
        let label: String
        let pct: Int
        let resetDate: Date?
        /// Formatted countdown ("2h 15m"). Empty when the metric has no
        /// reset window (Extra Credits), no data yet, or only old numbers.
        var resetText: String
        /// 0 = no rolling window -> threshold coloring (Extra Credits).
        let windowDuration: TimeInterval
        /// Whose number this is. The cell draws the provider's mark in front
        /// of the label instead of spelling the name into it, so a Codex cell
        /// reads "❀ 5h" next to Claude's "✳ 5h" rather than "Codex weekly"
        /// next to "Weekly". Nil for anything that belongs to no provider.
        var provider: MetricProvider? = nil
        /// Set when the metric has no scale to measure against: Extra Credits
        /// with no monthly limit, whose percentage is always 0. Cells show
        /// this amount instead of the percentage and draw an open dotted
        /// track rather than a 0 % fill that would read as "nothing spent".
        /// Nil for everything else, which renders as before.
        var unscaledValue: String? = nil
        /// Whether `unscaledValue` is above zero. It picks the cell colour:
        /// neutral at zero, the theme's warning gauge colour once spent
        /// (`PopoverColors.unscaled`).
        var unscaledHasSpend: Bool = false
        /// Says in words why `unscaledValue` replaced the percentage, for the
        /// cells with room for a caption and as a tooltip on the others.
        var unscaledNote: String? = nil

        /// The value a cell prints: the unscaled amount when there is one,
        /// the percentage otherwise.
        var valueText: String { unscaledValue ?? "\(pct)%" }
    }

    // MARK: - Providers other than Claude

    /// The reference an element of a provider other than Claude reads. Nil
    /// for Claude's elements, Extra Credits and chrome.
    static func providerRef(of element: PopoverElement) -> MetricRef? {
        guard let ref = element.metricRef, ref.provider != .claude else { return nil }
        return ref
    }

    /// The store an element of a provider other than Claude reads, which the
    /// cell observes. Nil for Claude's elements and chrome, and for a
    /// provider with no store (an element kept for a provider registered
    /// later).
    static func providerStore(for element: PopoverElement, providers: ProvidersStore) -> ProviderUsageStore? {
        guard let id = element.provider, id != .claude else { return nil }
        return providers.store(for: id)
    }

    /// Provider windows arrive as a list rather than named buckets, so an
    /// element resolves by looking its window up instead of reading a fixed
    /// property. A plan without that window simply has no entry, which is
    /// what `isAvailable` reads to recompact the row.
    private static func liveWindow(_ ref: MetricRef, in store: ProviderUsageStore) -> ProviderWindowSnapshot? {
        store.isEnabled ? store.snapshot(for: ref.window) : nil
    }

    private static func providerSnapshot(_ ref: MetricRef, store: ProviderUsageStore) -> UsageSnapshot? {
        guard ref.measure == .usage else { return nil }
        var snapshot: UsageSnapshot
        if let window = liveWindow(ref, in: store) {
            snapshot = UsageSnapshot(
                // The window's own short name ("5h", "Weekly", "30d"), or the
                // model's or pool's name for a scoped window: the mark in
                // front of it says which provider.
                label: cellLabel(of: window),
                pct: window.pct,
                resetDate: window.resetDate,
                resetText: window.relativeReset,
                windowDuration: window.windowDuration,
                provider: ref.provider
            )
        } else {
            // Failed before it ever answered: the cell stays, as "--".
            guard store.isEnabled, store.hasNoNumbers else { return nil }
            snapshot = UsageSnapshot(
                label: placeholderLabel(for: ref.window),
                pct: 0, resetDate: nil, resetText: "",
                windowDuration: nominalDuration(of: ref.window),
                provider: ref.provider
            )
        }
        if store.hasNoNumbers {
            snapshot.unscaledValue = "--"
            snapshot.resetText = ""
        } else if store.lastNumbersDate != nil {
            snapshot.resetText = ""
        }
        return snapshot
    }

    /// What a cell calls a window: a scoped window's title (the model or
    /// pool), else the window's own short name.
    static func cellLabel(of window: ProviderWindowSnapshot) -> String {
        if let title = window.title?.trimmingCharacters(in: .whitespaces), !title.isEmpty { return title }
        return window.label
    }

    /// The label of a cell drawn before any answer, named after the window
    /// it waits for. Codex's session and weekly keep the words they always
    /// had.
    private static func placeholderLabel(for ref: WindowRef?) -> String {
        switch ref {
        case .cadence(.session): return String(localized: "metric.session")
        case .cadence(.weekly): return String(localized: "metric.weekly")
        case .cadence(let cadence): return cadence.label(for: nominalDuration(of: ref))
        case .id, nil: return PopoverWindowNames.name(for: ref, snapshot: nil).short
        }
    }

    /// How long a window of that cadence usually lasts, so a "--" cell is
    /// coloured like the real one would be. Zero when the reference does not
    /// say (threshold colouring, as for any unknown window).
    private static func nominalDuration(of ref: WindowRef?) -> TimeInterval {
        guard case .cadence(let cadence) = ref else { return 0 }
        switch cadence {
        case .session: return 5 * 3600
        case .daily: return 86_400
        case .weekly: return 7 * 86_400
        case .monthly: return 30 * 86_400
        case .other: return 0
        }
    }

    // MARK: - Snapshots

    static func usageSnapshot(for element: PopoverElement, usage: UsageStore, providers: ProvidersStore) -> UsageSnapshot? {
        if let ref = providerRef(of: element) {
            guard let store = providers.store(for: ref.provider) else { return nil }
            return providerSnapshot(ref, store: store)
        }
        guard var snapshot = claudeSnapshot(for: element.kind, usage: usage) else { return nil }
        guard snapshot.provider == .claude else { return snapshot }
        if usage.hasNoNumbers {
            // A login that failed with nothing to show: "--" on an open
            // track, never a 0% that would pass for a fresh reading.
            snapshot.unscaledValue = "--"
            snapshot.unscaledHasSpend = false
            snapshot.unscaledNote = nil
            snapshot.resetText = ""
        } else if usage.lastNumbersDate != nil {
            // Old numbers of a login that no longer answers: the cell is
            // greyed and its section dated, and a countdown that may have
            // passed long ago ("now") would contradict both.
            snapshot.resetText = ""
        }
        return snapshot
    }

    private static func claudeSnapshot(for kind: PopoverElementKind, usage: UsageStore) -> UsageSnapshot? {
        switch kind {
        case .session:
            // A plan without the window draws nothing rather than a 0% that
            // would pass for an idle session. The grid hands such a slot
            // over to the week before it gets here (`SessionWindowFallback`).
            guard usage.hasSessionWindow else { return nil }
            return UsageSnapshot(
                label: String(localized: "metric.session"),
                pct: usage.fiveHourPct,
                resetDate: usage.lastUsage?.fiveHour?.resetsAtDate,
                resetText: usage.fiveHourReset,
                windowDuration: 5 * 3600,
                provider: .claude
            )
        case .weekly:
            return UsageSnapshot(
                label: String(localized: "metric.weekly"),
                pct: usage.sevenDayPct,
                resetDate: usage.lastUsage?.sevenDay?.resetsAtDate,
                resetText: usage.sevenDayReset,
                windowDuration: 7 * 86_400,
                provider: .claude
            )
        case .sonnet:
            return weeklySnapshot(
                label: String(localized: "metric.sonnet"),
                pct: usage.sonnetPct,
                resetDate: usage.lastUsage?.sevenDaySonnet?.resetsAtDate
            )
        case .fable:
            return weeklySnapshot(
                label: String(localized: "metric.fable"),
                pct: usage.fablePct,
                resetDate: usage.lastUsage?.sevenDayFable?.resetsAtDate
            )
        case .extraCredits:
            // No reset window -> GaugeColorResolver falls back to threshold
            // coloring (windowDuration == 0), same contract as before.
            return UsageSnapshot(
                label: String(localized: "metric.extraCredits"),
                pct: usage.extraCreditsPct,
                resetDate: nil,
                resetText: "",
                windowDuration: 0,
                provider: .claude,
                unscaledValue: usage.extraCreditsUncappedSpend,
                unscaledHasSpend: usage.extraCreditsUncappedHasSpend,
                unscaledNote: usage.extraCreditsUncappedSpend == nil
                    ? nil : String(localized: "dashboard.extra.uncapped")
            )
        default:
            return nil
        }
    }

    static func pacing(for element: PopoverElement, usage: UsageStore, providers: ProvidersStore) -> PacingResult? {
        // A pace measures frozen numbers against a clock that kept running:
        // a login with only old numbers gets the idle placeholder, as the
        // dashboard drops its pacing cards.
        if let ref = providerRef(of: element) {
            guard ref.measure == .pacing, let store = providers.store(for: ref.provider),
                  store.lastNumbersDate == nil else { return nil }
            return liveWindow(ref, in: store)?.pacing
        }
        let kind = element.kind
        if kind.provider == .claude, usage.hasNoNumbers || usage.lastNumbersDate != nil { return nil }
        switch kind {
        case .sessionPacing: return usage.fiveHourPacing
        case .weeklyPacing: return usage.pacingResult
        case .fablePacing: return usage.fablePacing
        default: return nil
        }
    }

    /// Whether a pace row carries the workweek badge: every window but an
    /// intraday one is adjusted by the workweek schedule. Codex's session
    /// pace has always worn it, and keeps it.
    static func showsWorkweekBadge(for element: PopoverElement, providers: ProvidersStore) -> Bool {
        guard element.kind.isGeneric, let ref = element.metricRef else { return element.kind != .sessionPacing }
        let cadence = providers.resolve(ref)?.window.cadence ?? PopoverWindowNames.parse(ref.window).cadence
        return cadence?.isIntraday != true
    }

    // MARK: - Presence

    /// Presence gating: elements whose data doesn't exist on this account (or
    /// right now) render nothing and their row recompacts, matching the old
    /// satellite behavior.
    /// Whether a cell has any business rendering: its provider must be on and
    /// the current mode must show it. Chrome carries no provider and passes
    /// both tests, so a mode is never an empty shell.
    static func isVisible(
        _ element: PopoverElement,
        usage: UsageStore,
        providers: ProvidersStore,
        settings: SettingsStore
    ) -> Bool {
        let kind = element.kind
        if let provider = element.provider {
            guard settings.activeProviders.contains(provider) else { return false }
            guard settings.activeProviderMode.shows(provider) else { return false }
        }
        // Never as an element any more: the switcher is pinned chrome above
        // the composition. Any instance left in a layout saved by an older
        // build gates out here rather than rendering a second one.
        if kind == .providerSwitch { return false }
        // The badge draws one capsule per provider the mode shows, so it is
        // present when any of them knows its plan.
        if kind == .planBadge {
            // A popover split into sections names each plan in its section's
            // header, so the row of every plan above them would say it twice.
            if settings.activeProviderMode == .all && settings.showsAccountMarkers { return false }
            return settings.activeProviders
                .filter { settings.activeProviderMode.shows($0) }
                .contains { provider in
                    provider == .claude
                        ? usage.planType != .unknown
                        : providers.store(for: provider).flatMap(planLabel(of:)) != nil
                }
        }
        return isAvailable(element, usage: usage, providers: providers)
    }

    static func isAvailable(_ element: PopoverElement, usage: UsageStore, providers: ProvidersStore) -> Bool {
        // Same three-state model as the Claude pacing cells: a window that
        // exists but is idle keeps its placeholder, a window this plan does
        // not have disappears and the row recompacts.
        // Failed before it ever answered, which windows the plan has is not
        // known: the cells stay and read "--".
        if let ref = providerRef(of: element) {
            guard let store = providers.store(for: ref.provider) else { return false }
            return liveWindow(ref, in: store) != nil || (store.isEnabled && store.hasNoNumbers)
        }
        switch element.kind {
        case .sonnet: return usage.hasSonnet
        case .fable: return usage.hasFable
        case .extraCredits: return usage.hasExtraCredits
        // Pacing follows the 3-state model (absent / idle / active): available
        // when the underlying bucket is PRESENT, so an idle bucket (present but
        // no active window yet) still renders its "-" placeholder cell instead
        // of vanishing. `pacing(for:)` returns nil for idle -> the cell draws
        // the placeholder; a truly absent bucket returns false here and the row
        // recompacts.
        case .session: return usage.hasSessionWindow
        case .sessionPacing: return usage.hasSessionWindow && usage.lastUsage?.fiveHour != nil
        case .weeklyPacing: return usage.lastUsage?.sevenDay != nil
        case .fablePacing: return usage.hasFable
        // A generic element with no provider to read (the decoders drop
        // those; this only guards a hand-built one) draws nothing.
        case .providerUsage, .providerPacing: return false
        // `planBadge` is gated in `isVisible`, where the mode is known: the
        // badge follows the mode now, so "Claude has a plan" is the wrong
        // question to ask of it.
        default: return true
        }
    }

    // MARK: - Plan

    /// The plan a provider's badge and section header show, nil when it is
    /// not known (no capsule is drawn then). Codex names its plans through
    /// `CodexPlanType`, as it always has; any other provider shows the
    /// label its payload gives, or the plan as the login names it.
    static func planLabel(of store: ProviderUsageStore) -> String? {
        if store.descriptor.id == .codex {
            return store.planType == .unknown ? nil : store.planType.displayLabel
        }
        let label = (store.payload?.planLabel ?? store.plan)?.trimmingCharacters(in: .whitespaces)
        return label?.isEmpty == false ? label : nil
    }

    // MARK: - Editor

    /// The windows the Studio editor offers for a provider but Claude, most
    /// familiar first: the windows its descriptor seeds (so an entry exists
    /// before the first answer, and Codex's session and weekly keep their
    /// place), then any other account-wide window it reports, then its
    /// scoped ones (a model's or a pool's).
    static func offeredWindows(for descriptor: ProviderDescriptor, store: ProviderUsageStore?) -> [WindowRef] {
        var refs: [WindowRef] = []
        func add(_ ref: WindowRef) {
            if !refs.contains(ref) { refs.append(ref) }
        }
        descriptor.seeds.windows.forEach(add)
        if let store {
            var cadences: Set<WindowCadence> = []
            for window in store.windowSnapshots {
                // The first window of a cadence is named by it, as the seeds
                // and Codex's kinds name theirs; a second one by its id.
                if WindowRef.nameableCadences.contains(window.cadence), cadences.insert(window.cadence).inserted {
                    add(.cadence(window.cadence))
                } else if let ref = WindowRef.window(window.id) {
                    add(ref)
                }
            }
            for window in store.payload?.windows ?? [] where !window.isAccountWide {
                if let ref = WindowRef.window(window.id) { add(ref) }
            }
        }
        return refs
    }

    // MARK: - Claude

    private static func weeklySnapshot(label: String, pct: Int, resetDate: Date?) -> UsageSnapshot {
        UsageSnapshot(
            label: label,
            pct: pct,
            resetDate: resetDate,
            resetText: resetDate != nil ? ResetCountdownFormatter.weekly(from: resetDate).relative : "",
            windowDuration: 7 * 86_400,
            provider: .claude
        )
    }
}

// MARK: - Window names

/// What the popover and its editor call a provider's window when no fixed
/// kind names it: the model or pool it meters ("Fake Pro"), and its cadence
/// ("Monthly"). Read from the window itself when it is known, from the
/// reference otherwise, so a layout prepared before the first answer reads
/// the same once it lands.
enum PopoverWindowNames {
    struct Name: Equatable {
        /// The model's or pool's name, for a scoped window.
        let scope: String?
        let cadence: WindowCadence?

        /// The name a small cell has room for: the scope alone, or the
        /// cadence.
        var short: String {
            scope ?? cadence.map(PopoverWindowNames.cadenceName) ?? String(localized: "window.unknown")
        }

        /// The full name an editor row or menu entry shows.
        var full: String {
            guard let scope else { return short }
            guard let cadence else { return scope }
            return scope + " · " + PopoverWindowNames.cadenceName(cadence)
        }

        /// The pace of that window, as a long label ("Monthly pacing").
        func pacing(full: Bool) -> String {
            if scope == nil, let cadence { return PopoverWindowNames.cadencePacing(cadence) }
            return String(format: String(localized: "popover.window.pacing.named"), full ? self.full : short)
        }
    }

    static func name(for ref: WindowRef?, snapshot: ProviderWindowSnapshot?) -> Name {
        let parsed = parse(ref)
        let title = snapshot?.title?.trimmingCharacters(in: .whitespaces)
        return Name(
            scope: title?.isEmpty == false ? title : parsed.scope,
            cadence: snapshot?.cadence ?? parsed.cadence
        )
    }

    /// The scope and cadence a reference spells: `model:<model>/<window>`,
    /// `additional:<name>/<window>`, a cadence's own name, or a window id
    /// such as `monthly-2592000`.
    static func parse(_ ref: WindowRef?) -> Name {
        switch ref {
        case nil:
            return Name(scope: nil, cadence: nil)
        case .cadence(let cadence):
            return Name(scope: nil, cadence: cadence)
        case .id(let id):
            let probe = ProviderWindow(id: id, usedPercent: 0, resetsAt: nil, duration: 0)
            let scope = probe.modelID ?? probe.additionalName
            let windowPart: String
            if scope == nil {
                windowPart = id
            } else if let slash = id.lastIndex(of: "/") {
                windowPart = String(id[id.index(after: slash)...])
            } else {
                windowPart = ""
            }
            let cadenceWord = windowPart.split(separator: "-").first.map(String.init) ?? windowPart
            let cadence = WindowCadence(rawValue: cadenceWord).flatMap {
                WindowRef.nameableCadences.contains($0) ? $0 : nil
            }
            return Name(scope: scope, cadence: cadence)
        }
    }

    static func cadenceName(_ cadence: WindowCadence) -> String {
        switch cadence {
        case .session: return String(localized: "popover.window.session")
        case .daily: return String(localized: "popover.window.daily")
        case .weekly: return String(localized: "popover.window.weekly")
        case .monthly: return String(localized: "popover.window.monthly")
        case .other: return String(localized: "window.unknown")
        }
    }

    static func cadencePacing(_ cadence: WindowCadence) -> String {
        switch cadence {
        case .session: return String(localized: "popover.window.pacing.session")
        case .daily: return String(localized: "popover.window.pacing.daily")
        case .weekly: return String(localized: "popover.window.pacing.weekly")
        case .monthly: return String(localized: "popover.window.pacing.monthly")
        case .other: return String(format: String(localized: "popover.window.pacing.named"), String(localized: "window.unknown"))
        }
    }
}

// MARK: - Element names

/// What the editor calls an element: a fixed kind's own name ("Session (5h)",
/// "Weekly pacing"), or for a generic element the window it reads, from the
/// live window when the provider reports it ("Fake Pro · Monthly",
/// "Monthly pacing").
@MainActor
enum PopoverElementLabel {
    static func text(for element: PopoverElement, providers: ProvidersStore) -> String {
        guard element.kind.isGeneric, let ref = element.metricRef else { return element.kind.localizedLabel }
        let name = PopoverWindowNames.name(for: ref.window, snapshot: providers.resolve(ref)?.window)
        return ref.measure == .usage ? name.full : name.pacing(full: true)
    }
}

extension PopoverElement {
    /// A new element for `ref` as the editor's add menu offers it: the
    /// first style of its kind at that style's width, built through
    /// `metric(_:style:width:options:)`, so a window a frozen kind spells
    /// (Codex's session and weekly) is written as that kind, exactly as the
    /// menu always added it, and any other as a generic element. Nil for a
    /// Claude reference, whose elements are its fixed kinds.
    static func offered(_ ref: MetricRef) -> PopoverElement? {
        let kind = PopoverElementKind.fixedKind(for: ref)
            ?? (ref.measure == .usage ? .providerUsage : .providerPacing)
        guard ref.provider != .claude, let style = kind.allowedStyles.first else { return nil }
        return metric(ref, style: style, width: style.defaultWidth)
    }
}
