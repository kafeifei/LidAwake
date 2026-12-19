import XCTest
@testable import LidAwakeApp

final class ChipPowerTests: XCTestCase {
    private func reading(_ count: Int64, _ unit: String = "mJ") -> ChipEnergy {
        ChipEnergy(count: count, unit: unit)
    }

    func testPowerUsesElapsedTimeAndEachChannelsUnits() {
        let before = ["CPU Energy": reading(200), "GPU Energy": reading(10, "uJ"),
                      "ANE": reading(7, "µJ"), "DRAM": reading(.max - 4_000_000_000, "nJ")]
        let after = ["CPU Energy": reading(3_200), "GPU Energy": reading(500_010, "uJ"),
                     "ANE": reading(7, "µJ"), "DRAM": reading(.max, "nJ")]
        XCTAssertEqual(ChipEnergy.watts(from: before, to: after, seconds: 2),
                       ChipPower(cpu: 1.5, gpu: 0.25, memory: 2, ane: 0))
    }

    func testUltraAddsDiesOnceAndIgnoresComponentChannelsWhenAggregateExists() {
        let after = ["DIE_0_CPU Energy": reading(600), "DIE_1_CPU Energy": reading(400),
                     "DIE_0_MCPU0_0": reading(50), "GPU Energy": reading(2_000),
                     "GPU0_0": reading(2_000), "DRAM0_0": reading(750), "DRAM0_1": reading(500),
                     "ANE0": reading(100), "ANE1": reading(150), "ANE_SRAM": reading(500)]
        let before = after.mapValues { _ in reading(0) }
        XCTAssertEqual(ChipEnergy.watts(from: before, to: after, seconds: 1),
                       ChipPower(cpu: 1, gpu: 2, memory: 1.25, ane: 0.25))
        var sample = after
        var baseline = before
        sample["CPU Energy"] = reading(1_000)
        baseline["CPU Energy"] = reading(0)
        XCTAssertEqual(ChipEnergy.watts(from: baseline, to: sample, seconds: 1).cpu, 1)
        sample.removeValue(forKey: "DRAM0_1")
        XCTAssertNil(ChipEnergy.watts(from: baseline, to: sample, seconds: 1).memory)
    }

    func testCounterResetsMissingReadingsAndBadUnitsAreUnavailable() {
        let before = ["CPU Energy": reading(200), "GPU Energy": reading(1, "ticks"),
                      "DRAM": reading(5), "ANE": reading(-1)]
        let after = ["CPU Energy": reading(1), "GPU Energy": reading(3, "ticks"),
                     "DRAM": reading(500, "nJ"), "ANE": reading(0)]
        XCTAssertEqual(ChipEnergy.watts(from: before, to: after, seconds: 1), ChipPower())
        XCTAssertEqual(ChipEnergy.watts(from: [:], to: after, seconds: 1), ChipPower())
    }

    func testRejectsStaleAndInvalidTimes() {
        for interval in [0, -1, 0.001, 30, Double.infinity, Double.nan] {
            let power = ChipEnergy.watts(from: ["CPU Energy": reading(10)],
                                         to: ["CPU Energy": reading(20)], seconds: interval)
            XCTAssertEqual(power, ChipPower())
        }
    }
}
