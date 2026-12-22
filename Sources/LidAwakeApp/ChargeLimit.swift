import AppKit
import Darwin
import Foundation
import ObjectiveC.runtime

enum ChargeLimitControllerError: LocalizedError {
    case unavailable
    case system(NSError)
    case rejected(Int)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "此 Mac 不支持充电上限"
        case .system(let error):
            return error.localizedDescription
        case .rejected(let value):
            return "系统拒绝将充电上限设为 \(value)%"
        }
    }
}

final class ChargeLimitController {
    private typealias AllocateMethod = @convention(c) (
        AnyObject,
        Selector
    ) -> Unmanaged<AnyObject>
    private typealias InitWithNameMethod = @convention(c) (
        AnyObject,
        Selector,
        AnyObject
    ) -> Unmanaged<AnyObject>
    // Objective-C NSError ** parameters are autoreleasing, not pointers to Swift strong storage.
    private typealias UInt8ErrorMethod = @convention(c) (
        AnyObject,
        Selector,
        AutoreleasingUnsafeMutablePointer<NSError?>?
    ) -> UInt8
    private typealias ObjectErrorMethod = @convention(c) (
        AnyObject,
        Selector,
        AutoreleasingUnsafeMutablePointer<NSError?>?
    ) -> Unmanaged<AnyObject>?
    private typealias SetLimitMethod = @convention(c) (
        AnyObject,
        Selector,
        UInt8,
        AutoreleasingUnsafeMutablePointer<NSError?>?
    ) -> Bool

    private static let frameworkPath = "/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI"
    private static let minimumSystemVersion = OperatingSystemVersion(
        majorVersion: 26,
        minorVersion: 4,
        patchVersion: 0
    )

    private let clientClass: AnyClass
    private let client: AnyObject

    convenience init?() {
        #if arch(arm64)
        // Desktop Macs have no charge limit. Do not load PowerUI just to ask an unsupported client.
        guard BatteryReader.hasInternalBattery,
              ProcessInfo.processInfo.isOperatingSystemAtLeast(Self.minimumSystemVersion) else {
            return nil
        }
        guard dlopen(Self.frameworkPath, RTLD_LAZY) != nil,
              let clientClass = NSClassFromString("PowerUISmartChargeClient") else {
            return nil
        }
        self.init(clientClass: clientClass)
        #else
        return nil
        #endif
    }

    // Keep the runtime bridge injectable so its NSError ownership can be tested without PowerUI.
    init?(clientClass: AnyClass) {
        guard let allocator = class_getClassMethod(clientClass, NSSelectorFromString("alloc")),
              let initializer = class_getInstanceMethod(
                clientClass,
                NSSelectorFromString("initWithClientName:")
              ),
              Self.hasTypeEncoding(allocator, "@16@0:8"),
              Self.hasTypeEncoding(initializer, "@24@0:8@16") else {
            return nil
        }

        let allocate = unsafeBitCast(
            method_getImplementation(allocator),
            to: AllocateMethod.self
        )
        let initialize = unsafeBitCast(
            method_getImplementation(initializer),
            to: InitWithNameMethod.self
        )
        let allocatedClient = allocate(
            clientClass as AnyObject,
            NSSelectorFromString("alloc")
        ).takeUnretainedValue()
        self.clientClass = clientClass
        self.client = initialize(
            allocatedClient,
            NSSelectorFromString("initWithClientName:"),
            "com.kafeifei.LidAwake" as NSString
        ).takeRetainedValue()
    }

    func availableLimits() throws -> [Int] {
        let selector = NSSelectorFromString("availableChargeLimitsWithError:")
        let implementation: ObjectErrorMethod = try method(
            selector,
            encoding: "@24@0:8^@16",
            as: ObjectErrorMethod.self
        )
        var errorObject: NSError?
        let object = implementation(client, selector, &errorObject)?.takeUnretainedValue()
        try throwIfNeeded(errorObject)
        guard let values = object as? [NSNumber], !values.isEmpty else {
            throw ChargeLimitControllerError.unavailable
        }
        return values.map(\.intValue).sorted()
    }

    func currentLimit() throws -> Int {
        let selector = NSSelectorFromString("getMCLLimitWithError:")
        let implementation: UInt8ErrorMethod = try method(
            selector,
            encoding: "C24@0:8^@16",
            as: UInt8ErrorMethod.self
        )
        var errorObject: NSError?
        let value = implementation(client, selector, &errorObject)
        try throwIfNeeded(errorObject)
        guard value > 0 else { throw ChargeLimitControllerError.unavailable }
        return Int(value)
    }

