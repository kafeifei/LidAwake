import AppKit

/// Drawing and tooltips use the same rectangles. Only an explicit zero fan
/// count removes the fan row. A closed panel has no live thermal sample.
struct NanoMeterLayout {
    private static let inset: CGFloat = 14
    let desktop: Bool
    let cpu: NSRect
    let gpu: NSRect
    let memory: NSRect
    let power: NSRect
    let fans: NSRect
    let network: NSRect
    let size: NSSize

    init(fanless: Bool, desktop: Bool = false) {
        self.desktop = desktop
        if desktop {
            // The power summary, three metric rows and two tiles share
            // the audio card's leading and trailing edges.
            let width = NanoDashboard.desktopWidth - 32
            power = NSRect(x: 0, y: 0, width: width, height: 124)
            cpu = NSRect(x: 0, y: power.maxY + 9, width: width, height: 27)
            gpu = cpu.offsetBy(dx: 0, dy: cpu.height)
            memory = gpu.offsetBy(dx: 0, dy: gpu.height)
            let half = (width - 8) / 2
            let tile = NSRect(x: 0, y: memory.maxY + 8, width: width, height: 69)
            fans = fanless ? .zero : NSRect(x: 0, y: tile.minY, width: half, height: tile.height)
            network = fanless ? tile : fans.offsetBy(dx: half + 8, dy: 0)
            size = NSSize(width: width, height: network.maxY)
            return
        }
        let width = NanoDashboard.contentWidth
        var y: CGFloat = 7
        func row(_ height: CGFloat) -> NSRect {
            defer { y += height }
            return NSRect(x: Self.inset, y: y, width: width - 2 * Self.inset, height: height)
        }
        cpu = row(35)
        gpu = row(35)
        memory = row(35)
        y += 4
        power = row(40)
        fans = row(fanless ? 0 : NanoThermalRow.height)
        network = row(42)
        size = NSSize(width: width, height: y + 6)
    }

    var helpRegions: [NSRect] {
        var regions = [cpu, gpu, memory, power]
        if !fans.isEmpty {
            let halves = fans.divided(atDistance: fans.width / 2, from: .minXEdge)
            regions += [halves.slice, halves.remainder]
        }
        return regions + [network]
    }
}

/// Network history advances with the sampler, never with redraws.
final class NanoMetersView: NSView, NSViewToolTipOwner {
    private(set) var rows: NanoMeterLayout
    var onHeightChange: (() -> Void)?
    private var thermal: NanoThermalRow {
        NanoThermalRow(sample: snapshot.thermal ?? ThermalSnapshot(), frame: rows.fans)
    }
    override var intrinsicContentSize: NSSize { rows.size }
    override var isFlipped: Bool { true }

    private var snapshot = NanoSnapshot()
    private var power = ChipPower()
    private var systemWatts: Double?
    private static let sampleCount = 24
    private var history: [NetworkThroughput] = []

