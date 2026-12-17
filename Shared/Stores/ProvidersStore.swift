import Foundation

/// The usage stores of the providers other than Claude, one per provider,
/// keyed by id. Codex is the only one so far.
///
/// Modelled on `AccountsStore.runtimes`: it publishes the set of stores and
/// never relays their `objectWillChange`, which would repaint every view
/// observing it on every refresh of any provider. The menu bar merges the
/// children itself (`StatusBarController.observeStoreChanges`), and a view
/// that reads one store observes that store.
@MainActor
final class ProvidersStore: ObservableObject {

    // MARK: - Published Properties

    @Published private(set) var stores: [ProviderID: ProviderUsageStore]

    // MARK: - Public Properties

    /// Codex's store, which every build has. The screens still reach it by
    /// this name (and as the `CodexUsageStore` environment object).
    let codex: ProviderUsageStore

    /// The stores in registry order, so anything that walks them does it in
    /// the order the providers are shown.
    var orderedStores: [ProviderUsageStore] {
        ProviderRegistry.ids.compactMap { stores[$0] }
    }

    // MARK: - Initializers

    init(codex: ProviderUsageStore) {
        self.codex = codex
        self.stores = [codex.descriptor.id: codex]
    }

    // MARK: - Public Methods

    func store(for id: ProviderID) -> ProviderUsageStore? {
        stores[id]
    }
}
