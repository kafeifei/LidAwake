import AppKit
import XCTest
import LidAwakeCore
@testable import LidAwakeApp

/// Exercise the native controls offscreen, with no MIDI device or privacy prompts.
final class ADI2VolumeViewTests: XCTestCase {
    func testVolumeHUDUsesTheOriginalTopRightPositionUnlessCovered() {
        let size = NSSize(width: 240, height: 72)
        // Measured visible frame and popover on a 1920-by-1080 display.
        let screen = NSRect(x: 0, y: 66, width: 1920, height: 984)
        let menu = NSRect(x: 1405, y: 735, width: 342, height: 319)
        let corner = NSRect(x: 1668, y: 966, width: 240, height: 72)
        XCTAssertEqual(VolumeHUD.placement(size: size, in: screen, avoiding: menu),
                       NSRect(x: 1153, y: 966, width: 240, height: 72))
        XCTAssertEqual(VolumeHUD.placement(size: size, in: screen, avoiding: nil), corner)
        // A nearby popover that clears the HUD by one point must not displace it.
        XCTAssertEqual(VolumeHUD.placement(size: size, in: screen, avoiding: menu.offsetBy(dx: -80, dy: 0)), corner)
    }

    func testVolumeHUDHandlesOtherDisplaysAndNarrowVisibleFrames() {
        let size = NSSize(width: 240, height: 72)
        let secondary = NSRect(x: -1024, y: -740, width: 1024, height: 620)
        let otherMenu = NSRect(x: 1405, y: 735, width: 342, height: 319)
        XCTAssertEqual(VolumeHUD.placement(size: size, in: secondary, avoiding: otherMenu),
                       NSRect(x: -252, y: -204, width: 240, height: 72))
        let narrow = NSRect(x: 100, y: -600, width: 490, height: 580)
        let menu = NSRect(x: 220, y: -350, width: 342, height: 319)
        let hud = VolumeHUD.placement(size: size, in: narrow, avoiding: menu)
        XCTAssertEqual(hud, NSRect(x: 338, y: -434, width: 240, height: 72))
        XCTAssertTrue(narrow.contains(hud))
        XCTAssertFalse(menu.intersects(hud))
        let tight = NSRect(x: -582, y: 0, width: 582, height: 360)
        let leftMenu = NSRect(x: -582, y: 41, width: 342, height: 319)
        XCTAssertEqual(VolumeHUD.placement(size: size, in: tight, avoiding: leftMenu),
                       NSRect(x: -240, y: 276, width: 240, height: 72))
    }

