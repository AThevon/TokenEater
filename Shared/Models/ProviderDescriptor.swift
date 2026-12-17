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
}

/// The provider's mark (see `ProviderGlyph`). One construction on a shared
/// grid, told apart by the order of symmetry, so a new provider is a new case
/// here and a new `Shape`, never an official logo.
enum ProviderGlyphShape: Sendable {
    /// Claude: an eight-fold asterisk.
    case asterisk
    /// Codex: a six-fold rosette.
    case rosette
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
/// badges, the dashboard's block filter, `ProviderMode.allCases`.
enum ProviderRegistry {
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
        )
    )

    static let all: [ProviderDescriptor] = [claude, codex]

    static let ids: [ProviderID] = all.map(\.id)

    static func descriptor(for id: ProviderID) -> ProviderDescriptor? {
        all.first { $0.id == id }
    }
}
