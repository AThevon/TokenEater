import Foundation

/// Code Assist's two calls, answered from fixtures.
final class MockCodeAssistAPIClient: CodeAssistAPIClientProtocol, @unchecked Sendable {
    var loadResult: Result<CodeAssistLoadResponse, Error> = .success(GeminiFixtures.decode(GeminiFixtures.loadStandardJSON))
    var quotaResult: Result<CodeAssistQuotaResponse, Error> = .success(GeminiFixtures.decode(GeminiFixtures.quotaJSON))
    private(set) var loadCalls: [(token: String, project: String?)] = []
    private(set) var quotaCalls: [(token: String, project: String)] = []

    func loadCodeAssist(accessToken: String, project: String?, proxyConfig: ProxyConfig?) async throws -> CodeAssistLoadResponse {
        loadCalls.append((accessToken, project))
        return try loadResult.get()
    }

    func retrieveUserQuota(accessToken: String, project: String, proxyConfig: ProxyConfig?) async throws -> CodeAssistQuotaResponse {
        quotaCalls.append((accessToken, project))
        return try quotaResult.get()
    }
}
