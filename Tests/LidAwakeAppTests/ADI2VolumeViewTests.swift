import AppKit
import XCTest
@testable import LidAwakeApp

/// Exercise the native controls offscreen, with no MIDI device or privacy prompts.
final class ADI2VolumeViewTests: XCTestCase {
    func testVolumePanelClearsTheOpenMenuAndSystemBanner() {
        // Measured on a 1920-by-1080 display, plus two simulated compact displays.
        let size = NSSize(width: 240, height: 72)
        for (screen, menu) in [
            (NSRect(x: 0, y: 66, width: 1920, height: 984), NSRect(x: 1501, y: 777, width: 278, height: 272)),
            (NSRect(x: -1024, y: 120, width: 1024, height: 620), NSRect(x: -644, y: 150, width: 280, height: 590)),
            (NSRect(x: 0, y: 0, width: 800, height: 600), NSRect(x: 320, y: 100, width: 300, height: 500)),
        ] {
            let hud = VolumeHUD.placement(size: size, in: screen, avoiding: menu)
            XCTAssertTrue(screen.contains(hud))
            XCTAssertFalse(menu.intersects(hud))
            XCTAssertLessThan(hud.maxY, screen.maxY - 100)
            let closed = VolumeHUD.placement(size: size, in: screen, avoiding: nil)
            XCTAssertEqual(closed.midX, screen.midX, accuracy: 0.5)
            XCTAssertTrue(screen.contains(closed))
        }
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
            let button = try XCTUnwrap(buttons.first { $0.toolTip == title })
            XCTAssertTrue(button.isEnabled)
            XCTAssertTrue(button.sendAction(button.action, to: button.target))
        }
        XCTAssertEqual(presses, [.down, .up, .mute])

        view.update(output: .line, state: .init(volumeTenths: -430, muted: true, locked: true))
        XCTAssertFalse(slider.isEnabled)
        XCTAssertEqual(buttons.filter(\.isEnabled).compactMap(\.toolTip), ["取消静音"])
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
    func testSetupCanRecoverWithoutRequestsFromStatusRefresh() async throws {
        _ = NSApplication.shared
        let setup = VolumeKeySetup()
        let content = try XCTUnwrap(setup.window?.contentView)
        var actions: [VolumeKeySetup.Action] = []
        setup.onAction = { actions.append($0) }
        func buttons(_ view: NSView) -> [NSButton] {
            guard !view.isHidden else { return [] }
            if let button = view as? NSButton { return [button] }
            return view.subviews.flatMap(buttons)
        }
        func press(_ title: String) throws {
            let button = try XCTUnwrap(buttons(content).first { $0.title == title })
            XCTAssertTrue(button.sendAction(button.action, to: button.target))
        }
        setup.update(.needsPermission)
        XCTAssertFalse(buttons(content).contains { $0.title.contains("重新打开") })
        XCTAssertTrue(actions.isEmpty)
        try press("打开输入监控…")
        XCTAssertTrue(buttons(content).contains { $0.title.contains("重新打开") })
        XCTAssertEqual(actions, [.inputMonitoring])
        setup.update(.running(.listen))
        XCTAssertEqual(buttons(content).map(\.title), ["完成"])
        try press("完成")
        setup.update(.otherOutput)
        try press("打开声音设置…")
        setup.update(.checkMIDI)
        try press("重新连接")
        setup.update(.failed)
        try press("重新尝试")
        try press("仅用菜单")
        XCTAssertEqual(actions, [.inputMonitoring, .done, .sound, .reconnect, .retry, .disable])
    }
}
