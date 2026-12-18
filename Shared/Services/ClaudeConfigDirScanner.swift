import Foundation

/// Looks for Claude Code config folders in the home directory.
///
/// Claude Code keeps one login per config folder: `~/.claude` by default,
/// whatever `CLAUDE_CONFIG_DIR` points at otherwise. People who run several
/// accounts conventionally name those folders `~/.claude-<something>`, so the
/// scan lists the home entries with that shape that hold something Claude
/// Code writes (`projects/`, `.claude.json`, `.credentials.json`).
///
/// It reads no credential. A folder's Keychain item is looked up by the exact
/// service names Claude Code derives from its path, asking for the item's
/// attributes only, which raises no prompt and runs no `security` process.
/// There is no enumeration of the Keychain by prefix either: an item whose
/// folder cannot be named is not offered, and "Choose a folder" covers the
/// rest.
final class ClaudeConfigDirScanner: ClaudeConfigDirScannerProtocol, @unchecked Sendable {
    typealias KeychainProbe = @Sendable (String) -> Bool

    private let home: String
    private let hasKeychainItem: KeychainProbe

    init(
        home: String = ClaudeConfigDirResolver.realHome(),
        hasKeychainItem: @escaping KeychainProbe = { SecurityCLIReader(service: $0).hasCredentialItem() }
    ) {
        self.home = home
        self.hasKeychainItem = hasKeychainItem
    }

    /// The files whose presence makes a folder a Claude Code config folder.
    static let markers = ["projects", ".claude.json", ".credentials.json"]

    func candidates(excluding trackedPaths: Set<String>) -> [ConfigDirCandidate] {
        let fm = FileManager.default
        let excluded = Set(trackedPaths.map { ClaudeConfigDirResolver.normalize($0, home: home) })
        guard let entries = try? fm.contentsOfDirectory(atPath: home) else { return [] }

        let found = entries
            .filter { $0 == ".claude" || $0.hasPrefix(".claude-") }
            .map { ClaudeConfigDirResolver.normalize(home + "/" + $0, home: home) }
            .filter { path in
                guard !excluded.contains(path), isDirectory(path) else { return false }
                return Self.markers.contains { fm.fileExists(atPath: path + "/" + $0) }
            }
            .map(inspect(path:))

        return found.sorted { lhs, rhs in
            switch (lhs.lastActivity, rhs.lastActivity) {
            case let (l?, r?) where l != r: return l > r
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.path < rhs.path
            }
        }
    }

    func inspect(path: String) -> ConfigDirCandidate {
        let fm = FileManager.default
        let normalized = ClaudeConfigDirResolver.normalize(path, home: home)
        let exists = isDirectory(normalized)
        let matched = exists
            ? ClaudeConfigDirResolver.serviceCandidates(for: normalized, home: home).first(where: hasKeychainItem)
            : nil
        let projects = normalized + "/projects"
        let activity = (try? fm.attributesOfItem(atPath: projects))?[.modificationDate] as? Date
        return ConfigDirCandidate(
            path: normalized,
            displayPath: ClaudeConfigDirResolver.displayPath(normalized, home: home),
            matchedService: matched,
            hasCredentialsFile: exists && fm.fileExists(atPath: normalized + "/.credentials.json"),
            lastActivity: exists ? activity : nil,
            exists: exists
        )
    }

    // MARK: - History folder suggestions

    /// The `~/.claude-*` folders whose `projects` holds transcripts written
    /// on another machine (`HistorySources.isFromAnotherMachine`) and that no
    /// account reads yet, neither as its config folder nor as a History
    /// folder: the synced copy of another machine's `~/.claude/projects`,
    /// offered in one click. The latest first.
    ///
    /// Lists folder names and file dates only, never opens a transcript, and
    /// asks the Keychain nothing. Runs only while the History page or the
    /// History folders sheet is open, off the main thread: nothing watches
    /// these folders.
    static func historyFolderSuggestions(home: String, records: [ClaudeAccountRecord]) -> [HistoryFolderSuggestion] {
        let fm = FileManager.default
        let normalize = { (path: String) in ClaudeConfigDirResolver.normalize(path, home: home) }
        let configDirs = Set(records.map { normalize($0.configDir ?? ClaudeConfigDirResolver.defaultDirectory(home: home)) })
        let read = Set(records.flatMap { $0.historyProjectsURLs(home: home) }.map { normalize($0.path) })
        guard let entries = try? fm.contentsOfDirectory(atPath: home) else { return [] }

        let found: [HistoryFolderSuggestion] = entries
            .filter { $0.hasPrefix(".claude-") }
            .compactMap { entry in
                let folder = normalize(home + "/" + entry)
                let projects = normalize(folder + "/projects")
                guard !configDirs.contains(folder), !read.contains(folder), !read.contains(projects) else { return nil }
                return suggestion(projects: projects, home: home)
            }
        return found.sorted { lhs, rhs in
            switch (lhs.lastActivity, rhs.lastActivity) {
            case let (l?, r?) where l != r: return l > r
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.path < rhs.path
            }
        }
    }

    /// One `projects` folder read as a suggestion: its top-level transcripts
    /// (`<project>/<id>.jsonl`) counted and dated, nil when it holds none or
    /// none of its projects was written on another machine.
    private static func suggestion(projects: String, home: String) -> HistoryFolderSuggestion? {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey]
        let root = URL(fileURLWithPath: projects, isDirectory: true)
        guard let projectDirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else { return nil }
        var sessions = 0
        var latest: Date?
        var fromElsewhere = false
        for dir in projectDirs {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            else { continue }
            var count = 0
            for file in files where file.pathExtension == "jsonl" {
                let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
                guard values?.isRegularFile == true else { continue }
                count += 1
                if let mtime = values?.contentModificationDate, latest.map({ mtime > $0 }) ?? true {
                    latest = mtime
                }
            }
            sessions += count
            if count > 0, HistorySources.isFromAnotherMachine(projectFolder: dir.lastPathComponent, home: home) {
                fromElsewhere = true
            }
        }
        guard sessions > 0, fromElsewhere else { return nil }
        return HistoryFolderSuggestion(path: projects, sessions: sessions, lastActivity: latest)
    }

    private func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}
