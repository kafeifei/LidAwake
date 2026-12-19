import AppKit
import XCTest
@testable import LidAwakeApp

final class NanoMetersTests: XCTestCase {
    @MainActor
    func testMetersExposeUsagePowerAndRatesWithoutABattery() async throws {
        _ = NSApplication.shared
        let meters = NanoMetersView()
        XCTAssertEqual(meters.frame.size, meters.intrinsicContentSize)
        let memory = MemoryStats(totalBytes: 512 << 30, usedBytes: 192 << 30)
        let network = NetworkThroughput(bytesInPerSec: 2_411_725, bytesOutPerSec: 128 << 10)
        let sample = NanoSnapshot(cpu: 24, memory: memory, gpu: 12, network: network)
        let power = ChipPower(cpu: 5.2, gpu: 3.4, memory: 2.1, ane: 0.6)
        meters.update(snapshot: sample, power: power, systemWatts: 51.8)
        let summary = try XCTUnwrap(meters.accessibilityValue() as? String)
        for reading in [
            "CPU 24%，5.2 W", "内存 192 / 512 GB，38%，2.1 W", "GPU 12%，3.4 W",
            "ANE 0.6 W", "系统总计 51.8 W", "下载 2.3 MB/s", "上传 128 KB/s",
        ] {
            XCTAssertTrue(summary.contains(reading), reading)
        }
    }

    @MainActor
    func testIdleMissingAndInvalidReadingsAreDistinct() async throws {
        _ = NSApplication.shared
        let meters = NanoMetersView()
        let network = NetworkThroughput(bytesInPerSec: 0, bytesOutPerSec: 0)
        let sample = NanoSnapshot(cpu: 0, gpu: .nan, network: network)
        let power = ChipPower(cpu: 0, gpu: .infinity, ane: -1)
        meters.update(snapshot: sample, power: power, systemWatts: nil)
        let summary = try XCTUnwrap(meters.accessibilityValue() as? String)
        XCTAssertTrue(summary.contains("CPU 0%，0.0 W"))
        XCTAssertTrue(summary.contains("GPU —，—"))
        XCTAssertTrue(summary.contains("ANE —，系统总计 —"))
        XCTAssertTrue(summary.contains("下载 0 KB/s，上传 0 KB/s"))

        meters.update(snapshot: NanoSnapshot(), power: ChipPower(), systemWatts: nil)
        let cleared = try XCTUnwrap(meters.accessibilityValue() as? String)
        XCTAssertFalse(cleared.contains("0"))
        XCTAssertTrue(cleared.contains("下载 —，上传 —"))
    }
}
