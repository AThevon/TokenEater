import Foundation

/// Gemini's logins in memory: no file, no executable.
final class MockGeminiLoginReader: GeminiLoginReaderProtocol, @unchecked Sendable {
    var credentialsFileURL = URL(fileURLWithPath: "/tmp/mock-gemini/oauth_creds.json")
    var executable: URL?
    var login: GeminiCLILogin?
    var hasFolder = false
    private(set) var loginReads = 0

    init(executable: URL? = nil, login: GeminiCLILogin? = nil, hasFolder: Bool = false) {
        self.executable = executable
        self.login = login
        self.hasFolder = hasFolder || login != nil
    }

    func antigravityExecutable() -> URL? { executable }

    func cliLogin() -> GeminiCLILogin? {
        loginReads += 1
        return login
    }

    func hasGeminiFolder() -> Bool { hasFolder }
}
