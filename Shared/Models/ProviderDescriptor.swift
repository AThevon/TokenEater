import Combine
import Foundation

// MARK: - Descriptor

/// Everything the app declares about one provider, as plain data.
///
/// The point is that adding a provider fills in one of these instead of
/// growing a `switch` in every file that names a provider. It carries no
/// behaviour: reading usage, alerts and screens stay where they are, and
/// later steps move them onto what is declared here.
///
/// Claude keeps its own path (accounts, Agent Watchers, outages, Extra
/// Credits) and gets a descriptor only so the lists that range over providers
/// (the Coverage page, the badges, the mode pills) read one registry.
struct ProviderDescriptor: Identifiable, Sendable {
    let id: ProviderID

    /// Localization key of the name shown to the user. Both catalogs carry
    /// it; `fallbackName` is what shows where no catalog is loaded (the unit
    /// tests run without one), so the name never degrades to the key.
    let displayNameKey: String
    let fallbackName: String

    let glyph: ProviderGlyphShape

    /// What each capability gives this provider. Every descriptor lists every
    /// capability, `none` included, so adding a capability is a decision per
    /// provider (the registry tests hold it); one missing still reads `none`.
    let capabilities: [ProviderCapability: DeclaredSupport]

    let windowPolicy: ProviderWindowPolicy
    let setup: ProviderSetup
    let storage: ProviderStorageKeys
    /// What the provider's first layouts are built from. Empty for Claude,
    /// whose first layouts are the built-in templates themselves.
    let seeds: ProviderSeeds

    init(
        id: ProviderID,
        displayNameKey: String,
        fallbackName: String,
        glyph: ProviderGlyphShape,
        capabilities: [ProviderCapability: DeclaredSupport],
        windowPolicy: ProviderWindowPolicy,
        setup: ProviderSetup,
        storage: ProviderStorageKeys,
        seeds: ProviderSeeds = .none
    ) {
        self.id = id
        self.displayNameKey = displayNameKey
        self.fallbackName = fallbackName
        self.glyph = glyph
        self.capabilities = capabilities
        self.windowPolicy = windowPolicy
        self.setup = setup
        self.storage = storage
        self.seeds = seeds
    }

    var displayName: String {
        Bundle.main.localizedString(forKey: displayNameKey, value: fallbackName, table: nil)
    }

    /// `ProviderCapability.Support` holds an already localized reason, which
    /// a static table cannot; this holds the key and resolves it on read.
    enum DeclaredSupport: Equatable, Sendable {
        case full
        case partial(reasonKey: String)
        case none

        var resolved: ProviderCapability.Support {
            switch self {
            case .full: return .full
            case .partial(let key): return .partial(String(localized: String.LocalizationValue(key)))
            case .none: return .none
            }
        }
    }

    func support(for capability: ProviderCapability) -> ProviderCapability.Support {
        (capabilities[capability] ?? .none).resolved
    }

    func supports(_ capability: ProviderCapability) -> Bool {
        (capabilities[capability] ?? .none) != .none
    }

    /// The dashboard blocks this provider can draw, in the default order
    /// (see `DashboardBlock.requiredCapability`).
    var dashboardBlocks: [DashboardBlock] {
        DashboardBlock.allCases.filter { supports($0.requiredCapability) }
    }
}

/// What a provider's first layouts are made of, as data: the windows its
/// seeds show, most important first. Every seed is derived from this list
/// (`PopoverComposition.addingSection(for:)`, `MenuBarComposition.addingSegments(for:)`,
/// `PopoverComposition.modeSeed(for:)`, `MenuBarComposition.modeSeed(for:)`),
/// so a provider declares two windows and gets the same first layouts Codex
/// has, built the same way.
///
/// Codex declares its session and weekly windows, and its seeds come out as
/// the frozen Codex kinds (`codexSession`, ...), byte for byte what 6.x wrote.
struct ProviderSeeds: Sendable, Equatable {
    /// Two at most are used: the All section and the bar take the first two,
    /// a provider mode's Classic layout maps Claude's session onto the first
    /// and its week onto the second.
    let windows: [WindowRef]

