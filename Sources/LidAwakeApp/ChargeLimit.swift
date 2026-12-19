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
    private let titleLabel = NSTextField(labelWithString: "充电上限")
    private let limits: [Int]
    private let control: NSSegmentedControl
    private var lastConfirmedLimit: Int?
    var onLimitChanged: ((Int) -> Void)?

    init(controller: ChargeLimitController, limits: [Int]) {
        self.controller = controller
        self.limits = limits
        control = NSSegmentedControl(labels: limits.map { "\($0)%" }, trackingMode: .selectOne,
                                     target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: 294, height: 28))
        titleLabel.font = .systemFont(ofSize: 12)
        titleLabel.frame = NSRect(x: 5, y: 5, width: 71, height: 18)
        addSubview(titleLabel)
        control.controlSize = .small
        control.font = .systemFont(ofSize: 11.5, weight: .medium)
        control.segmentDistribution = .fillEqually
        control.target = self
        control.action = #selector(commitLimit)
        control.setAccessibilityLabel("充电上限")
        control.frame = NSRect(x: 79, y: 1, width: 212, height: 26)
        addSubview(control)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    func refresh() {
        do {
            let value = try controller.currentLimit()
            guard let index = limits.firstIndex(of: value) else { throw ChargeLimitControllerError.unavailable }
            lastConfirmedLimit = value
            control.selectedSegment = index
            control.isEnabled = true
            control.toolTip = "Mac 将充电至 \(value)% 上限。"
            titleLabel.stringValue = "充电上限"
            onLimitChanged?(value)
        } catch {
            control.isEnabled = false
            control.toolTip = error.localizedDescription
            titleLabel.stringValue = "读取失败"
        }
    }

    @objc private func commitLimit() {
        guard limits.indices.contains(control.selectedSegment) else { return }
        let requested = limits[control.selectedSegment]
        do {
            try controller.setLimit(requested)
            refresh()
        } catch {
            control.selectedSegment = lastConfirmedLimit.flatMap { limits.firstIndex(of: $0) } ?? -1
            titleLabel.stringValue = "设置失败"
            control.toolTip = error.localizedDescription
        }
    }
}
