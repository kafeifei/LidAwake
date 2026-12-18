import Foundation

/// Everything the helper reads from or does to the Mac. The helper backs it with IOKit and
/// `pmset`; the scenario tests back it with a simulated Mac so whole event sequences
/// (close the lid, pull the plug, wait) can be replayed.
public protocol HelperSystem: AnyObject {
    func powerSource() -> DetectedPowerSource
    func batteryPercent() -> Int?
    func sleepDisabled() -> Bool?
    func clamshellClosed() -> Bool?
    /// Seconds spent awake since boot. It must stand still while the Mac sleeps.
    func awakeUptime() -> TimeInterval
    /// Returns nil on success, otherwise the failure output.
    func setSleepDisabled(_ disabled: Bool) -> String?
    /// Puts the Mac to sleep right away. Returns nil on success, otherwise the failure output.
    func requestSleep() -> String?
}

public struct HelperReconcileOutcome: Equatable, Sendable {
    public let policyEnabled: Bool
    public let mode: HelperMode
    public let powerSource: DetectedPowerSource
    public let sleepDisabled: Bool?
    /// Expiry of the active battery session; nil when no session is running.
    public let batteryAwakeUntil: Date?
    public let batteryAwakeStopReason: BatteryAwakeStopReason?
    public let requestedSleep: Bool
    public let detail: String?
}

/// Decides when the helper has to put the Mac to sleep by hand because it is still awake
/// with the lid shut on battery. The grace period leaves room for macOS to sleep on its own
/// and for short background wakes to finish; `awakeUptime` must not advance during sleep.
public struct LidClosedSleepEnforcer {
    public let graceSeconds: TimeInterval

    private var pendingSince: TimeInterval?

    public init(graceSeconds: TimeInterval = 30) {
        self.graceSeconds = max(0, graceSeconds)
    }

    public mutating func shouldRequestSleep(
        powerSource: DetectedPowerSource,
        sleepDisabled: Bool?,
        clamshellClosed: Bool?,
        awakeUptime: TimeInterval
    ) -> Bool {
        guard LidAwakePolicy.shouldSleepWithLidClosed(
            powerSource: powerSource,
            sleepDisabled: sleepDisabled,
            clamshellClosed: clamshellClosed
        ) else {
            pendingSince = nil
            return false
        }

        guard let since = pendingSince else {
            pendingSince = awakeUptime
            return graceSeconds == 0
        }

        guard awakeUptime - since >= graceSeconds else { return false }
        // Restart the window so a request that did not take effect is retried, not spammed.
        pendingSince = awakeUptime
        return true
    }
}

/// One pass of the helper: bring `SleepDisabled` in line with the policy, then make sure the
/// Mac is not left awake behind a shut lid. It runs on every power event and on a timer, and
/// every pass judges the current state from scratch, so a missed event is caught by the next.
public struct HelperReconciler {
    /// Expiry of a session that already ended on low battery. Recharging above the
    /// threshold must not resurrect it; only a newly configured expiry starts a session.
    private var lowBatteryStoppedUntil: Date?
    private var lidClosedSleepEnforcer: LidClosedSleepEnforcer

    public init(lidClosedGraceSeconds: TimeInterval = 30) {
        lidClosedSleepEnforcer = LidClosedSleepEnforcer(graceSeconds: lidClosedGraceSeconds)
    }

