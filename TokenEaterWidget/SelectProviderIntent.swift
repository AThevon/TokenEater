import AppIntents
import WidgetKit

/// The configuration of the "Provider Usage" widget: which provider it shows,
/// picked in Edit Widget among the providers other than Claude (Codex, the
/// other built-in providers and every custom source), as
/// `providers-index.json` lists them. Left unset,
/// it shows the first one that is tracked.
struct SelectProviderIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "widget.provider.intent.title"
    static var description = IntentDescription("widget.provider.intent.description")

    @Parameter(title: "widget.provider.intent.parameter")
    var provider: ProviderEntity?
}

/// A provider as the widget's picker lists it: its id and name, nothing else.
struct ProviderEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "widget.provider.entity")
    static var defaultQuery = ProviderEntityQuery()

    /// `ProviderID.rawValue`.
    let id: String
    let name: String
    /// The widget was set to a provider that is no longer there (a custom
    /// source removed): kept as the selection so the widget says so.
    let isRemoved: Bool

    init(_ entry: ProviderIndexEntry) {
        id = entry.id
        name = entry.name
        isRemoved = false
    }

    private init(removedID: String) {
        id = removedID
        name = String(localized: "widget.provider.removed.title")
        isRemoved = true
    }

    static func removed(id: String) -> ProviderEntity {
        ProviderEntity(removedID: id)
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct ProviderEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ProviderEntity] {
        let index = ProvidersIndexService().entries
        return identifiers.compactMap { id in
            if let entry = index.first(where: { $0.id == id }) { return ProviderEntity(entry) }
            return ProviderID(rawValue: id) != nil ? .removed(id: id) : nil
        }
    }

    func suggestedEntities() async throws -> [ProviderEntity] {
        ProvidersIndexService().entries.map(ProviderEntity.init)
    }

    func defaultResult() async -> ProviderEntity? {
        ProviderUsageWidgetData.defaultEntry().map(ProviderEntity.init)
    }
}
