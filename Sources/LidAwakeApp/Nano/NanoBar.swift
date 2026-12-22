// Compact rings and network readouts adapted from OSX Stats Nano's
// PercentageCircleWidget and NetworkWidget (MIT). See THIRD_PARTY_NOTICES.md.
import AppKit

/// Compare the displayed values, so sub-percent changes and small byte deltas
/// do not replace the status item's image.
struct NanoBar: Equatable {
    struct Gauge: Equatable {
        let metric: NanoMetric
        let value: Int?
        let color: NSColor
    }

    private var style: NanoGauge { NanoGauge(rings: rings) }

    private(set) var gauges: [Gauge] = []
    let rings: Bool
    private var down: String?
    private var up: String?

    init(metrics: Set<NanoMetric>, snapshot: NanoSnapshot, rings: Bool = false) {
        self.rings = rings
        func percent(_ value: Double?) -> Int? { value.flatMap { (0...100).contains($0) ? Int($0.rounded()) : nil } }
        if metrics.contains(.cpu) {
            gauges.append(Gauge(metric: .cpu, value: percent(snapshot.cpu), color: NanoStyle.cpu))
        }
        if metrics.contains(.memory) {
            gauges.append(Gauge(metric: .memory, value: percent(snapshot.memory?.percentage),
                                color: (snapshot.memory?.pressure ?? .unknown).color))
        }
        if metrics.contains(.gpu) {
            gauges.append(Gauge(metric: .gpu, value: percent(snapshot.gpu), color: NanoStyle.gpu))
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

    private static let rateWidth: CGFloat = 32
    private static let rateGap: CGFloat = 9
    // Keep one font for the life of the app. Crash reports point to a rare nil
    // from this nonnull API during a redraw, which makes text drawing abort.
    private static let rateAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .medium),
        .foregroundColor: NSColor.labelColor,
    ]

    /// A single native status button keeps the battery, Sparkle badge and
    /// monitors together. With no gauges or rates, keep its template image.
    func image(beside icon: NSImage?, appearance: NSAppearance) -> NSImage? {
        guard down != nil || !gauges.isEmpty else { return icon }
        let marks = rings ? min(1, gauges.count) : gauges.count
        let first = down == nil ? 0 : Self.rateWidth + (marks > 0 || icon != nil ? Self.rateGap : 0)
        let tailGap = marks > 0 && icon == nil ? style.gap : 0
        let iconX = first + CGFloat(marks) * style.pitch - tailGap
        let size = NSSize(width: iconX + (icon?.size.width ?? 0), height: 22)
        return NSImage(size: size, flipped: false) { rect in
            appearance.performAsCurrentDrawingAppearance {
                if let down, let up {
                    drawRate("↓", down, y: rect.midY)
                    drawRate("↑", up, y: rect.midY - 11)
                }
                if rings, marks > 0 {
                    let cpu = gauges.first { $0.metric == .cpu }
                    let gpu = gauges.first { $0.metric == .gpu }
                    let memory = gauges.first { $0.metric == .memory }
                    let center = NSPoint(x: first + style.markWidth / 2, y: rect.midY)
                    NanoLoadRing(cpu: cpu?.value, gpu: gpu?.value)
                        .draw(at: center, showsProcessors: cpu != nil || gpu != nil, memory: memory)
                } else {
                    for (i, gauge) in gauges.enumerated() {
                        let bar = NSRect(x: first + CGFloat(i) * style.pitch, y: rect.midY - 8,
                                         width: style.markWidth, height: 16)
                        NanoGauge.bar(value: gauge.value, color: gauge.color, in: bar)
                    }
                }
                if let icon {
                    let frame = NSRect(x: iconX, y: (rect.height - icon.size.height) / 2,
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
        let attributes = Self.rateAttributes
        let text = value as NSString
        let x = Self.rateWidth - ceil(text.size(withAttributes: attributes).width)
        (arrow as NSString).draw(at: NSPoint(x: 0, y: y), withAttributes: attributes)
        text.draw(at: NSPoint(x: x, y: y), withAttributes: attributes)
    }
}
