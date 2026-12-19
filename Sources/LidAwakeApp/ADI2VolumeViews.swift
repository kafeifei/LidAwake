import AppKit
import LidAwakeCore

private func makeCurveShortcut(fontSize: CGFloat) -> NSButton {
    let button = NSButton()
    button.isBordered = false
    button.controlSize = .small
    button.alignment = .right
    button.attributedTitle = NSAttributedString(string: "音量曲线", attributes: [
        .font: NSFont.systemFont(ofSize: fontSize, weight: .medium), .foregroundColor: NSColor.linkColor
    ])
    button.toolTip = "调整 ADI-2 音量曲线和上限"
    return button
}

/// Hold off on device echoes only while dragging this slider. A click on a
/// different control must still move the thumb to the newly reported level.
private final class ADI2Slider: NSSlider {
    private(set) var tracking = false
    var onEndTracking: (() -> Void)?
    private var pendingPosition: Double?

    func displayPosition(_ position: Double) {
        if tracking {
            pendingPosition = position
        } else {
            doubleValue = position
        }
    }

    override func mouseDown(with event: NSEvent) {
        tracking = true
        super.mouseDown(with: event)
        tracking = false
        onEndTracking?()
        if let pendingPosition {
            doubleValue = pendingPosition
            self.pendingPosition = nil
        }
    }
}

/// A press belongs to the output under the pointer when tracking began.
/// AppKit may continue delivering periodic actions after a device change.
private final class VolumeStepButton: NSButton {
    private var tracking = false
    private(set) var cancelled = false

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        tracking = true
        defer {
            tracking = false
            cancelled = false
        }
        // NSButton stops tracking immediately if its action mask contains
        // mouseDown. Issue that first step ourselves, then track only ticks.
        _ = sendAction(action, to: target)
        if isEnabled && !cancelled { super.mouseDown(with: event) }
    }

    func cancelHold() {
        if tracking { cancelled = true }
    }
}

