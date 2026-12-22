import AppKit
import LidAwakeCore

private final class UpdateBadgeDot: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

/// The desktop starts with total power. A notebook keeps its battery summary.
/// A transient error grows the panel below the toolbar without moving controls.
final class NanoDashboard: NSView {
    static let contentWidth: CGFloat = 344
    private static let inset: CGFloat = 11
    static let desktopWidth: CGFloat = 348
    let meters: NanoMetersView
    private var desktop: Bool { meters.rows.desktop }
    private var panelWidth: CGFloat { desktop ? Self.desktopWidth : Self.contentWidth + 2 * Self.inset }
    let policy: SleepPolicyControl
    let session = NSButton()
    let display = NSButton()
    let more = NSButton()
    let updateButton = NSButton()
    private let updateDot = UpdateBadgeDot()
    private let volume: ADI2VolumeView
    private let status = NSTextField(labelWithString: "")
    private let stateIcon = NSImageView()
    private let policyTitle = NSTextField(labelWithString: "")
    private var dividerY: CGFloat = 0
    private var requestedHeight: CGFloat = 0
    private(set) var sessionActive = false
    private(set) var pendingUpdate: PendingUpdate?
    var statusDetail: String?
    var onSizeChange: ((NSSize) -> Void)?
    var onCancel: (() -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    init(battery: BatterySummaryView?, limit: ChargeLimitView?, volume: ADI2VolumeView) {
        self.volume = volume
        meters = NanoMetersView(desktop: battery == nil)
        policy = battery == nil ? DesktopSleepSwitch() : NSSwitch()
        let width = battery == nil ? Self.desktopWidth : Self.contentWidth + 2 * Self.inset
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 1))

        var y = Self.inset
        if let battery {
            battery.setFrameOrigin(NSPoint(x: Self.inset, y: y))
            addSubview(battery)
            // Keep the picker outside the summary's single VoiceOver element.
            if let limit {
                limit.setFrameOrigin(NSPoint(x: width - 22 - limit.frame.width, y: y + 18))
                addSubview(limit)
            }
            y = battery.frame.maxY
        }
        if desktop {
            meters.setFrameOrigin(NSPoint(x: 16, y: 14))
            volume.useDesktopCard(width: meters.frame.width)
        } else {
            meters.setFrameOrigin(NSPoint(x: Self.inset, y: y))
        }
        addSubview(meters)
        addSubview(volume)

        let policyAction = battery == nil ? "阻止 Mac 自动休眠" : "合盖保持运行"
        let symbol = battery == nil ? "moon" : "powerplug"
        stateIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        stateIcon.imageScaling = .scaleProportionallyUpOrDown
        stateIcon.setAccessibilityElement(false)
        policyTitle.font = .systemFont(ofSize: 13, weight: .medium)
        policyTitle.textColor = NanoStyle.ink
        policyTitle.stringValue = battery == nil ? "防休眠" : "合盖运行"
        policyTitle.setAccessibilityElement(false)
        policy.controlSize = desktop ? .regular : .small
        policy.setAccessibilityLabel(policyAction)
        policy.toolTip = battery == nil ? "阻止 Mac 自动休眠" : "插电时合盖保持运行，拔电后按设定继续维持"
        if !desktop { policy.sizeToFit() }
        if !desktop {
            addSubview(stateIcon)
            addSubview(policyTitle)
        }
        addSubview(policy)

        func configure(_ button: NSButton, symbol: String, label: String) {
            button.title = ""
            button.isBordered = false
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel(label)
            button.contentTintColor = desktop ? DesktopStyle.secondary : NanoStyle.secondary
            addSubview(button)
        }
        if battery != nil {
            configure(session, symbol: "timer", label: "电池下继续运行时长")
            session.bezelStyle = .rounded
            session.controlSize = .small
            session.imageHugsTitle = true
            session.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            updateSession(
                minutes: nil,
                configuredMinutes: LidAwakePolicy.defaultUnplugAwakeMinutes,
                policyEnabled: true
            )
        }
        configure(display, symbol: "slider.horizontal.3", label: "菜单栏显示")
        configure(more, symbol: "ellipsis", label: "更多设置")
        display.toolTip = "菜单栏显示"
        more.toolTip = "更多设置"
        status.font = .systemFont(ofSize: 11.5, weight: .medium)
        status.textColor = NanoStyle.errorText
        status.lineBreakMode = .byTruncatingTail
        status.isHidden = true
        addSubview(status)
        updateDot.isHidden = true
        updateDot.setAccessibilityElement(false)
        addSubview(updateDot)
        updateButton.title = ""
        updateButton.isBordered = false
        updateButton.alignment = .left
        updateButton.imagePosition = .imageLeading
        updateButton.image = NSImage(size: NSSize(width: 6, height: 6), flipped: false) { rect in
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        updateButton.setAccessibilityLabel("检查更新")
        updateButton.isHidden = true
        addSubview(updateButton)
        status.font = .systemFont(ofSize: 11.5, weight: .medium)
        status.textColor = NanoStyle.errorText
        status.lineBreakMode = .byTruncatingTail
        status.isHidden = true
        addSubview(status)
        meters.onHeightChange = { [weak self] in self?.arrangeControls() }
        arrangeControls()
    }

