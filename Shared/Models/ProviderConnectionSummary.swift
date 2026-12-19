import Foundation

/// What the app says about the login of a provider that is not Claude, in
/// the words every such provider shares: Settings > Providers puts it on the
/// card, onboarding on the setup card.
///
/// Codex keeps the sentences it shipped with (`ProviderUsageStore.connectionStatus`,
/// which name ChatGPT and its CLI); every provider after it reads this one,
/// built from its descriptor (name, login command) and the state its source
/// reported, so a new provider never borrows Codex's words.
struct ProviderConnectionSummary: Equatable {
    enum State: Equatable {
        case notInstalled
        case signedOut
        /// Signed in with a login that has no usage limits to read.
        case untrackable
        case expired
        case signedIn
    }

    let state: State
    /// The state, in a few words: the first thing the card says.
    let lead: String
    /// Facts about the login after the state: its plan, how long its token
    /// lasts. Empty unless signed in.
    let facts: [String]

    /// The lead and its facts, " · " separated, the shape `ProviderCard`
    /// splits into its status and its chips.
    var statusLine: String { ([lead] + facts).joined(separator: " · ") }

    /// Whether running the provider's login command is the way forward,
    /// so the screen shows that command, ready to copy.
    var needsLogin: Bool {
        switch state {
        case .signedOut, .untrackable, .expired: return true
        case .notInstalled, .signedIn: return false
        }
    }

    /// - Parameters:
    ///   - plan: the plan as the provider spells it (`ProviderUsageStore.plan`),
    ///     nil to fall back on the login's claim.
    ///   - loginRefused: the provider is tracked and its last call came back
    ///     unauthorized, which reads as expired even before the token's own
    ///     date says so (the rule Codex's status follows).
    init(
        descriptor: ProviderDescriptor,
        auth: ProviderAuthState,
        plan: String? = nil,
        loginRefused: Bool = false,
        now: Date = Date()
    ) {
        let name = descriptor.displayName
        if auth.isExpired(now: now) || (loginRefused && auth.isTrackable) {
            state = .expired
            lead = String(localized: "provider.status.expired")
            facts = []
            return
        }
        switch auth {
        case .notInstalled:
            state = .notInstalled
            lead = String(format: String(localized: "provider.status.notInstalled"), name)
            facts = []
        case .noCredentials:
            state = .signedOut
            lead = String(localized: "provider.status.signedOut")
            facts = []
        case .untrackableLogin:
            state = .untrackable
            lead = String(localized: "provider.status.untrackable")
            facts = []
        case .signedIn(_, let loginPlan, let expiresAt):
            state = .signedIn
            lead = String(localized: "provider.status.connected")
            var facts: [String] = []
            if let label = Self.planLabel(plan ?? loginPlan) { facts.append(label) }
            if let expiresAt {
                facts.append(String(
                    format: String(localized: "provider.status.validUntil"),
                    expiresAt.formatted(date: .abbreviated, time: .omitted)
                ))
            }
            self.facts = facts
        }
    }

    /// The sentence that explains an expired login and how to renew it, for
    /// the places with room for one (onboarding's failure scene).
    /// `command` is the one the source names for the login it reads now,
    /// nil for the descriptor's.
    static func expiredHint(for descriptor: ProviderDescriptor, command: String? = nil) -> String {
        String(format: String(localized: "provider.status.expired.hint"), command ?? descriptor.setup.loginCommand)
    }

    /// The plan as the provider spells it, with a first capital when it
    /// arrives all in lower case (`pro` reads Pro, `TEAM` stays TEAM).
    /// Nil for no plan at all.
    static func planLabel(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        guard raw == raw.lowercased() else { return raw }
        return raw.prefix(1).uppercased() + raw.dropFirst()
    }
}

/// When the app offers a provider unasked. Settings > Providers always
/// lists every provider, off until switched on: it is the permanent control.
/// The dashboard's invitation and onboarding's setup card are offers, and a
/// provider added after Codex (GitHub Copilot) gets one only with a sign of
/// its own tool on this Mac (`UsageSource.suggestsTracking()`): a gh login
/// alone is shared by every GitHub user, most of whom have no Copilot plan.
enum ProviderOffer {
    /// Whether the provider is one of those offered on detection.
    static func isOfferedOnDetection(_ provider: ProviderID) -> Bool {
        provider != .claude && provider != .codex && ProviderRegistry.isBuiltIn(provider)
    }

    /// The dashboard's invitation: a usable login, a sign of the provider's
    /// own tool, and not tracked yet.
    static func invites(auth: ProviderAuthState, suggests: Bool, isTracked: Bool, now: Date = Date()) -> Bool {
        !isTracked && suggests && auth.isTrackable && !auth.isExpired(now: now)
    }

    /// Onboarding's setup card: Claude, Codex and the user's own sources
    /// always; a provider offered on detection once its login and its own
    /// tool are found, or while tracked. Nil `auth` is a check that has not
    /// answered yet.
    static func offersSetup(provider: ProviderID, auth: ProviderAuthState?, suggests: Bool, isTracked: Bool) -> Bool {
        !isOfferedOnDetection(provider) || isTracked || (suggests && auth?.isTrackable == true)
    }
}