    init(windows: [WindowRef]) {
        self.windows = windows
    }

    /// Nothing to seed: Claude, and a provider that cannot say yet.
    static let none = ProviderSeeds(windows: [])

    var isEmpty: Bool { windows.isEmpty }
}

/// The provider's mark (see `ProviderGlyph`). One construction on a shared
/// grid, told apart by the order of symmetry, so a new provider is a new case
/// here and a new `Shape`, never an official logo.
///
/// A custom source carries the mark its user picked instead: an SF Symbol,
/// a small picture copied into the shared folder, or the first letter of its
/// name. Those are the user's own, so they are not drawn on the grid.
enum ProviderGlyphShape: Sendable, Equatable, Hashable {
    /// Claude: an eight-fold asterisk.
    case asterisk
    /// Codex: a six-fold rosette.
    case rosette
    /// GitHub Copilot: two overlapping rings, two-fold, the second seat.
    case tandem
    /// Gemini: two pillars between two arcs, the zodiac sign of the twins.
    case twins
    /// An SF Symbol, by name.
    case symbol(String)
    /// A PNG in the shared folder, by file name (`CustomSourceIcon.image`).
    case image(file: String)
    /// A letter (or two) in a ring.
    case initial(String)

    /// The glyph as one string, for `providers-index.json`.
    var indexValue: String {
        switch self {
        case .asterisk: return "asterisk"
        case .rosette: return "rosette"
        case .tandem: return "tandem"
        case .twins: return "twins"
        case .symbol(let name): return "sf:" + name
        case .image(let file): return "png:" + file
        case .initial(let letter): return "initial:" + letter
        }
    }

    init?(indexValue: String) {
        switch indexValue {
        case "asterisk": self = .asterisk
        case "rosette": self = .rosette
        case "tandem": self = .tandem
        case "twins": self = .twins
        default:
            if indexValue.hasPrefix("sf:"), indexValue.count > 3 {
                self = .symbol(String(indexValue.dropFirst(3)))
            } else if indexValue.hasPrefix("png:"), let file = CustomSourceIcon.safeFileName(String(indexValue.dropFirst(4))) {
                self = .image(file: file)
            } else if indexValue.hasPrefix("initial:") {
                self = .initial(String(indexValue.dropFirst(8).prefix(2)))
            } else {
                return nil
            }
        }
    }

    /// The picture's URL in the shared folder, for `.image`.
    var imageURL: URL? {
        guard case .image(let file) = self else { return nil }
        return ProviderSharedFileService.sharedDirectory().appendingPathComponent(file)
    }
}

/// How a provider's usage windows are told apart. A placeholder for the
/// windows model: it records the rule each provider follows today, so the
/// generic model has both written down when it lands.
enum ProviderWindowPolicy: Sendable {
    /// Named fields in the response (`five_hour`, `seven_day`, the per-model
    /// limits), read by `UsageModels`.
    case namedFields
    /// A list of windows classified by their declared duration, never by
    /// their position in the payload (`CodexWindowKind.classify`).
    case classifiedByDuration
    /// Classified by declared duration like Codex's, but shown in the order
    /// the provider listed them: a custom source's file says which limit
    /// matters most by putting it first.
    case classifiedAsListed

    /// Whether the screens keep the provider's own order of windows.
    var keepsListedOrder: Bool { self == .classifiedAsListed }
}

/// What a user runs to give the app a login to read. TokenEater never logs
/// in or refreshes a token itself, for any provider: it points at the
/// command that does.
struct ProviderSetup: Sendable, Equatable {
    /// The command that signs in, shown in onboarding and in the expired
    /// login hints.
    let loginCommand: String
    /// A page that explains the install, for the guided setup of later
    /// providers. Nil where the app's own screens already say it.
    let helpURL: URL?
}

