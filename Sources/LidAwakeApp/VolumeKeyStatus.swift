import Foundation

/// A saved choice describes what the user wants. Only a live registration counts as running.
enum VolumeKeyStatus: Equatable {
    case off
    case disconnected
    case otherOutput
    case reading
    case checkMIDI
    case shortcutsRunning
    case shortcutConflict
    case mappingRunning
    case mappingUnavailable(String)
    case mappingPaused

    var isRunning: Bool { self == .shortcutsRunning || self == .mappingRunning }

    var problem: String? {
        switch self {
        case .mappingUnavailable(let reason): return reason
        case .shortcutConflict: return "组合键已被占用。"
        case .checkMIDI: return "请检查 ADI-2 的 USB 连接和 MIDI Control 设置。"
        case .otherOutput: return "切回 ADI-2 输出后自动启用。"
        default: return nil
        }
    }

    /// Register only while the selected route has a current device reading.
    static func refresh(
        mode: VolumeKeyMode,
        connected: Bool,
        defaultOutput: Bool,
        hasLevel: Bool,
        timedOut: Bool,
        shortcuts: VolumeKeyListening,
        mapped: MappedVolumeKeys,
        mappingPaused: Bool = false
    ) -> Self {
        if mode != .shortcuts { shortcuts.stop() }
        if mode != .mappedKeys { mapped.stop() }
        let listener: VolumeKeyListening
        switch mode {
        case .menu: return .off
        case .shortcuts: listener = shortcuts
        case .mappedKeys:
            if mappingPaused { mapped.stop(); return .mappingPaused }
            listener = mapped
        }
        if !connected {
            listener.stop()
            return defaultOutput ? .checkMIDI : .disconnected
        }
        if !defaultOutput {
            listener.stop()
            return .otherOutput
        }
        if !hasLevel {
            listener.stop()
            return timedOut ? .checkMIDI : .reading
        }

        if mode == .mappedKeys {
            if mapped.start() { return .mappingRunning }
            return .mappingUnavailable(mapped.failure ?? "未能启用临时映射。")
        }
        if shortcuts.isRunning { return .shortcutsRunning }
        return shortcuts.start() && shortcuts.isRunning ? .shortcutsRunning : .shortcutConflict
    }
}
