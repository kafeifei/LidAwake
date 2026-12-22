import XCTest
@testable import LidAwakeCore

/// A Mac reduced to what decides whether it sleeps behind a shut lid.
///
/// The model encodes how macOS was observed to behave: clamshell sleep is evaluated only at
/// the moment the lid closes or the power source changes. Changing `SleepDisabled` afterwards
/// does not make it look again, and idle sleep is assumed never to come to the rescue because
/// any app may hold an assertion against it. The helper has to cope with exactly that.
private final class SimulatedMac: HelperSystem {
    var onAC = true
    var lidClosed = false
    var externalDisplay = false
    var percent = 80
    var powerSourceReadable = true
    private(set) var sleepDisabledFlag = false
    private(set) var asleep = false
    private(set) var uptime: TimeInterval = 0
    var rejectSleep = false
    private(set) var sleepRequests = 0

    // MARK: Things that happen to the Mac

    func closeLid() {
        lidClosed = true
        evaluateClamshellSleep()
    }

    func openLid() {
        lidClosed = false
        asleep = false
    }

    func unplug() {
        onAC = false
        evaluateClamshellSleep()
    }

    func plugIn() {
        onAC = true
        asleep = false
    }

    func returnToSleep() {
        asleep = true
    }

    /// A background wake: the Mac runs for a while with the lid still shut.
    func backgroundWake() {
        if asleep { slept += 60 }
        asleep = false
    }

    func stayAwake(for seconds: TimeInterval) {
        if !asleep { uptime += seconds }
    }

    private func evaluateClamshellSleep() {
        if lidClosed, !sleepDisabledFlag, !(externalDisplay && onAC) {
            asleep = true
        }
    }

    // MARK: HelperSystem

    func powerSource() -> DetectedPowerSource {
        guard powerSourceReadable else { return .unknown }
        return onAC ? .ac : .battery
    }

    func batteryPercent() -> Int? { percent }
    func sleepDisabled() -> Bool? { sleepDisabledFlag }
    func clamshellClosed() -> Bool? { lidClosed }
    private var slept: TimeInterval = 0

    func wakeSample() -> WakeSample {
        let continuous = UInt64((uptime + slept) * 1e9)
        return WakeSample(uptimeNS: UInt64(uptime * 1e9), continuousBeforeNS: continuous, continuousAfterNS: continuous)
    }

    func setSleepDisabled(_ disabled: Bool) -> String? {
        // Deliberately no clamshell evaluation here.
        sleepDisabledFlag = disabled
        return nil
    }

    func requestSleep() -> String? {
        sleepRequests += 1
        if rejectSleep { return "request rejected" }
        if sleepDisabledFlag {
            XCTFail("the helper asked for sleep while it keeps sleep disabled")
            return "sleep is disabled"
        }
        asleep = true
        return nil
    }
}

/// Runs the helper against the simulated Mac the way launchd and its timer do.
private final class Harness {
    let mac = SimulatedMac()
    var configuration = LidAwakeConfiguration(enabled: true)
    private(set) var now = Date(timeIntervalSince1970: 1_800_000_000)
    private(set) var lastOutcome: HelperReconcileOutcome?
    private var reconciler: HelperReconciler

    init(lidClosedGraceSeconds: TimeInterval = 30, unplugAwakeMinutes: Int = 5) {
        configuration = LidAwakeConfiguration(enabled: true, unplugAwakeMinutes: unplugAwakeMinutes)
        reconciler = HelperReconciler(lidClosedGraceSeconds: lidClosedGraceSeconds)
        helperRuns()
    }

    /// One pass of the helper; nothing runs while the Mac sleeps.
    func helperRuns() {
        guard !mac.asleep else { return }
        lastOutcome = reconciler.reconcile(system: mac, configuration: configuration, now: now)
    }

    /// Lets time pass with the helper's 10 second timer firing.
    func wait(_ seconds: Int) {
        for _ in 0..<(seconds / 10) {
            now += 10
            mac.stayAwake(for: 10)
            helperRuns()
        }
    }

    func cancelCurrentUnplugGrace() {
        configuration.unplugAwakeCancelToken = UUID().uuidString
        helperRuns()
    }
}

final class HelperScenarioTests: XCTestCase {
    // MARK: The lid is shut and nothing may keep the Mac awake on battery

