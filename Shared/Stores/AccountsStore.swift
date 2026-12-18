import Foundation
import Combine

/// What the surfaces need to know about the tracked Claude accounts.
@MainActor
protocol AccountsStoreProtocol: AnyObject {
    /// Every tracked account, main first.
    var records: [ClaudeAccountRecord] { get }
    /// The main account and every added account that is not paused, in
    /// display order.
    var activeAccountIDs: [AccountID] { get }
    /// Two or more accounts, paused ones included. Turns the identity check on.
    var tracksMultipleAccounts: Bool { get }
    /// Two or more running accounts. Below that every surface looks exactly
    /// as it did before accounts existed.
    var showsAccountMarkers: Bool { get }
    func record(for id: AccountID) -> ClaudeAccountRecord?
    /// The store holding an account's usage. `.main` is the app's main store.
    func usageStore(for id: AccountID) -> UsageStore?
}

/// What an added account runs on.
@MainActor
final class AccountRuntime {
    let store: UsageStore
    /// Its own `shared-acct-<uuid>.json`, next to `shared.json`.
    let sharedFile: SharedFileServiceProtocol
    /// Its transcripts (`<dir>/projects`, then its extra History folders)
    /// and their own history cache. Nil only for runtimes built in tests
    /// without a folder.
    private(set) var history: ClaudeHistoryRoot?
    /// The folders the insights read, swapped when the user edits them and
    /// read off the main actor at each load.
    private let historyFolders: LockedURLs

    init(store: UsageStore, sharedFile: SharedFileServiceProtocol, history: ClaudeHistoryRoot? = nil) {
        self.store = store
        self.sharedFile = sharedFile
        self.history = history
        self.historyFolders = LockedURLs(history?.projectsURLs ?? [])
    }

    /// Points the account's History at another set of folders (an extra
    /// History folder added or removed). The insights read them from their
    /// next load, which happens at once if they were showing.
    func updateHistoryFolders(_ urls: [URL]) {
        guard let history, history.projectsURLs != urls else { return }
        self.history = ClaudeHistoryRoot(account: history.account, projectsURLs: urls, cacheURL: history.cacheURL)
        historyFolders.set(urls)
        if let builtInsights {
            let wasLoaded = builtInsights.hasLoaded
            builtInsights.invalidate()
            if wasLoaded { builtInsights.warmIfStale() }
        }
    }

    /// The 7-day insights behind its dashboard column (the tiles' backs),
    /// read from its own folders. Built on first use: an account whose
    /// column is never drawn never parses its history.
    var insights: MonitoringInsightsStore {
        if let builtInsights { return builtInsights }
        let built: MonitoringInsightsStore
        if let history {
            let folders = historyFolders
            built = MonitoringInsightsStore(service: SessionHistoryService(
                cacheURL: history.cacheURL,
                rootsProvider: { folders.get() }
            ))
        } else {
            built = MonitoringInsightsStore(service: CombinedSessionHistoryService(
                claudeRoots: { [] },
                isCodexEnabled: { false }
            ))
        }
        builtInsights = built
        return built
    }

    private var builtInsights: MonitoringInsightsStore?

    /// Stops everything the account runs, for good: its store, and the
    /// insights load if one was started.
    func retire() {
        store.retire()
        builtInsights?.invalidate()
    }
}

/// A list of folders shared between the main actor, which edits it, and the
/// History loads that read it from a background task.
final class LockedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL]

    init(_ urls: [URL]) { self.urls = urls }

    func get() -> [URL] {
        lock.lock(); defer { lock.unlock() }
        return urls
    }

    func set(_ urls: [URL]) {
        lock.lock(); defer { lock.unlock() }
        self.urls = urls
    }
}

/// Why an extra History folder was not added.
enum HistoryFolderAddResult: Equatable {
    case added(String)
    /// The account's own projects folder (or its config folder): History
    /// already reads it.
    case ownFolder
    case alreadyAdded
    /// Another tracked account reads it, as its own folder or an extra one:
    /// adding it here would count its sessions twice in All.
    case otherAccount(String)
}

/// Owns the tracked Claude accounts and one `UsageStore` per added account.
///
/// The main account keeps the app's existing `UsageStore`; this store only
/// adds to it. Nothing here scans for accounts or reads a credential: an
/// account exists because the user added it, and its store reads its token
/// when it is started. With a single account nothing is written and no
/// profile is fetched on the refresh path, so an install that never adds one
/// behaves exactly as before.
///
/// The added stores are not relayed through this store's `objectWillChange`:
/// a surface that shows one observes it directly, and the menu bar merges
/// them in `StatusBarController.observeStoreChanges`.
@MainActor
final class AccountsStore: ObservableObject, AccountsStoreProtocol {
    @Published private(set) var records: [ClaudeAccountRecord] {
        didSet {
            notificationLabels.update(records, home: home)
            publishWidgetIndex()
        }
    }
    /// Added accounts only, paused ones included (they keep their last
    /// numbers on screen in Settings).
    @Published private(set) var runtimes: [AccountID: AccountRuntime]

