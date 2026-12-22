import AppKit
import XCTest
@testable import LidAwakeApp

final class NanoThermalRowTests: XCTestCase {
    private var sample: ThermalSnapshot {
        ThermalSnapshot(cpu: .init(average: 60, peak: 68, count: 8),
                        gpu: .init(average: 30, peak: 32, count: 14),
                        fans: [.init(rpm: 1000, maximum: 4000), .init(rpm: 2000, maximum: 5000)])
    }

    @MainActor
    func testTooltipBoundariesAndAccessibleReadings() async throws {
        _ = NSApplication.shared
        let meters = NanoMetersView()
        let initialSize = meters.frame.size
        func help(_ x: CGFloat, _ y: CGFloat) -> String {
            meters.view(meters, stringForToolTip: 0, point: NSPoint(x: x, y: y), userData: nil)
        }
        meters.update(snapshot: NanoSnapshot(thermal: sample), power: ChipPower(ane: 3.8), systemWatts: 18)
        XCTAssertTrue(help(190, 136).contains("ANE 3.8 W"))
        XCTAssertTrue(help(64, 24).contains("CPU 平均 60.0 °C，最高 68.0 °C"))
        XCTAssertTrue(help(64, 59).contains("GPU 平均 30.0 °C，最高 32.0 °C"))
        XCTAssertTrue(help(94, 184).contains("风扇 1 1000 RPM，最高 4000 RPM"))
        XCTAssertTrue(help(273, 184).contains("风扇 2 2000 RPM，最高 5000 RPM"))
        XCTAssertTrue(help(273, 233).contains("上传"))
        let summary = try XCTUnwrap(meters.accessibilityValue() as? String)
        for text in ["ANE 3.8 W", "8 个测点", "14 个测点", "风扇 1 1000 RPM", "风扇 2 2000 RPM"] {
            XCTAssertTrue(summary.contains(text), text)
        }
        meters.update(snapshot: NanoSnapshot(), power: ChipPower(), systemWatts: nil)
        XCTAssertEqual(meters.frame.size, initialSize)
        XCTAssertFalse(try XCTUnwrap(meters.accessibilityValue() as? String).contains("1000 RPM"))
    }

    func testAbsentStoppedMissingAndAdditionalFansHaveDistinctDescriptions() {
        let rect = NSRect(x: 10, y: 20, width: 312, height: NanoThermalRow.height)
        var reading = sample
        func row() -> NanoThermalRow { NanoThermalRow(sample: reading, frame: rect) }
        let point = NSPoint(x: rect.maxX - 20, y: rect.midY)
        reading.fans = []
        XCTAssertTrue(row().summary.contains("无风扇"))
        XCTAssertEqual(row().help(at: point), "无风扇")
        reading.fans = nil
        XCTAssertTrue(row().help(at: point).contains("风扇转速不可用"))
        reading.fans = [.init(rpm: 0, maximum: 3000)]
        XCTAssertTrue(row().help(at: point).contains("0 RPM（停转）"))
        reading.fans = [.init(rpm: nil, maximum: nil)]
        XCTAssertEqual(row().help(at: point), "风扇 1 —")
        reading.fans = [.init(rpm: 1300, maximum: nil)]
        XCTAssertEqual(row().help(at: point), "风扇 1 1300 RPM")
        reading.fans = (1...4).map { .init(rpm: $0 * 1000, maximum: 5000) }
        XCTAssertTrue(row().help(at: point).contains("风扇 4 4000 RPM"))
        XCTAssertEqual(row().help(at: point).split(separator: "\n").count, 4)
    }

    func testTemperatureAndFanChangesLeaveTheMenuBarAlone() {
        let snapshot = NanoSnapshot(cpu: 10, gpu: 70)
        var opened = snapshot
        opened.thermal = sample
        for rings in [false, true] {
            let metrics = Set(NanoMetric.allCases)
            XCTAssertEqual(NanoBar(metrics: metrics, snapshot: snapshot, rings: rings),
                           NanoBar(metrics: metrics, snapshot: opened, rings: rings))
        }
    }

