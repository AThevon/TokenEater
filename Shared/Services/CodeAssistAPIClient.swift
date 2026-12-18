import Foundation

/// Client for Code Assist's private API, the one Gemini CLI itself calls
/// (`https://cloudcode-pa.googleapis.com/v1internal`). Undocumented: the
/// request and response shapes follow gemini-cli's own types, which the
/// contract canary watches upstream (`Tools/contract-check/upstream`).
///
/// Errors map like Codex's: 401 is `APIError.tokenExpired`, 429 is
/// `rateLimited`. A 403 that names `SUBSCRIPTION_REQUIRED` or
/// `UNSUPPORTED_CLIENT` is a personal account Gemini CLI no longer serves
/// (`CodeAssistRefusal.personalAccount`); the body is only matched against
/// those words, never shown or logged.
final class CodeAssistAPIClient: CodeAssistAPIClientProtocol, @unchecked Sendable {
    static let base = URL(string: "https://cloudcode-pa.googleapis.com/v1internal")!

    private let sessionProvider: @Sendable (ProxyConfig?) -> URLSession

    private let userAgent: String = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        return "TokenEater/\(version)"
    }()

    init(sessionProvider: @escaping @Sendable (ProxyConfig?) -> URLSession = { URLSession.tokenEater(proxyConfig: $0) }) {
        self.sessionProvider = sessionProvider
    }

    func loadCodeAssist(accessToken: String, project: String?, proxyConfig: ProxyConfig?) async throws -> CodeAssistLoadResponse {
        // The same metadata Gemini CLI sends when it sets a user up.
        var metadata: [String: Any] = [
            "ideType": "IDE_UNSPECIFIED",
            "platform": "PLATFORM_UNSPECIFIED",
            "pluginType": "GEMINI",
        ]
        var body: [String: Any] = [:]
        if let project {
            body["cloudaicompanionProject"] = project
            metadata["duetProject"] = project
        }
        body["metadata"] = metadata
        return try await post("loadCodeAssist", body: body, accessToken: accessToken, proxyConfig: proxyConfig)
    }

    func retrieveUserQuota(accessToken: String, project: String, proxyConfig: ProxyConfig?) async throws -> CodeAssistQuotaResponse {
        try await post("retrieveUserQuota", body: ["project": project], accessToken: accessToken, proxyConfig: proxyConfig)
    }

    // MARK: - Private

    private func post<Response: Decodable>(
        _ method: String,
        body: [String: Any],
        accessToken: String,
        proxyConfig: ProxyConfig?
    ) async throws -> Response {
        let url = URL(string: Self.base.absoluteString + ":" + method)!
        let endpoint = "/v1internal:" + method
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await sessionProvider(proxyConfig).data(for: request)
        } catch {
            throw APIError.networkError(endpoint: endpoint, underlying: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse(endpoint: endpoint)
        }
        switch http.statusCode {
        case 200:
            do {
                return try JSONDecoder().decode(Response.self, from: data)
            } catch {
                throw APIError.invalidResponse(endpoint: endpoint)
            }
        case 401:
            throw APIError.tokenExpired(endpoint: endpoint, statusCode: 401)
        case 403:
            if Self.refusesPersonalAccount(data) { throw CodeAssistRefusal.personalAccount }
            throw APIError.httpError(statusCode: 403, endpoint: endpoint)
        case 429:
            let raw = http.value(forHTTPHeaderField: "Retry-After")
            throw APIError.rateLimited(retryAfter: raw.flatMap(TimeInterval.init), retryAfterRaw: raw, endpoint: endpoint)
        default:
            throw APIError.httpError(statusCode: http.statusCode, endpoint: endpoint)
        }
    }

    /// Whether a refusal's body is Google's answer to a personal account.
    static func refusesPersonalAccount(_ body: Data) -> Bool {
        let text = String(decoding: body.prefix(65_536), as: UTF8.self)
        return text.contains("SUBSCRIPTION_REQUIRED") || text.contains("UNSUPPORTED_CLIENT")
    }
}
