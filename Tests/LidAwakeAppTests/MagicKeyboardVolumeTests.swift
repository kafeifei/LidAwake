import AppKit
import Carbon.HIToolbox
import XCTest
@testable import LidAwakeApp

private final class TestVolumeKeyboard: VolumeKeyboard {
    let registryID: UInt64 = 42
    var mappings: [[String: UInt64]]? = []
    var writes: [[[String: UInt64]]] = []
    var allowWrite = true
    var writeThenFail = false
    func write(_ rows: [[String: UInt64]]) -> Bool {
        writes.append(rows)
        if allowWrite { mappings = rows }
        return allowWrite && (!writeThenFail || rows.isEmpty)
    }
}

private final class TestVolumeHotKeys: VolumeKeyListening {
    var isRunning = false
    var allowed = true
    var starts = 0
    func start() -> Bool {
        starts += 1
        isRunning = allowed
        return isRunning
    }
    func stop() { isRunning = false }
}

private final class TestVolumeGuard: VolumeMappingGuard {
    var alive = true
    func disarm() { alive = false }
}

final class MagicKeyboardVolumeTests: XCTestCase {
    private let device = TestVolumeKeyboard()
    private let keys = TestVolumeHotKeys()
    private let chords = TestVolumeHotKeys()
    private var guardAvailable = true
    private var guards: [TestVolumeGuard] = []
    private var enumerations = 0
    private var inUseElsewhere = false
    private lazy var devices: [VolumeKeyboard] = [device]
    private lazy var mapped = MappedVolumeKeys(keyboards: { [unowned self] in
        self.enumerations += 1
        return self.devices
    }, reserve: keys, protect: { [unowned self] id in
        XCTAssertEqual(id, self.device.registryID)
        guard self.guardAvailable else { return nil }
        let item = TestVolumeGuard()
        self.guards.append(item)
        return item
    }, inUseElsewhere: { [unowned self] in self.inUseElsewhere })

    private func refresh(_ mode: VolumeKeyMode = .mappedKeys, connected: Bool = true,
                         isDefault: Bool = true, valid: Bool = true, paused: Bool = false) -> VolumeKeyStatus {
        VolumeKeyStatus.refresh(mode: mode, connected: connected, defaultOutput: isDefault, hasLevel: valid,
                                timedOut: false, shortcuts: chords, mapped: mapped,
                                mappingPaused: paused)
    }

    func testOnlyVolumeConsumerUsagesAndReservedFunctionKeys() {
        XCTAssertEqual(MappedVolumeKeys.rows.compactMap { $0["HIDKeyboardModifierMappingSrc"] },
                       [0xC000000E2, 0xC000000EA, 0xC000000E9])
        XCTAssertEqual(MappedVolumeKeys.rows.compactMap { $0["HIDKeyboardModifierMappingDst"] },
                       [0x70000006D, 0x70000006E, 0x70000006F])
        let keys = MappedVolumeKeys.bindings
        XCTAssertEqual(keys.map(\.key), [.mute, .down, .up, .down, .up])
        XCTAssertEqual(keys.map(\.code), [kVK_F18, kVK_F19, kVK_F20, kVK_F19, kVK_F20])
        XCTAssertEqual(keys.map(\.fine), [false, false, false, true, true])
        let fine = UInt32(optionKey | shiftKey)
        XCTAssertEqual(keys.map(\.modifiers), [0, 0, 0, fine, fine])
        XCTAssertNotEqual(MappedVolumeKeys.signature, VolumeShortcuts.signature)
    }

    func testOtherModesAndUnreadyRoutesNeverEnumerateOrWrite() {
        XCTAssertEqual(refresh(.shortcuts), .shortcutsRunning)
        XCTAssertEqual(refresh(.menu), .off)
        XCTAssertEqual(refresh(isDefault: false), .otherOutput)
        XCTAssertEqual(refresh(connected: false), .checkMIDI)
        XCTAssertEqual(refresh(valid: false), .reading)
        XCTAssertEqual(refresh(paused: true), .mappingPaused)
        XCTAssertEqual(enumerations, 0)
        XCTAssertTrue(device.writes.isEmpty)
    }

    func testReleasesOnEveryRouteChangeAndDoesNotEnableChords() {
        for _ in 0..<3 { XCTAssertEqual(refresh(), .mappingRunning) }
        XCTAssertEqual(keys.starts, 1)
        XCTAssertEqual(device.writes, [MappedVolumeKeys.rows])
        XCTAssertEqual(refresh(isDefault: false), .otherOutput)
        XCTAssertEqual(device.mappings, [])
        XCTAssertFalse(keys.isRunning)
        XCTAssertFalse(guards[0].alive)
        XCTAssertEqual(refresh(), .mappingRunning)
        XCTAssertEqual(refresh(valid: false), .reading)
        XCTAssertEqual(device.mappings, [])
        XCTAssertEqual(refresh(), .mappingRunning)
        XCTAssertEqual(refresh(paused: true), .mappingPaused)
        XCTAssertEqual(device.mappings, [])
        XCTAssertEqual(refresh(), .mappingRunning)
        XCTAssertEqual(refresh(.menu), .off)
        XCTAssertEqual(device.mappings, [])
        XCTAssertEqual(chords.starts, 0)
        XCTAssertTrue(guards.allSatisfy { !$0.alive })
    }

