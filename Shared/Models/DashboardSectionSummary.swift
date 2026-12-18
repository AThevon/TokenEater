import Foundation

/// One section of the All dashboard folded into a row: the section's first
/// windows, the pace and the next reset. From three sections All shows these
/// rows instead of every section's cards, so the whole page fits on one
/// screen; a click opens a row's cards (`MonitoringColumns.usesRows`).
struct DashboardSectionSummary: Equatable {
    struct Window: Equatable {
        let pct: Int
        let resetDate: Date?
        let duration: TimeInterval
        /// The countdown as the section's own cards write it ("2h11").
        let resetText: String
    }

    /// One figure of the row: a window's name over its percentage. A cell
    /// with no window reads "--", so a row keeps its cells while the numbers
    /// are not in yet (or the plan has no such window).
    struct Cell: Equatable {
        let label: String
        let window: Window?
    }

    /// Claude's session and week; Codex's session and week; for any other
    /// provider the windows its seeds name (`ProviderSeeds`), most important
    /// first, else its first two windows.
    var cells: [Cell]
    /// The longest window's pace (the week's, for Claude and Codex), or the
    /// next one's when that window has none. Nil while the numbers are kept
    /// from before a failure: a pace measured against a clock that kept
    /// running means nothing.
    var pace: PacingResult?
    /// Set while the numbers are kept from before a failure: drawn greyed.
    var lastNumbersDate: Date?
    /// False for a login that never answered: every cell reads "--".
    var hasNumbers: Bool = true
    /// The section has something to say (an expired login, a network error):
    /// a mark on the row, the explanation once it is open.
    var hasProblem: Bool = false

    /// The countdown the row shows: the window that resets next.
    var nextReset: Window? {
        cells.compactMap(\.window).min { lhs, rhs in
            (lhs.resetDate ?? .distantFuture) < (rhs.resetDate ?? .distantFuture)
        }
    }

    @MainActor
    static func claude(_ store: UsageStore) -> DashboardSectionSummary {
        let usage = store.lastUsage
        let session = store.hasSessionWindow
            ? Window(pct: store.fiveHourPct, resetDate: usage?.fiveHour?.resetsAtDate,
                     duration: 5 * 3600, resetText: store.fiveHourReset)
            : nil
        let weekly = Window(pct: store.sevenDayPct, resetDate: usage?.sevenDay?.resetsAtDate,
                            duration: 7 * 86_400, resetText: store.sevenDayReset)
        let live = store.lastNumbersDate == nil && !store.hasNoNumbers
        return DashboardSectionSummary(
            cells: [
                Cell(label: String(localized: "dashboard.row.session"), window: session),
                Cell(label: String(localized: "metric.weekly"), window: weekly),
            ],
            pace: live ? (store.pacingResult ?? store.fiveHourPacing) : nil,
            lastNumbersDate: store.lastNumbersDate,
            hasNumbers: !store.hasNoNumbers,
            hasProblem: store.errorState != .none
        )
    }

    /// Any provider other than Claude, Codex included, read off its store.
    @MainActor
    static func provider(_ store: ProviderUsageStore) -> DashboardSectionSummary {
        provider(
            store.descriptor,
            windows: store.windowSnapshots,
            resolve: store.snapshot(for:),
            lastNumbersDate: store.lastNumbersDate,
            hasNumbers: !store.hasNoNumbers,
            hasProblem: store.errorState != .none
        )
    }

