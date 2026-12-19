import AppKit
import XCTest
@testable import LidAwakeApp

private final class StubVolumeKeyTap: VolumeKeyListening {
    var runningMode: VolumeKeyMode?
    var supported: [VolumeKeyMode] = [.filter, .listen]
    var attempts: [VolumeKeyMode] = []

    func start(_ mode: VolumeKeyMode) -> Bool {
        attempts.append(mode)
        guard supported.contains(mode) else { return false }
        runningMode = mode
        return true
    }

    func stop() { runningMode = nil }
}

final class VolumeKeyTests: XCTestCase {
    private let tap = StubVolumeKeyTap()
    private var restoration = VolumeKeyRestoration.waiting
    private var access = VolumeKeyAccess(canFilter: false, canListen: false)
    private var checks = 0

    private func refresh(
        requested: Bool = true,
        connected: Bool = true,
        defaultOutput: Bool = true,
        hasLevel: Bool = true,
        timedOut: Bool = false
    ) -> VolumeKeyStatus {
        VolumeKeyStatus.refresh(
            requested: requested, connected: connected, defaultOutput: defaultOutput,
            hasLevel: hasLevel, timedOut: timedOut, tap: tap
        ) {
            checks += 1
            return access
        }
    }

    private func restore(at now: TimeInterval, requested: Bool = true, defaultOutput: Bool = true,
                         hasLevel: Bool = true) -> VolumeKeyStatus {
        restoration.prepareForRefresh(tap, at: now)
        let status = refresh(requested: requested, defaultOutput: defaultOutput, hasLevel: hasLevel)
        restoration.observe(status, at: now)
        return status
    }

    func testRelaunchWithSavedPreferenceRestoresAnUnprovenListenerOnlyOnce() {
        XCTAssertEqual(restore(at: 0, hasLevel: false), .reading)
        XCTAssertEqual(restore(at: 1), .needsPermission)
        access.canListen = true
        XCTAssertEqual(restore(at: 2), .running(.listen))
        XCTAssertEqual(restore(at: 2.95), .running(.listen))
        XCTAssertEqual(tap.attempts, [.listen])
        for tick in 3...20 {
            XCTAssertEqual(restore(at: Double(tick)), .running(.listen))
        }
        XCTAssertEqual(tap.attempts, [.listen, .listen])
    }

    func testEarlyKeyOrExplicitToggleCancelsStartupRecovery() {
        access.canListen = true
        XCTAssertEqual(restore(at: 0), .running(.listen))
        restoration = .finished
        XCTAssertEqual(restore(at: 4), .running(.listen))
        XCTAssertEqual(tap.attempts, [.listen])

        restoration = .waiting
        XCTAssertEqual(restore(at: 5), .running(.listen))
        XCTAssertEqual(restore(at: 5.5, requested: false), .off)
        XCTAssertEqual(restore(at: 6, requested: false), .off)
        XCTAssertNil(tap.runningMode)
        XCTAssertEqual(restore(at: 7), .running(.listen))
        XCTAssertEqual(restore(at: 12), .running(.listen))
        XCTAssertEqual(tap.attempts, [.listen, .listen])
    }

    func testStartupRecoveryRespectsRoutePermissionAndFailure() {
        access.canListen = true
        XCTAssertEqual(restore(at: 0), .running(.listen))
        XCTAssertEqual(restore(at: 1, defaultOutput: false), .otherOutput)
        XCTAssertNil(tap.runningMode)
        restoration = .waiting
        XCTAssertEqual(restore(at: 2), .running(.listen))
        access.canListen = false
        XCTAssertEqual(restore(at: 3), .needsPermission)
        XCTAssertNil(tap.runningMode)
        restoration = .waiting
        access.canListen = true
        XCTAssertEqual(restore(at: 4), .running(.listen))
        tap.supported = []
        XCTAssertEqual(restore(at: 5), .failed)
        XCTAssertNil(tap.runningMode)
        tap.supported = [.listen]
        XCTAssertEqual(restore(at: 6), .running(.listen))
    }

    func testFilteringDoesNotNeedPassiveStartupRecovery() {
        access.canFilter = true
        XCTAssertEqual(restore(at: 0), .running(.filter))
        XCTAssertEqual(restore(at: 3), .running(.filter))
        XCTAssertEqual(tap.attempts, [.filter])
    }

    func testSavedPreferenceWithoutAccessOffersSetupInsteadOfPretendingToBeOn() {
        for _ in 0..<3 {
            let state = refresh()
            XCTAssertEqual(state, .needsPermission)
            XCTAssertEqual(state.menuAction, .configure)
            XCTAssertFalse(state.isRunning)
            XCTAssertTrue(state.title.contains("输入监控"))
        }
        XCTAssertTrue(tap.attempts.isEmpty)
    }

    func testNoPermissionChecksUntilTheDeviceCanUseTheKeys() {
        XCTAssertEqual(refresh(requested: false), .off)
        XCTAssertEqual(refresh(connected: false, defaultOutput: false), .disconnected)
        XCTAssertEqual(refresh(connected: false), .checkMIDI)
        XCTAssertEqual(refresh(defaultOutput: false), .otherOutput)
        XCTAssertEqual(refresh(hasLevel: false), .reading)
        XCTAssertEqual(refresh(hasLevel: false, timedOut: true), .checkMIDI)
        XCTAssertEqual(checks, 0)
        XCTAssertTrue(tap.attempts.isEmpty)
    }

