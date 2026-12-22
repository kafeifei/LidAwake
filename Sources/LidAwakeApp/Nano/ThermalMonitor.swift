import Foundation

struct ThermalSnapshot: Equatable {
    struct Temperature: Equatable {
        let average: Double
        let peak: Double
        let count: Int
    }

    struct Fan: Equatable {
        let rpm: Int?
        let maximum: Int?

        var fraction: Double? {
            guard let rpm, rpm >= 0, let maximum, maximum > 0 else { return nil }
            return min(1, Double(rpm) / Double(maximum))
        }
    }

    var cpu: Temperature?
    var gpu: Temperature?
    // nil means the fan count was unavailable. Only an explicit zero means fanless.
    var fans: [Fan]?
}

protocol ThermalSource: AnyObject {
    func temperatureKeys() -> [UInt32]?
    func readSensor(_ key: UInt32) -> Double?
}

extension SystemPowerSensor: ThermalSource {}

/// Runs on NanoMonitor's serial queue, sharing the power reader's SMC connection.
final class ThermalMonitor {
    private let source: ThermalSource?
    private var cpuKeys: [UInt32] = []
    private var gpuKeys: [UInt32] = []
    private var fanCount: Int?
    private var limits: [Int: Int] = [:]
    private var retryAfter: TimeInterval = 0
    private var lastSample: TimeInterval?
    private var latest = ThermalSnapshot()

    init(source: ThermalSource?) {
        self.source = source
    }

    func sample(now: TimeInterval) -> ThermalSnapshot {
        guard let source else { return ThermalSnapshot() }
        if let lastSample, now - lastSample < 0.8 { return latest }
        lastSample = now
        if now >= retryAfter {
            discover(source)
            retryAfter = now + 60
        }

        let cpu = temperature(cpuKeys, source)
        let gpu = temperature(gpuKeys, source)
        let fans = fanCount.map { count in
            (0..<count).map { index in
                let key = SystemPowerSensor.fourCharacterCode("F\(index)Ac")
                let rpm = source.readSensor(key).flatMap(Self.speed)
                return ThermalSnapshot.Fan(rpm: rpm, maximum: limits[index])
            }
        }
        latest = ThermalSnapshot(cpu: cpu, gpu: gpu, fans: fans)
        return latest
    }

    private func discover(_ source: ThermalSource) {
        if cpuKeys.isEmpty && gpuKeys.isEmpty, let keys = source.temperatureKeys() {
            // The two suffix characters vary across chips and dies. Restrict
            // discovery to the die families and ignore board and limit keys.
            for key in keys where (48...57).contains((key >> 8) & 255) {
                let suffix = key & 255
                guard (48...57).contains(suffix) || (65...90).contains(suffix)
                    || (97...122).contains(suffix) else { continue }
                switch key >> 16 {
                case 0x5470, 0x5465: cpuKeys.append(key) // Tp, Te
                case 0x5467: gpuKeys.append(key)         // Tg
                default: break
                }
            }
        }
        if fanCount == nil, let count = source.readSensor(SystemPowerSensor.fourCharacterCode("FNum")),
           (0...10).contains(count), let number = Int(exactly: count) {
            fanCount = number
        }
        for index in 0..<(fanCount ?? 0) where limits[index] == nil {
            let key = SystemPowerSensor.fourCharacterCode("F\(index)Mx")
            if let value = source.readSensor(key).flatMap(Self.speed), value > 0 {
                limits[index] = value
            }
        }
    }

    private static func speed(_ value: Double) -> Int? {
        (0...30_000).contains(value) ? Int(value.rounded()) : nil
    }

    private func temperature(_ keys: [UInt32], _ source: ThermalSource) -> ThermalSnapshot.Temperature? {
        var total = 0.0, peak = 0.0, count = 0
        for key in keys {
            // Inactive channels can return tiny positive sentinels or zero.
            guard let value = source.readSensor(key), (10...130).contains(value) else { continue }
            total += value
            peak = max(peak, value)
            count += 1
        }
        guard count > 0 else { return nil }
        return .init(average: total / Double(count), peak: peak, count: count)
    }
}
