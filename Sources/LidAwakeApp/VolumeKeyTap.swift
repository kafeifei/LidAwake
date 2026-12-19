import AppKit

enum VolumeKey {
    case up
    case down
    case mute
}

/// Only NX_SYSDEFINED / NX_SUBTYPE_AUX_CONTROL_BUTTONS carries volume keys.
/// Never subscribe to normal key presses or text input.
struct VolumeKeyEvent: Equatable {
    let key: VolumeKey
    let isDown: Bool
    let isRepeat: Bool

    init?(subtype: Int16, data: Int) {
        guard subtype == 8 else { return nil }
        switch Int32((data >> 16) & 0xffff) {
        case NX_KEYTYPE_SOUND_UP: key = .up
        case NX_KEYTYPE_SOUND_DOWN: key = .down
        case NX_KEYTYPE_MUTE: key = .mute
        default: return nil
        }
        switch (data >> 8) & 0xff {
        case 0xA: isDown = true
        case 0xB: isDown = false
        default: return nil
        }
        isRepeat = data & 1 != 0
    }

    var shouldAdjust: Bool { isDown && !(key == .mute && isRepeat) }
}

enum VolumeKeyMode {
    /// Preserve the original behavior for users who already granted event filtering.
    case filter
    /// Input Monitoring suffices to observe media keys. macOS still receives the event.
    case listen
}

struct VolumeKeyAccess: Equatable {
    var canFilter: Bool
    var canListen: Bool

    static func current() -> Self {
        // Per-app AX trust on newer macOS does not imply permission to filter events.
        Self(canFilter: CGPreflightPostEventAccess(), canListen: CGPreflightListenEventAccess())
    }

    func allows(_ mode: VolumeKeyMode) -> Bool {
        mode == .filter ? canFilter : canListen
    }
}

protocol VolumeKeyListening: AnyObject {
    var runningMode: VolumeKeyMode? { get }
    func start(_ mode: VolumeKeyMode) -> Bool
    func stop()
}

final class VolumeKeyTap: VolumeKeyListening {
    static let systemDefinedEventType = CGEventType(rawValue: 14)!
    static let eventMask = CGEventMask(1) << systemDefinedEventType.rawValue

    /// Return true for a handled press or release. A passive listener always passes it through.
    var handler: ((VolumeKeyEvent, NSEvent.ModifierFlags) -> Bool)?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var mode: VolumeKeyMode?

    var runningMode: VolumeKeyMode? {
        guard let tap, CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap),
              let runLoopSource, CFRunLoopSourceIsValid(runLoopSource),
              CFRunLoopContainsSource(CFRunLoopGetMain(), runLoopSource, .commonModes) else { return nil }
        return mode
    }

    func start(_ mode: VolumeKeyMode) -> Bool {
        if runningMode == mode { return true }
        stop()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: mode == .filter ? .defaultTap : .listenOnly,
            eventsOfInterest: Self.eventMask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let keyTap = Unmanaged<VolumeKeyTap>.fromOpaque(userInfo).takeUnretainedValue()
                return keyTap.handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        self.tap = tap
        self.mode = mode
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard runningMode == mode else {
            stop()
            return false
        }
        return true
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        tap = nil
        runLoopSource = nil
        mode = nil
    }

    deinit { stop() }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == Self.systemDefinedEventType,
              let nsEvent = NSEvent(cgEvent: event),
              let press = VolumeKeyEvent(subtype: nsEvent.subtype.rawValue, data: nsEvent.data1) else {
            return Unmanaged.passUnretained(event)
        }
        let handled = handler?(press, nsEvent.modifierFlags) ?? false
        return handled && mode == .filter ? nil : Unmanaged.passUnretained(event)
    }
}