    /// The row of a provider that is not Claude. Its cells are the windows
    /// its seeds name, two at most, so the row shows what the provider's own
    /// first layouts show: Codex's session and week (a weekly-only plan
    /// keeps an empty session cell, as it always has), a monthly provider's
    /// month and model window. A provider that names none gets its first two
    /// windows.
    ///
    /// - Parameters:
    ///   - windows: the account-wide windows, sorted (`windowSnapshots`).
    ///   - resolve: the store's `snapshot(for:)`, which also finds a
    ///     model's window.
    static func provider(
        _ descriptor: ProviderDescriptor,
        windows: [ProviderWindowSnapshot],
        resolve: (WindowRef?) -> ProviderWindowSnapshot?,
        lastNumbersDate: Date?,
        hasNumbers: Bool,
        hasProblem: Bool
    ) -> DashboardSectionSummary {
        let refs: [WindowRef] = descriptor.seeds.isEmpty
            ? windows.prefix(2).map { .id($0.id) }
            : Array(descriptor.seeds.windows.prefix(2))
        let resolved = refs.map { ref in (ref: ref, snapshot: resolve(ref)) }
        let cells = resolved.map { entry in
            Cell(
                label: entry.snapshot?.dashboardRowLabel(for: descriptor.id)
                    ?? entry.ref.dashboardFallbackLabel(for: descriptor.id),
                window: entry.snapshot.map {
                    Window(pct: $0.pct, resetDate: $0.resetDate, duration: $0.windowDuration, resetText: $0.relativeReset)
                }
            )
        }
        // The provider's own windows before a model's, the longest first:
        // the week's pace before the session's, as Claude's row has it.
        let paced = resolved.compactMap(\.snapshot).sorted { lhs, rhs in
            if lhs.isAccountWide != rhs.isAccountWide { return lhs.isAccountWide }
            return lhs.windowDuration > rhs.windowDuration
        }
        let live = lastNumbersDate == nil && hasNumbers
        return DashboardSectionSummary(
            cells: cells,
            pace: live ? paced.lazy.compactMap(\.pacing).first : nil,
            lastNumbersDate: lastNumbersDate,
            hasNumbers: hasNumbers,
            hasProblem: hasProblem
        )
    }
}

// MARK: - Window names on the dashboard

/// What the dashboard calls a provider's windows: on the glance card, the
/// small cards, the pacing cards and the rows of All.
///
/// Every provider gets a word for its cadence ("Monthly", "Daily") and a
/// model's window its model's name. Codex keeps the names it shipped with,
/// where a window that is neither the session nor the week reads as its
/// length ("30d"): a word there would change a Codex screen.
extension ProviderWindowSnapshot {

    /// True for a window that meters the whole account, not one model's or
    /// one pool's (see `ProviderWindow.isAccountWide`).
    var isAccountWide: Bool {
        !id.hasPrefix(ProviderWindow.modelPrefix) && !id.hasPrefix(ProviderWindow.additionalPrefix)
    }

    /// The glance card's and the small cards' name for the window.
    func dashboardName(for provider: ProviderID) -> String {
        // A scoped window's model or pool, or an account-wide window that
        // carries a name of its own (a custom source's).
        if let title, !title.isEmpty {
            return title
        }
        if DashboardWindowWords.applies(to: provider), let word = DashboardWindowWords.word(for: cadence) {
            return word
        }
        return heroLabel
    }

    /// The name over the window's cell in a row of All: the words Claude's
    /// row has always used for the session and the week.
    func dashboardRowLabel(for provider: ProviderID) -> String {
        guard isAccountWide, title?.isEmpty != false else { return dashboardName(for: provider) }
        switch cadence {
        case .session: return String(localized: "dashboard.row.session")
        case .weekly: return String(localized: "metric.weekly")
        case .daily, .monthly, .other: return dashboardName(for: provider)
        }
    }

    /// "Session pacing", "Weekly pacing", "Monthly pacing"; a window with no
    /// word of its own says its name before "Pacing" ("12h · Pacing").
    func dashboardPacingLabel(for provider: ProviderID) -> String {
        switch cadence {
        case .session: return String(localized: "pacing.session.label")
        case .weekly: return String(localized: "pacing.weekly.label")
        case .daily where DashboardWindowWords.applies(to: provider):
            return String(localized: "dashboard.pacing.daily")
        case .monthly where DashboardWindowWords.applies(to: provider):
            return String(localized: "dashboard.pacing.monthly")
        case .daily, .monthly, .other:
            return dashboardName(for: provider) + " · " + String(localized: "pacing.label")
        }
    }
}

extension WindowRef {
    /// The cell's name while its window is not known (no numbers yet, or
    /// the plan does not have it): the cadence's word, or the model a
    /// window id names.
    func dashboardFallbackLabel(for provider: ProviderID) -> String {
        switch self {
        case .cadence(.session): return String(localized: "dashboard.row.session")
        case .cadence(.weekly): return String(localized: "metric.weekly")
        case .cadence(let cadence):
            if DashboardWindowWords.applies(to: provider), let word = DashboardWindowWords.word(for: cadence) {
                return word
            }
            return String(localized: "window.unknown")
        case .id(let id):
            let window = ProviderWindow(id: id, usedPercent: 0, resetsAt: nil, duration: 0)
            return window.modelID ?? window.additionalName ?? id
        }
    }
}

