import Foundation

/// Finds a GitHub Copilot login among the tools that keep one, reading only
/// (see `CopilotAuthReader` for the order).
protocol CopilotAuthReaderProtocol: Sendable {
    /// What is there, judged without reading a secret out of the Keychain:
    /// gh's items are listed by their attributes, the files are read. Cheap
    /// enough for every refresh tick.
    func authState() -> ProviderAuthState
    /// The login to call with, read now. May run `/usr/bin/security`, so it
    /// is called on a cache miss, not on every tick.
    func readCredentials() -> CopilotCredentials?
    /// Changes when a login may have changed (a Keychain item rewritten, a
    /// file saved), computed from attributes and file dates alone.
    func fingerprint() -> String
    /// The files whose change means the login changed.
    var watchedPaths: [URL] { get }
}
