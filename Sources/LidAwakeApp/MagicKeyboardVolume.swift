import Carbon.HIToolbox
import Foundation
import IOKit.hid
import IOKit.hidsystem

/// Maps only consumer-page volume usages on one Magic Keyboard. There are no
/// input callbacks here. Hot keys are reserved before changing the HID table.
protocol VolumeKeyboard: AnyObject {
    var registryID: UInt64 { get }
    var mappings: [[String: UInt64]]? { get }
    func write(_ entries: [[String: UInt64]]) -> Bool
}

final class MagicKeyboard: VolumeKeyboard {
    let registryID: UInt64
    private let service: IOHIDServiceClient
    // Keep the simple client alive while using the service.
    private let client: IOHIDEventSystemClient
    private static let mappingKey = "UserKeyMapping" as CFString

    private init?(client: IOHIDEventSystemClient, service: IOHIDServiceClient) {
        func property(_ key: String) -> Any? { IOHIDServiceClientCopyProperty(service, key as CFString) }
        guard property(kIOHIDPrimaryUsagePageKey) as? Int == 1,
              property(kIOHIDPrimaryUsageKey) as? Int == 6,
              IOHIDServiceClientConformsTo(service, 12, 1) != 0,
              let vendor = property(kIOHIDVendorIDKey) as? Int, [0x4c, 0x05ac].contains(vendor),
              let name = property(kIOHIDProductKey) as? String, name.hasPrefix("Magic Keyboard"),
              let identifier = IOHIDServiceClientGetRegistryID(service) as? NSNumber else { return nil }
        self.client = client
        self.service = service
        registryID = identifier.uint64Value
    }

    static func connected() -> [MagicKeyboard] {
        let client = IOHIDEventSystemClientCreateSimpleClient(nil)
        let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
        return services.compactMap { MagicKeyboard(client: client, service: $0) }
    }

    var mappings: [[String: UInt64]]? {
        guard let table = IOHIDServiceClientCopyProperty(service, Self.mappingKey) else { return [] }
        return table as? [[String: UInt64]]
    }

    func write(_ entries: [[String: UInt64]]) -> Bool {
        IOHIDServiceClientSetProperty(service, Self.mappingKey, entries as NSArray)
    }
}

protocol VolumeMappingGuard: AnyObject {
    var alive: Bool { get }
    func disarm()
}

/// An unprivileged copy of this executable waits on a pipe. It never installs
/// mappings. If the app dies, closing the pipe gives it one cleanup task.
final class MappingCleanup: VolumeMappingGuard {
    static let flag = "--cleanup-volume-mapping"
    private let process = Process()
    private let pipe = Pipe()

    init?(_ id: UInt64) {
        guard let executable = Bundle.main.executableURL else { return nil }
        process.executableURL = executable
        process.arguments = [Self.flag]
        process.standardInput = pipe
        let writer = pipe.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { return nil }
        do {
            try writer.write(contentsOf: withUnsafeBytes(of: id) { Data($0) })
            try process.run()
        } catch { return nil }
    }

    var alive: Bool { process.isRunning }

    func disarm() {
        // A clean release sends a byte. Only EOF without that byte arms cleanup.
        try? pipe.fileHandleForWriting.write(contentsOf: Data([1]))
        try? pipe.fileHandleForWriting.close()
    }

