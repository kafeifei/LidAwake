import CoreAudio
import Foundation
import LidAwakeCore
import OSLog

/// A successful CoreMIDI send only means the packet was queued. Verify the first
/// adjustment after connecting against a reply from the DAC. Never replay a write.
struct ADI2WriteCheck {
    enum Action: Equatable { case none, readSettings, reconnect }
    enum Reply: Equatable { case unrelated, superseded, confirmed, different }

    /// Only suppress known echoes while a newer change to the same control is in flight.
    private static let echoWindow: TimeInterval = 0.25
    private var recent: [(parameter: ADI2ChannelParameter, sent: TimeInterval)] = []
    // A volume command also sends "mute off" if the output started muted.
    // Confirm both changes, even if the device reports them separately.
    private var pending: [ADI2ChannelParameter] = []
    private var sentAt: TimeInterval = 0
    private var requestedAt: TimeInterval?
    private var confirmed = false

    mutating func sent(_ parameter: ADI2ChannelParameter, at now: TimeInterval) {
        recent.removeAll { now - $0.sent >= Self.echoWindow || $0.parameter == parameter }
        recent.append((parameter, now))
        guard !confirmed else { return }
        // Holding a key or moving the slider replaces the target, never queues more checks.
        pending.removeAll { $0.address == parameter.address && $0.index == parameter.index }
        pending.append(parameter)
        sentAt = now
        requestedAt = nil
    }

    mutating func tick(at now: TimeInterval) -> Action {
        guard !pending.isEmpty else { return .none }
        if let requestedAt {
            guard now - requestedAt >= 2 else { return .none }
            pending.removeAll()
            return .reconnect
        }
        guard now - sentAt >= Self.echoWindow else { return .none }
        recent.removeAll()
        requestedAt = now
        return .readSettings
    }

    mutating func receive(_ parameter: ADI2ChannelParameter, at now: TimeInterval) -> Reply {
        func sameControl(_ other: ADI2ChannelParameter) -> Bool {
            other.address == parameter.address && other.index == parameter.index
        }
        if let latest = recent.last(where: { sameControl($0.parameter) }) {
            if latest.parameter != parameter,
               let old = recent.firstIndex(where: { $0.parameter == parameter && now - $0.sent < Self.echoWindow }) {
                recent.remove(at: old)
                return .superseded
            }
            // The latest echo or a new knob position makes subsequent reports authoritative.
            recent.removeAll { sameControl($0.parameter) }
        }
        guard let index = pending.firstIndex(where: sameControl) else { return .unrelated }
        if parameter != pending[index] {
            // Before the readback this can be an echo of an earlier step.
            guard requestedAt != nil else { return .unrelated }
            pending.removeAll()
            return .different
        }
        pending.remove(at: index)
        guard pending.isEmpty else { return .unrelated }
        confirmed = true
        return .confirmed
    }
}

/// Talks to an RME ADI-2 DAC over its USB MIDI port, the same channel RME's ADI-2 Remote uses.
/// Only control messages travel here; the audio stream is untouched, so volume is applied inside
/// the DAC exactly as when the knob is turned.
final class ADI2Controller {
    struct OutputState {
        var volumeTenths: Int?
        var muted = false
        var locked = false
    }

    private static let log = Logger(subsystem: "com.kafeifei.LidAwake", category: "MIDI")
    /// The unit reports status about once a second after any valid message; silence longer than
    /// this means it restarted or stopped listening, so the request is sent again.
    private static let silenceBeforeRerequest: TimeInterval = 5
    /// Reports that arrive this soon after LidAwake set a level are taken as the unit catching up
    /// with that change, not as the knob being turned.
    private static let localChangeSettleTime: TimeInterval = 1

    var isConnected: Bool { transport.isConnected }
    private(set) var timedOut = false
    private(set) var activeOutput: ADI2Output?
    private(set) var outputs: [ADI2Output: OutputState] = [:]
    /// Called on the main queue whenever the connection or any tracked value changes.
    var onChange: (() -> Void)?
    /// Called on the main queue when the unit reports a new level or mute state for the output its
    /// knob drives, which is what turning or pressing the knob produces.
    var onKnobChange: ((ADI2Output) -> Void)?
    var onUnconfirmedChange: (() -> Void)?
    private var writeCheck = ADI2WriteCheck()

