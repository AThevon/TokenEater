import Foundation

enum SessionState: String, Sendable {
    case idle
    case thinking
    case toolExec
    case waiting
    case subagent
    case compacting

    /// Whether the agent is busy, as opposed to done or waiting for the user.
    var isWorking: Bool {
        switch self {
        case .thinking, .toolExec, .subagent, .compacting: return true
        case .idle, .waiting: return false
        }
    }
}

/// What a watcher card says about a session, in the legend's terms. Simple
/// mode keeps three states (done, needs you, working); detailed mode splits
/// working into what the agent is doing. "Needs you" is its own state in
/// both modes: it is the overlay's most useful signal, and simple mode used
/// to fold it into the green of a finished session.
enum WatcherStatus: CaseIterable, Sendable {
    case done
    case needsYou
    case working
    case thinking
    case executing
    case subagent
    case compacting

    init(_ state: SessionState, detailed: Bool) {
        switch state {
        case .idle: self = .done
        case .waiting: self = .needsYou
        case .thinking: self = detailed ? .thinking : .working
        case .toolExec: self = detailed ? .executing : .working
        case .subagent: self = detailed ? .subagent : .working
        case .compacting: self = detailed ? .compacting : .working
        }
    }

    /// The legend's rows, in order, for each mode.
    static func legend(detailed: Bool) -> [WatcherStatus] {
        detailed
            ? [.done, .needsYou, .thinking, .executing, .subagent, .compacting]
            : [.done, .needsYou, .working]
    }
}

/// What a running session's registry entry (`<config>/sessions/<pid>.json`)
/// says about it, kept for the click that jumps to it: the session id and how
/// Claude Code was started (`cli` in a terminal, `claude-vscode` in the VS
/// Code extension and its forks). Set only when the registry declared the
/// session, never from a guess by working directory.
struct SessionLaunch: Sendable, Equatable {
    let sessionId: String
    let entrypoint: String?
}

enum SessionSourceKind: Sendable {
    case terminal
    case ide
    case unknown
}

struct ClaudeSession: Identifiable, Sendable {
    let id: String
    let projectPath: String
    var projectName: String { URL(fileURLWithPath: projectPath).lastPathComponent }

    var gitBranch: String?

    /// Branch to display in the UI - nil for default branches (main/master/HEAD)
    var visibleBranch: String? {
        guard let branch = gitBranch,
              branch != "main", branch != "master", branch != "HEAD" else { return nil }
        return branch
    }

    /// Title for branch-priority mode: user-set session name first, then
    /// branch when non-default, otherwise project name
    var displayName: String {
        userSessionName ?? visibleBranch ?? projectName
    }
    /// User-set session name from `~/.claude/sessions/<pid>.json`
    /// (`nameSource == "user"`, i.e. renamed via `/rename`). Nil when the
    /// session only has an auto-derived name or no registry entry exists.
    var userSessionName: String?

    /// The title Claude Code wrote for the conversation, as its session list
    /// shows it. Nil until it has written one.
    var sessionTitle: String? = nil

    /// Title for session-title mode: the user's own name first, then Claude
    /// Code's title, then the project while there is neither.
    var titledName: String {
        userSessionName ?? sessionTitle ?? projectName
    }

    var model: String?
    var state: SessionState
    var lastUpdate: Date
    var startedAt: Date
    var processPid: Int32?
    var sourceKind: SessionSourceKind = .unknown

    /// Absolute path of the session's JSONL transcript, as resolved by the
    /// scan. Stored (not derived from `projectPath`) because a `--resume`d
    /// session keeps its transcript under the ORIGINAL project directory,
    /// not the one the process was launched from (#233). Nil for sessions
    /// built outside the scan (previews, tests).
    var transcriptPath: String? = nil

    /// Current context window size in tokens (sum of input + cache_creation +
    /// cache_read + output from the most recent assistant turn). Nil until the
    /// session has produced at least one assistant response.
    var contextTokens: Int?

