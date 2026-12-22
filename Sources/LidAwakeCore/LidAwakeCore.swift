import Foundation

public enum LidAwakeProtocol {
    public static let helperVersion = 8
    /// Build number of the last release before `helperVersion` changed. Clients older than
    /// this get a gentle reminder instead of a silent relaunch into an administrator prompt.
    /// Before releasing, raise it to the `VERSION` that first ships the current helper.
    public static let helperMinimumAutoupdateVersion = "0.3.1"
    public static let helperLabel = "com.kafeifei.LidAwake.helper"
}

public enum DetectedPowerSource: String, Codable, Sendable {
    case ac
    case battery
    case unknown
}

public enum HelperMode: String, Codable, Sendable {
    case starting
    case awake
    case normal
    case error
}

public enum LidAwakePaths {
    public static let applicationSupportDirectoryName = "LidAwake"
    public static let configurationFileName = "config.json"
    public static let systemSupportDirectory = "/Library/Application Support/LidAwake"
    public static let statusPath = systemSupportDirectory + "/status.json"
    public static let configurationChangedNotification = "com.kafeifei.LidAwake.configurationChanged"

    public static var configurationPath: String {
        configurationPath(inHomeDirectory: FileManager.default.homeDirectoryForCurrentUser)
    }

    public static func configurationPath(inHomeDirectory homeDirectory: URL) -> String {
        homeDirectory
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(applicationSupportDirectoryName, isDirectory: true)
            .appendingPathComponent(configurationFileName, isDirectory: false)
            .path
    }
}

public enum HelperPlistRendererError: LocalizedError {
    case invalidTemplate
    case invalidConfigurationPath

    public var errorDescription: String? {
        switch self {
        case .invalidTemplate:
            return "后台服务配置模板无效"
        case .invalidConfigurationPath:
            return "后台服务配置路径无效"
        }
    }
}

public enum HelperPlistRenderer {
    public static let configurationPlaceholder = "__LIDAWAKE_CONFIGURATION_PATH__"

    public static func render(templateData: Data, configurationPath: String) throws -> Data {
        guard configurationPath.hasPrefix("/"), !configurationPath.contains("\0") else {
            throw HelperPlistRendererError.invalidConfigurationPath
        }
        guard var plist = try PropertyListSerialization.propertyList(
            from: templateData,
            options: [],
            format: nil
        ) as? [String: Any],
        var arguments = plist["ProgramArguments"] as? [String],
        let placeholderIndex = arguments.firstIndex(of: configurationPlaceholder) else {
            throw HelperPlistRendererError.invalidTemplate
        }

        arguments[placeholderIndex] = URL(fileURLWithPath: configurationPath).standardizedFileURL.path
        plist["ProgramArguments"] = arguments
        return try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
    }
}

public enum UnplugAwakeDuration: Int, CaseIterable, Sendable {
    case off = 0
    case fiveMinutes = 5
    case tenMinutes = 10
    case fifteenMinutes = 15
    case thirtyMinutes = 30
    case oneHour = 60
    case twoHours = 120

    public var minutes: Int { rawValue }
    public var title: String { Self.title(forMinutes: rawValue) }
    public var shortTitle: String { Self.shortTitle(forMinutes: rawValue) }

    public static func title(forMinutes minutes: Int) -> String {
        let clamped = LidAwakePolicy.clampedUnplugAwakeMinutes(minutes)
        if clamped == 0 { return "关闭" }
        if clamped % 60 == 0 { return "\(clamped / 60) 小时" }
        if clamped > 60 { return "\(clamped / 60) 小时 \(clamped % 60) 分钟" }
        return "\(clamped) 分钟"
    }

    public static func shortTitle(forMinutes minutes: Int) -> String {
        let clamped = LidAwakePolicy.clampedUnplugAwakeMinutes(minutes)
        if clamped == 0 { return "" }
        if clamped % 60 == 0 { return "\(clamped / 60)h" }
        if clamped > 60 { return "\(clamped / 60)h\(clamped % 60)m" }
        return "\(clamped)m"
    }
}

