import Foundation

/// Gemini's two ways in, as fixtures: what `agy usage --json` prints (from
/// the shapes CodexBar's parser and tests document, since Google's docs give
/// none), and what Code Assist's two calls answer (from gemini-cli's
/// `code_assist/types.ts`). No real response is recorded here: none was ever
/// read for these tests, and no token in them is real.
enum GeminiFixtures {

    // MARK: - agy usage --json

    /// The documented report, snake_case, with an explicit `window` on every
    /// bucket. Gemini first, then the Claude and GPT pool.
    static let agySnakeJSON = """
    {
      "conversation_id": "",
      "status": "SUCCESS",
      "response": "Synthetic quota report",
      "duration_seconds": 0,
      "command": {
        "name": "usage",
        "data": {
          "description": "Models share limits",
          "groups": [
            {
              "name": "Gemini Models",
              "description": "Gemini models",
              "buckets": [
                { "id": "gemini-weekly", "name": "Weekly Limit Remaining", "window": "weekly",
                  "remaining_fraction": 0.86, "reset_time": "2026-12-24T18:40:27Z" },
                { "id": "gemini-5h", "name": "Five Hour Limit Remaining", "window": "5h",
                  "remaining_fraction": 0.95, "reset_time": "2026-12-18T15:48:04Z" }
              ]
            },
            {
              "name": "Claude and GPT models",
              "buckets": [
                { "id": "3p-weekly", "name": "Weekly Limit Remaining", "window": "weekly",
                  "remaining_fraction": 0.89, "reset_time": "2026-12-24T02:38:46Z" },
                { "id": "3p-5h", "name": "Five Hour Limit Remaining", "window": "5h",
                  "remaining_fraction": 1.0, "reset_time": "2026-12-18T17:29:19Z" }
              ]
            }
          ]
        }
      }
    }
    """

    /// camelCase, no `window`: the length comes from the bucket's id. A
    /// model with a quota of its own ("Gemini 4 Argon"), and fractional
    /// seconds in the reset times.
    static let agyCamelJSON = """
    {
      "status": "SUCCESS",
      "command": {
        "name": "usage",
        "data": {
          "groups": [
            {
              "displayName": "Gemini",
              "buckets": [
                { "bucketId": "gemini-5h", "displayName": "5-hour", "remainingFraction": 0.4,
                  "resetTime": "2026-12-18T15:00:00.250Z" },
                { "bucketId": "gemini-weekly", "displayName": "weekly", "remainingFraction": 0.75,
                  "resetTime": "2026-12-22T09:00:00Z" }
              ]
            },
            {
              "displayName": "Gemini 4 Argon",
              "description": "For paid Pro plans, Argon quota is separate.",
              "buckets": [
                { "bucketId": "gemini-argon-wtu-weekly", "displayName": "Gemini 4 Argon Weekly Limit",
                  "remainingFraction": 0.53, "resetTime": "2026-12-23T10:24:14Z" }
              ]
            }
          ]
        }
      }
    }
    """

    /// The groups at the root, no wrapper, and the share as a protobuf oneof
    /// (`remaining: {case, value}`) or wrapped (`remaining: {remainingFraction}`).
    static let agyOneofJSON = """
    {
      "groups": [
        {
          "displayName": "Gemini Models",
          "buckets": [
            { "bucketId": "gemini-5h", "window": "5h",
              "remaining": { "case": "remainingFraction", "value": 0.2 },
              "resetTime": "2026-12-18T15:00:00Z" },
            { "bucketId": "gemini-weekly", "window": "weekly",
              "remaining": { "remainingFraction": 0.9 },
              "resetTime": 1798106400 }
          ]
        }
      ]
    }
    """

    /// A disabled limit, a limit whose share is unknown, a length the app
    /// cannot name, and a family with nothing known: all left out, never 0%.
    static let agyDisabledJSON = """
    {
      "status": "SUCCESS",
      "command": {
        "name": "usage",
        "data": {
          "groups": [
            {
              "name": "Gemini Models",
              "buckets": [
                { "id": "gemini-5h", "window": "5h", "remaining_fraction": 0.5, "reset_time": "2026-12-18T15:00:00Z" },
                { "id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.1, "disabled": true },
                { "id": "gemini-monthly", "window": "fortnight", "remaining_fraction": 0.3 }
              ]
            },
            {
              "name": "Claude and GPT models",
              "buckets": [
                { "id": "3p-5h", "window": "5h", "disabled": true, "remaining_fraction": 1.0 },
                { "id": "3p-weekly", "window": "weekly" }
              ]
            }
          ]
        }
      }
    }
    """

