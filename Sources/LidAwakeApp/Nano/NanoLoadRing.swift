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
        if showsProcessors {
            func stroke(_ sweep: CGFloat, _ color: NSColor) {
                NanoGauge.arc(center: center, radius: 7.8, width: 2.4,
                              start: 270, sweep: sweep, color: color)
            }
            if !isFull { stroke(360, NSColor.labelColor.withAlphaComponent(0.17)) }
            stroke(-360 * cpuFraction, cpuColor)
            stroke(360 * gpuFraction, gpuColor)
        }

        guard let memory else { return }
        let radius: CGFloat = showsProcessors ? 4.65 : 8
        let disc = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                               width: 2 * radius, height: 2 * radius))
        // A faint tint keeps the pressure state legible even at low usage.
        memory.color.withAlphaComponent(0.21).setFill()
        disc.fill()
        guard let level = memory.value, level > 0 else { return }
        memory.color.setFill()
        if level >= 100 {
            disc.fill()
        } else {
            let height = 2 * radius * CGFloat(level) / 100
            NanoGauge.discFill(center: center, radius: radius, height: height,
                               corner: 0.23 * min(radius, height)).fill()
        }
    }
}