    private let transport: ADI2Transport
    private let clock: () -> TimeInterval
    private var assembler = UMPSysEx7.Assembler()
    private var lastMessageAt: TimeInterval?
    private var lastRequestAt: TimeInterval?
    private var lastLocalChangeAt: TimeInterval?
    /// Outputs whose mute state the unit has reported at least once; `OutputState.muted` defaults
    /// to false, which cannot tell a first report from a change.
    private var reportedMute: Set<ADI2Output> = []

    init(transport: ADI2Transport = ADI2MIDITransport(),
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.transport = transport
        self.clock = clock
        transport.onReceive = { [weak self] words in self?.receive(words) }
        transport.onConnectionChange = { [weak self] in self?.connectionChanged() }
        connect()
    }

    var activeState: OutputState? {
        activeOutput.flatMap { outputs[$0] }
    }

    func connect(force: Bool = false) {
        transport.connect(force: force)
    }

    private func connectionChanged() {
        clearReadings()
        timedOut = false
        lastRequestAt = nil
        if isConnected { requestSettings() }
        onChange?()
    }

    private func clearReadings() {
        writeCheck = ADI2WriteCheck()
        assembler = UMPSysEx7.Assembler()
        outputs = [:]
        reportedMute = []
        activeOutput = nil
        lastMessageAt = nil
        lastLocalChangeAt = nil
    }

    /// Driven by the app's one-second timer.
    func tick() {
        guard isConnected else { return }
        switch writeCheck.tick(at: clock()) {
        case .readSettings:
            requestSettings()
            return
        case .reconnect:
            Self.log.error("No ADI-2 reply to the initial adjustment. Reconnecting MIDI.")
            connect(force: true)
            onUnconfirmedChange?()
            return
        case .none:
            break
        }
        let now = clock()
        guard now - (lastRequestAt ?? -.infinity) > Self.silenceBeforeRerequest,
              activeState?.volumeTenths == nil ||
              now - (lastMessageAt ?? -.infinity) > Self.silenceBeforeRerequest else { return }
        // MIDI Control can go silent while the USB ports are still present.
        // Discard the stale level before the next key press or slider change.
        clearReadings()
        timedOut = true
        onChange?()
        requestSettings()
    }

    /// Menu buttons and key presses must take exactly the same step on the active output.
    func adjust(_ key: VolumeKey, fine: Bool, curve: ADI2VolumeCurve) {
        guard let output = activeOutput, let state = activeState,
              let current = state.volumeTenths else { return }
        switch key {
        case .up, .down:
            if !state.locked {
                let level = curve.stepped(current, fine: fine, up: key == .up)
                if level != current { setVolume(level, on: output) }
            }
        case .mute:
            setMuted(!state.muted, on: output)
        }
    }

    func setVolume(_ tenths: Int, on output: ADI2Output) {
        guard let state = outputs[output], state.volumeTenths != nil, !state.locked else { return }
        let value = ADI2Volume.clamped(tenths)
        let volume = ADI2ChannelParameter.volume(value, on: output)
        var parameters = [volume]
        // Like the system volume keys, changing the level ends a mute.
        if state.muted {
            parameters.append(.mute(false, on: output))
        }
        guard send(ADI2Protocol.setPayload(parameters)) else { return }
        for parameter in parameters { writeCheck.sent(parameter, at: clock()) }
        outputs[output]?.muted = false
        outputs[output]?.volumeTenths = value
        lastLocalChangeAt = clock()
        onChange?()
    }

    private func setMuted(_ muted: Bool, on output: ADI2Output) {
        let mute = ADI2ChannelParameter.mute(muted, on: output)
        guard outputs[output]?.volumeTenths != nil,
              send(ADI2Protocol.setPayload([mute])) else { return }
        writeCheck.sent(mute, at: clock())
        outputs[output]?.muted = muted
        lastLocalChangeAt = clock()
        onChange?()
    }

