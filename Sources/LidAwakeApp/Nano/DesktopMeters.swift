import AppKit

/// Rendering only. The menu bar and both popover layouts share one sampler.
struct DesktopMeters {
    private typealias Style = DesktopStyle
    let rows: NanoMeterLayout
    let snapshot: NanoSnapshot
    let power: ChipPower
    let summary: DesktopSummary
    let history: [NetworkThroughput]
    let capacity: Int

    func draw(memoryGB: String, hairline: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current?.cgContext.setShouldSmoothFonts(false)
        header(hairline: hairline)
        let cpu = snapshot.thermal?.cpu?.average
        let gpu = snapshot.thermal?.gpu?.average
        metric("CPU", row: rows.cpu, usage: snapshot.cpu, watts: power.cpu, color: Style.cpu,
               detail: temperature(cpu))
        metric("GPU", row: rows.gpu, usage: snapshot.gpu, watts: power.gpu, color: Style.gpu,
               detail: temperature(gpu))
        metric("内存", row: rows.memory, usage: snapshot.memory?.percentage, watts: power.memory,
               color: memoryTint, detail: Style.reading(memoryGB, unit: " GB", size: 12, unitSize: 10))
        if !rows.fans.isEmpty { drawFans() }
        drawNetwork()
    }

    private var memoryTint: NSColor {
        switch snapshot.memory?.pressure {
        case .warning: return Style.amber
        case .critical: return Style.red
        default: return Style.memory
        }
    }