    required init?(coder: NSCoder) { nil }

    private func arrangeControls() {
        if desktop {
            volume.setFrameOrigin(NSPoint(x: meters.frame.minX, y: meters.frame.maxY + 8))
            dividerY = volume.frame.maxY + 8
            let middle = dividerY + 27
            more.frame = NSRect(x: bounds.width - 45, y: middle - 15, width: 30, height: 30)
            display.frame = more.frame.offsetBy(dx: -36, dy: 0)
            policy.frame = NSRect(x: 16, y: middle - 18, width: display.frame.minX - 24, height: 36)
        } else {
            volume.setFrameOrigin(NSPoint(x: 16, y: meters.frame.maxY + 3))
            dividerY = volume.frame.maxY
            let middle = dividerY + 24
            stateIcon.frame = NSRect(x: 21, y: middle - 9, width: 18, height: 18)
            policyTitle.frame = NSRect(x: 45, y: middle - 9, width: 58, height: 18)
            policy.setFrameOrigin(NSPoint(x: 112, y: middle - policy.frame.height / 2))
            more.frame = NSRect(x: bounds.width - 47, y: middle - 15, width: 31, height: 30)
            display.frame = more.frame.offsetBy(dx: -39, dy: 0)
        }
        updateDot.frame = NSRect(x: more.frame.maxX - 9, y: more.frame.minY + 5, width: 6, height: 6)
        positionSession()
        updateHeight()
        needsDisplay = true
    }

    private func positionSession() {
        guard session.superview != nil else { return }
        let width: CGFloat
        if session.title.isEmpty {
            width = 31
        } else if sessionActive {
            width = max(54, min(82, ceil(session.fittingSize.width) + 4))
        } else {
            width = max(46, min(78, ceil(session.fittingSize.width) + 12))
        }
        session.frame = NSRect(x: display.frame.minX - 8 - width, y: display.frame.minY, width: width, height: 30)
    }

    private func updateHeight() {
        let extraRows = (updateButton.isHidden ? 0 : 1) + (status.isHidden ? 0 : 1)
        let height = dividerY + (desktop ? 55 : 43 + Self.inset) + CGFloat(extraRows) * 22
        if updateButton.isHidden {
            updateButton.frame = NSRect(x: 21, y: dividerY + 26, width: bounds.width - 42, height: 20)
        } else {
            let updateY = status.isHidden ? height - 27 : height - 49
            updateButton.frame = NSRect(x: 21, y: updateY, width: bounds.width - 42, height: 20)
        }
        if status.isHidden {
            status.frame = NSRect(x: 21, y: dividerY + 29, width: bounds.width - 42, height: 17)
        } else {
            status.frame = NSRect(x: 21, y: height - 25, width: bounds.width - 42, height: 17)
        }
        // AppKit can resize the content view between two updates. Compare
        // the requested sizes so a quick recovery still shrinks the popover.
        guard requestedHeight != height else { return }
        requestedHeight = height
        let size = NSSize(width: panelWidth, height: height)
        setFrameSize(size)
        onSizeChange?(size)
    }

    func updatePendingUpdate(_ update: PendingUpdate?) {
        guard pendingUpdate != update else { return }
        pendingUpdate = update
        updateDot.isHidden = update == nil
        updateButton.isHidden = update == nil
        if let update {
            updateButton.attributedTitle = NanoStyle.text(
                update.bannerTitle, size: 11.5, weight: .medium, color: NanoStyle.activeText
            )
            updateButton.toolTip = update.tooltipDetail
            updateButton.setAccessibilityLabel(update.tooltipDetail)
            more.toolTip = "更多设置 · " + update.tooltipDetail
            more.setAccessibilityLabel("更多设置，" + update.tooltipDetail)
        } else {
            updateButton.attributedTitle = NSAttributedString(string: "")
            updateButton.toolTip = nil
            updateButton.setAccessibilityLabel("检查更新")
            more.toolTip = "更多设置"
            more.setAccessibilityLabel("更多设置")
        }
        updateHeight()
    }