    let mainStore: UsageStore
    /// Emits after an account is removed and its own files are gone, for the
    /// caller to purge the layouts that pointed at it.
    let accountRemoved = PassthroughSubject<AccountID, Never>()
    /// Emits after the main account moved to another config folder, for the
    /// file watcher, History and the session scan to follow it (#294).
    let mainScopeChanged = PassthroughSubject<CredentialScope, Never>()
    /// Emits after an account's extra History folders changed, for History
    /// to reload and the main account's insights to read again.
    let historyFoldersChanged = PassthroughSubject<AccountID, Never>()

    /// Applies the app's settings to an added account's store and starts it,
    /// or only loads its cache when it must not run. Set by
    /// `StatusBarController`; `index` is the account's position (the main
    /// account is 0) and `count` the number of accounts, for staggering.
    var configureStore: ((UsageStore, ClaudeAccountRecord, _ index: Int, _ count: Int) -> Void)?

    /// Finds candidate folders for the add-account sheet and the main
    /// account's folder picker. Never called on its own.
    let scanner: ClaudeConfigDirScannerProtocol

    typealias ConnectTokenProviderFactory = @Sendable (CredentialScope) -> TokenProviderProtocol

    private let defaults: UserDefaults
    private let home: String
    private let makeRuntime: @MainActor (ClaudeAccountRecord) -> AccountRuntime
    /// What each account's alerts call it, readable from the notification
    /// services whatever thread they post from.
    private let notificationLabels: AccountNotificationLabels
    /// Clears a paused or removed account's alerts.
    private let notifications: NotificationServiceProtocol
    /// Builds the one-off provider `connect` reads a folder's login with.
    private let makeConnectTokenProvider: ConnectTokenProviderFactory
    /// Fetches the profile that identifies a login before it is added.
    private let apiClient: APIClientProtocol
    /// `shared.json`, where the account picker of the "Claude · Account"
    /// widget finds the accounts. Nil writes no index (tests that do not
    /// look at it).
    private let indexFile: SharedFileServiceProtocol?
    /// Asks WidgetKit to redraw the account widget after the index changed.
    private let reloadAccountWidgets: @MainActor () -> Void
    /// The index last written or found on disk, so an unchanged list costs
    /// no write and no reload.
    private var publishedIndex: [AccountIndexEntry]?

    init(
        mainStore: UsageStore,
        defaults: UserDefaults = .standard,
        home: String = ClaudeConfigDirResolver.realHome(),
        scanner: ClaudeConfigDirScannerProtocol? = nil,
        makeConnectTokenProvider: ConnectTokenProviderFactory? = nil,
        apiClient: APIClientProtocol = APIClient(),
        notifications: NotificationServiceProtocol? = nil,
        indexFile: SharedFileServiceProtocol? = nil,
        reloadAccountWidgets: @escaping @MainActor () -> Void = {},
        makeRuntime: (@MainActor (ClaudeAccountRecord) -> AccountRuntime)? = nil
    ) {
        let labels = AccountNotificationLabels()
        self.notificationLabels = labels
        self.mainStore = mainStore
        self.defaults = defaults
        self.home = home
        self.scanner = scanner ?? ClaudeConfigDirScanner(home: home)
        self.makeConnectTokenProvider = makeConnectTokenProvider ?? { TokenProvider(scope: $0, home: home) }
        self.apiClient = apiClient
        self.notifications = notifications ?? NotificationService()
        self.indexFile = indexFile
        self.reloadAccountWidgets = reloadAccountWidgets
        self.publishedIndex = indexFile?.accountsIndex
        let runtimeMaker = makeRuntime ?? { record in
            AccountsStore.liveRuntime(record, notificationScope: labels.scope(for: record.id))
        }
        self.makeRuntime = runtimeMaker
        let loaded = Self.loadRecords(from: defaults, home: home)
        labels.update(loaded, home: home)
        self.records = loaded
        var runtimes: [AccountID: AccountRuntime] = [:]
        for record in loaded where !record.id.isMain {
            runtimes[record.id] = runtimeMaker(record)
        }
        self.runtimes = runtimes

        mainStore.onIdentityDigest = { [weak self] digest in
            self?.captureMainDigest(digest)
        }
        installIdentityGates()
        // The index may predate this launch's list: written by a build with
        // other accounts, or wiped with the shared folder while the list
        // stayed in the defaults.
        publishWidgetIndex()
    }

