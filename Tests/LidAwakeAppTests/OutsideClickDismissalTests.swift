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

    func testPopoverHitRegionCoversTopOfMenuBarAndPopoverEdges() {
        let region = PopoverHitRegion(
            popoverFrame: NSRect(x: 1000, y: 550, width: 348, height: 467),
            statusItemFrame: NSRect(x: 1200, y: 1050, width: 80, height: 30),
            screenTopY: 1080
        )
        // Top edge and interior of menu bar strip (including above button.bounds).
        XCTAssertTrue(region.contains(NSPoint(x: 1240, y: 1080)))
        XCTAssertTrue(region.contains(NSPoint(x: 1240, y: 1079)))
        XCTAssertTrue(region.contains(NSPoint(x: 1200, y: 1050)))
        XCTAssertTrue(region.contains(NSPoint(x: 1280, y: 1080)))
        // Inclusive popover edges.
        XCTAssertTrue(region.contains(NSPoint(x: 1000, y: 550)))
        XCTAssertTrue(region.contains(NSPoint(x: 1348, y: 1017)))
        // Adjacent menu bar items and points outside the popover.
        XCTAssertFalse(region.contains(NSPoint(x: 1199, y: 1079)))
        XCTAssertFalse(region.contains(NSPoint(x: 1281, y: 1079)))
        XCTAssertFalse(region.contains(NSPoint(x: 999, y: 700)))
        XCTAssertFalse(region.contains(NSPoint(x: 1240, y: 1081)))
    }

    @MainActor
    func testDashboardPanelIsActivatingAndKeepsActiveBackdrop() async {
        _ = NSApplication.shared
        let dashboard = NanoDashboard(battery: nil, limit: nil, volume: ADI2VolumeView())
        let panel = DashboardPanel(dashboard: dashboard)
        defer { panel.orderOut(nil) }

        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.canBecomeMain)
        XCTAssertFalse(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(panel.level, .statusBar)
        XCTAssertFalse(panel.isFloatingPanel)
        XCTAssertFalse(panel.becomesKeyOnlyIfNeeded)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertEqual(panel.backdrop.state, .active)
        XCTAssertEqual(panel.backdrop.material, .popover)

        var cancels = 0
        panel.onCancel = { cancels += 1 }
        panel.cancelOperation(nil)
        XCTAssertEqual(cancels, 1)

        let nextSize = NSSize(width: 348, height: 500)
        panel.updateSize(nextSize, visibleFrame: NSRect(x: 0, y: 0, width: 1920, height: 1050))
        XCTAssertEqual(panel.frame.size, nextSize)
        XCTAssertEqual(panel.backdrop.frame.size, nextSize)
        XCTAssertEqual(dashboard.frame.size, nextSize)
    }

    func testDashboardPanelPlacementCentersUnderAnchorAndClampsToVisibleFrame() {
        let visible = NSRect(x: 0, y: 66, width: 1920, height: 984)
        let size = NSSize(width: 348, height: 467)

        let centered = DashboardPanelPlacement.frame(
            for: size,
            anchor: NSRect(x: 920, y: 1054, width: 80, height: 22),
            visibleFrame: visible
        )
        XCTAssertEqual(centered.midX, 960, accuracy: 0.5)
        XCTAssertEqual(centered.maxY, visible.maxY - 6)

        let rightEdge = DashboardPanelPlacement.frame(
            for: size,
            anchor: NSRect(x: 1850, y: 1054, width: 60, height: 22),
            visibleFrame: visible
        )
        XCTAssertEqual(rightEdge.maxX, visible.maxX - 8)

        let leftEdge = DashboardPanelPlacement.frame(
            for: size,
            anchor: NSRect(x: 10, y: 1054, width: 60, height: 22),
            visibleFrame: visible
        )
        XCTAssertEqual(leftEdge.minX, visible.minX + 8)

        let grown = DashboardPanelPlacement.resizedFrame(
            from: centered,
            to: NSSize(width: 348, height: 500),
            visibleFrame: visible
        )
        XCTAssertEqual(grown.maxY, centered.maxY)
        XCTAssertGreaterThanOrEqual(grown.minY, visible.minY + 8)

        let shrunk = DashboardPanelPlacement.resizedFrame(
            from: grown,
            to: size,
            visibleFrame: visible
        )
        XCTAssertEqual(shrunk.maxY, centered.maxY)
    }

    func testOneClickThatClosesOnFocusLossDoesNotReopen() {
        var count: UInt32 = 5
        var time: TimeInterval = 100
        var filter = SameClickFilter(count: { count }, now: { time })
        XCTAssertFalse(filter.alreadyClosed())
        // Focus loss and the status item action come from the same press.
        count = 6
        filter.didClose()
        time += 0.008
        XCTAssertTrue(filter.alreadyClosed())
        XCTAssertFalse(filter.alreadyClosed())
        // A quick second click opens the dashboard again.
        filter.didClose()
        count = 7
        time += 0.1
        XCTAssertFalse(filter.alreadyClosed())
        // Focus was lost without a click, then the item was pressed by keyboard.
        filter.didClose()
        time += 1
        XCTAssertFalse(filter.alreadyClosed())
    }
}
