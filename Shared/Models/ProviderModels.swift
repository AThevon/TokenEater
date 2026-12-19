import Foundation

// MARK: - Provider identity

/// Which provider a metric reads from: the identity every surface, store and
/// stored layout agrees on.
///
/// A struct over a string rather than a closed enum, so a third provider is a
/// new value (`copilot`, `gemini`, `custom-<uuid>` for a user's own source)
/// and not a new case every `switch` in the app has to grow. The raw value is
/// what is stored and what keys are built from, so it is validated: a
/// provider id can never be mistaken for a mode (`all`), an account (`main`,
/// `acct-...`), or escape a storage key or a file name.
///
/// Matching keeps the enum's spelling: `case .claude:` works through `~=`,
/// and the compiler asks for a `default:` that says what an unknown provider
/// gets. That default must never fall through to Codex's behaviour.
struct ProviderID: RawRepresentable, Hashable, Codable, Sendable, Identifiable {
    let rawValue: String

    init?(rawValue: String) {
        guard Self.isValid(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    /// For the built-in constants below, which are valid by construction.
    private init(builtIn rawValue: String) {
        self.rawValue = rawValue
    }

    static let claude = ProviderID(builtIn: "claude")
    static let codex = ProviderID(builtIn: "codex")
    static let copilot = ProviderID(builtIn: "copilot")
    static let gemini = ProviderID(builtIn: "gemini")

    var id: String { rawValue }

    static let maxLength = 64

    /// One string, refused when it is not a valid id, the way `AccountID`
    /// refuses on decode: an id read back can never escape a key.
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard Self.isValid(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a provider id: \(raw)")
        }
        self.rawValue = raw
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// Lowercase ASCII letters, digits and `-`, at most 64 characters, and
    /// none of the identifiers another vocabulary already owns: `all` is the
    /// mode that shows every provider, `main` and `acct-...` are Claude
    /// accounts, and both share `sectionOrder` and the key suffixes with
    /// provider ids.
    static func isValid(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= maxLength else { return false }
        guard raw.unicodeScalars.allSatisfy({ scalar in
            ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "-"
        }) else { return false }
        return raw != ProviderMode.allRawValue && raw != AccountID.main.rawValue && !raw.hasPrefix("acct-")
    }

    /// The providers this build knows, in display order. Kept under the
    /// enum's old name while the app migrates to `ProviderRegistry`.
    static var allCases: [ProviderID] { ProviderRegistry.ids }

    /// The name the app puts in front of a user: the product tracked, the
    /// same on every surface. "Codex" faces "Claude"; "OpenAI" never shows,
    /// since mixing the company and the product read as two things.
    ///
    /// An id no descriptor knows shows as itself rather than borrowing
    /// another provider's name.
    var displayName: String {
        ProviderRegistry.descriptor(for: self)?.displayName ?? rawValue
    }
}

/// The enum's name during the migration, so the code that still says
/// `MetricProvider` compiles unchanged. New code should say `ProviderID`.
typealias MetricProvider = ProviderID

// MARK: - Display mode

/// Which slice of the app is on screen. `all` shows every provider; a provider
/// mode hides the others' metrics while keeping chrome, utilities and actions,
/// which belong to no provider.
///
/// Only meaningful with two or more active providers; below that the selector
/// is hidden and `all` is indistinguishable from the single provider's mode.
///
/// Stored as one string under `activeProviderMode` (`all`, or the provider's
/// id), exactly as the enum it replaces encoded itself, so every 6.x install
/// reads back what it wrote.
struct ProviderMode: RawRepresentable, Hashable, Codable, Sendable, Identifiable {
    /// Nil for `all`.
    let provider: ProviderID?

    private init(provider: ProviderID?) {
        self.provider = provider
    }

    static let allRawValue = "all"

    static let all = ProviderMode(provider: nil)
    static let claude = ProviderMode(provider: .claude)
    static let codex = ProviderMode(provider: .codex)

    /// The mode that shows one provider.
    static func provider(_ id: ProviderID) -> ProviderMode {
        ProviderMode(provider: id)
    }

    /// `all`, or the id of a provider this build registers. Anything else is
    /// nil: an uppercase spelling, the `claudeWork` of the second-account
    /// prototype, and a well-formed id this build does not know (a mode a
    /// newer build stored, read after a downgrade), which would otherwise
    /// reopen a mode with nothing to draw. `SettingsStore` then also checks
    /// that the provider is on.
    init?(rawValue: String) {
        if rawValue == Self.allRawValue {
            self = .all
        } else if let id = ProviderID(rawValue: rawValue), ProviderRegistry.descriptor(for: id) != nil {
            self = .provider(id)
        } else {
            return nil
        }
    }

    var rawValue: String { provider?.rawValue ?? Self.allRawValue }

    var id: String { rawValue }

    /// Written out rather than synthesized: the synthesized form would be an
    /// object keyed by `provider`, not the single string the enum encoded.
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let mode = ProviderMode(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a provider mode: \(raw)")
        }
        self = mode
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// `all` then one mode per registered provider, in display order.
    static var allCases: [ProviderMode] {
        [.all] + ProviderRegistry.ids.map(ProviderMode.provider)
    }

    var localizedLabel: String {
        guard let provider else { return String(localized: "providerMode.all") }
        return provider.displayName
    }

    /// Suffix appended to a composition's UserDefaults key. `all` deliberately
    /// has none: it keeps the pre-modes key, so an existing user's layout is
    /// already the All layout with no migration and a downgrade still reads it.
    var storageSuffix: String {
        provider.map { ".\($0.rawValue)" } ?? ""
    }

    func shows(_ provider: MetricProvider?) -> Bool {
        guard let wanted = self.provider, let provider else { return true }
        return provider == wanted
    }
}