    // MARK: - Reading

    nonisolated static func loadRecords(
        from defaults: UserDefaults,
        home: String = ClaudeConfigDirResolver.realHome()
    ) -> [ClaudeAccountRecord] {
        ClaudeAccountsStorage.load(from: defaults, home: home)
    }

    var mainRecord: ClaudeAccountRecord { records[0] }

    var activeAccountIDs: [AccountID] {
        records.filter { !$0.isPaused }.map(\.id)
    }

    var tracksMultipleAccounts: Bool { records.count >= 2 }

    var showsAccountMarkers: Bool { activeAccountIDs.count >= 2 }

    func record(for id: AccountID) -> ClaudeAccountRecord? {
        records.first { $0.id == id }
    }

    func usageStore(for id: AccountID) -> UsageStore? {
        id.isMain ? mainStore : runtimes[id]?.store
    }

    /// An added account's dashboard insights. Nil for the main account,
    /// whose insights `MainAppView` owns.
    func insightsStore(for id: AccountID) -> MonitoringInsightsStore? {
        id.isMain ? nil : runtimes[id]?.insights
    }

    /// Every Claude store, main first, then the added accounts in display
    /// order. What the settings sinks walk.
    var allStores: [UsageStore] {
        [mainStore] + records.dropFirst().compactMap { runtimes[$0.id]?.store }
    }

    // MARK: - Runtime

    /// The scope the account's alerts post under: its suffixed identifiers
    /// and thread, its name once two accounts run, its folder's login command.
    /// The main account's service takes it from here too, once this store
    /// exists.
    func notificationScope(for id: AccountID) -> NotificationScope {
        notificationLabels.scope(for: id)
    }

    /// The recipe for an added account: its own shared file (no migrations,
    /// no identity in it), its own folder-scoped token provider, its own
    /// pacing samples, notification state and alert identifiers. Its
    /// refreshes reload the account widget only, the one kind that can read
    /// its file.
    static func liveRuntime(_ record: ClaudeAccountRecord, notificationScope: NotificationScope) -> AccountRuntime {
        let file = SharedFileService(fileName: record.id.sharedFileName)
        let store = UsageStore(
            repository: UsageRepository(apiClient: APIClient(), sharedFileService: file),
            tokenProvider: TokenProvider(scope: record.scope),
            sharedFileService: file,
            notificationService: NotificationService(
                stateStore: UserDefaultsNotificationStateStore(keySuffix: record.id.storageSuffix),
                scope: notificationScope
            ),
            sessionSamplesKey: sessionSamplesKey(for: record.id),
            reloadWidgets: { WidgetReloader.scheduleAccountReload() }
        )
        let history = ClaudeHistoryRoot(record: record)
        return AccountRuntime(store: store, sharedFile: file, history: history)
    }

    static func sessionSamplesKey(for id: AccountID) -> String {
        "sessionPacingSamples" + id.storageSuffix
    }

    /// Hands every added account to `configureStore`, in display order.
    func configureAll() {
        let count = records.count
        for (index, record) in records.enumerated() where !record.id.isMain {
            guard let store = runtimes[record.id]?.store else { continue }
            configureStore?(store, record, index, count)
        }
    }

    /// The folders the tracked accounts read, normalized, the main account's
    /// default folder included. The scanner leaves them out.
    var trackedPaths: Set<String> {
        Set(records.map { record in
            ClaudeConfigDirResolver.normalize(
                record.configDir ?? ClaudeConfigDirResolver.defaultDirectory(home: home),
                home: home
            )
        })
    }

    // MARK: - Connecting