/// Direct DAC controls stay usable without any keyboard registration.
final class ADI2VolumeView: NSView {
    private let deviceIcon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "ADI-2")
    private enum Route: Equatable { case dac(ADI2Output?), system(UInt32?) }
    private var route = Route.dac(nil)
    private var systemDevice: SystemVolume?
    private var changedDuringDrag = false
    var onSystemChange: (() -> Void)?
    private let descriptionLabel = NSTextField(labelWithString: "正在读取…")
    private let curveShortcut = makeCurveShortcut(fontSize: 10.5)
    var onOpenCurve: (() -> Void)?
    private let mute = NSButton()
    private let quieter = VolumeStepButton()
    private let louder = VolumeStepButton()
    private let slider = ADI2Slider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    var onVolumeChanged: ((Int) -> Void)?
    var onButton: ((VolumeKey) -> Void)?
    var curve = ADI2VolumeCurve.standard

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: NanoDashboard.contentWidth, height: 34))
        deviceIcon.contentTintColor = NanoStyle.secondary
        titleLabel.textColor = NanoStyle.ink
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        addSubview(deviceIcon)
        slider.controlSize = .small
        slider.trackFillColor = NanoStyle.ink
        descriptionLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        descriptionLabel.textColor = NanoStyle.ink
        descriptionLabel.alignment = .right
        descriptionLabel.lineBreakMode = .byTruncatingTail
        curveShortcut.target = self
        curveShortcut.action = #selector(openCurve)

        configure(mute, symbol: "speaker.wave.2.fill", label: "静音")
        configure(quieter, symbol: "minus", label: "降低音量")
        configure(louder, symbol: "plus", label: "提高音量")
        for button in [quieter, louder] {
            button.sendAction(on: .periodic)
            button.setPeriodicDelay(Float(VolumeKeyHold.delay), interval: Float(VolumeKeyHold.interval))
        }
        slider.onEndTracking = { [weak self] in self?.changedDuringDrag = false }
        slider.target = self
        slider.action = #selector(sliderMoved)
        slider.isContinuous = true
        slider.setAccessibilityLabel("ADI-2 DAC 音量")
        for view in [titleLabel, descriptionLabel, slider, mute, quieter, louder] as [NSView] {
            addSubview(view)
        }
        update(output: nil, state: nil)
    }

    private func configure(_ button: NSButton, symbol: String, label: String) {
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.toolTip = label
        button.contentTintColor = NanoStyle.ink
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = #selector(buttonPressed(_:))
    }

    required init?(coder: NSCoder) { nil }

    private func showCurveShortcut(_ visible: Bool) {
        guard visible != (curveShortcut.superview != nil) else { return }
        if visible { addSubview(curveShortcut) } else { curveShortcut.removeFromSuperview() }
        needsLayout = true
    }

    @objc private func openCurve() {
        guard curveShortcut.superview != nil else { return }
        onOpenCurve?()
    }

    override func layout() {
        super.layout()
        deviceIcon.frame = NSRect(x: 6, y: 7, width: 19, height: 20)
        titleLabel.frame = NSRect(x: 29, y: 8, width: 44, height: 18)
        let start: CGFloat = titleLabel.isHidden ? 31 : 75
        quieter.frame = NSRect(x: start, y: 4, width: 21, height: 26)
        let plusX = bounds.width - 114
        slider.frame = NSRect(x: start + 23, y: 6, width: max(0, plusX - 25 - start), height: 22)
        louder.frame = NSRect(x: plusX, y: 4, width: 21, height: 26)
        let readingX = louder.frame.maxX
        if curveShortcut.superview != nil {
            descriptionLabel.frame = NSRect(x: readingX, y: 0, width: 63, height: 17)
            curveShortcut.frame = NSRect(x: readingX, y: 17, width: 63, height: 17)
        } else {
            descriptionLabel.frame = NSRect(x: readingX, y: 8, width: 63, height: 18)
        }
        mute.frame = NSRect(x: bounds.width - 29, y: 4, width: 24, height: 26)
    }

    private func select(_ next: Route, symbol: String, title: String, detail: String) {
        if route != next {
            if slider.tracking { changedDuringDrag = true }
            quieter.cancelHold()
            louder.cancelHold()
            needsLayout = true
        }
        route = next
        let name = title + " · " + detail
        deviceIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
        titleLabel.stringValue = title
        if case .system = next { titleLabel.isHidden = true } else { titleLabel.isHidden = false }
        if deviceIcon.toolTip != name {
            deviceIcon.toolTip = name
            titleLabel.toolTip = name
            slider.toolTip = name
            slider.setAccessibilityLabel(title + " " + detail + " 音量")
        }
    }

    func update(system device: SystemVolume?) {
        showCurveShortcut(false)
        systemDevice = device
        let name = device?.name ?? "无输出"
        let symbol: String
        if name.localizedCaseInsensitiveContains("airpods max") { symbol = "headphones" }
        else if name.localizedCaseInsensitiveContains("airpods") { symbol = "airpods" }
        else if name.contains("耳机") || name.localizedCaseInsensitiveContains("headphone") { symbol = "headphones" }
        else { symbol = "hifispeaker" }
        select(.system(device?.device), symbol: symbol, title: "系统", detail: name)
        let level = device?.level.map(Double.init)
        let canAdjust = device?.canAdjust == true && level != nil
        slider.isEnabled = canAdjust
        quieter.isEnabled = canAdjust && (level ?? 0) > 0
        louder.isEnabled = canAdjust && (level ?? 1) < 1
        slider.displayPosition(level ?? 0)
        let muted = device?.muted == true
        updateMute(enabled: device?.canMute == true, muted: muted)
        let value = level.map { String(Int(($0 * 100).rounded())) + "%" }
        let text: String
        if muted { text = "已静音" }
        else if canAdjust, let value { text = value }
        else { text = device == nil ? "无设备" : "固定音量" }
        descriptionLabel.stringValue = text
        let detail = canAdjust ? text : (device == nil ? "没有可用的输出设备" : "此设备不支持系统调音，请使用设备音量控制")
        descriptionLabel.toolTip = detail
        slider.setAccessibilityValue(detail)
    }

    func update(output: ADI2Output?, state: ADI2Controller.OutputState?, timedOut: Bool = false) {
        systemDevice = nil
        let symbol: String
        switch output {
        case .line: symbol = "speaker.wave.2"
        case .phones: symbol = "headphones"
        case .iem: symbol = "earpods"
        case nil: symbol = "hifispeaker"
        }
        select(.dac(output), symbol: symbol, title: "ADI-2", detail: output?.title ?? "DAC")
        let ready = output != nil && state?.volumeTenths != nil
        let muted = state?.muted == true
        let locked = state?.locked == true
        let canAdjust = ready && !locked
        let level = state?.volumeTenths ?? ADI2Volume.minimumTenths
        let atCeiling = ready && level >= curve.ceilingTenths
        showCurveShortcut(atCeiling)
        updateMute(enabled: ready, muted: muted)
        quieter.isEnabled = canAdjust && level > ADI2Volume.minimumTenths
        louder.isEnabled = canAdjust && !atCeiling
        slider.isEnabled = canAdjust
        let text: String
        if let output, let tenths = state?.volumeTenths {
            text = muted ? "已静音" : ADI2Volume.text(tenths)
            if locked { titleLabel.stringValue = "已锁定" }
            slider.setAccessibilityLabel("ADI-2 " + output.title + " 音量")
            slider.displayPosition(curve.position(tenths))
        } else {
            text = timedOut ? "检查 MIDI" : "读取中…"
            slider.displayPosition(0)
        }
        descriptionLabel.stringValue = text
        descriptionLabel.toolTip = locked ? "请在 ADI-2 上关闭 Lock Volume" : text
        slider.setAccessibilityValue(text)
    }

    private func updateMute(enabled: Bool, muted: Bool) {
        mute.isEnabled = enabled
        let muteLabel = muted ? "取消静音" : "静音"
        mute.image = NSImage(systemSymbolName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                             accessibilityDescription: muteLabel)
        mute.contentTintColor = muted ? .controlAccentColor : NanoStyle.ink
        mute.toolTip = muteLabel
        mute.setAccessibilityLabel(muteLabel)
    }

    @objc private func buttonPressed(_ sender: NSButton) {
        guard sender.isEnabled, (sender as? VolumeStepButton)?.cancelled != true else { return }
        let key: VolumeKey = sender === mute ? .mute : sender === louder ? .up : .down
        if case .system = route {
            if systemDevice?.press(key) != true { NSSound.beep() }
            onSystemChange?()
        } else {
            onButton?(key)
        }
    }

    @objc private func sliderMoved() {
        guard !changedDuringDrag else { return }
        if case .system = route {
            if systemDevice?.setLevel(slider.doubleValue) != true { NSSound.beep() }
            onSystemChange?()
            return
        }
        let decibels = curve.decibels(atPosition: slider.doubleValue)
        onVolumeChanged?(min(ADI2Volume.snappedToHalfDecibel(decibels), curve.ceilingTenths))
    }
}

