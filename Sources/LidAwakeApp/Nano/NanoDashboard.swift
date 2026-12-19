import AppKit

/// Keep the popover's height stable as devices connect and telemetry changes.
final class NanoDashboard: NSView {
    let meters = NanoMetersView()
    let policy = NSSwitch()
    let session = NSButton()
    let status = NSTextField(labelWithString: "")
    let display = NSButton()
    let more = NSButton()
    private let indicator = NSTextField(labelWithString: "●")
    private var rules: [CGFloat] = []

    override var isFlipped: Bool { true }

    init(battery: BatterySummaryView?, limit: ChargeLimitView?, volume: ADI2VolumeView) {
        super.init(frame: NSRect(x: 0, y: 0, width: 316, height: 1))
        var y: CGFloat = 10
        func place(_ view: NSView, _ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            view.frame = NSRect(x: x, y: top, width: width, height: height)
            addSubview(view)
        }
        func append(_ view: NSView) {
            place(view, 11, y, 294, view.frame.height)
            y += view.frame.height
        }
        func rule() {
            rules.append(y + 8)
            y += 17
        }
        func label(_ symbol: String, _ text: String) {
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon.contentTintColor = .secondaryLabelColor
            place(icon, 17, y + 5, 18, 18)
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 12.5)
            place(label, 41, y + 5, 169, 18)
        }
        func iconButton(_ button: NSButton, _ symbol: String, _ title: String, _ x: CGFloat) {
            button.title = ""
            button.isBordered = false
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.contentTintColor = .secondaryLabelColor
            place(button, x, y, 29, 24)
        }

        if let battery {
            append(battery)
            if let limit { append(limit) }
            rule()
        }
        append(volume)
        rule()
        append(meters)
        rule()
        let policyTitle = battery == nil ? "阻止 Mac 自动休眠" : "插电时合盖保持运行"
        label(battery == nil ? "moon" : "powerplug", policyTitle)
        policy.controlSize = .small
        policy.setAccessibilityLabel(policyTitle)
        policy.sizeToFit()
        place(policy, 299 - policy.frame.width, y + (28 - policy.frame.height) / 2,
              policy.frame.width, policy.frame.height)
        y += 28
        if battery != nil {
            label("timer", "电池下也保持运行")
            session.bezelStyle = .rounded
            session.controlSize = .small
            session.title = "关闭"
            session.font = .systemFont(ofSize: 11.5, weight: .medium)
            session.imagePosition = .imageTrailing
            session.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .medium))
            session.setAccessibilityLabel("电池下也保持运行")
            place(session, 203, y + 1, 100, 26)
            y += 28
        }
        rule()
        indicator.font = .systemFont(ofSize: 9)
        indicator.setAccessibilityElement(false)
        place(indicator, 15, y + 6, 14, 14)
        status.font = .systemFont(ofSize: 11.5)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        place(status, 28, y + 4, 215, 17)
        iconButton(display, "slider.horizontal.3", "菜单栏显示", 245)
        iconButton(more, "ellipsis", "更多设置", 275)
        setFrameSize(NSSize(width: 316, height: y + 34))
    }

    required init?(coder: NSCoder) { nil }

    func showState(_ text: String, color: NSColor) {
        if indicator.textColor != color { indicator.textColor = color }
        if status.stringValue != text { status.stringValue = text }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let top = dark ? NSColor(srgbRed: 0.16, green: 0.21, blue: 0.24, alpha: 0.96)
                       : NSColor(srgbRed: 0.97, green: 0.985, blue: 0.99, alpha: 0.96)
        let bottom = dark ? NSColor(srgbRed: 0.11, green: 0.14, blue: 0.18, alpha: 0.98)
                          : NSColor(srgbRed: 0.91, green: 0.93, blue: 0.95, alpha: 0.98)
        NSGradient(starting: top, ending: bottom)?.draw(in: bounds, angle: 76)
        NSColor.labelColor.withAlphaComponent(0.13).setFill()
        for y in rules { NSRect(x: 17, y: y, width: 282, height: 1).fill() }
    }
}
