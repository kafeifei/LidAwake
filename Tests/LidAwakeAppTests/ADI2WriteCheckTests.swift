import LidAwakeCore
import XCTest
@testable import LidAwakeApp

final class ADI2WriteCheckTests: XCTestCase {
    private var check = ADI2WriteCheck()
    private let requested = ADI2ChannelParameter.volume(-540, on: .line)

    func testFirstAdjustmentCanBeConfirmedByAnEchoWithoutExtraTraffic() {
        XCTAssertEqual(check.tick(at: 1), .none)
        check.sent(requested, at: 2)
        XCTAssertEqual(check.receive(.volume(-540, on: .phones), at: 2.01), .unrelated)
        XCTAssertEqual(check.receive(.mute(false, on: .line), at: 2.02), .unrelated)
        XCTAssertEqual(check.receive(requested, at: 2.03), .confirmed)
        check.sent(.volume(-575, on: .line), at: 3)
        XCTAssertEqual(check.tick(at: 10), .none)
    }

    func testHeldKeyReadsBackOnlyTheLatestValue() {
        check.sent(.volume(-505, on: .line), at: 1)
        check.sent(requested, at: 1.2)
        XCTAssertEqual(check.receive(.volume(-505, on: .line), at: 1.21), .superseded)
        XCTAssertEqual(check.tick(at: 1.35), .none)
        XCTAssertEqual(check.tick(at: 1.5), .readSettings)
        XCTAssertEqual(check.tick(at: 2.5), .none)
        XCTAssertEqual(check.receive(requested, at: 2.55), .confirmed)
        XCTAssertEqual(check.tick(at: 15), .none)
    }

    func testMismatchedReadbackKeepsTheDeviceValueAndChecksNextGesture() {
        check.sent(requested, at: 1)
        XCTAssertEqual(check.tick(at: 2), .readSettings)
        XCTAssertEqual(check.receive(.volume(-505, on: .line), at: 2.1), .different)
        XCTAssertEqual(check.tick(at: 5), .none)
        check.sent(.mute(true, on: .line), at: 6)
        XCTAssertEqual(check.tick(at: 7), .readSettings)
        XCTAssertEqual(check.receive(.mute(true, on: .line), at: 7.1), .confirmed)
    }

    func testOnlyRecentEchoesOfTheSameControlAreSuperseded() {
        let earlier = ADI2ChannelParameter.volume(-505, on: .line)
        check.sent(earlier, at: 1)
        check.sent(requested, at: 1.1)
        XCTAssertEqual(check.receive(.volume(-505, on: .phones), at: 1.12), .unrelated)
        XCTAssertEqual(check.receive(.mute(true, on: .line), at: 1.14), .unrelated)
        XCTAssertEqual(check.receive(earlier, at: 1.3), .unrelated)
        XCTAssertEqual(check.tick(at: 1.5), .readSettings)
        XCTAssertEqual(check.receive(earlier, at: 1.6), .different)
    }

    func testNoReplyReconnectsOnceWithoutReplayingAWrite() {
        check.sent(requested, at: 1)
        XCTAssertEqual(check.tick(at: 2), .readSettings)
        XCTAssertEqual(check.receive(.volume(-540, on: .iem), at: 2.1), .unrelated)
        XCTAssertEqual(check.tick(at: 3.95), .none)
        XCTAssertEqual(check.tick(at: 4), .reconnect)
        XCTAssertEqual(check.tick(at: 5), .none)
    }
}
