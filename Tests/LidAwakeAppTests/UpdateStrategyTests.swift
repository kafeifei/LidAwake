import AppKit
import XCTest
@testable import LidAwakeApp

final class UpdateStrategyTests: XCTestCase {
    func testPendingUpdateFormatting() {
        let regular = PendingUpdate(version: "0.3.2", requiresUserAttention: false)
        XCTAssertEqual(regular.menuItemTitle, "有新版本 0.3.2…")
        XCTAssertEqual(regular.bannerTitle, "有新版本 0.3.2 · 点击更新")
        XCTAssertEqual(regular.tooltipDetail, "有新版本 0.3.2")

        let helperUpgrade = PendingUpdate(version: "0.4.0", requiresUserAttention: true)
        XCTAssertEqual(helperUpgrade.menuItemTitle, "有新版本 0.4.0…")
        XCTAssertEqual(helperUpgrade.bannerTitle, "有新版本 0.4.0 · 点击更新")
        XCTAssertEqual(helperUpgrade.tooltipDetail, "有新版本 0.4.0（需确认并更新后台服务）")
    }

    func testSilentInstallGateRunsImmediatelyWhenIdleAndDefersWhileBusy() {
        let gate = SilentInstallGate()
        var runs = 0

        let idle = UpdateIdleState(popoverOpen: false, curveWindowOpen: false, modalOpen: false)
        XCTAssertTrue(gate.enqueue(version: "0.3.2", install: { runs += 1 }, idleState: idle))
        XCTAssertEqual(runs, 1)
        XCTAssertFalse(gate.hasPendingInstall)
        XCTAssertNil(gate.pendingVersion)

        for busy in [
            UpdateIdleState(popoverOpen: true, curveWindowOpen: false, modalOpen: false),
            UpdateIdleState(popoverOpen: false, curveWindowOpen: true, modalOpen: false),
            UpdateIdleState(popoverOpen: false, curveWindowOpen: false, modalOpen: true),
        ] {
            let before = runs
            XCTAssertFalse(gate.enqueue(version: "0.3.3", install: { runs += 1 }, idleState: busy))
            XCTAssertEqual(runs, before)
            XCTAssertTrue(gate.hasPendingInstall)
            XCTAssertEqual(gate.pendingVersion, "0.3.3")
            XCTAssertTrue(gate.flushIfIdle(idle))
            XCTAssertEqual(runs, before + 1)
            XCTAssertFalse(gate.hasPendingInstall)
        }

        // Multiple blockers: stays deferred until all clear.
        var reentrantCalls = 0
        XCTAssertFalse(gate.enqueue(version: "0.3.4", install: {
            runs += 1
            if gate.flushIfIdle(idle) {
                reentrantCalls += 1
            }
        }, idleState: UpdateIdleState(popoverOpen: true, curveWindowOpen: true, modalOpen: true)))
        XCTAssertFalse(gate.flushIfIdle(UpdateIdleState(popoverOpen: false, curveWindowOpen: true, modalOpen: true)))
        XCTAssertFalse(gate.flushIfIdle(UpdateIdleState(popoverOpen: false, curveWindowOpen: false, modalOpen: true)))
        XCTAssertTrue(gate.flushIfIdle(idle))
        XCTAssertEqual(reentrantCalls, 0)
        XCTAssertFalse(gate.flushIfIdle(idle))

        // Clearing drops a queued install without invoking it.
        let beforeClear = runs
        XCTAssertFalse(gate.enqueue(version: "0.3.5", install: { runs += 1 },
                                    idleState: UpdateIdleState(popoverOpen: true, curveWindowOpen: false, modalOpen: false)))
        gate.clear()
        XCTAssertFalse(gate.hasPendingInstall)
        XCTAssertNil(gate.pendingVersion)
        XCTAssertFalse(gate.flushIfIdle(idle))
        XCTAssertEqual(runs, beforeClear)
    }

    @MainActor
    func testCurveWindowControllerNotifiesOnClose() async {
        _ = NSApplication.shared
        let controller = ADI2CurveWindowController()
        var closed = false
        controller.onClose = { closed = true }
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertTrue(closed)
    }

