import Foundation
import AppKit
import Darwin

struct ClaudeProcessInfo: Sendable {
    let pid: Int32
    let parentPid: Int32
    let cwd: String
    let sourceKind: SessionSourceKind
}

enum ProcessResolver {
    private static let knownClaudePaths = [
        "/.local/share/claude/versions/",               // native installer (~/.local/share/claude)
        "/node_modules/@anthropic-ai/claude-code/",     // npm global install (npm, NVM, fnm, volta, ...)
        "/Caskroom/claude-code/",                        // Homebrew Cask stable (arm64 + x86_64)
        "/Caskroom/claude-code@latest/",                 // Homebrew Cask @latest channel
        "/Library/Application Support/Claude/claude-code/", // Claude Desktop embedded CLI
        "/Library/Application Support/Claude/claude-code-fixed/", // Claude Desktop embedded CLI, unversioned folder (#366)
        "/extensions/anthropic.claude-code-",               // VSCode/Cursor/Windsurf extension embedded binary (#260)
    ]

    /// Find all running Claude Code CLI processes with their working directories.
    static func findClaudeProcesses() -> [ClaudeProcessInfo] {
        let allProcs = listAllProcesses()
        guard !allProcs.isEmpty else { return [] }

        // Build a pid → parentPid lookup for ancestor walking
        var parentLookup: [Int32: Int32] = [:]
        parentLookup.reserveCapacity(allProcs.count)
        for proc in allProcs {
            parentLookup[proc.pid] = proc.parentPid
        }

        return allProcs.compactMap { proc in
            guard isClaudeProcess(pid: proc.pid) else { return nil }
            guard let cwd = getProcessCwd(pid: proc.pid) else { return nil }
            let kind = resolveSourceKind(pid: proc.parentPid, parentLookup: parentLookup)
            return ClaudeProcessInfo(pid: proc.pid, parentPid: proc.parentPid, cwd: cwd, sourceKind: kind)
        }
    }

    private static let idePathPatterns = [
        "Visual Studio Code", "Code.app", "Cursor.app",
        "Zed.app", "Windsurf.app", "Sublime Text.app",
        "IntelliJ", "GoLand", "WebStorm", "PyCharm", "CLion", "Rider",
        "RustRover", "DataGrip", "PhpStorm", "AppCode",
    ]

    private static let terminalPathPatterns = [
        "/bin/zsh", "/bin/bash", "/bin/sh", "/bin/fish",
        "/bin/tmux", "/bin/screen",
        "Terminal.app", "iTerm.app", "iTerm2.app",
        "WezTerm.app", "Warp.app", "Alacritty.app", "kitty.app",
        "Ghostty.app",
    ]

    /// Walk the entire ancestor chain; IDE wins over terminal (shells are always present).
    private static func resolveSourceKind(
        pid: Int32,
        parentLookup: [Int32: Int32]
    ) -> SessionSourceKind {
        var foundTerminal = false
        var currentPid = pid
        for _ in 0..<15 {
            guard currentPid > 1 else { break }
            var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let ret = proc_pidpath(currentPid, &pathBuffer, UInt32(MAXPATHLEN))
            if ret > 0 {
                let path = String(cString: pathBuffer)
                // IDE found → return immediately, always wins
                if pathMatches(path, anyOf: idePatternBytes) {
                    return .ide
                }
                if pathMatches(path, anyOf: terminalPatternBytes) {
                    foundTerminal = true
                }
            }
            guard let ppid = parentLookup[currentPid], ppid > 1 else { break }
            currentPid = ppid
        }
        return foundTerminal ? .terminal : .unknown
    }

