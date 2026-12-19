import AppKit
import SwiftUI
import Combine

@MainActor
final class StatusBarController: NSObject {
    private var statusItem: NSStatusItem
    private let popover = NSPopover()
    private var dashboardWindow: NSWindow?
    private var eventMonitor: Any?
    private var localKeyMonitor: Any?
    private var appDeactivateObserver: NSObjectProtocol?
    private var spaceChangeObserver: NSObjectProtocol?
    /// App that held focus just before the popover opened (captured before we
    /// activate ourselves). Used to tell a real app switch from the spurious
    /// resign the fullscreen menu-bar auto-hide causes.
    private var popoverOriginAppPID: pid_t?
    private var cancellables = Set<AnyCancellable>()

    private let providersStore: ProvidersStore
    /// Codex's store, for what is still Codex's alone: its switch, its
    /// login file, and the `CodexUsageStore` the screens read.
    private var codexStore: CodexUsageStore { providersStore.codex }
    private let usageStore: UsageStore
    private let themeStore: ThemeStore
    private let settingsStore: SettingsStore
    private let updateStore: UpdateStore
    private let sessionStore: SessionStore
    private let vendorStatusStore: VendorStatusStore
    private let accountsStore: AccountsStore
    private let customSourcesStore: CustomSourcesStore
    private let tokenFileMonitor: TokenFileMonitorProtocol
    /// The provider stores already given their settings, so a store
    /// registered later (a custom source added) is configured once.
    private var configuredProviderStores = Set<ProviderID>()

    init(
        usageStore: UsageStore,
        providersStore: ProvidersStore,
        themeStore: ThemeStore,
        settingsStore: SettingsStore,
        updateStore: UpdateStore,
        sessionStore: SessionStore,
        vendorStatusStore: VendorStatusStore,
        accountsStore: AccountsStore,
        customSourcesStore: CustomSourcesStore,
        tokenFileMonitor: TokenFileMonitorProtocol = TokenFileMonitor()
    ) {
        self.customSourcesStore = customSourcesStore
        self.providersStore = providersStore
        self.usageStore = usageStore
        self.themeStore = themeStore
        self.settingsStore = settingsStore
        self.updateStore = updateStore
        self.sessionStore = sessionStore
        self.vendorStatusStore = vendorStatusStore
        self.accountsStore = accountsStore
        self.tokenFileMonitor = tokenFileMonitor
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // Track the item under a stable, app-specific identity rather than the
        // generic "Item-0" the system assigns by default. On macOS 26 the OS
        // (Control Center) manages menu-bar-item visibility, and a corrupted
        // managed state for "Item-0" left the NSStatusItem existing (its
        // visibility prefs still flipped) but with no menu bar window ever
        // created, so the icon never appeared and no defaults edit recovered it
        // (#236). A distinct autosaveName gives the item a fresh tracking
        // identity, sidestepping the stuck "Item-0" state, and persists its
        // position properly going forward.
        self.statusItem.autosaveName = "TokenEaterStatusItem"
        self.statusItem.isVisible = settingsStore.showMenuBar

        super.init()

        setupStatusItem()
        setupPopover()
        observeProviderSources()
        observeStoreChanges()
        observeDashboardRequest()
        observeAppActivation()

        if settingsStore.hasCompletedOnboarding {
            bootstrapRefresh()
        } else {
            observeOnboardingForRefresh()
        }

        // Auto-open the dashboard at launch unless the user opted into a
        // background (menu-bar-only) launch. Onboarding ALWAYS opens: the
        // window hosts the onboarding flow and, being an LSUIElement app with
        // no Dock icon, suppressing it on a fresh install would strand the user
        // with no reachable UI (#198). The window stays reachable from the menu
        // bar's right-click "Open" item afterwards.
        // The release screen joins the same condition: an update the user
        // never sees announced is the same as not shipping the announcement,
        // and this window is already the one that self-opens on a fresh
        // install. It fires once, because finishing it writes the version.
        if !settingsStore.hasCompletedOnboarding
            || settingsStore.needsWhatsNew
            || !settingsStore.launchInBackground {
            DispatchQueue.main.async { [weak self] in
                self?.showDashboard()
            }
        }
    }

    // MARK: - Setup

    private func setupStatusItem() {
        guard let button = statusItem.button else { return }
        button.action = #selector(statusBarClicked)
        button.target = self
        // Accept both primary and secondary clicks so we can route right-click
        // (and trackpad two-finger tap - macOS surfaces those as rightMouseUp)
        // to a contextual menu while keeping left-click tied to the popover.
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateMenuBarIcon()
    }