    @MainActor
    func testDashboardUpdateRowAndBadgeDotLayoutAndRecovery() async throws {
        _ = NSApplication.shared
        let configs: [(Bool, NSSize?)] = [
            (true, NSSize(width: 366, height: 502)),
            (false, nil),
        ]
        for (hasBattery, expectedLaptopSize) in configs {
            let panel = NanoDashboard(
                battery: hasBattery ? BatterySummaryView() : nil,
                limit: nil,
                volume: ADI2VolumeView()
            )
            let baseSize = panel.frame.size
            if let expectedLaptopSize {
                XCTAssertEqual(baseSize, expectedLaptopSize)
            }
            var recordedSizes: [NSSize] = []
            panel.onSizeChange = { recordedSizes.append($0) }

            XCTAssertNil(panel.pendingUpdate)
            XCTAssertTrue(panel.updateButton.isHidden)
            XCTAssertEqual(panel.more.toolTip, "更多设置")
            XCTAssertTrue(panel.subviews.allSatisfy { panel.bounds.contains($0.frame) })

            let dot = try XCTUnwrap(panel.subviews.first { view in
                view !== panel.more && view.frame.size == NSSize(width: 6, height: 6)
            })
            XCTAssertTrue(dot.isHidden)
            XCTAssertTrue(panel.more.frame.contains(dot.frame))

            // Regular pending update.
            let regular = PendingUpdate(version: "0.3.2", requiresUserAttention: false)
            panel.updatePendingUpdate(regular)
            XCTAssertEqual(panel.pendingUpdate, regular)
            XCTAssertFalse(dot.isHidden)
            XCTAssertFalse(panel.updateButton.isHidden)
            XCTAssertEqual(panel.updateButton.title, "有新版本 0.3.2 · 点击更新")
            XCTAssertEqual(panel.frame.height, baseSize.height + 22)
            XCTAssertGreaterThanOrEqual(panel.updateButton.frame.minY, panel.more.frame.maxY)
            XCTAssertTrue(panel.more.toolTip?.contains("0.3.2") == true)
            XCTAssertTrue(panel.subviews.allSatisfy { panel.bounds.contains($0.frame) })

            // Dot must pass clicks through to `more`.
            let window = NSWindow(
                contentRect: panel.bounds,
                styleMask: [],
                backing: .buffered,
                defer: true
            )
            window.contentView = panel
            defer { window.contentView = nil }
            let dotCenter = NSPoint(x: dot.frame.midX, y: dot.frame.midY)
            let dotInPanelSuperview = panel.convert(dotCenter, to: panel.superview)
            XCTAssertNil(dot.hitTest(dotCenter))
            XCTAssertTrue(panel.hitTest(dotInPanelSuperview) === panel.more)

            // Helper-upgrade update surfaces admin confirmation hint.
            let helperUpdate = PendingUpdate(version: "0.4.0", requiresUserAttention: true)
            panel.updatePendingUpdate(helperUpdate)
            XCTAssertTrue(panel.updateButton.toolTip?.contains("后台服务") == true)
            XCTAssertTrue(panel.updateButton.accessibilityLabel()?.contains("后台服务") == true)
            XCTAssertTrue(panel.more.toolTip?.contains("后台服务") == true)

            // Simultaneous error and update banner do not overlap.
            panel.showState("后台服务无响应", color: .systemRed, displayError: true)
            XCTAssertEqual(panel.frame.height, baseSize.height + 44)
            let fields = panel.subviews.compactMap { $0 as? NSTextField }
            let errorLabel = try XCTUnwrap(fields.first { $0.stringValue == "后台服务无响应" })
            XCTAssertFalse(errorLabel.isHidden)
            XCTAssertFalse(panel.updateButton.frame.intersects(errorLabel.frame))
            XCTAssertTrue(panel.subviews.allSatisfy { panel.bounds.contains($0.frame) })

            // Clearing both restores original exact height.
            panel.updatePendingUpdate(nil)
            panel.showState("正常", color: NanoStyle.cpu)
            XCTAssertNil(panel.pendingUpdate)
            XCTAssertTrue(dot.isHidden)
            XCTAssertTrue(panel.updateButton.isHidden)
            XCTAssertTrue(errorLabel.isHidden)
            XCTAssertEqual(panel.more.toolTip, "更多设置")
            XCTAssertEqual(panel.frame.size, baseSize)
            XCTAssertEqual(recordedSizes.last, baseSize)
        }
    }
}
