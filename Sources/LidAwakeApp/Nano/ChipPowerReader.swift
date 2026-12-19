import Foundation
import IOKit

struct ChipPower: Equatable {
    var cpu: Double? = nil
    var gpu: Double? = nil
    var memory: Double? = nil
    var ane: Double? = nil
}

/// A single sample of cumulative energy. Keep integer counts until subtraction
/// so old machines with very large nanojoule counters do not lose precision.
struct ChipEnergy {
    let count: Int64
    let unit: String

    private var joulesPerCount: Double? {
        switch unit {
        case "J": return 1
        case "mJ": return 1e-3
        case "uJ", "µJ", "μJ": return 1e-6
        case "nJ": return 1e-9
        case "pJ": return 1e-12
        default: return nil
        }
    }

    static func watts(
        from baseline: [String: ChipEnergy],
        to sample: [String: ChipEnergy],
        seconds: Double
    ) -> ChipPower {
        guard (0.05...5).contains(seconds) else { return ChipPower() }
        let allNames = Set(baseline.keys).union(sample.keys)
        func sum(_ name: String) -> Double? {
            // Some Ultra models report one channel per die. Prefer an aggregate
            // when available, and never add local counters to that aggregate.
            let names = allNames.contains(name) ? [name] : allNames.filter { matches($0, name) }
            guard !names.isEmpty else { return nil }
            var joules = 0.0
            for key in names {
                guard let old = baseline[key], let new = sample[key],
                      old.count >= 0, new.count >= old.count,
                      new.unit == old.unit, let scale = new.joulesPerCount else { return nil }
                joules += Double(new.count - old.count) * scale
            }
            return joules / seconds
        }
        return ChipPower(cpu: sum("CPU Energy"), gpu: sum("GPU Energy"), memory: sum("DRAM"), ane: sum("ANE"))
    }

    static func matches(_ channel: String, _ aggregate: String) -> Bool {
        if channel == aggregate { return true }
        if channel.hasPrefix("DIE_") {
            let parts = channel.dropFirst(4).split(separator: "_", maxSplits: 1)
            return parts.count == 2 && Int(parts[0]) != nil && parts[1] == aggregate
        }
        guard aggregate == "DRAM" || aggregate == "ANE", channel.hasPrefix(aggregate) else { return false }
        return channel.dropFirst(aggregate.count)
            .split(separator: "_", omittingEmptySubsequences: false)
            .allSatisfy { UInt($0) != nil }
    }
}

/// Confined to the sampling queue. A closed menu or sleep can interrupt the
/// sampling interval, so a stale baseline is discarded on the next reading.
final class ChipPowerReader {
    private let report = EnergyReport()
    private var previous: (time: ContinuousClock.Instant, values: [String: ChipEnergy])?

    func sample() -> ChipPower {
        guard let values = report?.read() else {
            previous = nil
            return ChipPower()
        }
        let now = ContinuousClock.now
        defer { previous = (now, values) }
        guard let previous else { return ChipPower() }
        let elapsed = previous.time.duration(to: now).components
        return ChipEnergy.watts(
            from: previous.values, to: values,
            seconds: Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
        )
    }
}

private final class EnergyReport {
    private let subscription: CFTypeRef
    private let channels: CFDictionary
    private let api: ReportAPI

    init?() {
        #if arch(arm64)
        guard let api = ReportAPI.shared else { return nil }
        self.api = api
        let version = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let request: CFDictionary
        if version == 27, let clpc = Self.clpcChannels() {
            request = clpc
        } else {
            // macOS 27 leaves PMGR counters frozen for ordinary apps. The GPU
            // driver still supplies its own live energy channel.
            guard let all = api.copyChannels("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
                  let list = (all as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return nil }
            let supported = version >= 27 ? ["GPU Energy"] : ["CPU Energy", "GPU Energy", "DRAM", "ANE"]
            let selected = list.filter { item in
                guard let name = Self.name(item) else { return false }
                return supported.contains { ChipEnergy.matches(name, $0) }
            }
            guard !selected.isEmpty else { return nil }
            request = ["IOReportChannels": selected] as CFDictionary
        }
        var output: Unmanaged<CFDictionary>?
        let result = api.subscribe(nil, request, &output, 0, nil)?.takeRetainedValue()
        let actual = output?.takeRetainedValue()
        guard let result, let actual else { return nil }
        subscription = result
        channels = actual
        #else
        return nil
        #endif
    }

    private static func name(_ entry: NSDictionary) -> String? {
        guard let legend = entry["LegendChannel"] as? NSArray, legend.count >= 3 else { return nil }
        return legend[2] as? String
    }

    func read() -> [String: ChipEnergy]? {
        guard let sample = api.sample(subscription, channels, nil)?.takeRetainedValue(),
              let entries = (sample as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return nil }
        var result: [String: ChipEnergy] = [:]
        for entry in entries {
            guard let name = Self.name(entry),
                  let unit = api.unit(entry as CFDictionary)?.takeUnretainedValue() else { continue }
            result[name] = ChipEnergy(count: api.value(entry as CFDictionary, 0), unit: unit as String)
        }
        return result
    }

    private static func clpcChannels() -> CFDictionary? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleCLPC"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var driverID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &driverID) == KERN_SUCCESS,
              let bundle = IORegistryEntryCreateCFProperty(service, "CFBundleIdentifier" as CFString, nil, 0)?
                .takeRetainedValue() as? String,
              let ids = reportIDs[bundle] else { return nil }

        // IOReportTypes.h: simple scalar energy counters, one element, nJ.
        let scalar: UInt64 = 0x0001_0002_0001
        let nanojoules: UInt64 = 0x0300_0076_0000_0000
        let descriptors: [(UInt64, String)] = [
            (16 << 32 | ids.cpu, "CPU Energy"), (25 << 32 | ids.gpu, "GPU Energy"),
            (24 << 32 | ids.ane, "ANE"), (26 << 32 | ids.dram, "DRAM")
        ]
        let list: [NSDictionary] = descriptors.map { id, name in
            ["DriverID": driverID, "DriverName": "AppleCLPC", "IOReportGroupName": "Energy Model",
             "IOReportChannelInfo": ["IOReportChannelUnit": nanojoules], "LegendChannel": [id, scalar, name]]
        }
        return ["IOReportChannels": list] as CFDictionary
    }

