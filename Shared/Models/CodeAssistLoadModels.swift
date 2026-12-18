import Foundation

// MARK: - loadCodeAssist

/// `POST https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist`, the
/// call Gemini CLI makes first: which Code Assist tier the login is on, and
/// the Google Cloud project its quota belongs to. The shapes follow
/// gemini-cli's `packages/core/src/code_assist/types.ts`, which the contract
/// canary watches upstream.
struct CodeAssistLoadResponse: Decodable, Sendable {
    let currentTier: Tier?
    let paidTier: Tier?
    let ineligibleTiers: [IneligibleTier]
    /// The project Code Assist assigned or found. A string, or an object
    /// with an `id` in the onboarding answers.
    let cloudaicompanionProject: String?

    enum CodingKeys: String, CodingKey {
        case currentTier, paidTier, ineligibleTiers, cloudaicompanionProject
    }

    init(currentTier: Tier?, paidTier: Tier? = nil, ineligibleTiers: [IneligibleTier] = [], cloudaicompanionProject: String? = nil) {
        self.currentTier = currentTier
        self.paidTier = paidTier
        self.ineligibleTiers = ineligibleTiers
        self.cloudaicompanionProject = cloudaicompanionProject
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        currentTier = try? container.decodeIfPresent(Tier.self, forKey: .currentTier)
        paidTier = try? container.decodeIfPresent(Tier.self, forKey: .paidTier)
        ineligibleTiers = container.decodeLossyArray(IneligibleTier.self, forKey: .ineligibleTiers)
        if let text = try? container.decodeIfPresent(String.self, forKey: .cloudaicompanionProject) {
            cloudaicompanionProject = text.isEmpty ? nil : text
        } else {
            cloudaicompanionProject = (try? container.decodeIfPresent(Tier.self, forKey: .cloudaicompanionProject)).flatMap(\.id)
        }
    }

    /// A tier, or a project object: both are an `id` and a `name`.
    struct Tier: Decodable, Equatable, Sendable {
        let id: String?
        let name: String?

        enum CodingKeys: String, CodingKey {
            case id, name
        }

        init(id: String?, name: String? = nil) {
            self.id = id
            self.name = name
        }
    }

    struct IneligibleTier: Decodable, Equatable, Sendable {
        let reasonCode: String?
        let tierId: String?

        enum CodingKeys: String, CodingKey {
            case reasonCode, tierId
        }

        init(reasonCode: String?, tierId: String? = nil) {
            self.reasonCode = reasonCode
            self.tierId = tierId
        }
    }

    /// Google's answer to a personal account since June 2026: Gemini CLI
    /// no longer serves it, Antigravity does.
    var refusesThisClient: Bool {
        ineligibleTiers.contains { $0.reasonCode == "UNSUPPORTED_CLIENT" }
    }

    /// The plan the way the badge shows it: "Standard", "Enterprise". The
    /// tier's own name when it is not one Code Assist name plus one word.
    var planLabel: String? {
        let tier = paidTier ?? currentTier
        if let name = tier?.name?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            let prefix = "Gemini Code Assist "
            if name.hasPrefix(prefix) {
                let rest = String(name.dropFirst(prefix.count))
                if !rest.isEmpty, !rest.contains(" ") { return rest }
            }
            return name
        }
        switch tier?.id {
        case "standard-tier": return "Standard"
        case "enterprise-tier": return "Enterprise"
        case "free-tier": return "Free"
        case "legacy-tier": return "Legacy"
        default: return nil
        }
    }
}

// MARK: - Refusals

/// What Code Assist answers that is not a usage reading, sorted into what
/// the user can act on.
enum CodeAssistRefusal: Error, Equatable, Sendable {
    /// A personal Google account: Gemini CLI no longer serves it
    /// (`UNSUPPORTED_CLIENT`, `SUBSCRIPTION_REQUIRED`); Antigravity does.
    case personalAccount
    /// No current tier: Gemini CLI never finished setting the account up.
    case notSetUp
    /// The tier needs a Google Cloud project and none is known.
    case needsProject
}