/// The cadence words only the dashboard uses so far.
enum DashboardWindowWords {
    /// Codex's daily and monthly windows keep reading as their length, as
    /// they always have; every other provider gets the word.
    static func applies(to provider: ProviderID) -> Bool {
        provider != .codex
    }

    static func word(for cadence: WindowCadence) -> String? {
        switch cadence {
        case .daily: return String(localized: "dashboard.window.daily")
        case .monthly: return String(localized: "dashboard.window.monthly")
        case .session, .weekly, .other: return nil
        }
    }
}

// MARK: - The glance card's window

/// Which window a provider's glance card shows, for any provider but Claude.
///
/// The shortest window the provider reports, unless the user pinned one from
/// the card's menu: the window that blocks you soonest, the rule Claude's
/// card follows too. A provider that meters by month alone shows its month.
enum ProviderHeroWindow {
    /// What the card's menu stores for a window in `heroWindows`. Codex keeps
    /// the values 6.x wrote, its window kinds (`session`, `weekly`, `other`);
    /// every other provider stores the window's id.
    static func optionID(_ window: ProviderWindowSnapshot, provider: ProviderID) -> String {
        provider == .codex ? CodexWindowKind(window.cadence).rawValue : window.id
    }

    /// The windows the card can show: the account-wide ones, in the store's
    /// order. A provider that reports only per-model windows shows those.
    static func candidates(
        windows: [ProviderWindowSnapshot],
        modelWindows: [ProviderWindowSnapshot]
    ) -> [ProviderWindowSnapshot] {
        windows.isEmpty ? modelWindows : windows
    }

    /// Whether the card puts the day in front of the reset time: a window of
    /// days resets on a day that is rarely today. Codex's card keeps the bare
    /// time it has always shown.
    static func namesResetDay(_ window: ProviderWindowSnapshot, provider: ProviderID) -> Bool {
        provider != .codex && window.cadence != .session
    }

    /// The pinned window while the provider still reports it, else the
    /// shortest one, or the first one listed for a provider whose order is
    /// its own (a custom source's file). Nil while there is no window at all.
    static func resolve(
        pinned: String?,
        candidates: [ProviderWindowSnapshot],
        provider: ProviderID
    ) -> ProviderWindowSnapshot? {
        if let pinned, let match = candidates.first(where: { optionID($0, provider: provider) == pinned }) {
            return match
        }
        return ordered(candidates, provider: provider).first
    }

    /// The order the dashboard shows a provider's windows in: shortest
    /// first, or as listed for a provider that keeps its own order
    /// (`ProviderWindowPolicy.keepsListedOrder`), whose store already holds
    /// them in that order.
    static func ordered(_ windows: [ProviderWindowSnapshot], provider: ProviderID) -> [ProviderWindowSnapshot] {
        if ProviderRegistry.descriptor(for: provider)?.windowPolicy.keepsListedOrder == true { return windows }
        return windows.sorted { $0.windowDuration < $1.windowDuration }
    }
}

// MARK: - A provider's store, as the dashboard reads it

extension ProviderUsageStore {
    /// The windows that meter one model (or one pool), resolved like the
    /// account-wide ones, for a provider that declares per-model limits.
    /// Empty for the others: Codex's model pools have never been drawn on
    /// the dashboard, since Codex does not declare them.
    var dashboardModelWindows: [ProviderWindowSnapshot] {
        guard descriptor.supports(.perModel), let payload else { return [] }
        return payload.windows
            .filter { !$0.isAccountWide }
            .compactMap { snapshot(for: .id($0.id)) }
    }

    /// The plan as the header's badge and the footer's tier pill write it,
    /// nil when the provider does not say. Codex's reads through its plan
    /// type, which also covers the login's claim before the first answer.
    var dashboardPlanLabel: String? {
        if descriptor.id == .codex {
            return planType == .unknown ? nil : planType.displayLabel
        }
        let label = payload?.planLabel ?? plan
        guard let label, !label.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return label
    }
}
