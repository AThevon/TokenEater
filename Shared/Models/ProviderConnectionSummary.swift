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
    static func expiredHint(for descriptor: ProviderDescriptor) -> String {
        String(format: String(localized: "provider.status.expired.hint"), descriptor.setup.loginCommand)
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

/// When a provider added after Codex (GitHub Copilot) is offered. Claude,
/// Codex and the user's own sources are always there; a later built-in
/// provider shows up only where its tool does, found silently, so nobody
/// gets a card for a tool they never installed.
enum ProviderOffer {
    /// Whether the provider is one of those offered on detection.
    static func isOfferedOnDetection(_ provider: ProviderID) -> Bool {
        provider != .claude && provider != .codex && ProviderRegistry.isBuiltIn(provider)
    }

    /// Settings > Providers, the permanent control: once the tool is
    /// installed (its card then says how to sign in), or while tracked.
    static func showsCard(provider: ProviderID, auth: ProviderAuthState, isTracked: Bool) -> Bool {
        !isOfferedOnDetection(provider) || isTracked || auth.isInstalled
    }

    /// Onboarding, an offer: once a usable login is detected, or while
    /// tracked. Nil `auth` is a check that has not answered yet.
    static func offersSetup(provider: ProviderID, auth: ProviderAuthState?, isTracked: Bool) -> Bool {
        !isOfferedOnDetection(provider) || isTracked || auth?.isTrackable == true
    }
}
