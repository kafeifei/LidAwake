import AppKit
import LidAwakeCore

/// Local adjustment gestures. The device reports levels in tenths of a dB.
enum DesktopVolumeAdjustment {
    case by(Int), minimum, ceiling

    func target(from value: Int, ceiling: Int) -> Int? {
        let target: Int
        switch self {
        case .by(let tenths):
            if tenths > 0, value >= ceiling { return nil }
            target = min(ceiling, max(ADI2Volume.minimumTenths, value + tenths))
        case .minimum: target = ADI2Volume.minimumTenths
        case .ceiling: target = ceiling
        }
        return target == value ? nil : target
    }
}

/// Ignore momentum. A trackpad needs deliberate movement to step the DAC,
/// while a detented wheel produces one half-decibel step per event.
struct DesktopVolumeScroll {
    private var delta: CGFloat = 0

    mutating func step(x: CGFloat, y: CGFloat, precise: Bool, phase: NSEvent.Phase,
                       momentum: NSEvent.Phase) -> Int? {
        if !momentum.isEmpty || phase.contains(.cancelled) || phase.contains(.ended) {
            delta = 0
            return nil
        }
        let change = abs(x) > abs(y) ? -x : y
        guard change.isFinite, change != 0 else { return nil }
        if phase.contains(.began) || change.sign != delta.sign { delta = 0 }
        delta += change
        guard !precise || abs(delta) >= 12 else { return nil }
        delta = 0
        return change > 0 ? 5 : -5
    }
}

/// The accessible NSSlider spans the actual curve, including both endpoints.
/// The hatched tail is decoration outside its usable range. It cannot turn
/// an accidental click on the right of the card into a jump to the ceiling.
struct DesktopVolumeTrack {
    let rail: NSRect
    let enabledSpan: NSRect
    let blocked: NSRect
    let reversed: Bool

    init(width: CGFloat, ceiling: Int?, reversed: Bool) {
        self.reversed = reversed
        rail = NSRect(x: 44, y: 66, width: max(0, width - 88), height: 6)
        // The track is in curve positions, not a linear decibel scale.
        // Keep the same drag distance when editing a custom ceiling.
        let limited = ceiling.map { $0 < ADI2Volume.maximumTenths } ?? false
        let parts = rail.divided(atDistance: limited ? rail.width * 11 / 16 : rail.width,
                                 from: reversed ? .maxXEdge : .minXEdge)
        enabledSpan = parts.slice
        blocked = parts.remainder
    }

    var gate: CGFloat { reversed ? enabledSpan.minX : enabledSpan.maxX }

    func sliderFrame(knobWidth: CGFloat) -> NSRect {
        enabledSpan.insetBy(dx: -knobWidth / 2, dy: -11)
    }

    func draw(in bounds: NSRect) {
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        DesktopStyle.card.setFill()
        card.fill()
        DesktopStyle.overlay.withAlphaComponent(0.07).setStroke()
        card.lineWidth = 1
        card.stroke()

        let bar = NanoGauge.capsule(rail)
        DesktopStyle.track.setFill()
        bar.fill()
        guard !blocked.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        bar.addClip()
        NSBezierPath(rect: blocked).addClip()
        let stripes = NSBezierPath()
        for x in stride(from: blocked.minX - 5, to: blocked.maxX, by: 5) {
            stripes.move(to: NSPoint(x: x, y: rail.maxY))
            stripes.line(to: NSPoint(x: x + 4, y: rail.minY))
        }
        DesktopStyle.secondary.withAlphaComponent(0.55).setStroke()
        stripes.lineWidth = 1.55
        stripes.stroke()
        NSGraphicsContext.restoreGraphicsState()
        DesktopStyle.secondary.setFill()
        NanoGauge.capsule(NSRect(x: gate - 1, y: rail.midY - 8, width: 2, height: 16)).fill()
    }
}

final class DesktopLimitButton: NSButton {
    private var value = ""
    private var reached = false

    func show(ceiling: Int, atLimit: Bool) {
        let next = String(format: ceiling % 10 == 0 ? "%.0f dB" : "%.1f dB", Double(ceiling) / 10)
            .replacingOccurrences(of: "-", with: "−")
        guard next != value || atLimit != reached else { return }
        value = next
        reached = atLimit
        title = "音量曲线"
        isBordered = false
        toolTip = "调整 ADI-2 音量曲线和上限"
        let caption = atLimit ? "已达上限" : "音量上限"
        setAccessibilityLabel("音量曲线，\(caption) \(next)")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = reached || isHighlighted
        if active {
            DesktopStyle.accent.withAlphaComponent(isHighlighted ? 0.20 : 0.10).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 2), xRadius: 7, yRadius: 7).fill()
        }
        let label = DesktopStyle.text("上限", size: 10.5, color: active ? DesktopStyle.link : DesktopStyle.secondary)
        let number = DesktopStyle.text(value, size: 12, weight: .medium,
                                       color: active ? DesktopStyle.link : DesktopStyle.ink)
        for (text, center) in [(label, bounds.midY - 7.5), (number, bounds.midY + 7.5)] {
            let size = text.size()
            text.draw(at: NSPoint(x: bounds.maxX - 7 - size.width, y: center - size.height / 2))
        }
    }
}

/// A separate backing view leaves the notebook's existing slider and shadow
/// compositing unchanged. Hit testing always belongs to the controls above.
final class DesktopVolumeBackdrop: NSView {
    var track: DesktopVolumeTrack?
    var muted = false
    private let controls: [NSButton]

    init(mute: NSButton, minus: NSButton, plus: NSButton) {
        controls = [mute, minus, plus]
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        track?.draw(in: bounds)
        for (index, button) in controls.enumerated() {
            let silenced = index == 0 && muted
            let tint = silenced ? DesktopStyle.red : DesktopStyle.overlay
            tint.withAlphaComponent(!button.isEnabled ? 0.045 : silenced ? 0.15 : 0.095).setFill()
            NSBezierPath(ovalIn: button.frame).fill()
        }
    }
}
