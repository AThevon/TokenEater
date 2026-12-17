import Foundation
import Combine

protocol TokenFileMonitorProtocol {
    func startMonitoring()
    func stopMonitoring()
    /// A provider's login file changed (any provider but Claude), with
    /// the provider's id.
    var providerAuthChanged: AnyPublisher<ProviderID, Never> { get }
    /// The main account's credentials changed.
    var tokenChanged: AnyPublisher<Void, Never> { get }
    /// An added Claude account's credentials file changed.
    var accountTokenChanged: AnyPublisher<AccountID, Never> { get }
    /// Which Claude credential files to watch: the main account's (and
    /// Claude Desktop's config while its scope reads it) and each added
    /// account's. The other providers are unaffected.
    func setClaudeCredentialFiles(main: URL, includeDesktopConfig: Bool, extras: [AccountID: URL])
    /// Which login files of the other providers to watch: each store's
    /// source's `watchedPaths`, by provider. Claude is unaffected.
    func setProviderFiles(_ files: [ProviderID: [URL]])
}

extension TokenFileMonitorProtocol {
    /// Codex's login changed.
    var codexAuthChanged: AnyPublisher<Void, Never> {
        providerAuthChanged.filter { $0 == .codex }.map { _ in () }.eraseToAnyPublisher()
    }
}