    private func requestSettings() {
        lastRequestAt = clock()
        _ = send(ADI2Protocol.requestAllSettingsPayload())
    }

    private func receive(_ words: [UInt32]) {
        guard isConnected else { return }
        let now = clock()
        var changed = false
        var knobTurned = false
        var different = false
        for payload in assembler.consume(words) {
            guard let message = ADI2Protocol.parse(payload) else { continue }
            lastMessageAt = now
            switch message {
            case .status(let output):
                if output != activeOutput {
                    writeCheck = ADI2WriteCheck()
                    activeOutput = output
                    changed = true
                }
            case .parameters(let parameters):
                for parameter in parameters {
                    switch writeCheck.receive(parameter, at: now) {
                    case .confirmed: Self.log.info("Initial ADI-2 adjustment confirmed by device")
                    case .different: different = true
                    case .superseded: continue
                    case .unrelated: break
                    }
                    let change = apply(parameter)
                    changed = change.any || changed
                    if change.level, ADI2Output(rawValue: parameter.address) == activeOutput {
                        knobTurned = true
                    }
                }
            }
        }
        if activeState?.volumeTenths != nil { timedOut = false }
        if changed {
            onChange?()
        }
        let settled = lastLocalChangeAt.map { now - $0 > Self.localChangeSettleTime } ?? true
        if different {
            Self.log.notice("ADI-2 returned a different setting. Keeping the device value.")
            onUnconfirmedChange?()
        } else if knobTurned, settled, let activeOutput {
            onKnobChange?(activeOutput)
        }
    }

    /// `level` is true only when an already known volume or mute state changed; the first report
    /// after connecting fills the values in without counting as a knob turn.
    private func apply(_ parameter: ADI2ChannelParameter) -> (any: Bool, level: Bool) {
        guard let output = ADI2Output(rawValue: parameter.address),
              let kind = ADI2OutputParameter(rawValue: parameter.index) else {
            return (false, false)
        }
        var state = outputs[output] ?? OutputState()
        switch kind {
        case .volume: state.volumeTenths = parameter.value
        case .mute: state.muted = parameter.value != 0
        case .lockVolume: state.locked = parameter.value != 0
        }
        let previous = outputs[output]
        outputs[output] = state
        let volumeChanged = previous?.volumeTenths != state.volumeTenths
        let muteChanged = previous?.muted != state.muted
        var level = previous?.volumeTenths != nil && volumeChanged
        if kind == .mute {
            level = level || (reportedMute.contains(output) && muteChanged)
            reportedMute.insert(output)
        }
        return (volumeChanged || muteChanged || previous?.locked != state.locked, level)
    }

    private func send(_ payload: [UInt8]) -> Bool {
        guard isConnected else { return false }
        guard transport.send(payload) else {
            clearReadings()
            timedOut = true
            onChange?()
            return false
        }
        return true
    }
}

/// The volume keys are only redirected while the ADI-2 is the Mac's default output, so they keep
/// working normally for built-in speakers, AirPods and every other device.
enum DefaultOutputDevice {
    static func isADI2DAC() -> Bool {
        guard let id else { return false }
        return name(for: id)?.hasPrefix("ADI-2 DAC") == true
    }

    static let address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    static var id: AudioObjectID? {
        var address = Self.address
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    static func name(for deviceID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }
}

/// Release active keys promptly when the output changes. The periodic refresh
/// remains a fallback if Core Audio cannot register the notification.
final class DefaultOutputObserver {
    private let listener: AudioObjectPropertyListenerBlock
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var address = DefaultOutputDevice.address
    private var registered = false

    init(_ changed: @escaping () -> Void) {
        listener = { _, _ in changed() }
        registered = AudioObjectAddPropertyListenerBlock(system, &address, .main, listener) == noErr
    }

    deinit {
        if registered { AudioObjectRemovePropertyListenerBlock(system, &address, .main, listener) }
    }
}
