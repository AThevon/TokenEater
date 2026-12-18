import Foundation

/// The decisions behind the History page's sources: which project folders
/// were written on another machine, when the page offers to add a History
/// folder, which account that folder goes to, and how many extra folders the
/// page reads. Pure: the folder listing lives in `ClaudeConfigDirScanner`.
enum HistorySources {

    // MARK: - Another machine's transcripts

    /// The name Claude Code gives a project's folder under `projects`: its
    /// working directory with every character but a letter or a digit turned
    /// into `-` (`/home/me/repo` gives `-home-me-repo`).
    static func projectFolderName(for path: String) -> String {
        String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// Whether a project folder was written on another machine: it names a
    /// home directory (`/home/<user>`, `/Users/<user>`, `/root`,
    /// `C:\Users\<user>`) that is not this Mac's. A project outside any home
    /// (`/Volumes/...`, `/tmp/...`) proves nothing either way and says no, so
    /// an untracked folder of this Mac's own Claude Code is never taken for a
    /// synced copy.
    static func isFromAnotherMachine(projectFolder name: String, home: String) -> Bool {
        let local = projectFolderName(for: home)
        if name == local || name.hasPrefix(local + "-") { return false }
        if name.hasPrefix("-home-") || name.hasPrefix("-Users-") { return true }
        if name == "-root" || name.hasPrefix("-root-") { return true }
        // Windows: `C:\Users\me` gives `C--Users-me`.
        let chars = Array(name)
        return chars.count > 9 && chars[0].isLetter && String(chars[1...8]) == "--Users-"
    }

    // MARK: - The History page's offer

    /// What the History page offers above its chart when it has something
    /// on screen. The empty page has its own call to action.
    enum Nudge: Equatable {
        /// A folder that looks like another machine's transcripts, not read yet.
        case suggestion(HistoryFolderSuggestion)
        /// Only a handful of sessions over a long range.
        case fewSessions
    }

    /// Below this many sessions over 7 days or more, the page asks whether
    /// Claude Code also runs somewhere else.
    static let fewSessionsThreshold = 3

    /// The offer for a History page that shows Claude and has finished
    /// loading something: the first suggestion the user did not wave away,
    /// else a nudge when a long range holds only a few sessions (unless that
    /// was waved away too). Nothing on an empty page, which says it itself,
    /// on the 24-hour range, where a few sessions are ordinary, or while
    /// another provider's mode is on.
    static func nudge(
        showsClaude: Bool,
        hasLoaded: Bool,
        sessions: Int,
        range: HistoryRange,
        suggestions: [HistoryFolderSuggestion],
        dismissed: Set<String>,
        fewSessionsDismissed: Bool
    ) -> Nudge? {
        guard showsClaude, hasLoaded, sessions > 0 else { return nil }
        if let suggestion = suggestions.first(where: { !dismissed.contains($0.path) }) {
            return .suggestion(suggestion)
        }
        guard !fewSessionsDismissed, range != .twentyFourHours,
              sessions < fewSessionsThreshold else { return nil }
        return .fewSessions
    }

    /// The account a History folder added from the History page goes to:
    /// the one the page reads (Claude mode on an account), else the main
    /// account. `picks` says the sheet should let the user choose, which it
    /// does when the page adds several accounts up (All, two accounts or
    /// more), since any of them could be the one running elsewhere.
    static func sheetTarget(accountFilter: AccountID?, accounts: [AccountID]) -> (account: AccountID, picks: Bool) {
        if let accountFilter, accounts.contains(accountFilter) {
            return (accountFilter, false)
        }
        return (.main, accounts.count > 1)
    }

    /// How many folders the page reads on top of each account's own: the
    /// filtered account's extra folders, or every account's.
    static func extraFolderCount(records: [ClaudeAccountRecord], accountFilter: AccountID?, home: String) -> Int {
        records
            .filter { accountFilter == nil || $0.id == accountFilter }
            .reduce(0) { $0 + $1.historyProjectsURLs(home: home).count - 1 }
    }

    // MARK: - Waved-away suggestions

    /// The suggestions waved away on the History page, stored as one path
    /// per line (an `@AppStorage` string).
    static func dismissedPaths(from raw: String) -> Set<String> {
        Set(raw.split(separator: "\n").map(String.init).filter { !$0.isEmpty })
    }

    static func dismissing(_ path: String, in raw: String) -> String {
        (dismissedPaths(from: raw).union([path])).sorted().joined(separator: "\n")
    }
}
