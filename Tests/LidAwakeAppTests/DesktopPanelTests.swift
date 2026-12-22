import AppKit
import LidAwakeCore
import XCTest
@testable import LidAwakeApp

final class DesktopPanelTests: XCTestCase {
    private let split = ChipPower(cpu: 4.7, gpu: 3.6, memory: 4.3, ane: 0)
    private var sample: ThermalSnapshot {
        ThermalSnapshot(cpu: .init(average: 40, peak: 45, count: 2), gpu: .init(average: 40, peak: 44, count: 3),
                        fans: [.init(rpm: 1000, maximum: 3600), .init(rpm: 1001, maximum: 3600)])
    }

    func testMachineHeadingUsesFamilyAndInstalledCapacity() {
        let studio = DesktopHardware(product: "Mac Studio (2026)", chip: "Apple M5 Ultra", memory: 512 << 30)
        XCTAssertEqual(studio.model, "Mac Studio")
        XCTAssertEqual(studio.specification, "M5 Ultra · 512 GB")
        let unknown = DesktopHardware(product: nil, chip: nil, memory: 0)
        XCTAssertEqual(unknown.model, "Mac")
        XCTAssertTrue(unknown.specification.isEmpty)
        XCTAssertEqual(DesktopHardware(product: "iMac", chip: nil, memory: 16 << 30).specification, "16 GB")
    }

    func testOnlyReconcileCompletePowerReadings() throws {
        let summary = DesktopSummary(power: split, watts: 37.5, thermal: sample)
        XCTAssertEqual(summary.total, 37.5)
        XCTAssertEqual(try XCTUnwrap(summary.remainder), 24.9, accuracy: 0.0001)
        let zero = ChipPower(cpu: 0, gpu: 0, memory: 0, ane: 0)
        XCTAssertEqual(DesktopSummary(power: zero, watts: 0, thermal: nil).remainder, 0)
        for bad in [nil, -1.0, .nan, .infinity] as [Double?] {
            let missing = DesktopSummary(power: split, watts: bad, thermal: nil)
            XCTAssertNil(missing.total)
            XCTAssertNil(missing.remainder)
            let reading = ChipPower(cpu: 1, gpu: 1, memory: 1, ane: bad)
            let partial = DesktopSummary(power: reading, watts: 37.5, thermal: nil)
            XCTAssertEqual(partial.total, 37.5)
            XCTAssertNil(partial.remainder)
        }
        XCTAssertNil(DesktopSummary(power: split, watts: 8, thermal: sample).remainder)
    }

    func testConditionUsesMostSevereAvailableReadingAndDistinguishesMissingFans() {
        func condition(_ reading: ThermalSnapshot?, _ watts: Double? = 37.5) -> DesktopSummary.Condition {
            DesktopSummary(power: split, watts: watts, thermal: reading).condition
        }
        var reading = sample
        XCTAssertEqual(condition(reading), .quiet)
        XCTAssertEqual(condition(nil), .incomplete)
        XCTAssertEqual(condition(reading, nil), .incomplete)
        XCTAssertEqual(condition(reading, 90), .elevated)
        XCTAssertEqual(condition(nil, 200), .high)
        reading.fans = nil
        XCTAssertEqual(condition(reading), .incomplete)
        reading.fans = [.init(rpm: nil, maximum: 4000)]
        XCTAssertEqual(condition(reading), .incomplete)
        reading.fans = []
        XCTAssertEqual(condition(reading), .quiet)
        reading.fans = [.init(rpm: 1500, maximum: nil)]
        XCTAssertEqual(condition(reading), .elevated)
        reading.fans = [.init(rpm: 2200, maximum: nil)]
        XCTAssertEqual(condition(reading, nil), .high)
        reading = sample
        reading.gpu = .init(average: 70, peak: 81, count: 4)
        XCTAssertEqual(condition(reading), .elevated)
        reading.cpu = .init(average: 90, peak: 93, count: 2)
        XCTAssertEqual(condition(reading), .high)
    }

