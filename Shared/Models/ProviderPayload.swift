import Foundation

/// Everything one usage poll of a provider says, in a shape every provider can
/// fill: the windows, the plan, whether the provider is blocking requests, and
/// the small facts that sit under the gauges (reset credits, a credit balance,
/// an overage). Provider-agnostic on purpose: it carries no provider id, so the
/// same payload type serves Codex, the providers to come and a custom source.
struct ProviderPayload: Codable, Equatable, Sendable {
    /// Account-wide windows and scoped ones (`model:`, `additional:`) together,
    /// in the order the source gave them. Order means nothing: the resolver
    /// sorts by cadence, because a weekly-only plan can put its week first.
    let windows: [ProviderWindow]
    /// The plan as the badge shows it ("PLUS"). nil when the source does not
    /// say, so no empty badge is drawn.
    let planLabel: String?
    /// True when the provider itself says requests are blocked, which beats any
    /// percentage the app could compute.
    let limitReached: Bool
    let footerFacts: [FooterFact]

    init(
        windows: [ProviderWindow],
        planLabel: String? = nil,
        limitReached: Bool = false,
        footerFacts: [FooterFact] = []
    ) {
        self.windows = windows
        self.planLabel = planLabel
        self.limitReached = limitReached
        self.footerFacts = footerFacts
    }

    /// The windows the provider's own gauges show.
    var accountWideWindows: [ProviderWindow] { windows.filter(\.isAccountWide) }

    /// The windows of one model's pool, in payload order.
    func windows(forModel model: String) -> [ProviderWindow] {
        windows.filter { $0.modelID == model }
    }
}

/// One pill of a provider's footer row. Text is already localized by whoever
/// builds the payload: a provider's facts are too varied (Codex reset credits,
/// a Copilot overage, a line a user's script writes) for the screens to know
/// how to word each one.
struct FooterFact: Codable, Equatable, Identifiable, Sendable {
    /// How the pill is tinted. Two tones are all the footer has ever used:
    /// quiet, and orange for something that needs the user.
    enum Tone: String, Codable, Sendable {
        case neutral
        case attention
    }

    /// Stable within a payload, so the row animates by fact, not by position.
    let id: String
    /// An SF Symbol name.
    let symbol: String
    /// Small caption before the value, when the value alone is ambiguous.
    let label: String?
    let value: String
    let tone: Tone

    init(id: String, symbol: String, label: String? = nil, value: String, tone: Tone = .neutral) {
        self.id = id
        self.symbol = symbol
        self.label = label
        self.value = value
        self.tone = tone
    }
}