/// The names a provider's state is stored under.
///
/// Claude and Codex keep the names they shipped with: renaming one would lose
/// every existing user's preference, layout or alert state. A provider added
/// later gets names derived from its id (`namespaced`), so nothing has to be
/// invented per provider.
struct ProviderStorageKeys: Sendable, Equatable {
    /// The tracking switch, a `UserDefaults` bool.
    let enabled: String
    /// Set once the provider has had its place in the All layouts, so
    /// removing it from them is final. Nil for Claude, whose place in All is
    /// the default layout itself.
    let seededInAllMode: String?
    /// The usage cache the widget reads, next to `shared.json`.
    let sharedFile: String
    /// The History cache of the provider's transcripts, in the same folder.
    let historyCache: String
    /// The notification sub-master in Settings > Notifications.
    let notificationsEnabled: String
    /// The alert surfaces, whose raw values name the alert state keys
    /// (`lastLevel_<surface>`, `lastPacing_<surface>`). The Codex alert
    /// identifiers themselves (`reminder_codex_*`, `codex_reset_*`,
    /// `codex_token_expired`) stay in `NotificationService`, frozen by
    /// `CodexNotificationCharacterizationTests`.
    let alertSurfaces: [String]

    /// The names a provider added after Codex gets. Every key carries the id,
    /// which `ProviderID` validated, so none can collide with a built-in key
    /// or escape the shared folder.
    static func namespaced(_ id: ProviderID) -> ProviderStorageKeys {
        let prefix = "provider.\(id.rawValue)"
        return ProviderStorageKeys(
            enabled: prefix + ".enabled",
            seededInAllMode: prefix + ".seededInAllMode",
            sharedFile: "provider-\(id.rawValue).json",
            historyCache: "provider-\(id.rawValue)-history-cache.json",
            notificationsEnabled: prefix + ".notifications.enabled",
            alertSurfaces: []
        )
    }
}

// MARK: - Registry

/// The providers this build knows, in display order. The one list every
/// "for each provider" in the app ranges over: the Coverage page, the support
/// badges, the dashboard's block filter, `ProviderMode.allCases`, the home
/// sections, the mode pills.
///
/// Claude and Codex are built in and always there, first. Providers can also
/// be registered at run time (a custom source, `custom-<uuid>`), after them
/// in the order they were registered: `ProvidersStore.register(_:)` does it
/// together with the provider's store, and is the call to use from the app.
///
/// Everything reads `ProviderRegistry.current`, which is `shared` in the app.
/// A test binds its own instance for its duration
/// (`ProviderRegistry.$current.withValue(ProviderRegistry(registering: [fake])) { ... }`),
/// so a fake provider never leaks into a test running next to it.
///
/// Reads are thread safe (the widget, `nonisolated` helpers and decoders run
/// off the main actor); writes happen on the main actor, so `changes` fires
/// there.
final class ProviderRegistry: @unchecked Sendable {

    // MARK: Built in

    static let claude = ProviderDescriptor(
        id: .claude,
        displayNameKey: "provider.claude.name",
        fallbackName: "Claude",
        glyph: .asterisk,
        capabilities: [
            .usageWindows: .full,
            .smartColor: .full,
            .pacing: .full,
            .notifications: .full,
            .surfaces: .full,
            .history: .full,
            .perModel: .full,
            .extraCredits: .full,
            .agentWatchers: .full,
            .outageDetection: .full,
            .widgets: .partial(reasonKey: "capability.widgets.claude"),
        ],
        windowPolicy: .namedFields,
        setup: ProviderSetup(loginCommand: "claude", helpURL: nil),
        storage: ProviderStorageKeys(
            enabled: "claudeEnabled",
            seededInAllMode: nil,
            sharedFile: "shared.json",
            historyCache: "history-cache.json",
            notificationsEnabled: "notifClaudeEnabled",
            alertSurfaces: ["fiveHour", "weekly", "sonnet", "fable"]
        )
    )

