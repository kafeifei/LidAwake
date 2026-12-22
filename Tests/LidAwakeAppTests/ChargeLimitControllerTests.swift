import AppKit
import XCTest
@testable import LidAwakeApp

// These Objective-C entry points use the same ABI as PowerUI, including autoreleased NSError **.
private final class TestChargeLimitClient: NSObject {
    enum Operation: Int {
        case available = 1, current, set
    }

    static var failingOperation: Operation?
    private var limit: UInt8 = 80

    @objc(initWithClientName:)
    init(clientName: NSString) {
        super.init()
    }

    private func fail(_ operation: Operation, error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool {
        guard Self.failingOperation == operation else { return false }
        error?.pointee = NSError(
            domain: "ChargeLimitControllerTests",
            code: operation.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "Charge limit unavailable"]
        )
        return true
    }

    @objc(availableChargeLimitsWithError:)
    func availableLimits(_ error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> NSArray? {
        guard !fail(.available, error: error) else { return nil }
        return [80, 85, 90, 95, 100]
    }

    @objc(getMCLLimitWithError:)
    func currentLimit(_ error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> UInt8 {
        fail(.current, error: error) ? 0 : limit
    }

    @objc(setMCLLimit:error:)
    func setLimit(_ value: UInt8, error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool {
        guard !fail(.set, error: error) else { return false }
        limit = value
        return true
    }
}

final class ChargeLimitControllerTests: XCTestCase {
    override func tearDown() {
        TestChargeLimitClient.failingOperation = nil
        super.tearDown()
    }

    func testReadsAndSetsChargeLimitThroughRuntimeBridge() throws {
        let controller = try XCTUnwrap(ChargeLimitController(clientClass: TestChargeLimitClient.self))
        XCTAssertEqual(try controller.availableLimits(), [80, 85, 90, 95, 100])
        XCTAssertEqual(try controller.currentLimit(), 80)
        try controller.setLimit(90)
        XCTAssertEqual(try controller.currentLimit(), 90)
    }

    @MainActor
    func testDashboardLimitSelectionOnlyPublishesConfirmedChanges() async throws {
        _ = NSApplication.shared
        let controller = try XCTUnwrap(ChargeLimitController(clientClass: TestChargeLimitClient.self))
        let limit = ChargeLimitView(controller: controller, limits: try controller.availableLimits())
        let volume = ADI2VolumeView()
        let battery = BatterySummaryView()
        let panel = NanoDashboard(battery: battery, limit: limit, volume: volume)
        XCTAssertTrue(panel.session.superview === panel)
        XCTAssertTrue(panel.subviews.allSatisfy { panel.bounds.contains($0.frame) })
        XCTAssertTrue(battery.frame.contains(limit.frame))
        XCTAssertLessThan(limit.frame.maxY, panel.meters.frame.minY)
        XCTAssertFalse(battery.subviews.contains { $0.convert($0.bounds, to: panel).intersects(limit.frame) })
        XCTAssertLessThan(panel.meters.frame.maxY, volume.frame.minY)
        let picker = try XCTUnwrap(limit.subviews.compactMap { $0 as? NSButton }.first)
        var opened: NSMenu?
        limit.onShowMenu = { menu, sender in
            XCTAssertTrue(sender === picker)
            opened = menu
        }
        var changed: [Int] = []
        limit.onLimitChanged = { changed.append($0) }
        XCTAssertEqual(picker.title, "上限 80%")
        XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
        let menu = try XCTUnwrap(opened)
        XCTAssertEqual(menu.items.dropFirst().map(\.tag), [80, 85, 90, 95, 100])
        XCTAssertEqual(menu.items.filter { $0.state == .on }.map(\.tag), [80])
        menu.performActionForItem(at: menu.indexOfItem(withTag: 80))
        XCTAssertEqual(changed, [])
        menu.performActionForItem(at: menu.indexOfItem(withTag: 90))
        XCTAssertEqual(picker.title, "上限 90%")
        XCTAssertEqual(changed, [90])
        TestChargeLimitClient.failingOperation = .set
        menu.performActionForItem(at: menu.indexOfItem(withTag: 100))
        XCTAssertTrue(picker.title.contains("90%"))
        XCTAssertTrue(picker.toolTip?.contains("设置失败") == true)
        XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
        XCTAssertEqual(menu.items.filter { $0.state == .on }.map(\.tag), [90])
        XCTAssertEqual(changed, [90])
        TestChargeLimitClient.failingOperation = .current
        limit.refresh()
        XCTAssertFalse(picker.isEnabled)
        XCTAssertEqual(picker.title, "读取失败")
        XCTAssertEqual(changed, [90])
        TestChargeLimitClient.failingOperation = nil
        limit.refresh()
        XCTAssertTrue(picker.isEnabled)
        XCTAssertEqual(picker.title, "上限 90%")
    }

    @MainActor
    func testLimitMenuKeepsRoomForLongestTimeAndThreeDigits() async throws {
        _ = NSApplication.shared
        let controller = try XCTUnwrap(ChargeLimitController(clientClass: TestChargeLimitClient.self))
        try controller.setLimit(100)
        let limit = ChargeLimitView(controller: controller, limits: try controller.availableLimits())
        let battery = BatterySummaryView()
        let dashboard = NanoDashboard(battery: battery, limit: limit, volume: ADI2VolumeView())
        battery.update(with: BatterySnapshot(
            percentage: 100, isCharging: false, isCharged: true, isOnACPower: false,
            timeToEmptyMinutes: 779, timeToFullMinutes: nil, adapterCapacityWatts: nil,
            systemLoadWatts: 130.5, externalInputWatts: nil, batteryWatts: -130.5
        ), chargeLimit: 100)
        let picker = try XCTUnwrap(limit.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertEqual(picker.title, "上限 100%")
        XCTAssertTrue(dashboard.bounds.contains(limit.frame))
        for item in battery.subviews where !item.isHidden {
            XCTAssertFalse(battery.convert(item.frame, to: dashboard).intersects(limit.frame))
        }
    }

    func testUnavailableLimitsErrorSurvivesAutoreleasePool() throws {
        try assertErrorOwnership(.available) { _ = try $0.availableLimits() }
    }

    func testCurrentLimitErrorSurvivesAutoreleasePool() throws {
        try assertErrorOwnership(.current) { _ = try $0.currentLimit() }
    }

    func testSetLimitErrorSurvivesAutoreleasePool() throws {
        try assertErrorOwnership(.set) { try $0.setLimit(90) }
    }

    private func assertErrorOwnership(
        _ operation: TestChargeLimitClient.Operation,
        perform: (ChargeLimitController) throws -> Void
    ) throws {
        TestChargeLimitClient.failingOperation = operation
        let controller = try XCTUnwrap(ChargeLimitController(clientClass: TestChargeLimitClient.self))
        autoreleasepool {
            var caughtError: NSError?
            autoreleasepool {
                do {
                    try perform(controller)
                    XCTFail("Expected the PowerUI error to be propagated")
                } catch ChargeLimitControllerError.system(let error) {
                    caughtError = error
                } catch {
                    XCTFail("Unexpected error: \(error)")
                }
            }
            // A strong Swift reference must keep the error alive after Objective-C drains its pool.
            XCTAssertEqual(caughtError?.domain, "ChargeLimitControllerTests")
            XCTAssertEqual(caughtError?.code, operation.rawValue)
            XCTAssertEqual(caughtError?.localizedDescription, "Charge limit unavailable")
        }
    }
}
