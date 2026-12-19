import AppKit
import XCTest
@testable import LidAwakeApp

final class OutsideClickDismissalTests: XCTestCase {
    @MainActor
    func testOnlyNewPressOutsideWindowDismissesOnce() async {
        _ = NSApplication.shared
        var count: UInt32 = 37
        var location = NSPoint(x: 850, y: 820)
        var positionReads = 0
        let watch = OutsideClickDismissal(count: { count }, pointer: {
            positionReads += 1
            return location
        })
        let frame = NSRect(x: -420, y: 24, width: 316, height: 427)
        var closes = 0
        watch.start(contains: { frame.contains($0) }, dismiss: { closes += 1 })
        watch.checkForClick()
        XCTAssertEqual(positionReads, 0)
        location = NSPoint(x: frame.midX, y: frame.midY)
        count += 1
        watch.checkForClick()
        // Dragging out or moving the pointer doesn't generate a new press.
        location = NSPoint(x: frame.maxX + 1, y: frame.midY)
        watch.checkForClick()
        XCTAssertEqual(positionReads, 1)
        XCTAssertEqual(closes, 0)
        XCTAssertTrue(watch.isWatching)
        count += 1
        watch.checkForClick()
        count += 1
        watch.checkForClick()
        XCTAssertEqual(closes, 1)
        XCTAssertEqual(positionReads, 2)
        XCTAssertFalse(watch.isWatching)
    }

    @MainActor
    func testSubmenuAndReopeningDiscardOldPresses() async {
        _ = NSApplication.shared
        var count: UInt32 = 20
        var closes = 0
        let watch = OutsideClickDismissal(count: { count }, pointer: { .zero })
        func open() { watch.start(contains: { _ in false }, dismiss: { closes += 1 }) }
        open()
        watch.stop()
        count += 1
        watch.checkForClick()
        open()
        watch.checkForClick()
        XCTAssertEqual(closes, 0)
        count += 1
        open() // a held key updated the same HUD before the next timer pass
        watch.checkForClick()
        XCTAssertEqual(closes, 1)
        open()
        watch.checkForClick()
        XCTAssertEqual(closes, 1)
        watch.stop()
        XCTAssertFalse(watch.isWatching)
    }

    @MainActor
    func testOutsideClickClosesHUDAndInvalidatesCurveShortcut() async throws {
        _ = NSApplication.shared
        var count: UInt32 = .max
        var point = NSPoint.zero
        let watch = OutsideClickDismissal(count: { count }, pointer: { point })
        let hud = VolumeHUD(outsideClick: watch)
        defer { hud.dismiss() }
        let button = hud.curveShortcut
        let window = try XCTUnwrap(button.window)
        var opens = 0
        hud.onOpenCurve = { opens += 1 }
        hud.update(output: .line, state: .init(volumeTenths: -250), curve: .standard)
        XCTAssertFalse(button.isHidden)
        XCTAssertFalse(window.ignoresMouseEvents)
        watch.start(contains: { window.frame.contains($0) }, dismiss: { hud.dismiss() })
        point = NSPoint(x: window.frame.midX, y: window.frame.midY)
        count &+= 1
        watch.checkForClick()
        XCTAssertTrue(watch.isWatching)
        point.x = window.frame.minX - 1
        count += 1
        watch.checkForClick()
        XCTAssertFalse(watch.isWatching)
        XCTAssertTrue(button.isHidden)
        XCTAssertTrue(window.ignoresMouseEvents)
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
        XCTAssertEqual(opens, 0)
    }
}
