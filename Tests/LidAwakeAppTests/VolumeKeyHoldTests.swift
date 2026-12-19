import Foundation
import XCTest
@testable import LidAwakeApp

final class VolumeKeyHoldTests: XCTestCase {
    private var timers: [Timer] = []
    private lazy var hold = VolumeKeyHold { [weak self] in self?.timers.append($0) }
    private var steps: [VolumeKey] = []

    private func press(_ key: VolumeKey) {
        hold.press(key) { [unowned self] in
            steps.append(key)
            return true
        }
    }

    func testTapStepsExactlyOnceAndReleasesBeforeRepeat() throws {
        let start = Date()
        press(.down)
        let timer = try XCTUnwrap(timers.first)
        XCTAssertGreaterThanOrEqual(timer.fireDate.timeIntervalSince(start), VolumeKeyHold.delay - 0.01)
        XCTAssertEqual(timer.timeInterval, VolumeKeyHold.interval, accuracy: 0.001)
        XCTAssertEqual(steps, [.down])
        hold.release(.down)
        XCTAssertFalse(timer.isValid)
        timer.fire()
        XCTAssertEqual(steps, [.down])
        press(.down)
        XCTAssertEqual(steps, [.down, .down])
    }

    func testBothDirectionsRepeatAndIgnoreNativeAutoRepeat() throws {
        for key in [VolumeKey.down, .up] {
            steps.removeAll()
            press(key)
            let timer = try XCTUnwrap(timers.last)
            for _ in 0..<5 {
                press(key)
                timer.fire()
            }
            XCTAssertEqual(steps, Array(repeating: key, count: 6))
            hold.release(key)
            XCTAssertFalse(timer.isValid)
            timer.fire()
            XCTAssertEqual(steps.count, 6)
        }
        XCTAssertEqual(timers.count, 2)
    }

    func testMuteCancelsMovementAndOnlyTogglesOncePerDownUpPair() throws {
        press(.up)
        for _ in 0..<10 { press(.mute) }
        let old = try XCTUnwrap(timers.first)
        XCTAssertFalse(old.isValid)
        old.fire()
        XCTAssertEqual(steps, [.up, .mute])
        hold.release(.mute)
        press(.mute)
        XCTAssertEqual(steps, [.up, .mute, .mute])
        XCTAssertEqual(timers.count, 1)
    }

    func testReversingDirectionDisarmsOldTimerAndOldReleaseDoesNotStopNewHold() throws {
        press(.up)
        press(.down)
        let current = try XCTUnwrap(timers.last)
        hold.release(.up)
        XCTAssertFalse(timers[0].isValid)
        XCTAssertTrue(current.isValid)
        timers[0].fire()
        current.fire()
        XCTAssertEqual(steps, [.up, .down, .down])
        hold.release(.down)
        XCTAssertFalse(current.isValid)
    }

    func testLimitStopsWithoutRestartUntilARealRelease() throws {
        var count = 0
        hold.press(.up) {
            count += 1
            return count < 3
        }
        let timer = try XCTUnwrap(timers.first)
        for _ in 0..<12 { timer.fire() }
        XCTAssertFalse(timer.isValid)
        press(.up)
        XCTAssertEqual(count, 3)
        XCTAssertTrue(steps.isEmpty)
        hold.release(.up)
        hold.press(.up) { false }
        XCTAssertEqual(timers.count, 1)
    }

    func testRouteLossAndUnregistrationDiscardAllHeldKeys() throws {
        press(.up)
        let timer = try XCTUnwrap(timers.first)
        hold.reset()
        XCTAssertFalse(timer.isValid)
        timer.fire()
        press(.up)
        XCTAssertEqual(steps, [.up, .up])
        hold.reset()
        hold.press(.down) { [unowned self] in
            hold.reset()
            return true
        }
        XCTAssertEqual(timers.count, 2)
    }

    func testReentrantLossOnSecondStepStopsTheTimer() throws {
        var count = 0
        hold.press(.down) { [unowned self] in
            count += 1
            if count == 2 { hold.reset() }
            return true
        }
        let timer = try XCTUnwrap(timers.first)
        timer.fire()
        timer.fire()
        XCTAssertEqual(count, 2)
        XCTAssertFalse(timer.isValid)
    }

    func testShutdownInvalidatesOutstandingTimer() throws {
        var timer: Timer?
        var owner: VolumeKeyHold? = VolumeKeyHold { timer = $0 }
        owner?.press(.up) { true }
        XCTAssertTrue(try XCTUnwrap(timer).isValid)
        owner = nil
        XCTAssertFalse(try XCTUnwrap(timer).isValid)
    }
}