    /// Reads a folder's login once and identifies it, without adding
    /// anything. The only credential read of the whole add flow happens
    /// here: `/usr/bin/security` on the folder's exact service, then the
    /// folder's `.credentials.json`; Claude Desktop is never consulted. No
    /// usage is fetched before `commit`.
    ///
    /// `knownService` is the service the scanner found an item under, when it
    /// did; without it the folder is inspected first (attributes only).
    func connect(
        configDir: String,
        knownService: String? = nil,
        proxyConfig: ProxyConfig? = nil
    ) async -> AccountConnectResult {
        let folder = ClaudeConfigDirResolver.normalize(configDir, home: home)
        guard !isTracked(folder: folder) else { return .alreadyTracked }

        let login: IdentifiedLogin
        switch await identifyLogin(folder: folder, knownService: knownService, proxyConfig: proxyConfig) {
        case .refused(let refusal): return refusal
        case .identified(let identified): login = identified
        }

        // A second copy of the main account can only be refused if the main
        // account's identity is known. From two accounts it is pinned. With
        // one, the main account follows whatever login is active, so the one
        // in memory may be a cswap old: it is read again, here. When the main
        // account has a login but no answer comes for it (expired, 429,
        // network), the connection is refused rather than risk a duplicate
        // that would freeze the main account in a conflict.
        var mainDigest = tracksMultipleAccounts ? records[0].identityDigest : nil
        if mainDigest == nil {
            mainDigest = await mainStore.freshIdentityDigest()
        }
        if mainDigest == nil, await mainStore.detectTokenSource() {
            return .mainUnidentified
        }
        guard !isTracked(folder: folder) else { return .alreadyTracked }
        if mainDigest == login.digest {
            return .duplicate(of: records[0].summary)
        }
        if let owner = records.first(where: { $0.identityDigest == login.digest }) {
            return .duplicate(of: owner.summary)
        }

        return .ready(PendingAccount(
            configDir: folder,
            service: login.service,
            digest: login.digest,
            plan: login.plan,
            organizationName: login.organizationName,
            maskedEmail: login.maskedEmail,
            proposedName: ClaudeConfigDirResolver.proposedName(forConfigDir: folder, existing: records.map(\.name)),
            proposedColorHex: AccountPalette.nextColor(excluding: records.map(\.colorHex))
        ))
    }

    /// Adds a connected folder under the name and colour the user chose, and
    /// starts it. From here on two or more accounts are tracked, so every
    /// store checks its login before writing. Nil when the folder or its
    /// login got tracked in the meantime.
    @discardableResult
    func commit(_ pending: PendingAccount, name: String, colorHex: String) -> ClaudeAccountRecord? {
        guard !records.contains(where: { $0.identityDigest == pending.digest }) else { return nil }
        let record = ClaudeAccountRecord(
            id: .makeExtra(),
            configDir: pending.configDir,
            service: pending.service,
            name: AccountNameRules.sanitize(name, fallback: pending.proposedName),
            colorHex: AccountPalette.normalizedHex(colorHex) ?? pending.proposedColorHex,
            isPaused: false,
            notificationsEnabled: true,
            identityDigest: pending.digest,
            addedAt: Date()
        )
        guard add(record) else { return nil }
        return self.record(for: record.id)
    }

    /// A login read and identified for a folder.
    struct IdentifiedLogin: Sendable {
        let service: String
        let digest: String
        let plan: PlanType
        let organizationName: String?
        let maskedEmail: String?
    }

    enum LoginIdentification: Sendable {
        case identified(IdentifiedLogin)
        case refused(AccountConnectResult)
    }

    /// The read-then-profile step shared by `connect` and the main account's
    /// folder change. One `currentToken()` off the main thread, one profile
    /// call; the token goes no further than this function.
    func identifyLogin(
        folder: String,
        knownService: String?,
        proxyConfig: ProxyConfig?
    ) async -> LoginIdentification {
        let command = ClaudeConfigDirResolver.loginCommand(forConfigDir: folder, home: home)
        let service: String
        if let knownService {
            service = knownService
        } else {
            let scanner = self.scanner
            let inspected = await Task.detached(priority: .userInitiated) { scanner.inspect(path: folder) }.value
            service = inspected.matchedService
                ?? ClaudeConfigDirResolver.serviceCandidates(for: folder, home: home).first
                ?? ClaudeConfigDirResolver.service(forHashInput: folder)
        }

        let provider = makeConnectTokenProvider(.configDir(path: folder, service: service))
        let read = await Task.detached(priority: .userInitiated) {
            (token: provider.currentToken(), diagnostic: provider.tokenDiagnostic)
        }.value
        guard let token = read.token else {
            switch read.diagnostic.keychainFailure {
            case .accessDenied: return .refused(.accessDenied)
            case .timedOut: return .refused(.timedOut)
            default: return .refused(.noLogin(command: command))
            }
        }

        let profile: ProfileResponse
        do {
            profile = try await apiClient.fetchProfile(token: token, proxyConfig: proxyConfig)
        } catch let error as APIError {
            switch error {
            case .tokenExpired, .noToken: return .refused(.expired(command: command))
            default: return .refused(.network(error.localizedDescription))
            }
        } catch {
            return .refused(.network(error.localizedDescription))
        }

        return .identified(IdentifiedLogin(
            service: service,
            digest: ClaudeConfigDirResolver.identityDigest(
                accountUUID: profile.account.uuid,
                organizationUUID: profile.organization?.uuid
            ),
            plan: PlanType(from: profile.account, organization: profile.organization),
            organizationName: profile.organization?.name,
            maskedEmail: ClaudeConfigDirResolver.maskEmail(profile.account.email)
        ))
    }

