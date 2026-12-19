// Adapted from OSX Stats Nano 1.0.15 (hefeicoder), Sources/Monitors.
// See THIRD_PARTY_NOTICES.md for the MIT license.
import Darwin
import Foundation
import IOKit

final class CPUMonitor {
    typealias Ticks = (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)
    private let host = mach_host_self()
    private var previous: Ticks?

    deinit { mach_port_deallocate(mach_task_self_, host) }

    func reset() { previous = nil }

    func currentUsage() -> Double? {
        // Aggregate ticks avoid allocating a per-processor array on every sample.
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(CPU_STATE_MAX)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        return usage(for: result == KERN_SUCCESS ? info.cpu_ticks : nil)
    }

    func usage(for ticks: Ticks?) -> Double? {
        // A failed read or a wrapped counter starts a new sampling window.
        defer { previous = ticks }
        guard let ticks, let previous,
              ticks.user >= previous.user, ticks.system >= previous.system,
              ticks.nice >= previous.nice, ticks.idle >= previous.idle else { return nil }
        let active = Double(ticks.user - previous.user)
            + Double(ticks.system - previous.system)
            + Double(ticks.nice - previous.nice)
        let total = active + Double(ticks.idle - previous.idle)
        return total > 0 ? 100 * active / total : nil
    }
}

/// XNU exposes the current dispatch pressure level even if the app started
/// after the last pressure notification. Do not infer it from bytes in use.
enum MemoryPressure: Equatable {
    case normal, warning, critical, unknown

    init(level: UInt32) {
        switch UInt(level) {
        case DispatchSource.MemoryPressureEvent.normal.rawValue: self = .normal
        case DispatchSource.MemoryPressureEvent.warning.rawValue: self = .warning
        case DispatchSource.MemoryPressureEvent.critical.rawValue: self = .critical
        default: self = .unknown
        }
    }

    static func current() -> Self {
        var level: UInt32 = 0
        var size = MemoryLayout.size(ofValue: level)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0,
              size == MemoryLayout<UInt32>.size else { return .unknown }
        return Self(level: level)
    }
}

struct MemoryStats: Equatable {
    let totalBytes: UInt64
    let usedBytes: UInt64
    var pressure: MemoryPressure = .unknown

    var percentage: Double { totalBytes > 0 ? 100 * Double(usedBytes) / Double(totalBytes) : 0 }
    var usedGB: Double { Double(usedBytes) / 1_073_741_824 }
    var totalGB: Double { Double(totalBytes) / 1_073_741_824 }
}

final class MemoryMonitor {
    private let host = mach_host_self()
    private let totalBytes = ProcessInfo.processInfo.physicalMemory

    deinit { mach_port_deallocate(mach_task_self_, host) }

    func currentUsage() -> MemoryStats? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, totalBytes > 0 else { return nil }
        let usedBytes = Self.usedPages(stats) * UInt64(vm_kernel_page_size)
        return MemoryStats(totalBytes: totalBytes, usedBytes: min(usedBytes, totalBytes),
                           pressure: .current())
    }

    static func usedPages(_ stats: vm_statistics64_data_t) -> UInt64 {
        // Approximate Activity Monitor's app + wired + compressed memory, excluding file cache.
        let app = max(0, Int64(stats.internal_page_count) - Int64(stats.purgeable_count))
        return UInt64(app) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
    }
}

final class GPUMonitor {
    func currentUsage() -> Double? {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }

        var highest: Double?
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }
            guard let stats = IORegistryEntrySearchCFProperty(
                entry, kIOServicePlane, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0
            ) as? [String: Any], let value = Self.utilization(in: stats) else { continue }
            highest = max(highest ?? 0, value)
        }
        return highest
    }

    static func utilization(in stats: [String: Any]) -> Double? {
        for key in ["Device Utilization %", "GPU Activity(%)"] {
            if let value = (stats[key] as? NSNumber)?.doubleValue, (0...100).contains(value) {
                return value
            }
        }
        return nil
    }
}
