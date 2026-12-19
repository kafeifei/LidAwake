import AppKit
import XCTest
import LidAwakeCore
@testable import LidAwakeApp

final class NanoAppearanceTests: XCTestCase {
    @MainActor
    func testBatteryUsesMatchingGaugeInBothMenuBarStyles() async throws {
        _ = NSApplication.shared
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            for rings in [true, false] {
                let gauge = NanoGauge(rings: rings)
                let bar = NanoBar(metrics: [.cpu, .memory, .gpu], snapshot: NanoSnapshot(), rings: rings)
                var widths: Set<CGFloat> = []
                for (value, charging, plugged) in [(nil, false, false), (0, false, false), (7, false, false),
                                                   (72, true, true), (80, false, true), (100, false, true)] {
                    let icon = BatteryMenuBarIcon.make(percentage: value, isCharging: charging, isOnACPower: plugged,
                                                        rings: rings, appearance: appearance)
                    XCTAssertEqual(icon.size.width, gauge.markWidth, "The battery needs only one gauge, with no label.")
                    let combined = try XCTUnwrap(bar.image(beside: icon, appearance: appearance))
                    widths.insert(combined.size.width)
                    XCTAssertEqual(combined.size.width - icon.size.width, (rings ? 1 : 3) * gauge.pitch)
                    XCTAssertGreaterThanOrEqual(gauge.gap, rings ? 8 : 5)
                    XCTAssertEqual(combined.size.height, 22)
                    XCTAssertNotNil(combined.tiffRepresentation)
                }
                XCTAssertEqual(widths.count, 1)
            }
        }
    }

    @MainActor
    func testPowerStatesRemainDistinctInsideOneGauge() async throws {
        _ = NSApplication.shared
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            for rings in [false, true] {
                var rendered = Set<Data>()
                let states: [(Int?, Bool, Bool)] = [
                    (nil, false, false), (0, false, false), (8, false, false),
                    (70, false, false), (70, false, true), (70, true, true),
                ]
                for (level, charging, plugged) in states {
                    let image = BatteryMenuBarIcon.make(percentage: level, isCharging: charging, isOnACPower: plugged,
                                                         rings: rings, appearance: appearance)
                    rendered.insert(try XCTUnwrap(image.tiffRepresentation))
                }
                XCTAssertEqual(rendered.count, states.count)
            }
        }
    }

    func testBatterySymbolsAndClamping() {
        XCTAssertEqual(BatteryMark(nil, charging: false, plugged: false).text, "—")
        XCTAssertEqual(BatteryMark(-1, charging: false, plugged: false).text, "0%")
        XCTAssertEqual(BatteryMark(109, charging: false, plugged: false).text, "100%")
        XCTAssertEqual(BatteryMark(80, charging: false, plugged: true).symbol, "powerplug.fill")
        XCTAssertEqual(BatteryMark(80, charging: true, plugged: true).symbol, "bolt.fill")
        XCTAssertEqual(BatteryMark(80, charging: false, plugged: false).symbol, "battery.75")
        XCTAssertTrue(BatteryMark(10, charging: false, plugged: false).isLow)
        XCTAssertFalse(BatteryMark(10, charging: true, plugged: true).isLow)
        XCTAssertFalse(BatteryMark(nil, charging: false, plugged: false).isLow)
    }

    @MainActor
    func testBatteryEstimateAndPercentageDoNotOverlapWhenPowerIsRemoved() async throws {
        _ = NSApplication.shared
        let view = BatterySummaryView()
        for level in [1, 79, 100] {
            let battery = BatterySnapshot(percentage: level, isCharging: false, isCharged: level == 100,
                                         isOnACPower: false, timeToEmptyMinutes: 719, timeToFullMinutes: nil,
                                         adapterCapacityWatts: nil, systemLoadWatts: 113.2,
                                         externalInputWatts: nil, batteryWatts: -113.2)
            view.update(with: battery, chargeLimit: 80)
            let fields = view.subviews.compactMap { $0 as? NSTextField }
            let levelLabel = try XCTUnwrap(fields.first { $0.stringValue == "\(level)%" })
            let estimate = try XCTUnwrap(fields.first { $0.stringValue == "11h 59m" })
            XCTAssertEqual(estimate.toolTip, "预计还可使用 11 小时 59 分钟")
            XCTAssertTrue(view.accessibilityLabel()?.contains("预计还可使用 11 小时 59 分钟") == true)
            XCTAssertLessThan(estimate.frame.maxX, 196)
            XCTAssertLessThan(levelLabel.frame.maxX, estimate.frame.minX)
            XCTAssertTrue(fields.allSatisfy { view.bounds.contains($0.frame) })
            XCTAssertLessThanOrEqual(estimate.intrinsicContentSize.width, estimate.frame.width)
            XCTAssertTrue(view.accessibilityLabel()?.contains("电池净功率 -113.2 W") == true)
        }
    }

    @MainActor
    func testSmallTextContrastInBothAppearances() async throws {
        _ = NSApplication.shared
        func luminance(_ color: NSColor) -> CGFloat {
            let color = color.usingColorSpace(.sRGB)!
            func linear(_ value: CGFloat) -> CGFloat {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
                + 0.0722 * linear(color.blueComponent)
        }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                let background = name == .aqua ? NSColor.white :
                    NSColor(srgbRed: 0.20, green: 0.25, blue: 0.28, alpha: 1)
                let base = luminance(background)
                for color in [NanoStyle.ink, NanoStyle.secondary, NanoStyle.activeText, NanoStyle.errorText] {
                    let text = luminance(color)
                    let ratio = (max(text, base) + 0.05) / (min(text, base) + 0.05)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name) \(color)")
                }
            }
        }
    }

    @MainActor
    func testToolbarShowsDurationOnlyWhenTimedAndPreservesErrors() async throws {
        _ = NSApplication.shared
        let panel = NanoDashboard(battery: BatterySummaryView(), limit: nil, volume: ADI2VolumeView())
        let normal = panel.frame.height
        XCTAssertLessThan(normal, 400)
        panel.showState("已接通电源 · 合盖保持运行", color: NanoStyle.cpu)
        let fields = panel.subviews.compactMap { $0 as? NSTextField }
        XCTAssertEqual(fields.filter { !$0.isHidden }.map(\.stringValue), ["合盖运行"])
        XCTAssertEqual(panel.policy.accessibilityLabel(), "插电时合盖保持运行")
        XCTAssertTrue(panel.policy.accessibilityHelp()?.contains("已接通电源") == true)
        XCTAssertNotNil(panel.session.image)
        XCTAssertTrue(panel.session.title.isEmpty)
        XCTAssertFalse(panel.sessionActive)
        panel.updateSession(minutes: 28)
        XCTAssertTrue(panel.sessionActive)
        XCTAssertEqual(panel.session.title, "28m")
        XCTAssertTrue(panel.session.toolTip?.contains("剩余 28 分钟") == true)
        panel.updateSession(minutes: 0)
        XCTAssertEqual(panel.session.title, "<1m")
        panel.updateSession(minutes: nil)
        XCTAssertTrue(panel.session.title.isEmpty)
        XCTAssertFalse(panel.sessionActive)
        panel.statusDetail = "25 秒未更新"
        panel.showState("后台服务无响应", color: .systemRed, displayError: true)
        let alert = try XCTUnwrap(fields.first { $0.stringValue == "后台服务无响应" })
        XCTAssertFalse(alert.isHidden)
        XCTAssertTrue(alert.toolTip?.contains("25 秒未更新") == true)
        XCTAssertGreaterThanOrEqual(alert.frame.minY, panel.session.frame.maxY)
        XCTAssertTrue(panel.bounds.contains(alert.frame))
        XCTAssertGreaterThan(panel.frame.height, normal)
        panel.statusDetail = nil
        panel.showState("合盖时睡眠", color: .secondaryLabelColor)
        XCTAssertTrue(alert.isHidden)
        XCTAssertEqual(panel.frame.height, normal)
        XCTAssertEqual(panel.policy.accessibilityHelp(), "合盖时睡眠")
    }

    @MainActor
    func testPanelSpacingAndTimerHitTargetsSurviveStateChanges() async {
        _ = NSApplication.shared
        let battery = BatterySummaryView()
        let volume = ADI2VolumeView()
        let panel = NanoDashboard(battery: battery, limit: nil, volume: volume)
        for row in [battery, volume, panel.meters] as [NSView] {
            XCTAssertGreaterThanOrEqual(row.frame.minX, 16)
            XCTAssertEqual(row.frame.midX, panel.bounds.midX)
            XCTAssertEqual(row.frame.width, NanoDashboard.contentWidth)
        }
        XCTAssertGreaterThanOrEqual(volume.frame.minY - battery.frame.maxY, 20)
        XCTAssertGreaterThanOrEqual(panel.meters.frame.minY - volume.frame.maxY, 20)
        XCTAssertGreaterThanOrEqual(panel.display.frame.minY - panel.meters.frame.maxY, 20)
        for remaining in [nil, 100, 1, 0, nil] as [Int?] {
            panel.updateSession(minutes: remaining)
            let controls = [panel.policy, panel.session, panel.display, panel.more] as [NSView]
            for (left, right) in zip(controls, controls.dropFirst()) {
                XCTAssertGreaterThanOrEqual(right.frame.minX - left.frame.maxX, 8)
            }
            XCTAssertTrue(controls.allSatisfy { panel.bounds.contains($0.frame) })
            if remaining == nil {
                XCTAssertEqual(panel.display.frame.midX - panel.session.frame.midX,
                               panel.more.frame.midX - panel.display.frame.midX)
            }
        }
    }

    @MainActor
    func testPowerIsNotDuplicatedAndMeterDetailsRemainAvailable() async throws {
        _ = NSApplication.shared
        let laptop = NanoDashboard(battery: BatterySummaryView(), limit: nil, volume: ADI2VolumeView())
        let desktop = NanoDashboard(battery: nil, limit: nil, volume: ADI2VolumeView())
        XCTAssertFalse(laptop.meters.showsTotal)
        XCTAssertTrue(desktop.meters.showsTotal)
        let meters = laptop.meters
        let ram = MemoryStats(totalBytes: 48 << 30, usedBytes: 26 << 30)
        meters.update(snapshot: NanoSnapshot(cpu: 27, memory: ram, gpu: 16),
                      power: ChipPower(cpu: 5.2, gpu: 2.1, memory: 1.6, ane: 0.3), systemWatts: 18.7)
        func help(_ x: CGFloat, _ y: CGFloat) -> String {
            meters.view(meters, stringForToolTip: 0, point: NSPoint(x: x, y: y), userData: nil)
        }
        XCTAssertTrue(help(25, 40).contains("CPU 27%"))
        XCTAssertTrue(help(146, 40).contains("内存 26 / 48 GB"))
        XCTAssertTrue(help(265, 40).contains("GPU 16%"))
        XCTAssertTrue(help(150, meters.bounds.height - 51).contains("系统总计 18.7 W"))
        XCTAssertTrue(help(120, meters.bounds.height - 16).contains("下载"))
    }

    @MainActor
    func testSystemVolumeReclaimsLabelWidthAndKeepsDeviceNameInHelp() async throws {
        _ = NSApplication.shared
        let row = ADI2VolumeView()
        let slider = try XCTUnwrap(row.subviews.compactMap { $0 as? NSSlider }.first)
        row.update(output: .line, state: .init(volumeTenths: -335))
        row.layoutSubtreeIfNeeded()
        let dacFrame = slider.frame
        XCTAssertTrue(slider.toolTip?.contains("ADI-2") == true)
        row.update(system: .init(device: 3, name: "MacBook Pro 扬声器", level: 0.44,
                                 muted: false, canAdjust: true, canMute: true))
        row.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(slider.frame.width, dacFrame.width)
        XCTAssertEqual(slider.frame.maxX, dacFrame.maxX)
        XCTAssertTrue(slider.toolTip?.contains("MacBook Pro 扬声器") == true)
        XCTAssertTrue(slider.accessibilityLabel()?.contains("MacBook Pro 扬声器") == true)
        let fields = row.subviews.compactMap { $0 as? NSTextField }
        XCTAssertEqual(fields.filter { !$0.isHidden }.map(\.stringValue), ["44%"])
        row.update(output: .phones, state: .init(volumeTenths: -335))
        row.layoutSubtreeIfNeeded()
        XCTAssertEqual(slider.frame, dacFrame)
        XCTAssertTrue(fields.contains { !$0.isHidden && $0.stringValue == "ADI-2" })
    }

    @MainActor
    func testDACSimplificationStillIdentifiesEveryOutput() async throws {
        _ = NSApplication.shared
        let row = ADI2VolumeView()
        let icon = try XCTUnwrap(row.subviews.compactMap { $0 as? NSImageView }.first)
        var symbols = Set<Data>()
        for output in ADI2Output.allCases {
            row.update(output: output, state: .init(volumeTenths: -335))
            XCTAssertTrue(icon.toolTip?.contains(output.title) == true)
            symbols.insert(try XCTUnwrap(icon.image?.tiffRepresentation))
        }
        XCTAssertEqual(symbols.count, ADI2Output.allCases.count)
    }
}
