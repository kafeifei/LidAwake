import AppKit
import XCTest
@testable import LidAwakeApp

private final class StubShortcuts: VolumeKeyListening {
    var isRunning = false
    var canStart = true
    var attempts = 0

    func start() -> Bool {
        attempts += 1
        isRunning = canStart
        return isRunning
    }

    func stop() { isRunning = false }
}

final class VolumeKeyTests: XCTestCase {
    private let shortcuts = StubShortcuts()
    private let mapped = MappedVolumeKeys(keyboards: { [] }, reserve: StubShortcuts(), protect: { _ in nil }, inUseElsewhere: { false })

    private func refresh(
        mode: VolumeKeyMode = .shortcuts,
        connected: Bool = true,
        defaultOutput: Bool = true,
        hasLevel: Bool = true,
        timedOut: Bool = false
    ) -> VolumeKeyStatus {
        VolumeKeyStatus.refresh(
            mode: mode, connected: connected, defaultOutput: defaultOutput,
            hasLevel: hasLevel, timedOut: timedOut, shortcuts: shortcuts, mapped: mapped
        )
    }

    func testLegacyAccessPreferenceNeverEnablesAKeyboardMode() throws {
        let suite = "LidAwake.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(VolumeKeyMode.read(from: defaults), .menu)
        defaults.set(true, forKey: "ADI2VolumeKeysEnabled")
        XCTAssertEqual(VolumeKeyMode.read(from: defaults), .menu)
        XCTAssertEqual(VolumeKeyMode.allCases, [.menu, .shortcuts, .mappedKeys])
    }

    func testEachChoiceDisablesTheLegacyModeAndRoundTrips() throws {
        let suite = "LidAwake.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for choice in [VolumeKeyMode.shortcuts, .mappedKeys, .menu, .mappedKeys, .shortcuts, .menu] {
            defaults.set(true, forKey: "ADI2VolumeKeysEnabled")
            choice.save(to: defaults)
            XCTAssertEqual(VolumeKeyMode.read(from: defaults), choice)
            XCTAssertFalse(defaults.bool(forKey: "ADI2VolumeKeysEnabled"))
            XCTAssertEqual(defaults.bool(forKey: "ADI2MagicKeyboardVolumeKeys"), choice == .mappedKeys)
            XCTAssertEqual(defaults.bool(forKey: "ADI2VolumeShortcutsEnabled"), choice == .shortcuts)
        }
    }

    func testMenuOpensWithoutTouchingKeyboard() {
        for _ in 0..<5 {
            let state = refresh(mode: .menu)
            XCTAssertEqual(state, .off)
            XCTAssertNil(state.problem)
        }
        XCTAssertEqual(shortcuts.attempts, 0)
        XCTAssertFalse(mapped.isRunning)
    }

    func testSingleSwitchUsesPhysicalKeysAndPreservesExistingShortcutSelection() {
        XCTAssertEqual(VolumeKeyMode.menu.enabledMode, .mappedKeys)
        XCTAssertEqual(VolumeKeyMode.mappedKeys.enabledMode, .mappedKeys)
        XCTAssertEqual(VolumeKeyMode.shortcuts.enabledMode, .shortcuts)
        XCTAssertNil(VolumeKeyStatus.mappingRunning.problem)
        XCTAssertNil(VolumeKeyStatus.shortcutsRunning.problem)
        XCTAssertEqual(VolumeKeyStatus.mappingUnavailable("冲突").problem, "冲突")
        XCTAssertNotNil(VolumeKeyStatus.shortcutConflict.problem)
    }

    func testShortcutsReleaseOnRouteChangeOrReadingLoss() {
        for _ in 0..<3 { XCTAssertEqual(refresh(), .shortcutsRunning) }
        XCTAssertEqual(shortcuts.attempts, 1)
        XCTAssertEqual(refresh(defaultOutput: false), .otherOutput)
        XCTAssertFalse(shortcuts.isRunning)
        XCTAssertEqual(refresh(), .shortcutsRunning)
        XCTAssertEqual(refresh(hasLevel: false), .reading)
        XCTAssertFalse(shortcuts.isRunning)
        XCTAssertEqual(refresh(hasLevel: false, timedOut: true), .checkMIDI)
        XCTAssertEqual(refresh(), .shortcutsRunning)
        XCTAssertEqual(refresh(connected: false, defaultOutput: false), .disconnected)
        XCTAssertFalse(shortcuts.isRunning)
        XCTAssertEqual(refresh(connected: false), .checkMIDI)
        XCTAssertEqual(shortcuts.attempts, 3)
    }

    func testConflictDoesNotChangeTheSelectedMode() {
        shortcuts.canStart = false
        XCTAssertEqual(refresh(), .shortcutConflict)
        XCTAssertFalse(shortcuts.isRunning)
        XCTAssertFalse(mapped.isRunning)
        shortcuts.canStart = true
        XCTAssertEqual(refresh(), .shortcutsRunning)
        XCTAssertTrue(shortcuts.isRunning)
        XCTAssertFalse(mapped.isRunning)
    }

    func testUnavailableKeyboardNeverFallsBackToChords() {
        XCTAssertEqual(refresh(), .shortcutsRunning)
        guard case .mappingUnavailable = refresh(mode: .mappedKeys) else {
            return XCTFail("No keyboard connected")
        }
        XCTAssertFalse(shortcuts.isRunning)
        XCTAssertFalse(mapped.isRunning)
        XCTAssertEqual(refresh(mode: .menu), .off)
        XCTAssertEqual(shortcuts.attempts, 1)
    }

    func testSwitchingToMenuReleasesTheRegistration() {
        XCTAssertEqual(refresh(), .shortcutsRunning)
        XCTAssertEqual(refresh(mode: .menu), .off)
        XCTAssertFalse(shortcuts.isRunning)
        XCTAssertEqual(refresh(mode: .menu, connected: false), .off)
        XCTAssertEqual(refresh(mode: .menu), .off)
        XCTAssertFalse(shortcuts.isRunning)
        XCTAssertEqual(shortcuts.attempts, 1)
    }
}
