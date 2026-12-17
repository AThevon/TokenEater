import Combine
import SwiftUI

/// Lets one popover view follow the store of every provider but Claude.
///
/// `ProvidersStore` publishes its set of stores and deliberately does not
/// relay their `objectWillChange` (every view observing it would repaint on
/// every refresh of any provider). A popover view that reads several of them
/// at once, such as the grid deciding which cells have data or the refresh
/// button spinning for whichever provider is loading, owns one of these as a
/// `@StateObject` and re-renders when any of them changes. A view that reads
/// one provider's store observes that store instead
/// (`PopoverProviderStoreView`).
@MainActor
final class PopoverProviderStoresObserver: ObservableObject {
    private var tracked: [ObjectIdentifier] = []
    private var subscriptions: [AnyCancellable] = []

    /// Follows exactly these stores from now on. Calling it again with the
    /// same stores changes nothing.
    func track(_ stores: [ProviderUsageStore]) {
        let ids = stores.map(ObjectIdentifier.init)
        guard ids != tracked else { return }
        tracked = ids
        subscriptions = stores.map { store in
            store.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        }
    }
}

extension View {
    /// Points `observer` at every provider store, now and whenever a
    /// provider is registered or removed. The view owns `observer` as a
    /// `@StateObject`, so a refresh of any of those stores re-renders it.
    func followingProviderStores(_ observer: PopoverProviderStoresObserver, providers: ProvidersStore) -> some View {
        // `$stores` hands over the new set before the property holds it, so
        // it is ordered here rather than read back from `orderedStores`.
        onReceive(providers.$stores) { stores in
            observer.track(ProviderRegistry.ids.compactMap { stores[$0] })
        }
    }
}
