import SwiftUI

/// Why a metric sitting in a layout would draw nothing right now.
///
/// Both editors used to answer that with a single line, "not active on this
/// account", whatever the reason was. That sentence is right for exactly one
/// case and actively misleading for the most common one: a ChatGPT plan with
/// no 5h window (Pro Lite returns a weekly primary window and a null
/// secondary) is a connected, working account, and reading "not active on
/// this account" next to its Session segment says the opposite. Reported on
/// #267 by the contributor testing the live OpenAI path.
///
/// The cases are ordered from the most actionable to the least: a switch the
/// user can flip, then a scope they chose, then a fact about their plan, then
/// simply not having fetched anything yet.
@MainActor
enum EditorUnavailability {
    /// The provider's tracking switch is off in Settings.
    case providerOff(MetricProvider)
    /// The layout being edited belongs to a mode that does not show this
    /// provider, so the metric is dropped whatever the account holds.
    case outOfScope(mode: String)
    /// Fetched and connected, and the plan simply has no such window or pool.
    case notOnPlan(MetricProvider)
    /// Nothing fetched yet, so nothing can be said about the plan.
    case noDataYet
    /// Pinned to a Claude account that is paused (or gone): drawn again
    /// once it is tracked. Carries the account's name when it is known.
    case accountPaused(String?)
    /// A session metric of an account whose plan has no 5-hour window
    /// (Claude Ultra) that draws nothing, not even the week in its place.
    /// Carries the plan's name ("Ultra"), or the provider's when unknown.
    case noSessionWindow(String)

    var label: String {
        switch self {
        case .providerOff(let provider):
            return String(format: String(localized: "editor.unavailable.providerOff"), provider.displayName)
        case .outOfScope(let mode):
            return String(format: String(localized: "editor.unavailable.scope"), mode)
        case .notOnPlan(let provider):
            return String(format: String(localized: "editor.unavailable.plan"), provider.displayName)
        case .noDataYet:
            return String(localized: "editor.unavailable.noData")
        case .accountPaused(let name):
            guard let name else { return String(localized: "editor.unavailable.accountGone") }
            return String(format: String(localized: "editor.unavailable.accountPaused"), name)
        case .noSessionWindow(let plan):
            return String(format: String(localized: "editor.unavailable.noSessionWindow"), plan)
        }
    }

    /// The name a session caption gives the plan: "Ultra" once the profile
    /// says so, the provider's name before that.
    static func planName(of usage: UsageStore) -> String {
        usage.planType == .ultra ? "Ultra" : MetricProvider.claude.displayName
    }

    /// The neutral caption of a row that draws, but not as stored, on an
    /// account without the 5-hour window: a session slot showing the week,
    /// or a weekly element whose figure a wider session slot now shows.
    static func sessionNote(_ outcome: SessionWindowFallback.Outcome?, usage: UsageStore) -> String? {
        switch outcome {
        case .renderedAsWeekly:
            return String(format: String(localized: "editor.session.showsWeekly"), planName(of: usage))
        case .shownBySessionSlot:
            return String(format: String(localized: "editor.session.shownBySlot"), planName(of: usage))
        default:
            return nil
        }
    }
}

// MARK: - Resolution

extension EditorUnavailability {
    /// The Claude store a row of a layout reads: the account its element or
    /// segment resolves to in the mode being edited (`AccountID.effective`),
    /// or `fallback` (the scope's own store) for anything that is not a
    /// Claude kind. Nil for a Claude kind whose account is not running.
    static func store(
        declared: AccountID?,
        provider: MetricProvider?,
        settings: SettingsStore,
        accounts: AccountsStore,
        fallback: UsageStore
    ) -> UsageStore? {
        guard provider == .claude else { return fallback }
        guard let account = settings.effectiveAccount(for: declared) else { return nil }
        return accounts.usageStore(for: account) ?? fallback
    }

    /// Why a segment of the layout being edited would draw nothing, its
    /// account taken into account: a segment pinned to a paused account says
    /// so before anything else about it. A segment of a provider other than
    /// Claude asks that provider's store, whichever provider it is.
    static func reason(
        for segment: MenuBarSegment,
        settings: SettingsStore,
        accounts: AccountsStore,
        usage: UsageStore,
        providers: ProvidersStore
    ) -> EditorUnavailability? {
        guard let store = store(
            declared: segment.account, provider: segment.provider,
            settings: settings, accounts: accounts, fallback: usage
        ) else {
            return pausedReason(provider: segment.provider, declared: segment.account, settings: settings)
        }
        guard !MenuBarSegmentAvailability.isAvailable(
            segment, settings: settings, usage: store, providers: providers
        ) else { return nil }
        return reason(
            provider: segment.provider,
            isPlanFact: isPlanFact(segment.kind),
            isSessionKind: SessionWindowFallback.role(of: segment.kind).isSession,
            settings: settings, usage: store,
            hasFetched: hasFetched(segment.provider, usage: store, providers: providers)
        )
    }

    /// Same contract for an element of the popover being edited.
    static func reason(
        for element: PopoverElement,
        settings: SettingsStore,
        accounts: AccountsStore,
        usage: UsageStore,
        codex: CodexUsageStore
    ) -> EditorUnavailability? {
        guard let store = store(
            declared: element.account, provider: element.kind.provider,
            settings: settings, accounts: accounts, fallback: usage
        ) else {
            return pausedReason(provider: element.kind.provider, declared: element.account, settings: settings)
        }
        return reason(for: element.kind, settings: settings, usage: store, codex: codex)
    }

