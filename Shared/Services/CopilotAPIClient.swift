import Foundation

/// Client for the one GitHub endpoint TokenEater calls for Copilot,
/// `GET https://api.github.com/copilot_internal/user` (`api.<host>` for a
/// GitHub Enterprise host): the quotas GitHub's own Copilot clients show.
///
/// It is undocumented, so `Tools/contract-check` watches its shape. The
/// request says who is asking (`TokenEater/<version>`) rather than posing as
/// an editor: `gh api copilot_internal/user` gets the same answer with gh's
/// own user agent, so no editor headers are needed.
final class CopilotAPIClient: CopilotAPIClientProtocol, @unchecked Sendable {

    private let sessionProvider: @Sendable (ProxyConfig?) -> URLSession

    private let userAgent: String = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        return "TokenEater/\(version)"
    }()

    init(sessionProvider: @escaping @Sendable (ProxyConfig?) -> URLSession = { URLSession.tokenEater(proxyConfig: $0) }) {
        self.sessionProvider = sessionProvider
    }

    static let endpointPath = "/copilot_internal/user"

    func fetchUsage(credentials: CopilotCredentials, proxyConfig: ProxyConfig?) async throws -> CopilotUsageResponse {
        let endpoint = Self.endpointPath
        guard let url = credentials.usageURL else { throw APIError.invalidResponse(endpoint: endpoint) }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("token \(credentials.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await sessionProvider(proxyConfig).data(for: request)
        } catch {
            throw APIError.networkError(endpoint: endpoint, underlying: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse(endpoint: endpoint) }
        return try Self.decode(status: http.statusCode, headers: http, data: data, endpoint: endpoint)
    }

    /// The status codes, read apart from the transport so tests can hold them.
    static func decode(status: Int, headers: HTTPURLResponse?, data: Data, endpoint: String = endpointPath) throws -> CopilotUsageResponse {
        let retryAfterRaw = headers?.value(forHTTPHeaderField: "Retry-After")
        let rateLimitSpent = headers?.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
        switch status {
        case 200:
            guard let usage = try? JSONDecoder().decode(CopilotUsageResponse.self, from: data) else {
                throw APIError.invalidResponse(endpoint: endpoint)
            }
            return usage
        case 401:
            throw APIError.tokenExpired(endpoint: endpoint, statusCode: status)
        case 429:
            throw APIError.rateLimited(retryAfter: retryAfterRaw.flatMap(TimeInterval.init), retryAfterRaw: retryAfterRaw, endpoint: endpoint)
        case 403 where retryAfterRaw != nil || rateLimitSpent:
            // GitHub's secondary rate limit answers 403, not 429.
            throw APIError.rateLimited(retryAfter: retryAfterRaw.flatMap(TimeInterval.init), retryAfterRaw: retryAfterRaw, endpoint: endpoint)
        case 403, 404:
            // The login works but the account has no Copilot to read.
            throw UsageSourceProblem(CopilotText.localized(
                "copilot.problem.noCopilot",
                "GitHub says this account has no Copilot plan to read."
            ))
        default:
            throw APIError.httpError(statusCode: status, endpoint: endpoint)
        }
    }
}