public struct LidAwakeConfiguration: Codable, Sendable {
    public var enabled: Bool
    /// Minutes to keep the Mac awake after unplugging AC power (0 disables, max 120).
    public var unplugAwakeMinutes: Int
    /// Changing this token to a new non-nil value cancels the current unplug countdown once.
    public var unplugAwakeCancelToken: String?
    /// The unplug grace countdown ends as soon as the charge drops to this percentage.
    public var batteryAwakeMinimumPercent: Int

    public init(
        enabled: Bool = true,
        unplugAwakeMinutes: Int = LidAwakePolicy.defaultUnplugAwakeMinutes,
        unplugAwakeCancelToken: String? = nil,
        batteryAwakeMinimumPercent: Int = 20
    ) {
        self.enabled = enabled
        self.unplugAwakeMinutes = LidAwakePolicy.clampedUnplugAwakeMinutes(unplugAwakeMinutes)
        self.unplugAwakeCancelToken = unplugAwakeCancelToken
        self.batteryAwakeMinimumPercent = batteryAwakeMinimumPercent
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        let rawMinutes = try container.decodeIfPresent(Int.self, forKey: .unplugAwakeMinutes)
            ?? LidAwakePolicy.defaultUnplugAwakeMinutes
        unplugAwakeMinutes = LidAwakePolicy.clampedUnplugAwakeMinutes(rawMinutes)
        unplugAwakeCancelToken = try container.decodeIfPresent(String.self, forKey: .unplugAwakeCancelToken)
        batteryAwakeMinimumPercent = try container.decodeIfPresent(
            Int.self,
            forKey: .batteryAwakeMinimumPercent
        ) ?? 20
    }

    /// What a missing or unreadable configuration file means. The helper falls back to normal
    /// sleep, and the app starts from the same value so a toggle flips what is actually in force.
    public static let unreadableFallback = LidAwakeConfiguration(enabled: false)

    public static func decode(_ data: Data?) -> LidAwakeConfiguration? {
        guard let data else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LidAwakeConfiguration.self, from: data)
    }
}

public enum BatteryAwakeStopReason: String, Codable, Sendable {
    case expired
    case lowBattery
    case cancelled
}

public struct UnplugAwakeDecision: Equatable, Sendable {
    public let shouldDisableSleep: Bool
    public let activeUntil: Date?
    public let stopReason: BatteryAwakeStopReason?

    public init(
        shouldDisableSleep: Bool,
        activeUntil: Date?,
        stopReason: BatteryAwakeStopReason?
    ) {
        self.shouldDisableSleep = shouldDisableSleep
        self.activeUntil = activeUntil
        self.stopReason = stopReason
    }
}

public struct UnplugAwakeTracker: Sendable {
    private var armedByAC = false
    private var unpluggedAt: Date?
    private var endedReason: BatteryAwakeStopReason?
    private var hasInitializedCancelToken = false
    private var handledCancelToken: String?

    public init() {}

