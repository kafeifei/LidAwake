import AppKit

/// One turn holds 100 points. When both loads need more space they keep
/// their ratio, with the same density multiplier on both arcs.
struct NanoLoadRing {
    let cpuFraction: CGFloat
    let gpuFraction: CGFloat
    let density: CGFloat
    let isFull: Bool

    init(cpu: Int?, gpu: Int?) {
        let left = min(100, max(0, cpu ?? 0))
        let right = min(100, max(0, gpu ?? 0))
        let scale = CGFloat(max(100, left + right))
        cpuFraction = CGFloat(left) / scale
        gpuFraction = CGFloat(right) / scale
        density = scale / 100
        isFull = left + right >= 100
    }

    private func shade(_ base: NSColor, _ deep: NSColor) -> NSColor {
        guard density > 1 else { return base }
        // At 2x, each arc has lost half its nominal length.
        let amount = 2 * (1 - 1 / density)
        return base.blended(withFraction: amount, of: deep) ?? base
    }

    var cpuColor: NSColor { shade(NanoStyle.cpu, NanoStyle.denseCPU) }
    var gpuColor: NSColor { shade(NanoStyle.gpu, NanoStyle.denseGPU) }

    /// The status image is unflipped. Both arcs start at six o'clock.
    func draw(at center: NSPoint, showsProcessors: Bool, memory: NanoBar.Gauge?) {
        let track = NSColor.labelColor.withAlphaComponent(0.17)
        let radius: CGFloat = 7.8
        let thickness: CGFloat = 2.4
        func circle(_ r: CGFloat) -> NSBezierPath {
            NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        }
        func arc(_ fraction: CGFloat, clockwise: Bool, color: NSColor) {
            guard fraction > 0 else { return }
            let path = NSBezierPath()
            path.appendArc(withCenter: center, radius: radius, startAngle: 270,
                           endAngle: 270 + (clockwise ? -360 : 360) * fraction, clockwise: clockwise)
            path.lineWidth = thickness
            path.lineCapStyle = .butt
            color.setStroke()
            path.stroke()
        }

        if showsProcessors {
            // Draw one continuous stroke under the join when full. Two
            // independently antialiased ends can otherwise leave a light gap.
            let background = circle(radius)
            background.lineWidth = thickness
            (isFull ? (gpuFraction == 0 ? cpuColor : gpuColor) : track).setStroke()
            background.stroke()
            if !isFull { arc(gpuFraction, clockwise: false, color: gpuColor) }
            if cpuFraction < 1 { arc(cpuFraction, clockwise: true, color: cpuColor) }
        }

        guard let memory else { return }
        let disc = circle(showsProcessors ? 4.65 : 8)
        // A faint tint keeps the pressure state legible even at low usage.
        memory.color.withAlphaComponent(0.21).setFill()
        disc.fill()
        guard let level = memory.value, level > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        disc.addClip()
        var fill = disc.bounds
        fill.size.height *= CGFloat(level) / 100
        memory.color.setFill()
        fill.fill()
    }
}
