import Combine
import SwiftUI

@MainActor
extension MenuBarRenderer.RenderData {
    /// Builds render data from the live stores. Shared by the status bar
    /// (`StatusBarController`) and the menu bar editor's live preview, so both
    /// render the exact same pixels for the current composition.
    ///
    /// `composition` is the layout drawn, the current mode's by default; the
    /// other providers' windows are resolved for the segments it names.
    static func live(
        usage: UsageStore,
        theme: ThemeStore,
        settings: SettingsStore,
        vendor: VendorStatusStore,
        providers: ProvidersStore,
        accounts: AccountsStore? = nil,
        composition: MenuBarComposition? = nil
    ) -> MenuBarRenderer.RenderData {
        let composition = composition ?? settings.menuBarComposition
        var data = claude(usage: usage, theme: theme, settings: settings, vendor: vendor, composition: composition)
        // Every other provider, from its own store: a provider switched off
        // or not reporting a window leaves it out, and its segments step aside.
        for store in providers.orderedStores {
            data.providerData[store.descriptor.id] = .live(store: store, composition: composition)
        }
        // Each running added account, built the same way from its own store,
        // for the Claude segments that resolve to it. Paused accounts are left
        // out, so their segments step aside. The other providers' segments
        // read the bar's own data, so an account's carries none of theirs.
        if let accounts, settings.claudeEnabled {
            for id in accounts.activeAccountIDs where !id.isMain {
                guard let store = accounts.usageStore(for: id) else { continue }
                data.accountData[id.rawValue] = claude(
                    usage: store, theme: theme, settings: settings, vendor: vendor, composition: composition
                )
            }
            // Claude mode shows the focused account: its segments carry no
            // account of their own and read that one.
            let focused = settings.focusedClaudeAccount
            if settings.activeProviderMode == .claude, !focused.isMain, data.accountData[focused.rawValue] != nil {
                data.defaultAccount = focused.rawValue
            }
            if accounts.showsAccountMarkers {
                data.accountMarkers = markers(for: accounts.activeAccountIDs, accounts: accounts)
                data.marksLoneAccount = settings.activeProviderMode == .claude
            }
        }
        return data
    }

    /// One Claude account's numbers and the bar's settings, with no other
    /// provider and no added account.
    private static func claude(
        usage: UsageStore,
        theme: ThemeStore,
        settings: SettingsStore,
        vendor: VendorStatusStore,
        composition: MenuBarComposition
    ) -> MenuBarRenderer.RenderData {
        var data = MenuBarRenderer.RenderData(
            composition: composition,
            fiveHourPct: usage.fiveHourPct,
            sevenDayPct: usage.sevenDayPct,
            sonnetPct: usage.sonnetPct,
            hasSonnet: usage.hasSonnet,
            weeklyPacingDelta: Int(usage.pacingResult?.delta ?? 0),
            weeklyPacingZone: usage.pacingResult?.zone ?? .onTrack,
            hasWeeklyPacing: usage.pacingResult != nil,
            sessionPacingDelta: Int(usage.fiveHourPacing?.delta ?? 0),
            sessionPacingZone: usage.fiveHourPacing?.zone ?? .onTrack,
            hasSessionPacing: usage.fiveHourPacing != nil,
            fablePacingDelta: Int(usage.fablePacing?.delta ?? 0),
            fablePacingZone: usage.fablePacing?.zone ?? .onTrack,
            hasFablePacing: usage.fablePacing != nil,
            hasConfig: usage.hasConfig,
            hasError: usage.hasError,
            isAwaitingRefresh: usage.isAwaitingRefresh,
            themeColors: theme.current,
            thresholds: theme.thresholds,
            menuBarMonochrome: theme.menuBarMonochrome,
            fiveHourReset: usage.fiveHourReset,
            fiveHourResetAbsolute: usage.fiveHourResetAbsolute,
            fiveHourResetDate: usage.lastUsage?.fiveHour?.resetsAtDate,
            sevenDayResetDate: usage.lastUsage?.sevenDay?.resetsAtDate,
            sonnetResetDate: usage.lastUsage?.sevenDaySonnet?.resetsAtDate,
            hasFiveHourBucket: usage.lastUsage?.fiveHour != nil,
            resetTextColorHex: settings.resetTextColorHex,
            sessionPeriodColorHex: settings.sessionPeriodColorHex,
            smartResetColor: settings.smartColorEnabled,
            smartColorProfile: settings.smartColorProfile,
            pacingMargin: Double(settings.pacingMargin),
            fablePct: usage.fablePct,
            hasFable: usage.hasFable,
            fableResetDate: usage.lastUsage?.sevenDayFable?.resetsAtDate,
            outageActive: settings.statusShowMenuBarBadge && vendor.isDegraded,
            outageHealth: vendor.worstHealth,
            nextPollSeconds: vendor.nextPollDate.map { max(0, Int(ceil($0.timeIntervalSinceNow))) },
            extraCreditsPct: usage.extraCreditsPct,
            hasExtraCredits: usage.hasExtraCredits,
            extraCreditsUncappedSpend: usage.extraCreditsUncappedSpend,
            extraCreditsUncappedHasSpend: usage.extraCreditsUncappedHasSpend,
            visibleProviders: Set(settings.activeProviders.filter { settings.activeProviderMode.shows($0) })
        )
        data.hasNumbers = usage.lastUsage != nil
        data.showsLastNumbers = usage.lastNumbersDate != nil
        data.hasSessionWindow = usage.hasSessionWindow
        data.showsAccountRings = settings.showMenuBarAccountRings
        return data
    }

