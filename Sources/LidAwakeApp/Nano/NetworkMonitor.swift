// Adapted from OSX Stats Nano's NetworkMonitor (MIT). See THIRD_PARTY_NOTICES.md.
import Darwin
import Foundation
import SystemConfiguration

struct NetworkThroughput: Equatable {
    let bytesInPerSec: UInt64
    let bytesOutPerSec: UInt64

    var formattedIn: String { Self.format(bytesPerSec: bytesInPerSec) }
    var formattedOut: String { Self.format(bytesPerSec: bytesOutPerSec) }

    static func format(bytesPerSec: UInt64) -> String {
        let kb = Double(bytesPerSec) / 1024
        if kb < 1024 { return String(format: "%.0f KB/s", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: "%.1f MB/s", mb) }
        return String(format: "%.1f GB/s", mb / 1024)
    }
}

final class NetworkMonitor {
    struct Counters {
        let index: UInt32
        let received: UInt64
        let sent: UInt64
    }

    private static let keys = [kSCEntNetIPv4, kSCEntNetIPv6].map {
        SCDynamicStoreKeyCreateNetworkGlobalEntity(nil, kSCDynamicStoreDomainState, $0)
    }
    private lazy var store = SCDynamicStoreCreate(nil, "LidAwake" as CFString, nil, nil)
    private var previous: (counters: Counters, time: TimeInterval)?

    func reset() { previous = nil }

    func currentThroughput() -> NetworkThroughput? {
        record(readCounters(), at: ProcessInfo.processInfo.systemUptime)
    }

    func record(_ current: Counters?, at now: TimeInterval) -> NetworkThroughput? {
        defer { previous = current.map { ($0, now) } }
        guard let current, let previous,
              current.index == previous.counters.index,
              current.received >= previous.counters.received,
              current.sent >= previous.counters.sent else { return nil }

        let elapsed = now - previous.time
        guard elapsed > 0 else { return nil }
        func rate(_ delta: UInt64) -> UInt64? {
            UInt64(exactly: (Double(delta) / elapsed).rounded(.towardZero))
        }
        guard let down = rate(current.received - previous.counters.received),
              let up = rate(current.sent - previous.counters.sent) else { return nil }
        return NetworkThroughput(bytesInPerSec: down, bytesOutPerSec: up)
    }

    // Query just the primary interface so a VPN and its underlying link aren't counted twice.
    // IFMIB_IFDATA supplies 64-bit counters, unlike getifaddrs on macOS.
    private func readCounters() -> Counters? {
        for key in Self.keys {
            guard let state = SCDynamicStoreCopyValue(store, key) as? [String: Any],
                  let name = state[kSCDynamicStorePropNetPrimaryInterface as String] as? String else { continue }
            let index = if_nametoindex(name)
            guard index != 0 else { return nil }
            var mib = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(bitPattern: index), IFDATA_GENERAL]
            var data = ifmibdata()
            var size = MemoryLayout<ifmibdata>.size
            guard sysctl(&mib, 6, &data, &size, nil, 0) == 0,
                  size == MemoryLayout<ifmibdata>.size else { return nil }
            return Counters(index: index, received: data.ifmd_data.ifi_ibytes, sent: data.ifmd_data.ifi_obytes)
        }
        return nil
    }
}
