import AppKit

/// Keep routine status changes within a single toolbar. Only errors need a message row.
final class NanoDashboard: NSView {
    static let contentWidth: CGFloat = 312
    private static let inset: CGFloat = 16
    let meters = NanoMetersView()
    let policy = NSSwitch()
    let session = NSButton()
    private let status = NSTextField(labelWithString: "")
    private let stateIcon = NSImageView()
    private let policyTitle = NSTextField(labelWithString: "")
    private var normalHeight: CGFloat = 0
    var statusDetail: String?
    private(set) var sessionActive = false
    let display = NSButton()
    let more = NSButton()
    private var rules: [CGFloat] = []

    override var isFlipped: Bool { true }

    init(battery: BatterySummaryView?, limit: ChargeLimitView?, volume: ADI2VolumeView) {
        let inset = Self.inset
        let right = inset + Self.contentWidth
        super.init(frame: NSRect(x: 0, y: 0, width: right + inset, height: 1))
        var y: CGFloat = 14
        func place(_ view: NSView, _ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            view.frame = NSRect(x: x, y: top, width: width, height: height)
            addSubview(view)
        }
        func append(_ view: NSView) {
            place(view, inset, y, Self.contentWidth, view.frame.height)
            y += view.frame.height
        }
        func rule() {
            rules.append(y + 10)
            y += 21
        }
        func iconButton(_ button: NSButton, _ symbol: String, _ title: String, _ x: CGFloat) {
            button.title = ""
            button.isBordered = false
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.contentTintColor = NanoStyle.secondary
            place(button, x, y, 29, 28)
        }

        if let battery {
            let header = y
            append(battery)
            // Keep the interactive limit picker outside the summary's
            // single accessibility element so VoiceOver can still operate it.
            if let limit { place(limit, right - limit.frame.width, header + 2, limit.frame.width, 28) }
            rule()
        }
        append(volume)
        rule()
        meters.showsTotal = battery == nil
        append(meters)
        rule()
        let policyAction = battery == nil ? "阻止 Mac 自动休眠" : "插电时合盖保持运行"
        let symbol = battery == nil ? "moon.fill" : "powerplug.fill"
        stateIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        stateIcon.imageScaling = .scaleProportionallyUpOrDown
        stateIcon.setAccessibilityElement(false)
        place(stateIcon, inset + 6, y + 5, 18, 18)
        policyTitle.font = .systemFont(ofSize: 12, weight: .medium)
        policyTitle.textColor = NanoStyle.ink
        policyTitle.stringValue = battery == nil ? "防休眠" : "合盖运行"
        policyTitle.setAccessibilityElement(false)
        place(policyTitle, inset + 30, y + 5, 57, 18)
        policy.controlSize = .small
        policy.setAccessibilityLabel(policyAction)
        policy.toolTip = policyAction
        policy.sizeToFit()
        place(policy, inset + 91, y + (28 - policy.frame.height) / 2, policy.frame.width, policy.frame.height)
        if battery != nil {
            session.bezelStyle = .rounded
            session.controlSize = .small
            session.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            session.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            session.setAccessibilityLabel("电池供电时保持运行的时长")
            place(session, right - 151, y, 72, 28)
        }
        iconButton(display, "slider.horizontal.3", "菜单栏显示", right - 70)
        iconButton(more, "ellipsis", "更多设置", right - 32)
        if battery != nil { updateSession(minutes: nil) }
        normalHeight = y + 40
        status.font = .systemFont(ofSize: 11.5, weight: .medium)
        status.textColor = NanoStyle.errorText
        status.lineBreakMode = .byTruncatingTail
        status.isHidden = true
        place(status, inset + 6, normalHeight - 24, Self.contentWidth - 12, 17)
        setFrameSize(NSSize(width: bounds.width, height: normalHeight))
    }

    required init?(coder: NSCoder) { nil }

    func updateSession(minutes: Int?) {
        sessionActive = minutes != nil
        let title = minutes.map { $0 < 1 ? "<1m" : "\($0)m" } ?? ""
        if session.title == title, session.toolTip != nil { return }
        session.imagePosition = sessionActive ? .imageLeading : .imageOnly
        session.isBordered = sessionActive
        session.frame.size.width = sessionActive ? 72 : 29
        session.frame.origin.x = display.frame.minX - (sessionActive ? 81 : 38)
        session.title = title
        session.contentTintColor = sessionActive ? NanoStyle.activeText : NanoStyle.secondary
        let remaining = minutes.map { $0 < 1 ? "剩余不足 1 分钟" : "剩余 \($0) 分钟" } ?? "关闭"
        session.toolTip = "电池供电时保持运行 · " + remaining
        session.setAccessibilityValue(remaining)
    }

    func showState(_ text: String, color: NSColor, displayError: Bool = false) {
        let detail = statusDetail.map { text + "\n" + $0 } ?? text
        if stateIcon.contentTintColor != color { stateIcon.contentTintColor = color }
        if stateIcon.toolTip != detail {
            stateIcon.toolTip = detail
            policyTitle.toolTip = detail
            policy.setAccessibilityHelp(detail)
        }
        guard displayError || !status.isHidden else { return }
        status.stringValue = displayError ? text : ""
        if status.toolTip != detail { status.toolTip = detail }
        status.isHidden = !displayError
        let height = normalHeight + (displayError ? 22 : 0)
        status.frame.origin.y = height - 24
        if frame.height != height { setFrameSize(NSSize(width: frame.width, height: height)) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let surface = dark ? NSColor(srgbRed: 0.15, green: 0.18, blue: 0.21, alpha: 0.98)
                           : NSColor(srgbRed: 0.987, green: 0.991, blue: 0.997, alpha: 1)
        surface.setFill()
        bounds.fill()
        let line = 1 / (window?.backingScaleFactor ?? 2)
        NanoStyle.separator.setFill()
        for y in rules { NSRect(x: Self.inset, y: y, width: Self.contentWidth, height: line).fill() }
    }
}
