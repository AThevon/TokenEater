import Foundation

/// One Keychain item gh keeps, as its attributes describe it: no data.
struct CopilotKeychainItem: Equatable, Sendable {
    /// The account name gh stored it under: a GitHub login, or empty for
    /// the slot gh copies the active login into. Used in memory only, to
    /// name the item to `/usr/bin/security`; never stored or shown.
    let account: String
    /// Changes whenever gh rewrites the item, which is how a new login is
    /// noticed without reading any secret.
    let modified: Date?
}

/// What one `/usr/bin/security` read of a gh item gave.
enum CopilotKeychainRead: Equatable, Sendable {
    /// The item's value, already decoded from go-keyring's
    /// `go-keyring-base64:` / `go-keyring-encoded:` prefixes.
    case value(String)
    case notFound
    case accessDenied
    case timedOut
    case failed
}

/// The GitHub CLI's Keychain items, read the only silent way: an
/// attributes-only listing in process, then `/usr/bin/security`, the binary
/// that wrote them and that their access list therefore trusts.
///
/// Never a data read through `SecItemCopyMatching` (that would prompt in
/// TokenEater's name, see AGENTS.md), never a write, and never the
/// Copilot CLI's own `copilot-cli` item.
protocol CopilotKeychainReaderProtocol: Sendable {
    /// Every item under `service`, attributes only. Never prompts, never
    /// spawns a process.
    func items(service: String) -> [CopilotKeychainItem]
    /// One item's value, through `/usr/bin/security` with a watchdog.
    func read(service: String, account: String) -> CopilotKeychainRead
}
