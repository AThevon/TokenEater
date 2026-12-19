import Foundation

/// Finds what Gemini's two sources need on this Mac, silently and cheaply
/// (it runs on automatic paths): the Antigravity CLI's executable, and the
/// login Gemini CLI keeps in `~/.gemini/oauth_creds.json`. Reads files and
/// file attributes only, never the Keychain, and never writes.
protocol GeminiLoginReaderProtocol: AnyObject, Sendable {
    /// Gemini CLI's login file, for the file watcher.
    var credentialsFileURL: URL { get }
    /// `agy`, found without a shell `PATH`. Nil when none is installed
    /// where a GUI app can see it.
    func antigravityExecutable() -> URL?
    /// Gemini CLI's login, read fresh. Nil when the file is missing or holds
    /// no access token.
    func cliLogin() -> GeminiCLILogin?
    /// Whether Gemini CLI has ever run here (`~/.gemini` exists).
    func hasGeminiFolder() -> Bool
}

/// What TokenEater keeps of Gemini CLI's login: the access token and when it
/// stops working. The refresh token and the id token are never read.
struct GeminiCLILogin: Equatable, Sendable {
    let accessToken: String
    /// `expiry_date`. Nil when the file does not say, which counts as
    /// expired: Code Assist is only called while this is in the future.
    let expiresAt: Date?

    func isUsable(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt > now
    }
}