    /// Activate the terminal or editor running a Claude process. `launch` is
    /// what the session registry declared about it; a session started by the
    /// VS Code extension (or a fork's) opens on its own panel through the
    /// extension's URI handler (#301).
    static func activateTerminal(for process: ClaudeProcessInfo, launch: SessionLaunch? = nil) {
        // A tmux pane's ancestors end at the tmux server, which no terminal
        // owns. Under tmux, the host app and tty come from the tmux client
        // showing the pane.
        let ancestors = ancestorPids(of: process.pid)
        let tmuxServer = tmuxServerPath(among: ancestors)
        let tmuxClient = tmuxServer.flatMap { resolveTmuxClient(ancestors: Set(ancestors), tmuxPath: $0) }

        if tmuxServer != nil {
            // Switch tmux pane in background (non-blocking)
            DispatchQueue.global(qos: .userInitiated).async {
                switchTmuxPane(parentPid: process.parentPid)
            }
        }

        // Resolve the real host app (skipping Electron helpers)
        guard let app = resolveHostApp(startingFrom: tmuxClient?.pid ?? process.parentPid) else { return }
        let bundleID = app.bundleIdentifier ?? ""

        // Try smart tab focus first (handles both activation + tab selection).
        let tty = tmuxClient?.tty ?? resolveProcessTTY(startingFrom: process.pid)

        if let url = editorSessionURL(hostBundleID: bundleID, launch: launch, hasTTY: tty != nil),
           NSWorkspace.shared.open(url) {
            return
        }

        var handled = false
        switch bundleID {
        case "com.apple.Terminal":
            if let tty {
                handled = focusTerminalTab(tty: tty)
            }
        case "com.googlecode.iterm2":
            if let tty {
                handled = focusITerm2Tab(tty: tty)
            }
        case "net.kovidgoyal.kitty":
            focusKittyTab(pid: tmuxClient?.pid ?? process.parentPid)
            handled = true
        case "com.mitchellh.ghostty":
            if let tty {
                handled = focusGhosttyTerminal(tty: tty)
            }
        case "com.github.wez.wezterm", "io.wezfurlong.wezterm":
            if let tty {
                switchWezTermPane(tty: tty)
            }
            // Unlike Terminal.app / iTerm2 (AppleScript "activate") and Kitty
            // (kitten @ focus-tab raises the window), `wezterm cli activate-pane`
            // only switches the pane INSIDE WezTerm - it does not bring the
            // WezTerm window to the foreground. So we always raise the app
            // ourselves after writing the trigger; the script's pane switch
            // lands ~0.3s later on the now-visible window.
            activateApp(app)
            handled = true
        default:
            break
        }

        // Fallback: generic app activation (brings to front, no tab selection)
        if !handled {
            activateApp(app)
        }
    }

    // MARK: - tmux trigger file

    private static let sharedDir: String = {
        let home: String
        if let pw = getpwuid(getuid()) {
            home = String(cString: pw.pointee.pw_dir)
        } else {
            home = NSHomeDirectory()
        }
        return "\(home)/Library/Application Support/com.tokeneater.shared"
    }()

    private static func switchTmuxPane(parentPid: Int32) {
        installTmuxWatcherIfNeeded()
        let triggerPath = "\(sharedDir)/switch-pane.trigger"
        try? FileManager.default.createDirectory(atPath: sharedDir, withIntermediateDirectories: true)
        try? "\(parentPid)".write(toFile: triggerPath, atomically: true, encoding: .utf8)
    }

    /// The line that starts the watcher from `~/.tmux.conf`, shown in
    /// Settings > Agent Watchers > Terminal setup. Silent when the script is
    /// missing (TokenEater removed, shared folder reset): `run-shell` would
    /// otherwise print the failure over the user's pane.
    static let tmuxConfigSnippet =
        #"run-shell -b 'f="$HOME/Library/Application Support/com.tokeneater.shared/tmux-watcher.sh"; [ ! -f "$f" ] || exec bash "$f"'"#