    /// The marker of each running account, the main one included.
    private static func markers(
        for ids: [AccountID],
        accounts: AccountsStore
    ) -> [String: MenuBarRenderer.AccountMarker] {
        var markers: [String: MenuBarRenderer.AccountMarker] = [:]
        for id in ids {
            guard let record = accounts.record(for: id) else { continue }
            markers[id.rawValue] = MenuBarRenderer.AccountMarker(label: record.name, colorHex: record.colorHex)
        }
        return markers
    }

    /// The bar as it will look once a just-connected account is added: the
    /// All layout with the account's segments, which show "--" until its
    /// first refresh, every run marked with its account since there will be
    /// two. `name` and `colorHex` are the new account's as the sheet has them;
    /// `mainName` is the main account's when the sheet is renaming it too
    /// (the bar shows only colours, but a monochrome one draws initials).
    /// Drawn in the add-account sheet; nothing is saved.
    static func previewAddingAccount(
        _ id: AccountID,
        name: String,
        colorHex: String,
        mainName: String? = nil,
        hasSessionWindow: Bool = true,
        usage: UsageStore,
        theme: ThemeStore,
        settings: SettingsStore,
        vendor: VendorStatusStore,
        providers: ProvidersStore,
        accounts: AccountsStore
    ) -> (before: MenuBarRenderer.RenderData, after: MenuBarRenderer.RenderData) {
        let allLayout = settings.allModeMenuBarComposition
        var before = live(
            usage: usage, theme: theme, settings: settings, vendor: vendor, providers: providers,
            accounts: accounts, composition: allLayout
        )
        before.visibleProviders = Set(settings.activeProviders)
        before.defaultAccount = AccountID.main.rawValue
        var pending = before
        pending.accountData = [:]
        pending.accountMarkers = [:]
        pending.showsPlaceholderValues = true
        // The new account's plan, from its profile, not the main account's.
        pending.hasSessionWindow = hasSessionWindow
        var after = before
        after.composition = allLayout.addingAccountSegments(id, hasSessionWindow: hasSessionWindow)
        after.accountData[id.rawValue] = pending
        var markers = markers(for: accounts.activeAccountIDs, accounts: accounts)
        if let mainName, let main = markers[AccountID.main.rawValue] {
            markers[AccountID.main.rawValue] = MenuBarRenderer.AccountMarker(
                label: AccountNameRules.sanitize(mainName, fallback: main.label),
                colorHex: main.colorHex
            )
        }
        markers[id.rawValue] = MenuBarRenderer.AccountMarker(label: name, colorHex: colorHex)
        after.accountMarkers = markers
        return (before, after)
    }
}

/// Lets a view that draws the menu bar (the Studio preview, its thumbnail,
/// the segment list) follow every provider's store but Claude's.
///
/// `ProvidersStore` publishes the set of stores and deliberately never relays
/// their changes, as `AccountsStore` does not relay its accounts'. A view
/// that reads all of them at once owns one of these as a `@StateObject` and
/// re-renders when any of them changes; `followingProviderStores` keeps it
/// pointed at the current set.
@MainActor
final class MenuBarProvidersObserver: ObservableObject {
    private var tracked: [ObjectIdentifier] = []
    private var subscriptions: [AnyCancellable] = []

    /// Follows exactly these stores from now on. Calling it again with the
    /// same stores changes nothing, so it can run on every appearance.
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
    /// Points `observer` at every provider store when the view appears and
    /// whenever a provider is added or removed.
    func followingProviderStores(_ observer: MenuBarProvidersObserver, providers: ProvidersStore) -> some View {
        onAppear { observer.track(providers.orderedStores) }
            .onChange(of: providers.orderedStores.map(\.descriptor.id)) { _, _ in
                observer.track(providers.orderedStores)
            }
    }
}
