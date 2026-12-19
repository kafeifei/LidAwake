import AppKit
import Carbon.HIToolbox
import LidAwakeCore
import XCTest
@testable import LidAwakeApp

/// Keep CoreMIDI and the real default audio device out of these tests. Replies still
/// take the same UMP assembly, decoding, output selection, and write path as USB MIDI.
private final class FakeDAC: ADI2Transport {
    var isConnected = false
    var onConnectionChange: (() -> Void)?
    var onReceive: (([UInt32]) -> Void)?
    var sendsSucceed = true
    var commands: [[UInt8]] = []
    var reconnects = 0

    func connect(force: Bool) {
        if force { reconnects += 1 }
        isConnected = true
        onConnectionChange?()
    }

    func send(_ payload: [UInt8]) -> Bool {
        commands.append(payload)
        return sendsSucceed
    }

    func status(_ code: UInt8 = 0) {
        onReceive?(UMPSysEx7.words(for: [0, 0x20, 0x0d, 0x71, 7, code]))
    }

    func report(_ parameters: ADI2ChannelParameter...) {
        let payload: [UInt8] = [0, 0x20, 0x0d, 0x71, 1] + parameters.flatMap(ADI2Protocol.encode)
        onReceive?(UMPSysEx7.words(for: payload))
    }
}

final class ADI2ControllerTests: XCTestCase {
    private let device = FakeDAC()
    private let read = ADI2Protocol.requestAllSettingsPayload()
    private var time: TimeInterval = 0
    private lazy var controller = ADI2Controller(transport: device, clock: { [unowned self] in self.time })
    private var unconfirmed = 0

    override func setUp() {
        super.setUp()
        controller.onUnconfirmedChange = { [weak self] in self?.unconfirmed += 1 }
        XCTAssertEqual(device.commands, [read])
    }

    private func tick(_ t: TimeInterval) {
        time = t
        controller.tick()
    }

