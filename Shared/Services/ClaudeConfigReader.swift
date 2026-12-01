import Foundation

final class ClaudeConfigReader: ClaudeConfigReaderProtocol, @unchecked Sendable {
    private let configPath: String

    /// Claude Desktop keeps its logins under two keys. `oauth:tokenCacheV2`
    /// is the one current builds refresh, and the only one whose entries
    /// carry the `user:profile` scope the usage endpoint needs. The legacy
    /// `oauth:tokenCache` holds long-lived `user:inference` tokens that
    /// `/api/oauth/usage` answers with a permanent 429, so it is read only
    /// when no V2 cache exists (older Desktop builds).
    static let cacheKeys = ["oauth:tokenCacheV2", "oauth:tokenCache"]

    init() {
        guard let pw = getpwuid(getuid()) else { configPath = ""; return }
        let home = String(cString: pw.pointee.pw_dir)
        configPath = home + "/Library/Application Support/Claude/config.json"
    }

    init(configPath: String) { self.configPath = configPath }

    func readEncryptedToken() -> String? {
        guard let data = FileManager.default.contents(atPath: configPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        for key in Self.cacheKeys {
            if let encrypted = json[key] as? String, !encrypted.isEmpty {
                return encrypted
            }
        }
        return nil
    }
}