    @MainActor
    func testDesktopPanelPreservesNumbersAndHelpRegions() async throws {
        _ = NSApplication.shared
        let audio = ADI2VolumeView()
        let panel = NanoDashboard(battery: nil, limit: nil, volume: audio)
        let meters = panel.meters
        let rows = meters.rows
        XCTAssertTrue(rows.desktop)
        XCTAssertEqual(panel.frame.size, NSSize(width: 348, height: 467))
        XCTAssertEqual(meters.frame, NSRect(x: 16, y: 14, width: 316, height: 291))
        XCTAssertEqual(audio.frame, NSRect(x: 16, y: 313, width: 316, height: 91))
        XCTAssertLessThan(rows.power.midY, rows.cpu.minY)
        XCTAssertEqual(rows.fans.maxX + 8, rows.network.minX)
        XCTAssertEqual(rows.fans.width, rows.network.width)
        XCTAssertGreaterThan(panel.policy.frame.minY, audio.frame.maxY)
        XCTAssertLessThanOrEqual(panel.policy.frame.maxX, panel.display.frame.minX)
        XCTAssertLessThanOrEqual(panel.display.frame.maxX, panel.more.frame.minX)
        let ram = MemoryStats(totalBytes: 512 << 30, usedBytes: 148 << 30)
        meters.update(snapshot: NanoSnapshot(cpu: 6, memory: ram, gpu: 47, thermal: sample),
                      power: split, systemWatts: 37.5)
        func help(_ rect: NSRect) -> String {
            meters.view(meters, stringForToolTip: 0, point: NSPoint(x: rect.midX, y: rect.midY), userData: nil)
        }
        for value in ["系统总计 37.5 W", "其余 24.9 W", "ANE 0.0 W", "清凉安静", "估算"] {
            XCTAssertTrue(help(rows.power).contains(value))
        }
        XCTAssertTrue(help(rows.cpu).contains("CPU 6%"))
        XCTAssertTrue(help(rows.gpu).contains("GPU 47%"))
        XCTAssertTrue(help(rows.memory).contains("148 / 512 GB"))
        XCTAssertTrue(help(rows.network).contains("上传"))
        meters.update(snapshot: NanoSnapshot(), power: ChipPower(), systemWatts: nil)
        XCTAssertTrue(help(rows.power).contains("系统总计 —，其余 —"))
        XCTAssertTrue(help(rows.power).contains("数据不足"))
        XCTAssertFalse(help(rows.power).contains("0.0 W"))
    }

    @MainActor
    func testDesktopSwitchSendsOneActionAndLaptopRetainsNativeSwitch() async throws {
        _ = NSApplication.shared
        let panel = NanoDashboard(battery: nil, limit: nil, volume: ADI2VolumeView())
        let toggle = try XCTUnwrap(panel.policy as? NSButton)
        XCTAssertEqual(toggle.accessibilitySubrole(), .switch)
        let actions = SwitchTarget()
        toggle.target = actions
        toggle.action = #selector(SwitchTarget.pressed(_:))
        toggle.state = .off
        toggle.performClick(nil)
        XCTAssertEqual(actions.states, [.on])
        toggle.performClick(nil)
        XCTAssertEqual(actions.states, [.on, .off])
        let laptop = NanoDashboard(battery: BatterySummaryView(), limit: nil, volume: ADI2VolumeView())
        XCTAssertTrue(laptop.policy is NSSwitch)
        XCTAssertFalse(laptop.meters.rows.desktop)
    }

    func testFineScrollRequiresIntentAndStopsAtGestureEnd() {
        var scroll = DesktopVolumeScroll()
        func step(_ y: CGFloat, _ phase: NSEvent.Phase, momentum: NSEvent.Phase = []) -> Int? {
            scroll.step(x: 0, y: y, precise: true, phase: phase, momentum: momentum)
        }
        XCTAssertNil(step(6, .began))
        XCTAssertNil(step(5, .changed))
        XCTAssertEqual(step(2, .changed), 5)
        XCTAssertNil(step(-8, .changed))
        XCTAssertNil(step(-5, .ended))
        XCTAssertNil(step(-60, [], momentum: .changed))
        XCTAssertNil(step(-5, .began))
        XCTAssertNil(step(8, .changed))
        XCTAssertEqual(step(4, .changed), 5)
        XCTAssertEqual(scroll.step(x: 1, y: 0, precise: false, phase: [], momentum: []), -5)
        XCTAssertEqual(scroll.step(x: 0, y: 1, precise: false, phase: [], momentum: []), 5)
    }