    @MainActor
    func testDirectControlsWorkWithoutAnyKeyListener() async throws {
        _ = NSApplication.shared
        let view = ADI2VolumeView()
        let buttons = view.subviews.compactMap { $0 as? NSButton }
        let slider = try XCTUnwrap(view.subviews.compactMap { $0 as? NSSlider }.first)
        XCTAssertEqual(buttons.count, 3)
        XCTAssertTrue(buttons.allSatisfy { !$0.isEnabled })
        XCTAssertFalse(slider.isEnabled)

        var presses: [VolumeKey] = []
        view.onButton = { presses.append($0) }
        view.update(output: .line, state: .init(volumeTenths: -430))
        XCTAssertTrue(slider.isEnabled)
        XCTAssertEqual(slider.doubleValue, view.curve.position(-430), accuracy: 0.0001)
        for title in ["降低音量", "提高音量", "静音"] {
            let button = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == title })
            XCTAssertTrue(button.isEnabled)
            XCTAssertTrue(button.sendAction(button.action, to: button.target))
        }
        XCTAssertEqual(presses, [.down, .up, .mute])

        view.update(output: .line, state: .init(volumeTenths: -430, muted: true, locked: true))
        XCTAssertFalse(slider.isEnabled)
        XCTAssertEqual(buttons.filter(\.isEnabled).compactMap { $0.accessibilityLabel() }, ["取消静音"])
        view.update(output: nil, state: nil, timedOut: true)
        XCTAssertTrue(buttons.allSatisfy { !$0.isEnabled })
        XCTAssertFalse(slider.isEnabled)
        XCTAssertEqual(slider.doubleValue, 0)
        XCTAssertTrue(view.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("MIDI") })
    }

    @MainActor
    func testButtonsAndSliderRespectTheSameLimits() async throws {
        _ = NSApplication.shared
        let view = ADI2VolumeView()
        let buttons = view.subviews.compactMap { $0 as? NSButton }
        let down = try XCTUnwrap(buttons.first { $0.toolTip == "降低音量" })
        let up = try XCTUnwrap(buttons.first { $0.toolTip == "提高音量" })
        let slider = try XCTUnwrap(view.subviews.compactMap { $0 as? NSSlider }.first)
        view.update(output: .phones, state: .init(volumeTenths: -1145))
        XCTAssertFalse(down.isEnabled)
        XCTAssertTrue(up.isEnabled)
        view.update(output: .phones, state: .init(volumeTenths: view.curve.ceilingTenths))
        XCTAssertTrue(down.isEnabled)
        XCTAssertFalse(up.isEnabled)
        XCTAssertEqual(slider.doubleValue, 1)
        var level: Int?
        view.onVolumeChanged = { level = $0 }
        slider.doubleValue = 1
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
        XCTAssertEqual(level, view.curve.ceilingTenths)
    }

    @MainActor
    func testOutputAndMuteShareOneControlAndLeaveRoomForLargeReadings() async throws {
        _ = NSApplication.shared
        let view = ADI2VolumeView()
        let buttons = view.subviews.compactMap { $0 as? NSButton }
        let mute = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "静音" })
        let slider = try XCTUnwrap(view.subviews.compactMap { $0 as? NSSlider }.first)
        let level = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
        let down = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "降低音量" })
        let up = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "提高音量" })
        let controls = [mute, down, slider, up, level] as [NSView]
        func verify() {
            view.layoutSubtreeIfNeeded()
            for (first, second) in zip(controls, controls.dropFirst()) {
                XCTAssertLessThan(first.frame.maxX, second.frame.minX)
            }
            XCTAssertTrue(controls.allSatisfy { view.bounds.contains($0.frame) })
            XCTAssertGreaterThan(slider.frame.width, 122)
            XCTAssertLessThanOrEqual(level.intrinsicContentSize.width, level.frame.width)
        }
        for value in [-1145, -335, view.curve.ceilingTenths] {
            view.update(output: .line, state: .init(volumeTenths: value))
            verify()
            XCTAssertEqual(mute.title, "ADI-2")
            XCTAssertTrue(mute.toolTip?.contains(ADI2Output.line.title) == true)
        }
        for canAdjust in [true, false, true] {
            view.update(system: .init(device: 2, name: "Speakers", level: canAdjust ? 1 : nil,
                                      muted: false, canAdjust: canAdjust, canMute: true))
            verify()
            XCTAssertTrue(mute.title.isEmpty)
            XCTAssertTrue(mute.toolTip?.contains("Speakers") == true)
            XCTAssertEqual(level.stringValue, canAdjust ? "100%" : "固定音量")
        }
    }

    @MainActor
    func testOnlyPlusAndMinusRepeatAndRowHasNoModePicker() async throws {
        _ = NSApplication.shared
        let row = ADI2VolumeView()
        row.update(output: .line, state: .init(volumeTenths: -335))
        let buttons = row.subviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.count, 3)
        XCTAssertTrue(buttons.allSatisfy { $0.menu == nil })
        for title in ["提高音量", "降低音量"] {
            let button = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == title })
            XCTAssertTrue(button.isContinuous)
            let mask = button.sendAction(on: .periodic)
            XCTAssertEqual(mask, Int(NSEvent.EventTypeMask.periodic.rawValue))
            var delay: Float = 0
            var interval: Float = 0
            button.getPeriodicDelay(&delay, interval: &interval)
            XCTAssertEqual(delay, Float(VolumeKeyHold.delay), accuracy: 0.002)
            XCTAssertEqual(interval, Float(VolumeKeyHold.interval), accuracy: 0.002)
        }
        let mute = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "静音" })
        XCTAssertFalse(mute.isContinuous)
    }

    @MainActor
    func testCurveWindowOffersOneSwitchWithoutWritingACurveOrOpeningAMenu() async throws {
        _ = NSApplication.shared
        let window = ADI2CurveWindowController()
        var changes: [Bool] = []
        window.onKeyboardChange = { changes.append($0) }
        window.onChange = { _ in XCTFail("Keyboard switch must not reset or edit the curve") }
        let content = try XCTUnwrap(window.window?.contentView)
        let buttons = content.subviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.count, 2)
        window.updateKeyboard(enabled: true, shortcuts: false, problem: nil)
        let toggle = try XCTUnwrap(buttons.first { $0.title == "使用键盘音量键" })
        XCTAssertTrue(content.bounds.contains(toggle.frame))
        XCTAssertNil(toggle.menu)
        XCTAssertEqual(toggle.state, .on)
        XCTAssertTrue(changes.isEmpty)
        toggle.performClick(nil)
        XCTAssertEqual(changes, [false])
        window.updateKeyboard(enabled: false, shortcuts: false, problem: nil)
        XCTAssertEqual(toggle.state, .off)
        toggle.performClick(nil)
        XCTAssertEqual(changes, [false, true])
        window.updateKeyboard(enabled: true, shortcuts: false, problem: "快捷键已被占用")
        let labels = content.subviews.compactMap { $0 as? NSTextField }
        XCTAssertTrue(labels.contains { $0.stringValue == "快捷键已被占用" })
        XCTAssertFalse(labels.contains { $0.frame.intersects(toggle.frame) })
        XCTAssertEqual(changes, [false, true])
    }
}
