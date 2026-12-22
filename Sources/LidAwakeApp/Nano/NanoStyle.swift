import AppKit

/// Resolve each color in the view that draws it. A bright menu bar and
/// a dark popover can be visible at the same time on the same display.
enum NanoStyle {
    fileprivate static func rgb(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    fileprivate static func pair(_ day: Int, _ night: NSColor) -> NSColor {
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

    // The popover supplies the blur. Keep a legible tint over bright wallpaper.
    static let surfaceTop = pair(0xF2F5FA, rgb(0x212933))
    static let surfaceBottom = pair(0xE5EFF9, rgb(0x182533))
    static let well = pair(0xFBFCFE, rgb(0x2C3844))
    static let volumeTrack = pair(0xC9D7E4, rgb(0x455361))
    static let rim = pair(0xFFFFFF, rgb(0x8193A4))
    static let charging = pair(0x10B963, rgb(0x4BDFA5))
    static let download = pair(0x00B886, cpu)
    static let upload = pair(0x299CF4, memory)

    static func hairline(in view: NSView) -> CGFloat {
        1 / (view.window?.backingScaleFactor ?? 2)
    }

    static func text(_ title: String, size: CGFloat, weight: NSFont.Weight = .medium,
                     color: NSColor = ink) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ])
    }

    static func reading(_ number: String, unit: String, size: CGFloat = 13,
                        weight: NSFont.Weight = .medium, unitSize: CGFloat = 11) -> NSAttributedString {
        let value = NSMutableAttributedString(attributedString: text(number, size: size, weight: weight))
        if number != "—" && !unit.isEmpty {
            value.append(text(unit, size: unitSize, color: secondary))
        }
        return value
    }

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

    /// Rounding is contained in the measured bounds, even for a tiny share.
    static func capsule(_ rect: NSRect) -> NSBezierPath {
        let radius = min(rect.width, rect.height) / 2
        return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }

    static func bar(value: Int?, color: NSColor, track: NSColor = .labelColor, in rect: NSRect) {
        if (value ?? 0) < 100 {
            track.withAlphaComponent(0.19).setFill()
            capsule(rect).fill()
        }
        guard let value, value > 0 else { return }
        color.setFill()
        let height = max(1, rect.height * CGFloat(min(100, value)) / 100)
        if height >= rect.width {
            var fill = rect
            fill.size.height = height
            capsule(fill).fill()
        } else {
            // A rectangle clipped to the track would leave sharp shoulders.
            // Follow the bottom cap until a whole capsule fits.
            let r = rect.width / 2
            discFill(center: NSPoint(x: rect.midX, y: rect.minY + r), radius: r,
                     height: height, corner: max(0.36 * height, height - r)).fill()
        }
    }

    /// Round both ends of the level line where it meets the disc. The two
    /// corner centers lie on an inset circle, tangent to both surfaces.
    static func discFill(center: NSPoint, radius: CGFloat, height: CGFloat,
                         corner: CGFloat) -> NSBezierPath {
        let y = height - radius - corner
        let inset = radius - corner
        let x = sqrt(max(0, inset * inset - y * y))
        let angle = atan2(y, x) * 180 / CGFloat.pi
        let path = NSBezierPath()
        path.appendArc(withCenter: NSPoint(x: center.x + x, y: center.y + y), radius: corner,
                       startAngle: 90, endAngle: angle, clockwise: true)
        path.appendArc(withCenter: center, radius: radius, startAngle: angle,
                       endAngle: -180 - angle, clockwise: true)
        path.appendArc(withCenter: NSPoint(x: center.x - x, y: center.y + y), radius: corner,
                       startAngle: -180 - angle, endAngle: -270, clockwise: true)
        path.close()
        return path
    }

    /// The given angles include the caps. This keeps two touching arcs from
    /// painting over each other, and a 99% reading distinct from a full ring.
    static func arc(center: NSPoint, radius: CGFloat, width: CGFloat,
                    start: CGFloat, sweep: CGFloat, color: NSColor) {
        guard sweep != 0 else { return }
        let half = width / 2
        let inset = asin(half / radius) * 180 / .pi
        let path: NSBezierPath
        if abs(sweep) >= 360 {
            path = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                               width: radius * 2, height: radius * 2))
        } else if abs(sweep) <= 2 * inset {
            // Shorter than two caps. Fit a single oval between the two
            // radial boundaries without rounding up to a full-width dot.
            let extent = sqrt(radius * radius - half * half) * tan(abs(sweep) * .pi / 360)
            path = NSBezierPath(ovalIn: NSRect(x: radius - half, y: -extent,
                                                width: width, height: 2 * extent))
            var transform = AffineTransform()
            transform.translate(x: center.x, y: center.y)
            transform.rotate(byDegrees: start + sweep / 2)
            path.transform(using: transform)
            color.setFill()
            path.fill()
            return
        } else {
            let trim = sweep < 0 ? -inset : inset
            path = NSBezierPath()
            path.appendArc(withCenter: center, radius: radius, startAngle: start + trim,
                           endAngle: start + sweep - trim, clockwise: sweep < 0)
        }
        path.lineWidth = width
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }

    /// Menu images have a bottom-left origin. Panel views have a top-left origin.
    static func ring(center: NSPoint, radius: CGFloat, width: CGFloat, progress: CGFloat,
                     color: NSColor, track: NSColor, flipped: Bool = false) {
        arc(center: center, radius: radius, width: width, start: 0, sweep: 360, color: track)
        guard progress > 0 else { return }
        let direction: CGFloat = flipped ? -1 : 1
        arc(center: center, radius: radius, width: width, start: 90 * direction,
            sweep: -360 * progress * direction, color: color)
    }
}