    init(desktop: Bool = false) {
        rows = NanoMeterLayout(fanless: false, desktop: desktop)
        super.init(frame: NSRect(origin: .zero, size: rows.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("系统负载、功率、温度、风扇转速与网速")
        registerToolTips()
    }

    required init?(coder: NSCoder) { nil }

    private func registerToolTips() {
        removeAllToolTips()
        for rect in rows.helpRegions { addToolTip(rect, owner: self, userData: nil) }
    }

    func update(snapshot: NanoSnapshot, power: ChipPower, systemWatts: Double?) {
        self.snapshot = snapshot
        self.power = power
        self.systemWatts = systemWatts
        if let fans = snapshot.thermal?.fans, fans.isEmpty != rows.fans.isEmpty {
            rows = NanoMeterLayout(fanless: fans.isEmpty, desktop: rows.desktop)
            invalidateIntrinsicContentSize()
            setFrameSize(rows.size)
            registerToolTips()
            onHeightChange?()
        }
        if let sample = snapshot.network {
            if history.count == Self.sampleCount { history.removeFirst() }
            history.append(sample)
        } else {
            // Don't connect readings across a change of network interface.
            history.removeAll(keepingCapacity: true)
        }
        needsDisplay = true
    }

    private var usedMemory: String {
        guard let memory = snapshot.memory else { return "—" }
        return String(format: memory.usedGB < 10 ? "%.1f" : "%.0f", memory.usedGB)
    }

    private func wattNumber(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        return String(format: "%.1f", value)
    }

    private func watts(_ value: Double?) -> String {
        let digits = wattNumber(value)
        return digits == "—" ? digits : digits + " W"
    }

    private func percentage(_ value: Double?) -> String {
        guard let value, (0...100).contains(value) else { return "—" }
        return String(Int(value.rounded()))
    }

    private var summary: DesktopSummary {
        DesktopSummary(power: power, watts: systemWatts, thermal: snapshot.thermal)
    }

    private var powerSummary: String {
        let text = "ANE \(watts(power.ane))，系统总计 \(watts(systemWatts))"
        guard rows.desktop else { return text }
        let header = DesktopHardware.current
        let status = summary
        return "\(header.model) \(header.specification)\n\(text)，其余 \(watts(status.remainder))"
            + "\n\(status.condition.label) · 按芯片平均温度、整机功率和风扇转速估算"
    }

    private var readings: [String] {
        func usage(_ value: Double?) -> String {
            let number = percentage(value)
            return number == "—" ? number : number + "%"
        }
        let memory = snapshot.memory.map { String(format: "内存 %@ / %.0f GB", usedMemory, $0.totalGB) } ?? "内存"
        return [
            "CPU \(usage(snapshot.cpu))，\(watts(power.cpu))\n"
                + NanoThermalRow.temperatureDescription("CPU", snapshot.thermal?.cpu),
            "GPU \(usage(snapshot.gpu))，\(watts(power.gpu))\n"
                + NanoThermalRow.temperatureDescription("GPU", snapshot.thermal?.gpu),
            "\(memory)，\(usage(snapshot.memory?.percentage))，\(watts(power.memory))"
                + (snapshot.memory.map { "，内存压力" + $0.pressure.title } ?? ""),
            powerSummary,
            thermal.summary,
            "下载 \(snapshot.network?.formattedIn ?? "—")，上传 \(snapshot.network?.formattedOut ?? "—")",
        ]
    }

    override func accessibilityValue() -> Any? { readings.joined(separator: "。") }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData: UnsafeMutableRawPointer?) -> String {
        let scale = rows.desktop ? "" : "\n温度刻度 0–120 °C"
        if rows.cpu.contains(point) { return readings[0] + scale }
        if rows.gpu.contains(point) { return readings[1] + scale }
        if rows.memory.contains(point) { return readings[2] }
        if rows.power.contains(point) { return readings[3] }
        if rows.fans.contains(point) { return thermal.help(at: point) }
        return readings[5]
    }

    override func draw(_ dirtyRect: NSRect) {
        if rows.desktop {
            DesktopMeters(rows: rows, snapshot: snapshot, power: power, summary: summary,
                          history: history, capacity: Self.sampleCount)
                .draw(memoryGB: usedMemory, hairline: NanoStyle.hairline(in: self))
            return
        }
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 19, yRadius: 19)
        NanoStyle.well.setFill()
        shape.fill()
        NanoStyle.rim.withAlphaComponent(0.33).setStroke()
        shape.lineWidth = NanoStyle.hairline(in: self)
        shape.stroke()
        NanoStyle.separator.setFill()
        for row in [rows.power, rows.fans, rows.network] where !row.isEmpty {
            NSRect(x: row.minX, y: row.minY, width: row.width, height: NanoStyle.hairline(in: self)).fill()
        }

        load("CPU", in: rows.cpu, usage: snapshot.cpu, watts: power.cpu, color: NanoStyle.cpu,
             temperature: snapshot.thermal?.cpu)
        load("GPU", in: rows.gpu, usage: snapshot.gpu, watts: power.gpu, color: NanoStyle.gpu,
             temperature: snapshot.thermal?.gpu)
        let tint = (snapshot.memory?.pressure ?? .unknown).color
        load("内存", in: rows.memory, usage: snapshot.memory?.percentage, watts: power.memory, color: tint)
        drawPower(memory: tint)
        thermal.draw()
        rate("arrow.down", snapshot.network?.formattedIn, \.bytesInPerSec,
             from: rows.network.minX, to: rows.network.midX - 11, color: NanoStyle.download)
        rate("arrow.up", snapshot.network?.formattedOut, \.bytesOutPerSec,
             from: rows.network.midX + 15, to: rows.network.maxX, color: NanoStyle.upload)
    }

    private func label(_ text: NSAttributedString, at x: CGFloat, y: CGFloat, trailing: Bool = false) {
        let size = text.size()
        text.draw(at: NSPoint(x: trailing ? x - size.width : x, y: y - size.height / 2))
    }

    private func wattLabel(_ value: Double?, total: Bool = false) -> NSAttributedString {
        NanoStyle.reading(wattNumber(value), unit: " W", size: total ? 14 : 13,
                          weight: total ? .semibold : .medium)
    }

