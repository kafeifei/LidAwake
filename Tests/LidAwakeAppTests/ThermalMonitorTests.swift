import XCTest
@testable import LidAwakeApp

final class ThermalMonitorTests: XCTestCase {
    private final class Fixture: ThermalSource {
        var values: [String: Double] = [:]
        var keys: [String]?
        var scans = 0
        var reads: [String] = []

        func temperatureKeys() -> [UInt32]? {
            scans += 1
            return keys?.map(SystemPowerSensor.fourCharacterCode)
        }

        func readSensor(_ key: UInt32) -> Double? {
            let name = withUnsafeBytes(of: key.bigEndian) { String(decoding: $0, as: UTF8.self) }
            reads.append(name)
            return values[name]
        }
    }

    func testDecodingChecksTypeSizeByteOrderAndFiniteness() {
        func decode(_ type: String, _ bytes: [UInt8]) -> Double? {
            bytes.withUnsafeBytes { SystemPowerSensor.decodeSensor(type: SystemPowerSensor.fourCharacterCode(type),
                                                                  bytes: $0) }
        }
        XCTAssertEqual(decode("ui8 ", [2]), 2)
        XCTAssertEqual(decode("flt ", [0, 0, 0x2a, 0x42]), 42.5)
        XCTAssertEqual(decode("sp78", [0x21, 0x80]), 33.5)
        XCTAssertEqual(decode("sp78", [0xff, 0x80]), -0.5)
        XCTAssertEqual(decode("fpe2", [0x1f, 0x41]), 2000.25)
        XCTAssertNil(decode("flt ", [0, 0, 0xc0, 0x7f]))
        XCTAssertNil(decode("flt ", [0, 0, 0x80, 0x7f]))
        XCTAssertNil(decode("flt ", [1]))
        XCTAssertNil(decode("sp78", []))
        XCTAssertNil(decode("hex_", [0, 0]))
    }

    func testDieGroupsExcludeBoardSensorsSentinelsAndMissingChannels() {
        let source = Fixture()
        source.keys = ["Tp01", "Tp0z", "Te1B", "Tg04", "Tg3z", "Tg4P", "Tp02", "Tp03", "Tg02",
                       "Tg08", "Tg0X", "TG0P", "Tm0Z", "Ts00", "TpXX", "Tg2!", "TP0R"]
        source.values = ["Tp01": 50, "Tp0z": 55, "Te1B": 45, "Tg04": 39.5, "Tg3z": 40.5,
                         "Tp02": 0, "Tp03": 6.75, "Tg02": .nan, "Tg08": .infinity, "Tg0X": 255]
        let meter = ThermalMonitor(source: source)
        let result = meter.sample(now: 0)
        XCTAssertEqual(result.cpu, .init(average: 50, peak: 55, count: 3))
        XCTAssertEqual(result.gpu, .init(average: 40, peak: 40.5, count: 2))
        XCTAssertTrue(Set(source.reads).isDisjoint(with: ["TG0P", "Tm0Z", "Ts00", "TpXX", "Tg2!", "TP0R"]))
        source.values.removeAll()
        XCTAssertEqual(meter.sample(now: 1), ThermalSnapshot())
        XCTAssertEqual(ThermalMonitor(source: nil).sample(now: 1), ThermalSnapshot())
    }

    func testFanLimitsAreIndependentAndOnlyTheDrawingIsClamped() throws {
        let source = Fixture()
        source.values = ["FNum": 2, "F0Ac": 2000.6, "F0Mx": 4002, "F1Ac": 5010, "F1Mx": 5000]
        let monitor = ThermalMonitor(source: source)
        let fans = try XCTUnwrap(monitor.sample(now: 0).fans)
        XCTAssertEqual(fans, [.init(rpm: 2001, maximum: 4002), .init(rpm: 5010, maximum: 5000)])
        XCTAssertEqual(fans.map(\.fraction), [0.5, 1])
        source.values["F0Ac"] = 0
        source.values["F1Ac"] = nil
        source.reads.removeAll()
        let later = try XCTUnwrap(monitor.sample(now: 1).fans)
        XCTAssertEqual(later.map(\.fraction), [0, nil])
        XCTAssertEqual(source.reads, ["F0Ac", "F1Ac"])
    }

    func testUnknownFanCountAndMissingLimitsDoNotLookLikeStoppedFans() throws {
        for invalid in [-1.0, 0.5, .infinity, .nan, 255] {
            let source = Fixture()
            source.values = ["FNum": invalid]
            XCTAssertNil(ThermalMonitor(source: source).sample(now: 0).fans)
            XCTAssertEqual(source.reads, ["FNum"])
        }
        let source = Fixture()
        source.values = ["FNum": 1, "F0Ac": 1300, "F0Mx": 0]
        let monitor = ThermalMonitor(source: source)
        let fan = try XCTUnwrap(monitor.sample(now: 0).fans?.first)
        XCTAssertEqual(fan.rpm, 1300)
        XCTAssertNil(fan.fraction)
        source.values["F0Ac"] = -1
        XCTAssertNil(monitor.sample(now: 1).fans?.first?.rpm)
        source.values["F0Ac"] = .nan
        XCTAssertNil(monitor.sample(now: 2).fans?.first?.rpm)
        source.values["F0Mx"] = 5200
        source.values["F0Ac"] = 1300
        XCTAssertEqual(monitor.sample(now: 65).fans?.first?.fraction, 0.25)
    }

    func testClosedMenuDoesNoThermalIOAndOpenSamplesAreCoalesced() {
        let source = Fixture()
        source.keys = ["Tp00", "Tg00"]
        source.values = ["Tp00": 42, "Tg00": 35, "FNum": 0]
        let monitor = NanoMonitor()
        monitor.thermal = ThermalMonitor(source: source)
        let closed = monitor.sample([], menuOpen: false, now: 1)
        XCTAssertNil(closed.thermal)
        XCTAssertTrue(source.reads.isEmpty)
        XCTAssertEqual(source.scans, 0)
        let first = monitor.sample([], menuOpen: true, now: 2)
        XCTAssertEqual(first.thermal?.fans, [])
        XCTAssertEqual(first.thermal?.cpu?.average, 42)
        XCTAssertEqual(source.scans, 1)
        XCTAssertEqual(source.reads, ["FNum", "Tp00", "Tg00"])
        source.reads.removeAll()
        XCTAssertEqual(monitor.sample([], menuOpen: true, now: 2.1), first)
        XCTAssertEqual(monitor.sample([], menuOpen: false, now: 4), closed)
        XCTAssertTrue(source.reads.isEmpty)
        XCTAssertEqual(monitor.sample([], menuOpen: true, now: 500), first)
        XCTAssertEqual(source.scans, 1)
        XCTAssertEqual(source.reads, ["Tp00", "Tg00"])
    }

    func testTransientDiscoveryFailureRetriesWithoutScanningEverySecond() {
        let source = Fixture()
        let monitor = ThermalMonitor(source: source)
        XCTAssertEqual(monitor.sample(now: 10), ThermalSnapshot())
        source.keys = ["Tp0Z"]
        source.values = ["Tp0Z": 50, "FNum": 0]
        XCTAssertEqual(monitor.sample(now: 11), ThermalSnapshot())
        XCTAssertEqual(source.scans, 1)
        XCTAssertEqual(monitor.sample(now: 70).cpu?.average, 50)
        XCTAssertEqual(source.scans, 2)
    }
}