    /// A spent Gemini session: the account is blocked until the reset.
    static let agyExhaustedJSON = """
    { "status": "SUCCESS", "command": { "name": "usage", "data": { "groups": [
      { "name": "Gemini Models", "buckets": [
        { "id": "gemini-5h", "window": "5h", "remaining_fraction": 0, "reset_time": "2026-12-18T15:00:00Z" },
        { "id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.6, "reset_time": "2026-12-22T09:00:00Z" }
      ] } ] } } }
    """

    /// A report that failed because agy is not signed in.
    static let agySignedOutJSON = """
    { "status": "ERROR", "error": { "message": "You are not logged into Antigravity. Run agy to sign in." } }
    """

    /// A report that failed for a reason it does not name the app knows.
    static let agyErrorJSON = """
    { "status": "ERROR", "error": "internal error, request id 1234" }
    """

    // MARK: - Code Assist

    /// A Standard licence with a project Code Assist knows.
    static let loadStandardJSON = """
    {
      "currentTier": { "id": "standard-tier", "name": "Gemini Code Assist Standard", "userDefinedCloudaicompanionProject": true },
      "allowedTiers": [ { "id": "standard-tier", "name": "Gemini Code Assist Standard", "isDefault": true } ],
      "cloudaicompanionProject": "acme-gemini-prod"
    }
    """

    /// A Standard licence whose project the user has to give.
    static let loadNoProjectJSON = """
    { "currentTier": { "id": "standard-tier", "name": "Gemini Code Assist Standard" } }
    """

    /// A personal account since June 2026: no tier, and this client refused.
    static let loadUnsupportedJSON = """
    {
      "allowedTiers": [],
      "ineligibleTiers": [
        { "reasonCode": "UNSUPPORTED_CLIENT", "reasonMessage": "Use Antigravity.", "tierId": "free-tier", "tierName": "Gemini Code Assist for individuals" }
      ]
    }
    """

    /// The project as an object, the way the onboarding answers write it.
    static let loadProjectObjectJSON = """
    { "currentTier": { "id": "enterprise-tier", "name": "Gemini Code Assist Enterprise" },
      "paidTier": { "id": "enterprise-tier", "name": "Gemini Code Assist Enterprise" },
      "cloudaicompanionProject": { "id": "acme-enterprise", "name": "Acme" } }
    """

    /// Two models, Pro metered twice (requests and tokens: the tighter one
    /// wins), and a bucket with no share.
    static let quotaJSON = """
    {
      "buckets": [
        { "remainingAmount": "820", "remainingFraction": 0.82, "resetTime": "2026-12-19T00:00:00Z",
          "tokenType": "REQUESTS", "modelId": "gemini-2.5-pro" },
        { "remainingAmount": "600000", "remainingFraction": 0.6, "resetTime": "2026-12-19T00:00:00Z",
          "tokenType": "TOKENS", "modelId": "gemini-2.5-pro" },
        { "remainingFraction": 1, "resetTime": "2026-12-19T00:00:00Z", "tokenType": "REQUESTS", "modelId": "gemini-2.5-flash" },
        { "tokenType": "REQUESTS", "modelId": "gemini-2.5-flash-lite" }
      ]
    }
    """

    /// Google's refusal of a personal account's quota call.
    static let subscriptionRequired403JSON = """
    {
      "error": {
        "code": 403,
        "message": "The caller does not have permission",
        "status": "PERMISSION_DENIED",
        "details": [
          { "@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": "SUBSCRIPTION_REQUIRED", "domain": "cloudcode-pa.googleapis.com" }
        ]
      }
    }
    """

    // MARK: - Gemini CLI's login file

    /// `~/.gemini/oauth_creds.json`, with fake values. `expiry_date` is in
    /// milliseconds.
    static func credsJSON(expiresAt: Date?) -> String {
        let expiry = expiresAt.map { "\"expiry_date\": \(Int64($0.timeIntervalSince1970 * 1000))," } ?? ""
        return """
        {
          "access_token": "ya29.fixture-access-token",
          "refresh_token": "1//fixture-refresh-token",
          "scope": "https://www.googleapis.com/auth/cloud-platform openid",
          "token_type": "Bearer",
          \(expiry)
          "id_token": "header.payload.signature"
        }
        """
    }

    static func login(expiresIn seconds: TimeInterval, now: Date = Date()) -> GeminiCLILogin {
        GeminiCLILogin(accessToken: "ya29.fixture-access-token", expiresAt: now.addingTimeInterval(seconds))
    }

    static let agyPath = URL(fileURLWithPath: "/opt/homebrew/bin/agy")

    // MARK: - Helpers

    static func decode<T: Decodable>(_ json: String) -> T {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
}