    /// The incident: lid shut on AC, the plug is pulled, the Mac ran until the battery was empty.
    func testUnpluggingWithLidAlreadyShutPutsTheMacToSleep() {
        let harness = Harness(unplugAwakeMinutes: 0)
        harness.mac.closeLid()
        XCTAssertFalse(harness.mac.asleep, "on AC the Mac keeps running behind the lid")
        harness.wait(600)

        harness.mac.unplug()
        harness.helperRuns()
        XCTAssertEqual(harness.mac.sleepDisabled(), false)
        harness.wait(60)

        XCTAssertTrue(harness.mac.asleep)
        XCTAssertEqual(harness.lastOutcome?.detail, "lid closed on battery; requested sleep")
    }

    /// Guards the test itself: without the helper's own sleep request the model reproduces
    /// the incident, so the scenario above cannot pass by accident.
    func testModelStaysAwakeForeverWithoutTheSleepRequest() {
        let harness = Harness(lidClosedGraceSeconds: .infinity, unplugAwakeMinutes: 0)
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(8 * 3600)

        XCTAssertEqual(harness.mac.sleepDisabled(), false)
        XCTAssertFalse(harness.mac.asleep)
    }

    func testDefaultFiveMinuteUnplugGraceBehindShutLidExpiresAndSleeps() {
        let harness = Harness()
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        XCTAssertEqual(harness.mac.sleepDisabled(), true)

        harness.wait(290)
        XCTAssertFalse(harness.mac.asleep, "the default 5-minute grace keeps the Mac running")
        XCTAssertEqual(harness.mac.sleepRequests, 0)

        harness.wait(10)
        XCTAssertEqual(harness.mac.sleepDisabled(), false)
        XCTAssertEqual(harness.lastOutcome?.batteryAwakeStopReason, .expired)

        harness.wait(60)
        XCTAssertTrue(harness.mac.asleep)
        XCTAssertEqual(harness.mac.sleepRequests, 1)
    }

    func testReconnectingACMidGraceResetsCounterForNextUnplug() {
        let harness = Harness()
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(240)
        XCTAssertEqual(harness.mac.sleepDisabled(), true)

        harness.mac.plugIn()
        harness.helperRuns()
        XCTAssertNil(harness.lastOutcome?.batteryAwakeUntil)
        harness.wait(60)

        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(290)
        XCTAssertFalse(harness.mac.asleep)
        XCTAssertEqual(harness.mac.sleepDisabled(), true)
        XCTAssertEqual(harness.mac.sleepRequests, 0)

        harness.wait(10)
        XCTAssertEqual(harness.mac.sleepDisabled(), false)
        XCTAssertEqual(harness.lastOutcome?.batteryAwakeStopReason, .expired)
        harness.wait(60)
        XCTAssertTrue(harness.mac.asleep)
    }

    func testExtendingAndCancellingActiveGraceBehindShutLid() {
        let harness = Harness()
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(240)

        harness.configuration.unplugAwakeMinutes = 30
        harness.wait(600)
        XCTAssertFalse(harness.mac.asleep)
        XCTAssertEqual(harness.mac.sleepDisabled(), true)
        XCTAssertEqual(harness.mac.sleepRequests, 0)

        harness.cancelCurrentUnplugGrace()
        XCTAssertEqual(harness.mac.sleepDisabled(), false)
        XCTAssertEqual(harness.lastOutcome?.batteryAwakeStopReason, .cancelled)
        harness.wait(60)
        XCTAssertTrue(harness.mac.asleep)
    }

    func testLowBatteryStopsGraceBehindShutLidAndResetsOnAC() {
        let harness = Harness(unplugAwakeMinutes: 120)
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(600)
        XCTAssertFalse(harness.mac.asleep)

        harness.mac.percent = 20
        harness.wait(10)
        XCTAssertEqual(harness.mac.sleepDisabled(), false)
        XCTAssertEqual(harness.lastOutcome?.batteryAwakeStopReason, .lowBattery)

        // Rising battery while unplugged must not resurrect the stopped grace.
        harness.mac.percent = 60
        harness.wait(10)
        XCTAssertEqual(harness.mac.sleepDisabled(), false)
        XCTAssertEqual(harness.lastOutcome?.batteryAwakeStopReason, .lowBattery)

        harness.wait(40)
        XCTAssertTrue(harness.mac.asleep)

        // Reconnecting AC clears the low-battery stop reason for the next unplug.
        harness.mac.plugIn()
        harness.helperRuns()
        harness.mac.unplug()
        harness.helperRuns()
        XCTAssertEqual(harness.mac.sleepDisabled(), true)
        XCTAssertNil(harness.lastOutcome?.batteryAwakeStopReason)
    }

