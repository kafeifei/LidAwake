import AppKit

/// Resolve each color in the view that draws it. A bright menu bar and
/// a dark popover can be visible at the same time on the same display.
enum NanoStyle {
    private static func rgb(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    private static func pair(_ day: Int, _ night: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : rgb(day)
        }
    }

    // The same reading keeps its hue and density across a bright menu bar
    // and a dark panel, including both endpoints of each compression ramp.
    static let cpu = rgb(0x52E3B1)
    static let memory = rgb(0x83CAFF)
    static let gpu = rgb(0xC1A0FD)
    static let denseCPU = rgb(0x13A473)
    static let denseGPU = rgb(0x9768E9)
    static let ane = rgb(0xFFC082)
    static let battery = rgb(0xFFCE79)
    static let low = rgb(0xFF867D)

    static let ink = pair(0x202732, rgb(0xF3F6F9))
    static let secondary = pair(0x596473, rgb(0xB6C0CB))
    static let track = pair(0xE4E9EF, rgb(0x414D58))
    static let separator = pair(0xDCE2E8, rgb(0x47515A))
    static let activeText = pair(0x007C65, cpu)
    static let errorText = pair(0xBF3433, low)

    static func drawSymbol(_ symbol: String, in rect: NSRect, ink: NSColor) {
        let config = NSImage.SymbolConfiguration(pointSize: rect.height, weight: .semibold)
            .applying(.init(paletteColors: [ink]))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let factor = min(rect.width / image.size.width, rect.height / image.size.height)
        let size = NSSize(width: image.size.width * factor, height: image.size.height * factor)
        image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                              width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

extension MemoryPressure {
    var color: NSColor {
        switch self {
        case .normal: return NanoStyle.memory
        case .warning: return NanoStyle.battery
        case .critical: return NanoStyle.low
        case .unknown: return NanoStyle.secondary
        }
    }

    var title: String {
        switch self {
        case .normal: return "正常"
        case .warning: return "警告"
        case .critical: return "严重"
        case .unknown: return "未知"
        }
    }
}

/// The battery and the load indicators share a center line and footprint.
struct NanoGauge {
    let rings: Bool
    var gap: CGFloat { rings ? 8 : 5 }
    var pitch: CGFloat { markWidth + gap }
    var markWidth: CGFloat { rings ? 18 : 8 }
    var menuSymbol: String { rings ? "circle.circle" : "chart.bar.fill" }

    static func bar(value: Int?, color: NSColor, track: NSColor = .labelColor, in rect: NSRect) {
        let bar = NSBezierPath(roundedRect: rect, xRadius: 2.25, yRadius: 2.25)
        track.withAlphaComponent(0.19).setFill()
        bar.fill()
        guard let value, value > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        bar.addClip()
        color.setFill()
        let height = max(1, rect.height * CGFloat(value) / 100)
        NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Menu images have a bottom-left origin. Panel views have a top-left origin.
    static func ring(center: NSPoint, radius: CGFloat, width: CGFloat, progress: CGFloat,
                     color: NSColor, track: NSColor, flipped: Bool = false) {
        let circle = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                               width: radius * 2, height: radius * 2))
        circle.lineWidth = width
        track.setStroke()
        circle.stroke()
        guard progress > 0 else { return }
        color.setStroke()
        if progress >= 1 {
            circle.stroke()
            return
        }
        let arc = NSBezierPath()
        let direction: CGFloat = flipped ? -1 : 1
        arc.appendArc(withCenter: center, radius: radius, startAngle: 90 * direction,
                      endAngle: (90 - 360 * progress) * direction, clockwise: !flipped)
        arc.lineWidth = width
        arc.lineCapStyle = .round
        arc.stroke()
    }
}
