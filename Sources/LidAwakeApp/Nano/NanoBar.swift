// Compact rings and network readouts adapted from OSX Stats Nano's
// PercentageCircleWidget and NetworkWidget (MIT). See THIRD_PARTY_NOTICES.md.
import AppKit

/// Compare the displayed values, so sub-percent changes and small byte deltas
/// do not replace the status item's image.
struct NanoBar: Equatable {
    struct Gauge: Equatable {
        let initial: String
        let value: Int?
        let color: NSColor
    }

    private static func tint(day: Int, night: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }

    private static let systemGreen = tint(day: 0x008767, night: 0x52E3B1)
    private static let systemBlue = tint(day: 0x1071C7, night: 0x83CAFF)
    private static let systemPurple = tint(day: 0x8E63CB, night: 0xC1A0FD)

    private(set) var gauges: [Gauge] = []
    let rings: Bool
    private var down: String?
    private var up: String?

    init(metrics: Set<NanoMetric>, snapshot: NanoSnapshot, rings: Bool = false) {
        self.rings = rings
        func percent(_ value: Double?) -> Int? { value.flatMap { (0...100).contains($0) ? Int($0.rounded()) : nil } }
        if metrics.contains(.cpu) {
            gauges.append(Gauge(initial: "C", value: percent(snapshot.cpu), color: Self.systemGreen))
        }
        if metrics.contains(.memory) {
            gauges.append(Gauge(initial: "M", value: percent(snapshot.memory?.percentage), color: Self.systemBlue))
        }
        if metrics.contains(.gpu) {
            gauges.append(Gauge(initial: "G", value: percent(snapshot.gpu), color: Self.systemPurple))
        }
        if metrics.contains(.network) {
            down = snapshot.network.map { Self.shortRate($0.bytesInPerSec) } ?? "—"
            up = snapshot.network.map { Self.shortRate($0.bytesOutPerSec) } ?? "—"
        }
    }

    // At most four characters, independent of the number of digits.
    static func shortRate(_ bytes: UInt64) -> String {
        let units = ["K", "M", "G", "T", "P", "E"]
        var value = Double(bytes) / 1024
        var unit = 0
        while value >= 999.5 && unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        let number = unit > 0 && value < 9.95
            ? String(format: "%.1f", value) : String(Int(value.rounded()))
        return number + units[unit]
    }

    private var width: CGFloat {
        (down == nil ? 0 : 34) + CGFloat(gauges.count) * (rings ? 21 : 10)
    }

    /// A single native status button keeps the battery, Sparkle badge and
    /// monitors together. With no gauges or rates, keep its template image.
    func image(beside icon: NSImage?, appearance: NSAppearance) -> NSImage? {
        guard width > 0 else { return icon }
        let gap: CGFloat = icon != nil && !gauges.isEmpty ? 3 : 0
        let size = NSSize(width: width + gap + (icon?.size.width ?? 0), height: 22)
        return NSImage(size: size, flipped: false) { rect in
            appearance.performAsCurrentDrawingAppearance {
                var x: CGFloat = 0
                if let down, let up {
                    drawRate("↓", down, y: rect.midY)
                    drawRate("↑", up, y: rect.midY - 11)
                    x += 34
                }
                for gauge in gauges {
                    if rings {
                        draw(gauge, at: NSPoint(x: x + 9, y: rect.midY))
                        x += 21
                    } else {
                        let bar = NSRect(x: x, y: rect.midY - 8, width: 6, height: 16)
                        let path = NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2)
                        NSColor.labelColor.withAlphaComponent(0.23).setFill()
                        path.fill()
                        if let value = gauge.value, value > 0 {
                            NSGraphicsContext.saveGraphicsState()
                            path.addClip()
                            gauge.color.setFill()
                            NSRect(x: x, y: bar.minY, width: 6, height: max(1, 0.16 * CGFloat(value))).fill()
                            NSGraphicsContext.restoreGraphicsState()
                        }
                        x += 10
                    }
                }
                if let icon {
                    let frame = NSRect(x: x + gap, y: (rect.height - icon.size.height) / 2,
                                       width: icon.size.width, height: icon.size.height)
                    icon.draw(in: frame)
                    if icon.isTemplate {
                        NSColor.labelColor.setFill()
                        frame.fill(using: .sourceAtop)
                    }
                }
            }
            return true
        }
    }

    private func drawRate(_ arrow: String, _ value: String, y: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ]
        let text = value as NSString
        let x = 28 - ceil(text.size(withAttributes: attributes).width)
        (arrow as NSString).draw(at: NSPoint(x: 0, y: y), withAttributes: attributes)
        text.draw(at: NSPoint(x: x, y: y), withAttributes: attributes)
    }

    private func draw(_ gauge: Gauge, at center: NSPoint) {
        let track = NSBezierPath(ovalIn: NSRect(x: center.x - 7.5, y: center.y - 7.5, width: 15, height: 15))
        NSColor.labelColor.withAlphaComponent(0.22).setStroke()
        track.lineWidth = 2
        track.stroke()
        if let value = gauge.value, value > 0 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: 7.5, startAngle: 90,
                          endAngle: 90 - 3.6 * CGFloat(value), clockwise: true)
            gauge.color.setStroke()
            arc.lineWidth = 2
            arc.lineCapStyle = .round
            arc.stroke()
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 8, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ]
        let initial = gauge.initial as NSString
        let size = initial.size(withAttributes: attributes)
        initial.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2),
                     withAttributes: attributes)
    }
}
