import Foundation

/// The cache one provider's source writes next to `shared.json` for the
/// widget (`provider-<id>.json`), in the provider-neutral shape every screen
/// reads: the payload, the plan, when it was measured, and what went wrong
/// when the source could not read. Codex keeps its own `codex.json`.
protocol ProviderSharedFileServiceProtocol: AnyObject, Sendable {
    var fileURL: URL { get }
    var isEnabled: Bool { get }
    var pacingMargin: Double { get }
    var cachedReading: ProviderCachedReading? { get }
    /// What the source last said went wrong, nil once it reads fine again.
    var problem: String? { get }
    /// What a custom source learnt about its windows' lengths.
    var windowMemory: CustomSourceCadence.Memory { get }

    func invalidateCache()
    func update(reading: ProviderCachedReading)
    func updateProblem(_ problem: String?)
    func updateWindowMemory(_ memory: CustomSourceCadence.Memory)
    func updatePacingMargin(_ margin: Double)
    /// Off also drops the reading and the problem, so a provider switched
    /// off leaves no numbers for the widget.
    func updateEnabled(_ enabled: Bool)
    /// Drops the reading and the problem; keeps the switch, the margin and
    /// the window memory.
    func clear()
    /// Deletes the file.
    func remove()
}

/// One reading as the cache keeps it.
struct ProviderCachedReading: Codable, Equatable, Sendable {
    let payload: ProviderPayload
    let plan: String?
    /// When the app read it.
    let fetchDate: Date
    /// When the provider measured it, when that is not `fetchDate` (a
    /// custom source's `updatedAt`).
    let measuredAt: Date?
    /// Past this age the numbers read as late.
    let staleAfter: TimeInterval?
}
