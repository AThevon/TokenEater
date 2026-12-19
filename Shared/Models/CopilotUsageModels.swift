import Foundation

/// The answer of `GET https://api.github.com/copilot_internal/user`, the
/// endpoint GitHub's own Copilot clients read their quotas from. It is not
/// documented, so everything is optional and decoded tolerantly: a renamed
/// key empties a gauge rather than failing the whole call, and the contract
/// canary (`Tools/contract-check`) reports the change.
///
/// What is deliberately not decoded: `login` and every other field that names
/// the account. TokenEater has no use for who is signed in, so the name never
/// reaches memory, a cache file or a diagnostic.
struct CopilotUsageResponse: Decodable, Equatable, Sendable {
    /// `free`, `individual`, `individual_pro`, `business`, `enterprise`, ...
    let copilotPlan: String?
    /// `subscription_ended` once a paid plan lapsed.
    let accessTypeSku: String?
    /// Calendar date of the monthly reset (`2026-01-01`).
    let quotaResetDate: String?
    /// The same reset as an instant, preferred when present.
    let quotaResetDateUTC: String?
    /// True on plans billed in AI credits (Pro and up since June 2026): the
    /// premium snapshot then counts credits, not requests.
    let tokenBasedBilling: Bool?
    let quotaSnapshots: QuotaSnapshots?
    /// The Free plan's older shape: monthly allowances per feature...
    let monthlyQuotas: QuotaCounts?
    /// ...and what is left of them.
    let limitedUserQuotas: QuotaCounts?
    let limitedUserResetDate: String?

    enum CodingKeys: String, CodingKey {
        case copilotPlan = "copilot_plan"
        case accessTypeSku = "access_type_sku"
        case quotaResetDate = "quota_reset_date"
        case quotaResetDateUTC = "quota_reset_date_utc"
        case tokenBasedBilling = "token_based_billing"
        case quotaSnapshots = "quota_snapshots"
        case monthlyQuotas = "monthly_quotas"
        case limitedUserQuotas = "limited_user_quotas"
        case limitedUserResetDate = "limited_user_reset_date"
    }

    init(
        copilotPlan: String? = nil,
        accessTypeSku: String? = nil,
        quotaResetDate: String? = nil,
        quotaResetDateUTC: String? = nil,
        tokenBasedBilling: Bool? = nil,
        quotaSnapshots: QuotaSnapshots? = nil,
        monthlyQuotas: QuotaCounts? = nil,
        limitedUserQuotas: QuotaCounts? = nil,
        limitedUserResetDate: String? = nil
    ) {
        self.copilotPlan = copilotPlan
        self.accessTypeSku = accessTypeSku
        self.quotaResetDate = quotaResetDate
        self.quotaResetDateUTC = quotaResetDateUTC
        self.tokenBasedBilling = tokenBasedBilling
        self.quotaSnapshots = quotaSnapshots
        self.monthlyQuotas = monthlyQuotas
        self.limitedUserQuotas = limitedUserQuotas
        self.limitedUserResetDate = limitedUserResetDate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        copilotPlan = try? container.decodeIfPresent(String.self, forKey: .copilotPlan)
        accessTypeSku = try? container.decodeIfPresent(String.self, forKey: .accessTypeSku)
        quotaResetDate = try? container.decodeIfPresent(String.self, forKey: .quotaResetDate)
        quotaResetDateUTC = try? container.decodeIfPresent(String.self, forKey: .quotaResetDateUTC)
        tokenBasedBilling = try? container.decodeIfPresent(Bool.self, forKey: .tokenBasedBilling)
        quotaSnapshots = try? container.decodeIfPresent(QuotaSnapshots.self, forKey: .quotaSnapshots)
        monthlyQuotas = try? container.decodeIfPresent(QuotaCounts.self, forKey: .monthlyQuotas)
        limitedUserQuotas = try? container.decodeIfPresent(QuotaCounts.self, forKey: .limitedUserQuotas)
        limitedUserResetDate = try? container.decodeIfPresent(String.self, forKey: .limitedUserResetDate)
    }

