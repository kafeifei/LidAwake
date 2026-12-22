import Foundation
import IOKit

/// Model family only. Do not display the host's assigned name or serial number.
struct DesktopHardware {
    let model: String
    let specification: String

    init(product: String?, chip: String?, memory: UInt64) {
        let family = product?.components(separatedBy: " (").first
        model = family.flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
        let chipName = chip.map { $0.hasPrefix("Apple ") ? String($0.dropFirst(6)) : $0 }
        let capacity = memory > 0 ? String(format: "%.0f GB", Double(memory) / 1_073_741_824) : nil
        specification = [chipName, capacity].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static let current: DesktopHardware = {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        defer { if entry != 0 { IOObjectRelease(entry) } }
        func property(_ key: String) -> String? {
            guard entry != 0,
                  let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() else { return nil }
            guard let data = value as? Data else { return value as? String }
            return String(bytes: data.prefix { $0 != 0 }, encoding: .utf8)
        }
        return DesktopHardware(product: property("product-name"), chip: property("product-soc-name"),
                               memory: ProcessInfo.processInfo.physicalMemory)
    }()
}

/// A snapshot of the readings behind the desktop header. The badge is an
/// at-a-glance estimate, never a thermal warning or a measured sound level.
struct DesktopSummary {
    enum Condition: Int, Comparable {
        case incomplete, quiet, elevated, high

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

        var label: String {
            switch self {
            case .incomplete: return "数据不足"
            case .quiet: return "清凉安静"
            case .elevated: return "负载升高"
            case .high: return "高负载"
            }
        }

        static func temperature(_ celsius: Double?) -> Self {
            guard let celsius, (0...130).contains(celsius) else { return .incomplete }
            return celsius >= 90 ? .high : celsius >= 70 ? .elevated : .quiet
        }
    }

    let total: Double?
    let remainder: Double?
    let condition: Condition

    init(power: ChipPower, watts: Double?, thermal: ThermalSnapshot?) {
        let validTotal = watts.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        total = validTotal
        // The device and chip counters have different time bases. Never
        // invent a residual for an incomplete or inconsistent sample.
        if let validTotal, let cpu = power.cpu, let gpu = power.gpu,
           let ram = power.memory, let ane = power.ane,
           [cpu, gpu, ram, ane].allSatisfy({ $0.isFinite && $0 >= 0 }) {
            let sum = cpu + gpu + ram + ane
            remainder = sum <= validTotal ? validTotal - sum : nil
        } else {
            remainder = nil
        }
        let temperatures = [thermal?.cpu, thermal?.gpu].map { Condition.temperature($0?.average) }
        var levels = temperatures
        if let validTotal {
            levels.append(validTotal >= 200 ? .high : validTotal >= 90 ? .elevated : .quiet)
        } else {
            levels.append(.incomplete)
        }
        if let fans = thermal?.fans {
            for fan in fans {
                guard let rpm = fan.rpm, rpm >= 0 else {
                    levels.append(.incomplete)
                    continue
                }
                levels.append(rpm >= 2200 ? .high : rpm >= 1500 ? .elevated : .quiet)
            }
        } else {
            levels.append(.incomplete)
        }
        let worst = levels.max() ?? .incomplete
        condition = worst == .quiet && levels.contains(.incomplete) ? .incomplete : worst
    }
}