    @MainActor
    func testFocusedSliderAdjustmentsRespectLockRouteAndCeiling() async throws {
        _ = NSApplication.shared
        let audio = ADI2VolumeView()
        audio.useDesktopCard(width: 316)
        let slider = try XCTUnwrap(audio.subviews.compactMap { $0 as? NSSlider }.first)
        var sent: [Int] = []
        audio.onVolumeChanged = { sent.append($0) }
        func press(_ key: NSEvent.SpecialKey) throws {
            let chars = String(try XCTUnwrap(Unicode.Scalar(key.rawValue)))
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [.function], timestamp: 0, windowNumber: 0, context: nil,
                characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: 0))
            slider.keyDown(with: event)
        }
        audio.update(output: .line, state: .init(volumeTenths: -425))
        for key in [NSEvent.SpecialKey.upArrow, .downArrow, .pageDown, .end, .home] { try press(key) }
        XCTAssertEqual(sent, [-420, -430, -475, -250, ADI2Volume.minimumTenths])
        sent.removeAll()
        audio.update(output: .line, state: .init(volumeTenths: -255))
        try press(.pageUp)
        audio.update(output: .line, state: .init(volumeTenths: -250))
        try press(.upArrow)
        audio.update(output: .phones, state: .init(volumeTenths: -425, locked: true))
        try press(.rightArrow)
        XCTAssertEqual(sent, [-250])
        audio.update(output: .phones, state: .init(volumeTenths: -500))
        try press(.leftArrow)
        XCTAssertEqual(sent, [-250, -505])
    }

    func testHatchingIsOutsideBothDirectionsOfTheSlider() {
        for reversed in [false, true] {
            let track = DesktopVolumeTrack(width: 316, ceiling: -250, reversed: reversed)
            XCTAssertEqual(track.enabledSpan.width, track.rail.width * 11 / 16)
            XCTAssertEqual(track.enabledSpan.union(track.blocked), track.rail)
            XCTAssertFalse(track.enabledSpan.intersects(track.blocked))
            XCTAssertEqual(track.gate, reversed ? track.blocked.maxX : track.blocked.minX)
            for ceiling in [nil, ADI2Volume.maximumTenths] {
                let full = DesktopVolumeTrack(width: 316, ceiling: ceiling, reversed: reversed)
                XCTAssertTrue(full.blocked.isEmpty)
                XCTAssertEqual(full.enabledSpan, full.rail)
            }
        }
    }

    @MainActor
    func testDesktopVolumeUsesCurveAndRestoresFullTrackWhenRoutesChange() async throws {
        _ = NSApplication.shared
        let audio = ADI2VolumeView()
        let panel = NanoDashboard(battery: nil, limit: nil, volume: audio)
        defer { withExtendedLifetime(panel) {} }
        var values: [Int] = []
        var opens = 0
        audio.onVolumeChanged = { values.append($0) }
        audio.onOpenCurve = { opens += 1 }
        audio.update(output: .line, state: .init(volumeTenths: -425))
        audio.layoutSubtreeIfNeeded()
        let slider = try XCTUnwrap(audio.subviews.compactMap { $0 as? NSSlider }.first)
        let cell = try XCTUnwrap(slider.cell as? NSSliderCell)
        let limit = try XCTUnwrap(audio.subviews.compactMap { $0 as? DesktopLimitButton }.first)
        let width = slider.frame.width
        XCTAssertTrue(limit.accessibilityLabel()?.contains("−25 dB") == true)
        XCTAssertEqual(slider.doubleValue, audio.curve.position(-425), accuracy: 0.0001)
        slider.doubleValue = 1
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
        XCTAssertEqual(values, [-250])
        audio.update(output: .line, state: .init(volumeTenths: -250))
        audio.layoutSubtreeIfNeeded()
        let track = DesktopVolumeTrack(width: audio.frame.width, ceiling: -250,
                                       reversed: slider.userInterfaceLayoutDirection == .rightToLeft)
        let x = cell.knobRect(flipped: slider.isFlipped).midX + slider.frame.minX
        XCTAssertEqual(x, track.gate, accuracy: 1)
        XCTAssertTrue(limit.accessibilityLabel()?.contains("已达上限") == true)
        limit.performClick(nil)
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(values, [-250])
        audio.curve.ceilingTenths = ADI2Volume.maximumTenths
        audio.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(slider.frame.width, width)
        let full = slider.frame.width
        audio.curve.ceilingTenths = -355
        audio.layoutSubtreeIfNeeded()
        XCTAssertEqual(slider.frame.width, width)
        XCTAssertTrue(limit.accessibilityLabel()?.contains("−35.5 dB") == true)
        audio.update(system: SystemVolume(device: 0, name: "Speaker", level: 0.5, muted: false,
                                          canAdjust: true, canMute: true))
        audio.layoutSubtreeIfNeeded()
        XCTAssertNil(limit.superview)
        XCTAssertEqual(slider.frame.width, full)
        XCTAssertEqual(slider.doubleValue, 0.5)
        audio.update(output: .phones, state: .init(volumeTenths: -425))
        audio.layoutSubtreeIfNeeded()
        XCTAssertEqual(slider.frame.width, width)
        XCTAssertTrue(limit.superview === audio)
        XCTAssertEqual(values, [-250])
    }
}

@MainActor private final class SwitchTarget: NSObject {
    var states: [NSControl.StateValue] = []
    @objc func pressed(_ button: NSButton) { states.append(button.state) }
}
