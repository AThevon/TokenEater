import Foundation

/// `providers-index.json` in the shared folder: the providers other than
/// Claude, as the "Provider Usage" widget lists them in Edit Widget. The
/// app writes it, the widget only reads it.
protocol ProvidersIndexServiceProtocol: Sendable {
    var entries: [ProviderIndexEntry] { get }
    func write(_ entries: [ProviderIndexEntry])
}

/// One provider in the widget's picker: what to call it, how to draw its
/// mark, and which cache to read. No identity of any kind.
struct ProviderIndexEntry: Codable, Equatable, Identifiable, Sendable {
    enum Format: String, Codable, Sendable {
        /// `codex.json`, Codex's own cache.
        case codex
        /// `provider-<id>.json` (`ProviderCachedReading`).
        case payload
    }

    /// `ProviderID.rawValue`.
    let id: String
    let name: String
    /// `rosette`, `initial`, `sf:<symbol>` or `png:<file in the shared folder>`
    /// (`ProviderGlyphShape.indexValue`).
    let glyph: String
    let cacheFile: String
    let format: Format
}