    func updateSession(
        minutes: Int?,
        configuredMinutes: Int = LidAwakePolicy.defaultUnplugAwakeMinutes,
        policyEnabled: Bool = true
    ) {
        sessionActive = minutes != nil
        let clampedConfigured = LidAwakePolicy.clampedUnplugAwakeMinutes(configuredMinutes)
        let configuredText = UnplugAwakeDuration.title(forMinutes: clampedConfigured)
        let title: String
        if let minutes {
            title = minutes < 1 ? "<1m" : UnplugAwakeDuration.shortTitle(forMinutes: minutes)
        } else if clampedConfigured > 0 {
            title = UnplugAwakeDuration.shortTitle(forMinutes: clampedConfigured)
        } else {
            title = ""
        }
        let toolTip: String
        let accessibilityValue: String
        if let minutes {
            let remaining = minutes < 1 ? "剩余不足 1 分钟" : "剩余 \(minutes) 分钟"
            toolTip = "电池下继续运行 · \(remaining)（设定 \(configuredText)，插电后重置）"
            accessibilityValue = remaining
        } else if clampedConfigured == 0 {
            toolTip = "电池下继续运行 · 关闭"
            accessibilityValue = "关闭"
        } else if !policyEnabled {
            toolTip = "电池下继续运行 \(configuredText)（需开启合盖运行）"
            accessibilityValue = "\(configuredText)（未开启合盖运行）"
        } else {
            toolTip = "电池下继续运行 \(configuredText)（插电后重置）"
            accessibilityValue = configuredText
        }
        if session.title == title && session.toolTip == toolTip && session.isBordered == sessionActive {
            return
        }
        let showsTitle = !title.isEmpty
        let tint = sessionActive ? NanoStyle.activeText : NanoStyle.secondary
        session.imagePosition = showsTitle ? .imageLeading : .imageOnly
        session.isBordered = sessionActive
        session.contentTintColor = tint
        if showsTitle {
            session.attributedTitle = NanoStyle.text(title, size: 11.5, weight: .medium, color: tint)
        } else {
            session.attributedTitle = NSAttributedString(string: "")
            session.title = ""
        }
        positionSession()
        session.toolTip = toolTip
        session.setAccessibilityValue(accessibilityValue)
    }

    func showState(_ text: String, color: NSColor, displayError: Bool = false) {
        let detail = statusDetail.map { text + "\n" + $0 } ?? text
        let tint = color == NanoStyle.cpu ? NanoStyle.charging : color
        if stateIcon.contentTintColor != tint { stateIcon.contentTintColor = tint }
        if stateIcon.toolTip != detail {
            stateIcon.toolTip = detail
            policyTitle.toolTip = detail
            policy.setAccessibilityHelp(detail)
        }
        if let button = policy as? DesktopSleepSwitch {
            button.detail = displayError ? "请检查后台服务" : text
            if button.toolTip != detail { button.toolTip = detail }
        }
        guard displayError || !status.isHidden else { return }
        status.stringValue = displayError ? text : ""
        if status.toolTip != detail { status.toolTip = detail }
        status.isHidden = !displayError
        updateHeight()
    }

    override func draw(_ dirtyRect: NSRect) {
        if desktop {
            DesktopStyle.backdrop(in: bounds)
            DesktopStyle.separator.setFill()
            NSRect(x: 16, y: dividerY, width: bounds.width - 32, height: NanoStyle.hairline(in: self)).fill()
            return
        }
        // NSPopover owns the rounded silhouette and backdrop on each macOS release.
        let opacity: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.85
        NSGradient(starting: NanoStyle.surfaceTop.withAlphaComponent(opacity),
                   ending: NanoStyle.surfaceBottom.withAlphaComponent(opacity))?.draw(in: bounds, angle: 75)
        NanoStyle.separator.setFill()
        NSRect(x: 16, y: dividerY, width: bounds.width - 32, height: NanoStyle.hairline(in: self)).fill()
    }
}

@preconcurrency @MainActor
protocol SleepPolicyControl: NSControl {
    var state: NSControl.StateValue { get set }
}

extension NSSwitch: SleepPolicyControl {}

/// The whole label is clickable. NSButton handles focus, key presses and
/// target/action dispatch. Its state is reconciled with the helper as before.
private final class DesktopSleepSwitch: NSButton, SleepPolicyControl {
    var detail = "" {
        didSet { if detail != oldValue { needsDisplay = true } }
    }

    init() {
        super.init(frame: .zero)
        setButtonType(.toggle)
        isBordered = false
        title = ""
        setAccessibilityRole(.button)
        setAccessibilitySubrole(.switch)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current?.cgContext.setShouldSmoothFonts(false)
        let track = NSRect(x: 2, y: bounds.midY - 11, width: 36, height: 22)
        let active = state == .on
        let color = active ? DesktopStyle.cpu : DesktopStyle.overlay.withAlphaComponent(0.18)
        color.setFill()
        NanoGauge.capsule(track).fill()
        if isHighlighted {
            NSColor.black.withAlphaComponent(0.12).setFill()
            NanoGauge.capsule(track).fill()
        }
        let right = active != (userInterfaceLayoutDirection == .rightToLeft)
        let x = right ? track.maxX - 20 : track.minX + 2
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: track.minY + 2, width: 18, height: 18)).fill()
        DesktopStyle.text("防休眠", size: 12.5, weight: .medium)
            .draw(at: NSPoint(x: 47, y: 2))
        DesktopStyle.text(detail, size: 10.5, color: DesktopStyle.secondary)
            .draw(in: NSRect(x: 47, y: 18, width: bounds.width - 49, height: 16))
    }
}
