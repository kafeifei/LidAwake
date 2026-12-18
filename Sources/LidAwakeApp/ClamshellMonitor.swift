import AppKit
import CoreGraphics
import Foundation
import IOKit

/// Reads the lid and display state. The app polls it on its status timer and lets
/// `LidDisplaySleepTrigger` judge the current state, instead of reacting to a lid-close
/// notification that is easy to miss or to receive before the rest of the state has settled.
enum ClamshellMonitor {
    /// `IOPMrootDomain`'s `AppleClamshellState`; nil when it cannot be read.
    static func readClamshellClosed() -> Bool? {
        guard let matching = IOServiceMatching("IOPMrootDomain") else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? Bool
    }

    /// Any external screen keeps the session usable with the lid shut, so the
    /// built-in display must not be put to sleep by hand.
    static func hasExternalDisplay() -> Bool {
        NSScreen.screens.contains { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) == 0
        }
    }
}