    func testInputMonitoringAloneStartsOnceAndRevocationStopsIt() {
        XCTAssertEqual(refresh(), .needsPermission)
        access.canListen = true
        XCTAssertEqual(refresh(), .running(.listen))
        XCTAssertTrue(refresh().isRunning)
        XCTAssertEqual(refresh().menuAction, .disable)
        XCTAssertEqual(tap.attempts, [.listen])
        access.canListen = false
        XCTAssertEqual(refresh(), .needsPermission)
        XCTAssertNil(tap.runningMode)
        access.canListen = true
        XCTAssertEqual(refresh(), .running(.listen))
        XCTAssertEqual(tap.attempts, [.listen, .listen])
    }

    func testPreviouslyAuthorizedUsersRetainFilteringAndCanFallBackToListening() {
        access = .init(canFilter: true, canListen: true)
        XCTAssertEqual(refresh(), .running(.filter))
        access.canFilter = false
        XCTAssertEqual(refresh(), .running(.listen))
        XCTAssertEqual(tap.attempts, [.filter, .listen])
    }

    func testFilterFailureFallsBackOnceWithoutDisruptingExistingListener() {
        tap.supported = [.listen]
        access = .init(canFilter: true, canListen: true)
        XCTAssertEqual(refresh(), .running(.listen))
        XCTAssertEqual(refresh(), .running(.listen))
        XCTAssertEqual(tap.attempts, [.filter, .listen])
    }

    func testAuthorizedButFailedTapIsDistinctFromMissingPermission() {
        access.canListen = true
        tap.supported = []
        XCTAssertEqual(refresh(), .failed)
        XCTAssertFalse(refresh().isRunning)
        XCTAssertEqual(refresh().menuAction, .configure)
        tap.supported = [.listen]
        XCTAssertEqual(refresh(), .running(.listen))
    }

    func testRouteChangesAndStaleLevelStopTheTapAndRecoveryIsAutomatic() {
        access.canFilter = true
        XCTAssertEqual(refresh(), .running(.filter))
        XCTAssertEqual(refresh(defaultOutput: false), .otherOutput)
        XCTAssertNil(tap.runningMode)
        XCTAssertEqual(refresh(), .running(.filter))
        XCTAssertEqual(refresh(connected: false, defaultOutput: false), .disconnected)
        XCTAssertNil(tap.runningMode)
        XCTAssertEqual(refresh(hasLevel: false), .reading)
        XCTAssertEqual(refresh(), .running(.filter))
        XCTAssertEqual(refresh(hasLevel: false, timedOut: true), .checkMIDI)
        XCTAssertNil(tap.runningMode)
        XCTAssertEqual(refresh(), .running(.filter))
        XCTAssertEqual(tap.attempts.count, 4)
    }

    func testDisabledPreferenceStopsAndDoesNotAutoEnableOnReconnect() {
        access.canListen = true
        XCTAssertEqual(refresh(), .running(.listen))
        XCTAssertEqual(refresh(requested: false).menuAction, .enable)
        XCTAssertNil(tap.runningMode)
        XCTAssertEqual(refresh(requested: false, connected: false), .off)
        XCTAssertEqual(refresh(requested: false), .off)
        XCTAssertEqual(tap.attempts, [.listen])
    }

    func testInvalidatedTapIsRecreated() {
        access.canListen = true
        XCTAssertEqual(refresh(), .running(.listen))
        tap.runningMode = nil
        XCTAssertEqual(refresh(), .running(.listen))
        XCTAssertEqual(tap.attempts, [.listen, .listen])
    }

    func testOnlyMediaKeysAreRequestedAndOnlyVolumeEventsAreAccepted() {
        XCTAssertEqual(VolumeKeyTap.eventMask, 1 << NSEvent.EventType.systemDefined.rawValue)
        XCTAssertEqual(VolumeKeyTap.eventMask & NSEvent.EventTypeMask.keyDown.rawValue, 0)
        XCTAssertNil(VolumeKeyEvent(subtype: 7, data: 0x0a00))
        XCTAssertNil(VolumeKeyEvent(subtype: 8, data: (Int(NX_KEYTYPE_PLAY) << 16) | 0x0a00))
        XCTAssertNil(VolumeKeyEvent(subtype: 8, data: 0x0c00))
    }

    func testPressReleaseAndRepeatOnlyAdjustWhenExpected() throws {
        for (code, key) in [(NX_KEYTYPE_SOUND_UP, VolumeKey.up),
                            (NX_KEYTYPE_SOUND_DOWN, .down), (NX_KEYTYPE_MUTE, .mute)] {
            func event(_ flags: Int) throws -> VolumeKeyEvent {
                try XCTUnwrap(VolumeKeyEvent(subtype: 8, data: Int(code) << 16 | flags))
            }
            XCTAssertEqual(try event(0x0a00).key, key)
            XCTAssertTrue(try event(0x0a00).shouldAdjust)
            XCTAssertFalse(try event(0x0b00).shouldAdjust)
            XCTAssertEqual(try event(0x0a01).shouldAdjust, key != .mute)
        }
    }
}
