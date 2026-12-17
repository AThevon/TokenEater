import Foundation

/// What TokenEater found when it looked for a provider's credentials, for any
/// provider. The generalisation of `CodexAuthState`: the same four situations,
/// with the Codex-specific one (an API-key login) named by what it means for
/// tracking rather than by how Codex spells it. Never carries a token.
enum ProviderAuthState: Equatable, Sendable {
    /// The provider's tool was never installed for this user.
    case notInstalled
    /// Installed, but holding no credentials TokenEater can read: logged out,
    /// or stored where TokenEater does not look.
    case noCredentials
    /// Signed in, with a kind of login whose usage cannot be tracked (Codex's
    /// API key, whose pay-as-you-go billing has no windows). `kind` names
    /// that kind, so the screen can say which login to switch to.
    case untrackableLogin(kind: String)
    /// Signed in with a login that yields usage. The only trackable state.
    /// `planType` is the raw plan string, kept verbatim so a new plan still
    /// shows its own name.
    case signedIn(accountID: String?, planType: String?, expiresAt: Date?)

    var isTrackable: Bool {
        if case .signedIn = self { return true }
        return false
    }

    var isInstalled: Bool { self != .notInstalled }

    var planType: String? {
        guard case .signedIn(_, let plan, _) = self else { return nil }
        return plan
    }

    var expiresAt: Date? {
        guard case .signedIn(_, _, let expiresAt) = self else { return nil }
        return expiresAt
    }

    /// Reported, never acted on: TokenEater does not refresh tokens.
    func isExpired(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }
}
