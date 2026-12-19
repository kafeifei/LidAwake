import AppKit

/// Keep the guide open while the user is in System Settings. The normal one-second
/// refresh drives the same status in this window and in the menu.
final class VolumeKeySetup: NSWindowController {
    enum Action {
        case inputMonitoring, sound, reconnect, retry, relaunch, disable, done
    }

    var onAction: ((Action) -> Void)?

    private let icon = NSImageView()
    private let heading = NSTextField(labelWithString: "")
    private let body = NSTextField(wrappingLabelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let disable = NSButton(title: "仅用菜单", target: nil, action: nil)
    private let reveal = NSButton(title: "在访达中显示应用", target: nil, action: nil)
    private let relaunch = NSButton(title: "已允许但没有生效？重新打开 LidAwake", target: nil, action: nil)
    private var current: VolumeKeyStatus?
    private var primaryAction = Action.done
    private var openedSettings = false

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 442, height: 236),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window.title = "ADI-2 DAC 音量键"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        let content = NSView()
        window.contentView = content
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        body.font = .systemFont(ofSize: 13)
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        for label in [body, hint] {
            label.preferredMaxLayoutWidth = 342
            label.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        for button in [primary, disable, reveal, relaunch] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = #selector(clicked(_:))
        }
        primary.keyEquivalent = "\r"
        disable.toolTip = "关闭音量键，保留菜单中的音量控制"
        for link in [reveal, relaunch] {
            link.bezelStyle = .inline
            link.isBordered = false
            link.font = .systemFont(ofSize: 12)
            link.contentTintColor = .linkColor
        }
        reveal.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        reveal.imagePosition = .imageLeading
        reveal.toolTip = "找到正在运行的 LidAwake，可将它拖入输入监控列表"
        let text = NSStackView(views: [heading, body, hint, relaunch])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 10
        let actions = NSStackView(views: [disable, primary])
        actions.spacing = 8
        let divider = NSBox()
        divider.boxType = .separator
        for view in [icon, text, actions, divider, reveal] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: 442),
            icon.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            icon.centerYAnchor.constraint(equalTo: heading.centerYAnchor, constant: 4),
            icon.widthAnchor.constraint(equalToConstant: 40),
            icon.heightAnchor.constraint(equalToConstant: 40),
            text.topAnchor.constraint(equalTo: content.topAnchor, constant: 23),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 14),
            text.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            divider.topAnchor.constraint(equalTo: text.bottomAnchor, constant: 22),
            divider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            actions.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 16),
            actions.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            actions.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            reveal.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            reveal.centerYAnchor.constraint(equalTo: actions.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func present(_ status: VolumeKeyStatus) {
        let wasVisible = window?.isVisible == true
        update(status)
        if !wasVisible { window?.center() }
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func update(_ status: VolumeKeyStatus) {
        guard current != status else { return }
        current = status
        body.stringValue = status.detail
        reveal.isHidden = status != .needsPermission
        relaunch.isHidden = !(status == .failed || (status == .needsPermission && openedSettings))
        disable.isHidden = status.isRunning || status == .off
        hint.stringValue = "连接后会自动重试。你也可以选择“仅用菜单”关闭音量键。"
        var symbol = "hifispeaker"
        icon.contentTintColor = .controlAccentColor
        switch status {
        case .needsPermission:
            symbol = "keyboard"
            heading.stringValue = "允许 LidAwake 读取音量键"
            hint.stringValue = "此权限可读取键盘输入。LidAwake 只处理音量加减和静音，不记录按键。无需允许控制其他应用。"
            setPrimary("打开输入监控…", .inputMonitoring)
        case .otherOutput:
            symbol = "speaker.wave.2"
            heading.stringValue = "将声音输出切到 ADI-2 DAC"
            hint.stringValue = "切回 ADI-2 后会自动启用音量键。"
            setPrimary("打开声音设置…", .sound)
        case .disconnected, .reading, .checkMIDI:
            heading.stringValue = status == .reading ? "正在连接 ADI-2 DAC" : "检查 ADI-2 DAC 连接"
            setPrimary("重新连接", .reconnect)
        case .failed:
            symbol = "exclamationmark.triangle"
            icon.contentTintColor = .systemOrange
            heading.stringValue = "音量键监听未能启动"
            hint.stringValue = "可以先用菜单中的减号、加号和静音按钮。"
            setPrimary("重新尝试", .retry)
        case .running:
            openedSettings = false
            symbol = "checkmark.circle.fill"
            icon.contentTintColor = .systemGreen
            heading.stringValue = "音量键已启用"
            hint.stringValue = "按一下音量减小键，屏幕上会显示 ADI-2 的音量。"
            setPrimary("完成", .done)
        case .off:
            openedSettings = false
            window?.orderOut(nil)
            return
        }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 29, weight: .medium))
        sizeToFit()
    }

    func showFailure(_ message: String) {
        hint.stringValue = message
        sizeToFit()
    }

    private func sizeToFit() {
        if let content = window?.contentView {
            content.layoutSubtreeIfNeeded()
            window?.setContentSize(content.fittingSize)
        }
    }

    private func setPrimary(_ title: String, _ action: Action) {
        primary.title = title
        primaryAction = action
    }

    @objc private func clicked(_ sender: NSButton) {
        if sender === reveal {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        } else if sender === relaunch {
            onAction?(.relaunch)
        } else if sender === disable {
            onAction?(.disable)
        } else {
            if primaryAction == .inputMonitoring {
                openedSettings = true
                relaunch.isHidden = false
                sizeToFit()
            }
            onAction?(primaryAction)
        }
    }
}
