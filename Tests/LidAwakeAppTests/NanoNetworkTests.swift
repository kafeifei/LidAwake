import XCTest
@testable import LidAwakeApp

final class NanoNetworkTests: XCTestCase {
    func testRatesUseActualIntervalAnd64BitCounters() {
        let monitor = NetworkMonitor()
        let start = UInt64(UInt32.max) - 100
        XCTAssertNil(monitor.record(.init(index: 1, received: start, sent: start), at: 10))
        let rates = monitor.record(.init(index: 1, received: start + 2100, sent: start + 90), at: 11.5)
        XCTAssertEqual(rates, NetworkThroughput(bytesInPerSec: 1400, bytesOutPerSec: 60))
    }

    func testInterfaceChangeAndCounterRollbackEstablishNewBaselines() {
        let monitor = NetworkMonitor()
        XCTAssertNil(monitor.record(.init(index: 1, received: 10, sent: 20), at: 1))
        XCTAssertNil(monitor.record(.init(index: 2, received: 500, sent: 500), at: 2))
        XCTAssertNil(monitor.record(.init(index: 2, received: 510, sent: 0), at: 3))
        XCTAssertNil(monitor.record(.init(index: 2, received: 0, sent: 10), at: 4))
        let rates = monitor.record(.init(index: 2, received: 35, sent: 27), at: 5)
        XCTAssertEqual(rates, NetworkThroughput(bytesInPerSec: 35, bytesOutPerSec: 17))
    }

    func testFailureResetAndInvalidIntervalNeverProduceSpuriousRates() {
        let monitor = NetworkMonitor()
        let counters = NetworkMonitor.Counters(index: 1, received: 400, sent: 300)
        XCTAssertNil(monitor.record(counters, at: 1))
        XCTAssertNil(monitor.record(nil, at: 2))
        XCTAssertNil(monitor.record(counters, at: 3))
        XCTAssertNil(monitor.record(counters, at: 3))
        XCTAssertEqual(monitor.record(counters, at: 4), NetworkThroughput(bytesInPerSec: 0, bytesOutPerSec: 0))
        monitor.reset()
        XCTAssertNil(monitor.record(counters, at: 5))
        XCTAssertNil(monitor.record(.init(index: 1, received: .max, sent: 300), at: 5.1))
    }

    func testMenuRatesUseBinaryUnits() {
        let rates = NetworkThroughput(bytesInPerSec: 5 * 1024, bytesOutPerSec: 2_411_725)
        XCTAssertEqual(rates.formattedIn, "5 KB/s")
        XCTAssertEqual(rates.formattedOut, "2.3 MB/s")
        XCTAssertEqual(NetworkThroughput.format(bytesPerSec: 1 << 30), "1.0 GB/s")
    }
}
