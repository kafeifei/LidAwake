import AppKit
import XCTest
@testable import LidAwakeApp

final class BatterySummaryViewTests: XCTestCase {
    @MainActor
    func testAllFourReadingsRemainDistinctWithAChargeLimit() async throws {
        _ = NSApplication.shared
        let view = BatterySummaryView()
        let snapshot = BatterySnapshot(
            percentage: 72, isCharging: true, isCharged: false, isOnACPower: true,
            timeToEmptyMinutes: nil, timeToFullMinutes: 63,
            adapterCapacityWatts: 96, systemLoadWatts: 18, externalInputWatts: 42, batteryWatts: 24
        )
        view.update(with: snapshot, chargeLimit: 80)
        XCTAssertEqual(view.frame.size, NSSize(width: 294, height: 77))
        let labels = view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        let accessible = try XCTUnwrap(view.accessibilityLabel())
        for text in ["72%", "预计 18 分钟后充至 80%", "96 W", "42.0 W", "18.0 W", "+24.0 W"] {
            XCTAssertTrue(labels.contains(text), text)
            XCTAssertTrue(accessible.contains(text), text)
        }
        XCTAssertEqual(view.subviews.compactMap { ($0 as? NSImageView)?.image }.count, 4)
    }

    @MainActor
    func testUnpluggedAndMissingDataDoNotLeaveStaleReadings() async throws {
        _ = NSApplication.shared
        let view = BatterySummaryView()
        view.update(with: BatterySnapshot(
            percentage: 54, isCharging: false, isCharged: false, isOnACPower: false,
            timeToEmptyMinutes: 377, timeToFullMinutes: nil,
            adapterCapacityWatts: nil, systemLoadWatts: 8.4, externalInputWatts: nil, batteryWatts: -8.4
        ))
        let accessible = try XCTUnwrap(view.accessibilityLabel())
        for text in ["未连接", "实时输入 —", "6 小时 17 分钟", "-8.4 W"] {
            XCTAssertTrue(accessible.contains(text), text)
        }

        view.update(with: nil)
        let labels = view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertEqual(labels.filter { $0 == "—" }.count, 5)
        XCTAssertFalse(try XCTUnwrap(view.accessibilityLabel()).contains("8.4 W"))
        XCTAssertTrue(labels.contains("正在读取电池…"))
    }
}