    public mutating func evaluate(
        powerSource: DetectedPowerSource,
        policyEnabled: Bool,
        unplugAwakeMinutes: Int,
        cancelToken: String? = nil,
        batteryPercent: Int?,
        minimumBatteryPercent: Int = 20,
        now: Date
    ) -> UnplugAwakeDecision {
        let graceMinutes = LidAwakePolicy.clampedUnplugAwakeMinutes(unplugAwakeMinutes)
        let graceSeconds = TimeInterval(graceMinutes) * 60

        if !hasInitializedCancelToken {
            hasInitializedCancelToken = true
            handledCancelToken = cancelToken
        }

        switch powerSource {
        case .ac:
            armedByAC = policyEnabled
            unpluggedAt = nil
            endedReason = nil
            handledCancelToken = cancelToken
            return UnplugAwakeDecision(
                shouldDisableSleep: LidAwakePolicy.shouldDisableSleep(
                    for: .ac,
                    policyEnabled: policyEnabled
                ),
                activeUntil: nil,
                stopReason: nil
            )
        case .unknown:
            armedByAC = false
            unpluggedAt = nil
            endedReason = nil
            handledCancelToken = cancelToken
            return UnplugAwakeDecision(
                shouldDisableSleep: false,
                activeUntil: nil,
                stopReason: nil
            )
        case .battery:
            if armedByAC {
                armedByAC = false
                endedReason = nil
                unpluggedAt = (policyEnabled && graceSeconds > 0) ? now : nil
            }
            let cancelledNow = cancelToken != nil && cancelToken != handledCancelToken
            handledCancelToken = cancelToken

            if var activeUnpluggedAt = unpluggedAt {
                if !policyEnabled || graceSeconds == 0 {
                    unpluggedAt = nil
                    endedReason = nil
                    return UnplugAwakeDecision(
                        shouldDisableSleep: false,
                        activeUntil: nil,
                        stopReason: nil
                    )
                }
                if cancelledNow {
                    unpluggedAt = nil
                    endedReason = .cancelled
                    return UnplugAwakeDecision(
                        shouldDisableSleep: false,
                        activeUntil: nil,
                        stopReason: .cancelled
                    )
                }
                if now < activeUnpluggedAt {
                    activeUnpluggedAt = now
                    unpluggedAt = now
                }
                let deadline = activeUnpluggedAt.addingTimeInterval(graceSeconds)
                if now >= deadline {
                    unpluggedAt = nil
                    endedReason = .expired
                    return UnplugAwakeDecision(
                        shouldDisableSleep: false,
                        activeUntil: nil,
                        stopReason: .expired
                    )
                }
                if let batteryPercent, batteryPercent <= minimumBatteryPercent {
                    unpluggedAt = nil
                    endedReason = .lowBattery
                    return UnplugAwakeDecision(
                        shouldDisableSleep: false,
                        activeUntil: nil,
                        stopReason: .lowBattery
                    )
                }
                return UnplugAwakeDecision(
                    shouldDisableSleep: LidAwakePolicy.shouldDisableSleep(
                        for: .battery,
                        policyEnabled: policyEnabled,
                        unplugGraceActive: true
                    ),
                    activeUntil: deadline,
                    stopReason: nil
                )
            }

            return UnplugAwakeDecision(
                shouldDisableSleep: false,
                activeUntil: nil,
                stopReason: endedReason
            )
        }
    }
}

public enum BatteryFlow: String, Codable, Sendable {
    case charging
    case discharging
    case idle
    case unknown
}

public struct HelperStatus: Codable, Sendable {
    public let version: Int
    public let policyEnabled: Bool
    public let mode: HelperMode
    public let powerSource: DetectedPowerSource
    public let sleepDisabled: Bool?
    public let adapterWatts: Int?
    public let batteryWatts: Double?
    public let batteryFlow: BatteryFlow
    public let unplugAwakeMinutes: Int
    /// Expiry of the active unplug grace countdown; nil when no countdown is running.
    public let batteryAwakeUntil: Date?
    /// Why the unplug grace countdown ended; nil when there is none or it is active.
    public let batteryAwakeStopReason: BatteryAwakeStopReason?
    public let updatedAt: Date
    public let trigger: String
    public let detail: String?