    @discardableResult
    private func label(_ string: NSAttributedString, _ x: CGFloat, _ y: CGFloat,
                       trailing: Bool = false, maxWidth: CGFloat? = nil) -> CGFloat {
        let size = string.size()
        let scale = min(1, (maxWidth ?? size.width) / max(1, size.width))
        let width = size.width * scale
        let origin = NSPoint(x: trailing ? x - width : x, y: y - size.height / 2)
        if scale < 1, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.translateBy(x: origin.x, y: origin.y)
            context.scaleBy(x: scale, y: 1)
            string.draw(at: .zero)
            context.restoreGState()
        } else {
            string.draw(at: origin)
        }
        return width
    }

    private func caption(_ string: String, _ x: CGFloat, _ y: CGFloat, trailing: Bool = false) {
        label(Style.text(string, size: 11, color: Style.secondary), x, y, trailing: trailing)
    }

    private func number(_ watts: Double?) -> String {
        guard let watts, watts.isFinite, watts >= 0 else { return "—" }
        return String(format: watts >= 100 ? "%.0f" : "%.1f", watts)
    }

    private func wattage(_ watts: Double?) -> String {
        let text = number(watts)
        return text == "—" ? text : text + " W"
    }

    private func temperature(_ degrees: Double?) -> NSAttributedString {
        let tint: NSColor
        switch DesktopSummary.Condition.temperature(degrees) {
        case .high: tint = Style.red
        case .elevated: tint = Style.amber
        case .quiet: tint = Style.ink
        case .incomplete: return Style.text("—", size: 12, color: Style.secondary)
        }
        let value = degrees.map { String(format: "%.0f °C", $0) } ?? "—"
        return Style.text(value, size: 12, weight: .medium, color: tint)
    }

    private func header(hairline: CGFloat) {
        let hardware = DesktopHardware.current
        let end = rows.power.maxX
        let chip = label(Style.text(hardware.specification, size: 11, color: Style.secondary),
                         end, 7, trailing: true, maxWidth: 194)
        label(Style.text(hardware.model, size: 11, color: Style.secondary), 0, 7, maxWidth: end - chip - 12)
        caption("整机功率", 0, 27)
        label(Style.reading(number(summary.total), unit: " W", size: 40, unitSize: 17),
              0, 57, maxWidth: end - 105)
        badge(end: end)

        let bar = NSRect(x: 0, y: 88, width: end, height: 7)
        let parts = [(power.cpu, Style.cpu), (power.gpu, Style.gpu),
                     (power.memory, memoryTint), (power.ane, Style.ane)]
        for (segment, color) in NanoMetersView.powerSegments(in: bar, components: parts,
                                                            total: summary.remainder == nil ? nil : summary.total,
                                                            track: Style.remainder, spacing: 2) {
            color.setFill()
            NanoGauge.capsule(segment).fill()
        }
        func key(_ text: String, x: CGFloat, color: NSColor) {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: 104, width: 6, height: 6)).fill()
            caption(text, x + 11, 107)
        }
        key("ANE " + wattage(power.ane), x: 0, color: Style.ane)
        let other = "其余 " + wattage(summary.remainder)
        key(other, x: end - 11 - Style.text(other, size: 11).size().width, color: Style.remainder)
        Style.separator.setFill()
        NSRect(x: 0, y: rows.power.maxY, width: end, height: hairline).fill()
    }

    private func badge(end: CGFloat) {
        let color: NSColor
        switch summary.condition {
        case .quiet: color = Style.green
        case .elevated: color = Style.amber
        case .high: color = Style.red
        case .incomplete: color = Style.secondary
        }
        let title = Style.text(summary.condition.label, size: 12, weight: .semibold, color: color)
        let width = ceil(title.size().width) + 31
        let rect = NSRect(x: end - width, y: 49, width: width, height: 26)
        let base = summary.condition == .quiet ? Style.cpu : color
        base.withAlphaComponent(0.15).setFill()
        NanoGauge.capsule(rect).fill()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: rect.minX + 8, y: rect.midY - 3.5, width: 7, height: 7)).fill()
        label(title, rect.minX + 21, rect.midY)
    }

    private func metric(_ name: String, row: NSRect, usage: Double?, watts: Double?,
                        color: NSColor, detail: NSAttributedString) {
        let y = row.midY
        label(Style.text(name, size: 12, weight: .semibold), row.minX, y)
        let rail = NSRect(x: row.minX + 42, y: y - 3.5, width: row.width - 208, height: 7)
        Style.track.setFill()
        NanoGauge.capsule(rail).fill()
        var percent = "—"
        if let usage, (0...100).contains(usage) {
            percent = String(Int(usage.rounded()))
            if usage > 0 {
                var fill = rail
                fill.size.width *= usage / 100
                color.setFill()
                NanoGauge.capsule(fill).fill()
            }
        }
        label(Style.reading(percent, unit: "%", size: 15, unitSize: 10), row.maxX - 118, y,
              trailing: true, maxWidth: 40)
        label(Style.text(wattage(watts), size: 12, color: Style.secondary), row.maxX - 58, y,
              trailing: true, maxWidth: 52)
        label(detail, row.maxX, y, trailing: true, maxWidth: 51)
    }

    private func tile(_ rect: NSRect, title: String) -> NSBezierPath {
        let background = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        Style.tile.setFill()
        background.fill()
        caption(title, rect.minX + 10, rect.minY + 14)
        return background
    }

    private func drawFans() {
        let box = rows.fans
        let fans = snapshot.thermal?.fans ?? []
        let multiple = fans.count > 2
        _ = tile(box, title: multiple ? "风扇最高转速" : "风扇")
        caption("RPM", box.maxX - 10, box.minY + 14, trailing: true)
        func speed(_ fan: ThermalSnapshot.Fan?, x: CGFloat, width: CGFloat) {
            let center = NSPoint(x: x + 10, y: box.minY + 40)
            if let fraction = fan?.fraction {
                NanoGauge.ring(center: center, radius: 7.5, width: 3, progress: fraction,
                               color: Style.memory, track: Style.track, flipped: true)
            } else {
                // A missing maximum does not imply a stopped fan.
                NanoStyle.drawSymbol("fanblades", in: NSRect(x: x + 2, y: center.y - 8, width: 16, height: 16),
                                     ink: Style.secondary)
            }
            let rpm = fan?.rpm.map(String.init) ?? "—"
            label(Style.text(rpm, size: rpm.count > 4 ? 12 : 14, weight: .medium),
                  x + 25, center.y, maxWidth: width - 25)
        }
        if fans.count == 2 {
            let width = (box.width - 24) / 2
            speed(fans[0], x: box.minX + 10, width: width)
            speed(fans[1], x: box.midX, width: width + 2)
        } else {
            speed(fans.max { ($0.rpm ?? -1) < ($1.rpm ?? -1) }, x: box.minX + 10, width: box.width - 20)
        }
    }

    private func drawNetwork() {
        let box = rows.network
        let shape = tile(box, title: "网络")
        func rate(_ arrow: String, _ string: String?, y: CGFloat, color: NSColor) -> CGFloat {
            let x = box.minX + 10
            let parts = (string ?? "—").split(separator: " ", maxSplits: 1)
            let value = Style.reading(String(parts[0]), unit: parts.count > 1 ? " " + parts[1] : "",
                                      size: 13, unitSize: 10.5)
            NanoStyle.drawSymbol(arrow, in: NSRect(x: x, y: y - 7, width: 11, height: 14), ink: color)
            return x + 13 + label(value, x + 13, y, maxWidth: 78)
        }
        let download = rate("arrow.down", snapshot.network?.formattedIn, y: box.minY + 33, color: Style.memory)
        let upload = rate("arrow.up", snapshot.network?.formattedOut, y: box.minY + 51, color: Style.ane)
        // The graph stays still when ordinary readings change digit count.
        let start = max(box.minX + 80, max(download, upload) + 7)
        guard start < box.maxX, !history.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        shape.addClip()
        let plot = NSRect(x: start, y: box.maxY - 28, width: box.maxX - start, height: 26)
        traces(in: plot)
    }

    /// Both traces share an instantaneous scale so direction and size are comparable.
    private func traces(in plot: NSRect) {
        let peak = history.reduce(UInt64(1)) { max($0, $1.bytesInPerSec, $1.bytesOutPerSec) }
        let step = plot.width / CGFloat(max(1, capacity - 1))
        let first = plot.maxX - step * CGFloat(history.count - 1)
        func line(_ field: KeyPath<NetworkThroughput, UInt64>, color: NSColor) {
            let path = NSBezierPath()
            for (index, sample) in history.enumerated() {
                let y = plot.maxY - plot.height * CGFloat(sample[keyPath: field]) / CGFloat(peak)
                let point = NSPoint(x: first + step * CGFloat(index), y: y)
                if index == 0 { path.move(to: point) } else { path.line(to: point) }
            }
            if history.count == 1 {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: first - 3, y: path.currentPoint.y - 1.5, width: 3, height: 3)).fill()
                return
            }
            if field == \.bytesInPerSec {
                let area = NSBezierPath()
                area.append(path)
                area.line(to: NSPoint(x: plot.maxX, y: plot.maxY + 3))
                area.line(to: NSPoint(x: first, y: plot.maxY + 3))
                area.close()
                color.withAlphaComponent(0.16).setFill()
                area.fill()
            }
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            path.lineWidth = 1.2
            color.setStroke()
            path.stroke()
        }
        line(\.bytesInPerSec, color: Style.memory)
        line(\.bytesOutPerSec, color: Style.ane)
    }
}
