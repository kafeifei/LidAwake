import AppKit
import Carbon.HIToolbox

enum VolumeKey {
    case up, down, mute
}

protocol VolumeKeyListening: AnyObject {
    var isRunning: Bool { get }
    func start() -> Bool
    func stop()
}

/// Never interpret consent to the old event tap as consent to change
/// keyboard mappings. Keep that old switch off when saving a new choice.
enum VolumeKeyMode: Int, CaseIterable {
    case menu, shortcuts, mappedKeys

    private static let mediaPreference = "ADI2VolumeKeysEnabled"
    private static let shortcutPreference = "ADI2VolumeShortcutsEnabled"
    private static let mappedPreference = "ADI2MagicKeyboardVolumeKeys"

    static func read(from defaults: UserDefaults = .standard) -> Self {
        if defaults.bool(forKey: mappedPreference) { return .mappedKeys }
        if defaults.bool(forKey: shortcutPreference) { return .shortcuts }
        return .menu
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(false, forKey: Self.mediaPreference)
        defaults.set(self == .shortcuts, forKey: Self.shortcutPreference)
        defaults.set(self == .mappedKeys, forKey: Self.mappedPreference)
    }

    /// Keep a previous explicit shortcut selection. New opt-ins use the
    /// physical volume keys. No separate mode menu is needed.
    var enabledMode: Self { self == .shortcuts ? .shortcuts : .mappedKeys }
}

/// Register specific shortcuts with the system. This path doesn't install an
/// event tap, change the keyboard mapping or ask for input access.
final class VolumeShortcuts: VolumeKeyListening {
    struct Binding: Equatable {
        let key: VolumeKey
        let code: Int
        let fine: Bool
        let modifiers: UInt32

        init(key: VolumeKey, code: Int, fine: Bool, modifiers: UInt32? = nil) {
            self.key = key
            self.code = code
            self.fine = fine
            self.modifiers = modifiers ?? UInt32(controlKey | cmdKey | (fine ? shiftKey : 0))
        }
    }

    static let bindings = [
        Binding(key: .up, code: kVK_UpArrow, fine: false),
        Binding(key: .down, code: kVK_DownArrow, fine: false),
        Binding(key: .mute, code: kVK_ANSI_M, fine: false),
        Binding(key: .up, code: kVK_UpArrow, fine: true),
        Binding(key: .down, code: kVK_DownArrow, fine: true),
    ]
    static let signature: OSType = 0x4C414432 // LAD2
    private let keys: [Binding]
    private let ownerID: OSType
    private var registrations: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    private var unavailable = false
    var onPress: ((Binding) -> Void)?
    var onRelease: ((Binding) -> Void)?

    init(keys: [Binding] = VolumeShortcuts.bindings, ownerID: OSType = VolumeShortcuts.signature) {
        self.keys = keys
        self.ownerID = ownerID
    }

    var isRunning: Bool { eventHandler != nil && registrations.count == keys.count }

    func start() -> Bool {
        if isRunning { return true }
        // Don't retry a conflicting shortcut on every refresh. A retry or
        // reconnect first calls stop(), which clears this flag.
        guard !unavailable else { return false }
        var kinds = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<VolumeShortcuts>.fromOpaque(context).takeUnretainedValue()
            return owner.receive(event)
        }, 2, &kinds, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard result == noErr, eventHandler != nil else { return failRegistration() }
        for (index, binding) in keys.enumerated() {
            let id = EventHotKeyID(signature: ownerID, id: UInt32(index))
            var ref: EventHotKeyRef?
            let result = RegisterEventHotKey(UInt32(binding.code), binding.modifiers, id,
                                             GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref)
            guard result == noErr, let ref else { return failRegistration() }
            registrations.append(ref)
        }
        return true
    }

    private func failRegistration() -> Bool {
        stop()
        unavailable = true
        return false
    }

    private func receive(_ event: EventRef) -> OSStatus {
        var id = EventHotKeyID()
        guard isRunning,
              GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
              id.signature == ownerID, keys.indices.contains(Int(id.id)) else {
            return OSStatus(eventNotHandledErr)
        }
        let key = keys[Int(id.id)]
        let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
        if released { onRelease?(key) } else { onPress?(key) }
        return noErr
    }

    func stop() {
        for ref in registrations { UnregisterEventHotKey(ref) }
        registrations.removeAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
        unavailable = false
    }

    deinit { stop() }
}
