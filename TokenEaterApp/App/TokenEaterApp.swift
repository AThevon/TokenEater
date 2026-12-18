import SwiftUI
import AppKit
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate {
    var historyWidgetStore: HistoryWidgetStore!
    var providersStore: ProvidersStore!
    var usageStore: UsageStore!
    var themeStore: ThemeStore!
    var settingsStore: SettingsStore!
    var updateStore: UpdateStore!
    var sessionStore: SessionStore!
    var vendorStatusStore: VendorStatusStore!
    var accountsStore: AccountsStore!
    var customSourcesStore: CustomSourcesStore!

    private var statusBarController: StatusBarController?
    private var overlayWindowController: OverlayWindowController?
    private var monitorCancellable: AnyCancellable?
    private var cancellables = Set<AnyCancellable>()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        NotificationCenter.default.post(name: .openDashboard, object: nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Clean up the v4.x LaunchAgent helper on first launch after upgrade.
        // Idempotent + gated by a UserDefaults flag, so this is effectively a
        // no-op for fresh installs and for subsequent launches of upgraded users.
        LegacyHelperCleanupService().runIfNeeded()

        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )

        statusBarController = StatusBarController(
            usageStore: usageStore,
            providersStore: providersStore,
            themeStore: themeStore,
            settingsStore: settingsStore,
            updateStore: updateStore,
            sessionStore: sessionStore,
            vendorStatusStore: vendorStatusStore,
            accountsStore: accountsStore,
            customSourcesStore: customSourcesStore
        )
        // Apply persisted watcher scan settings before the first tick uses them.
        sessionStore.setScanInterval(settingsStore.watcherScanInterval.seconds)
        sessionStore.setVisibility(settingsStore.watcherVisibility.seconds)
        overlayWindowController = OverlayWindowController(
            sessionStore: sessionStore,
            settingsStore: settingsStore
        )

        historyWidgetStore.start()
        // The sparkline sums every tracked account's transcripts; when the
        // main account's folder moves (#294) or an account comes or goes,
        // the next five-minute pass would be too late.
        Publishers.Merge(
            accountsStore.mainScopeChanged.map { _ in () },
            accountsStore.$records.map { $0.map(\.id) }.removeDuplicates().dropFirst().map { _ in () }
        )
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let store = self?.historyWidgetStore else { return }
                Task { @MainActor in await store.refresh() }
            }
            .store(in: &cancellables)

        updateStore.checkBrewMigration()
        updateStore.checkForUpdates()

        // The overlay and the keep-awake switch both need the session scan;
        // either one keeps it running without the other.
        monitorCancellable = settingsStore.overlay.$overlayEnabled
            .combineLatest(settingsStore.overlay.$watchersKeepAwake)
            .map { $0 || $1 }
            .removeDuplicates()
            .sink { [weak self] needed in
                guard let self else { return }
                if needed {
                    self.sessionStore.startMonitoring()
                } else {
                    self.sessionStore.stopMonitoring()
                }
            }

        settingsStore.overlay.$watchersKeepAwake
            .removeDuplicates()
            .sink { [weak self] enabled in
                self?.sessionStore.keepsMacAwake = enabled
            }
            .store(in: &cancellables)

        settingsStore.overlay.$watcherScanInterval
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] interval in
                self?.sessionStore.setScanInterval(interval.seconds)
            }
            .store(in: &cancellables)

        settingsStore.overlay.$watcherVisibility
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] visibility in
                self?.sessionStore.setVisibility(visibility.seconds)
            }
            .store(in: &cancellables)
    }
}

@main
struct TokenEaterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    private let historyWidgetStore: HistoryWidgetStore
    private let providersStore: ProvidersStore
    private let usageStore: UsageStore
    private let themeStore: ThemeStore
    private let settingsStore: SettingsStore
    private let updateStore: UpdateStore
    private let sessionStore: SessionStore
    private let vendorStatusStore: VendorStatusStore
    private let accountsStore: AccountsStore
    private let customSourcesStore: CustomSourcesStore

    init() {
        // NSRunningApplication only enumerates the current login session, so this
        // refuses a second launch by the same user without blocking a separate
        // macOS user's own instance (e.g. under Fast User Switching).
        if let bundleID = Bundle.main.bundleIdentifier {
            let currentPID = ProcessInfo.processInfo.processIdentifier
            if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first(where: { $0.processIdentifier != currentPID }) {
                existing.activate()
                exit(0)
            }
        }

        // Migrate v4.x sandbox-container UserDefaults into the real path BEFORE
        // any store is constructed - store inits read UserDefaults.standard, so
        // missing this step would make every upgrading user land on onboarding.
        LegacyHelperCleanupService().migratePrefsIfNeeded()
        // A build of the second-account prototype (#284) left a mode, menu
        // bar and popover kinds and an account list this build does not
        // have: read them into its terms before any store decodes them.
        PrototypeAccountMigration.run()

        self.historyWidgetStore = HistoryWidgetStore()
        // Every provider other than Claude, each read through its source.
        self.providersStore = ProvidersStore(codex: ProviderUsageStore(source: CodexUsageSource()))
        // The built-in providers after Codex, each off until the user turns
        // it on (`SettingsStore.isProviderEnabled`).
        providersStore.register(ProviderUsageStore(source: CopilotUsageSource()))
        providersStore.register(ProviderUsageStore(source: GeminiUsageSource()))
        // The user's own sources join the registry here, before
        // SettingsStore reads a mode, a section or a layout naming one.
        self.customSourcesStore = CustomSourcesStore(providersStore: providersStore)
        // The main account's store reads the folder the user chose for it,
        // `~/.claude` unless they chose another one (#294).
        let mainNotifications = NotificationService()
        let usageStore = UsageStore(
            tokenProvider: TokenProvider.forMainAccount(),
            notificationService: mainNotifications
        )
        self.usageStore = usageStore
        // The accounts index for the "Claude · Account" widget goes into
        // `shared.json`, next to the main account's numbers.
        let accountsStore = AccountsStore(
            mainStore: usageStore,
            indexFile: SharedFileService(),
            reloadAccountWidgets: { WidgetReloader.scheduleAccountReload() }
        )
        self.accountsStore = accountsStore
        // The main account's alerts keep their historical identifiers and
        // only name the account once a second one runs; the scope that knows
        // when exists once the account list does.
        mainNotifications.scope = accountsStore.notificationScope(for: .main)
        self.themeStore = ThemeStore()
        self.settingsStore = SettingsStore()
        self.updateStore = UpdateStore()
        self.sessionStore = SessionStore()
        self.vendorStatusStore = VendorStatusStore()

        NotificationService().setupDelegate()
        appDelegate.historyWidgetStore = historyWidgetStore
        appDelegate.providersStore = providersStore
        appDelegate.usageStore = usageStore
        appDelegate.themeStore = themeStore
        appDelegate.settingsStore = settingsStore
        appDelegate.updateStore = updateStore
        appDelegate.sessionStore = sessionStore
        appDelegate.vendorStatusStore = vendorStatusStore
        appDelegate.accountsStore = accountsStore
        appDelegate.customSourcesStore = customSourcesStore
    }

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

