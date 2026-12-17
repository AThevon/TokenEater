import Foundation

/// Single source of truth mapping an element kind to its live values.
///
/// Before the composable popover, every layout call site hardcoded its own
/// `(pct, resetDate, windowDuration)` tuple; centralising the mapping
/// guarantees every cell feeds `GaugeColorResolver` the same inputs, so Smart
/// Color / threshold coloring can never silently diverge between styles.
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

    /// Codex windows arrive as a list rather than named buckets, so a kind
    /// resolves by looking one up instead of reading a fixed property. A plan
    /// without that window simply has no entry, which is what `isAvailable`
    /// reads to recompact the row.
    private static func codexWindow(_ wanted: CodexWindowKind, _ codex: CodexUsageStore) -> CodexWindowSnapshot? {
        codex.isEnabled ? codex.windows.first { $0.kind == wanted } : nil
    }

    static func usageSnapshot(for kind: PopoverElementKind, usage: UsageStore, codex: CodexUsageStore) -> UsageSnapshot? {
        guard var snapshot = rawSnapshot(for: kind, usage: usage, codex: codex) else { return nil }
        if snapshot.provider == .codex {
            if codex.hasNoNumbers {
                snapshot.unscaledValue = "--"
                snapshot.resetText = ""
            } else if codex.lastNumbersDate != nil {
                snapshot.resetText = ""
            }
            return snapshot
        }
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

    private static func rawSnapshot(for kind: PopoverElementKind, usage: UsageStore, codex: CodexUsageStore) -> UsageSnapshot? {
        switch kind {
        case .codexSession, .codexWeekly:
            let wanted: CodexWindowKind = kind == .codexSession ? .session : .weekly
            guard let window = codexWindow(wanted, codex) else {
                // Failed before it ever answered: the cell stays, as "--".
                guard codex.isEnabled, codex.hasNoNumbers else { return nil }
                return UsageSnapshot(
                    label: String(localized: wanted == .session ? "metric.session" : "metric.weekly"),
                    pct: 0, resetDate: nil, resetText: "",
                    windowDuration: wanted == .session ? 5 * 3600 : 7 * 86_400,
                    provider: .codex
                )
            }
            return UsageSnapshot(
                // The window's own short name ("5h", "Weekly"), not "Codex
                // weekly": the mark in front of it says which provider.
                label: window.label,
                pct: window.pct,
                resetDate: window.resetDate,
                resetText: window.relativeReset,
                windowDuration: window.windowDuration,
                provider: .codex
            )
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

    static func pacing(for kind: PopoverElementKind, usage: UsageStore, codex: CodexUsageStore) -> PacingResult? {
        // A pace measures frozen numbers against a clock that kept running:
        // a Claude login with no numbers or only old ones gets the idle
        // placeholder, as the dashboard drops its pacing cards.
        if kind.provider == .claude, usage.hasNoNumbers || usage.lastNumbersDate != nil { return nil }
        if kind.provider == .codex, codex.lastNumbersDate != nil { return nil }
        switch kind {
        case .codexSessionPacing: return codexWindow(.session, codex)?.pacing
        case .codexWeeklyPacing: return codexWindow(.weekly, codex)?.pacing
        case .sessionPacing: return usage.fiveHourPacing
        case .weeklyPacing: return usage.pacingResult
        case .fablePacing: return usage.fablePacing
        default: return nil
        }
    }

    /// Presence gating: elements whose data doesn't exist on this account (or
    /// right now) render nothing and their row recompacts, matching the old
    /// satellite behavior.
    /// Whether a cell has any business rendering: its provider must be on and
    /// the current mode must show it. Chrome carries no provider and passes
    /// both tests, so a mode is never an empty shell.
    static func isVisible(
        _ kind: PopoverElementKind,
        usage: UsageStore,
        codex: CodexUsageStore,
        settings: SettingsStore
    ) -> Bool {
        if let provider = kind.provider {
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
                .contains { $0 == .claude ? usage.planType != .unknown : codex.planType != .unknown }
        }
        return isAvailable(kind, usage: usage, codex: codex)
    }

    static func isAvailable(_ kind: PopoverElementKind, usage: UsageStore, codex: CodexUsageStore) -> Bool {
        switch kind {
        // Same three-state model as the Claude pacing cells: a window that
        // exists but is idle keeps its placeholder, a window this plan does
        // not have disappears and the row recompacts.
        // Failed before it ever answered, which windows the plan has is not
        // known: the cells stay and read "--".
        case .codexSession, .codexSessionPacing:
            return codexWindow(.session, codex) != nil || (codex.isEnabled && codex.hasNoNumbers)
        case .codexWeekly, .codexWeeklyPacing:
            return codexWindow(.weekly, codex) != nil || (codex.isEnabled && codex.hasNoNumbers)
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
        // A provider and window named on the element: the popover does not
        // resolve them yet, so the cell draws nothing rather than 0%.
        case .providerUsage, .providerPacing: return false
        // `planBadge` is gated in `isVisible`, where the mode is known: the
        // badge follows the mode now, so "Claude has a plan" is the wrong
        // question to ask of it.
        default: return true
        }
    }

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
