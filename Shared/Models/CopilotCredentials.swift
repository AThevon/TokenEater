import Foundation

/// Where a Copilot login was found. TokenEater reads it there and nowhere
/// else: it never runs `gh`, never writes, never refreshes.
enum CopilotLoginSource: String, Sendable, Equatable, CaseIterable {
    /// gh's Keychain item (`gh:<host>`), written by `/usr/bin/security`
    /// through go-keyring, read back through the same binary.
    case ghKeychain
    /// gh 2.108+'s expiring login (`gh:_refreshable:<host>`), a JSON record
    /// whose access token gh renews on its own next use.
    case ghRefreshableKeychain
    /// `~/.config/gh/hosts.yml`, for `gh auth login --insecure-storage`.
    case ghHostsFile
    /// `~/.config/github-copilot/apps.json`, written by copilot.vim,
    /// copilot.el, the JetBrains plugin and other editor integrations.
    case editorApps
    /// `~/.config/github-copilot/hosts.json`, the older name of that file.
    case editorHosts
    /// `~/.copilot/config.json`, when the Copilot CLI was told to store its
    /// token in plain text. Its Keychain item is never touched.
    case copilotCLI

    /// What renews this login, for the hint after a refused call. Nil for
    /// an editor plugin, which signs in again from the editor itself.
    var renewCommand: String? {
        switch self {
        case .ghKeychain, .ghRefreshableKeychain, .ghHostsFile: return "gh auth login"
        case .editorApps, .editorHosts: return nil
        case .copilotCLI: return "copilot login"
        }
    }

    /// Where it was read, in the words of the tool that wrote it.
    var place: String {
        switch self {
        case .ghKeychain, .ghRefreshableKeychain:
            return CopilotText.localized("copilot.place.ghKeychain", "the GitHub CLI's Keychain item")
        case .ghHostsFile: return "~/.config/gh/hosts.yml"
        case .editorApps: return "~/.config/github-copilot/apps.json"
        case .editorHosts: return "~/.config/github-copilot/hosts.json"
        case .copilotCLI: return "~/.copilot/config.json"
        }
    }
}

/// One Copilot login, in memory only. The token is never logged, written or
/// shown: `description` leaves it out.
struct CopilotCredentials: Sendable, Equatable, CustomStringConvertible {
    let token: String
    /// `github.com`, or the GitHub Enterprise host the login belongs to.
    let host: String
    let source: CopilotLoginSource
    /// Only gh's expiring logins say when they end.
    let expiresAt: Date?

    init(token: String, host: String = CopilotCredentials.defaultHost, source: CopilotLoginSource, expiresAt: Date? = nil) {
        self.token = token
        self.host = host
        self.source = source
        self.expiresAt = expiresAt
    }

    static let defaultHost = "github.com"

    /// `https://api.github.com/copilot_internal/user`, or `api.<host>` for
    /// GitHub Enterprise Cloud with data residency (`*.ghe.com`).
    var usageURL: URL? {
        let apiHost = host == Self.defaultHost ? "api.github.com" : (host.hasPrefix("api.") ? host : "api." + host)
        return URL(string: "https://\(apiHost)/copilot_internal/user")
    }

    func isExpired(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }

    /// Classic personal access tokens (`ghp_`) are refused by the usage
    /// endpoint, so one is skipped rather than reported as an expired login.
    static func isUsable(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.hasPrefix("ghp_")
    }

    var description: String {
        "CopilotCredentials(host: \(host), source: \(source.rawValue), expiresAt: \(String(describing: expiresAt)))"
    }
}