    @MainActor
    func testThermalGraphicsUseTheSameRoundedScalesOnBothBackgrounds() async throws {
        _ = NSApplication.shared
        let layout = NanoMeterLayout(fanless: false)
        let size = layout.size
        for mode in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: mode))
            let pixels = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 4, pixelsHigh: Int(size.height) * 4,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            pixels.size = size
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: pixels))
            appearance.performAsCurrentDrawingAppearance {
                NanoThermalRow.drawTemperature(sample.cpu, color: NanoStyle.cpu, in: layout.cpu)
                NanoThermalRow.drawTemperature(sample.gpu, color: NanoStyle.gpu, in: layout.gpu)
                NanoThermalRow(sample: sample, frame: layout.fans).draw()
            }
            func tinted(_ x: CGFloat, _ y: CGFloat, _ color: NSColor) throws -> Bool {
                let pixel = try XCTUnwrap(pixels.colorAt(x: Int(4 * x), y: pixels.pixelsHigh - 1 - Int(4 * y)))
                let rgb = try XCTUnwrap(pixel.usingColorSpace(.sRGB))
                return abs(rgb.redComponent - color.redComponent) < 0.04
                    && abs(rgb.greenComponent - color.greenComponent) < 0.04
                    && abs(rgb.blueComponent - color.blueComponent) < 0.04
            }
            // Half-scale and quarter-scale temperatures must differ at the
            // same height inside their tubes. Both retain a filled bulb.
            let x = layout.cpu.maxX - 45
            XCTAssertTrue(try tinted(x, layout.cpu.midY - 1, NanoStyle.cpu))
            XCTAssertFalse(try tinted(x, layout.cpu.midY - 4, NanoStyle.cpu))
            XCTAssertTrue(try tinted(x, layout.cpu.midY + 5, NanoStyle.cpu))
            XCTAssertTrue(try tinted(x, layout.gpu.midY + 2, NanoStyle.gpu))
            XCTAssertFalse(try tinted(x, layout.gpu.midY - 1, NanoStyle.gpu))
            XCTAssertTrue(try tinted(x, layout.gpu.midY + 5, NanoStyle.gpu))
            // Sample the blue arcs at 45° and 125° from twelve o'clock.
            for (i, center) in [layout.fans.minX + 15.5, layout.fans.midX + 30.5].enumerated() {
                XCTAssertTrue(try tinted(center + 10, layout.fans.midY - 10, NanoStyle.memory))
                XCTAssertEqual(try tinted(center + 11.5, layout.fans.midY + 8, NanoStyle.memory), i == 1)
            }
        }
    }

    @MainActor
    func testOnlyConfirmedFanlessHardwareReflowsThePanel() async throws {
        _ = NSApplication.shared
        for battery in [BatterySummaryView(), nil] as [BatterySummaryView?] {
            let volume = ADI2VolumeView()
            let panel = NanoDashboard(battery: battery, limit: nil, volume: volume)
            let meters = panel.meters
            let initial = panel.bounds.height
            let audioTop = volume.frame.minY
            var heights: [CGFloat] = []
            panel.onSizeChange = { heights.append($0.height) }
            func present(_ thermal: ThermalSnapshot?) {
                meters.update(snapshot: NanoSnapshot(thermal: thermal), power: ChipPower(), systemWatts: nil)
                XCTAssertEqual(meters.frame.size, meters.intrinsicContentSize)
                XCTAssertEqual(meters.frame.maxY + (battery == nil ? 8 : 3), volume.frame.minY)
                XCTAssertTrue(panel.subviews.allSatisfy { panel.bounds.contains($0.frame) })
                let regions = meters.rows.helpRegions
                for (index, r) in regions.enumerated() {
                    XCTAssertTrue(meters.bounds.contains(r))
                    XCTAssertFalse(regions.dropFirst(index + 1).contains { r.intersects($0) })
                }
            }
            present(ThermalSnapshot())
            present(sample)
            present(ThermalSnapshot(fans: [.init(rpm: 0, maximum: 4000)]))
            XCTAssertTrue(heights.isEmpty)
            var passive = sample
            passive.fans = []
            present(passive)
            if battery == nil {
                XCTAssertTrue(heights.isEmpty)
                XCTAssertEqual(volume.frame.minY, audioTop)
                XCTAssertTrue(meters.rows.fans.isEmpty)
                XCTAssertEqual(meters.rows.network.width, meters.bounds.width)
            } else {
                XCTAssertEqual(heights, [initial - 56])
                XCTAssertEqual(volume.frame.minY, audioTop - 56)
                XCTAssertEqual(meters.rows.network.minY, meters.rows.power.maxY)
            }
            let detail = try XCTUnwrap(meters.accessibilityValue() as? String)
            XCTAssertTrue(detail.contains("无风扇"))
            XCTAssertTrue(detail.contains("GPU 平均 30.0"))
            XCTAssertTrue(detail.contains("CPU 平均 60.0"))
            present(nil) // No thermal sample while closed. Keep the geometry.
            present(passive)
            XCTAssertEqual(heights.count, battery == nil ? 0 : 1)
            panel.showState("错误", color: .systemRed, displayError: true)
            present(sample)
            panel.showState("正常", color: .secondaryLabelColor)
            XCTAssertEqual(heights, battery == nil ? [initial + 22, initial]
                : [initial - 56, initial - 34, initial + 22, initial])
            XCTAssertEqual(volume.frame.minY, audioTop)
        }
    }
}
