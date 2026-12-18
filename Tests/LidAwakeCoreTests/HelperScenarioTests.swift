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

    /// A background wake: the Mac runs for a while with the lid still shut.
    func backgroundWake() {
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
    func awakeUptime() -> TimeInterval { uptime }

    func setSleepDisabled(_ disabled: Bool) -> String? {
        // Deliberately no clamshell evaluation here.
        sleepDisabledFlag = disabled
        return nil
    }

    func requestSleep() -> String? {
        sleepRequests += 1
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

    init(lidClosedGraceSeconds: TimeInterval = 30) {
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

    func startBatterySession(minutes: Int) {
        configuration.batteryAwakeUntil = now.addingTimeInterval(TimeInterval(minutes * 60))
        helperRuns()
    }
}

final class HelperScenarioTests: XCTestCase {
    // MARK: The lid is shut and nothing may keep the Mac awake on battery

    /// The incident: lid shut on AC, the plug is pulled, the Mac ran until the battery was empty.
    func testUnpluggingWithLidAlreadyShutPutsTheMacToSleep() {
        let harness = Harness()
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
        let harness = Harness(lidClosedGraceSeconds: .infinity)
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(8 * 3600)

        XCTAssertEqual(harness.mac.sleepDisabled(), false)
        XCTAssertFalse(harness.mac.asleep)
    }

    func testBatterySessionExpiringBehindShutLidPutsTheMacToSleep() {
        let harness = Harness()
        harness.mac.unplug()
        harness.helperRuns()
        harness.startBatterySession(minutes: 30)
        harness.mac.closeLid()
        harness.wait(29 * 60)
        XCTAssertFalse(harness.mac.asleep, "the session keeps the Mac running")
        XCTAssertEqual(harness.mac.sleepRequests, 0)

        harness.wait(2 * 60)

        XCTAssertTrue(harness.mac.asleep)
        XCTAssertEqual(harness.lastOutcome?.batteryAwakeStopReason, .expired)
    }

    func testBatterySessionEndingOnLowBatteryBehindShutLidPutsTheMacToSleep() {
        let harness = Harness()
        harness.mac.unplug()
        harness.helperRuns()
        harness.startBatterySession(minutes: 120)
        harness.mac.closeLid()
        harness.wait(600)
        XCTAssertFalse(harness.mac.asleep)

        harness.mac.percent = 20
        harness.wait(60)

        XCTAssertTrue(harness.mac.asleep)
        XCTAssertEqual(harness.lastOutcome?.batteryAwakeStopReason, .lowBattery)
    }

    func testBackgroundWakeLongerThanGraceIsSentBackToSleep() {
        let harness = Harness()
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

    func testShortBackgroundWakeIsLeftAlone() {
        let harness = Harness()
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
        let harness = Harness()
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(3600)

        XCTAssertFalse(harness.mac.asleep)
        XCTAssertEqual(harness.mac.sleepRequests, 0)
        XCTAssertEqual(harness.lastOutcome?.mode, .normal)
    }

    func testReconnectingPowerWithinGraceCancelsTheSleepRequest() {
        let harness = Harness()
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
        let harness = Harness()
        harness.mac.closeLid()
        harness.mac.unplug()
        harness.helperRuns()
        harness.wait(20)

        harness.mac.openLid()
        harness.wait(600)

        XCTAssertFalse(harness.mac.asleep)
        XCTAssertEqual(harness.mac.sleepRequests, 0)
    }

    func testActiveBatterySessionBehindShutLidKeepsRunning() {
        let harness = Harness()
        harness.mac.unplug()
        harness.helperRuns()
        harness.startBatterySession(minutes: 60)
        harness.mac.closeLid()
        harness.wait(30 * 60)

        XCTAssertFalse(harness.mac.asleep)
        XCTAssertEqual(harness.mac.sleepRequests, 0)
        XCTAssertEqual(harness.lastOutcome?.mode, .awake)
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

    func testLowBatterySessionIsNotResurrectedByRecharging() {
        let harness = Harness()
        harness.mac.unplug()
        harness.helperRuns()
        harness.startBatterySession(minutes: 120)
        harness.mac.percent = 20
        harness.wait(10)
        XCTAssertEqual(harness.mac.sleepDisabled(), false)

        harness.mac.percent = 60
        harness.wait(10)

        XCTAssertEqual(harness.mac.sleepDisabled(), false)
        XCTAssertEqual(harness.lastOutcome?.batteryAwakeStopReason, .lowBattery)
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
