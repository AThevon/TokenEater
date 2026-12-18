import Foundation

protocol CopilotAPIClientProtocol: Sendable {
    /// One call to `copilot_internal/user` with the login. Throws `APIError`
    /// for what the store reacts to (401, rate limit, network), and
    /// `UsageSourceProblem` for an account GitHub says has no Copilot.
    func fetchUsage(credentials: CopilotCredentials, proxyConfig: ProxyConfig?) async throws -> CopilotUsageResponse
}
