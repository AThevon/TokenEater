import Foundation

final class MockCopilotAuthReader: CopilotAuthReaderProtocol, @unchecked Sendable {
    var stubbedAuthState: ProviderAuthState = .signedIn(accountID: nil, planType: nil, expiresAt: nil)
    var credentials: CopilotCredentials? = CopilotCredentials(token: "gho_fixture", source: .ghKeychain)
    var stubbedFingerprint = "1"
    var stubbedCopilotSign = true
    var watchedPaths: [URL] = [URL(fileURLWithPath: "/tmp/mock-gh/hosts.yml")]
    private(set) var readCount = 0

    func authState() -> ProviderAuthState { stubbedAuthState }

    func readCredentials() -> CopilotCredentials? {
        readCount += 1
        return credentials
    }

    func fingerprint() -> String { stubbedFingerprint }

    func hasCopilotSign() -> Bool { stubbedCopilotSign }
}
