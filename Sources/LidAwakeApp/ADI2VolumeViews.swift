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

/// Draw at AppKit's tracking position so dragging, keyboard steps and
/// VoiceOver continue to use the system slider's own value and hit area.
private final class VolumeSliderCell: NSSliderCell {
    var desktop = false
    var muted = false

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let thumb = knobRect(flipped: flipped)
        let track = NSRect(x: rect.minX, y: thumb.midY - 3, width: rect.width, height: 6)
        if desktop {
            let rtl = controlView?.userInterfaceLayoutDirection == .rightToLeft
            let x = rtl ? thumb.midX : track.minX + thumb.width / 2
            let end = rtl ? track.maxX - thumb.width / 2 : thumb.midX
            guard end > x else { return }
            let tint = muted ? DesktopStyle.secondary : DesktopStyle.accent
            tint.withAlphaComponent(isEnabled ? 1 : 0.35).setFill()
            NanoGauge.capsule(NSRect(x: x, y: track.minY, width: end - x, height: track.height)).fill()
            return
        }
        NanoStyle.volumeTrack.setFill()
        NanoGauge.capsule(track).fill()
        var progress = track
        progress.size.width = max(0, min(thumb.midX, track.maxX) - track.minX)
        if controlView?.userInterfaceLayoutDirection == .rightToLeft {
            progress.origin.x = track.minX + progress.width
            progress.size.width = track.maxX - progress.minX
        }
        NanoStyle.ink.withAlphaComponent(isEnabled ? 1 : 0.35).setFill()
        NanoGauge.capsule(progress).fill()
    }

    override func drawKnob(_ knobRect: NSRect) {
        let radius: CGFloat = desktop ? 10 : 8
        let knob = NSBezierPath(ovalIn: NSRect(x: knobRect.midX - radius, y: knobRect.midY - radius,
                                               width: 2 * radius, height: 2 * radius))
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.23)
        shadow.set()
        NSColor.white.withAlphaComponent(isEnabled ? 1 : 0.65).setFill()
        knob.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Hold off on device echoes only while dragging this slider. A click on a
/// different control must still move the thumb to the newly reported level.
private final class ADI2Slider: NSSlider {
    private(set) var tracking = false
    var limitAtTrailingEdge = false
    var onAdjustment: ((DesktopVolumeAdjustment) -> Void)? {
        didSet { scroll = DesktopVolumeScroll() }
    }
    private var scroll = DesktopVolumeScroll()
    var onEndTracking: (() -> Void)?
    private var pendingPosition: Double?