    // MARK: - Changes

    /// Starts tracking an added account. Refused for the main id, an id
    /// already tracked, or a folder some account already reads.
    @discardableResult
    func add(_ record: ClaudeAccountRecord) -> Bool {
        guard !record.id.isMain,
              records.allSatisfy({ $0.id != record.id }),
              let dir = record.configDir,
              !isTracked(folder: dir) else { return false }
        var record = record
        record.configDir = ClaudeConfigDirResolver.normalize(dir, home: home)
        record.name = AccountNameRules.sanitize(record.name)
        record.colorHex = AccountPalette.normalizedHex(record.colorHex)
            ?? AccountPalette.nextColor(excluding: records.map(\.colorHex))
        let runtime = makeRuntime(record)
        records.append(record)
        runtimes[record.id] = runtime
        persist()
        installIdentityGates()
        configureStore?(runtime.store, record, records.count - 1, records.count)
        return true
    }

    /// Whether a folder is already read by a tracked account, the main one's
    /// default folder included.
    func isTracked(folder: String) -> Bool {
        let wanted = ClaudeConfigDirResolver.normalize(folder, home: home)
        return records.contains { record in
            let dir = record.configDir ?? ClaudeConfigDirResolver.defaultDirectory(home: home)
            return ClaudeConfigDirResolver.normalize(dir, home: home) == wanted
        }
    }

    /// Edits what the user owns on a record: its name, colour and
    /// notification switch (turning that off drops the account's pending
    /// reminders). The folder and the identity have their own
    /// paths (`setMainScope`, `acceptIdentity`) and are kept as they were.
    func update(_ id: AccountID, _ mutate: (inout ClaudeAccountRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let before = records[index]
        var next = before
        mutate(&next)
        next.configDir = before.configDir
        next.service = before.service
        next.identityDigest = before.identityDigest
        next.isPaused = before.isPaused
        next.extraHistoryDirs = before.extraHistoryDirs
        next.name = AccountNameRules.sanitize(next.name, fallback: before.name)
        next.colorHex = AccountPalette.normalizedHex(next.colorHex) ?? before.colorHex
        guard next != before else { return }
        records[index] = next
        persist()
        // Alerts switched off: a reminder already scheduled would still fire.
        if before.notificationsEnabled, !next.notificationsEnabled {
            notifications.purge(account: id, includingDelivered: false)
        }
    }

    // MARK: - History folders

    /// Adds a folder History reads for an account, on top of its own: the
    /// synced copy of another machine's `~/.claude/projects`. A Claude config
    /// folder (one holding `projects`) stands for its `projects` folder.
    /// Refused when it is the account's own folder, already listed, or read
    /// by another account. The folder need not exist yet: a missing one
    /// reads as empty until the sync brings it.
    @discardableResult
    func addHistoryFolder(_ path: String, for id: AccountID) -> HistoryFolderAddResult? {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return nil }
        let folder = Self.historyFolder(for: path, home: home)
        let record = records[index]
        let normalized = { (url: URL) in ClaudeConfigDirResolver.normalize(url.path, home: self.home) }
        if let own = record.historyProjectsURLs(home: home).first, normalized(own) == folder {
            return .ownFolder
        }
        if record.historyProjectsURLs(home: home).dropFirst().contains(where: { normalized($0) == folder }) {
            return .alreadyAdded
        }
        if let other = records.first(where: { other in
            other.id != id && other.historyProjectsURLs(home: home).contains { normalized($0) == folder }
        }) {
            return .otherAccount(other.name)
        }
        records[index].extraHistoryDirs.append(folder)
        historyFoldersDidChange(at: index)
        return .added(folder)
    }

