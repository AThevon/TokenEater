import Foundation
import IOKit.pwr_mgt

/// Keeps the Mac from falling asleep on its own, with the same power
/// assertion `caffeinate -i` takes. The display still turns off, closing the
/// lid still sleeps the Mac, and macOS drops the assertion if the app dies.
final class SleepPreventionService: SleepPreventionServiceProtocol {
    private var assertion: IOPMAssertionID?

    func setPreventsSleep(_ prevents: Bool) {
        guard prevents != (assertion != nil) else { return }
        if prevents {
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertPreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "TokenEater: a Claude Code session is working" as CFString,
                &id
            )
            if result == kIOReturnSuccess { assertion = id }
        } else if let id = assertion {
            IOPMAssertionRelease(id)
            assertion = nil
        }
    }

    deinit {
        if let assertion { IOPMAssertionRelease(assertion) }
    }
}