    func displayPosition(_ position: Double) {
        if tracking {
            pendingPosition = position
        } else {
            doubleValue = position
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let onAdjustment, event.modifierFlags.intersection([.command, .control]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        guard isEnabled, !tracking else { return }
        switch event.specialKey {
        case .leftArrow, .downArrow: onAdjustment(.by(-5))
        case .rightArrow, .upArrow: onAdjustment(.by(5))
        case .pageDown: onAdjustment(.by(-50))
        case .pageUp: onAdjustment(.by(50))
        case .home: onAdjustment(.minimum)
        case .end: onAdjustment(.ceiling)
        default: super.keyDown(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let onAdjustment else { super.scrollWheel(with: event); return }
        guard isEnabled, !tracking else { return }
        if let step = scroll.step(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                                  precise: event.hasPreciseScrollingDeltas,
                                  phase: event.phase, momentum: event.momentumPhase) {
            onAdjustment(.by(step))
        }
    }

    override func mouseDown(with event: NSEvent) {
        // A slider's hit rect extends half a knob past its travel at each
        // end. Keep the hatched tail inert except for the knob itself.
        if limitAtTrailingEdge, let cell = cell as? NSSliderCell {
            let point = convert(event.locationInWindow, from: nil)
            let thumb = cell.knobRect(flipped: isFlipped)
            let offset = userInterfaceLayoutDirection == .rightToLeft ? point.x : bounds.maxX - point.x
            if offset < thumb.width / 2 && !thumb.contains(point) { return }
        }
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
    private var outputSymbol = "speaker.wave.2.fill"
    private enum Route: Equatable { case dac(ADI2Output?), system(UInt32?) }
    private var route = Route.dac(nil)
    private var systemDevice: SystemVolume?
    private var changedDuringDrag = false
    var onSystemChange: (() -> Void)?
    private let descriptionLabel = NSTextField(labelWithString: "正在读取…")
    private let curveShortcut = makeCurveShortcut(fontSize: 10.5)
    var onOpenCurve: (() -> Void)?
    private let mute = NSButton()
    private let volumeCell = VolumeSliderCell()
    private let deviceLabel = NSTextField(labelWithString: "")
    private lazy var backdrop = DesktopVolumeBackdrop(mute: mute, minus: quieter, plus: louder)
    private let desktopLimit = DesktopLimitButton()
    private var desktop = false
    private var latestState: ADI2Controller.OutputState?
    private var timedOut = false
    private let quieter = VolumeStepButton()
    private let louder = VolumeStepButton()
    private let slider = ADI2Slider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    var onVolumeChanged: ((Int) -> Void)?
    var onButton: ((VolumeKey) -> Void)?
    var curve = ADI2VolumeCurve.standard {
        didSet {
            guard curve != oldValue, desktop, case .dac(let output) = route else { return }
            if slider.tracking { changedDuringDrag = true }
            if curve.ceilingTenths != oldValue.ceilingTenths { needsLayout = true }
            update(output: output, state: latestState, timedOut: timedOut)
        }
    }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: NanoDashboard.contentWidth - 10, height: 48))
        mute.font = .systemFont(ofSize: 12, weight: .semibold)
        slider.cell = volumeCell
        slider.minValue = 0
        slider.maxValue = 1
        slider.controlSize = .small
        mute.imageHugsTitle = true
        descriptionLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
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
        for view in [mute, quieter, slider, louder, descriptionLabel] as [NSView] {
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

    func useDesktopCard(width: CGFloat) {
        guard !desktop else { return }
        desktop = true
        setFrameSize(NSSize(width: width, height: 91))
        addSubview(backdrop, positioned: .below, relativeTo: nil)
        volumeCell.desktop = true
        configureAdjustments(for: route)
        slider.controlSize = .regular
        deviceLabel.font = .systemFont(ofSize: 10.5, weight: .light)
        deviceLabel.textColor = DesktopStyle.secondary
        deviceLabel.lineBreakMode = .byTruncatingTail
        deviceLabel.setAccessibilityElement(false)
        addSubview(deviceLabel)
        descriptionLabel.alignment = .left
        desktopLimit.target = self
        desktopLimit.action = #selector(openCurve)
        for button in [quieter, louder] {
            button.contentTintColor = DesktopStyle.ink
            button.image = button.image?.withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        }
        curveShortcut.removeFromSuperview()
        switch route {
        case .dac(let output): update(output: output, state: latestState, timedOut: timedOut)
        case .system: update(system: systemDevice)
        }
        needsLayout = true
    }

    private var desktopTrack: DesktopVolumeTrack {
        let ceiling: Int?
        if case .dac = route { ceiling = curve.ceilingTenths } else { ceiling = nil }
        return DesktopVolumeTrack(width: bounds.width, ceiling: ceiling,
                                  reversed: slider.userInterfaceLayoutDirection == .rightToLeft)
    }

    private func layoutCard() {
        let end = bounds.width
        mute.frame = NSRect(x: 10, y: 13, width: 32, height: 32)
        if desktopLimit.superview != nil {
            desktopLimit.frame = NSRect(x: end - 77, y: 9, width: 74, height: 40)
        }
        let right = desktopLimit.superview == nil ? end - 10 : desktopLimit.frame.minX - 4
        deviceLabel.frame = NSRect(x: 50, y: 8, width: right - 50, height: 15)
        descriptionLabel.frame = NSRect(x: 50, y: 23, width: right - 50, height: 28)
        quieter.frame = NSRect(x: 10, y: 57, width: 24, height: 24)
        louder.frame = NSRect(x: end - 34, y: 57, width: 24, height: 24)
        let knobWidth = volumeCell.knobRect(flipped: slider.isFlipped).width
        let track = desktopTrack
        slider.frame = track.sliderFrame(knobWidth: knobWidth)
        backdrop.frame = bounds
        slider.limitAtTrailingEdge = !track.blocked.isEmpty
        backdrop.track = track
        backdrop.needsDisplay = true
    }

    private func cardReading(_ value: String, title: String, strike: Bool) {
        deviceLabel.stringValue = title
        deviceLabel.toolTip = title
        let suffix = value.hasSuffix(" dB") ? " dB" : value.hasSuffix("%") ? "%" : ""
        let label = NSMutableAttributedString(attributedString: DesktopStyle.reading(
            String(value.dropLast(suffix.count)), unit: suffix,
            size: suffix.isEmpty ? 17 : 22, unitSize: 12
        ))
        if strike {
            label.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                               range: NSRange(location: 0, length: label.length))
        }
        descriptionLabel.attributedStringValue = label
        descriptionLabel.alphaValue = strike ? 0.55 : 1
        descriptionLabel.setAccessibilityValue(strike ? "已静音，" + value : value)
        volumeCell.muted = strike
        slider.needsDisplay = true
        backdrop.needsDisplay = true
    }

    private func showCurveShortcut(_ visible: Bool) {
        if desktop {
            if case .dac(.some) = route {
                desktopLimit.show(ceiling: curve.ceilingTenths, atLimit: visible)
                if desktopLimit.superview == nil { addSubview(desktopLimit); needsLayout = true }
            } else if desktopLimit.superview != nil {
                desktopLimit.removeFromSuperview()
                needsLayout = true
            }
            return
        }
        guard visible != (curveShortcut.superview != nil) else { return }
        if visible { addSubview(curveShortcut) } else { curveShortcut.removeFromSuperview() }
        needsLayout = true
    }

    @objc private func openCurve() {
        guard curveShortcut.superview != nil || desktopLimit.superview != nil else { return }
        onOpenCurve?()
    }

    override func layout() {
        super.layout()
        if desktop { layoutCard(); return }
        let isSystem: Bool
        if case .system = route { isSystem = true } else { isSystem = false }
        mute.frame = NSRect(x: 0, y: 9, width: isSystem ? 28 : 72, height: 30)
        let start = mute.frame.maxX + 3
        let readingWidth: CGFloat = isSystem ? (systemDevice?.canAdjust == true ? 45 : 58) : 70
        let plusX = bounds.width - readingWidth - 28
        quieter.frame = NSRect(x: start, y: 9, width: 26, height: 30)
        slider.frame = NSRect(x: start + 27, y: 11, width: max(0, plusX - 28 - start), height: 26)
        louder.frame = NSRect(x: plusX, y: 9, width: 26, height: 30)
        let readingX = bounds.width - readingWidth
        let hasShortcut = curveShortcut.superview != nil
        descriptionLabel.frame = NSRect(x: readingX, y: hasShortcut ? 4 : 15, width: readingWidth, height: 18)
        if hasShortcut {
            curveShortcut.frame = NSRect(x: readingX, y: 23, width: readingWidth, height: 20)
        }
    }

    private func configureAdjustments(for next: Route) {
        guard desktop, case .dac(.some) = next else {
            slider.onAdjustment = nil
            return
        }
        slider.onAdjustment = { [weak self] adjustment in
            guard let self, self.route == next, let state = self.latestState, !state.locked,
                  let value = state.volumeTenths,
                  let target = adjustment.target(from: value, ceiling: self.curve.ceilingTenths) else { return }
            self.onVolumeChanged?(target)
        }
    }

    private func select(_ next: Route, symbol: String, title: String, detail: String) {
        if route != next {
            if desktop { configureAdjustments(for: next) }
            if slider.tracking { changedDuringDrag = true }
            quieter.cancelHold()
            louder.cancelHold()
            needsLayout = true
        }
        route = next
        let name = title + " · " + detail
        outputSymbol = symbol
        if !desktop, case .dac = next {
            mute.title = title
            mute.imagePosition = .imageLeading
        } else {
            mute.title = ""
            mute.imagePosition = .imageOnly
        }
        if slider.toolTip != name {
            slider.toolTip = name
            slider.setAccessibilityLabel(title + " " + detail + " 音量")
        }
    }

    func update(system device: SystemVolume?) {
        if systemDevice?.canAdjust != device?.canAdjust { needsLayout = true }
        systemDevice = device
        let name = device?.name ?? "无输出"
        let symbol: String
        if name.localizedCaseInsensitiveContains("airpods max") { symbol = "headphones" }
        else if name.localizedCaseInsensitiveContains("airpods") { symbol = "airpods" }
        else if name.contains("耳机") || name.localizedCaseInsensitiveContains("headphone") { symbol = "headphones" }
        else { symbol = "speaker.wave.2.fill" }
        select(.system(device?.device), symbol: symbol, title: "系统", detail: name)
        showCurveShortcut(false)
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
        if desktop {
            cardReading(text, title: "系统 · " + name, strike: false)
        } else {
            descriptionLabel.stringValue = text
        }
        let detail = canAdjust ? text : (device == nil ? "没有可用的输出设备" : "此设备不支持系统调音，请使用设备音量控制")
        descriptionLabel.toolTip = detail
        slider.setAccessibilityValue(detail)
    }

    func update(output: ADI2Output?, state: ADI2Controller.OutputState?, timedOut: Bool = false) {
        systemDevice = nil
        latestState = state
        self.timedOut = timedOut
        let symbol: String
        switch output {
        case .line: symbol = "speaker.wave.2.fill"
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
            if locked && !desktop { mute.title = "已锁定" }
            slider.setAccessibilityLabel("ADI-2 " + output.title + " 音量")
            slider.displayPosition(curve.position(tenths))
        } else {
            text = timedOut ? "检查 MIDI" : "读取中…"
            slider.displayPosition(0)
        }
        if desktop {
            let value = ready ? ADI2Volume.text(level).replacingOccurrences(of: "-", with: "−") : text
            let title = "ADI-2 DAC" + (output.map { " · " + $0.title } ?? "")
            cardReading(value, title: title + (locked ? " · 已锁定" : ""), strike: ready && muted)
        } else {
            descriptionLabel.stringValue = text
        }
        descriptionLabel.toolTip = locked ? "请在 ADI-2 上关闭 Lock Volume" : text
        slider.setAccessibilityValue(text)
    }

    private func updateMute(enabled: Bool, muted: Bool) {
        mute.isEnabled = enabled
        if desktop { backdrop.muted = muted }
        let muteLabel = muted ? "取消静音" : "静音"
        mute.image = NSImage(systemSymbolName: muted ? "speaker.slash.fill" : outputSymbol,
                             accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        mute.contentTintColor = desktop ? (muted ? DesktopStyle.red : DesktopStyle.ink)
            : (muted ? .controlAccentColor : NanoStyle.ink)
        mute.toolTip = [slider.toolTip, muteLabel].compactMap { $0 }.joined(separator: " · ")
        mute.setAccessibilityHelp(slider.toolTip)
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
