import Foundation

/// Reads Gemini's logins as they sit on disk (see `GeminiLoginReaderProtocol`).
final class GeminiLoginReader: GeminiLoginReaderProtocol, @unchecked Sendable {
    private let home: URL
    private let fileManager: FileManager

    init(home: URL? = nil, fileManager: FileManager = .default) {
        self.home = home ?? URL(fileURLWithPath: ClaudeConfigDirResolver.realHome(), isDirectory: true)
        self.fileManager = fileManager
    }

    var geminiFolderURL: URL { home.appendingPathComponent(".gemini", isDirectory: true) }

    var credentialsFileURL: URL { geminiFolderURL.appendingPathComponent("oauth_creds.json") }

    /// Where the installers put `agy`: Homebrew on Apple silicon and Intel,
    /// a user install, and the helper inside the desktop app. The first one
    /// that is an executable file wins.
    var antigravityCandidates: [URL] {
        [
            home.appendingPathComponent(".local/bin/agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy"),
            home.appendingPathComponent(".antigravity/bin/agy"),
            URL(fileURLWithPath: "/Applications/Antigravity.app/Contents/Resources/app/bin/agy"),
            URL(fileURLWithPath: "/Applications/Gemini.app/Contents/Helpers/agy"),
            home.appendingPathComponent("Applications/Gemini.app/Contents/Helpers/agy"),
        ]
    }

    func antigravityExecutable() -> URL? {
        antigravityCandidates.first { url in
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
                && fileManager.isExecutableFile(atPath: url.path)
        }
    }

    func cliLogin() -> GeminiCLILogin? {
        guard let data = try? Data(contentsOf: credentialsFileURL) else { return nil }
        return Self.login(from: data)
    }

    func hasGeminiFolder() -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: geminiFolderURL.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// `access_token` and `expiry_date` (milliseconds since 1970, as Gemini
    /// CLI writes it), nothing else.
    static func login(from data: Data) -> GeminiCLILogin? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["access_token"] as? String,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let expiry: Date?
        switch object["expiry_date"] {
        case let number as NSNumber: expiry = GeminiDecoding.date(epoch: number.doubleValue)
        case let text as String: expiry = Double(text).flatMap { GeminiDecoding.date(epoch: $0) } ?? GeminiDecoding.date(text)
        default: expiry = nil
        }
        return GeminiCLILogin(accessToken: token, expiresAt: expiry)
    }
}
