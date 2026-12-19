import AppKit
import XCTest
@testable import LidAwakeApp

final class NanoLoadRingTests: XCTestCase {
    func testEveryPairSharesOneCircleAndPreservesBothLoads() {
        for cpu in 0...100 {
            for gpu in 0...100 {
                let ring = NanoLoadRing(cpu: cpu, gpu: gpu)
                let total = CGFloat(cpu + gpu) / 100
                XCTAssertEqual(ring.isFull, total >= 1)
                XCTAssertEqual(ring.density, max(1, total))
                XCTAssertEqual(ring.cpuFraction + ring.gpuFraction, min(1, total), accuracy: 1e-12)
                XCTAssertEqual(ring.cpuFraction * ring.density * 100, CGFloat(cpu), accuracy: 1e-12)
                XCTAssertEqual(ring.gpuFraction * ring.density * 100, CGFloat(gpu), accuracy: 1e-12)
            }
        }
    }

    func testBothArcsCompressEvenIfOneLoadIsSmall() {
        let ring = NanoLoadRing(cpu: 80, gpu: 30)
        XCTAssertEqual(ring.cpuFraction, 8.0 / 11, accuracy: 1e-12)
        XCTAssertEqual(ring.gpuFraction, 3.0 / 11, accuracy: 1e-12)
        XCTAssertEqual(ring.density, 1.1)
        XCTAssertEqual(NanoLoadRing(cpu: nil, gpu: 100).gpuFraction, 1)
        XCTAssertEqual(NanoLoadRing(cpu: 100, gpu: nil).cpuFraction, 1)
        XCTAssertEqual(NanoLoadRing(cpu: nil, gpu: nil).density, 1)
    }