    /// Stops reading an extra History folder for an account. Nothing on
    /// disk is touched.
    func removeHistoryFolder(_ path: String, for id: AccountID) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let folder = ClaudeConfigDirResolver.normalize(path, home: home)
        let before = records[index].extraHistoryDirs
        records[index].extraHistoryDirs.removeAll { ClaudeConfigDirResolver.normalize($0, home: home) == folder }
        guard records[index].extraHistoryDirs != before else { return }
        historyFoldersDidChange(at: index)
    }

    /// The folder History reads for a path the user picked: the path itself,
    /// normalized, or its `projects` folder when the pick is a Claude config
    /// folder (`~/.claude`, or the synced copy of one).
    nonisolated static func historyFolder(for path: String, home: String) -> String {
        let folder = ClaudeConfigDirResolver.normalize(path, home: home)
        var isDirectory: ObjCBool = false
        let projects = folder + "/projects"
        if URL(fileURLWithPath: folder).lastPathComponent != "projects",
           FileManager.default.fileExists(atPath: projects, isDirectory: &isDirectory),
           isDirectory.boolValue {
            return projects
        }
        return folder
    }

    private func historyFoldersDidChange(at index: Int) {
        persist()
        let record = records[index]
        runtimes[record.id]?.updateHistoryFolders(record.historyProjectsURLs(home: home))
        historyFoldersChanged.send(record.id)
    }

    /// Pauses or resumes an added account. A paused account makes no call
    /// and reads no credential; its last numbers stay, dated. The main
    /// account stops only with Claude itself.
    func setPaused(_ paused: Bool, for id: AccountID) {
        guard !id.isMain,
              let index = records.firstIndex(where: { $0.id == id }),
              records[index].isPaused != paused else { return }
        records[index].isPaused = paused
        persist()
        // A paused account is not refreshed, so nothing would ever move its
        // pending reset reminders again: they go now.
        if paused { notifications.purge(account: id, includingDelivered: false) }
        guard let store = runtimes[id]?.store else { return }
        if paused { store.stopAutoRefresh() }
        configureStore?(store, records[index], index, records.count)
    }

    /// Stops tracking an added account for good: its record, its store, its
    /// pacing samples, its shared file, its history cache and its alerts go. Claude Code's own login is
    /// never touched.
    func remove(_ id: AccountID) {
        guard !id.isMain, let index = records.firstIndex(where: { $0.id == id }) else { return }
        let runtime = runtimes[id]
        // Stopped for good before anything is purged: a refresh still out
        // would otherwise write the file, the samples or an alert back.
        runtime?.retire()
        records.remove(at: index)
        runtimes.removeValue(forKey: id)
        // Everything kept under the account's suffix in the app's defaults,
        // where `UsageStore` and the notification state live: its pacing
        // samples, its alert state, its own layouts.
        let standard = UserDefaults.standard
        for key in standard.dictionaryRepresentation().keys where key.hasSuffix(id.storageSuffix) {
            standard.removeObject(forKey: key)
        }
        if let url = runtime?.sharedFile.fileURL {
            try? FileManager.default.removeItem(at: url)
        }
        if let cache = runtime?.history?.cacheURL {
            try? FileManager.default.removeItem(at: cache)
        }
        notifications.purge(account: id, includingDelivered: true)
        persist()
        installIdentityGates()
        accountRemoved.send(id)
    }

    /// Points the main account at another config folder, or back at
    /// `~/.claude` with nil (#294). The previous login's numbers are dropped
    /// and its identity forgotten; the next refresh reads the new folder.
    /// Refused when an added account already reads that folder.
    ///
    /// The default folder is stored as nil, the 6.0 chain, unless its login
    /// lives under a suffixed service (someone who exports
    /// `CLAUDE_CONFIG_DIR=~/.claude`): then it is kept as a folder of its own.
    @discardableResult
    func setMainScope(configDir: String?, service: String?, identityDigest: String? = nil) -> Bool {
        var dir = configDir.map { ClaudeConfigDirResolver.normalize($0, home: home) }
        if let current = dir, ClaudeConfigDirResolver.isDefault(current, home: home),
           service == nil || service == ClaudeConfigDirResolver.baseService {
            dir = nil
        }
        // Nil is `~/.claude`, which an added account may read too.
        let readFolder = dir ?? ClaudeConfigDirResolver.normalize(
            ClaudeConfigDirResolver.defaultDirectory(home: home),
            home: home
        )
        guard !readByAdded(readFolder) else { return false }
        let resolvedService = dir.map { folder in
            (service?.isEmpty == false ? service : nil)
                ?? ClaudeConfigDirResolver.serviceCandidates(for: folder, home: home).first
                ?? ClaudeConfigDirResolver.service(forHashInput: folder)
        }
        var main = records[0]
        main.configDir = dir
        main.service = resolvedService
        main.identityDigest = identityDigest
        records[0] = main
        persist()
        let scope = main.scope
        mainStore.reconfigure(scope: scope)
        mainScopeChanged.send(scope)
        return true
    }

    /// Points the main account at a folder the user chose, or back at
    /// `~/.claude` with nil (#294), after the same checks as `connect`: the
    /// folder's login is read once and identified, and it is refused when an
    /// added account already reads that folder or that login. On success the
    /// store, the file watcher, History and the session scan follow it, and a
    /// name that was only the old folder's proposal follows too.
    func setMainConfigDir(
        _ path: String?,
        knownService: String? = nil,
        proxyConfig: ProxyConfig? = nil
    ) async -> MainFolderResult {
        let oldFolder = records[0].configDir
        guard let path else { return await moveMainToDefaultChain(from: oldFolder, proxyConfig: proxyConfig) }

        let folder = ClaudeConfigDirResolver.normalize(path, home: home)
        guard !readByAdded(folder) else { return .refused(.alreadyTracked) }

        var service = knownService
        if service == nil {
            let scanner = self.scanner
            service = await Task.detached(priority: .userInitiated) { scanner.inspect(path: folder) }.value.matchedService
        }
        // `~/.claude` with its login under the base service is the default
        // chain itself, Claude Desktop included: no folder scope for it.
        if ClaudeConfigDirResolver.isDefault(folder, home: home),
           service == nil || service == ClaudeConfigDirResolver.baseService {
            return await moveMainToDefaultChain(from: oldFolder, proxyConfig: proxyConfig)
        }
        if folder == oldFolder, service == records[0].service {
            return .moved(records[0].scope)
        }

        let login: IdentifiedLogin
        switch await identifyLogin(folder: folder, knownService: service, proxyConfig: proxyConfig) {
        case .refused(let refusal): return .refused(refusal)
        case .identified(let identified): login = identified
        }
        if let owner = records.dropFirst().first(where: { $0.identityDigest == login.digest }) {
            return .refused(.duplicate(of: owner.summary))
        }
        guard setMainScope(configDir: folder, service: login.service, identityDigest: login.digest) else {
            return .refused(.alreadyTracked)
        }
        reproposeMainName(from: oldFolder)
        return .moved(records[0].scope)
    }

    /// Back to `~/.claude` and the default chain. Refused like any other
    /// folder when an added account already reads `~/.claude`, or, once
    /// several accounts are tracked, when the login there is one of them.
    /// That login is read the way `connect` reads a folder's: the base
    /// service and `~/.claude/.credentials.json`, never Claude Desktop, so
    /// it costs no prompt. No login there is no duplicate: the move goes on.
    private func moveMainToDefaultChain(
        from oldFolder: String?,
        proxyConfig: ProxyConfig?
    ) async -> MainFolderResult {
        guard oldFolder != nil else { return .moved(.defaultChain) }
        let defaultFolder = ClaudeConfigDirResolver.normalize(
            ClaudeConfigDirResolver.defaultDirectory(home: home),
            home: home
        )
        guard !readByAdded(defaultFolder) else { return .refused(.alreadyTracked) }
        if tracksMultipleAccounts {
            switch await identifyLogin(
                folder: defaultFolder,
                knownService: ClaudeConfigDirResolver.baseService,
                proxyConfig: proxyConfig
            ) {
            case .identified(let login):
                if let owner = records.dropFirst().first(where: { $0.identityDigest == login.digest }) {
                    return .refused(.duplicate(of: owner.summary))
                }
            case .refused(.noLogin):
                break
            case .refused(let refusal):
                return .refused(refusal)
            }
            guard records[0].configDir != nil else { return .moved(.defaultChain) }
            guard !readByAdded(defaultFolder) else { return .refused(.alreadyTracked) }
        }
        setMainScope(configDir: nil, service: nil)
        reproposeMainName(from: oldFolder)
        return .moved(.defaultChain)
    }

    /// Whether an added account reads this (normalized) folder.
    private func readByAdded(_ folder: String) -> Bool {
        records.dropFirst().contains {
            $0.configDir.map { ClaudeConfigDirResolver.normalize($0, home: home) } == folder
        }
    }

    /// Follows the folder with the main account's name, but only when that
    /// name was the one proposed for the previous folder: a name the user
    /// chose stays.
    private func reproposeMainName(from oldFolder: String?) {
        let others = records.dropFirst().map(\.name)
        let defaultFolder = ClaudeConfigDirResolver.defaultDirectory(home: home)
        let oldProposal = ClaudeConfigDirResolver.proposedName(forConfigDir: oldFolder ?? defaultFolder, existing: others)
        guard records[0].name == oldProposal else { return }
        let newProposal = ClaudeConfigDirResolver.proposedName(
            forConfigDir: records[0].configDir ?? defaultFolder,
            existing: others
        )
        guard newProposal != records[0].name else { return }
        records[0].name = newProposal
        persist()
    }

    // MARK: - Identity

    /// The verdict on a login digest for an account:
    /// - an account that is no longer tracked: refused, nothing is written;
    /// - another tracked account's digest: it belongs to that account;
    /// - this account has none yet: accepted, and kept;
    /// - its own digest: accepted;
    /// - anything else: the folder now signs in to someone new.
    func identityVerdict(for digest: String, account id: AccountID) -> IdentityVerdict {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return .untracked }
        if let other = records.first(where: { $0.id != id && $0.identityDigest == digest }) {
            return .belongsTo(other.id)
        }
        guard let known = records[index].identityDigest else {
            records[index].identityDigest = digest
            persist()
            return .accepted
        }
        return known == digest ? .accepted : .changed(newDigest: digest)
    }

    /// Takes the login a folder now holds as the account's own, after the
    /// user said so. Refused when that login is another tracked account's.
    @discardableResult
    func acceptIdentity(_ digest: String, for id: AccountID) -> Bool {
        guard !records.contains(where: { $0.id != id && $0.identityDigest == digest }),
              let index = records.firstIndex(where: { $0.id == id }) else { return false }
        records[index].identityDigest = digest
        persist()
        return true
    }

    /// Keeps the main account's digest current while it is the only account,
    /// in memory only: it follows whatever login is active, and an install
    /// with one account never writes the account list. The value is there
    /// when a second account is connected, to refuse a duplicate.
    private func captureMainDigest(_ digest: String) {
        guard !tracksMultipleAccounts, records[0].identityDigest != digest else { return }
        records[0].identityDigest = digest
    }

    /// One account follows the active login with no check; from two, every
    /// store checks its login before writing anything.
    private func installIdentityGates() {
        guard tracksMultipleAccounts else {
            if mainStore.identityGate != nil { mainStore.identityGate = nil }
            return
        }
        for store in [(AccountID.main, mainStore)] + runtimes.map({ ($0.key, $0.value.store) }) {
            let id = store.0
            store.1.identityGate = { [weak self] digest in
                self?.identityVerdict(for: digest, account: id) ?? .untracked
            }
        }
    }

    // MARK: - Widget index

    /// Writes the accounts the widget can pick from into `shared.json` when
    /// they changed in a way it can see (a name, a colour, a pause, an
    /// account added or removed), then reloads the account widget. Nothing
    /// is written while the list says what the widget assumes without an
    /// index, so an install with one untouched account never writes one.
    private func publishWidgetIndex() {
        guard let indexFile else { return }
        let next = AccountIndexEntry.index(of: records)
        guard next != (publishedIndex ?? [AccountIndexEntry.mainFallback]) else { return }
        indexFile.updateAccountsIndex(next)
        publishedIndex = next
        reloadAccountWidgets()
    }

    // MARK: - Persistence

    private func persist() {
        defaults.set(ClaudeAccountsStorage.encode(records), forKey: ClaudeAccountsStorage.defaultsKey)
    }
}

