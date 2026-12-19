import Foundation

// MARK: - Window reference

/// Which window of a provider a segment, an element or a seed points at.
///
/// By cadence (`session`, `daily`, `weekly`, `monthly`: the first window of
/// that cadence the provider reports, which is how Codex's gauges have always
/// picked theirs), or by the window's own id (`ProviderWindow.id`, such as
/// `model:gemini-2.5-pro/daily`), for a window a cadence cannot single out.
///
/// Stored as one string: the cadence's raw value, or the id. A bare cadence
/// name always reads as the cadence, so `window("weekly")` is
/// `.cadence(.weekly)`: an account-wide window is named after its cadence and
/// both forms pick the same window. `other` is not a cadence a reference can
/// name (several unrelated windows share it); point at such a window by id.
enum WindowRef: Hashable, Sendable, Codable {
    case cadence(WindowCadence)
    case id(String)

    /// The cadences a reference may name.
    static let nameableCadences: [WindowCadence] = [.session, .daily, .weekly, .monthly]

    /// Longest window id a reference keeps. Ids are short (`model:<model>/<window>`);
    /// anything longer is a corrupt blob, not a window.
    static let maxIDLength = 256

    /// A window by id, normalised: a bare cadence name becomes the cadence.
    /// Nil for an id no window could have (empty, too long, whitespace or
    /// control characters).
    static func window(_ id: String) -> WindowRef? {
        if let cadence = WindowCadence(rawValue: id), nameableCadences.contains(cadence) {
            return .cadence(cadence)
        }
        guard !id.isEmpty, id.count <= maxIDLength,
              !id.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0)
                  || CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return .id(id)
    }

    init?(rawValue: String) {
        guard let ref = Self.window(rawValue) else { return nil }
        self = ref
    }

    var rawValue: String {
        switch self {
        case .cadence(let cadence): return cadence.rawValue
        case .id(let id): return id
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let ref = WindowRef(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a window reference: \(raw)")
        }
        self = ref
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// The window this reference picks among `snapshots`, which are in the
    /// resolver's order (session, weekly, then by duration): the first of the
    /// cadence, or the one with the id.
    func pick(from snapshots: [ProviderWindowSnapshot]) -> ProviderWindowSnapshot? {
        switch self {
        case .cadence(let cadence): return snapshots.first { $0.cadence == cadence }
        case .id(let id): return snapshots.first { $0.id == id }
        }
    }

    /// The same choice among raw windows, in their payload order: the first
    /// of the cadence (callers sort first when order matters), or the id.
    func pick(from windows: [ProviderWindow]) -> ProviderWindow? {
        switch self {
        case .cadence(let cadence): return windows.first { $0.cadence == cadence }
        case .id(let id): return windows.first { $0.id == id }
        }
    }
}

// MARK: - Metric reference

/// What a number on screen measures: how much of the window is used, or how
/// that use compares with a steady pace.
enum MetricMeasure: String, Hashable, Sendable, CaseIterable {
    case usage
    case pacing
}

/// One metric of one provider, whatever spelled it: a frozen kind
/// (`codexSession` is `codex` / `session` / `usage`) or a generic one
/// (`providerUsage` with its `source` and `window`). Every surface resolves
/// a segment or an element through this, so it needs no `case` per provider.
///
/// Claude kinds resolve too (`session` is `claude` / `session` / `usage`),
/// but Claude keeps its own path: its numbers come from `UsageStore`, not
/// from a window list, so a Claude reference says what is shown, it is not
/// looked up. The account a Claude metric reads stays on the segment or
/// element (`account`).
struct MetricRef: Hashable, Sendable {
    let provider: ProviderID
    /// Nil is the provider's first window, in the resolver's order (the
    /// session window when there is one). A generic element written without
    /// a window means that.
    let window: WindowRef?
    let measure: MetricMeasure

    init(provider: ProviderID, window: WindowRef?, measure: MetricMeasure) {
        self.provider = provider
        self.window = window
        self.measure = measure
    }

    static func usage(_ provider: ProviderID, _ window: WindowRef?) -> MetricRef {
        MetricRef(provider: provider, window: window, measure: .usage)
    }

    static func pacing(_ provider: ProviderID, _ window: WindowRef?) -> MetricRef {
        MetricRef(provider: provider, window: window, measure: .pacing)
    }

    /// The same window, measured the other way.
    func measuring(_ measure: MetricMeasure) -> MetricRef {
        MetricRef(provider: provider, window: window, measure: measure)
    }

    /// The window this reference picks among a provider's snapshots, nil
    /// window being the first one.
    func pick(from snapshots: [ProviderWindowSnapshot]) -> ProviderWindowSnapshot? {
        guard let window else { return snapshots.first }
        return window.pick(from: snapshots)
    }

    // MARK: Claude's windows, as references

    /// How Claude's per-model weekly limits are named as windows, following
    /// `ProviderWindow.modelScopedID`.
    static let claudeSonnetWindow = WindowRef.id(ProviderWindow.modelScopedID(model: "sonnet", window: "weekly"))
    static let claudeFableWindow = WindowRef.id(ProviderWindow.modelScopedID(model: "fable", window: "weekly"))
}