    func setLimit(_ value: Int) throws {
        let available = try availableLimits()
        guard available.contains(value), let limit = UInt8(exactly: value) else {
            throw ChargeLimitControllerError.rejected(value)
        }

        let selector = NSSelectorFromString("setMCLLimit:error:")
        let implementation: SetLimitMethod = try method(
            selector,
            encoding: "B28@0:8C16^@20",
            as: SetLimitMethod.self
        )
        var errorObject: NSError?
        let succeeded = implementation(client, selector, limit, &errorObject)
        try throwIfNeeded(errorObject)
        guard succeeded else { throw ChargeLimitControllerError.rejected(value) }

        let verified = try currentLimit()
        guard verified == value else { throw ChargeLimitControllerError.rejected(value) }
    }

    private func method<T>(_ selector: Selector, encoding: String, as type: T.Type) throws -> T {
        guard let method = class_getInstanceMethod(clientClass, selector),
              Self.hasTypeEncoding(method, encoding) else {
            throw ChargeLimitControllerError.unavailable
        }
        return unsafeBitCast(method_getImplementation(method), to: type)
    }

    private static func hasTypeEncoding(_ method: Method, _ expected: String) -> Bool {
        guard let encoding = method_getTypeEncoding(method) else { return false }
        return String(cString: encoding) == expected
    }

    private func throwIfNeeded(_ error: NSError?) throws {
        if let error {
            throw ChargeLimitControllerError.system(error)
        }
    }
}

final class ChargeLimitView: NSView {
    private let controller: ChargeLimitController
    private let picker = NSButton()
    private let options = NSMenu(title: "充电上限")
    private let limits: [Int]
    private var lastConfirmedLimit: Int?
    var onLimitChanged: ((Int) -> Void)?
    var onShowMenu: ((NSMenu, NSButton) -> Void)?

    init(controller: ChargeLimitController, limits: [Int]) {
        self.controller = controller
        self.limits = limits
        super.init(frame: NSRect(x: 0, y: 0, width: 94, height: 28))
        picker.frame = bounds
        picker.isBordered = false
        picker.contentTintColor = NanoStyle.ink
        picker.controlSize = .small
        picker.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        picker.imageHugsTitle = true
        picker.imagePosition = .imageTrailing
        picker.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .medium))
        picker.target = self
        picker.action = #selector(showLimitMenu)
        picker.setAccessibilityLabel("充电上限")
        addSubview(picker)
        options.addItem(withTitle: "充电上限", action: nil, keyEquivalent: "")
        for limit in limits {
            let item = options.addItem(withTitle: "\(limit)%", action: #selector(commitLimit(_:)), keyEquivalent: "")
            item.tag = limit
            item.target = self
        }
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let pill = NanoGauge.capsule(bounds.insetBy(dx: 0.5, dy: 0.5))
        NSColor.white.withAlphaComponent(dark ? 0.09 : 0.55).setFill()
        pill.fill()
        NanoStyle.rim.withAlphaComponent(0.55).setStroke()
        pill.lineWidth = NanoStyle.hairline(in: self)
        pill.stroke()
    }

    private func display(_ value: Int) {
        picker.title = "上限 \(value)%"
        picker.setAccessibilityValue("\(value)%")
        picker.toolTip = "充电上限 \(value)%，点击更改"
        picker.isEnabled = true
    }

    func refresh() {
        do {
            let value = try controller.currentLimit()
            guard limits.contains(value) else { throw ChargeLimitControllerError.unavailable }
            lastConfirmedLimit = value
            display(value)
            onLimitChanged?(value)
        } catch {
            picker.title = "读取失败"
            picker.setAccessibilityValue("读取失败")
            picker.isEnabled = false
            picker.toolTip = error.localizedDescription
        }
    }

    @objc private func showLimitMenu() {
        guard picker.isEnabled else { return }
        for item in options.items where item.action != nil {
            item.state = item.tag == lastConfirmedLimit ? .on : .off
        }
        onShowMenu?(options, picker)
    }

    @objc private func commitLimit(_ sender: NSMenuItem) {
        let requested = sender.tag
        guard picker.isEnabled, limits.contains(requested), let confirmed = lastConfirmedLimit else { return }
        if requested == confirmed {
            display(confirmed)
            return
        }
        do {
            try controller.setLimit(requested)
            refresh()
        } catch {
            picker.title = "⚠ \(confirmed)%"
            picker.setAccessibilityValue("设置失败，原上限 \(confirmed)%")
            picker.toolTip = "充电上限设置失败 · " + error.localizedDescription
        }
    }
}
