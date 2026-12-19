import Foundation
import CryptoKit

/// A login a `UsageSource` can call its usage endpoint with, as the generic
/// store sees it: when it expires, and whether it is the same token as
/// another one. The secret itself stays in `material`, which only the source
/// that made it reads back.
struct UsageCredential: Sendable {
    /// Changes whenever the token does, so the store can tell a token the
    /// provider's tool just rotated from the one that was refused. A digest,
    /// never the token: it is compared in memory and never shown or written.
    let identity: String
    let expiresAt: Date?
    /// The source's own credential type (`CodexCredentials` for Codex).
    let material: any Sendable

    init(identity: String, expiresAt: Date?, material: any Sendable) {
        self.identity = identity
        self.expiresAt = expiresAt
        self.material = material
    }

    /// Reported, never acted on: TokenEater does not refresh tokens.
    func isExpired(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }

    /// The `identity` a source derives from a token string.
    static func identity(ofToken token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// What one usage poll of a source gave: the provider-neutral payload every
/// screen will read, the plan as the source spells it, and the source's own
/// decoded response for the screens that still read provider fields.
struct UsageReading {
    let payload: ProviderPayload
    /// The plan exactly as the provider names it (`plus`, `prolite`), not
    /// the badge text: the store falls back on the login's plan claim when
    /// this is blank, and the claim is spelled the same way.
    let plan: String?
    /// The source's own response (`CodexUsageResponse` for Codex). Read only
    /// through the provider's typed accessors on `ProviderUsageStore`, which
    /// go away once the screens read `payload` alone.
    let raw: Any?
    /// When the provider measured these numbers, when that is not the moment
    /// the app read them: a custom source's `updatedAt`. The store dates its
    /// numbers with it.
    let measuredAt: Date?
    /// Past this age the numbers read as late, greyed and dated like the
    /// last numbers of a login that stopped answering. Nil for a provider
    /// the app asks itself, whose numbers are as fresh as the last call.
    let staleAfter: TimeInterval?

    init(
        payload: ProviderPayload,
        plan: String? = nil,
        raw: Any? = nil,
        measuredAt: Date? = nil,
        staleAfter: TimeInterval? = nil
    ) {
        self.payload = payload
        self.plan = plan
        self.raw = raw
        self.measuredAt = measuredAt
        self.staleAfter = staleAfter
    }
}

/// A source that could not read, in words the user can act on, already
/// localized: the screens show `message` as it is. A custom source throws
/// it for a missing or malformed file and for the error its script wrote.
struct UsageSourceProblem: Error, Equatable, Sendable {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}

/// A reading the source kept for the widget, with the time it was fetched.
struct CachedUsageReading {
    let reading: UsageReading
    let fetchDate: Date
}
