import Foundation

/// gh's Keychain in memory: items per service, values per service and
/// account, and a log of every value read.
final class MockCopilotKeychainReader: CopilotKeychainReaderProtocol, @unchecked Sendable {
    var itemsByService: [String: [CopilotKeychainItem]] = [:]
    var values: [String: CopilotKeychainRead] = [:]
    private(set) var reads: [String] = []
    private(set) var listings: [String] = []

    /// Adds one item holding `value`, written like go-keyring writes it.
    func store(service: String, account: String, value: String, modified: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        itemsByService[service, default: []].removeAll { $0.account == account }
        itemsByService[service, default: []].append(CopilotKeychainItem(account: account, modified: modified))
        values[Self.key(service, account)] = .value(value)
    }

    func items(service: String) -> [CopilotKeychainItem] {
        listings.append(service)
        return itemsByService[service] ?? []
    }

    func read(service: String, account: String) -> CopilotKeychainRead {
        reads.append(Self.key(service, account))
        return values[Self.key(service, account)] ?? .notFound
    }

    static func key(_ service: String, _ account: String) -> String { service + "|" + account }
}
