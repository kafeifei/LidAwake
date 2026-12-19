import AudioToolbox
import CoreAudio
import Foundation

/// Use the default device's virtual main control to preserve its channel balance.
/// Recheck its identity before writing, including during a slider drag.
struct SystemVolume: Equatable {
    let device: AudioObjectID
    let name: String
    let level: Float?
    let muted: Bool?
    let canAdjust: Bool
    let canMute: Bool

    private static let volumeSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar
    ]

    static func read() -> Self? {
        DefaultOutputDevice.id.map(read(device:))
    }

    static func read(device: AudioObjectID) -> Self {
        let volume = volumeControl(device)
        let muted: UInt32? = read(device, kAudioDevicePropertyMute, into: 0)
        return Self(device: device, name: DefaultOutputDevice.name(for: device) ?? "音频输出",
                    level: volume?.level, muted: muted.map { $0 != 0 },
                    canAdjust: volume?.writable == true,
                    canMute: muted != nil && writable(device, kAudioDevicePropertyMute))
    }

    func setLevel(_ value: Double) -> Bool {
        guard value.isFinite, canAdjust, let control = Self.volumeControl(device),
              control.writable else { return false }
        return write(control.selector, Float(min(1, max(0, value))))
    }

    func press(_ key: VolumeKey) -> Bool {
        guard let latest = SystemVolume.read(), latest.device == device else { return false }
        switch key {
        case .mute:
            guard latest.canMute, let muted = latest.muted else { return false }
            return write(kAudioDevicePropertyMute, UInt32(muted ? 0 : 1))
        case .up, .down:
            guard let level = latest.level else { return false }
            return latest.setLevel(Double(level) + (key == .up ? 1 : -1) / 16)
        }
    }

    private static func volumeControl(_ id: AudioObjectID)
        -> (selector: AudioObjectPropertySelector, level: Float, writable: Bool)? {
        var fallback: (AudioObjectPropertySelector, Float, Bool)?
        for selector in volumeSelectors {
            guard let value: Float = read(id, selector, into: 0), (0...1).contains(value) else { continue }
            if writable(id, selector) { return (selector, value, true) }
            fallback = (selector, value, false)
        }
        return fallback
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func writable(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = address(selector)
        var flag = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(id, &address, &flag) == noErr && flag.boolValue
    }

    private static func read<T: Numeric>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                         into initial: T) -> T? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        guard AudioObjectHasProperty(id, &address),
              withUnsafeMutableBytes(of: &value, { bytes in
                  AudioObjectGetPropertyData(id, &address, 0, nil, &size, bytes.baseAddress!)
              }) == noErr, size == MemoryLayout<T>.size else { return nil }
        return value
    }

    private func write<T: Numeric>(_ selector: AudioObjectPropertySelector, _ value: T) -> Bool {
        guard DefaultOutputDevice.id == device else { return false }
        var address = Self.address(selector)
        return withUnsafeBytes(of: value) { bytes in
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(bytes.count), bytes.baseAddress!) == noErr
        }
    }
}