    func testShortBackgroundWakesAfterDefaultGraceExpiresDoNotAccumulate() {
        let harness = Harness()
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(300)
        harness.wait(60)
        XCTAssertTrue(harness.mac.asleep)
        XCTAssertEqual(harness.mac.sleepRequests, 1)

        for _ in 0..<6 {
            harness.mac.backgroundWake()
            harness.helperRuns()
            harness.wait(10)
            harness.mac.returnToSleep()
        }
        XCTAssertEqual(harness.mac.sleepRequests, 1)
    }

    func testBackgroundWakeLongerThanGraceIsSentBackToSleep() {
        let harness = Harness(unplugAwakeMinutes: 0)
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(60)
        XCTAssertEqual(harness.mac.sleepRequests, 1)

        harness.mac.backgroundWake()
        harness.wait(60)

        XCTAssertTrue(harness.mac.asleep)
        XCTAssertEqual(harness.mac.sleepRequests, 2)
    }

    // MARK: The helper must not put the Mac to sleep when it should run

    func testShortBackgroundWakesDoNotAccumulate() {
        let harness = Harness(unplugAwakeMinutes: 0)
        harness.mac.unplug()
        harness.helperRuns()
        harness.mac.closeLid()
        for _ in 0..<6 {
            harness.mac.backgroundWake()
            harness.helperRuns()
            harness.wait(10)
            harness.mac.returnToSleep()
        }
        XCTAssertEqual(harness.mac.sleepRequests, 0)
    }

    func testSleepBetweenChecksRestartsEntireGraceOnFirstWakeCheck() {
        let harness = Harness(unplugAwakeMinutes: 0)
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        harness.mac.stayAwake(for: 29.5)
        harness.helperRuns()
        harness.mac.returnToSleep()
        harness.mac.backgroundWake()
        harness.mac.stayAwake(for: 0.86)
        harness.helperRuns()
        XCTAssertEqual(harness.mac.sleepRequests, 0)
        harness.wait(20)
        XCTAssertEqual(harness.mac.sleepRequests, 0)
        harness.wait(10)
        XCTAssertEqual(harness.mac.sleepRequests, 1)
    }

    func testSleepDuringClockReadDiscardsPendingGrace() {
        var enforcer = LidClosedSleepEnforcer()
        func tick(_ uptime: UInt64, _ before: UInt64, _ after: UInt64) -> Bool {
            enforcer.shouldRequestSleep(
                powerSource: .battery, sleepDisabled: false, clamshellClosed: true,
                sample: WakeSample(uptimeNS: uptime, continuousBeforeNS: before, continuousAfterNS: after)
            )
        }
        XCTAssertFalse(tick(0, 0, 100))
        XCTAssertFalse(tick(30_000_000_000, 30_000_000_000, 90_000_000_000))
        XCTAssertFalse(tick(31_000_000_000, 90_999_999_900, 91_000_000_000))
        XCTAssertTrue(tick(61_000_000_000, 121_000_000_000, 121_000_000_100))
    }

    func testRejectedSleepRetriesOnlyAfterAnotherGracePeriod() {
        let harness = Harness(unplugAwakeMinutes: 0)
        harness.mac.rejectSleep = true
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(30)
        XCTAssertEqual(harness.mac.sleepRequests, 1)
        harness.mac.rejectSleep = false
        harness.wait(20)
        XCTAssertEqual(harness.mac.sleepRequests, 1)
        harness.wait(10)
        XCTAssertEqual(harness.mac.sleepRequests, 2)
    }

    func testShortBackgroundWakeIsLeftAlone() {
        let harness = Harness(unplugAwakeMinutes: 0)
        harness.mac.unplug()
        harness.helperRuns()
        harness.mac.closeLid()
        XCTAssertTrue(harness.mac.asleep, "macOS sleeps on its own when the lid closes on battery")

        harness.mac.backgroundWake()
        harness.wait(20)

        XCTAssertEqual(harness.mac.sleepRequests, 0)
    }

    func testLidShutOnACKeepsRunning() {
        let harness = Harness()
        harness.mac.closeLid()
        harness.wait(3600)

        XCTAssertFalse(harness.mac.asleep)
        XCTAssertEqual(harness.mac.sleepRequests, 0)
        XCTAssertEqual(harness.lastOutcome?.mode, .awake)
    }

    func testOpenLidOnBatteryIsNeverPutToSleep() {
        let harness = Harness(unplugAwakeMinutes: 0)
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(3600)

        XCTAssertFalse(harness.mac.asleep)
        XCTAssertEqual(harness.mac.sleepRequests, 0)
        XCTAssertEqual(harness.lastOutcome?.mode, .normal)
    }

    func testReconnectingPowerWithinGraceCancelsTheSleepRequest() {
        let harness = Harness(unplugAwakeMinutes: 0)
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(20)

        harness.mac.plugIn()
        harness.helperRuns()
        harness.wait(600)

        XCTAssertFalse(harness.mac.asleep)
        XCTAssertEqual(harness.mac.sleepRequests, 0)
        XCTAssertEqual(harness.mac.sleepDisabled(), true)
    }