/// Show the DAC readout at the top right of the display containing the pointer.
/// Every press redraws it synchronously and restarts the hide timer, so it tracks held keys.
final class VolumeHUD {
    private static let displayDuration: TimeInterval = 1.2
    private static let fadeDuration: TimeInterval = 0.25

    private let panel: NSPanel
    private let outsideClick: OutsideClickDismissal
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let levelBar = LevelBarView()
    private let limitLabel = NSTextField(labelWithString: "")
    let curveShortcut = makeCurveShortcut(fontSize: 12)
    var onOpenCurve: (() -> Void)?
    private let noticeTitle = NSTextField(labelWithString: "")
    private let noticeDetail = NSTextField(labelWithString: "")
    private var hideTimer: Timer?
    /// Bumped on every show so a fade that already started cannot hide a newer display.
    private var generation = 0
    weak var menuView: NSView?

    init(outsideClick: OutsideClickDismissal = OutsideClickDismissal()) {
        self.outsideClick = outsideClick
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 72),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let background = NSVisualEffectView(frame: panel.contentRect(forFrameRect: panel.frame))
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 16
        background.layer?.masksToBounds = true

        iconView.frame = NSRect(x: 16, y: 22, width: 28, height: 28)
        iconView.contentTintColor = .labelColor
        titleLabel.frame = NSRect(x: 54, y: 40, width: 100, height: 18)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .labelColor.withAlphaComponent(0.86)
        valueLabel.frame = NSRect(x: 146, y: 38, width: 80, height: 20)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        valueLabel.alignment = .right
        levelBar.frame = NSRect(x: 54, y: 18, width: 172, height: 6)
        limitLabel.frame = NSRect(x: 54, y: 7, width: 100, height: 17)
        limitLabel.font = .systemFont(ofSize: 11)
        limitLabel.textColor = .labelColor.withAlphaComponent(0.86)
        curveShortcut.frame = NSRect(x: 156, y: 4, width: 70, height: 23)
        curveShortcut.target = self
        curveShortcut.action = #selector(openCurve)
        curveShortcut.isHidden = true
        limitLabel.isHidden = true
        background.addSubview(limitLabel)
        background.addSubview(curveShortcut)

