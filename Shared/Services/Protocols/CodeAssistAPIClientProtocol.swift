import Foundation

/// The two Code Assist calls Gemini's enterprise source makes, with the
/// access token Gemini CLI left in its login file. Never refreshes it.
protocol CodeAssistAPIClientProtocol: Sendable {
    /// The login's tier and project. `project` is the Google Cloud project
    /// the user set in Settings, nil to let Code Assist answer with its own.
    func loadCodeAssist(accessToken: String, project: String?, proxyConfig: ProxyConfig?) async throws -> CodeAssistLoadResponse
    /// The per-model quota of `project`.
    func retrieveUserQuota(accessToken: String, project: String, proxyConfig: ProxyConfig?) async throws -> CodeAssistQuotaResponse
}
