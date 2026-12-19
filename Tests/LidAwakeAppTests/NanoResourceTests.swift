import Darwin
import XCTest
@testable import LidAwakeApp

final class NanoResourceTests: XCTestCase {
    func testCPUReportsBusyFractionOnlyAcrossValidSamples() {
        let monitor = CPUMonitor()
        XCTAssertNil(monitor.usage(for: (10, 20, 30, 40)))
        XCTAssertEqual(monitor.usage(for: (11, 21, 42, 42)), 25)
        XCTAssertNil(monitor.usage(for: (11, 21, 42, 42)))
        XCTAssertEqual(monitor.usage(for: (11, 21, 48, 42)), 0)
        monitor.reset()
        XCTAssertNil(monitor.usage(for: (12, 21, 49, 42)))
        XCTAssertNil(monitor.usage(for: nil))
        XCTAssertNil(monitor.usage(for: (13, 21, 50, 42)))
    }

    func testCPURebasesAfterCounterWrapWithoutOverflow() {
        let monitor = CPUMonitor()
        XCTAssertNil(monitor.usage(for: (0, 0, 0, 0)))
        XCTAssertEqual(monitor.usage(for: (.max, .max, .max, .max)), 75)
        XCTAssertNil(monitor.usage(for: (0, .max, .max, .max)))
        XCTAssertEqual(monitor.usage(for: (1, .max, .max, .max)), 100)
    }

    func testMemoryExcludesReclaimablePagesAndCountsCompressedStorageOnce() {
        var stats = vm_statistics64_data_t()
        stats.internal_page_count = 45
        stats.purgeable_count = 5
        stats.wire_count = 10
        stats.compressor_page_count = 3
        stats.external_page_count = 100
        XCTAssertEqual(MemoryMonitor.usedPages(stats), 53)
        stats.purgeable_count = 46
        XCTAssertEqual(MemoryMonitor.usedPages(stats), 13)

        let usage = MemoryStats(totalBytes: 16 << 30, usedBytes: 6 << 30)
        XCTAssertEqual(usage.percentage, 37.5)
        XCTAssertEqual(usage.usedGB, 6)
        XCTAssertEqual(usage.totalGB, 16)
    }

    func testMemoryPressureUsesSystemLevelIndependentlyOfBytesUsed() {
        XCTAssertEqual(MemoryPressure(level: 1), .normal)
        XCTAssertEqual(MemoryPressure(level: 2), .warning)
        XCTAssertEqual(MemoryPressure(level: 4), .critical)
        for invalid: UInt32 in [0, 3, 5, .max] {
            XCTAssertEqual(MemoryPressure(level: invalid), .unknown)
        }
        for pressure: MemoryPressure in [.normal, .warning, .critical, .unknown] {
            let memory = MemoryStats(totalBytes: 500, usedBytes: 465, pressure: pressure)
            XCTAssertEqual(memory.percentage, 93)
            XCTAssertEqual(memory.pressure, pressure)
        }
    }

    func testGPUHandlesAlternateCountersAndDistinguishesIdleFromUnavailable() {
        XCTAssertEqual(GPUMonitor.utilization(in: ["Device Utilization %": 0]), 0)
        XCTAssertEqual(GPUMonitor.utilization(in: ["GPU Activity(%)": 85.5]), 85.5)
        XCTAssertNil(GPUMonitor.utilization(in: [:]))
        XCTAssertNil(GPUMonitor.utilization(in: ["Device Utilization %": -1, "GPU Activity(%)": 101]))
        XCTAssertNil(GPUMonitor.utilization(in: ["GPU Activity(%)": Double.nan]))
    }
}
