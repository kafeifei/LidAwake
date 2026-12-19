import AppKit

/// One lightweight native menu row. Network history advances with the sampler,
/// never with redraws or a separate animation clock.
final class NanoMetersView: NSView, NSViewToolTipOwner {
    private static let size = NSSize(width: NanoDashboard.contentWidth, height: 154)
    private static let dialHeight: CGFloat = 87
    private static let networkHeight: CGFloat = 32
    override var intrinsicContentSize: NSSize { Self.size }
    override var isFlipped: Bool { true }

    private var snapshot = NanoSnapshot()
    private var power = ChipPower()
    private var systemWatts: Double?
    // MacBooks already show the same whole-system measurement above.
    var showsTotal = true { didSet { needsDisplay = true } }
    private static let sampleCount = 24
    private var history: [NetworkThroughput] = []

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("系统负载、功率与网速")
        let width = bounds.width / 3
        for index in 0..<3 {
            addToolTip(NSRect(x: CGFloat(index) * width, y: 0, width: width, height: Self.dialHeight),
                       owner: self, userData: nil)
        }
        let networkY = bounds.height - Self.networkHeight
        addToolTip(NSRect(x: 0, y: Self.dialHeight, width: bounds.width, height: networkY - Self.dialHeight),
                   owner: self, userData: nil)
        addToolTip(NSRect(x: 0, y: networkY, width: bounds.width, height: Self.networkHeight),
                   owner: self, userData: nil)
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

    private var readings: [String] {
        func usage(_ value: Double?) -> String {
            let number = percentage(value)
            return number == "—" ? number : number + "%"
        }
        return [
            "CPU \(usage(snapshot.cpu))，\(watts(power.cpu))",
            "\(memoryLabel)，\(usage(snapshot.memory?.percentage))，\(watts(power.memory))"
                + (snapshot.memory.map { "，内存压力" + $0.pressure.title } ?? ""),
            "GPU \(usage(snapshot.gpu))，\(watts(power.gpu))",
            "ANE \(watts(power.ane))，系统总计 \(watts(systemWatts))",
            "下载 \(snapshot.network?.formattedIn ?? "—")，上传 \(snapshot.network?.formattedOut ?? "—")",
        ]
    }

    override func accessibilityValue() -> Any? { readings.joined(separator: "。") }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData: UnsafeMutableRawPointer?) -> String {
        if point.y < Self.dialHeight { return readings[min(2, max(0, Int(point.x / (bounds.width / 3))))] }
        if point.y < bounds.height - Self.networkHeight { return readings[3] }
        return readings[4]
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let cpu = NanoStyle.cpu, memory = NanoStyle.memory
        let gpu = NanoStyle.gpu, ane = NanoStyle.ane
        dial("CPU", x: bounds.width / 6, usage: snapshot.cpu, power: power.cpu, color: cpu)
        dial("RAM", x: bounds.midX, usage: snapshot.memory?.percentage, power: power.memory,
             color: (snapshot.memory?.pressure ?? .unknown).color)
        dial("GPU", x: bounds.width * 5 / 6, usage: snapshot.gpu, power: power.gpu, color: gpu)
        drawPower(components: [(power.cpu, cpu), (power.memory, memory), (power.gpu, gpu), (power.ane, ane)],
                  aneColor: ane)
        rate("↓", snapshot.network?.formattedIn, \.bytesInPerSec, x: 7, color: cpu)
        rate("↑", snapshot.network?.formattedOut, \.bytesOutPerSec, x: bounds.midX + 9, color: memory)
    }

    private func text(_ title: String, _ size: CGFloat, _ weight: NSFont.Weight = .medium,
                      _ color: NSColor = NanoStyle.ink) -> NSAttributedString {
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
        func arc(_ fraction: CGFloat, _ tint: NSColor) {
            let path = NSBezierPath()
            path.appendArc(withCenter: origin, radius: 26, startAngle: 138, endAngle: 138 + fraction * 264)
            path.lineCapStyle = .round
            path.lineWidth = 3.5
            tint.setStroke()
            path.stroke()
        }
        arc(1, NanoStyle.track)
        let number = percentage(usage)
        let value = NSMutableAttributedString(attributedString: text(number, number.count == 3 ? 14 : 17, .semibold))
        if let usage, number != "—" {
            if usage > 0 { arc(usage / 100, color) }
            value.append(text("%", 10, .medium, NanoStyle.secondary))
        }
        center(value, x, origin.y)
        let caption = NSMutableAttributedString(attributedString: text(name, 10.5, .medium, NanoStyle.secondary))
        let powerText = watts(power, compact: true)
        if powerText != "—" { caption.append(text("  " + powerText, 11, .medium)) }
        center(caption, x, 70)
    }

    private func drawPower(components: [(Double?, NSColor)], aneColor: NSColor) {
        let y = bounds.height - 51
        aneColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: 7, y: y - 3, width: 6, height: 6)).fill()
        func item(_ label: String, _ value: Double?) -> NSAttributedString {
            let string = NSMutableAttributedString(attributedString: text(label + " ", 11, .medium, NanoStyle.secondary))
            string.append(text(watts(value), 12))
            return string
        }
        let left = item("ANE", power.ane)
        let start = 18 + left.size().width + 10
        var end = bounds.width - 7
        center(left, 18 + left.size().width / 2, y)
        if showsTotal {
            let right = item("Σ", systemWatts)
            center(right, end - right.size().width / 2, y)
            end -= right.size().width + 10
        }
        guard end > start else { return }

        let frame = NSRect(x: start, y: y - 2, width: end - start, height: 4)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: frame, xRadius: 2.5, yRadius: 2.5).addClip()
        NanoStyle.track.setFill()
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
        let y = bounds.height - Self.networkHeight / 2
        let parts = (formatted ?? "—").split(separator: " ")
        let label = NSMutableAttributedString(attributedString: text(arrow + " ", 14, .medium, color))
        label.append(text(String(parts[0]), 12.5, .medium))
        if parts.count == 2 { label.append(text(" " + parts[1], 10, .regular, NanoStyle.secondary)) }
        center(label, x + label.size().width / 2, y)
        let width = min(58, bounds.width / 2 - 18 - label.size().width - 7)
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
            NSGradient(starting: color.withAlphaComponent(0.14), ending: color.withAlphaComponent(0.01))?
                .draw(in: area, angle: 90)
            line.lineJoinStyle = .round
            line.lineWidth = 1.25
            color.setStroke()
            line.stroke()
        }
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: last.x - 1.5, y: last.y - 1.5, width: 3, height: 3)).fill()
    }
}