    public mutating func reconcile(
        system: HelperSystem,
        configuration: LidAwakeConfiguration,
        now: Date
    ) -> HelperReconcileOutcome {
        let powerSource = system.powerSource()
        let batteryPercent = system.batteryPercent()

        if lowBatteryStoppedUntil != configuration.batteryAwakeUntil {
            lowBatteryStoppedUntil = nil
        }

        let sessionActive = lowBatteryStoppedUntil == nil && LidAwakePolicy.batteryAwakeSessionIsActive(
            until: configuration.batteryAwakeUntil,
            batteryPercent: batteryPercent,
            minimumPercent: configuration.batteryAwakeMinimumPercent,
            now: now
        )

        var stopReason: BatteryAwakeStopReason?
        if let until = configuration.batteryAwakeUntil, !sessionActive {
            stopReason = until <= now ? .expired : .lowBattery
            if stopReason == .lowBattery {
                lowBatteryStoppedUntil = until
            }
        }

        let desiredSleepDisabled = LidAwakePolicy.shouldDisableSleep(
            for: powerSource,
            policyEnabled: configuration.enabled,
            batteryAwakeSessionActive: sessionActive
        )
        var currentSleepDisabled = system.sleepDisabled()
        var detail: String?
        if stopReason == .lowBattery {
            detail = "battery awake stopped: low battery"
        }

        if currentSleepDisabled != desiredSleepDisabled {
            if let failure = system.setSleepDisabled(desiredSleepDisabled) {
                detail = "pmset failed: " + Self.concise(failure)
            }
            currentSleepDisabled = system.sleepDisabled()
        }

        if powerSource == .unknown {
            let failure = system.setSleepDisabled(false)
            currentSleepDisabled = system.sleepDisabled()
            detail = failure.map { "unknown power source and restore failed: " + Self.concise($0) }
                ?? "unknown power source; restored normal sleep"
        }

        // Clearing `SleepDisabled` does not make macOS reconsider a lid that is already shut.
        var requestedSleep = false
        if lidClosedSleepEnforcer.shouldRequestSleep(
            powerSource: powerSource,
            sleepDisabled: currentSleepDisabled,
            clamshellClosed: system.clamshellClosed(),
            awakeUptime: system.awakeUptime()
        ) {
            requestedSleep = true
            detail = system.requestSleep().map {
                "lid closed on battery and sleep request failed: " + Self.concise($0)
            } ?? "lid closed on battery; requested sleep"
        }

        let matchesPolicy = currentSleepDisabled == desiredSleepDisabled
        let mode: HelperMode
        if powerSource == .unknown || !matchesPolicy {
            mode = .error
        } else {
            mode = desiredSleepDisabled ? .awake : .normal
        }

        return HelperReconcileOutcome(
            policyEnabled: configuration.enabled,
            mode: mode,
            powerSource: powerSource,
            sleepDisabled: currentSleepDisabled,
            batteryAwakeUntil: sessionActive ? configuration.batteryAwakeUntil : nil,
            batteryAwakeStopReason: stopReason,
            requestedSleep: requestedSleep,
            detail: detail
        )
    }

    private static func concise(_ text: String) -> String {
        let collapsed = text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return String(collapsed.prefix(240))
    }
}

/// Fires once each time "lid shut, sleep disabled, no external display" becomes true and has
/// held for a moment. It is fed the current state on every tick instead of a lid-close event,
/// so plugging in after closing the lid, unplugging the external display with the lid shut
/// and launching with the lid already shut are all caught.
public struct LidDisplaySleepTrigger {
    public let settleSeconds: TimeInterval

    private var conditionSince: TimeInterval?
    private var hasFired = false

    public init(settleSeconds: TimeInterval = 1) {
        self.settleSeconds = max(0, settleSeconds)
    }

    public mutating func shouldSleepDisplay(
        clamshellClosed: Bool?,
        sleepDisabled: Bool?,
        hasExternalDisplay: Bool,
        uptime: TimeInterval
    ) -> Bool {
        guard LidAwakePolicy.shouldSleepDisplayOnLidClose(
            clamshellClosed: clamshellClosed == true,
            sleepDisabled: sleepDisabled,
            hasExternalDisplay: hasExternalDisplay
        ) else {
            conditionSince = nil
            hasFired = false
            return false
        }

        let since = conditionSince ?? uptime
        conditionSince = since
        guard !hasFired, uptime - since >= settleSeconds else { return false }
        hasFired = true
        return true
    }
}
