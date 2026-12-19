import Foundation

// Bridges Codex's own types to the provider-neutral ones. `CodexUsageSource`
// adapts every Codex answer through it, and Codex's store resolves its
// windows from the result; the tests prove that gives exactly the windows
// `CodexWindowResolver` gives, which the widget and the connection check
// still use directly.

// MARK: - Usage

extension ProviderPayload {

    /// The payload Codex's usage response amounts to. Footer facts are worded
    /// exactly as Codex's footer pills always worded them (the plan badge is
    /// `planLabel`, not a fact). Spend control and the reached type are left
    /// out because no screen shows them yet.
    init(codex usage: CodexUsageResponse, locale: Locale = .current) {
        var windows = Self.accountWideWindows(codex: usage.rateLimit?.windows ?? [])
        for (index, pool) in usage.additionalRateLimits.enumerated() {
            windows += Self.poolWindows(codex: pool, index: index)
        }
        let plan = CodexPlanType(rawPlan: usage.planType)
        self.init(
            windows: windows,
            planLabel: plan == .unknown ? nil : plan.displayLabel,
            limitReached: usage.isLimitReached,
            footerFacts: Self.footerFacts(codex: usage, locale: locale)
        )
    }

    /// Codex's own windows, named after their cadence. Two windows of one
    /// cadence (never seen: Codex sends a 5 h and a weekly window at most) get
    /// their length appended so the ids stay distinct.
    private static func accountWideWindows(codex windows: [CodexRateWindow]) -> [ProviderWindow] {
        let ids = windowIDs(windows)
        return zip(windows, ids).map { window, id in
            ProviderWindow(codex: window, id: id, title: nil)
        }
    }

    /// One `additional_rate_limits` entry. Codex names these pools after a
    /// model, so they are `model:` windows, keyed by the metered feature first:
    /// it is the key the backend meters by, where `limit_name` is display text
    /// and `normal_model_slug` has only ever been null. An entry with no name
    /// at all is kept under its position rather than dropped.
    private static func poolWindows(codex pool: CodexAdditionalRateLimit, index: Int) -> [ProviderWindow] {
        let windows = pool.rateLimit?.windows ?? []
        let ids = windowIDs(windows)
        let model = pool.meteredFeature ?? pool.normalModelSlug ?? pool.limitName
        return zip(windows, ids).map { window, id in
            let scoped = model.map { ProviderWindow.modelScopedID(model: $0, window: id) }
                ?? ProviderWindow.additionalID(name: String(index), window: id)
            return ProviderWindow(codex: window, id: scoped, title: pool.displayName)
        }
    }

    private static func windowIDs(_ windows: [CodexRateWindow]) -> [String] {
        let cadences = windows.map { WindowCadence.classify(seconds: $0.limitWindowSeconds) }
        return zip(windows, cadences).map { window, cadence in
            cadences.filter { $0 == cadence }.count > 1
                ? "\(cadence.rawValue)-\(window.limitWindowSeconds)"
                : cadence.rawValue
        }
    }

    /// Same facts, same order, same words and same tints as Codex's footer pills always had (`ProviderFooterPills` draws them).
    private static func footerFacts(codex usage: CodexUsageResponse, locale: Locale) -> [FooterFact] {
        var facts: [FooterFact] = []
        if let resets = usage.resetCreditsAvailable {
            facts.append(FooterFact(
                id: "resets",
                symbol: "arrow.counterclockwise",
                value: resets == 1
                    ? String(localized: "widget.codex.reset.single")
                    : String(format: String(localized: "widget.codex.resets"), max(0, resets)),
                tone: resets > 0 ? .attention : .neutral
            ))
        }
        if let credits = usage.credits {
            if credits.overageLimitReached == true {
                facts.append(FooterFact(
                    id: "credits", symbol: "exclamationmark.circle",
                    value: String(localized: "codex.credits.cap"), tone: .attention
                ))
            } else if credits.hasCredits == true {
                facts.append(FooterFact(
                    id: "credits",
                    symbol: "creditcard",
                    value: credits.unlimited == true
                        ? String(localized: "codex.credits.unlimited")
                        : String(format: String(localized: "codex.credits.balance"),
                                 credits.displayBalance(locale: locale) ?? "-")
                ))
            }
        }
        return facts
    }
}

extension ProviderWindow {
    /// Carries Codex's numbers over as they are, idle detection included, so
    /// the generic snapshot cannot round or date anything differently.
    init(codex window: CodexRateWindow, id: String, title: String?) {
        self.init(
            id: id,
            title: title,
            usedPercent: window.usedPercent,
            resetsAt: window.resetDate,
            duration: window.windowDuration,
            isIdle: window.isIdle
        )
    }
}

extension CodexWindowKind {
    /// The kind Codex gives a window of this cadence. Daily and monthly are
    /// Codex's `other`: the cadence bands only split what Codex leaves unnamed.
    init(_ cadence: WindowCadence) {
        switch cadence {
        case .session: self = .session
        case .weekly: self = .weekly
        case .daily, .monthly, .other: self = .other
        }
    }
}

// MARK: - Credentials

extension ProviderAuthState {
    /// The `kind` an API-key Codex login maps to.
    static let codexAPIKeyLogin = "apiKey"

    init(codex state: CodexAuthState) {
        switch state {
        case .notInstalled: self = .notInstalled
        case .noCredentials: self = .noCredentials
        case .apiKeyOnly: self = .untrackableLogin(kind: Self.codexAPIKeyLogin)
        case .chatgpt(let accountId, let planType, let expiresAt):
            self = .signedIn(accountID: accountId, planType: planType, expiresAt: expiresAt)
        }
    }
}

extension CodexAuthState {
    /// Lossless for every state `ProviderAuthState(codex:)` produces. Codex has
    /// one untrackable login, so any other kind reads as the API key too.
    init(_ state: ProviderAuthState) {
        switch state {
        case .notInstalled: self = .notInstalled
        case .noCredentials: self = .noCredentials
        case .untrackableLogin: self = .apiKeyOnly
        case .signedIn(let accountID, let planType, let expiresAt):
            self = .chatgpt(accountId: accountID, planType: planType, expiresAt: expiresAt)
        }
    }
}