    /// A Claude row whose account is not running: Claude itself switched
    /// off or out of scope first, since that is the switch to flip; then the
    /// paused account.
    private static func pausedReason(
        provider: MetricProvider?,
        declared: AccountID?,
        settings: SettingsStore
    ) -> EditorUnavailability {
        if let provider {
            guard settings.activeProviders.contains(provider) else { return .providerOff(provider) }
            guard settings.activeProviderMode.shows(provider) else {
                return .outOfScope(mode: settings.activeProviderMode.localizedLabel)
            }
        }
        return .accountPaused(declared.flatMap { settings.claudeAccount($0)?.name })
    }

    /// Same contract for the popover, asking `PopoverMetricResolver`.
    static func reason(
        for kind: PopoverElementKind,
        settings: SettingsStore,
        usage: UsageStore,
        codex: CodexUsageStore
    ) -> EditorUnavailability? {
        guard !PopoverMetricResolver.isVisible(
            kind, usage: usage, codex: codex, settings: settings
        ) else { return nil }
        // Pinned chrome since 5.13, never drawn from the composition. A copy
        // left in a layout by an older build is not a gap the user has to fix,
        // so it gets no warning.
        if kind == .providerSwitch { return nil }
        return reason(
            provider: kind.provider,
            isPlanFact: isPlanFact(kind),
            isSessionKind: SessionWindowFallback.role(of: kind).isSession,
            settings: settings, usage: usage, codex: codex
        )
    }

    private static func reason(
        provider: MetricProvider?,
        isPlanFact: Bool,
        isSessionKind: Bool = false,
        settings: SettingsStore,
        usage: UsageStore,
        codex: CodexUsageStore
    ) -> EditorUnavailability {
        reason(
            provider: provider, isPlanFact: isPlanFact, isSessionKind: isSessionKind,
            settings: settings, usage: usage,
            hasFetched: hasFetched(provider, usage: usage, codex: codex)
        )
    }

    /// The explanation itself, once availability said no. `hasFetched` is
    /// whether the row's provider has had an answer at all.
    private static func reason(
        provider: MetricProvider?,
        isPlanFact: Bool,
        isSessionKind: Bool,
        settings: SettingsStore,
        usage: UsageStore,
        hasFetched: Bool
    ) -> EditorUnavailability {
        if let provider {
            guard settings.activeProviders.contains(provider) else {
                return .providerOff(provider)
            }
            guard settings.activeProviderMode.shows(provider) else {
                return .outOfScope(mode: settings.activeProviderMode.localizedLabel)
            }
        }
        // A session metric on a plan without the window says so, naming the
        // plan: the fact is known from the plan before any payload lands.
        if isSessionKind, !usage.hasSessionWindow {
            return .noSessionWindow(planName(of: usage))
        }
        // "Your plan does not have this" is only sayable once a payload has
        // landed. Before that the honest answer is that we do not know yet,
        // which is also what a Claude-only machine sees for every Codex
        // segment while the first refresh is in flight.
        guard hasFetched else { return .noDataYet }
        guard isPlanFact, let provider else { return .noDataYet }
        return .notOnPlan(provider)
    }

    private static func hasFetched(
        _ provider: MetricProvider?,
        usage: UsageStore,
        codex: CodexUsageStore
    ) -> Bool {
        switch provider {
        case .claude: return usage.lastUpdate != nil
        case .codex: return codex.lastUpdate != nil
        case nil: return usage.lastUpdate != nil || codex.lastUpdate != nil
        // No store fetches for another provider yet: nothing has landed.
        default: return false
        }
    }

    /// Whether a menu bar row's provider has answered at all: Claude's
    /// account, the provider's own store, or anyone for a neutral row.
    private static func hasFetched(
        _ provider: MetricProvider?,
        usage: UsageStore,
        providers: ProvidersStore
    ) -> Bool {
        switch provider {
        case .claude: return usage.lastUpdate != nil
        case nil: return usage.lastUpdate != nil || providers.orderedStores.contains { $0.lastUpdate != nil }
        case let provider?: return providers.store(for: provider)?.lastUpdate != nil
        }
    }

    /// Kinds whose absence is a property of the plan rather than of the
    /// fetch: a window the subscription does not include, a pool it does not
    /// grant. Everything else that reports unavailable is missing data. Any
    /// provider window counts: once its provider has answered, a window it
    /// does not report is one the plan does not have.
    private static func isPlanFact(_ kind: MenuBarSegmentKind) -> Bool {
        switch kind {
        case .sonnet, .fable, .fablePacing, .extraCredits,
             .codexSession, .codexSessionPacing,
             .codexWeekly, .codexWeeklyPacing,
             .providerUsage, .providerPacing:
            return true
        default:
            return false
        }
    }

    private static func isPlanFact(_ kind: PopoverElementKind) -> Bool {
        switch kind {
        case .sonnet, .fable, .fablePacing, .extraCredits,
             .codexSession, .codexSessionPacing,
             .codexWeekly, .codexWeeklyPacing:
            return true
        default:
            return false
        }
    }
}