    func testNeverOverwritesExistingOrUnreadableTables() {
        let existing = [["example": UInt64(1)]]
        let partial = Array(MappedVolumeKeys.rows.dropLast())
        for original in [existing, MappedVolumeKeys.rows + existing, partial, nil] {
            device.mappings = original
            XCTAssertNotNil(refresh().problem)
            mapped.stop()
            XCTAssertEqual(device.mappings, original)
        }
        XCTAssertTrue(device.writes.isEmpty)
        XCTAssertTrue(guards.isEmpty)
        XCTAssertEqual(keys.starts, 0)
    }

    func testLeftoverMappingFromAnEndedSessionIsClearedAndWrittenAgain() {
        // The service may return the rows in any order.
        device.mappings = MappedVolumeKeys.rows.reversed()
        XCTAssertEqual(refresh(), .mappingRunning)
        XCTAssertEqual(device.writes, [[], MappedVolumeKeys.rows])
        XCTAssertTrue(keys.isRunning)
        XCTAssertTrue(guards[0].alive)
        XCTAssertEqual(refresh(paused: true), .mappingPaused)
        XCTAssertEqual(device.mappings, [])
        XCTAssertEqual(refresh(), .mappingRunning)
    }

    func testLeftoverMappingWaitsForItsOwnerWithoutBlockingRetries() {
        device.mappings = MappedVolumeKeys.rows
        inUseElsewhere = true
        for _ in 0..<2 { XCTAssertNotNil(refresh().problem) }
        XCTAssertTrue(device.writes.isEmpty)
        XCTAssertEqual(device.mappings, MappedVolumeKeys.rows)
        XCTAssertEqual(keys.starts, 0)
        inUseElsewhere = false
        XCTAssertEqual(refresh(), .mappingRunning)
    }

    func testLeftoverMappingThatCannotBeClearedReportsFailure() {
        device.mappings = MappedVolumeKeys.rows
        device.allowWrite = false
        XCTAssertNotNil(refresh().problem)
        XCTAssertNotNil(refresh().problem)
        XCTAssertEqual(device.writes.count, 1)
        XCTAssertFalse(keys.isRunning)
        XCTAssertTrue(guards.isEmpty)
    }

    func testNoAutomaticChoiceBetweenTwoKeyboardsAndNoKeysReservedWhenDisconnected() {
        devices = []
        XCTAssertNotNil(refresh().problem)
        XCTAssertTrue(device.writes.isEmpty)
        devices = [device, TestVolumeKeyboard()]
        XCTAssertNotNil(refresh().problem)
        XCTAssertTrue(device.writes.isEmpty)
        XCTAssertEqual(keys.starts, 0)
        mapped.stop()
        devices = [device]
        XCTAssertEqual(refresh(), .mappingRunning)
        devices = []
        device.mappings = []
        XCTAssertNotNil(refresh().problem)
        XCTAssertFalse(keys.isRunning)
        XCTAssertFalse(guards[0].alive)
        devices = [device]
        XCTAssertEqual(refresh(), .mappingRunning)
    }

    func testConflictAndGuardFailureLeaveKeyboardUntouched() {
        keys.allowed = false
        XCTAssertNotNil(refresh().problem)
        XCTAssertNotNil(refresh().problem)
        XCTAssertEqual(keys.starts, 1)
        XCTAssertTrue(guards.isEmpty)
        mapped.stop()
        keys.allowed = true
        guardAvailable = false
        XCTAssertNotNil(refresh().problem)
        XCTAssertTrue(device.writes.isEmpty)
        XCTAssertFalse(keys.isRunning)
    }

    func testFailedWriteReleasesHotKeysAndUnwindsPartialChanges() {
        device.allowWrite = false
        XCTAssertNotNil(refresh().problem)
        XCTAssertFalse(keys.isRunning)
        XCTAssertFalse(guards[0].alive)
        mapped.stop()
        device.allowWrite = true
        device.writeThenFail = true
        XCTAssertNotNil(refresh().problem)
        XCTAssertEqual(device.mappings, [])
        XCTAssertFalse(guards[1].alive)
        XCTAssertFalse(keys.isRunning)
    }

    func testExternalChangeReleasesKeysWithoutFightingOtherApps() {
        XCTAssertEqual(refresh(), .mappingRunning)
        let outside = [["HIDKeyboardModifierMappingSrc": UInt64(1), "HIDKeyboardModifierMappingDst": 2]]
        device.mappings = MappedVolumeKeys.rows + outside
        XCTAssertNotNil(refresh().problem)
        XCTAssertFalse(keys.isRunning)
        XCTAssertFalse(guards[0].alive)
        XCTAssertEqual(device.mappings, outside)
        XCTAssertNotNil(refresh().problem)
        XCTAssertEqual(keys.starts, 1)
        mapped.stop()
        XCTAssertEqual(device.mappings, outside)
    }

    func testCleanupFailureDoesNotForgetOwnershipAndCanBeRetried() {
        XCTAssertEqual(refresh(), .mappingRunning)
        device.allowWrite = false
        mapped.stop()
        XCTAssertTrue(guards[0].alive)
        XCTAssertFalse(keys.isRunning)
        device.allowWrite = true
        mapped.stop()
        XCTAssertEqual(device.mappings, [])
        XCTAssertFalse(guards[0].alive)
    }

    func testLostGuardReleasesMappingAndStopsUntilExplicitRetry() {
        XCTAssertEqual(refresh(), .mappingRunning)
        guards[0].alive = false
        XCTAssertNotNil(refresh().problem)
        XCTAssertEqual(device.mappings, [])
        XCTAssertFalse(keys.isRunning)
        XCTAssertNotNil(refresh().problem)
        XCTAssertEqual(keys.starts, 1)
    }
}
