import Foundation

final class MockCopilotAPIClient: CopilotAPIClientProtocol, @unchecked Sendable {
    var stubbedUsage: CopilotUsageResponse = CopilotFixtures.decode(CopilotFixtures.proCreditsJSON)
    var stubbedError: Error?
    private(set) var credentialsSeen: [CopilotCredentials] = []

    func fetchUsage(credentials: CopilotCredentials, proxyConfig: ProxyConfig?) async throws -> CopilotUsageResponse {
        credentialsSeen.append(credentials)
        if let stubbedError { throw stubbedError }
        return stubbedUsage
    }
}
