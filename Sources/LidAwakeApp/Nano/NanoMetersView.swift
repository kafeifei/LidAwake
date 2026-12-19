import AppKit

/// One lightweight native menu row. Network history advances with the sampler,
/// never with redraws or a separate animation clock.
final class NanoMetersView: NSView {
    private static let size = NSSize(width: 294, height: 136)
    override var intrinsicContentSize: NSSize { Self.size }
    override var isFlipped: Bool { true }

    private var snapshot = NanoSnapshot()
    private var power = ChipPower()
    private var systemWatts: Double?
    private static let sampleCount = 24
    private var history: [NetworkThroughput] = []

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("系统负载、功率与网速")
    }

    required init?(coder: NSCoder) { nil }

    func update(snapshot: NanoSnapshot, power: ChipPower, systemWatts: Double?) {
        self.snapshot = snapshot
        self.power = power
        self.systemWatts = systemWatts
        if let sample = snapshot.network {
            if history.count == Self.sampleCount { history.removeFirst() }
            history.append(sample)
        } else {
            // Don't join two different network interfaces across a missing sample.
            history.removeAll(keepingCapacity: true)
        }
        needsDisplay = true
    }

    private var memoryLabel: String {
        guard let memory = snapshot.memory else { return "内存" }
        let used = String(format: memory.usedGB < 10 ? "%.1f" : "%.0f", memory.usedGB)
        return String(format: "内存 %@ / %.0f GB", used, memory.totalGB)
    }

    private func watts(_ value: Double?, compact: Bool = false) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        return String(format: compact && value >= 99.95 ? "%.0f W" : "%.1f W", value)
    }

    private func percentage(_ value: Double?) -> String {
        guard let value, (0...100).contains(value) else { return "—" }
        return String(Int(value.rounded()))
    }

    override func accessibilityValue() -> Any? {
        func usage(_ value: Double?) -> String {
            let number = percentage(value)
            return number == "—" ? number : number + "%"
        }
        return [
            "CPU \(usage(snapshot.cpu))，\(watts(power.cpu))",
            "\(memoryLabel)，\(usage(snapshot.memory?.percentage))，\(watts(power.memory))",
            "GPU \(usage(snapshot.gpu))，\(watts(power.gpu))",
            "ANE \(watts(power.ane))，系统总计 \(watts(systemWatts))",
            "下载 \(snapshot.network?.formattedIn ?? "—")，上传 \(snapshot.network?.formattedOut ?? "—")",
        ].joined(separator: "。")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        func tint(_ day: Int, _ night: Int) -> NSColor {
            let rgb = dark ? night : day
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        let cpu = tint(0x008767, 0x52e3b1), memory = tint(0x1071c7, 0x83caff)
        let gpu = tint(0x8e63cb, 0xc1a0fd), ane = tint(0xbf660e, 0xffc082)
        dial("CPU", x: bounds.width / 6, usage: snapshot.cpu, power: power.cpu, color: cpu)
        dial(memoryLabel, x: bounds.midX, usage: snapshot.memory?.percentage, power: power.memory, color: memory)
        dial("GPU", x: bounds.width * 5 / 6, usage: snapshot.gpu, power: power.gpu, color: gpu)
        drawPower(components: [(power.cpu, cpu), (power.memory, memory), (power.gpu, gpu), (power.ane, ane)],
                  aneColor: ane)
        rate("↓", snapshot.network?.formattedIn, \.bytesInPerSec, x: 7, color: cpu)
        rate("↑", snapshot.network?.formattedOut, \.bytesOutPerSec, x: bounds.midX + 9, color: memory)
    }

    private func text(_ title: String, _ size: CGFloat, _ weight: NSFont.Weight = .medium,
                      _ color: NSColor = .labelColor) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ])
    }

    private func center(_ title: NSAttributedString, _ x: CGFloat, _ y: CGFloat) {
        let size = title.size()
        title.draw(at: NSPoint(x: x - size.width / 2, y: y - size.height / 2))
    }

    private func dial(_ name: String, x: CGFloat, usage: Double?, power: Double?, color: NSColor) {
        let origin = NSPoint(x: x, y: 36)
        let ticks = NSBezierPath()
        for i in 0...32 {
            let angle = (139 + 262 * CGFloat(i) / 32) * .pi / 180
            func point(_ radius: CGFloat) -> NSPoint {
                NSPoint(x: origin.x + radius * cos(angle), y: origin.y + radius * sin(angle))
            }
            ticks.move(to: point(30))
            ticks.line(to: point(i.isMultiple(of: 4) ? 33 : 31.5))
        }
        NSColor.labelColor.withAlphaComponent(0.19).setStroke()
        ticks.stroke()

        func arc(_ fraction: CGFloat, _ tint: NSColor) {
            let path = NSBezierPath()
            path.appendArc(withCenter: origin, radius: 25, startAngle: 139, endAngle: 139 + fraction * 262)
            path.lineCapStyle = .round
            path.lineWidth = 4.75
            tint.setStroke()
            path.stroke()
        }
        arc(1, .labelColor.withAlphaComponent(0.12))
        let number = percentage(usage)
        let value = NSMutableAttributedString(attributedString: text(number, number.count == 3 ? 14 : 17, .semibold))
        if let usage, number != "—" {
            if usage > 0 { arc(usage / 100, color) }
            value.append(text("%", 10, .medium, .secondaryLabelColor))
        }
        center(value, x, 29)
        let powerText = watts(power, compact: true)
        center(text(powerText, powerText.count >= 6 ? 9.25 : 10.5, .medium,
                    powerText == "—" ? .secondaryLabelColor : color), x, 46)
        center(text(name, name.count > 15 ? 10 : 11, .medium, .secondaryLabelColor), x, 66)
    }

    private func drawPower(components: [(Double?, NSColor)], aneColor: NSColor) {
        let y = bounds.height - 44
        aneColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: 7, y: y - 3, width: 6, height: 6)).fill()
        func item(_ label: String, _ value: Double?) -> NSAttributedString {
            let string = NSMutableAttributedString(attributedString: text(label + " ", 11, .medium, .secondaryLabelColor))
            string.append(text(watts(value), 12))
            return string
        }
        let left = item("ANE", power.ane)
        let right = item("系统总计", systemWatts)
        let start = 18 + left.size().width + 10
        let end = bounds.width - 7 - right.size().width - 10
        center(left, 18 + left.size().width / 2, y)
        center(right, bounds.width - 7 - right.size().width / 2, y)
        guard end > start else { return }

        let frame = NSRect(x: start, y: y - 2.5, width: end - start, height: 5)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: frame, xRadius: 2.5, yRadius: 2.5).addClip()
        NSColor.labelColor.withAlphaComponent(0.13).setFill()
        frame.fill()
        // Independent readings can briefly exceed the total. Don't imply a
        // power share if samples are inconsistent, or invent missing readings.
        guard let systemWatts, systemWatts.isFinite, systemWatts > 0 else { return }
        let sum = components.compactMap { $0.0 }.filter { $0 > 0 }.reduce(0, +)
        guard sum <= systemWatts else { return }
        var x = start
        for (watts, color) in components {
            guard let watts, watts > 0 else { continue }
            let width = frame.width * (watts / systemWatts)
            color.setFill()
            NSRect(x: x, y: frame.minY, width: width - min(0.8, width * 0.2), height: frame.height).fill()
            x += width
        }
    }

    private func rate(_ arrow: String, _ formatted: String?, _ field: KeyPath<NetworkThroughput, UInt64>,
                      x: CGFloat, color: NSColor) {
        let y = bounds.height - 14
        let parts = (formatted ?? "—").split(separator: " ")
        let label = NSMutableAttributedString(attributedString: text(arrow + " ", 15, .bold, color))
        label.append(text(String(parts[0]), 13, .semibold))
        if parts.count == 2 { label.append(text(" " + parts[1], 10, .regular, .secondaryLabelColor)) }
        center(label, x + label.size().width / 2, y)
        let width = min(60, bounds.width / 2 - 16 - label.size().width - 5)
        guard width > 0, let peak = history.map({ $0[keyPath: field] }).max() else { return }
        let end = x + bounds.width / 2 - 18
        let step = width / CGFloat(Self.sampleCount - 1)
        let first = end - step * CGFloat(history.count - 1)
        let line = NSBezierPath()
        for (index, sample) in history.enumerated() {
            let fraction = CGFloat(sample[keyPath: field]) / CGFloat(max(1, peak))
            let point = NSPoint(x: first + step * CGFloat(index), y: y + 10 - 20 * fraction)
            if index == 0 { line.move(to: point) } else { line.line(to: point) }
        }
        let last = line.currentPoint
        if history.count > 1 {
            let area = NSBezierPath()
            area.append(line)
            area.line(to: NSPoint(x: end, y: y + 12))
            area.line(to: NSPoint(x: first, y: y + 12))
            area.close()
            NSGradient(starting: color.withAlphaComponent(0.35), ending: color.withAlphaComponent(0.01))?
                .draw(in: area, angle: 90)
            line.lineJoinStyle = .round
            line.lineWidth = 1.5
            color.setStroke()
            line.stroke()
        }
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: last.x - 1.8, y: last.y - 1.8, width: 3.6, height: 3.6)).fill()
    }
}
