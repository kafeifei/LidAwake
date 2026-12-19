// Run after selecting a keyboard mode. Read registration
// metadata only: no event tap, key presses, audio changes or permission prompts.
import AppKit
import IOKit.hid
import IOKit.hidsystem

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.isEmpty || arguments == ["--no-tap"] || arguments == ["--mapped"] else {
    fail("用法  swift Scripts/check-installed-volume-keys.swift [--mapped | --no-tap]")
}

let appURL = URL(fileURLWithPath: "/Applications/LidAwake.app", isDirectory: true)
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.kafeifei.LidAwake")
    .filter { !$0.isTerminated && $0.bundleURL?.standardizedFileURL == appURL }
guard apps.count == 1, let app = apps.first else {
    fail("请确认“应用程序”中安装的 lidawake 正在运行，且只有一个实例。")
}

var count: UInt32 = 0
guard CGGetEventTapList(0, nil, &count) == .success else {
    fail("无法查询系统事件过滤器。")
}
var entries = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count) + 8)
guard CGGetEventTapList(UInt32(entries.count), &entries, &count) == .success else {
    fail("无法读取系统事件过滤器。")
}
guard count <= entries.count else { fail("过滤器列表在查询时发生变化，请重试。") }
let taps = entries.prefix(Int(count)).filter { $0.tappingProcess == app.processIdentifier }
guard taps.isEmpty else {
    fail("lidawake 仍注册了 \(taps.count) 个事件过滤器。")
}
print("lidawake 没有注册全局事件过滤器（PID \(app.processIdentifier)）。")

if arguments == ["--mapped"] {
    let client = IOHIDEventSystemClientCreateSimpleClient(nil)
    let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
    let keyboards = services.filter { service in
        func property(_ key: String) -> Any? { IOHIDServiceClientCopyProperty(service, key as CFString) }
        return property(kIOHIDPrimaryUsagePageKey) as? Int == 1 &&
            property(kIOHIDPrimaryUsageKey) as? Int == 6 &&
            (property(kIOHIDProductKey) as? String)?.hasPrefix("Magic Keyboard") == true &&
            [0x4c, 0x05ac].contains(property(kIOHIDVendorIDKey) as? Int ?? -1) &&
            IOHIDServiceClientConformsTo(service, 12, 1) != 0
    }
    let expected: [[String: UInt64]] = [0xe2, 0xea, 0xe9].enumerated().map { index, usage in
        ["HIDKeyboardModifierMappingSrc": 0xc00000000 | UInt64(usage),
         "HIDKeyboardModifierMappingDst": 0x70000006d + UInt64(index)]
    }
    guard keyboards.count == 1, let keyboard = keyboards.first,
          let table = IOHIDServiceClientCopyProperty(keyboard, "UserKeyMapping" as CFString) as? [[String: UInt64]],
          table.count == expected.count, expected.allSatisfy(table.contains) else {
        fail("未找到预期的三项映射。请核对 Magic Keyboard 连接、默认输出和音量键模式。")
    }
    print("已读回 Magic Keyboard 的三项临时映射（静音、音量减、音量加）。")
}