    private func setupPopover() {
        // .applicationDefined (not .transient): NSPopover's own transient
        // event-tracking dismisses the popover on the first mouse move when it
        // is opened over a fullscreen-app Space. We keep full control of
        // dismissal instead (see startPopoverDismissMonitors): click-outside,
        // Escape, app-deactivation (Cmd-Tab) and Space changes all close it, so
        // it matches the .transient behaviour on the desktop while no longer
        // self-dismissing over fullscreen.
        popover.behavior = .applicationDefined
        // Whatever the popover missed gets painted however it closes,
        // including the paths that never reach `dismissPopover` (a click
        // outside, an app switch).
        NotificationCenter.default.addObserver(
            forName: NSPopover.didCloseNotification,
            object: popover,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeMenuBarUpdates() }
        }
        popover.appearance = NSAppearance(named: .darkAqua)
    }

    private func installPopoverContent() {
        let popoverView = MenuBarPopoverView()
            .environmentObject(usageStore)
            .environmentObject(codexStore)
            .environmentObject(providersStore)
            .environmentObject(themeStore)
            .environmentObject(settingsStore)
            .environmentObject(updateStore)
            .environmentObject(vendorStatusStore)
            .environmentObject(accountsStore)
            .environmentObject(customSourcesStore)
        popover.contentViewController = NSHostingController(rootView: popoverView)
    }

    /// Every Claude store: the main one, then each added account's. The
    /// settings sinks below go through it so an added account always runs
    /// with the same margin, schedule, interval and proxy as the main one.
    private func forEachClaudeStore(_ body: (UsageStore) -> Void) {
        accountsStore.allStores.forEach(body)
    }

    /// Every other provider's store, in registry order: the settings they
    /// consume (margin, schedule, interval, proxy, notification switches)
    /// reach them all through here, as the Claude ones do above.
    private func forEachProviderStore(_ body: (ProviderUsageStore) -> Void) {
        providersStore.orderedStores.forEach(body)
    }

    private func observeStoreChanges() {
        // The added accounts' stores are merged here one by one, and
        // re-merged whenever the set of accounts changes. They are not
        // relayed through `AccountsStore` itself, which would repaint every
        // view observing it on every refresh of any account.
        let accountStores = accountsStore.$runtimes
            .map { runtimes in
                Publishers.MergeMany(runtimes.values.map { $0.store.objectWillChange.map { _ in () } })
            }
            .switchToLatest()
            .eraseToAnyPublisher()
        // The other providers' stores, the same way: merged one by one, and
        // re-merged when the set changes, never relayed by `ProvidersStore`.
        let providerStores = providersStore.$stores
            .map { stores in
                Publishers.MergeMany(stores.values.map { $0.objectWillChange.map { _ in () } })
            }
            .switchToLatest()
            .eraseToAnyPublisher()
        Publishers.MergeMany(
            usageStore.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            providerStores,
            providersStore.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            themeStore.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            settingsStore.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            vendorStatusStore.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            accountsStore.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            accountStores
        )
        .debounce(for: .milliseconds(100), scheduler: RunLoop.main)
        .sink { [weak self] _ in
            self?.updateMenuBarIcon()
        }
        .store(in: &cancellables)

        Timer.publish(every: 60, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                guard let self else { return }
                self.forEachProviderStore { $0.refreshResetCountdown() }
                guard self.settingsStore.menuBarComposition.visibleSegments.contains(where: { $0.kind == .sessionReset }) else { return }
                self.forEachClaudeStore { $0.refreshResetCountdown() }
            }
            .store(in: &cancellables)

        settingsStore.pacing.$margin
            .removeDuplicates()
            .sink { [weak self] newMargin in
                self?.forEachProviderStore { store in
                    store.pacingMargin = newMargin
                    store.recalculatePacing()
                }
                self?.forEachClaudeStore { store in
                    store.pacingMargin = newMargin
                    store.recalculatePacing()
                }
            }
            .store(in: &cancellables)

        // Any workweek-schedule change (toggle / days / hours) re-bases the
        // expected pace. Deferred to the main run loop so the schedule is read
        // AFTER @Published's willSet has committed every new value, then
        // recompute and reload the widget (which reads the schedule from the
        // shared file the settingsStore wrote in its didSet).
        Publishers.MergeMany(
            settingsStore.pacing.$workweekEnabled.map { _ in () }.eraseToAnyPublisher(),
            settingsStore.pacing.$activeDays.map { _ in () }.eraseToAnyPublisher(),
            settingsStore.pacing.$hoursEnabled.map { _ in () }.eraseToAnyPublisher(),
            settingsStore.pacing.$startHour.map { _ in () }.eraseToAnyPublisher(),
            settingsStore.pacing.$endHour.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
            guard let self else { return }
            let schedule = self.settingsStore.pacingSchedule
            self.forEachProviderStore { store in
                store.pacingSchedule = schedule
                store.recalculatePacing()
            }
            self.forEachClaudeStore { store in
                store.pacingSchedule = schedule
                store.recalculatePacing()
            }
            WidgetReloader.scheduleReload()
        }
        .store(in: &cancellables)

        settingsStore.$refreshInterval
            .removeDuplicates()
            .sink { [weak self] newInterval in
                self?.forEachClaudeStore { $0.refreshIntervalSeconds = TimeInterval(newInterval) }
                self?.forEachProviderStore { store in
                    store.refreshIntervalSeconds = TimeInterval(newInterval)
                    store.startAutoRefresh()
                }
            }
            .store(in: &cancellables)

        settingsStore.$claudeEnabled
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                guard let self, self.settingsStore.hasCompletedOnboarding else { return }
                // The master switch for every Claude account: off, none of
                // them is contacted; on, each starts again unless paused.
                if enabled {
                    self.usageStore.reloadConfig(thresholds: self.themeStore.thresholds)
                    self.usageStore.startAutoRefresh(thresholds: self.themeStore.thresholds)
                } else {
                    self.usageStore.stopAutoRefresh()
                }
                self.accountsStore.configureAll()
                self.updateMenuBarIcon()
            }
            .store(in: &cancellables)

        settingsStore.$codexEnabled
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                guard let self, self.settingsStore.hasCompletedOnboarding else { return }
                self.codexStore.setEnabled(enabled, thresholds: self.themeStore.thresholds)
            }
            .store(in: &cancellables)

        Publishers.MergeMany(
            settingsStore.$proxyEnabled.map { _ in () }.eraseToAnyPublisher(),
            settingsStore.$proxyHost.map { _ in () }.eraseToAnyPublisher(),
            settingsStore.$proxyPort.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
            guard let self else { return }
            let proxy = self.settingsStore.proxyConfig
            self.forEachProviderStore { $0.proxyConfig = proxy }
            self.forEachClaudeStore { $0.proxyConfig = proxy }
        }
        .store(in: &cancellables)

        settingsStore.notification.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.forEachProviderStore { $0.refreshNotificationSettings() } }
            .store(in: &cancellables)

        settingsStore.$statusPollInterval
            .removeDuplicates()
            .sink { [weak self] newInterval in
                self?.vendorStatusStore.healthyPollInterval = TimeInterval(newInterval)
            }
            .store(in: &cancellables)

        // Outage detection is a Claude-only capability, so the status page is
        // polled only while Claude is tracked. Polling it for someone who
        // switched Claude off contradicted the promise that a provider you
        // switch off is never contacted, and fed a pill nobody could act on.
        Publishers.CombineLatest(settingsStore.$outageMonitoringEnabled, settingsStore.$claudeEnabled)
            .dropFirst()
            .map { $0 && $1 }
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self else { return }
                if enabled { self.vendorStatusStore.start() }
                else { self.vendorStatusStore.stop() }
            }
            .store(in: &cancellables)

        settingsStore.display.$showMenuBar
            .removeDuplicates()
            .sink { [weak self] visible in
                self?.statusItem.isVisible = visible
            }
            .store(in: &cancellables)

        // The settings mirror of the account list drives the mode switcher
        // and the composition keys; removing an account purges the layouts
        // that pointed at it.
        accountsStore.$records
            .map { $0.map(\.summary) }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] summaries in
                guard let self, self.settingsStore.claudeAccounts != summaries else { return }
                self.settingsStore.claudeAccounts = summaries
            }
            .store(in: &cancellables)

        accountsStore.accountRemoved
            .receive(on: RunLoop.main)
            .sink { [weak self] id in self?.settingsStore.purgeAccount(id) }
            .store(in: &cancellables)

        // The file watcher and the session scan follow the accounts: the
        // main account's folder (#294) and each running added account's.
        accountsStore.$records
            .map { records in records.map { [$0.id.rawValue, $0.configDir ?? "", $0.isPaused ? "p" : ""] } }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyClaudeSources() }
            .store(in: &cancellables)

        accountsStore.mainScopeChanged
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.applyClaudeSources()
                guard self.settingsStore.hasCompletedOnboarding, self.settingsStore.claudeEnabled else { return }
                self.usageStore.reloadConfig(thresholds: self.themeStore.thresholds)
            }
            .store(in: &cancellables)
    }

    /// Points the credential watcher and the Agent Watchers scan at the
    /// folders the Claude accounts read. The watcher leaves paused accounts
    /// out: they read nothing, so a change to their login has nothing to
    /// wake. The scan keeps them: a session running in a paused account's
    /// folder is still a session on this Mac.
    private func applyClaudeSources() {
        let home = ClaudeConfigDirResolver.realHome()
        let main = accountsStore.mainRecord.scope
        var extras: [AccountID: URL] = [:]
        for record in accountsStore.records.dropFirst() where !record.isPaused {
            extras[record.id] = URL(fileURLWithPath: record.scope.credentialsFilePath(home: home))
        }
        tokenFileMonitor.setClaudeCredentialFiles(
            main: URL(fileURLWithPath: main.credentialsFilePath(home: home)),
            includeDesktopConfig: main.includesClaudeDesktop,
            extras: extras
        )
        sessionStore.setRoots(accountsStore.records.map { record in
            ClaudeConfigRoot(account: record.id, scope: record.scope, home: home)
        })
    }

    /// Points the file watcher and History at what each provider's source
    /// names: its login files and its transcript folders. Runs at launch,
    /// before anything reads History, and again whenever a provider's store
    /// comes or goes.
    private func observeProviderSources() {
        providersStore.$stores
            .receive(on: RunLoop.main)
            // `$stores` fires before the new set is stored; the hop to the
            // run loop reads it once it is.
            .sink { [weak self] _ in self?.applyProviderSources() }
            .store(in: &cancellables)
        applyProviderSources()
    }

    private func applyProviderSources() {
        let stores = providersStore.orderedStores
        tokenFileMonitor.setProviderFiles(Dictionary(
            stores.map { ($0.descriptor.id, $0.watchedPaths) },
            uniquingKeysWith: { first, _ in first }
        ))
        ProviderTranscriptSources.shared.update(stores.compactMap { $0.transcriptSource })
    }

    /// The wake refresh of every other provider, one after the other.
    private func refreshProviderStoresIfStale() async {
        for store in providersStore.orderedStores {
            await store.refreshIfStale()
        }
    }

    /// Gives a provider's store the settings it consumes, once: at launch
    /// for every store there, later for a store registered at run time.
    private func configureProviderStore(_ store: ProviderUsageStore) {
        guard configuredProviderStores.insert(store.descriptor.id).inserted else { return }
        store.proxyConfig = settingsStore.proxyConfig
        store.pacingMargin = settingsStore.pacingMargin
        store.pacingSchedule = settingsStore.pacingSchedule
        store.refreshIntervalSeconds = TimeInterval(settingsStore.refreshInterval)
        store.notifTogglesProvider = { [weak self] in self?.makeNotificationToggles() }
    }

    /// Every provider but Claude and Codex follows its switch
    /// (`SettingsStore.isProviderEnabled`); Codex keeps its own sink on
    /// `codexEnabled`.
    private func applyOtherProvidersEnabled() {
        guard settingsStore.hasCompletedOnboarding else { return }
        for store in providersStore.orderedStores where store.descriptor.id != .codex {
            configureProviderStore(store)
            store.setEnabled(settingsStore.isProviderEnabled(store.descriptor.id), thresholds: themeStore.thresholds)
        }
    }

    private func observeRuntimeProviders() {
        // A store registered later (a custom source just added), or one gone.
        providersStore.$stores
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] stores in
                guard let self else { return }
                self.configuredProviderStores.formIntersection(stores.keys)
                self.applyOtherProvidersEnabled()
            }
            .store(in: &cancellables)
        settingsStore.$otherProvidersEnabled
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyOtherProvidersEnabled() }
            .store(in: &cancellables)
        customSourcesStore.sourceRemoved
            .sink { [weak self] id in self?.settingsStore.purgeProvider(id) }
            .store(in: &cancellables)
    }

    private func bootstrapRefresh() {
        forEachProviderStore(configureProviderStore)
        codexStore.setEnabled(settingsStore.codexEnabled, thresholds: themeStore.thresholds)
        applyOtherProvidersEnabled()
        observeRuntimeProviders()
        customSourcesStore.start()
        usageStore.proxyConfig = settingsStore.proxyConfig
        usageStore.pacingMargin = settingsStore.pacingMargin
        usageStore.pacingSchedule = settingsStore.pacingSchedule
        usageStore.refreshIntervalSeconds = TimeInterval(settingsStore.refreshInterval)
        usageStore.notifTogglesProvider = { [weak self] in self?.makeNotificationToggles(for: .main) }
        vendorStatusStore.notifTogglesProvider = { [weak self] in self?.makeNotificationToggles() }
        vendorStatusStore.healthyPollInterval = TimeInterval(settingsStore.statusPollInterval)
        usageStore.reloadConfig(thresholds: themeStore.thresholds)
        if settingsStore.claudeEnabled {
            usageStore.startAutoRefresh(thresholds: themeStore.thresholds)
        }
        accountsStore.configureStore = { [weak self] store, record, index, count in
            self?.configureAccountStore(store, record: record, index: index, count: count)
        }
        accountsStore.configureAll()
        themeStore.syncToSharedFile()

        // Monitor token files (credentials + config.json) for changes, in the
        // folders the accounts actually read.
        applyClaudeSources()
        tokenFileMonitor.startMonitoring()
        tokenFileMonitor.tokenChanged
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                guard let self else { return }
                self.usageStore.handleTokenChange()
                Task { await self.usageStore.refresh(force: true) }
            }
            .store(in: &cancellables)

        tokenFileMonitor.accountTokenChanged
            .receive(on: RunLoop.main)
            .sink { [weak self] id in
                guard let self, self.settingsStore.claudeEnabled,
                      let record = self.accountsStore.record(for: id), !record.isPaused,
                      let store = self.accountsStore.usageStore(for: id) else { return }
                store.handleTokenChange()
                Task { await store.refresh(force: true) }
            }
            .store(in: &cancellables)

        tokenFileMonitor.providerAuthChanged
            .receive(on: RunLoop.main)
            .sink { [weak self] id in
                guard let store = self?.providersStore.store(for: id) else { return }
                store.handleAuthChange()
                Task { await store.refresh(force: true) }
            }
            .store(in: &cancellables)

        // Refresh after wake from sleep
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                async let claude: Void = self.usageStore.refreshIfStale()
                async let providers: Void = self.refreshProviderStoresIfStale()
                _ = await (claude, providers)
                guard self.settingsStore.claudeEnabled else { return }
                for id in self.accountsStore.activeAccountIDs where !id.isMain {
                    await self.accountsStore.usageStore(for: id)?.refreshIfStale()
                }
            }
        }

        if settingsStore.outageMonitoringEnabled && settingsStore.claudeEnabled {
            vendorStatusStore.start()
        }
    }

    /// An added account's store, set up like the main one. It stays idle,
    /// showing its cached numbers, while Claude is off or the account is
    /// paused, and reads no credential then. Running accounts start apart:
    /// the first fetch waits five seconds per position, and the refresh
    /// loops are spread across one interval, so N accounts never hit the
    /// usage endpoint in the same second.
    private func configureAccountStore(_ store: UsageStore, record: ClaudeAccountRecord, index: Int, count: Int) {
        store.proxyConfig = settingsStore.proxyConfig
        store.pacingMargin = settingsStore.pacingMargin
        store.pacingSchedule = settingsStore.pacingSchedule
        store.refreshIntervalSeconds = TimeInterval(settingsStore.refreshInterval)
        // The account's alerts follow the app's settings and its own switch.
        let id = record.id
        store.notifTogglesProvider = { [weak self] in self?.makeNotificationToggles(for: id) }

        // The last numbers show at once, whatever happens next: a running
        // account's first fetch waits its turn below, and a login that is
        // refused then keeps them on screen, dated, rather than a blank 0%.
        if store.lastUsage == nil { store.loadCached() }
        guard settingsStore.claudeEnabled, !record.isPaused else {
            store.stopAutoRefresh()
            store.loadCached()
            return
        }
        let thresholds = themeStore.thresholds
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Double(index) * 5))
            guard let self, self.settingsStore.claudeEnabled,
                  let current = self.accountsStore.record(for: id), !current.isPaused,
                  self.accountsStore.usageStore(for: id) === store else { return }
            store.reloadConfig(thresholds: thresholds)
        }
        let spread = Double(index) * Double(settingsStore.refreshInterval) / Double(max(count, 1))
        store.startAutoRefresh(interval: 600 + spread, thresholds: thresholds)
    }

    /// What one Claude account's store alerts with: the shared bundle, muted
    /// for Claude when the user switched that account's alerts off in
    /// Settings > Notifications.
    private func makeNotificationToggles(for account: AccountID) -> NotificationToggles {
        makeNotificationToggles().scoped(
            to: accountsStore.record(for: account),
            tracksSeveralAccounts: accountsStore.tracksMultipleAccounts
        )
    }

    /// Single source of truth for the notification-toggle bundle, shared by the
    /// usage store and the vendor-status store so they always agree.
    private func makeNotificationToggles() -> NotificationToggles {
        NotificationToggles(
            masterEnabled: settingsStore.notificationsEnabled,
            claudeEnabled: settingsStore.notification.claudeEnabled,
            trackFiveHour: settingsStore.notifTrackFiveHour,
            trackWeekly: settingsStore.notifTrackWeekly,
            trackSonnet: settingsStore.notifTrackSonnet,
            trackFable: settingsStore.notifTrackFable,
            sendRecovery: settingsStore.notifSendRecovery,
            pacingHot: settingsStore.notifPacingHot,
            pacingWarning: settingsStore.notifPacingWarning,
            resetReminderSession: settingsStore.notifResetReminderSession,
            resetReminderWeekly: settingsStore.notifResetReminderWeekly,
            resetReminderSessionOffsetMinutes: settingsStore.notifResetReminderSessionOffset,
            resetReminderWeeklyOffsetMinutes: settingsStore.notifResetReminderWeeklyOffset,
            extraCredits: settingsStore.notifExtraCredits,
            tokenExpired: settingsStore.notifTokenExpired,
            smartColorEnabled: settingsStore.smartColorEnabled,
            smartColorProfile: settingsStore.smartColorProfile,
            pacingMargin: Double(settingsStore.pacingMargin),
            thresholds: themeStore.thresholds,
            vendorDegraded: settingsStore.notifVendorDegraded,
            vendorRestored: settingsStore.notifVendorRestored,
            codex: settingsStore.notification.codexToggles,
            providers: settingsStore.notification.otherProviderToggles()
        )
    }

    private func observeOnboardingForRefresh() {
        settingsStore.$hasCompletedOnboarding
            .removeDuplicates()
            .filter { $0 }
            .first()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.bootstrapRefresh()
            }
            .store(in: &cancellables)
    }

    private func observeDashboardRequest() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDashboardRequest(_:)),
            name: .openDashboard,
            object: nil
        )
    }

    private func observeAppActivation() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(appDidActivate),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
    }

    @objc private func appDidActivate(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == Bundle.main.bundleIdentifier else { return }
        WidgetReloader.scheduleReload(delay: 0.1)
    }

    @objc private func handleDashboardRequest(_ notification: Notification) {
        showDashboard()

        if let section = notification.userInfo?["section"] as? String,
           let target = NavigationTarget.parse(section) {
            let payload: String
            if let sub = target.settingsSection {
                payload = "settings.\(sub.rawValue)"
            } else {
                payload = target.space.rawValue
            }
            NotificationCenter.default.post(name: .navigateToSection, object: nil, userInfo: ["section": payload])
        }
    }

    // MARK: - Menu Bar Icon

    private func updateMenuBarIcon() {
        // See `menuBarRepaintDeferred`: repainting resizes the item, and the
        // open popover is anchored to it.
        guard !popover.isShown else {
            menuBarRepaintDeferred = true
            return
        }
        let data = MenuBarRenderer.RenderData.live(
            usage: usageStore, theme: themeStore, settings: settingsStore, vendor: vendorStatusStore,
            providers: providersStore, accounts: accountsStore
        )
        statusItem.button?.image = MenuBarRenderer.render(data)
        // The bar marks accounts by colour only; hovering it names every
        // account it marks, in full and in the bar's order, and the providers
        // it marks once there are two of them. During an outage
        // it also says when the next check is, which the bar no longer
        // counts down.
        let toolTip = MenuBarRenderer.toolTip(data)
        if statusItem.button?.toolTip != toolTip { statusItem.button?.toolTip = toolTip }
    }

    // MARK: - Click handling

    @objc private func statusBarClicked() {
        // Right-click or control-click routes to the contextual menu so users
        // get quick access to the most common actions (refresh, variant
        // switching, settings shortcuts, quit) without opening the popover.
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp
            || (event.type == .leftMouseUp && event.modifierFlags.contains(.control)) {
            showContextMenu()
            return
        }
        togglePopover()
    }

    // MARK: - Context menu (right-click)

    private func showContextMenu() {
        guard let button = statusItem.button else { return }
        let menu = buildContextMenu()
        // Temporarily attach + popUp + detach so the menu appears anchored
        // under the status item button without hijacking left-click.
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        // Actions
        let refresh = NSMenuItem(
            title: String(localized: "contextmenu.refresh"),
            action: #selector(contextRefresh),
            keyEquivalent: "r"
        )
        refresh.target = self
        refresh.isEnabled = !usageStore.isLoading
        menu.addItem(refresh)

        let openDashboard = NSMenuItem(
            title: String(localized: "contextmenu.open"),
            action: #selector(contextOpenDashboard),
            keyEquivalent: ""
        )
        openDashboard.target = self
        menu.addItem(openDashboard)

        menu.addItem(.separator())

        // Popover template submenu (built-ins + user-saved compositions).
        // Applying one replaces the current composition, same as the editor.
        let templateItem = NSMenuItem(
            title: String(localized: "contextmenu.template"),
            action: nil,
            keyEquivalent: ""
        )
        let templateSub = NSMenu()
        for template in PopoverBuiltinTemplate.allCases {
            let item = NSMenuItem(
                title: template.localizedName,
                action: #selector(contextApplyTemplate(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = "builtin:\(template.rawValue)"
            templateSub.addItem(item)
        }
        if !settingsStore.popoverUserTemplates.isEmpty {
            templateSub.addItem(.separator())
            for template in settingsStore.popoverUserTemplates {
                let item = NSMenuItem(
                    title: template.name,
                    action: #selector(contextApplyTemplate(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = "user:\(template.id.uuidString)"
                templateSub.addItem(item)
            }
        }
        templateItem.submenu = templateSub
        menu.addItem(templateItem)

        // Watchers toggle
        let watchersLabel = settingsStore.overlayEnabled
            ? String(localized: "contextmenu.watchers.disable")
            : String(localized: "contextmenu.watchers.enable")
        let watchers = NSMenuItem(
            title: watchersLabel,
            action: #selector(contextToggleWatchers),
            keyEquivalent: ""
        )
        watchers.target = self
        watchers.state = settingsStore.overlayEnabled ? .on : .off
        menu.addItem(watchers)

        menu.addItem(.separator())

        // Studio submenu (direct surface shortcuts)
        let studioItem = NSMenuItem(
            title: String(localized: "sidebar.studio"),
            action: nil,
            keyEquivalent: ""
        )
        let studioSub = NSMenu()
        for surface in StudioSection.allCases {
            let item = NSMenuItem(
                title: surface.label,
                action: #selector(contextOpenSection(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = "studio.\(surface.rawValue)"
            studioSub.addItem(item)
        }
        studioItem.submenu = studioSub
        menu.addItem(studioItem)

        // Settings submenu (direct section shortcuts)
        let settingsItem = NSMenuItem(
            title: String(localized: "contextmenu.settings"),
            action: nil,
            keyEquivalent: ""
        )
        let settingsSub = NSMenu()
        for section in SettingsSection.allCases {
            let item = NSMenuItem(
                title: section.label,
                action: #selector(contextOpenSection(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = "settings.\(section.rawValue)"
            settingsSub.addItem(item)
        }
        settingsItem.submenu = settingsSub
        menu.addItem(settingsItem)

        let updates = NSMenuItem(
            title: String(localized: "contextmenu.updates"),
            action: #selector(contextCheckUpdates),
            keyEquivalent: ""
        )
        updates.target = self
        menu.addItem(updates)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: String(localized: "menubar.quit"),
            action: #selector(contextQuit),
            keyEquivalent: "q"
        )
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    @objc private func contextRefresh() {
        Task { await usageStore.refresh(force: true) }
        forEachProviderStore { store in
            Task { await store.refresh(force: true) }
        }
        // Every running added account too: the bar shows them all.
        guard settingsStore.claudeEnabled else { return }
        for store in accountsStore.runningExtraStores {
            Task { await store.refresh(force: true) }
        }
    }

    @objc private func contextOpenDashboard() {
        showDashboard()
    }

    @objc private func contextApplyTemplate(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        if raw.hasPrefix("builtin:"),
           let template = PopoverBuiltinTemplate(rawValue: String(raw.dropFirst("builtin:".count))) {
            settingsStore.popoverComposition = template.composition
        } else if raw.hasPrefix("user:"),
                  let id = UUID(uuidString: String(raw.dropFirst("user:".count))),
                  let template = settingsStore.popoverUserTemplates.first(where: { $0.id == id }) {
            settingsStore.popoverComposition = template.composition
        }
    }

    @objc private func contextToggleWatchers() {
        settingsStore.overlayEnabled.toggle()
    }

    @objc private func contextOpenSection(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        showDashboard()
        NotificationCenter.default.post(
            name: .navigateToSection,
            object: nil,
            userInfo: ["section": raw]
        )
    }

    @objc private func contextCheckUpdates() {
        updateStore.checkForUpdates()
    }

    @objc private func contextQuit() {
        NSApp.terminate(nil)
    }

    /// A menu bar repaint that arrived while the popover was open.
    ///
    /// The popover anchors to the status item button, and the button sizes
    /// itself to its image: repaint it with different content and the item
    /// changes width, which drags the popover sideways to stay centred on its
    /// new anchor. Switching provider from inside the popover does exactly
    /// that. So the repaint waits instead.
    ///
    /// Waiting rather than pinning `statusItem.length`: setting an explicit
    /// length is itself a resize, so pinning made the item grow on open and
    /// shrink again on close even when nothing had changed.
    private var menuBarRepaintDeferred = false

    private func resumeMenuBarUpdates() {
        guard menuBarRepaintDeferred else { return }
        menuBarRepaintDeferred = false
        updateMenuBarIcon()
    }

    private func togglePopover() {
        if popover.isShown {
            dismissPopover()
        } else {
            guard let button = statusItem.button else { return }
            // Capture the app we're opening over BEFORE we steal focus, so the
            // resign handler can tell "focus returned here" (spurious fullscreen
            // menu-bar hide) from "user switched to a different app".
            popoverOriginAppPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            installPopoverContent()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
            stylePopoverWindow()
            startPopoverDismissMonitors()
        }
    }

    /// Post-show fixes for the popover's own window. Runs on the next runloop
    /// turn because the NSPopover window isn't attached synchronously after show.
    private func stylePopoverWindow() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let popoverWindow = self.popover.contentViewController?.view.window else { return }

            // Fullscreen fix: a menu-bar popover opened over a fullscreen-app
            // Space is created on the default Space, so the cursor over the
            // visible popover reads as "outside" and the .transient behaviour
            // dismisses it on the first mouse move. Let the popover window join
            // the active (fullscreen) Space so the cursor registers as inside.
            popoverWindow.collectionBehavior.insert(.canJoinAllSpaces)
            popoverWindow.collectionBehavior.insert(.fullScreenAuxiliary)

            // Arrow-colour fix: on macOS 26 the NSPopoverFrame draws its arrow
            // with a translucent (glass) material while our content is opaque,
            // so the bare arrow shows through. There is no NSVisualEffectView to
            // tint; paint an opaque backing on the frame view itself (which is
            // clipped to the popover shape, arrow included) below the content.
            if let frameView = self.popover.contentViewController?.view.superview {
                // Idempotent: NSPopover reuses the same frame view across opens,
                // so drop any tint left by a previous open before adding a new one
                // (otherwise one NSView + layer leaks per open).
                let tintID = NSUserInterfaceItemIdentifier("popoverArrowTint")
                frameView.subviews
                    .filter { $0.identifier == tintID }
                    .forEach { $0.removeFromSuperview() }
                let tint = NSView(frame: frameView.bounds)
                tint.identifier = tintID
                tint.autoresizingMask = [.width, .height]
                tint.wantsLayer = true
                tint.layer?.backgroundColor = Self.popoverBackgroundColor.cgColor
                frameView.addSubview(tint, positioned: .below, relativeTo: frameView.subviews.first)
            }
        }
    }

    /// Opaque dark shared with the popover content (see ComposablePopoverView).
    private static let popoverBackgroundColor = NSColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1)

    /// The dashboard's opening size. Wide enough for two glance cards side by
    /// side, tall enough that History fits without scrolling, and never taller
    /// than the screen it opens on.
    static func defaultMainSize() -> NSSize {
        let wanted = NSSize(width: 940, height: 784)
        guard let visible = NSScreen.main?.visibleFrame else { return wanted }
        return NSSize(
            width: min(wanted.width, visible.width - 40),
            height: min(wanted.height, visible.height - 40)
        )
    }

    func showDashboard() {
        dismissPopover()

        // Promote to a regular app (Dock icon + app menu) while the dashboard
        // is open so it feels like a real window; windowShouldClose drops back
        // to .accessory (menu-bar-only) when the window is closed, so the Dock
        // icon is only present while the window actually is.
        NSApp.setActivationPolicy(.regular)

        if let window = dashboardWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let appView = MainAppView()
            .environmentObject(usageStore)
            .environmentObject(codexStore)
            .environmentObject(providersStore)
            .environmentObject(themeStore)
            .environmentObject(settingsStore)
            .environmentObject(updateStore)
            .environmentObject(sessionStore)
            .environmentObject(vendorStatusStore)
            .environmentObject(accountsStore)
            .environmentObject(customSourcesStore)

        let isOnboarding = !settingsStore.hasCompletedOnboarding
        let onboardingSize = NSSize(
            width: DS.Layout.onboardingWindow.width,
            height: DS.Layout.onboardingWindow.height
        )
        // 700 was a round number, not a measured one, and History has grown
        // cards since: it was the one view that scrolled at the default size.
        // Clamped to the screen so this is never worse than 700 on a small
        // display, only better on a large one.
        let size = isOnboarding ? onboardingSize : Self.defaultMainSize()
        var styleMask: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
        if !isOnboarding { styleMask.insert(.resizable) }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        // The window is drawn for a dark appearance only: on a Mac in light
        // mode, its materials, menus and system greys turned light behind
        // white text.
        window.appearance = NSAppearance(named: .darkAqua)
        window.hasShadow = true
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // Keep drag limited to the titlebar area in dashboard mode. With
        // this on for the dashboard, clicking + holding on any padding /
        // empty space in the sidebar, the settings panels, or the popover
        // editor would drag the whole window by accident. For onboarding,
        // the user has a fixed-size panel without a sidebar - we let them
        // drag from anywhere on the background so the window doesn't feel
        // stuck behind the titlebar strip.
        window.isMovableByWindowBackground = isOnboarding
        window.delegate = self

        let hostingController = NSHostingController(rootView: appView)
        hostingController.sizingOptions = []
        window.contentViewController = hostingController
        window.setContentSize(size)
        window.center()

        if isOnboarding {
            window.minSize = size
            window.maxSize = size
        } else {
            window.minSize = NSSize(width: 600, height: 440)
            window.contentMinSize = NSSize(width: 600, height: 440)
            window.setFrameAutosaveName("TokenEaterMain")
        }

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.dashboardWindow = window
        observeOnboardingCompletion()
    }

    /// Observe onboarding state in BOTH directions so the NSWindow stays
    /// in sync with what the SwiftUI view is rendering. Without this, the
    /// "replay onboarding" path leaves the window at the dashboard size
    /// (940x700) while the SwiftUI body switches to onboardingContent,
    /// producing the empty-margin ghost effect.
    private func observeOnboardingCompletion() {
        settingsStore.$hasCompletedOnboarding
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] completed in
                if completed {
                    self?.transitionToMainWindow()
                } else {
                    self?.transitionToOnboardingWindow()
                }
            }
            .store(in: &cancellables)
    }

    private func transitionToMainWindow() {
        guard let window = dashboardWindow else { return }
        window.styleMask.insert(.resizable)
        window.contentMinSize = NSSize(width: 600, height: 440)
        window.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        window.minSize = NSSize(width: 600, height: 440)
        window.isMovableByWindowBackground = false
        window.setFrameAutosaveName("TokenEaterMain")
        let mainSize = Self.defaultMainSize()
        window.setContentSize(mainSize)
        window.center()
    }

    /// Inverse of `transitionToMainWindow`: shrink the dashboard window
    /// back to the onboarding size when the user resets onboarding from
    /// Settings.
    private func transitionToOnboardingWindow() {
        guard let window = dashboardWindow else { return }
        window.styleMask.remove(.resizable)
        let onboardingSize = NSSize(
            width: DS.Layout.onboardingWindow.width,
            height: DS.Layout.onboardingWindow.height
        )
        window.contentMinSize = onboardingSize
        window.contentMaxSize = onboardingSize
        window.minSize = onboardingSize
        window.isMovableByWindowBackground = true
        window.setFrameAutosaveName("")
        window.setContentSize(onboardingSize)
        window.center()
    }

    // MARK: - Event Monitor

    private func startPopoverDismissMonitors() {
        // Click into another app closes the popover.
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.dismissPopover()
        }
        // Escape closes it. A key event is delivered to our own app, so it never
        // reaches the global monitor above - a local monitor is required.
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard event.keyCode == 53 else { return event }   // 53 = Escape
            self?.dismissPopover()
            return nil
        }
        // App deactivation (Cmd-Tab, clicking another app) and Space changes
        // close it too, restoring the dismissal .transient gave us for free
        // before we switched to .applicationDefined for the fullscreen fix.
        //
        // Fullscreen trap: over a fullscreen Space the menu bar auto-hides as
        // soon as the cursor leaves it, and that hide resigns our app active -
        // a spurious deactivation, not a real app switch. It fired on the first
        // mouse move and closed the popover (confirmed via instrumentation:
        // SHOWN -> didResignActive on cursor move). Guard on the menu bar being
        // visible: a genuine Cmd-Tab in windowed mode keeps it visible (still
        // dismisses), while the fullscreen auto-hide leaves it hidden (skip).
        // A real Cmd-Tab away in fullscreen still dismisses via the Space-change
        // observer below. Deferred one runloop so the menu bar state has
        // settled by the time we read it.
        appDeactivateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Deferred one runloop so `frontmostApplication` reflects who is
            // active AFTER the switch, not us mid-resign.
            DispatchQueue.main.async {
                guard let self else { return }
                let nowFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
                // Focus returned to the app we opened over -> the fullscreen
                // menu-bar auto-hide resigned us spuriously; keep the popover.
                // A genuinely different app now front means a real switch.
                if let nowFront, nowFront != self.popoverOriginAppPID {
                    self.dismissPopover()
                }
            }
        }
        spaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.dismissPopover()
        }
    }

    /// Close the popover and tear down every dismissal monitor/observer.
    private func dismissPopover() {
        popover.performClose(nil)
        popover.contentViewController = nil
        stopPopoverDismissMonitors()
    }

    private func stopPopoverDismissMonitors() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
        if let observer = appDeactivateObserver {
            NotificationCenter.default.removeObserver(observer)
            appDeactivateObserver = nil
        }
        if let observer = spaceChangeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            spaceChangeObserver = nil
        }
    }
}

