import Foundation

/// One usage window of any provider, as its source reported it: no formatting,
/// no pacing. `ProviderWindowResolver` turns it into a `ProviderWindowSnapshot`.
///
/// `id` names the window inside its payload and stays the same across polls,
/// so a saved layout or a notification state key can point at it:
/// - an account-wide window is named after its cadence (`session`, `weekly`,
///   `monthly`, ...), with `-<seconds>` added only when two windows of one
///   payload share a cadence;
/// - a window that only meters one model is `model:<model id>/<window id>`,
///   since a model pool can carry several windows of its own (Codex's Spark
///   pool has a 5 h and a weekly one);
/// - a pool that names no model is `additional:<name>/<window id>`.
/// Ids are never parsed for meaning beyond the scope prefix: the cadence comes
/// from `duration`, not from the id.
struct ProviderWindow: Codable, Equatable, Identifiable, Sendable {
    let id: String
    /// What to call the window when its cadence alone is not enough (the
    /// model's display name, say). nil for account-wide windows.
    let title: String?
    /// 0 to 100, kept as a Double so Smart Color never double-rounds.
    let usedPercent: Double
    let resetsAt: Date?
    /// The window's declared length, the only thing its cadence is read from.
    let duration: TimeInterval
    /// Nothing used and the whole window still ahead. Such a window reports a
    /// reset that slides forward on every poll, so nothing may schedule
    /// against it (reset reminders skip it).
    let isIdle: Bool

    init(
        id: String,
        title: String? = nil,
        usedPercent: Double,
        resetsAt: Date?,
        duration: TimeInterval,
        isIdle: Bool = false
    ) {
        self.id = id
        self.title = title
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.duration = duration
        self.isIdle = isIdle
    }

    var cadence: WindowCadence { .classify(duration: duration) }

    /// Whole-number percentage for the UI, rounded like Codex's.
    var pct: Int { Int(usedPercent.rounded()) }

    // MARK: - Ids

    static let modelPrefix = "model:"
    static let additionalPrefix = "additional:"

    /// `model:<model>/<window>`. The window part goes last because a model id
    /// may itself hold a slash (`models/gemini-2.5-pro`) but a window id never
    /// does, so splitting on the last slash always recovers both.
    static func modelScopedID(model: String, window: String) -> String {
        "\(modelPrefix)\(model)/\(window)"
    }

    static func additionalID(name: String, window: String) -> String {
        "\(additionalPrefix)\(name)/\(window)"
    }

    /// The model this window meters, for a `model:` id.
    var modelID: String? { scope(after: Self.modelPrefix) }

    /// The pool this window belongs to, for an `additional:` id.
    var additionalName: String? { scope(after: Self.additionalPrefix) }

    /// True for the account-wide windows, the ones a provider's session and
    /// weekly gauges show.
    var isAccountWide: Bool { modelID == nil && additionalName == nil }

    private func scope(after prefix: String) -> String? {
        guard id.hasPrefix(prefix) else { return nil }
        let rest = id.dropFirst(prefix.count)
        guard let slash = rest.lastIndex(of: "/") else { return String(rest) }
        return String(rest[..<slash])
    }
}

/// View-facing form of a `ProviderWindow`: what the menu bar, dashboard,
/// widget and alerts need, formatted once so no surface recomputes pacing or
/// countdowns, and none can disagree about them. Same fields as
/// `CodexWindowSnapshot`, with a cadence where Codex has a kind.
struct ProviderWindowSnapshot: Equatable, Identifiable {
    /// The window's own id (see `ProviderWindow`), not a derived one.
    let id: String
    let title: String?
    let cadence: WindowCadence
    let pct: Int
    let utilization: Double
    let resetDate: Date?
    let windowDuration: TimeInterval
    let isIdle: Bool
    let relativeReset: String
    let absoluteReset: String
    let pacing: PacingResult?

    var label: String { cadence.label(for: windowDuration) }

    var heroLabel: String { cadence.heroLabel(for: windowDuration) }

    /// The shape `NotificationService` evaluates, so every provider's windows
    /// go through the same threshold and Smart Color logic as Claude's buckets.
    var metricSnapshot: MetricSnapshot {
        MetricSnapshot(
            pct: pct,
            resetsAt: resetDate,
            windowDuration: windowDuration,
            utilization: utilization
        )
    }
}