    /// The three quotas TokenEater shows. Read by name: a key GitHub adds
    /// later is ignored by the app and reported by the canary.
    struct QuotaSnapshots: Decodable, Equatable, Sendable {
        let premiumInteractions: QuotaSnapshot?
        let chat: QuotaSnapshot?
        let completions: QuotaSnapshot?

        enum CodingKeys: String, CodingKey {
            case premiumInteractions = "premium_interactions"
            case chat
            case completions
        }

        init(premiumInteractions: QuotaSnapshot? = nil, chat: QuotaSnapshot? = nil, completions: QuotaSnapshot? = nil) {
            self.premiumInteractions = premiumInteractions
            self.chat = chat
            self.completions = completions
        }

        /// One malformed snapshot drops alone.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            premiumInteractions = try? container.decodeIfPresent(QuotaSnapshot.self, forKey: .premiumInteractions)
            chat = try? container.decodeIfPresent(QuotaSnapshot.self, forKey: .chat)
            completions = try? container.decodeIfPresent(QuotaSnapshot.self, forKey: .completions)
        }
    }

    /// One quota. Numbers arrive as integers, decimals or strings depending
    /// on the plan, so every one goes through `LenientNumber`.
    struct QuotaSnapshot: Decodable, Equatable, Sendable {
        let entitlement: Double?
        let remaining: Double?
        let percentRemaining: Double?
        let unlimited: Bool
        let overageCount: Double?
        let overagePermitted: Bool?
        let creditsUsed: Double?
        /// The snapshot's own reset, when it differs from the account's.
        let quotaResetAt: String?

        enum CodingKeys: String, CodingKey {
            case entitlement
            case remaining
            case percentRemaining = "percent_remaining"
            case unlimited
            case overageCount = "overage_count"
            case overagePermitted = "overage_permitted"
            case creditsUsed = "credits_used"
            case quotaResetAt = "quota_reset_at"
        }

        init(
            entitlement: Double? = nil,
            remaining: Double? = nil,
            percentRemaining: Double? = nil,
            unlimited: Bool = false,
            overageCount: Double? = nil,
            overagePermitted: Bool? = nil,
            creditsUsed: Double? = nil,
            quotaResetAt: String? = nil
        ) {
            self.entitlement = entitlement
            self.remaining = remaining
            self.percentRemaining = percentRemaining
            self.unlimited = unlimited
            self.overageCount = overageCount
            self.overagePermitted = overagePermitted
            self.creditsUsed = creditsUsed
            self.quotaResetAt = quotaResetAt
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            entitlement = LenientNumber.decode(container, .entitlement)
            remaining = LenientNumber.decode(container, .remaining)
            percentRemaining = LenientNumber.decode(container, .percentRemaining)
            unlimited = (try? container.decodeIfPresent(Bool.self, forKey: .unlimited)) ?? false
            overageCount = LenientNumber.decode(container, .overageCount)
            overagePermitted = try? container.decodeIfPresent(Bool.self, forKey: .overagePermitted)
            creditsUsed = LenientNumber.decode(container, .creditsUsed)
            quotaResetAt = try? container.decodeIfPresent(String.self, forKey: .quotaResetAt)
        }

        /// The share left, from `percent_remaining`, else from the two
        /// counts. Nil when neither says, so no gauge is invented.
        var remainingPercent: Double? {
            if let percentRemaining { return percentRemaining }
            guard let entitlement, entitlement > 0, let remaining else { return nil }
            return remaining / entitlement * 100
        }

        /// A zero allowance with nothing left and no percentage: the shape
        /// GitHub sends for a quota the plan does not meter. Not a gauge.
        var isPlaceholder: Bool {
            guard !unlimited else { return false }
            return (entitlement ?? 0) == 0 && (remaining ?? 0) == 0
                && (percentRemaining == nil || percentRemaining == 100)
        }
    }

    /// `monthly_quotas` / `limited_user_quotas`: counts per feature.
    struct QuotaCounts: Decodable, Equatable, Sendable {
        let chat: Double?
        let completions: Double?

        enum CodingKeys: String, CodingKey {
            case chat
            case completions
        }

        init(chat: Double? = nil, completions: Double? = nil) {
            self.chat = chat
            self.completions = completions
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            chat = LenientNumber.decode(container, .chat)
            completions = LenientNumber.decode(container, .completions)
        }
    }
}