// MARK: - NSWindowDelegate

extension StatusBarController: NSWindowDelegate {
    nonisolated func windowShouldClose(_ sender: NSWindow) -> Bool {
        MainActor.assumeIsolated {
            if !self.settingsStore.hasCompletedOnboarding {
                // User closed during onboarding: quit rather than sit
                // half-onboarded and unconnected in the menu bar.
                NSApp.terminate(nil)
                return
            }
            sender.contentViewController = nil
            sender.orderOut(nil)
            self.dashboardWindow = nil
            // Closing the dashboard (not quitting) returns the app to
            // menu-bar-only: drop the Dock icon + app menu.
            NSApp.setActivationPolicy(.accessory)
        }
        return false
    }

    /// Hard-clamp the resize so AppKit can't honor a frame smaller than our
    /// declared min, even if `setFrameAutosaveName` restored a stale frame
    /// or the user drags the resize grip past the floor. Belt-and-braces
    /// for the `minSize` / `contentMinSize` properties.
    nonisolated func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(
            width: max(frameSize.width, 600),
            height: max(frameSize.height, 440)
        )
    }
}

// MARK: - Notification

extension Notification.Name {
    static let openDashboard = Notification.Name("openDashboard")
    static let navigateToSection = Notification.Name("navigateToSection")
}