    /// Install the tmux watcher script (polling loop, started via tmux.conf).
    /// Re-installs automatically when the embedded version changes.
    static func installTmuxWatcherIfNeeded() {
        let scriptPath = "\(sharedDir)/tmux-watcher.sh"
        let version = "# tokeneater-v4"

        // Skip if already up-to-date
        if FileManager.default.fileExists(atPath: scriptPath),
           let content = try? String(contentsOfFile: scriptPath, encoding: .utf8),
           content.contains(version) {
            return
        }

        let script = """
        #!/bin/bash
        \(version)
        # TokenEater tmux pane switcher - started by tmux via run-shell.
        # Polls for a trigger file written by the app and switches to the target pane.
        PIDFILE="$HOME/Library/Application Support/com.tokeneater.shared/tmux-watcher.pid"
        if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; then
            exit 0
        fi
        echo $$ > "$PIDFILE"
        trap 'rm -f "$PIDFILE"' EXIT
        export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
        TRIGGER="$HOME/Library/Application Support/com.tokeneater.shared/switch-pane.trigger"
        while true; do
            if [ -f "$TRIGGER" ]; then
                TARGET_PID=$(cat "$TRIGGER" 2>/dev/null)
                rm -f "$TRIGGER"
                if [ -n "$TARGET_PID" ]; then
                    read -r PANE_ID SESSION_ID <<< "$(tmux list-panes -a -F "#{pane_pid} #{pane_id} #{session_id}" | awk -v pid="$TARGET_PID" '$1 == pid {print $2, $3; exit}')"
                    if [ -n "$PANE_ID" ]; then
                        # If a client already shows the pane's session, select the pane there.
                        # Otherwise switch the most recently active client to it. TokenEater
                        # picks the window to raise with the same rule.
                        CLIENT=$(tmux list-clients -F "#{client_activity} #{client_name} #{session_id}" 2>/dev/null | awk -v s="$SESSION_ID" '$3 == s' | sort -rn | head -1 | awk '{print $2}')
                        if [ -z "$CLIENT" ]; then
                            LAST_CLIENT=$(tmux list-clients -F "#{client_activity} #{client_name}" 2>/dev/null | sort -rn | head -1 | awk '{print $2}')
                            [ -n "$LAST_CLIENT" ] && tmux switch-client -c "$LAST_CLIENT" -t "$PANE_ID" 2>/dev/null
                        fi
                        tmux select-window -t "$PANE_ID"
                        tmux select-pane -t "$PANE_ID"
                    fi
                fi
            fi
            sleep 0.3
        done
        """

        try? FileManager.default.createDirectory(atPath: sharedDir, withIntermediateDirectories: true)
        try? script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
    }

    // MARK: - tmux client resolution

    struct TmuxClient: Equatable, Sendable {
        let activity: Int
        let pid: Int32
        let tty: String
        let sessionID: String
    }