    static let codex = ProviderDescriptor(
        id: .codex,
        displayNameKey: "provider.codex.name",
        fallbackName: "Codex",
        glyph: .rosette,
        capabilities: [
            .usageWindows: .full,
            .smartColor: .full,
            .pacing: .full,
            .notifications: .full,
            .surfaces: .full,
            // Both providers' tokens are charted. Sessions and per-project
            // totals are recorded per bucket rather than per model, so they
            // cannot be split by provider; see `HistoryStore.gate`.
            .history: .partial(reasonKey: "capability.history.partial"),
            .widgets: .partial(reasonKey: "capability.widgets.codex"),
            .perModel: .none,
            .extraCredits: .none,
            .agentWatchers: .none,
            .outageDetection: .none,
        ],
        windowPolicy: .classifiedByDuration,
        setup: ProviderSetup(loginCommand: "codex login", helpURL: nil),
        storage: ProviderStorageKeys(
            enabled: "codexEnabled",
            seededInAllMode: "codexSeededInAllMode",
            sharedFile: "codex.json",
            historyCache: "codex-history-cache.json",
            notificationsEnabled: "notifCodexEnabled",
            alertSurfaces: ["codexSession", "codexWeekly"]
        ),
        seeds: ProviderSeeds(windows: [.cadence(.session), .cadence(.weekly)])
    )

    /// GitHub Copilot, read from the GitHub CLI's login (or an editor
    /// plugin's, or the Copilot CLI's plain-text one) through
    /// `CopilotUsageSource`. Off until the user turns it on. Its windows are
    /// monthly and come in the order the source lists them: the premium
    /// requests or AI credits first, then the Free plan's chat and
    /// completions.
    static let copilot = ProviderDescriptor(
        id: .copilot,
        displayNameKey: "provider.copilot.name",
        fallbackName: "GitHub Copilot",
        glyph: .tandem,
        capabilities: [
            .usageWindows: .full,
            .smartColor: .full,
            .pacing: .full,
            .notifications: .full,
            .surfaces: .full,
            .widgets: .full,
            .history: .none,
            .perModel: .none,
            .extraCredits: .none,
            .agentWatchers: .none,
            .outageDetection: .none,
        ],
        windowPolicy: .classifiedAsListed,
        setup: ProviderSetup(loginCommand: "gh auth login", helpURL: URL(string: "https://cli.github.com")),
        storage: .namespaced(.copilot),
        seeds: ProviderSeeds(windows: [.cadence(.monthly)])
    )

    /// Gemini, read two ways by `GeminiUsageSource`: `agy usage --json` for
    /// a personal account signed in to Antigravity (5-hour and weekly
    /// windows per model family), or Gemini CLI's Code Assist login for a
    /// Standard or Enterprise licence (daily windows per model). The login
    /// command is Antigravity's, the way most accounts sign in; the source
    /// names Gemini CLI's when that is the login it reads
    /// (`UsageSource.loginCommand`).
    static let gemini = ProviderDescriptor(
        id: .gemini,
        displayNameKey: "provider.gemini.name",
        fallbackName: "Gemini",
        glyph: .twins,
        capabilities: [
            .usageWindows: .full,
            .smartColor: .full,
            .pacing: .full,
            .notifications: .full,
            .surfaces: .full,
            .widgets: .full,
            // Model families (Antigravity) and models (Code Assist) each
            // have their own limits.
            .perModel: .full,
            // Antigravity keeps its conversations as protobuf with no token
            // counts, and Code Assist keeps none on this Mac.
            .history: .none,
            .extraCredits: .none,
            .agentWatchers: .none,
            .outageDetection: .none,
        ],
        windowPolicy: .classifiedByDuration,
        setup: ProviderSetup(loginCommand: "agy", helpURL: URL(string: "https://antigravity.google/docs/cli")),
        storage: .namespaced(.gemini),
        seeds: ProviderSeeds(windows: [.cadence(.session), .cadence(.weekly)])
    )