    /// Max context window capacity in tokens for the session's model. Defaults
    /// to 200k; `[1m]` model variants return 1M. Only meaningful alongside
    /// `contextTokens`.
    var contextMax: Int?

    /// Ratio 0.0 - 1.0 of the context window consumed. Nil when context data
    /// isn't available yet. The `activeSessionsTrait` UI uses this to drive
    /// the per-tile progress indicator on both Frost and Neon themes.
    /// The Claude account whose config folder the session runs in, set by
    /// the scan from the folder that declared it. Nil for sessions built
    /// outside the scan (previews, tests), read as the main account.
    var account: AccountID? = nil

    /// What the registry declared about the session, for the jump to it.
    /// Nil when the session was matched by working directory instead.
    var launch: SessionLaunch? = nil

    var contextFraction: Double? {
        guard let tokens = contextTokens, let max = contextMax, max > 0 else { return nil }
        return min(Double(tokens) / Double(max), 1.0)
    }

    var isStale: Bool { Date().timeIntervalSince(lastUpdate) > 10 }
    var isDead: Bool { processPid == nil && Date().timeIntervalSince(lastUpdate) > 60 }
}

/// One Claude Code config folder the session scan reads: its transcripts and
/// its live session registry. The main account's by default, `~/.claude`
/// unless the user chose another folder for it (#294).
struct ClaudeConfigRoot: Equatable, Sendable {
    let account: AccountID
    let projectsURL: URL
    let sessionsURL: URL

    init(account: AccountID, projectsURL: URL, sessionsURL: URL) {
        self.account = account
        self.projectsURL = projectsURL
        self.sessionsURL = sessionsURL
    }

    init(account: AccountID, scope: CredentialScope, home: String = ClaudeConfigDirResolver.realHome()) {
        self.init(account: account, projectsURL: scope.projectsURL(home: home), sessionsURL: scope.sessionsURL(home: home))
    }
}

/// One Claude account's transcripts as History reads them: the folders they
/// sit in, its own `<dir>/projects` first and then every extra History folder
/// the user added for it, and the one cache file kept for all of them.
struct ClaudeHistoryRoot: Equatable, Sendable {
    let account: AccountID
    let projectsURLs: [URL]
    let cacheURL: URL

    init(account: AccountID, projectsURL: URL, extraURLs: [URL] = [], cacheURL: URL) {
        self.init(account: account, projectsURLs: [projectsURL] + extraURLs, cacheURL: cacheURL)
    }

    init(account: AccountID, projectsURLs: [URL], cacheURL: URL) {
        self.account = account
        self.projectsURLs = projectsURLs
        self.cacheURL = cacheURL
    }

    /// The account's own folder.
    var projectsURL: URL? { projectsURLs.first }

    /// Everything History reads for a record: `historyProjectsURLs` and the
    /// account's cache file.
    init(record: ClaudeAccountRecord, home: String = ClaudeConfigDirResolver.realHome()) {
        self.init(
            account: record.id,
            projectsURLs: record.historyProjectsURLs(home: home),
            cacheURL: SessionHistoryService.cacheURL(for: record.id)
        )
    }
}

/// What one History folder holds, as Settings shows it next to the folder:
/// nothing at all when it is missing (unmounted share, sync not set up yet),
/// else how many sessions and when the latest one last moved.
enum HistoryFolderSummary: Equatable, Sendable {
    case missing
    case sessions(count: Int, lastActivity: Date?)
}

/// A folder in the home directory that looks like the synced copy of another
/// machine's transcripts and that no account reads yet: offered as a
/// one-click History folder. Found by
/// `ClaudeConfigDirScanner.historyFolderSuggestions`, from names and dates
/// only.
struct HistoryFolderSuggestion: Equatable, Sendable, Identifiable {
    /// The folder History would read: the copy's `projects` folder.
    let path: String
    /// Top-level transcripts in it, as `HistoryFolderSummary` counts them.
    let sessions: Int
    let lastActivity: Date?

    var id: String { path }
}
