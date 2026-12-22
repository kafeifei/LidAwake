import AppKit
import XCTest
@testable import LidAwakeApp

final class NanoGaugeTests: XCTestCase {
    /// Sample above menu-bar scale so a single antialiased pixel can't hide a
    /// flat end or make two touching progress segments look like one.
    @MainActor
    private func bitmap(_ draw: () -> Void) throws -> NSBitmapImageRep {
        _ = NSApplication.shared
        let image = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 288, pixelsHigh: 288, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        image.size = NSSize(width: 24, height: 24)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: image))
        NSColor.clear.setFill()
        NSRect(origin: .zero, size: image.size).fill(using: .copy)
        draw()
        return image
    }

    private func alpha(_ image: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) throws -> CGFloat {
        try XCTUnwrap(image.colorAt(x: Int(x * 12), y: 287 - Int(y * 12))).alphaComponent
    }

    @MainActor
    func testArcCapsFitTheMeasuredSweepOnBothSides() async throws {
        for direction: CGFloat in [-1, 1] {
            func arc(_ percent: CGFloat) throws -> NSBitmapImageRep {
                try bitmap {
                    NanoGauge.arc(center: NSPoint(x: 12, y: 12), radius: 7.8, width: 2.4,
                                  start: 270, sweep: direction * 3.6 * percent, color: .green)
                }
            }
            let quarter = try arc(25)
            let tip = 12 + direction * 7.8
            let edge = 12 + direction * 8.7
            XCTAssertGreaterThan(try alpha(quarter, tip, 11.7), 0.9)
            XCTAssertLessThan(try alpha(quarter, tip, 12.3), 0.1)
            XCTAssertLessThan(try alpha(quarter, edge, 11.85), 0.1)
            XCTAssertGreaterThan(try alpha(quarter, edge, 10.8), 0.9)
            let tiny = try arc(1)
            XCTAssertGreaterThan(try alpha(tiny, 12 + direction * 0.24, 4.2), 0.9)
            XCTAssertLessThan(try alpha(tiny, 12 - direction * 0.24, 4.2), 0.1)
            XCTAssertLessThan(try alpha(tiny, 12 + direction * 0.7, 4.2), 0.1)
            XCTAssertLessThan(try alpha(arc(0), 12, 4.2), 0.1)
            XCTAssertLessThan(try alpha(arc(99), 12 - direction * 0.24, 4.2), 0.1)
            XCTAssertGreaterThan(try alpha(arc(100), 12 - direction * 0.24, 4.2), 0.9)
        }
    }

    @MainActor
    func testLowAndHighBarsHaveRoundedFillInsideTheirTrack() async throws {
        for height: CGFloat in [14, 16] {
            let frame = NSRect(x: 8, y: 3, width: 8, height: height)
            func render(_ value: Int?) throws -> NSBitmapImageRep {
                try bitmap { NanoGauge.bar(value: value, color: .green, track: .black, in: frame) }
            }
            for level in [nil, -8, 0, 1, 8, 16, 27, 49, 50, 57, 58, 70, 99, 100, 110] as [Int?] {
                let im = try render(level)
                let value = min(100, max(0, level ?? 0))
                let h = value > 0 ? max(1, height * CGFloat(value) / 100) : 0
                if h > 0 {
                    XCTAssertGreaterThan(try alpha(im, 12, 3 + h - 0.18), 0.9)
                    XCTAssertLessThan(try alpha(im, 8.3, 3 + h - 0.15), 0.4)
                }
                XCTAssertLessThan(try alpha(im, 12, 3 + h + 0.12), 0.4)
                XCTAssertLessThan(try alpha(im, 8.3, 3.3), 0.1)
                XCTAssertLessThan(try alpha(im, 8.3, 3 + height - 0.3), 0.1)
            }
            // Inside the bottom cap, a square fill used to reach these
            // shoulders. The rounded top should leave only the track here.
            let low = try render(8)
            for x: CGFloat in [9.7, 14.3] {
                XCTAssertLessThan(try alpha(low, x, 3 + 0.08 * height - 0.15), 0.4)
            }
        }
    }

    @MainActor
    func testRoundedMemoryLevelRetainsHeightAtEveryPercentage() async {
        for radius: CGFloat in [4.65, 8] {
            let center = NSPoint(x: 12, y: 12)
            for level in 1..<100 {
                let h = 2 * radius * CGFloat(level) / 100
                let fill = NanoGauge.discFill(center: center, radius: radius, height: h,
                                              corner: 0.23 * min(radius, h))
                XCTAssertEqual(fill.bounds.minY, center.y - radius, accuracy: 0.005)
                XCTAssertEqual(fill.bounds.height, h, accuracy: 0.005)
                XCTAssertLessThanOrEqual(fill.bounds.width, 2 * radius + 0.01)
                XCTAssertTrue(fill.contains(NSPoint(x: center.x, y: center.y - radius + h * 0.95)))
            }
        }
    }

    @MainActor
    func testPowerCapsulesIncludeTheRemainderAndPreserveProportions() async throws {
        let frame = NSRect(x: 17, y: 20, width: 103, height: 4)
        let segments = NanoMetersView.powerSegments(in: frame, components: [
            (50, .green), (nil, .blue), (20, .purple), (0, .yellow), (0.5, .orange),
        ], total: 100)
        XCTAssertEqual(segments.map { $0.1 }, [.green, .purple, .orange, NanoStyle.track])
        XCTAssertEqual(segments.map { $0.0.width }, [50, 20, 0.5, 29.5])
        XCTAssertEqual(try XCTUnwrap(segments.first).0.minX, frame.minX)
        XCTAssertEqual(try XCTUnwrap(segments.last).0.maxX, frame.maxX)
        for (a, b) in zip(segments, segments.dropFirst()) {
            XCTAssertEqual(b.0.minX - a.0.maxX, 1, accuracy: 0.001)
        }
        for (rect, _) in segments {
            let path = NanoGauge.capsule(rect)
            let inset = min(rect.width, rect.height) * 0.05
            XCTAssertTrue(path.contains(NSPoint(x: rect.midX, y: rect.midY)))
            for x in [rect.minX + inset, rect.maxX - inset] {
                XCTAssertFalse(path.contains(NSPoint(x: x, y: rect.minY + inset)))
                XCTAssertFalse(path.contains(NSPoint(x: x, y: rect.maxY - inset)))
            }
        }
    }

    @MainActor
    func testMissingOrInconsistentPowerDrawsOneNeutralTrack() async {
        let frame = NSRect(x: 1, y: 2, width: 64, height: 4)
        for total in [nil, .infinity, .nan, 0, -1, 3] as [Double?] {
            let parts = NanoMetersView.powerSegments(in: frame, components: [(4, .green)], total: total)
            XCTAssertEqual(parts.map { $0.0 }, [frame])
            XCTAssertEqual(parts.map { $0.1 }, [NanoStyle.track])
        }
        let full = NanoMetersView.powerSegments(in: frame, components: [(4, .green)], total: 4)
        XCTAssertEqual(full.map { $0.0 }, [frame])
        XCTAssertEqual(full.map { $0.1 }, [.green])
    }
}