    /// The providers every build has, in display order.
    static let builtIn: [ProviderDescriptor] = [claude, codex, copilot, gemini]

    static func isBuiltIn(_ id: ProviderID) -> Bool {
        builtIn.contains { $0.id == id }
    }

    // MARK: Instances

    /// The app's registry.
    static let shared = ProviderRegistry()

    /// The registry every read goes through: `shared`, unless a test bound
    /// its own.
    @TaskLocal static var current: ProviderRegistry = .shared

    private let lock = NSLock()
    private var added: [ProviderDescriptor] = []
    private let subject = PassthroughSubject<Void, Never>()

    /// A registry holding the built-in providers, then `extra` (a test's
    /// fake provider).
    init(registering extra: [ProviderDescriptor] = []) {
        for descriptor in extra where !Self.isBuiltIn(descriptor.id)
            && !added.contains(where: { $0.id == descriptor.id }) {
            added.append(descriptor)
        }
    }

    /// Built in first, then the providers registered at run time, in the
    /// order they arrived.
    var descriptors: [ProviderDescriptor] {
        lock.lock(); defer { lock.unlock() }
        return Self.builtIn + added
    }

    func descriptor(for id: ProviderID) -> ProviderDescriptor? {
        if let builtIn = Self.builtIn.first(where: { $0.id == id }) { return builtIn }
        lock.lock(); defer { lock.unlock() }
        return added.first { $0.id == id }
    }

    /// Fires on the main actor after every registration or removal, so a
    /// store holding per-provider state (the switches in `SettingsStore`)
    /// can pick the new list up.
    var changes: AnyPublisher<Void, Never> { subject.eraseToAnyPublisher() }

    /// Adds a provider after the ones already there. Refused (false) for a
    /// built-in id or one already registered: a provider is registered once,
    /// and replacing a descriptor under a live store would change what the
    /// store's layouts point at.
    @MainActor
    @discardableResult
    func register(_ descriptor: ProviderDescriptor) -> Bool {
        lock.lock()
        guard !Self.isBuiltIn(descriptor.id), !added.contains(where: { $0.id == descriptor.id }) else {
            lock.unlock()
            return false
        }
        added.append(descriptor)
        lock.unlock()
        subject.send()
        return true
    }

    /// Swaps the descriptor of a provider registered at run time for one with
    /// the same id: a custom source renamed, or given another mark. Its place
    /// in the list, its store and its layouts stay. Refused (false) for a
    /// built-in provider and an id that is not registered.
    @MainActor
    @discardableResult
    func replace(_ descriptor: ProviderDescriptor) -> Bool {
        lock.lock()
        guard let index = added.firstIndex(where: { $0.id == descriptor.id }) else {
            lock.unlock()
            return false
        }
        added[index] = descriptor
        lock.unlock()
        subject.send()
        return true
    }

    /// Removes a provider registered at run time. Built-in providers stay.
    @MainActor
    @discardableResult
    func unregister(_ id: ProviderID) -> Bool {
        lock.lock()
        guard let index = added.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return false
        }
        added.remove(at: index)
        lock.unlock()
        subject.send()
        return true
    }

    // MARK: Reads

    /// Every provider of `current`, in display order.
    static var all: [ProviderDescriptor] { current.descriptors }

    static var ids: [ProviderID] { all.map(\.id) }

    static func descriptor(for id: ProviderID) -> ProviderDescriptor? {
        current.descriptor(for: id)
    }

    /// The providers that are not Claude, in display order: the ones that
    /// run on a `ProviderUsageStore` and get a home section of their own.
    static var others: [ProviderDescriptor] { all.filter { $0.id != .claude } }
}