    @MainActor
    func testOnlyOverloadDeepensBothColorsInEachAppearance() async throws {
        _ = NSApplication.shared
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                let exact = NanoLoadRing(cpu: 60, gpu: 40)
                XCTAssertEqual(exact.cpuColor, NanoStyle.cpu)
                XCTAssertEqual(exact.gpuColor, NanoStyle.gpu)
                func light(_ color: NSColor) -> CGFloat {
                    let rgb = color.usingColorSpace(.sRGB)!
                    return rgb.redComponent + rgb.greenComponent + rgb.blueComponent
                }
                let stages = [exact, NanoLoadRing(cpu: 90, gpu: 60), NanoLoadRing(cpu: 100, gpu: 100)]
                for (a, b) in zip(stages, stages.dropFirst()) {
                    XCTAssertLessThan(light(b.cpuColor), light(a.cpuColor))
                    XCTAssertLessThan(light(b.gpuColor), light(a.gpuColor))
                }
            }
        }
    }

    @MainActor
    func testLightAndDarkShareTheSameLoadAndPressureColors() async throws {
        _ = NSApplication.shared
        func rgb(_ color: NSColor) -> Int {
            let c = color.usingColorSpace(.sRGB)!
            return [c.redComponent, c.greenComponent, c.blueComponent].reduce(0) {
                ($0 << 8) | Int(($1 * 255).rounded())
            }
        }
        var palettes = [[Int]]()
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                let base = NanoLoadRing(cpu: 60, gpu: 40)
                let full = NanoLoadRing(cpu: 100, gpu: 100)
                XCTAssertEqual([rgb(base.cpuColor), rgb(base.gpuColor)], [0x52E3B1, 0xC1A0FD])
                XCTAssertEqual([rgb(full.cpuColor), rgb(full.gpuColor)], [0x13A473, 0x9768E9])
                let pressures: [MemoryPressure] = [.normal, .warning, .critical]
                XCTAssertEqual(pressures.map { rgb($0.color) }, [0x83CAFF, 0xFFCE79, 0xFF867D])
                XCTAssertEqual(rgb(NanoStyle.ane), 0xFFC082)
                // Cover every density step between 1x and 2x.
                palettes.append((0...100).flatMap { gpu -> [Int] in
                    let ring = NanoLoadRing(cpu: 100, gpu: gpu)
                    return [rgb(ring.cpuColor), rgb(ring.gpuColor)]
                })
            }
        }
        XCTAssertEqual(palettes[0], palettes[1])
    }

    @MainActor
    func testPressureOnlyChangesMemoryAndInvalidatesTheVisibleBar() async throws {
        _ = NSApplication.shared
        let meters = NanoMetersView()
        for rings in [false, true] {
            var last: NanoBar?
            var lastHidden: NanoBar?
            for level: MemoryPressure in [.normal, .warning, .critical, .unknown] {
                let ram = MemoryStats(totalBytes: 100, usedBytes: 54, pressure: level)
                let snapshot = NanoSnapshot(cpu: 90, memory: ram, gpu: 60)
                let bar = NanoBar(metrics: [.cpu, .memory, .gpu], snapshot: snapshot, rings: rings)
                let hidden = NanoBar(metrics: [.cpu, .gpu], snapshot: snapshot, rings: rings)
                XCTAssertEqual(bar.gauges.map(\.value), [90, 54, 60])
                XCTAssertEqual(bar.gauges.map(\.color), [NanoStyle.cpu, level.color, NanoStyle.gpu])
                if let last, let lastHidden {
                    XCTAssertNotEqual(bar, last)
                    XCTAssertEqual(hidden, lastHidden)
                }
                meters.update(snapshot: snapshot, power: .init(), systemWatts: nil)
                let value = try XCTUnwrap(meters.accessibilityValue() as? String)
                XCTAssertTrue(value.contains("内存压力" + level.title))
                last = bar
                lastHidden = hidden
            }
        }
    }

    @MainActor
    func testNativeRingOrientationAndIndependentMemoryFill() async throws {
        _ = NSApplication.shared
        let look = try XCTUnwrap(NSAppearance(named: .aqua))
        func render(cpu: Double, gpu: Double, used: UInt64, pressure: MemoryPressure) throws -> NSBitmapImageRep {
            let ram = MemoryStats(totalBytes: 100, usedBytes: used, pressure: pressure)
            let bar = NanoBar(metrics: [.cpu, .memory, .gpu],
                              snapshot: .init(cpu: cpu, memory: ram, gpu: gpu), rings: true)
            let image = try XCTUnwrap(bar.image(beside: nil, appearance: look))
            let rep = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 44, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = image.size
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
            image.draw(in: NSRect(origin: .zero, size: image.size), from: .zero, operation: .copy, fraction: 1)
            return rep
        }
        func sample(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> NSColor {
            try XCTUnwrap(rep.colorAt(x: x * 2, y: y * 2)?.usingColorSpace(.sRGB))
        }

        let half = try render(cpu: 25, gpu: 25, used: 50, pressure: .normal)
        let left = try sample(half, 4, 17)
        let right = try sample(half, 14, 17)
        XCTAssertGreaterThan(left.greenComponent, left.blueComponent)
        XCTAssertGreaterThan(right.blueComponent, right.greenComponent)
        XCTAssertLessThan(try sample(half, 9, 3).alphaComponent, 0.5)
        let full = try render(cpu: 60, gpu: 40, used: 50, pressure: .normal)
        let dense = try render(cpu: 90, gpu: 60, used: 50, pressure: .critical)
        XCTAssertGreaterThan(try sample(full, 9, 3).alphaComponent, 0.9)
        XCTAssertLessThan(try sample(dense, 4, 17).greenComponent, left.greenComponent)
        XCTAssertLessThan(try sample(dense, 14, 17).blueComponent, right.blueComponent)
        for image in [half, full, dense] {
            // The bitmap's first row is at the top.
            XCTAssertLessThan(try sample(image, 9, 8).alphaComponent, 0.5)
            XCTAssertGreaterThan(try sample(image, 9, 14).alphaComponent, 0.9)
        }
        let blue = try sample(full, 9, 14)
        let red = try sample(dense, 9, 14)
        XCTAssertGreaterThan(blue.blueComponent, blue.redComponent)
        XCTAssertGreaterThan(red.redComponent, red.blueComponent)
    }

    @MainActor
    func testEverySelectionOfLoadMetricsFitsOneMark() async throws {
        _ = NSApplication.shared
        let look = try XCTUnwrap(NSAppearance(named: .aqua))
        for mask in 1...7 {
            var metrics = Set<NanoMetric>()
            if mask & 1 != 0 { metrics.insert(.cpu) }
            if mask & 2 != 0 { metrics.insert(.memory) }
            if mask & 4 != 0 { metrics.insert(.gpu) }
            for snapshot in [NanoSnapshot(), NanoSnapshot(cpu: 100, gpu: 100)] {
                let bar = NanoBar(metrics: metrics, snapshot: snapshot, rings: true)
                let image = try XCTUnwrap(bar.image(beside: nil, appearance: look))
                XCTAssertEqual(image.size, NSSize(width: 18, height: 22))
            }
        }
    }
}
