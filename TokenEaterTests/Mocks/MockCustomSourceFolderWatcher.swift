import Combine
import Foundation

/// A folder watcher a test drives by hand: `emit` stands for the folder
/// settling after a burst of writes.
final class MockCustomSourceFolderWatcher: CustomSourceFolderWatcherProtocol {
    private let subject = PassthroughSubject<Set<String>, Never>()
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var isWatching = false

    var changes: AnyPublisher<Set<String>, Never> { subject.eraseToAnyPublisher() }

    func start() {
        startCount += 1
        isWatching = true
    }

    func stop() {
        stopCount += 1
        isWatching = false
    }

    func emit(_ slugs: Set<String>) {
        subject.send(slugs)
    }
}