    func testOpeningTheLidWithinGraceCancelsTheSleepRequest() {
        let harness = Harness(unplugAwakeMinutes: 0)
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(20)

        harness.mac.openLid()
        harness.wait(600)

        XCTAssertFalse(harness.mac.asleep)
        XCTAssertEqual(harness.mac.sleepRequests, 0)
    }

    func testUnknownPowerSourceRestoresSleepWithoutForcingIt() {
        let harness = Harness()
        harness.mac.closeLid()
        harness.mac.powerSourceReadable = false
        harness.wait(120)

        XCTAssertEqual(harness.mac.sleepDisabled(), false)
        XCTAssertEqual(harness.mac.sleepRequests, 0)
        XCTAssertEqual(harness.lastOutcome?.mode, .error)
        XCTAssertEqual(harness.lastOutcome?.detail, "unknown power source; restored normal sleep")
    }
}

final class LidDisplaySleepTriggerTests: XCTestCase {
    private var trigger = LidDisplaySleepTrigger(settleSeconds: 1)

    override func setUp() {
        trigger = LidDisplaySleepTrigger(settleSeconds: 1)
    }

    private func tick(
        _ uptime: TimeInterval,
        closed: Bool? = true,
        sleepDisabled: Bool? = true,
        external: Bool = false
    ) -> Bool {
        trigger.shouldSleepDisplay(
            clamshellClosed: closed,
            sleepDisabled: sleepDisabled,
            hasExternalDisplay: external,
            uptime: uptime
        )
    }

    func testFiresOnceAfterTheLidHasBeenShutForAMoment() {
        XCTAssertFalse(tick(0, closed: false))
        XCTAssertFalse(tick(1))
        XCTAssertTrue(tick(2))
        XCTAssertFalse(tick(3))
        XCTAssertFalse(tick(600))
    }

    func testFiresAgainOnTheNextLidClose() {
        XCTAssertFalse(tick(0))
        XCTAssertTrue(tick(1))
        XCTAssertFalse(tick(2, closed: false))
        XCTAssertFalse(tick(3))
        XCTAssertTrue(tick(4))
    }

    func testLaunchingWithTheLidAlreadyShutFires() {
        XCTAssertFalse(tick(100))
        XCTAssertTrue(tick(101))
    }

    func testPluggingInAfterClosingTheLidFires() {
        XCTAssertFalse(tick(0, sleepDisabled: false))
        XCTAssertFalse(tick(5, sleepDisabled: false))
        XCTAssertFalse(tick(6, sleepDisabled: true))
        XCTAssertTrue(tick(7, sleepDisabled: true))
    }

    func testUnpluggingTheExternalDisplayBehindAShutLidFires() {
        XCTAssertFalse(tick(0, external: true))
        XCTAssertFalse(tick(60, external: true))
        XCTAssertFalse(tick(61, external: false))
        XCTAssertTrue(tick(62, external: false))
    }

    func testStaleHelperStatusOrUnknownLidDoesNothing() {
        XCTAssertFalse(tick(0, sleepDisabled: nil))
        XCTAssertFalse(tick(10, sleepDisabled: nil))
        XCTAssertFalse(tick(11, closed: nil))
        XCTAssertFalse(tick(20, closed: nil))
    }

    func testABriefFlickerDoesNotFire() {
        XCTAssertFalse(tick(0, external: true))
        XCTAssertFalse(tick(0.2, external: false))
        XCTAssertFalse(tick(0.6, external: true))
        XCTAssertFalse(tick(5, external: true))
    }
}

final class ConfigurationFallbackTests: XCTestCase {
    func testMissingOrCorruptConfigurationDecodesToNil() {
        XCTAssertNil(LidAwakeConfiguration.decode(nil))
        XCTAssertNil(LidAwakeConfiguration.decode(Data("{".utf8)))
        XCTAssertEqual(LidAwakeConfiguration.decode(Data(#"{"enabled":false}"#.utf8))?.enabled, false)
    }

    /// The helper treats an unreadable file as "off", so the first click on the menu's
    /// toggle has to turn the policy on instead of writing "off" again.
    func testTogglingFromTheUnreadableFallbackTurnsThePolicyOn() {
        var configuration = LidAwakeConfiguration.decode(nil) ?? .unreadableFallback
        XCTAssertFalse(configuration.enabled)
        configuration.enabled.toggle()
        XCTAssertTrue(configuration.enabled)
    }
}
