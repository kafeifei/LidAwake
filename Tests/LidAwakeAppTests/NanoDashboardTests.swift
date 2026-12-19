import AppKit
import XCTest
@testable import LidAwakeApp

final class NanoDashboardTests: XCTestCase {
    @MainActor
    func testDesktopStillHasVolumeAndMetersWithoutADAC() async throws {
        _ = NSApplication.shared
        let volume = ADI2VolumeView()
        let panel = NanoDashboard(battery: nil, limit: nil, volume: volume)
        let slider = try XCTUnwrap(volume.subviews.compactMap { $0 as? NSSlider }.first)
        let buttons = volume.subviews.compactMap { $0 as? NSButton }
        let labels = volume.subviews.compactMap { $0 as? NSTextField }
        XCTAssertTrue(volume.superview === panel)
        XCTAssertTrue(panel.meters.superview === panel)
        XCTAssertNil(panel.session.superview)
        XCTAssertTrue(panel.subviews.allSatisfy { panel.bounds.contains($0.frame) })
        let speaker = SystemVolume(device: 0, name: "Mac Studio Speakers", level: 0.25,
                                   muted: false, canAdjust: true, canMute: true)
        volume.update(system: speaker)
        XCTAssertTrue(slider.isEnabled)
        XCTAssertTrue(buttons.allSatisfy(\.isEnabled))
        XCTAssertEqual(slider.doubleValue, 0.25)
        XCTAssertTrue(labels.contains { $0.stringValue == "25%" })
        volume.update(system: .init(device: 1, name: "HDMI", level: nil, muted: nil,
                                    canAdjust: false, canMute: false))
        XCTAssertFalse(slider.isEnabled)
        XCTAssertTrue(labels.contains { $0.stringValue == "固定音量" })
        XCTAssertTrue(buttons.allSatisfy { !$0.isEnabled })
        volume.update(output: .phones, state: .init(volumeTenths: -380))
        XCTAssertTrue(slider.isEnabled)
        XCTAssertTrue(labels.contains { $0.stringValue == "-38.0 dB" })
        volume.update(system: nil)
        XCTAssertFalse(slider.isEnabled)
        XCTAssertTrue(labels.contains { $0.stringValue == "无设备" })
        XCTAssertFalse(volume.isHidden)
    }

    @MainActor
    func testCompactStatusAppearanceAndSelectionPersist() async throws {
        _ = NSApplication.shared
        let suite = "com.kafeifei.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let nano = NanoController(defaults: defaults)
        let menu = nano.displayMenu()
        XCTAssertEqual(NanoMetric.load(from: defaults), Set(NanoMetric.allCases))
        for metric in NanoMetric.allCases {
            let item = try XCTUnwrap(menu.item(withTitle: metric.title))
            XCTAssertEqual(item.state, .on)
            menu.performActionForItem(at: menu.index(of: item))
        }
        XCTAssertEqual(NanoMetric.load(from: defaults), [])
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "紧凑圆环"))
        let reloaded = NanoController(defaults: defaults)
        XCTAssertEqual(reloaded.displayMenu().item(withTitle: "紧凑圆环")?.state, .on)
    }

    @MainActor
    func testDesktopBarOnlyUsesMetricWidthAndKeepsAnEntryWhenEmpty() async throws {
        _ = NSApplication.shared
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let icon = BatteryMenuBarIcon.desktop(hasMetrics: true, showsUpdateBadge: false, appearance: appearance)
        XCTAssertNil(icon)
        for rings in [true, false] {
            let bar = NanoBar(metrics: Set(NanoMetric.allCases), snapshot: NanoSnapshot(), rings: rings)
            let image = try XCTUnwrap(bar.image(beside: icon, appearance: appearance))
            XCTAssertEqual(image.size.width, rings ? 97 : 64)
            XCTAssertNotNil(image.tiffRepresentation)
        }
        for metrics in [true, false] {
            let badge = BatteryMenuBarIcon.desktop(hasMetrics: metrics, showsUpdateBadge: true, appearance: appearance)
            XCTAssertNotNil(badge?.tiffRepresentation)
        }
        let fallback = BatteryMenuBarIcon.desktop(hasMetrics: false, showsUpdateBadge: false, appearance: appearance)
        let emptyBar = NanoBar(metrics: [], snapshot: NanoSnapshot())
        XCTAssertNotNil(emptyBar.image(beside: fallback, appearance: appearance)?.tiffRepresentation)
    }

    @MainActor
    func testBarRenderingWithBatteryAndBadge() async throws {
        _ = NSApplication.shared
        let all = Set(NanoMetric.allCases)
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let sample = NanoSnapshot(cpu: 29, memory: MemoryStats(totalBytes: 100, usedBytes: 28), gpu: 100,
                                  network: NetworkThroughput(bytesInPerSec: .max, bytesOutPerSec: 0))
        let bar = NanoBar(metrics: all, snapshot: sample)
        XCTAssertEqual(bar.gauges.map(\.value), [29, 28, 100])
        XCTAssertEqual(NanoBar.shortRate(2_411_725), "2.3M")
        XCTAssertEqual(NanoBar.shortRate(.max), "16E")
        for plugged in [false, true] {
            let icon = BatteryMenuBarIcon.make(percentage: 100, isCharging: plugged, isOnACPower: plugged,
                                               showsUpdateBadge: true, appearance: appearance)
            let mini = try XCTUnwrap(bar.image(beside: icon, appearance: appearance))
            let rings = try XCTUnwrap(NanoBar(metrics: all, snapshot: sample, rings: true)
                .image(beside: icon, appearance: appearance))
            XCTAssertLessThan(mini.size.width, rings.size.width)
            XCTAssertNotNil(mini.tiffRepresentation)
            XCTAssertNotNil(rings.tiffRepresentation)
            XCTAssertTrue(NanoBar(metrics: [], snapshot: sample).image(beside: icon, appearance: appearance) === icon)
        }
    }
}
