import Foundation

protocol SleepPreventionServiceProtocol: AnyObject {
    /// Holds the Mac awake, or lets it sleep again. Calling it twice with the
    /// same value does nothing.
    func setPreventsSleep(_ prevents: Bool)
}