    private func load(_ name: String, in row: NSRect, usage: Double?, watts: Double?, color: NSColor,
                      temperature: ThermalSnapshot.Temperature? = nil) {
        let y = row.midY
        let end = row.maxX
        label(NanoStyle.text(name, size: 12, weight: .semibold), at: row.minX, y: y)
        let rail = NSRect(x: row.minX + 41, y: y - 3, width: row.width - 216, height: 6)
        NanoStyle.track.setFill()
        NanoGauge.capsule(rail).fill()
        if let usage, usage > 0, usage <= 100 {
            var fill = rail
            fill.size.width *= usage / 100
            color.setFill()
            NanoGauge.capsule(fill).fill()
        }
        label(NanoStyle.reading(percentage(usage), unit: "%"), at: end - 132, y: y, trailing: true)
        label(wattLabel(watts), at: end - 71, y: y, trailing: true)
        if row == rows.memory {
            let text = NanoStyle.reading(usedMemory, unit: " GB")
            let icon = NSRect(x: end - text.size().width - 22, y: y - 8, width: 17, height: 16)
            NanoStyle.drawSymbol("memorychip", in: icon, ink: NanoStyle.secondary)
            label(text, at: end, y: y, trailing: true)
        } else {
            NanoThermalRow.drawTemperature(temperature, color: color, in: row)
        }
    }

    private func drawPower(memory: NSColor) {
        let row = rows.power
        let y = row.midY
        NanoStyle.ane.setFill()
        NSBezierPath(ovalIn: NSRect(x: row.minX, y: y - 3, width: 6, height: 6)).fill()
        let left = NSMutableAttributedString(attributedString:
            NanoStyle.text("ANE ", size: 11.5, color: NanoStyle.secondary))
        left.append(wattLabel(power.ane))
        let right = NSMutableAttributedString(attributedString:
            NanoStyle.text("Σ ", size: 13, weight: .semibold, color: NanoStyle.secondary))
        right.append(wattLabel(systemWatts, total: true))
        label(left, at: row.minX + 11, y: y)
        label(right, at: row.maxX, y: y, trailing: true)

        let start = row.minX + 11 + left.size().width + 10
        let end = row.maxX - right.size().width - 10
        guard end > start else { return }
        let components = [(power.cpu, NanoStyle.cpu), (power.gpu, NanoStyle.gpu),
                          (power.memory, memory), (power.ane, NanoStyle.ane)]
        let frame = NSRect(x: start, y: y - 3, width: end - start, height: 6)
        for (segment, color) in Self.powerSegments(in: frame, components: components, total: systemWatts) {
            color.setFill()
            NanoGauge.capsule(segment).fill()
        }
    }

    static func powerSegments(in frame: NSRect, components: [(Double?, NSColor)],
                              total: Double?, track: NSColor = NanoStyle.track,
                              spacing: CGFloat = 1) -> [(NSRect, NSColor)] {
        guard !frame.isEmpty else { return [] }
        let empty = [(frame, track)]
        // Independent readings can briefly exceed the total. Don't imply a
        // power share if samples are inconsistent, or invent missing readings.
        guard let total, total.isFinite, total > 0 else { return empty }
        var shares = components.compactMap { watts, color -> (Double, NSColor)? in
            guard let watts, watts > 0 else { return nil }
            return (watts, color)
        }
        let sum = shares.reduce(0) { $0 + $1.0 }
        guard sum > 0, sum <= total else { return empty }
        if sum < total { shares.append((total - sum, track)) }

        // Reserve the gaps first. Even the smallest share keeps its full
        // proportion of the colored length and gets two rounded ends.
        let gap = min(spacing, frame.width / CGFloat(2 * shares.count))
        let available = frame.width - gap * CGFloat(shares.count - 1)
        var x = frame.minX
        return shares.map { watts, color in
            let width = available * (watts / total)
            let rect = NSRect(x: x, y: frame.minY, width: width, height: frame.height)
            x += width + gap
            return (rect, color)
        }
    }

    private func rate(_ arrow: String, _ formatted: String?, _ field: KeyPath<NetworkThroughput, UInt64>,
                      from x: CGFloat, to end: CGFloat, color: NSColor) {
        let y = rows.network.midY
        let parts = (formatted ?? "—").split(separator: " ")
        let value = NanoStyle.reading(String(parts[0]), unit: parts.count > 1 ? " " + parts[1] : "")
        NanoStyle.drawSymbol(arrow, in: NSRect(x: x, y: y - 7, width: 13, height: 14), ink: color)
        label(value, at: x + 18, y: y)
        let width = min(70, end - x - 26 - value.size().width)
        guard width > 0, let peak = history.map({ $0[keyPath: field] }).max() else { return }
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
            line.lineCapStyle = .round
            line.lineWidth = 1.5
            color.setStroke()
            line.stroke()
        }
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: last.x - 1.5, y: last.y - 1.5, width: 3, height: 3)).fill()
    }
}
