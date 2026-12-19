import Combine
import Foundation

/// Watches `~/.tokeneater/sources/` for the custom sources' files.
protocol CustomSourceFolderWatcherProtocol: AnyObject {
    /// The slugs whose file appeared, changed or went away, batched over a
    /// short quiet period and delivered on the main queue.
    var changes: AnyPublisher<Set<String>, Never> { get }
    var isWatching: Bool { get }
    /// Creates the folder when missing and starts watching it. Idempotent.
    func start()
    func stop()
}