/// What each Claude account's alerts call it, kept as a locked snapshot of
/// the account list so a notification service can read it from whatever
/// thread it posts on without reaching into a main-actor store.
///
/// The rule is the one every surface follows: names appear once two accounts
/// run, so a single account's alerts read exactly as they always have. The
/// login command appears whenever the account lives in its own folder, the
/// main one included when it was moved there (#294).
final class AccountNotificationLabels: @unchecked Sendable {
    private struct Label {
        let name: String
        let loginCommand: String?
    }

    private let lock = NSLock()
    private var labels: [AccountID: Label] = [:]
    private var namesShown = false

    func update(_ records: [ClaudeAccountRecord], home: String) {
        var next: [AccountID: Label] = [:]
        for record in records {
            next[record.id] = Label(
                name: record.name,
                loginCommand: record.configDir.map {
                    ClaudeConfigDirResolver.loginCommand(forConfigDir: $0, home: home)
                }
            )
        }
        let shown = records.filter { !$0.isPaused }.count >= 2
        lock.lock()
        labels = next
        namesShown = shown
        lock.unlock()
    }

    func name(for id: AccountID) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return namesShown ? labels[id]?.name : nil
    }

    func loginCommand(for id: AccountID) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return labels[id]?.loginCommand
    }

    func scope(for id: AccountID) -> NotificationScope {
        NotificationScope(
            account: id,
            displayName: { [weak self] in self?.name(for: id) },
            loginCommand: { [weak self] in self?.loginCommand(for: id) }
        )
    }
}