    // macOS 27 AppleCLPC aggregate energy IDs (including both dies on Ultra).
    // Firmware mapping: https://github.com/vladkens/macmon/blob/main/src/clpc.rs (MIT).
    private static let reportIDs: [String: (cpu: UInt64, gpu: UInt64, ane: UInt64, dram: UInt64)] = [
        "com.apple.driver.AppleT6000CLPCv3": (0x47479059, 0x4519bf1e, 0x9aaa17f8, 0xd6ca0cfb),
        "com.apple.driver.AppleT6002CLPC":   (0xb501816b, 0x9e2c3e8b, 0x14d5a574, 0x76704b08),
        "com.apple.driver.AppleT6020CLPC":   (0xe301cd75, 0x8f34cc7a, 0x7415fb0f, 0x26244bb6),
        "com.apple.driver.AppleT6022CLPC":   (0x76f5fd21, 0x90624499, 0x3c097307, 0xe8f2ddf9),
        "com.apple.driver.AppleT6030CLPC":   (0xbe03a01a, 0x472d6c9c, 0xb8990c38, 0x23809c0f),
        "com.apple.driver.AppleT6031CLPC":   (0xd81e0084, 0x1085f98b, 0x313a3be1, 0x65ff699d),
        "com.apple.driver.AppleT6032CLPC":   (0xf4a21308, 0x85e80513, 0x63dc8e25, 0x63dcaae5),
        "com.apple.driver.AppleT6041CLPC":   (0x263cf1f0, 0x22e4cf59, 0x7849fb5c, 0xfe932624),
        "com.apple.driver.AppleT6050CLPC":   (0xd3ab60bb, 0x27cd4ce5, 0x8c0f1c59, 0xf3c81737),
        "com.apple.driver.AppleT6050dCLPC":  (0x18b3010e, 0xedeca11a, 0x188bd883, 0xa33196f9),
        "com.apple.driver.AppleT8103CLPCv3": (0x2cdd31f2, 0x21becf42, 0x0667fb81, 0xc0c20839),
        "com.apple.driver.AppleT8112CLPC":   (0xb5435137, 0x638d9d52, 0xea089c36, 0x8b6e0faa),
        "com.apple.driver.AppleT8122CLPC":   (0x54b51c99, 0xce2dd9dc, 0x960afe2f, 0x0b9641d3),
        "com.apple.driver.AppleT8132CLPC":   (0x4a854d94, 0x3b3e3b79, 0x1ff4a9ec, 0x9a44d225),
        "com.apple.driver.AppleT8140CLPC":   (0x9bf54436, 0xef70589c, 0x569d941b, 0x035f5005),
        "com.apple.driver.AppleT8142CLPC":   (0x43708744, 0x6a010933, 0xbc5efdf0, 0xe13633aa),
        "com.apple.driver.AppleT8152CLPC":   (0x485d4bfc, 0x11784654, 0x9380c6bb, 0xe17c13bf)
    ]
}

/// Load the optional private interface once. No link-time dependency on libIOReport.
private struct ReportAPI {
    typealias Copy = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    typealias Subscribe = @convention(c) (
        CFTypeRef?, CFDictionary, UnsafeMutablePointer<Unmanaged<CFDictionary>?>, UInt64, CFTypeRef?
    ) -> Unmanaged<CFTypeRef>?
    typealias Sample = @convention(c) (CFTypeRef, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias Unit = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias Value = @convention(c) (CFDictionary, Int32) -> Int64

    let copyChannels: Copy
    let subscribe: Subscribe
    let sample: Sample
    let unit: Unit
    let value: Value

    static let shared: ReportAPI? = {
        guard let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY | RTLD_LOCAL) else { return nil }
        guard let copy = dlsym(library, "IOReportCopyChannelsInGroup"),
              let subscribe = dlsym(library, "IOReportCreateSubscription"),
              let sample = dlsym(library, "IOReportCreateSamples"),
              let unit = dlsym(library, "IOReportChannelGetUnitLabel"),
              let value = dlsym(library, "IOReportSimpleGetIntegerValue") else {
            dlclose(library)
            return nil
        }
        return ReportAPI(
            copyChannels: unsafeBitCast(copy, to: Copy.self),
            subscribe: unsafeBitCast(subscribe, to: Subscribe.self),
            sample: unsafeBitCast(sample, to: Sample.self),
            unit: unsafeBitCast(unit, to: Unit.self),
            value: unsafeBitCast(value, to: Value.self)
        )
    }()
}