    static func run() -> Never {
        var info = stat()
        guard CommandLine.arguments.count == 2, fstat(STDIN_FILENO, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFIFO else { exit(EXIT_FAILURE) }
        let data = FileHandle.standardInput.readData(ofLength: MemoryLayout<UInt64>.size)
        guard data.count == MemoryLayout<UInt64>.size else { exit(EXIT_FAILURE) }
        let id = data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        guard FileHandle.standardInput.readData(ofLength: 1).isEmpty,
              let keyboard = MagicKeyboard.connected().first(where: { $0.registryID == id }) else { exit(EXIT_SUCCESS) }
        exit(MappedVolumeKeys.removeOwnedRows(from: keyboard) ? EXIT_SUCCESS : EXIT_FAILURE)
    }
}

final class MappedVolumeKeys: VolumeKeyListening {
    static let signature: OSType = 0x4C414D4B // LAMK
    static let rows = [0xE2, 0xEA, 0xE9].enumerated().map { offset, usage in
        ["HIDKeyboardModifierMappingSrc": (UInt64(12) << 32) | UInt64(usage),
         "HIDKeyboardModifierMappingDst": (UInt64(7) << 32) | UInt64(0x6D + offset)]
    }
    static let bindings: [VolumeShortcuts.Binding] = [
        .init(key: .mute, code: kVK_F18, fine: false, modifiers: 0),
        .init(key: .down, code: kVK_F19, fine: false, modifiers: 0),
        .init(key: .up, code: kVK_F20, fine: false, modifiers: 0),
        .init(key: .down, code: kVK_F19, fine: true, modifiers: UInt32(optionKey | shiftKey)),
        .init(key: .up, code: kVK_F20, fine: true, modifiers: UInt32(optionKey | shiftKey)),
    ]
    private let keyboards: () -> [VolumeKeyboard]
    private let reserve: VolumeKeyListening
    private let protect: (UInt64) -> VolumeMappingGuard?
    private var keyboard: VolumeKeyboard?
    private var cleanup: VolumeMappingGuard?
    private var blocked = false
    private(set) var failure: String?
    var onPress: ((VolumeShortcuts.Binding) -> Void)?
    var onRelease: ((VolumeShortcuts.Binding) -> Void)?

    convenience init() {
        let hotKeys = VolumeShortcuts(keys: Self.bindings, ownerID: Self.signature)
        self.init(keyboards: { MagicKeyboard.connected() }, reserve: hotKeys, protect: MappingCleanup.init)
        hotKeys.onPress = { [weak self] binding in
            guard let self, self.isRunning else { return }
            self.onPress?(binding)
        }
        // Always forward release, even if the keyboard vanished in between.
        hotKeys.onRelease = { [weak self] binding in self?.onRelease?(binding) }
    }

    init(keyboards: @escaping () -> [VolumeKeyboard], reserve: VolumeKeyListening,
         protect: @escaping (UInt64) -> VolumeMappingGuard?) {
        self.keyboards = keyboards
        self.reserve = reserve
        self.protect = protect
    }

    var isRunning: Bool {
        guard reserve.isRunning, cleanup?.alive == true, let table = keyboard?.mappings else { return false }
        return table.count == Self.rows.count && Self.rows.allSatisfy(table.contains)
    }

    @discardableResult
    func start() -> Bool {
        if isRunning { return true }
        guard !blocked else { return false }
        if let oldKeyboard = keyboard {
            let connected = keyboards().contains { $0.registryID == oldKeyboard.registryID }
            stop()
            guard keyboard == nil else { return false }
            if connected { return fail("映射已变化。为避免和其他工具冲突，已暂停接管。") }
        }
        let candidates = keyboards()
        guard !candidates.isEmpty else {
            failure = "未找到 Magic Keyboard。连接后会自动重试。"
            return false
        }
        guard candidates.count == 1, let candidate = candidates.first else {
            return fail("检测到多把 Magic Keyboard，请只连接一把再试。")
        }
        guard candidate.mappings == [] else { return fail("键盘已有自定义映射，已保留原设置。") }
        guard reserve.start(), reserve.isRunning else { return fail("F18、F19 或 F20 已被占用。") }
        guard let guardProcess = protect(candidate.registryID), guardProcess.alive else {
            return fail("无法启动键位恢复保护。")
        }
        cleanup = guardProcess
        guard candidate.mappings == [] else { return fail("键盘映射已变化，未写入新设置。") }
        keyboard = candidate
        guard candidate.write(Self.rows), isRunning else { return fail("系统未接受临时映射。") }
        failure = nil
        return true
    }

    private func fail(_ message: String) -> Bool {
        stop()
        blocked = true
        if keyboard == nil { failure = message }
        return false
    }

    static func removeOwnedRows(from keyboard: VolumeKeyboard) -> Bool {
        guard let current = keyboard.mappings else { return false }
        let remaining = current.filter { !rows.contains($0) }
        if remaining.count == current.count { return true }
        return keyboard.write(remaining) && keyboard.mappings == remaining
    }

    func stop() {
        if let keyboard, !Self.removeOwnedRows(from: keyboard) {
            failure = "键位未能还原。请重新连接 Magic Keyboard。"
        } else {
            cleanup?.disarm()
            cleanup = nil
            keyboard = nil
        }
        reserve.stop()
        blocked = false
    }

    deinit { stop() }
}
