// Adapted from OSX Stats Nano's StatsPoller and StatsSnapshot (MIT).
// LidAwake already has a timer that runs during AppKit menu tracking.
import Foundation

enum NanoMetric: String, CaseIterable {
    case cpu, memory, gpu, network

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "内存"
        case .gpu: return "GPU"
        case .network: return "网速"
        }
    }

    static let defaultsKey = "NanoMenuBarMetrics"
    static func load(from defaults: UserDefaults) -> Set<Self> {
        guard let names = defaults.stringArray(forKey: defaultsKey) else {
            return Set(allCases)
        }
        return Set(names.compactMap(Self.init(rawValue:)))
    }
}

struct NanoSnapshot: Equatable {
    var cpu: Double?
    var memory: MemoryStats?
    var gpu: Double?
    var network: NetworkThroughput?
    var thermal: ThermalSnapshot?
}

/// State is confined to the sampler queue. A visibility change can land just
/// before a timer tick, so keep a minimum sample interval for each metric.
final class NanoMonitor {
    lazy var power = ChipPowerReader()
    lazy var sensor = SystemPowerSensor()
    lazy var thermal = ThermalMonitor(source: sensor)
    private let cpu = CPUMonitor()
    private let memory = MemoryMonitor()
    private let gpu = GPUMonitor()
    private let network = NetworkMonitor()
    private var lastRead: [NanoMetric: TimeInterval] = [:]
    private var latest = NanoSnapshot()

    func sample(_ visible: Set<NanoMetric>, menuOpen: Bool, now: TimeInterval) -> NanoSnapshot {
        latest.thermal = menuOpen ? thermal.sample(now: now) : nil
        for metric in NanoMetric.allCases {
            guard visible.contains(metric) else {
                guard lastRead.removeValue(forKey: metric) != nil else { continue }
                switch metric {
                case .cpu: cpu.reset(); latest.cpu = nil
                case .memory: latest.memory = nil
                case .gpu: latest.gpu = nil
                case .network: network.reset(); latest.network = nil
                }
                continue
            }

            let interval: TimeInterval = menuOpen ? 1 : (metric == .gpu ? 6 : 2)
            // Allow a little jitter in the one-second AppKit timer.
            if let last = lastRead[metric], now - last < interval - 0.2 { continue }
            lastRead[metric] = now
            switch metric {
            case .cpu: latest.cpu = cpu.currentUsage()
            case .memory: latest.memory = memory.currentUsage()
            case .gpu: latest.gpu = gpu.currentUsage()
            case .network: latest.network = network.currentThroughput()
            }
        }
        return latest
    }
}
