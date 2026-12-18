import Foundation

/// Answers of `GET /copilot_internal/user` in the shapes known for each plan,
/// built from the fields GitHub's own clients read (CodexBar's fixtures and
/// the research notes of the provider foundation). Redacted: `login` holds a
/// placeholder, to prove it is never decoded. Not live captures: the first
/// weekly run of the contract canary records the real shape.
enum CopilotFixtures {

    /// Pro on AI credits (token-based billing, since June 2026): 1,500
    /// credits a month, 315 used. Chat and completions are unlimited.
    static let proCreditsJSON = """
    {
      "login": "redacted-login",
      "access_type_sku": "plus_monthly_subscriber_quota",
      "copilot_plan": "individual",
      "chat_enabled": true,
      "token_based_billing": true,
      "quota_reset_date": "2027-01-01",
      "quota_reset_date_utc": "2027-01-01T00:00:00.000Z",
      "quota_snapshots": {
        "chat": { "entitlement": 0, "remaining": 0, "percent_remaining": 100, "unlimited": true, "overage_count": 0, "overage_permitted": false, "quota_id": "chat", "timestamp_utc": "2026-12-18T09:00:00.000Z" },
        "completions": { "entitlement": 0, "remaining": 0, "percent_remaining": 100, "unlimited": true, "overage_count": 0, "overage_permitted": false, "quota_id": "completions", "timestamp_utc": "2026-12-18T09:00:00.000Z" },
        "premium_interactions": { "entitlement": 1500, "remaining": 1185, "percent_remaining": 79, "unlimited": false, "overage_count": 0, "overage_permitted": true, "credits_used": 315, "quota_id": "premium_interactions", "timestamp_utc": "2026-12-18T09:00:00.000Z" }
      }
    }
    """

    /// Free: 50 premium requests untouched, chat and completions limited
    /// and half spent, with their own reset date.
    static let freeJSON = """
    {
      "login": "redacted-login",
      "access_type_sku": "free_limited_copilot",
      "copilot_plan": "free",
      "chat_enabled": true,
      "quota_reset_date": "2027-01-01",
      "limited_user_reset_date": "2027-01-05",
      "monthly_quotas": { "chat": 50, "completions": 2000 },
      "limited_user_quotas": { "chat": 12, "completions": 1800 },
      "quota_snapshots": {
        "chat": { "entitlement": 50, "remaining": 12, "percent_remaining": 24.0, "unlimited": false, "quota_id": "chat" },
        "completions": { "entitlement": 2000, "remaining": 1800, "percent_remaining": 90.0, "unlimited": false, "quota_id": "completions" },
        "premium_interactions": { "entitlement": 50, "remaining": 50, "percent_remaining": 100.0, "unlimited": false, "overage_count": 0, "overage_permitted": false, "quota_id": "premium_interactions" }
      }
    }
    """

    /// The Free plan's older shape: counts only, as strings, no snapshots.
    static let freeLegacyJSON = """
    {
      "login": "redacted-login",
      "copilot_plan": "free",
      "limited_user_reset_date": "2027-01-05",
      "monthly_quotas": { "chat": "50", "completions": "2000" },
      "limited_user_quotas": { "chat": "40", "completions": "500" }
    }
    """

    /// Business seat with no metered quota at all.
    static let unlimitedJSON = """
    {
      "login": "redacted-login",
      "copilot_plan": "business",
      "quota_reset_date_utc": "2027-01-01T00:00:00Z",
      "quota_snapshots": {
        "chat": { "entitlement": 0, "remaining": 0, "percent_remaining": 100, "unlimited": true },
        "completions": { "entitlement": 0, "remaining": 0, "percent_remaining": 100, "unlimited": true },
        "premium_interactions": { "entitlement": 0, "remaining": 0, "percent_remaining": 100, "unlimited": true }
      }
    }
    """

    /// Pro on requests, allowance spent and 12 requests billed over it.
    static let overageJSON = """
    {
      "login": "redacted-login",
      "copilot_plan": "individual_pro",
      "token_based_billing": false,
      "quota_reset_date_utc": "2027-01-01T00:00:00Z",
      "quota_snapshots": {
        "premium_interactions": { "entitlement": 300, "remaining": -12, "percent_remaining": 0, "unlimited": false, "overage_count": 12, "overage_permitted": true }
      }
    }
    """

    /// Same, with overage billing off: GitHub blocks premium use.
    static let blockedJSON = """
    {
      "copilot_plan": "individual",
      "quota_reset_date_utc": "2027-01-01T00:00:00Z",
      "quota_snapshots": {
        "premium_interactions": { "entitlement": 300, "remaining": 0, "percent_remaining": 0, "unlimited": false, "overage_count": 0, "overage_permitted": false }
      }
    }
    """

    /// A paid plan that lapsed.
    static let subscriptionEndedJSON = """
    {
      "login": "redacted-login",
      "access_type_sku": "subscription_ended",
      "copilot_plan": "individual",
      "quota_snapshots": {}
    }
    """

    /// Every field the wrong type: decodes to nothing rather than failing.
    static let malformedJSON = """
    {
      "copilot_plan": 5,
      "token_based_billing": "yes",
      "quota_reset_date_utc": 1798761600,
      "quota_snapshots": { "premium_interactions": "lots", "chat": [1, 2], "completions": { "percent_remaining": "n/a", "unlimited": "no" } },
      "monthly_quotas": "50"
    }
    """

    static let all: [(name: String, json: String)] = [
        ("proCredits", proCreditsJSON), ("free", freeJSON), ("freeLegacy", freeLegacyJSON),
        ("unlimited", unlimitedJSON), ("overage", overageJSON), ("blocked", blockedJSON),
        ("subscriptionEnded", subscriptionEndedJSON), ("malformed", malformedJSON),
    ]

    static func decode(_ json: String) -> CopilotUsageResponse {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(CopilotUsageResponse.self, from: Data(json.utf8))
    }

    /// The first instant of 2027 in UTC, the fixtures' monthly reset.
    static let januaryFirst = Date(timeIntervalSince1970: 1_798_761_600)
}