/// Desktop-specific surfaces and semantic colors. Menu bar and notebook
/// graphics keep their original contrast and compression ramps.
enum DesktopStyle {
    private static func pair(_ light: Int, _ dark: Int) -> NSColor {
        NanoStyle.pair(light, NanoStyle.rgb(dark))
    }

    static let ink = pair(0x1C1C1E, 0xF4F4F7)
    static let secondary = pair(0x5F6069, 0xB2B2BE)
    static let cpu = pair(0x22A94E, 0x3AD468)
    static let gpu = pair(0x9B51D8, 0xC283F7)
    static let memory = pair(0x1F7FF0, 0x4DA6FF)
    static let ane = pair(0xE8811A, 0xFFA245)
    static let accent = pair(0x0A7AFF, 0x2F95FF)
    static let link = pair(0x0057B9, 0x73BAFF)
    static let green = pair(0x08713A, 0x4FE07E)
    static let amber = pair(0x935200, 0xFFBE55)
    static let red = pair(0xBD2B1C, 0xFF8174)
    static let backdropTop = pair(0xF6F2F3, 0x282232)
    static let backdropEdge = pair(0xEBF2FC, 0x1B2433)
    static let backdropBottom = pair(0xEDF2F9, 0x1C1C21)
    static let overlay = pair(0x000000, 0xFFFFFF)
    static let track = overlay.withAlphaComponent(0.115)
    static let remainder = overlay.withAlphaComponent(0.18)
    static let separator = overlay.withAlphaComponent(0.09)
    static let tile = overlay.withAlphaComponent(0.055)
    static let card = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return .white.withAlphaComponent(dark ? 0.075 : 0.64)
    }

    static func text(_ value: String, size: CGFloat, weight: NSFont.Weight = .regular,
                     color: NSColor = ink) -> NSAttributedString {
        NSAttributedString(string: value, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ])
    }

    static func reading(_ number: String, unit: String, size: CGFloat, unitSize: CGFloat,
                        color: NSColor = ink) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString:
            text(number, size: size, weight: size > 24 ? .semibold : .medium, color: color))
        if number != "—" {
            result.append(text(unit, size: unitSize, weight: .regular, color: secondary))
        }
        return result
    }

    static func backdrop(in rect: NSRect) {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let a: CGFloat = opaque ? 1 : 0.94
        NSGradient(starting: backdropTop.withAlphaComponent(a),
                   ending: backdropEdge.withAlphaComponent(a))?.draw(in: rect, angle: 12)
        NSGradient(starting: backdropBottom.withAlphaComponent(0),
                   ending: backdropBottom.withAlphaComponent(a))?.draw(in: rect, angle: 90)
    }
}