        noticeTitle.frame = NSRect(x: 54, y: 37, width: 178, height: 20)
        noticeTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        noticeDetail.frame = NSRect(x: 54, y: 15, width: 178, height: 18)
        noticeDetail.font = .systemFont(ofSize: 12)
        noticeDetail.textColor = .secondaryLabelColor
        for view in [iconView, titleLabel, valueLabel, levelBar, noticeTitle, noticeDetail] as [NSView] {
            background.addSubview(view)
        }
        panel.contentView = background
    }

    /// The bar uses the user's curve, so it is full at the curve's ceiling.
    func show(output: ADI2Output, state: ADI2Controller.OutputState, curve: ADI2VolumeCurve) {
        update(output: output, state: state, curve: curve)
        present(notice: false)
    }

    func update(output: ADI2Output, state: ADI2Controller.OutputState, curve: ADI2VolumeCurve) {
        let tenths = state.volumeTenths ?? ADI2Volume.minimumTenths
        // The bar uses the same positions as the slider, so it only empties at the unit's minimum.
        let level = state.muted ? 0 : curve.position(tenths)

        let symbol: String
        switch level {
        case 0: symbol = "speaker.slash.fill"
        case ..<0.34: symbol = "speaker.wave.1.fill"
        case ..<0.67: symbol = "speaker.wave.2.fill"
        default: symbol = "speaker.wave.3.fill"
        }
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .regular))
        iconView.contentTintColor = .labelColor
        titleLabel.stringValue = "ADI-2 · \(output.title)"
        if state.muted {
            valueLabel.stringValue = "静音"
        } else if state.locked {
            valueLabel.stringValue = "已锁定"
        } else {
            valueLabel.stringValue = ADI2Volume.text(tenths)
        }
        levelBar.level = level
        limitLabel.stringValue = tenths > curve.ceilingTenths ? "已超过上限" : "已达上限"
        showCurveShortcut(tenths >= curve.ceilingTenths)
    }

    private func showCurveShortcut(_ visible: Bool) {
        curveShortcut.isHidden = !visible
        limitLabel.isHidden = !visible
        panel.ignoresMouseEvents = !visible
        levelBar.frame.origin.y = visible ? 30 : 18
        titleLabel.frame.origin.y = visible ? 45 : 40
        valueLabel.frame.origin.y = visible ? 43 : 38
    }

    @objc private func openCurve() {
        guard !curveShortcut.isHidden else { return }
        dismissLimit()
        onOpenCurve?()
    }

    /// A change from the menu or a disconnected DAC can invalidate the HUD
    /// before its normal timeout, without another key or knob event.
    func dismissLimit() {
        guard !curveShortcut.isHidden else { return }
        dismiss()
    }

    func dismiss() {
        generation += 1
        outsideClick.stop()
        hideTimer?.invalidate()
        hideTimer = nil
        panel.orderOut(nil)
        showCurveShortcut(false)
    }

    func showNotice(title: String, detail: String, success: Bool) {
        showCurveShortcut(false)
        noticeTitle.stringValue = title
        noticeDetail.stringValue = detail
        iconView.image = NSImage(systemSymbolName: success ? "checkmark.circle.fill" : "keyboard",
                                 accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 21, weight: .medium))
        iconView.contentTintColor = success ? .systemGreen : .systemOrange
        present(notice: true)
    }

    private func present(notice: Bool) {
        noticeTitle.isHidden = !notice
        noticeDetail.isHidden = !notice
        titleLabel.isHidden = notice
        valueLabel.isHidden = notice
        levelBar.isHidden = notice
        generation += 1
        hideTimer?.invalidate()
        position()
        // A zero-length animation replaces any fade still in flight; setting alphaValue directly
        // would leave that fade running and the HUD would dim while the key is held.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        outsideClick.start(contains: { [weak panel] in panel?.frame.contains($0) == true },
                           dismiss: { [weak self] in self?.dismiss() })

        let shownGeneration = generation
        let duration = notice || !curveShortcut.isHidden ? 3.5 : Self.displayDuration
        let timer = Timer(fire: Date(timeIntervalSinceNow: duration), interval: 0, repeats: false) { [weak self] _ in
            self?.fadeOut(ifStill: shownGeneration)
        }
        hideTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func fadeOut(ifStill shownGeneration: Int) {
        guard shownGeneration == generation else { return }
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fadeDuration
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, shownGeneration == self.generation else { return }
            self.dismiss()
        })
    }

    private func position() {
        let menu = menuView?.window.flatMap { $0.isVisible ? $0 : nil }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        panel.setFrameOrigin(Self.placement(size: panel.frame.size, in: visible, avoiding: menu?.frame).origin)
    }

    /// Keep the usual corner unless the open popover covers it. Prefer staying
    /// on the top edge, then move below the popover on narrower displays.
    static func placement(size: NSSize, in screen: NSRect, avoiding menu: NSRect?) -> NSRect {
        let margin: CGFloat = 12
        let corner = NSPoint(x: max(screen.minX, screen.maxX - size.width - margin),
                             y: max(screen.minY, screen.maxY - size.height - margin))
        let frame = NSRect(origin: corner, size: size)
        guard let menu, frame.intersects(menu) else { return frame }
        for gap in [margin, 0] {
            let origins = [
                NSPoint(x: menu.minX - size.width - gap, y: corner.y),
                NSPoint(x: corner.x, y: menu.minY - size.height - gap),
                NSPoint(x: menu.maxX + gap, y: corner.y),
                NSPoint(x: corner.x, y: menu.maxY + gap),
            ]
            for origin in origins {
                let candidate = NSRect(origin: origin, size: size)
                if screen.contains(candidate) { return candidate }
            }
        }
        return frame
    }
}

/// A plain level bar that redraws immediately; NSProgressIndicator eases between values, which
/// makes a held volume key look like it lags behind.
private final class LevelBarView: NSView {
    var level: Double = 0 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        guard level > 0 else { return }
        var filled = bounds
        filled.size.width = max(bounds.height, bounds.width * level)
        NSColor.labelColor.setFill()
        NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
    }
}
