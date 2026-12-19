import AppKit
import LidAwakeCore

/// Hold off on device echoes only while dragging this slider. A click on a
/// different control must still move the thumb to the newly reported level.
private final class ADI2Slider: NSSlider {
    private var tracking = false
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
        if let pendingPosition {
            doubleValue = pendingPosition
            self.pendingPosition = nil
        }
    }
}

/// Direct DAC controls stay usable without any keyboard permission.
final class ADI2VolumeView: NSView {
    private let titleLabel = NSTextField(labelWithString: "ADI-2 DAC")
    private let descriptionLabel = NSTextField(labelWithString: "正在读取…")
    private let mute = NSButton()
    private let quieter = NSButton()
    private let louder = NSButton()
    private let slider = ADI2Slider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    var onVolumeChanged: ((Int) -> Void)?
    var onButton: ((VolumeKey) -> Void)?
    var curve = ADI2VolumeCurve.standard

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 278, height: 72))
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        descriptionLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        descriptionLabel.textColor = .secondaryLabelColor
        descriptionLabel.alignment = .right
        descriptionLabel.lineBreakMode = .byTruncatingTail

        configure(mute, symbol: "speaker.wave.2.fill", label: "静音")
        configure(quieter, symbol: "minus", label: "降低音量")
        configure(louder, symbol: "plus", label: "提高音量")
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
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = #selector(buttonPressed(_:))
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        titleLabel.frame = NSRect(x: 14, y: 8, width: 78, height: 19)
        descriptionLabel.frame = NSRect(x: 94, y: 9, width: bounds.width - 108, height: 18)
        mute.frame = NSRect(x: 9, y: 31, width: 30, height: 30)
        quieter.frame = NSRect(x: 41, y: 31, width: 26, height: 30)
        slider.frame = NSRect(x: 69, y: 32, width: bounds.width - 108, height: 28)
        louder.frame = NSRect(x: bounds.width - 36, y: 31, width: 26, height: 30)
    }

    func update(output: ADI2Output?, state: ADI2Controller.OutputState?, timedOut: Bool = false) {
        let ready = output != nil && state?.volumeTenths != nil
        let muted = state?.muted == true
        let locked = state?.locked == true
        let canAdjust = ready && !locked
        mute.isEnabled = ready
        quieter.isEnabled = canAdjust && (state?.volumeTenths ?? 0) > ADI2Volume.minimumTenths
        louder.isEnabled = canAdjust && (state?.volumeTenths ?? 0) < curve.ceilingTenths
        slider.isEnabled = canAdjust
        let muteLabel = muted ? "取消静音" : "静音"
        mute.image = NSImage(systemSymbolName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                             accessibilityDescription: muteLabel)
        mute.contentTintColor = muted ? .controlAccentColor : .labelColor
        mute.toolTip = muteLabel
        mute.setAccessibilityLabel(muteLabel)

        let text: String
        if let output, let tenths = state?.volumeTenths {
            let level = muted ? "已静音" : ADI2Volume.text(tenths)
            text = output.title + " · " + level + (locked ? " · 锁定" : "")
            slider.displayPosition(curve.position(tenths))
        } else {
            text = timedOut ? "未收到音量 · 检查 MIDI" : "正在读取…"
            slider.displayPosition(0)
        }
        descriptionLabel.stringValue = text
        descriptionLabel.toolTip = locked ? "请在 ADI-2 上关闭 Lock Volume" : text
        slider.setAccessibilityValue(text)
    }

    @objc private func buttonPressed(_ sender: NSButton) {
        onButton?(sender === mute ? .mute : sender === louder ? .up : .down)
    }

    @objc private func sliderMoved() {
        let decibels = curve.decibels(atPosition: slider.doubleValue)
        onVolumeChanged?(min(ADI2Volume.snappedToHalfDecibel(decibels), curve.ceilingTenths))
    }
}

/// The DAC readout has to stay visible alongside the system's "volume unavailable" banner.
/// Every press redraws it synchronously and restarts the hide timer, so it tracks held keys.
final class VolumeHUD {
    private static let displayDuration: TimeInterval = 1.2
    private static let fadeDuration: TimeInterval = 0.25

    private let panel: NSPanel
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let levelBar = LevelBarView()
    private let noticeTitle = NSTextField(labelWithString: "")
    private let noticeDetail = NSTextField(labelWithString: "")
    private var hideTimer: Timer?
    /// Bumped on every show so a fade that already started cannot hide a newer display.
    private var generation = 0
    weak var menuView: NSView?

    init() {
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
        titleLabel.textColor = .secondaryLabelColor
        valueLabel.frame = NSRect(x: 146, y: 38, width: 80, height: 20)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        valueLabel.alignment = .right
        levelBar.frame = NSRect(x: 54, y: 18, width: 172, height: 6)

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
        present(notice: false)
    }

    func showNotice(title: String, detail: String, success: Bool) {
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

        let shownGeneration = generation
        let timer = Timer(timeInterval: notice ? 3.5 : Self.displayDuration, repeats: false) { [weak self] _ in
            self?.fadeOut(ifStill: shownGeneration)
        }
        hideTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func fadeOut(ifStill shownGeneration: Int) {
        guard shownGeneration == generation else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fadeDuration
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, shownGeneration == self.generation else { return }
            self.panel.orderOut(nil)
        })
    }

    private func position() {
        let menu = menuView?.window.flatMap { $0.isVisible ? $0 : nil }
        let mouse = NSEvent.mouseLocation
        let screen = menu?.screen ?? NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        panel.setFrameOrigin(Self.placement(size: panel.frame.size, in: visible, avoiding: menu?.frame).origin)
    }

    /// Menus are above a status-level panel. Never rely on orderFront to clear one.
    static func placement(size: NSSize, in screen: NSRect, avoiding menu: NSRect?) -> NSRect {
        let margin: CGFloat = 12
        let y = screen.minY + max(0, (screen.height - size.height) * 0.12)
        let frame = NSRect(origin: NSPoint(x: (screen.midX - size.width / 2).rounded(), y: y.rounded()), size: size)
        guard let menu, frame.intersects(menu.insetBy(dx: -margin, dy: -margin)) else { return frame }
        let candidates = [
            NSPoint(x: frame.minX, y: menu.minY - size.height - margin),
            NSPoint(x: menu.minX - size.width - margin, y: frame.minY),
            NSPoint(x: menu.maxX + margin, y: frame.minY),
        ]
        return candidates.map { NSRect(origin: $0, size: size) }.first { screen.contains($0) } ?? frame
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
