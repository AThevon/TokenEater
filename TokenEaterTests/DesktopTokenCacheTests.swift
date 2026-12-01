import Testing
import Foundation

/// Claude Desktop's `config.json` holds a legacy `oauth:tokenCache` of
/// inference-only tokens and an `oauth:tokenCacheV2` that current builds
/// refresh. Only a `user:profile` token can read the usage endpoint; the
/// inference-only ones get a permanent 429 from it.
@Suite("Claude Desktop token cache")
struct DesktopTokenCacheTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ms(_ date: Date) -> Double { date.timeIntervalSince1970 * 1000 }

    private func key(client: String, scopes: String) -> String {
        "acct:acct-uuid|\(client):org-uuid:https://api.anthropic.com:\(scopes)"
    }

    private func payload(_ entries: [String: [String: Any]]) -> Data {
        try! JSONSerialization.data(withJSONObject: entries)
    }

    // MARK: - extractCredential

    @Test("A profile-scoped token beats a longer-lived inference-only one")
    func prefersProfileScope() {
        let data = payload([
            key(client: "legacy", scopes: "user:inference"): [
                "token": "sk-ant-inference", "expiresAt": ms(now.addingTimeInterval(365 * 86_400)),
            ],
            key(client: "desktop", scopes: "user:inference user:profile user:sessions:claude_code"): [
                "token": "sk-ant-profile", "expiresAt": ms(now.addingTimeInterval(86_400)),
            ],
        ])
        #expect(TokenProvider.extractCredential(from: data, now: now)?.token == "sk-ant-profile")
    }

    /// Deliberate: an expired profile token ends on the expired-login path, an
    /// inference-only one on a 429 that never clears. The first tells the user
    /// what to do, so scope outranks freshness.
    @Test("An expired profile-scoped token still beats a live inference-only one")
    func profileScopeOutranksFreshness() {
        let data = payload([
            key(client: "legacy", scopes: "user:inference"): [
                "token": "sk-ant-inference", "expiresAt": ms(now.addingTimeInterval(86_400)),
            ],
            key(client: "desktop", scopes: "user:inference user:profile"): [
                "token": "sk-ant-expired-profile", "expiresAt": ms(now.addingTimeInterval(-3_600)),
            ],
        ])
        #expect(TokenProvider.extractCredential(from: data, now: now)?.token == "sk-ant-expired-profile")
    }

    @Test("Among profile-scoped tokens a live one beats an expired one")
    func prefersLiveToken() {
        let data = payload([
            key(client: "a", scopes: "user:profile"): [
                "token": "sk-ant-expired", "expiresAt": ms(now.addingTimeInterval(-3_600)),
            ],
            key(client: "b", scopes: "user:inference user:profile"): [
                "token": "sk-ant-live", "expiresAt": ms(now.addingTimeInterval(3_600)),
            ],
        ])
        #expect(TokenProvider.extractCredential(from: data, now: now)?.token == "sk-ant-live")
    }

    @Test("Among live profile-scoped tokens the latest expiry wins")
    func prefersLatestExpiry() {
        let data = payload([
            key(client: "a", scopes: "user:profile"): [
                "token": "sk-ant-soon", "expiresAt": ms(now.addingTimeInterval(3_600)),
            ],
            key(client: "b", scopes: "user:inference user:profile"): [
                "token": "sk-ant-later", "expiresAt": ms(now.addingTimeInterval(7 * 86_400)),
            ],
        ])
        #expect(TokenProvider.extractCredential(from: data, now: now)?.token == "sk-ant-later")
    }

    @Test("A legacy cache with only inference tokens still yields one")
    func legacyCacheStillReadable() {
        let expiry = now.addingTimeInterval(86_400)
        let data = payload([
            key(client: "legacy", scopes: "user:inference"): ["token": "sk-ant-inference", "expiresAt": ms(expiry)],
            key(client: "legacy", scopes: "user:inference user:office"): ["token": "not-a-token"],
        ])
        let credential = TokenProvider.extractCredential(from: data, now: now)
        #expect(credential?.token == "sk-ant-inference")
        #expect(credential?.expiresAt == expiry)
    }

    @Test("The claudeAiOauth shape is still read first")
    func claudeAiOauthShape() {
        let data = try! JSONSerialization.data(withJSONObject: ["claudeAiOauth": ["accessToken": "oauth-token"]])
        #expect(TokenProvider.extractCredential(from: data, now: now)?.token == "oauth-token")
    }

    // MARK: - ClaudeConfigReader

    private func configFile(_ json: [String: Any]) throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("te-config-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        return url.path
    }

    @Test("The reader prefers oauth:tokenCacheV2")
    func readerPrefersV2() throws {
        let path = try configFile(["oauth:tokenCache": "legacy-blob", "oauth:tokenCacheV2": "v2-blob"])
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(ClaudeConfigReader(configPath: path).readEncryptedToken() == "v2-blob")
    }

    @Test("The reader falls back to oauth:tokenCache without a V2 cache")
    func readerFallsBackToLegacy() throws {
        let path = try configFile(["oauth:tokenCache": "legacy-blob", "oauth:tokenCacheV2": ""])
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(ClaudeConfigReader(configPath: path).readEncryptedToken() == "legacy-blob")
    }

    @Test("The reader answers nil with neither cache")
    func readerWithoutCache() throws {
        let path = try configFile(["locale": "pt-BR"])
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(ClaudeConfigReader(configPath: path).readEncryptedToken() == nil)
    }
}