    static func parseTmuxClients(_ output: String) -> [TmuxClient] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ")
            guard fields.count == 4,
                  let activity = Int(fields[0]),
                  let pid = Int32(fields[1]) else { return nil }
            return TmuxClient(activity: activity, pid: pid, tty: String(fields[2]), sessionID: String(fields[3]))
        }
    }

    /// The session of the pane whose process is one of `ancestors`.
    static func tmuxSessionID(panes output: String, ancestors: Set<Int32>) -> String? {
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard fields.count == 2, let pid = Int32(fields[0]), ancestors.contains(pid) else { continue }
            return String(fields[1])
        }
        return nil
    }

    /// The client to raise for a pane in `sessionID`: the most recently active
    /// client already showing that session, else the most recently active
    /// client overall. The tmux watcher script applies the same rule.
    static func pickTmuxClient(_ clients: [TmuxClient], sessionID: String) -> TmuxClient? {
        let showingSession = clients.filter { $0.sessionID == sessionID }
        return (showingSession.isEmpty ? clients : showingSession).max { $0.activity < $1.activity }
    }

    /// `pid` followed by its ancestors, up to but excluding launchd.
    private static func ancestorPids(of pid: Int32) -> [Int32] {
        var pids = [pid]
        while pids.count < 15, let ppid = getParentPid(pids[pids.count - 1]), ppid > 1 {
            pids.append(ppid)
        }
        return pids
    }

    /// The executable of the tmux server among `pids`, if any.
    private static func tmuxServerPath(among pids: [Int32]) -> String? {
        for pid in pids {
            var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard proc_pidpath(pid, &pathBuffer, UInt32(MAXPATHLEN)) > 0 else { continue }
            let path = String(cString: pathBuffer)
            if (path as NSString).lastPathComponent == "tmux" { return path }
        }
        return nil
    }

    private static func resolveTmuxClient(ancestors: Set<Int32>, tmuxPath: String) -> TmuxClient? {
        guard let panes = runTmux(tmuxPath, ["list-panes", "-a", "-F", "#{pane_pid} #{session_id}"]),
              let sessionID = tmuxSessionID(panes: panes, ancestors: ancestors),
              let clients = runTmux(tmuxPath, ["list-clients", "-F", "#{client_activity} #{client_pid} #{client_tty} #{session_id}"])
        else { return nil }
        return pickTmuxClient(parseTmuxClients(clients), sessionID: sessionID)
    }

    /// Runs the server's own tmux binary against the default socket. A
    /// watchdog kills it after two seconds so a hung server cannot block the click.
    private static func runTmux(_ tmuxPath: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tmuxPath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Native Process APIs

    private struct BasicProcessInfo {
        let pid: Int32
        let parentPid: Int32
    }

    private static func listAllProcesses() -> [BasicProcessInfo] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size: Int = 0

        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else {
            return []
        }

        let count = size / MemoryLayout<kinfo_proc>.stride
        var procList = [kinfo_proc](repeating: kinfo_proc(), count: count)

        guard sysctl(&mib, UInt32(mib.count), &procList, &size, nil, 0) == 0 else {
            return []
        }

        let actualCount = size / MemoryLayout<kinfo_proc>.stride
        return (0..<actualCount).compactMap { i in
            let proc = procList[i]
            let pid = proc.kp_proc.p_pid
            guard pid > 0 else { return nil }
            return BasicProcessInfo(pid: pid, parentPid: proc.kp_eproc.e_ppid)
        }
    }

    /// Check if an executable path matches a known Claude Code installation.
    /// Matches raw UTF-8 bytes rather than going through Foundation's
    /// Unicode-aware `String.contains`: every scan tick classifies the path of
    /// every process on the system, and the grapheme-aware search dominated
    /// the tick's CPU (#255). The patterns are plain ASCII, and an ASCII byte
    /// sequence can never appear inside a UTF-8 multi-byte character, so byte
    /// matching never misses a path the Unicode-aware search matched; its one
    /// divergence is more permissive (a combining mark directly after the
    /// matched text no longer blocks the match).
    static func isClaudePath(_ path: String) -> Bool {
        // The npm package and the legacy extension layout embed a vendored
        // ripgrep under .../claude-code/vendor/ripgrep/<arch>/rg. Those spawn
        // as short-lived child processes whose path contains a Claude pattern,
        // and must never classify as Claude sessions (#260).
        if pathMatches(path, anyOf: excludedPathBytes) { return false }
        return pathMatches(path, anyOf: knownClaudePathBytes)
    }

    // MARK: - Byte-level path matching (#255)

    private static let excludedPathBytes = ["/vendor/ripgrep/"].map { Array($0.utf8) }
    private static let knownClaudePathBytes = knownClaudePaths.map { Array($0.utf8) }
    private static let idePatternBytes = idePathPatterns.map { Array($0.utf8) }
    private static let terminalPatternBytes = terminalPathPatterns.map { Array($0.utf8) }

    private static func pathMatches(_ path: String, anyOf needles: [[UInt8]]) -> Bool {
        let haystack = Array(path.utf8)
        return needles.contains { bytesContain(haystack, $0) }
    }

    private static func bytesContain(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        let m = needle.count
        guard m > 0, haystack.count >= m else { return false }
        let first = needle[0]
        let limit = haystack.count - m
        var i = 0
        while i <= limit {
            if haystack[i] == first {
                var j = 1
                while j < m, haystack[i + j] == needle[j] { j += 1 }
                if j == m { return true }
            }
            i += 1
        }
        return false
    }

    /// Detect the installed Claude Code version by scanning known installation directories.
    /// Returns the highest semantic version found, or nil if Claude Code is not installed.
    static func detectClaudeCodeVersion() -> String? {
        let fm = FileManager.default
        guard let pw = getpwuid(getuid()) else { return nil }
        let home = String(cString: pw.pointee.pw_dir)

        var candidates: [String] = []

        // npm / native installer: ~/.local/share/claude/versions/<version>/
        let npmDir = home + "/.local/share/claude/versions"
        if let entries = try? fm.contentsOfDirectory(atPath: npmDir) {
            candidates.append(contentsOf: entries)
        }

        // Claude Desktop embedded CLI: ~/Library/Application Support/Claude/claude-code/<version>/
        let desktopDir = home + "/Library/Application Support/Claude/claude-code"
        if let entries = try? fm.contentsOfDirectory(atPath: desktopDir) {
            candidates.append(contentsOf: entries)
        }

        // Homebrew Cask: stable + @latest channel, arm64 + x86_64
        for caskDir in [
            "/opt/homebrew/Caskroom/claude-code",
            "/usr/local/Caskroom/claude-code",
            "/opt/homebrew/Caskroom/claude-code@latest",
            "/usr/local/Caskroom/claude-code@latest",
        ] {
            if let entries = try? fm.contentsOfDirectory(atPath: caskDir) {
                candidates.append(contentsOf: entries)
            }
        }

        return highestVersion(among: candidates)
    }

    /// The highest semver-like name among install folder entries. Names that
    /// do not start with a digit are not versions, like the `a` and `b` folders
    /// of Claude Desktop's `claude-code-fixed` (#366).
    static func highestVersion(among entries: [String]) -> String? {
        entries
            .filter { $0.first?.isNumber == true }
            .sorted { lhs, rhs in
                lhs.compare(rhs, options: .numeric) == .orderedAscending
            }
            .last
    }

    /// Classification verdicts memoized per executable path (#255): the set of
    /// executable paths on a machine is small and stable, and keying by path
    /// rather than pid makes the cache immune to pid reuse and in-place exec.
    /// Locked because `findClaudeProcesses` runs both on the session monitor
    /// queue (every tick) and on the overlay's click queue.
    private static let verdictLock = NSLock()
    private static var pathVerdicts: [String: Bool] = [:]

    private static func isClaudeProcess(pid: Int32) -> Bool {
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let ret = proc_pidpath(pid, &pathBuffer, UInt32(MAXPATHLEN))
        guard ret > 0 else { return false }
        let path = String(cString: pathBuffer)

        verdictLock.lock()
        if let cached = pathVerdicts[path] {
            verdictLock.unlock()
            return cached
        }
        verdictLock.unlock()

        let verdict = isClaudePath(path)

        verdictLock.lock()
        // Short-lived processes with unique paths could grow the cache without
        // bound over long uptimes; a full reset is cheaper than an LRU and the
        // steady-state population repays itself within one tick.
        if pathVerdicts.count >= 2048 { pathVerdicts.removeAll(keepingCapacity: true) }
        pathVerdicts[path] = verdict
        verdictLock.unlock()
        return verdict
    }

    private static func getProcessCwd(pid: Int32) -> String? {
        var vnodeInfo = proc_vnodepathinfo()
        let size = MemoryLayout<proc_vnodepathinfo>.size
        let ret = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnodeInfo, Int32(size))
        guard ret == Int32(size) else { return nil }

        let path = withUnsafePointer(to: vnodeInfo.pvi_cdir.vip_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { cStr in
                String(cString: cStr)
            }
        }

        return path.isEmpty ? nil : path
    }

    private static func getParentPid(_ pid: Int32) -> Int32? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size

        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else {
            return nil
        }

        let ppid = info.kp_eproc.e_ppid
        return ppid > 0 ? ppid : nil
    }

    /// Get the controlling terminal (TTY) for a process.
    /// Constructs the path directly from the device number to avoid `devname()`,
    /// which reads `/dev` and fails silently inside the app sandbox.
    static func getProcessTTY(pid: Int32) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let tdev = info.kp_eproc.e_tdev
        guard tdev > 0 else { return nil }
        // macOS device number: major = (dev >> 24) & 0xff, minor = dev & 0xffffff
        // Pseudo-terminal slaves have major 16 → /dev/ttysNNN
        let major = (Int(tdev) >> 24) & 0xff
        let minor = Int(tdev) & 0xffffff
        guard major == 16 else { return nil }
        return String(format: "/dev/ttys%03d", minor)
    }

    /// Walk up the PID tree to find the controlling TTY.
    private static func resolveProcessTTY(startingFrom pid: Int32) -> String? {
        var currentPid = pid
        for _ in 0..<10 {
            if let tty = getProcessTTY(pid: currentPid) {
                return tty
            }
            guard let ppid = getParentPid(currentPid), ppid > 1 else { break }
            currentPid = ppid
        }
        return nil
    }

    /// Check if a bundle URL is an Electron helper (nested inside /Contents/Frameworks/).
    static func isElectronHelper(bundleURL: URL?) -> Bool {
        guard let path = bundleURL?.path else { return false }
        return path.contains("/Contents/Frameworks/")
    }

    // MARK: - Terminal Activation

    static let terminalBundles = [
        "com.github.wez.wezterm", "io.wezfurlong.wezterm",
        "com.googlecode.iterm2", "com.apple.Terminal",
        "dev.warp.Warp-Stable", "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92",  // Cursor
        "net.kovidgoyal.kitty",
        "com.mitchellh.ghostty",
    ]

    // MARK: - Editor session links

    /// The URL scheme each VS Code-family editor answers to, by bundle id.
    /// All of them run the same Claude Code extension (`anthropic.claude-code`),
    /// whose URI handler opens a session's panel.
    static let editorURLSchemes: [String: String] = [
        "com.microsoft.VSCode": "vscode",
        "com.microsoft.VSCodeInsiders": "vscode-insiders",
        "com.todesktop.230313mzl4w4u92": "cursor",  // Cursor
        "com.exafunction.windsurf": "windsurf",
        "com.vscodium": "vscodium",
    ]

    /// The entrypoint Claude Code writes in its session registry when the
    /// VS Code extension (or a fork's) started it.
    static let vsCodeExtensionEntrypoint = "claude-vscode"

    /// `<scheme>://anthropic.claude-code/open?session=<id>`, the extension's
    /// link to one session's panel. Nil unless `sessionId` has the uuid shape
    /// the registry uses, so no other registry text can reach the URL.
    static func editorSessionURL(scheme: String, sessionId: String) -> URL? {
        guard isSessionIdShaped(sessionId) else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert("-")
        guard let encoded = sessionId.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "anthropic.claude-code"
        components.path = "/open"
        components.percentEncodedQuery = "session=\(encoded)"
        return components.url
    }

    /// The link a click on a watcher card opens, or nil to keep the plain
    /// activation: the host must be a known VS Code-family editor and the
    /// session one its extension started. A session whose registry names
    /// another entrypoint (`cli`, in the editor's integrated terminal) keeps
    /// the terminal path, since the link would open a second panel on it.
    /// When the registry carries no entrypoint (older Claude Code), a process
    /// with no terminal attached is taken for the extension's.
    static func editorSessionURL(hostBundleID: String, launch: SessionLaunch?, hasTTY: Bool) -> URL? {
        guard let launch, let scheme = editorURLSchemes[hostBundleID] else { return nil }
        let startedByExtension = launch.entrypoint == vsCodeExtensionEntrypoint
            || (launch.entrypoint == nil && !hasTTY)
        guard startedByExtension else { return nil }
        return editorSessionURL(scheme: scheme, sessionId: launch.sessionId)
    }

    /// A uuid (8-4-4-4-12 hex digits), the shape of Claude Code's session ids.
    static func isSessionIdShaped(_ value: String) -> Bool {
        let groups = value.split(separator: "-", omittingEmptySubsequences: false)
        guard groups.map(\.count) == [8, 4, 4, 4, 12] else { return false }
        return groups.allSatisfy { $0.unicodeScalars.allSatisfy { hexDigits.contains($0) } }
    }

    private static let hexDigits = CharacterSet(charactersIn: "0123456789abcdefABCDEF")

    /// Map non-GUI ancestor process paths to their parent GUI app bundle ID.
    /// Some terminals (iTerm2, Kitty) spawn shells via helper services that
    /// are not in NSWorkspace.runningApplications.
    private static let serviceToAppBundle: [(pathContains: String, bundleID: String)] = [
        ("iTerm2/iTermServer", "com.googlecode.iterm2"),
        ("kitty", "net.kovidgoyal.kitty"),
    ]

    /// Walk the PID tree to find the host app, skipping Electron helper processes.
    /// Also detects non-GUI service processes (e.g. iTermServer) and maps them
    /// to their parent GUI app.
    private static func resolveHostApp(startingFrom pid: Int32) -> NSRunningApplication? {
        let runningApps = NSWorkspace.shared.runningApplications
        var currentPid = pid

        for _ in 0..<10 {
            // Check if this PID is a GUI app
            if let app = runningApps.first(where: { $0.processIdentifier == currentPid }) {
                if !isElectronHelper(bundleURL: app.bundleURL) {
                    return app
                }
            }

            // Check if this PID is a known non-GUI service (e.g. iTermServer)
            var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if proc_pidpath(currentPid, &pathBuffer, UInt32(MAXPATHLEN)) > 0 {
                let path = String(cString: pathBuffer)
                for mapping in serviceToAppBundle {
                    if path.contains(mapping.pathContains),
                       let app = runningApps.first(where: { $0.bundleIdentifier == mapping.bundleID }) {
                        return app
                    }
                }
            }

            guard let ppid = getParentPid(currentPid), ppid > 1 else { break }
            currentPid = ppid
        }

        // Fallback: find any known terminal that's running
        for bundle in terminalBundles {
            if let app = runningApps.first(where: { $0.bundleIdentifier == bundle }) {
                return app
            }
        }
        return nil
    }

    // MARK: - Smart Tab Focus

    /// Run AppleScript in-process via NSAppleScript.
    /// If TCC blocks it (-1743), falls back to osascript which triggers the
    /// macOS permission prompt as a side effect. The next click will then work.
    @discardableResult
    private static func runAppleScript(_ source: String, targetBundleID: String) -> Bool {
        // Try NSAppleScript first (works if TCC already approved)
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if error == nil { return true }

        let errorCode = (error?["NSAppleScriptErrorNumber"] as? Int) ?? 0

        // Error -1743 = TCC not approved. Run via osascript to trigger the
        // macOS permission prompt. osascript itself will fail (-10004, sandbox)
        // but the TCC prompt appears. Next click will succeed via NSAppleScript.
        if errorCode == -1743 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }

        return false
    }

    /// Select the tab matching a TTY in Terminal.app via AppleScript.
    @discardableResult
    private static func focusTerminalTab(tty: String) -> Bool {
        let source = """
        tell application "Terminal"
            activate
            repeat with w in windows
                repeat with t from 1 to count of tabs of w
                    if tty of tab t of w is "\(tty)" then
                        set selected tab of w to tab t of w
                        set index of w to 1
                        return
                    end if
                end repeat
            end repeat
        end tell
        """
        return runAppleScript(source, targetBundleID: "com.apple.Terminal")
    }

    /// Select the tab matching a TTY in iTerm2 via AppleScript.
    @discardableResult
    private static func focusITerm2Tab(tty: String) -> Bool {
        let source = """
        tell application "iTerm2"
            activate
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if tty of s is "\(tty)" then
                            select t
                            select w
                            return
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        """
        return runAppleScript(source, targetBundleID: "com.googlecode.iterm2")
    }

    /// Focuses the Ghostty terminal on `tty` through Ghostty's AppleScript
    /// dictionary, which raises its window and selects its tab and split.
    /// Returns false when Ghostty has no such dictionary or no terminal
    /// matches, so the caller falls back to plain activation.
    @discardableResult
    private static func focusGhosttyTerminal(tty: String) -> Bool {
        let source = """
        tell application id "com.mitchellh.ghostty"
            set matches to every terminal whose tty is "\(tty)"
            if (count of matches) is 0 then error number -1728
            focus (item 1 of matches)
            activate
        end tell
        """
        return runAppleScript(source, targetBundleID: "com.mitchellh.ghostty")
    }

    /// Focus the tab running a process in Kitty via remote control CLI.
    private static func focusKittyTab(pid: Int32) {
        let kittenPaths = ["/opt/homebrew/bin/kitten", "/usr/local/bin/kitten", "/usr/bin/kitten"]
        guard let kittenPath = kittenPaths.first(where: { FileManager.default.fileExists(atPath: $0) }) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: kittenPath)
        process.arguments = ["@", "focus-tab", "--match", "pid:\(pid)"]
        try? process.run()
    }

    // MARK: - WezTerm trigger file

    /// Write a trigger file with the target TTY so the WezTerm watcher script can
    /// activate the correct tab/pane. Same approach as tmux - the app sandbox blocks
    /// direct unix socket access, so a watcher script running outside the sandbox
    /// (started via wezterm.lua) polls for trigger files and runs wezterm cli.
    private static func switchWezTermPane(tty: String) {
        installWezTermWatcherIfNeeded()
        let triggerPath = "\(sharedDir)/wezterm-switch.trigger"
        try? FileManager.default.createDirectory(atPath: sharedDir, withIntermediateDirectories: true)
        try? tty.write(toFile: triggerPath, atomically: true, encoding: .utf8)
    }

    /// Install the WezTerm watcher script (polling loop, started via wezterm.lua).
    /// Re-installs automatically when the embedded version changes.
    static func installWezTermWatcherIfNeeded() {
        let scriptPath = "\(sharedDir)/wezterm-watcher.sh"
        let version = "# tokeneater-wezterm-v2"

        if FileManager.default.fileExists(atPath: scriptPath),
           let content = try? String(contentsOfFile: scriptPath, encoding: .utf8),
           content.contains(version) {
            return
        }

        let script = """
        #!/bin/bash
        \(version)
        # TokenEater WezTerm pane switcher - started by WezTerm via wezterm.lua.
        # Polls for a trigger file written by the app and switches to the target pane.
        PIDFILE="$HOME/Library/Application Support/com.tokeneater.shared/wezterm-watcher.pid"
        if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; then
            exit 0
        fi
        echo $$ > "$PIDFILE"
        trap 'rm -f "$PIDFILE"' EXIT
        export PATH="/opt/homebrew/bin:/usr/local/bin:/Applications/WezTerm.app/Contents/MacOS:$PATH"
        TRIGGER="$HOME/Library/Application Support/com.tokeneater.shared/wezterm-switch.trigger"
        WEZTERM_BIN=$(command -v wezterm 2>/dev/null)
        [ -z "$WEZTERM_BIN" ] && exit 1

        while true; do
            if [ -f "$TRIGGER" ]; then
                TARGET_TTY=$(cat "$TRIGGER" 2>/dev/null)
                rm -f "$TRIGGER"
                if [ -n "$TARGET_TTY" ]; then
                    PANE_INFO=$("$WEZTERM_BIN" cli list --format json 2>/dev/null | \\
                        python3 -c "
        import json, sys
        try:
            panes = json.load(sys.stdin)
            for p in panes:
                if p.get('tty_name') == '$TARGET_TTY':
                    print(f'{p[\"pane_id\"]} {p[\"tab_id\"]}')
                    break
        except: pass
        " 2>/dev/null)
                    if [ -n "$PANE_INFO" ]; then
                        PANE_ID=$(echo "$PANE_INFO" | awk '{print $1}')
                        TAB_ID=$(echo "$PANE_INFO" | awk '{print $2}')
                        [ -n "$TAB_ID" ] && "$WEZTERM_BIN" cli activate-tab --tab-id "$TAB_ID" 2>/dev/null
                        [ -n "$PANE_ID" ] && "$WEZTERM_BIN" cli activate-pane --pane-id "$PANE_ID" 2>/dev/null
                    fi
                fi
            fi
            sleep 0.3
        done
        """

        try? FileManager.default.createDirectory(atPath: sharedDir, withIntermediateDirectories: true)
        try? script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
    }

    /// Activate via LaunchServices - reliably switches spaces/fullscreen.
    private static func activateApp(_ app: NSRunningApplication) {
        guard let url = app.bundleURL else {
            DispatchQueue.main.async { app.activate() }
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
    }
}