    /// Model a menu opened by a main queue callback. DispatchQueue.main.async
    /// cannot run another block until the outer callback returns.
    @MainActor
    func testRepliesReachTheControllerInsideMenuTracking() async {
        _ = NSApplication.shared
        let arrived = await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                var delivered = false
                ADI2MIDITransport.deliver { delivered = true }
                let end = Date().addingTimeInterval(0.3)
                while !delivered && Date() < end {
                    _ = RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.01))
                }
                continuation.resume(returning: delivered)
            }
        }
        XCTAssertTrue(arrived)
    }

    func testFirstPressAfterLaunchWritesOnceAndAnEchoConfirmsIt() {
        device.report(.volume(-505, on: .line), .volume(-600, on: .phones))
        XCTAssertNil(controller.activeState)
        controller.adjust(.down, fine: false, curve: .standard)
        XCTAssertEqual(device.commands, [read])
        device.status()
        controller.adjust(.down, fine: false, curve: .standard)
        let level = ADI2ChannelParameter.volume(-540, on: .line)
        XCTAssertEqual(controller.activeState?.volumeTenths, -540)
        XCTAssertEqual(device.commands, [read, ADI2Protocol.setPayload([level])])
        device.report(level)
        tick(1)
        tick(4)
        XCTAssertEqual(device.commands.count, 2)
        XCTAssertEqual(device.reconnects, 0)
        XCTAssertEqual(unconfirmed, 0)
    }

    func testShortcutBindingsUseDACStepsFineControlMuteAndCeiling() throws {
        device.status()
        let curve = ADI2VolumeCurve(pressCount: 25, ceilingTenths: -250,
                                    bendX: 0.11809523809523809, bendY: 0.5956266111024898)
        func press(_ code: Int, fine: Bool = false) throws {
            let modifiers = UInt32(controlKey | cmdKey | (fine ? shiftKey : 0))
            let matches = VolumeShortcuts.bindings.filter { $0.code == code && $0.modifiers == modifiers }
            XCTAssertEqual(matches.count, 1)
            let binding = try XCTUnwrap(matches.first)
            controller.adjust(binding.key, fine: binding.fine, curve: curve)
        }
        XCTAssertEqual(VolumeShortcuts.bindings.count, 5)
        device.report(.volume(-335, on: .line))
        try press(kVK_DownArrow)
        XCTAssertEqual(device.commands.last, ADI2Protocol.setPayload([.volume(-340, on: .line)]))
        try press(kVK_UpArrow)
        XCTAssertEqual(device.commands.last, ADI2Protocol.setPayload([.volume(-325, on: .line)]))
        try press(kVK_DownArrow, fine: true)
        XCTAssertEqual(device.commands.last, ADI2Protocol.setPayload([.volume(-330, on: .line)]))
        try press(kVK_UpArrow, fine: true)
        XCTAssertEqual(device.commands.last, ADI2Protocol.setPayload([.volume(-325, on: .line)]))
        try press(kVK_ANSI_M)
        XCTAssertEqual(device.commands.last, ADI2Protocol.setPayload([.mute(true, on: .line)]))
        device.report(.volume(-250, on: .line))
        let before = device.commands
        try press(kVK_UpArrow)
        try press(kVK_UpArrow, fine: true)
        XCTAssertEqual(device.commands, before)
        XCTAssertEqual(controller.activeState?.muted, true)
    }

    func testLateEchoCannotUndoANewerPressInTheSameBurst() {
        device.status()
        // Exercise both the initial adjustment and a later burst after confirmation.
        for burst in 0..<2 {
            time = Double(burst)
            device.report(.volume(-505, on: .line))
            controller.adjust(.down, fine: false, curve: .standard)
            time += 0.08
            controller.adjust(.down, fine: false, curve: .standard)
            time += 0.04
            device.report(.volume(-540, on: .line))
            XCTAssertEqual(controller.activeState?.volumeTenths, -575)
            controller.adjust(.down, fine: false, curve: .standard)
            XCTAssertEqual(device.commands.last, ADI2Protocol.setPayload([.volume(-610, on: .line)]))
            device.report(.volume(-610, on: .line))
        }
        XCTAssertEqual(device.commands.count, 7)
    }

    func testReadbackAndPhysicalKnobCanReturnToAnEarlierLevel() {
        device.status()
        device.report(.volume(-505, on: .line))
        controller.adjust(.down, fine: false, curve: .standard)
        controller.adjust(.down, fine: false, curve: .standard)
        tick(1)
        XCTAssertEqual(device.commands.last, read)
        device.report(.volume(-540, on: .line))
        XCTAssertEqual(controller.activeState?.volumeTenths, -540)
        XCTAssertEqual(unconfirmed, 1)
        controller.adjust(.down, fine: false, curve: .standard)
        device.report(.volume(-575, on: .line))
        device.report(.volume(-540, on: .line))
        XCTAssertEqual(controller.activeState?.volumeTenths, -540)
    }

    func testUnconfirmedFirstPressReconnectsWithoutRepeatingIt() {
        device.status()
        device.report(.volume(-505, on: .line))
        controller.adjust(.down, fine: false, curve: .standard)
        tick(1)
        device.status()
        device.report(.volume(-540, on: .phones))
        tick(2)
        tick(3)
        XCTAssertEqual(unconfirmed, 1)
        XCTAssertEqual(device.reconnects, 1)
        XCTAssertNil(controller.activeState)
        controller.adjust(.down, fine: false, curve: .standard)
        device.report(.volume(-505, on: .line))
        device.status()
        XCTAssertEqual(controller.activeState?.volumeTenths, -505)
        XCTAssertEqual(device.commands, [read, ADI2Protocol.setPayload([.volume(-540, on: .line)]), read, read])
        tick(4)
        XCTAssertEqual(device.reconnects, 1)
    }

    func testUnmuteMustAlsoBeConfirmedWhenLoweringAMutedOutput() {
        device.status(1)
        device.report(.volume(-505, on: .phones), .mute(true, on: .phones))
        controller.adjust(.down, fine: false, curve: .standard)
        let level = ADI2ChannelParameter.volume(-540, on: .phones)
        XCTAssertEqual(device.commands.last, ADI2Protocol.setPayload([level, .mute(false, on: .phones)]))
        device.report(level)
        tick(1)
        XCTAssertEqual(device.commands.last, read)
        device.report(.mute(true, on: .phones))
        XCTAssertEqual(unconfirmed, 1)
        XCTAssertEqual(controller.activeState?.muted, true)
        XCTAssertEqual(controller.activeState?.volumeTenths, -540)
        tick(4)
        XCTAssertEqual(device.commands.count, 3)
    }

    func testNoWriteToALockedOutputOrUseOfStaleValues() {
        device.status(2)
        device.report(.volume(-505, on: .iem), .init(address: 9, index: 13, value: 1))
        controller.adjust(.up, fine: false, curve: .standard)
        XCTAssertEqual(device.commands, [read])
        tick(6)
        XCTAssertNil(controller.activeState)
        XCTAssertTrue(controller.timedOut)
        controller.adjust(.mute, fine: false, curve: .standard)
        controller.setVolume(-540, on: .iem)
        XCTAssertEqual(device.commands, [read, read])
        device.report(.volume(-600, on: .iem))
        device.status(2)
        XCTAssertEqual(controller.activeState?.volumeTenths, -600)
        XCTAssertFalse(controller.timedOut)
    }

    func testSendFailureClearsLevelAndNewReadRestoresIt() {
        device.status()
        device.report(.volume(-505, on: .line))
        device.sendsSucceed = false
        controller.adjust(.down, fine: false, curve: .standard)
        XCTAssertNil(controller.activeState)
        XCTAssertTrue(controller.timedOut)
        device.sendsSucceed = true
        tick(6)
        XCTAssertEqual(device.commands.last, read)
        device.status()
        device.report(.volume(-505, on: .line))
        XCTAssertFalse(controller.timedOut)
        XCTAssertEqual(controller.activeState?.volumeTenths, -505)
        XCTAssertEqual(device.commands.count, 3)
    }

    func testOutputChangeAbandonsPendingAdjustment() {
        device.status()
        device.report(.volume(-505, on: .line), .volume(-680, on: .phones))
        controller.adjust(.down, fine: false, curve: .standard)
        device.status(1)
        tick(1)
        XCTAssertEqual(device.commands.count, 2)
        controller.adjust(.mute, fine: false, curve: .standard)
        tick(2)
        device.report(.mute(true, on: .phones))
        tick(4)
        XCTAssertEqual(device.commands.suffix(2), [ADI2Protocol.setPayload([.mute(true, on: .phones)]), read])
        XCTAssertEqual(unconfirmed, 0)
        XCTAssertEqual(controller.activeState?.muted, true)
    }
}