/// A number the API may send as an integer, a decimal or a string.
enum LenientNumber {
    static func decode<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Double? {
        if let value = try? container.decodeIfPresent(Double.self, forKey: key) { return value }
        if let value = try? container.decodeIfPresent(String.self, forKey: key) {
            return Double(value.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }
}

// MARK: - Payload

extension CopilotUsageResponse {
    /// The window ids, stable across polls so a layout or an alert can point
    /// at one. The premium quota is the one every paid plan meters.
    enum WindowID {
        static let premium = "premium"
        static let chat = "chat"
        static let completions = "completions"
    }

    /// The plan as the badge shows it ("Pro", "Pro+", "Business"). An
    /// unknown plan keeps its own name, underscores made spaces.
    static func planName(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "free", "free_limited_copilot": return "Free"
        case "individual": return "Pro"
        case "individual_pro": return "Pro+"
        case "business": return "Business"
        case "enterprise": return "Enterprise"
        default: return ProviderConnectionSummary.planLabel(raw.replacingOccurrences(of: "_", with: " "))
        }
    }

    var subscriptionEnded: Bool { accessTypeSku?.lowercased() == "subscription_ended" }

    /// The monthly reset: the instant when GitHub gives one, else midnight
    /// UTC of the reset date.
    var monthlyReset: Date? {
        Self.date(quotaResetDateUTC) ?? Self.date(quotaResetDate)
    }

    /// Every number of the answer in the shape all screens read.
    func payload(now: Date = Date()) -> ProviderPayload {
        let plan = Self.planName(copilotPlan)
        if subscriptionEnded {
            return ProviderPayload(
                windows: [],
                planLabel: plan,
                limitReached: true,
                footerFacts: [FooterFact(
                    id: "subscription",
                    symbol: "xmark.circle",
                    value: CopilotText.localized("copilot.fact.subscriptionEnded", "Subscription ended"),
                    tone: .attention
                )]
            )
        }

        let monthlyReset = self.monthlyReset
        // The Free plan's chat and completions reset on a date of their own.
        let limitedReset = Self.date(limitedUserResetDate) ?? monthlyReset
        let premium = quotaSnapshots?.premiumInteractions
        let credits = tokenBasedBilling == true

        var windows: [ProviderWindow] = []
        if let window = Self.window(
            id: WindowID.premium,
            title: credits
                ? CopilotText.localized("copilot.window.credits", "AI credits")
                : CopilotText.localized("copilot.window.premium", "Premium requests"),
            snapshot: premium,
            reset: monthlyReset
        ) {
            windows.append(window)
        }
        let chat = Self.window(
            id: WindowID.chat,
            title: CopilotText.localized("copilot.window.chat", "Chat"),
            snapshot: quotaSnapshots?.chat,
            reset: limitedReset
        ) ?? Self.window(
            id: WindowID.chat,
            title: CopilotText.localized("copilot.window.chat", "Chat"),
            allowance: monthlyQuotas?.chat,
            left: limitedUserQuotas?.chat,
            reset: limitedReset
        )
        if let chat { windows.append(chat) }
        let completions = Self.window(
            id: WindowID.completions,
            title: CopilotText.localized("copilot.window.completions", "Code completions"),
            snapshot: quotaSnapshots?.completions,
            reset: limitedReset
        ) ?? Self.window(
            id: WindowID.completions,
            title: CopilotText.localized("copilot.window.completions", "Code completions"),
            allowance: monthlyQuotas?.completions,
            left: limitedUserQuotas?.completions,
            reset: limitedReset
        )
        if let completions { windows.append(completions) }

        var facts: [FooterFact] = []
        if let premium, !premium.unlimited, !premium.isPlaceholder,
           let entitlement = premium.entitlement, entitlement > 0 {
            let used = premium.creditsUsed.flatMap { credits ? $0 : nil }
                ?? max(0, entitlement - (premium.remaining ?? entitlement))
            facts.append(FooterFact(
                id: "used",
                symbol: credits ? "sparkles" : "number",
                label: credits
                    ? CopilotText.localized("copilot.fact.credits", "Credits")
                    : CopilotText.localized("copilot.fact.requests", "Requests"),
                value: "\(Self.count(min(used, entitlement))) / \(Self.count(entitlement))"
            ))
        }
        if let overage = premium?.overageCount, overage > 0 {
            facts.append(FooterFact(
                id: "overage",
                symbol: "plus.circle",
                label: CopilotText.localized("copilot.fact.overage", "Over the allowance"),
                value: Self.count(overage),
                tone: .attention
            ))
        }

        // Blocked only when GitHub says no more premium use is allowed: the
        // allowance is spent and paying for overage is off.
        let premiumSpent = premium.flatMap { snapshot -> Bool? in
            guard !snapshot.unlimited, !snapshot.isPlaceholder, let left = snapshot.remainingPercent else { return nil }
            return left <= 0
        } ?? false
        let limitReached = premiumSpent && premium?.overagePermitted != true

        return ProviderPayload(windows: windows, planLabel: plan, limitReached: limitReached, footerFacts: facts)
    }

    // MARK: Pieces

    /// A gauge from a snapshot. Nil for an unlimited quota, a placeholder,
    /// or one that gives no share at all.
    static func window(id: String, title: String, snapshot: QuotaSnapshot?, reset: Date?) -> ProviderWindow? {
        guard let snapshot, !snapshot.unlimited, !snapshot.isPlaceholder,
              let left = snapshot.remainingPercent else { return nil }
        let resetsAt = date(snapshot.quotaResetAt) ?? reset
        return ProviderWindow(
            id: id,
            title: title,
            usedPercent: min(100, max(0, 100 - left)),
            resetsAt: resetsAt,
            duration: monthDuration(endingAt: resetsAt)
        )
    }

    /// A gauge from the Free plan's two counts.
    static func window(id: String, title: String, allowance: Double?, left: Double?, reset: Date?) -> ProviderWindow? {
        guard let allowance, allowance > 0, let left else { return nil }
        let remaining = min(allowance, max(0, left))
        return ProviderWindow(
            id: id,
            title: title,
            usedPercent: (allowance - remaining) / allowance * 100,
            resetsAt: reset,
            duration: monthDuration(endingAt: reset)
        )
    }

    /// The length of the billing month that ends at `reset`: from the same
    /// day a month earlier, so February is shorter than March. Thirty days
    /// when no reset is known, which still reads as a month.
    static func monthDuration(endingAt reset: Date?) -> TimeInterval {
        guard let reset else { return 30 * 86_400 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard let start = calendar.date(byAdding: .month, value: -1, to: reset) else { return 30 * 86_400 }
        return reset.timeIntervalSince(start)
    }

    /// An ISO 8601 instant (with or without fractional seconds) or a plain
    /// `YYYY-MM-DD`, read as midnight UTC.
    static func date(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: raw) { return date }
        let day = ISO8601DateFormatter()
        day.formatOptions = [.withFullDate]
        day.timeZone = TimeZone(identifier: "UTC")
        return day.date(from: raw)
    }

    /// A count with grouping, decimals only when there are some.
    static func count(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = value.rounded() == value ? 0 : 1
        return formatter.string(from: NSNumber(value: value)) ?? String(Int(value))
    }
}

/// Copilot's strings, with the English text as the fallback where no catalog
/// is loaded (the unit tests run without one).
enum CopilotText {
    static func localized(_ key: String, _ fallback: String) -> String {
        Bundle.main.localizedString(forKey: key, value: fallback, table: nil)
    }
}