    public init(
        version: Int,
        policyEnabled: Bool = true,
        mode: HelperMode,
        powerSource: DetectedPowerSource,
        sleepDisabled: Bool?,
        adapterWatts: Int? = nil,
        batteryWatts: Double? = nil,
        batteryFlow: BatteryFlow = .unknown,
        unplugAwakeMinutes: Int = LidAwakePolicy.defaultUnplugAwakeMinutes,
        batteryAwakeUntil: Date? = nil,
        batteryAwakeStopReason: BatteryAwakeStopReason? = nil,
        updatedAt: Date,
        trigger: String,
        detail: String? = nil
    ) {
        self.version = version
        self.policyEnabled = policyEnabled
        self.mode = mode
        self.powerSource = powerSource
        self.sleepDisabled = sleepDisabled
        self.adapterWatts = adapterWatts
        self.batteryWatts = batteryWatts
        self.batteryFlow = batteryFlow
        self.unplugAwakeMinutes = LidAwakePolicy.clampedUnplugAwakeMinutes(unplugAwakeMinutes)
        self.batteryAwakeUntil = batteryAwakeUntil
        self.batteryAwakeStopReason = batteryAwakeStopReason
        self.updatedAt = updatedAt
        self.trigger = trigger
        self.detail = detail
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        policyEnabled = try container.decode(Bool.self, forKey: .policyEnabled)
        mode = try container.decode(HelperMode.self, forKey: .mode)
        powerSource = try container.decode(DetectedPowerSource.self, forKey: .powerSource)
        sleepDisabled = try container.decodeIfPresent(Bool.self, forKey: .sleepDisabled)
        adapterWatts = try container.decodeIfPresent(Int.self, forKey: .adapterWatts)
        batteryWatts = try container.decodeIfPresent(Double.self, forKey: .batteryWatts)
        batteryFlow = try container.decode(BatteryFlow.self, forKey: .batteryFlow)
        let rawMinutes = try container.decodeIfPresent(Int.self, forKey: .unplugAwakeMinutes)
            ?? LidAwakePolicy.defaultUnplugAwakeMinutes
        unplugAwakeMinutes = LidAwakePolicy.clampedUnplugAwakeMinutes(rawMinutes)
        batteryAwakeUntil = try container.decodeIfPresent(Date.self, forKey: .batteryAwakeUntil)
        batteryAwakeStopReason = try container.decodeIfPresent(
            BatteryAwakeStopReason.self,
            forKey: .batteryAwakeStopReason
        )
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        trigger = try container.decode(String.self, forKey: .trigger)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
    }
}

public enum LidAwakePolicy {
    public static let defaultUnplugAwakeMinutes = 5
    public static let maxUnplugAwakeMinutes = 120

    public static func clampedUnplugAwakeMinutes(_ minutes: Int) -> Int {
        min(max(minutes, 0), maxUnplugAwakeMinutes)
    }

    public static func remainingDisplayMinutes(until: Date, now: Date) -> Int {
        let remainingSeconds = max(0, Int(ceil(until.timeIntervalSince(now))))
        guard remainingSeconds >= 60 else { return 0 }
        return (remainingSeconds + 30) / 60
    }

    public static func shouldDisableSleep(
        for powerSource: DetectedPowerSource,
        policyEnabled: Bool = true,
        unplugGraceActive: Bool = false
    ) -> Bool {
        guard policyEnabled else { return false }
        switch powerSource {
        case .ac:
            return true
        case .battery:
            return unplugGraceActive
        case .unknown:
            return false
        }
    }

    /// With `SleepDisabled` set, closing the lid no longer sleeps the Mac, so the built-in
    /// display stays lit until the system display sleep timer fires. Sleeping the display by
    /// hand is only safe when the lid is the last screen: an external display keeps working.
    /// An unknown `SleepDisabled` is treated as "do nothing".
    public static func shouldSleepDisplayOnLidClose(
        clamshellClosed: Bool,
        sleepDisabled: Bool?,
        hasExternalDisplay: Bool
    ) -> Bool {
        clamshellClosed && sleepDisabled == true && !hasExternalDisplay
    }

    /// On battery with sleep allowed, a shut lid means the Mac belongs asleep. macOS only
    /// evaluates clamshell sleep when the lid or the power source changes, so a lid that was
    /// already shut while `SleepDisabled` was still set stays awake after the flag is cleared.
    /// An unknown lid state or `SleepDisabled` is treated as "do nothing".
    public static func shouldSleepWithLidClosed(
        powerSource: DetectedPowerSource,
        sleepDisabled: Bool?,
        clamshellClosed: Bool?
    ) -> Bool {
        powerSource == .battery && sleepDisabled == false && clamshellClosed == true
    }

