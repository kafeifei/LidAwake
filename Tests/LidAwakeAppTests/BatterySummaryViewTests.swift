import AppKit
import XCTest
@testable import LidAwakeApp

final class BatterySummaryViewTests: XCTestCase {
    @MainActor
    func testThreeColumnsKeepInputAndRatingTogetherWithAChargeLimit() async throws {
        _ = NSApplication.shared
        let view = BatterySummaryView()
        let snapshot = BatterySnapshot(
            percentage: 72, isCharging: true, isCharged: false, isOnACPower: true,
            timeToEmptyMinutes: nil, timeToFullMinutes: 63,
            adapterCapacityWatts: 96, systemLoadWatts: 18, externalInputWatts: 42, batteryWatts: 24
        )
        view.update(with: snapshot, chargeLimit: 80)
        XCTAssertEqual(view.frame.size, NSSize(width: NanoDashboard.contentWidth, height: 126))
        let labels = view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        let accessible = try XCTUnwrap(view.accessibilityLabel())
        XCTAssertTrue(labels.contains("充电中 · 还需 18 分钟"))
        XCTAssertTrue(accessible.contains("预计 18 分钟后充至 80%"))
        XCTAssertFalse(labels.contains { $0.contains("预计") })
        for text in ["72%", "42.0 / 96 W", "18.0 W", "+24.0 W"] {
            XCTAssertTrue(labels.contains(text), text)
        }
        XCTAssertTrue(accessible.contains("实时输入 42.0 W"))
        XCTAssertTrue(accessible.contains("适配器额定功率 96 W"))
        XCTAssertFalse(labels.contains("96 W"))
        let icons = view.subviews.compactMap { $0 as? NSImageView }.filter { $0.frame.minY >= 30 }
        let headings = view.subviews.compactMap { $0 as? NSTextField }.filter { $0.frame.minY == 69 }
        XCTAssertEqual(headings.map(\.stringValue), ["电源输入", "整机功耗", "电池净功率"])
        for (icon, title) in zip(icons, headings) {
            XCTAssertLessThan(icon.frame.maxX, title.frame.minX)
            XCTAssertEqual(icon.frame.midY, title.frame.midY, accuracy: 1)
            XCTAssertLessThanOrEqual(title.intrinsicContentSize.width, title.frame.width)
        }
        XCTAssertTrue(icons.allSatisfy { $0.image != nil })
        XCTAssertEqual(Set(icons.compactMap(\.toolTip)).count, 3)
        let input = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.contains("/") })
        XCTAssertEqual(input.toolTip, icons.first?.toolTip)
        XCTAssertTrue(input.toolTip?.contains("实时输入") == true)
        XCTAssertTrue(input.toolTip?.contains("额定功率") == true)
        let value = input.attributedStringValue
        let liveFont = try XCTUnwrap(value.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let rating = try XCTUnwrap(value.string.range(of: "96"))
        let ratingIndex = NSRange(rating, in: value.string).location
        let ratingFont = try XCTUnwrap(value.attribute(.font, at: ratingIndex, effectiveRange: nil) as? NSFont)
        XCTAssertLessThan(ratingFont.pointSize, liveFont.pointSize)
        for text in ["电源", "输入", "电脑", "电池"] { XCTAssertFalse(labels.contains(text)) }
    }

    @MainActor
    func testInputAndRatingCanDisappearIndependentlyWithoutChangingLayout() async throws {
        _ = NSApplication.shared
        let view = BatterySummaryView()
        let values = view.subviews.compactMap { $0 as? NSTextField }.filter { $0.frame.minY > 80 }
        XCTAssertEqual(values.count, 3)
        let frames = values.map(\.frame)
        XCTAssertTrue(frames.allSatisfy(view.bounds.contains))
        for (a, b) in zip(frames, frames.dropFirst()) { XCTAssertLessThan(a.maxX, b.minX) }
        let plug = try XCTUnwrap(values.first)
        let samples: [(Double?, Int?, Bool, String)] = [
            (139.8, 140, true, "139.8 / 140 W"),
            (0, 96, true, "0.0 / 96 W"),
            (nil, 96, true, "— / 96 W"),
            (12.5, nil, true, "12.5 W"),
            (12.5, 0, true, "12.5 W"),
            (nil, nil, true, "—"),
            (42, 96, false, "—"),
            (42, 96, true, "42.0 / 96 W"),
        ]
        for (input, rating, connected, expected) in samples {
            view.update(with: BatterySnapshot(
                percentage: 67, isCharging: false, isCharged: false, isOnACPower: connected,
                timeToEmptyMinutes: nil, timeToFullMinutes: nil, adapterCapacityWatts: rating,
                systemLoadWatts: 130.5, externalInputWatts: input, batteryWatts: -130.5
            ))
            XCTAssertEqual(values.map(\.frame), frames)
            XCTAssertEqual(values.map(\.stringValue), [expected, "130.5 W", "-130.5 W"])
            XCTAssertTrue(values.allSatisfy { $0.intrinsicContentSize.width <= $0.frame.width })
            if !connected {
                XCTAssertFalse(view.accessibilityLabel()?.contains("96 W") == true)
                XCTAssertFalse(view.accessibilityLabel()?.contains("42.0 W") == true)
                XCTAssertTrue(plug.toolTip?.contains("未连接") == true)
            }
        }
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
        XCTAssertEqual(labels.filter { $0 == "—" }.count, 4)
        XCTAssertFalse(try XCTUnwrap(view.accessibilityLabel()).contains("8.4 W"))
        XCTAssertTrue(try XCTUnwrap(view.accessibilityLabel()).contains("正在读取电池…"))
        XCTAssertFalse(labels.contains("剩余 6 小时 17 分钟"))
        XCTAssertTrue(labels.contains("正在读取电池…"))
    }
}
