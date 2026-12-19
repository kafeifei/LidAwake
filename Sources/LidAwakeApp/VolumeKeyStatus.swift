import Foundation

/// A relaunched app may register a passive tap while macOS is still applying the
/// grant. Recreate that tap once after startup, unless it already delivered a key.
/// This never toggles the preference or schedules work that can outlive a stop.
enum VolumeKeyRestoration {
    case waiting, checking(until: TimeInterval), finished

    mutating func observe(_ status: VolumeKeyStatus, at now: TimeInterval) {
        switch (self, status) {
        case (.waiting, .running(.listen)):
            self = .checking(until: now + 1)
        case (.checking, .running(.listen)):
            break
        case (_, .off), (_, .running(.filter)), (.checking, _):
            self = .finished
        default:
            break
        }
    }

    mutating func prepareForRefresh(_ tap: VolumeKeyListening, at now: TimeInterval) {
        guard case .checking(let deadline) = self, now >= deadline else { return }
        self = .finished
        if tap.runningMode == .listen { tap.stop() }
    }
}

/// The saved preference is intent. A checkmark means the current output really has a live tap.
enum VolumeKeyStatus: Equatable {
    case off
    case disconnected
    case otherOutput
    case reading
    case checkMIDI
    case needsPermission
    case failed
    case running(VolumeKeyMode)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    enum Action {
        case enable, configure, disable
    }

    var menuAction: Action {
        switch self {
        case .off: return .enable
        case .running: return .disable
        default: return .configure
        }
    }

    var title: String {
        switch self {
        case .off, .running: return "用音量键控制 ADI-2 DAC"
        case .disconnected: return "音量键 · 等待连接 ADI-2…"
        case .otherOutput: return "音量键 · 需切换声音输出…"
        case .reading: return "音量键 · 正在读取音量…"
        case .checkMIDI: return "音量键 · 检查 MIDI 连接…"
        case .needsPermission: return "音量键 · 设置输入监控…"
        case .failed: return "音量键 · 未启动，点此重试…"
        }
    }

    var detail: String {
        switch self {
        case .off:
            return "用键盘调节 ADI-2 的音量和静音。按住 ⌥⇧ 可以微调。"
        case .disconnected:
            return "请用 USB 连接 ADI-2 DAC。连接后会自动重试。"
        case .otherOutput:
            return "请在声音设置中选择 ADI-2 DAC 作为输出设备。使用其他设备时，音量键由系统处理。"
        case .reading:
            return "正在读取 ADI-2 DAC 的输出和音量，收到回复后会自动继续。"
        case .checkMIDI:
            return "没有收到 ADI-2 的音量。请检查 USB 连接，并在 DAC 上开启 MIDI Control。"
        case .needsPermission:
            return "在“隐私与安全” → “输入监控”（Input Monitoring）中打开 LidAwake。没有找到时，点“＋”添加当前应用。"
        case .failed:
            return "系统已授权，但音量键监听未能启动。请重试，或按系统提示退出并重新打开 LidAwake。"
        case .running(.listen):
            return "按键后请看屏幕下方的 ADI-2 分贝数。macOS 可能同时显示系统音量不可调。按住 ⌥⇧ 微调。"
        case .running(.filter):
            return "已接管 ADI-2 的音量键。按住 ⌥⇧ 微调。"
        }
    }

    /// No prompts from timer, startup, hot-plug, or permission-change checks.
    static func refresh(
        requested: Bool,
        connected: Bool,
        defaultOutput: Bool,
        hasLevel: Bool,
        timedOut: Bool,
        tap: VolumeKeyListening,
        access: () -> VolumeKeyAccess = VolumeKeyAccess.current
    ) -> Self {
        if !requested {
            tap.stop()
            return .off
        }
        if !connected {
            tap.stop()
            return defaultOutput ? .checkMIDI : .disconnected
        }
        if !defaultOutput {
            tap.stop()
            return .otherOutput
        }
        if !hasLevel {
            tap.stop()
            return timedOut ? .checkMIDI : .reading
        }

        let permission = access()
        if let mode = tap.runningMode, permission.allows(mode) {
            return .running(mode)
        }
        tap.stop()
        guard permission.canFilter || permission.canListen else { return .needsPermission }
        for mode in [VolumeKeyMode.filter, .listen] where permission.allows(mode) {
            if tap.start(mode) { return .running(mode) }
        }
        return .failed
    }
}
