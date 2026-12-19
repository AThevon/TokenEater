import Foundation

/// The usage stores of the providers other than Claude, one per provider,
/// keyed by id: Codex's, and one per provider registered at run time
/// (`register(_:)`).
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

    /// A metric resolved against its provider's store: the store (observe it
    /// to follow the number), the window and what to read off it.
    struct ResolvedMetric {
        let store: ProviderUsageStore
        let window: ProviderWindowSnapshot
        let measure: MetricMeasure

        /// Nil while the window has no reset to pace against.
        var pacing: PacingResult? { window.pacing }
    }

    /// The store and window a segment's or an element's `metricRef` points
    /// at. Nil for Claude (its numbers come from `UsageStore`), for a
    /// provider with no store (not registered, or registered later), and for
    /// a window the provider does not report right now. Reads the store's
    /// current state: a view calling this must also observe the store it gets
    /// back, since this store does not relay its children.
    func resolve(_ ref: MetricRef) -> ResolvedMetric? {
        guard ref.provider != .claude, let store = stores[ref.provider],
              let window = store.snapshot(for: ref.window) else { return nil }
        return ResolvedMetric(store: store, window: window, measure: ref.measure)
    }

    // MARK: - Runtime providers

    /// Adds a provider's store at run time, registering its descriptor in
    /// `ProviderRegistry.current` first (a custom source, `custom-<uuid>`).
    /// Refused (false) for Claude, for an id that already has a store, and
    /// for a descriptor the registry refuses. The store arrives stopped: the
    /// caller wires its settings (`StatusBarController.forEachProviderStore`
    /// covers it from then on) and turns it on.
    ///
    /// Register a provider before `SettingsStore` is built when it is known
    /// at launch: a stored mode or section naming a provider the registry
    /// does not know yet reads as unknown (the mode falls back to All).
    @discardableResult
    func register(_ store: ProviderUsageStore) -> Bool {
        let descriptor = store.descriptor
        guard descriptor.id != .claude, stores[descriptor.id] == nil else { return false }
        if ProviderRegistry.descriptor(for: descriptor.id) == nil {
            guard ProviderRegistry.current.register(descriptor) else { return false }
        }
        stores[descriptor.id] = store
        return true
    }

    /// Stops and drops a provider added at run time, and unregisters it.
    /// Codex and every built-in provider stay.
    @discardableResult
    func unregister(_ id: ProviderID) -> Bool {
        guard !ProviderRegistry.isBuiltIn(id), let store = stores[id] else { return false }
        store.setEnabled(false)
        stores[id] = nil
        ProviderRegistry.current.unregister(id)
        return true
    }
}
