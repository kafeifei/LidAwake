import AppKit
import LidAwakeCore
import XCTest
@testable import LidAwakeApp

final class ADI2CurveShortcutTests: XCTestCase {
    @MainActor
    func testHUDOffersCurveOnlyAtLimitAndResumesIgnoringClicks() async throws {
        _ = NSApplication.shared
        let hud = VolumeHUD()
        let button = hud.curveShortcut
        let panel = try XCTUnwrap(button.window)
        var opens = 0
        hud.onOpenCurve = { opens += 1 }
        var curve = ADI2VolumeCurve.standard
        curve.ceilingTenths = -320
        func display(_ tenths: Int) {
            hud.update(output: .line, state: .init(volumeTenths: tenths), curve: curve)
        }
        display(-325)
        XCTAssertTrue(button.isHidden)
        XCTAssertTrue(panel.ignoresMouseEvents)
        display(-320)
        XCTAssertFalse(button.isHidden)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
        XCTAssertEqual(opens, 1)
        XCTAssertTrue(panel.ignoresMouseEvents)
        display(-315)
        XCTAssertFalse(button.isHidden)
        hud.dismissLimit()
        XCTAssertTrue(button.isHidden)
        XCTAssertTrue(panel.ignoresMouseEvents)
        display(-320)
        display(-325)
        XCTAssertTrue(button.isHidden)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
        XCTAssertEqual(opens, 1)
    }

    @MainActor
    func testReachingCustomCeilingOffersEditingWithoutChangingVolume() async throws {
        _ = NSApplication.shared
        let row = ADI2VolumeView()
        row.curve.ceilingTenths = -350
        func shortcut() -> NSButton? {
            row.subviews.compactMap { $0 as? NSButton }.first { $0.title == "音量曲线" }
        }
        var opens = 0
        row.onOpenCurve = { opens += 1 }
        row.onVolumeChanged = { _ in XCTFail("Unexpected DAC write") }
        row.onButton = { _ in XCTFail("Unexpected volume key") }
        row.update(output: .line, state: .init(volumeTenths: -355))
        row.needsLayout = true
        row.layoutSubtreeIfNeeded()
        XCTAssertNil(shortcut())
        let up = try XCTUnwrap(row.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "提高音量" })
        let level = try XCTUnwrap(row.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "-35.5 dB" })
        let normalFrame = level.frame
        row.update(output: .line, state: .init(volumeTenths: -350))
        row.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(shortcut())
        XCTAssertFalse(up.isEnabled)
        XCTAssertEqual(level.stringValue, "-35.0 dB")
        XCTAssertTrue(row.bounds.contains(button.frame))
        XCTAssertGreaterThanOrEqual(button.frame.minY, level.frame.maxY)
        XCTAssertFalse(row.subviews.contains { $0 !== button && $0.frame.intersects(button.frame) })
        XCTAssertEqual(opens, 0)
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
        XCTAssertEqual(opens, 1)
        row.update(output: .line, state: .init(volumeTenths: -355))
        row.layoutSubtreeIfNeeded()
        XCTAssertTrue(up.isEnabled)
        XCTAssertNil(shortcut())
        XCTAssertEqual(level.frame, normalFrame)
    }

    @MainActor
    func testShortcutTracksDACReadingAcrossLockMuteAndRouteChanges() async {
        _ = NSApplication.shared
        let row = ADI2VolumeView()
        var visible: Bool { row.subviews.contains { ($0 as? NSButton)?.title == "音量曲线" } }
        let level = row.curve.ceilingTenths + 5
        row.update(output: .phones, state: .init(volumeTenths: level, muted: true, locked: true))
        XCTAssertTrue(visible)
        XCTAssertTrue(row.subviews.contains { ($0 as? NSTextField)?.stringValue == "已静音" })
        XCTAssertTrue(row.subviews.contains { ($0 as? NSTextField)?.stringValue == "已锁定" })
        row.update(output: .phones, state: nil, timedOut: true)
        XCTAssertFalse(visible)
        row.update(output: .line, state: .init(volumeTenths: level))
        XCTAssertTrue(visible)
        row.update(system: .init(device: 0, name: "Speakers", level: 1, muted: false, canAdjust: true, canMute: true))
        XCTAssertFalse(visible)
    }
}