    public static func parseSleepDisabled(fromPMSetOutput output: String) -> Bool? {
        for line in output.split(whereSeparator: \Character.isNewline) {
            let fields = line.split(whereSeparator: \Character.isWhitespace)
            guard fields.count >= 2, fields[0].caseInsensitiveCompare("SleepDisabled") == .orderedSame else {
                continue
            }

            switch fields[1] {
            case "1": return true
            case "0": return false
            default: return nil
            }
        }

        return nil
    }

    public static func batteryWatts(voltageMillivolts: Int64, currentMilliamps: Int64) -> Double {
        Double(voltageMillivolts) * Double(currentMilliamps) / 1_000_000
    }

    public static func batteryFlow(forWatts watts: Double?) -> BatteryFlow {
        guard let watts else { return .unknown }
        if watts > 0.05 { return .charging }
        if watts < -0.05 { return .discharging }
        return .idle
    }

    public static func resolvedBatteryFlow(
        systemLoadWatts: Double?,
        externalInputWatts: Double?,
        displayedBatteryWatts: Double?,
        systemIsCharging: Bool,
        thresholdWatts: Double = 1.5
    ) -> BatteryFlow {
        guard let systemLoadWatts, let externalInputWatts else {
            return systemIsCharging ? .charging : .idle
        }

        if systemLoadWatts - externalInputWatts > thresholdWatts {
            return .discharging
        }

        if let displayedBatteryWatts,
           externalInputWatts - systemLoadWatts - abs(displayedBatteryWatts) > thresholdWatts {
            return .charging
        }

        return systemIsCharging ? .charging : .idle
    }
}

public struct BatteryFlowResolver {
    public let confirmationSamples: Int

    private var confirmedFlow: BatteryFlow?
    private var candidateFlow: BatteryFlow?
    private var candidateSamples = 0

    public init(confirmationSamples: Int = 3) {
        self.confirmationSamples = max(1, confirmationSamples)
    }

    public mutating func resolve(
        systemLoadWatts: Double?,
        externalInputWatts: Double?,
        displayedBatteryWatts: Double?,
        systemIsCharging: Bool,
        isOnACPower: Bool
    ) -> BatteryFlow {
        guard isOnACPower else {
            confirmedFlow = .discharging
            candidateFlow = nil
            candidateSamples = 0
            return .discharging
        }

        if confirmedFlow == nil {
            confirmedFlow = systemIsCharging ? .charging : .idle
        }

        let observedFlow = LidAwakePolicy.resolvedBatteryFlow(
            systemLoadWatts: systemLoadWatts,
            externalInputWatts: externalInputWatts,
            displayedBatteryWatts: displayedBatteryWatts,
            systemIsCharging: systemIsCharging
        )

        guard observedFlow != confirmedFlow else {
            candidateFlow = nil
            candidateSamples = 0
            return confirmedFlow!
        }

        if candidateFlow == observedFlow {
            candidateSamples += 1
        } else {
            candidateFlow = observedFlow
            candidateSamples = 1
        }

        if candidateSamples >= confirmationSamples {
            confirmedFlow = observedFlow
            candidateFlow = nil
            candidateSamples = 0
        }

        return confirmedFlow!
    }
}

public enum BatteryChargeTimeEstimator {
    /// Converts the system estimate for reaching 100% into an estimate for the
    /// configured charge target, rounding up to avoid promising an early finish.
    public static func minutesToTarget(
        currentPercentage: Int,
        targetPercentage: Int,
        systemMinutesToFull: Int?
    ) -> Int? {
        guard let systemMinutesToFull, systemMinutesToFull > 0 else { return nil }

        let current = min(max(currentPercentage, 0), 100)
        let target = min(max(targetPercentage, 0), 100)
        guard current < target else { return 0 }
        guard target < 100 else { return systemMinutesToFull }

        let fraction = Double(target - current) / Double(100 - current)
        return max(1, Int((Double(systemMinutesToFull) * fraction).rounded(.up)))
    }
}
