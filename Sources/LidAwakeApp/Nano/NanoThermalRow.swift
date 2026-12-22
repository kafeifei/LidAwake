import AppKit

/// Temperatures share a fixed scale beside the load of the corresponding
/// chip. Fan rings instead use the maximum reported by each fan.
struct NanoThermalRow {
    static let height: CGFloat = 56
    static let temperatureScale = 120.0
    let sample: ThermalSnapshot
    let frame: NSRect

    static func temperatureDescription(_ name: String, _ value: ThermalSnapshot.Temperature?) -> String {
        guard let value else { return name + " 温度 —" }
        return String(format: "%@ 平均 %.1f °C，最高 %.1f °C（%d 个测点）",
                      name, value.average, value.peak, value.count)
    }

    private var fanDescriptions: [String] {
        guard let fans = sample.fans else { return ["风扇转速不可用"] }
        if fans.isEmpty { return ["无风扇"] }
        return fans.enumerated().map { index, fan in
            let speed = fan.rpm.map { $0 == 0 ? "0 RPM（停转）" : "\($0) RPM" } ?? "—"
            let limit = fan.maximum.map { "，最高 \($0) RPM" } ?? ""
            return "风扇 \(index + 1) " + speed + limit
        }
    }

    var summary: String { fanDescriptions.joined(separator: "。") }

    func help(at point: NSPoint) -> String {
        let fans = fanDescriptions
        if fans.count == 2 { return fans[point.x < frame.midX ? 0 : 1] }
        return fans.joined(separator: "\n")
    }

    /// A 12 × 21 pt thermometer. The outline is still visible when a sensor is missing.
    static func drawTemperature(_ value: ThermalSnapshot.Temperature?, color: NSColor, in rect: NSRect) {
        let digits = value.map { String(format: "%.0f", $0.average) } ?? "—"
        let text = NanoStyle.reading(digits, unit: "°C")
        let size = text.size()
        text.draw(at: NSPoint(x: rect.maxX - size.width, y: rect.midY - size.height / 2))
        let x = rect.maxX - max(34, size.width) - 11
        let bulbY = rect.midY + 5.2
        let tube = NSBezierPath()
        tube.appendArc(withCenter: NSPoint(x: x, y: rect.midY - 6.7), radius: 2.6,
                       startAngle: 180, endAngle: 360)
        tube.appendArc(withCenter: NSPoint(x: x, y: bulbY), radius: 4.15,
                       startAngle: -51.2, endAngle: 231.2)
        tube.close()
        tube.lineWidth = 1.2
        tube.lineJoinStyle = .round
        NanoStyle.secondary.withAlphaComponent(0.78).setStroke()
        tube.stroke()
        guard let value else { return }
        let fraction = min(1, max(0, value.average / temperatureScale))
        let column = NSBezierPath()
        column.move(to: NSPoint(x: x, y: bulbY))
        column.line(to: NSPoint(x: x, y: rect.midY + 4 - 10.9 * fraction))
        column.lineWidth = 2.45
        column.lineCapStyle = .round
        color.setStroke()
        column.stroke()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: x - 2.7, y: bulbY - 2.7, width: 5.4, height: 5.4)).fill()
    }

    func draw() {
        guard !frame.isEmpty else { return }
        guard let fans = sample.fans else {
            fan(nil, title: "风扇转速", x: frame.minX)
            return
        }
        switch fans.count {
        case 0: break
        case 1: fan(fans[0], title: "风扇转速", x: frame.minX)
        case 2:
            fan(fans[0], title: "风扇 1", x: frame.minX)
            fan(fans[1], title: "风扇 2", x: frame.midX + 15)
        default:
            let fastest = fans.max { ($0.rpm ?? -1) < ($1.rpm ?? -1) }
            fan(fastest, title: "风扇最高转速", x: frame.minX)
        }
    }

    private func fan(_ value: ThermalSnapshot.Fan?, title: String, x: CGFloat) {
        let center = NSPoint(x: x + 15.5, y: frame.midY)
        if let fraction = value?.fraction {
            NanoGauge.ring(center: center, radius: 14, width: 3, progress: fraction,
                           color: NanoStyle.memory, track: NanoStyle.track, flipped: true)
        }
        NanoStyle.drawSymbol("fanblades.fill", in: NSRect(x: center.x - 9, y: center.y - 9, width: 18, height: 18),
                             ink: NanoStyle.secondary)
        let caption = NanoStyle.text(title, size: 11, color: NanoStyle.secondary)
        caption.draw(at: NSPoint(x: x + 41, y: frame.midY - 9 - caption.size().height / 2))
        let digits = value?.rpm?.formatted(.number.locale(Locale(identifier: "en_US"))) ?? "—"
        let reading = NanoStyle.reading(digits, unit: " RPM", size: 14, unitSize: 10.5)
        reading.draw(at: NSPoint(x: x + 41, y: frame.midY + 9 - reading.size().height / 2))
    }
}
