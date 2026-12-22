import XCTest
@testable import LidAwakeCore

final class LidAwakeCoreTests: XCTestCase {
    func testConfigurationPathUsesProvidedHomeDirectory() {
        XCTAssertEqual(
            LidAwakePaths.configurationPath(
                inHomeDirectory: URL(fileURLWithPath: "/Users/example", isDirectory: true)
            ),
            "/Users/example/Library/Application Support/LidAwake/config.json"
        )
    }

    func testRendersPortableHelperConfigurationPath() throws {
        let template: [String: Any] = [
            "Label": LidAwakeProtocol.helperLabel,
            "ProgramArguments": [
                "/Library/PrivilegedHelperTools/\(LidAwakeProtocol.helperLabel)",
                "--configuration",
                HelperPlistRenderer.configurationPlaceholder,
            ],
        ]
        let templateData = try PropertyListSerialization.data(
            fromPropertyList: template,
            format: .xml,
            options: 0
        )

        let renderedData = try HelperPlistRenderer.render(
            templateData: templateData,
            configurationPath: "/Users/example/Library/Application Support/LidAwake/config.json"
        )
        let rendered = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: renderedData, format: nil) as? [String: Any]
        )
        let arguments = try XCTUnwrap(rendered["ProgramArguments"] as? [String])
        XCTAssertEqual(arguments.last, "/Users/example/Library/Application Support/LidAwake/config.json")
        XCTAssertFalse(arguments.contains(HelperPlistRenderer.configurationPlaceholder))
    }

    func testRejectsRelativeHelperConfigurationPath() throws {
        let template = try PropertyListSerialization.data(
            fromPropertyList: [
                "ProgramArguments": [HelperPlistRenderer.configurationPlaceholder],
            ],
            format: .xml,
            options: 0
        )

        XCTAssertThrowsError(
            try HelperPlistRenderer.render(
                templateData: template,
                configurationPath: "relative/config.json"
            )
        )
    }

    func testHelperVersionIsEight() {
        XCTAssertEqual(LidAwakeProtocol.helperVersion, 8)
    }

    func testACDisablesSleep() {
        XCTAssertTrue(LidAwakePolicy.shouldDisableSleep(for: .ac))
        XCTAssertFalse(LidAwakePolicy.shouldDisableSleep(for: .ac, policyEnabled: false))
    }

    func testBatteryAndUnknownRestoreNormalSleep() {
        XCTAssertFalse(LidAwakePolicy.shouldDisableSleep(for: .battery))
        XCTAssertFalse(LidAwakePolicy.shouldDisableSleep(for: .unknown))
    }

    func testShouldDisableSleepTruthTable() {
        XCTAssertTrue(LidAwakePolicy.shouldDisableSleep(for: .ac, policyEnabled: true, unplugGraceActive: false))
        XCTAssertTrue(LidAwakePolicy.shouldDisableSleep(for: .ac, policyEnabled: true, unplugGraceActive: true))
        XCTAssertFalse(LidAwakePolicy.shouldDisableSleep(for: .ac, policyEnabled: false, unplugGraceActive: true))

        XCTAssertTrue(LidAwakePolicy.shouldDisableSleep(for: .battery, policyEnabled: true, unplugGraceActive: true))
        XCTAssertFalse(LidAwakePolicy.shouldDisableSleep(for: .battery, policyEnabled: true, unplugGraceActive: false))
        XCTAssertFalse(LidAwakePolicy.shouldDisableSleep(for: .battery, policyEnabled: false, unplugGraceActive: true))

        XCTAssertFalse(LidAwakePolicy.shouldDisableSleep(for: .unknown, policyEnabled: true, unplugGraceActive: true))
        XCTAssertFalse(LidAwakePolicy.shouldDisableSleep(for: .unknown, policyEnabled: false, unplugGraceActive: true))
    }

    func testUnplugAwakeDurationPresetsAndFormatting() {
        XCTAssertEqual(UnplugAwakeDuration.allCases.map(\.minutes), [0, 5, 10, 15, 30, 60, 120])
        XCTAssertEqual(UnplugAwakeDuration.off.title, "关闭")
        XCTAssertEqual(UnplugAwakeDuration.fiveMinutes.title, "5 分钟")
        XCTAssertEqual(UnplugAwakeDuration.oneHour.title, "1 小时")
        XCTAssertEqual(UnplugAwakeDuration.twoHours.title, "2 小时")
        XCTAssertEqual(UnplugAwakeDuration.title(forMinutes: -10), "关闭")
        XCTAssertEqual(UnplugAwakeDuration.title(forMinutes: 45), "45 分钟")
        XCTAssertEqual(UnplugAwakeDuration.title(forMinutes: 90), "1 小时 30 分钟")
        XCTAssertEqual(UnplugAwakeDuration.title(forMinutes: 180), "2 小时")
        XCTAssertEqual(UnplugAwakeDuration.shortTitle(forMinutes: 0), "")
        XCTAssertEqual(UnplugAwakeDuration.shortTitle(forMinutes: 5), "5m")
        XCTAssertEqual(UnplugAwakeDuration.shortTitle(forMinutes: 10), "10m")
        XCTAssertEqual(UnplugAwakeDuration.shortTitle(forMinutes: 15), "15m")
        XCTAssertEqual(UnplugAwakeDuration.shortTitle(forMinutes: 30), "30m")
        XCTAssertEqual(UnplugAwakeDuration.shortTitle(forMinutes: 60), "1h")
        XCTAssertEqual(UnplugAwakeDuration.shortTitle(forMinutes: 90), "1h30m")
        XCTAssertEqual(UnplugAwakeDuration.shortTitle(forMinutes: 120), "2h")
        XCTAssertEqual(UnplugAwakeDuration.shortTitle(forMinutes: 180), "2h")
    }

    func testRemainingDisplayMinutesBoundaries() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(LidAwakePolicy.remainingDisplayMinutes(until: now.addingTimeInterval(-5), now: now), 0)
        XCTAssertEqual(LidAwakePolicy.remainingDisplayMinutes(until: now, now: now), 0)
        XCTAssertEqual(LidAwakePolicy.remainingDisplayMinutes(until: now.addingTimeInterval(1), now: now), 0)
        XCTAssertEqual(LidAwakePolicy.remainingDisplayMinutes(until: now.addingTimeInterval(59), now: now), 0)
        XCTAssertEqual(LidAwakePolicy.remainingDisplayMinutes(until: now.addingTimeInterval(60), now: now), 1)
        XCTAssertEqual(LidAwakePolicy.remainingDisplayMinutes(until: now.addingTimeInterval(89), now: now), 1)
        XCTAssertEqual(LidAwakePolicy.remainingDisplayMinutes(until: now.addingTimeInterval(90), now: now), 2)
        XCTAssertEqual(LidAwakePolicy.remainingDisplayMinutes(until: now.addingTimeInterval(270), now: now), 5)
        XCTAssertEqual(LidAwakePolicy.remainingDisplayMinutes(until: now.addingTimeInterval(300), now: now), 5)
        XCTAssertEqual(LidAwakePolicy.remainingDisplayMinutes(until: now.addingTimeInterval(7_200), now: now), 120)
    }

    func testConfigurationDefaultsClampingLegacyDecodeAndRoundTrip() throws {
        XCTAssertEqual(LidAwakeConfiguration().unplugAwakeMinutes, 5)
        XCTAssertEqual(LidAwakeConfiguration(unplugAwakeMinutes: -10).unplugAwakeMinutes, 0)
        XCTAssertEqual(LidAwakeConfiguration(unplugAwakeMinutes: 180).unplugAwakeMinutes, 120)

        let minimalLegacy = try JSONDecoder().decode(
            LidAwakeConfiguration.self,
            from: Data(#"{"enabled":true}"#.utf8)
        )
        XCTAssertTrue(minimalLegacy.enabled)
        XCTAssertEqual(minimalLegacy.unplugAwakeMinutes, 5)
        XCTAssertNil(minimalLegacy.unplugAwakeCancelToken)
        XCTAssertEqual(minimalLegacy.batteryAwakeMinimumPercent, 20)

        let sessionLegacy = try JSONDecoder().decode(
            LidAwakeConfiguration.self,
            from: Data(#"{"enabled":true,"batteryAwakeUntil":"2026-12-20T12:00:00Z"}"#.utf8)
        )
        XCTAssertTrue(sessionLegacy.enabled)
        XCTAssertEqual(sessionLegacy.unplugAwakeMinutes, 5)
        XCTAssertNil(sessionLegacy.unplugAwakeCancelToken)
        XCTAssertEqual(sessionLegacy.batteryAwakeMinimumPercent, 20)

        let clampedDecoded = try JSONDecoder().decode(
            LidAwakeConfiguration.self,
            from: Data(#"{"enabled":true,"unplugAwakeMinutes":240}"#.utf8)
        )
        XCTAssertEqual(clampedDecoded.unplugAwakeMinutes, 120)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let original = LidAwakeConfiguration(
            enabled: true,
            unplugAwakeMinutes: 30,
            unplugAwakeCancelToken: "cancel-1",
            batteryAwakeMinimumPercent: 25
        )
        let decoded = try decoder.decode(LidAwakeConfiguration.self, from: encoder.encode(original))
        XCTAssertEqual(decoded.enabled, true)
        XCTAssertEqual(decoded.unplugAwakeMinutes, 30)
        XCTAssertEqual(decoded.unplugAwakeCancelToken, "cancel-1")
        XCTAssertEqual(decoded.batteryAwakeMinimumPercent, 25)
    }

    func testHelperStatusDefaultsUnplugMinutesWhenOmitted() throws {
        let legacyJSON = #"""
        {
            "version": 7,
            "policyEnabled": true,
            "mode": "awake",
            "powerSource": "ac",
            "sleepDisabled": true,
            "batteryFlow": "charging",
            "updatedAt": "2026-12-20T12:00:00Z",
            "trigger": "startup"
        }
        """#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let status = try decoder.decode(HelperStatus.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(status.version, 7)
        XCTAssertEqual(status.unplugAwakeMinutes, 5)
    }

    func testUnplugAwakeTrackerDefaultGraceAndExpiry() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var tracker = UnplugAwakeTracker()

        XCTAssertEqual(
            tracker.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: t0),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: nil, stopReason: nil)
        )

        let unplug = t0.addingTimeInterval(10)
        let deadline = unplug.addingTimeInterval(300)
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: unplug),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: deadline, stopReason: nil)
        )
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 79, now: deadline.addingTimeInterval(-1)),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: deadline, stopReason: nil)
        )
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 78, now: deadline),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: .expired)
        )
    }

    func testUnplugAwakeTrackerResetsOnACMidCountdownAndAfterExpiry() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var tracker = UnplugAwakeTracker()

        _ = tracker.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: t0)
        _ = tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: t0.addingTimeInterval(10))

        XCTAssertEqual(
            tracker.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: t0.addingTimeInterval(200)),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: nil, stopReason: nil)
        )
        let secondUnplug = t0.addingTimeInterval(220)
        let secondDeadline = secondUnplug.addingTimeInterval(300)
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: secondUnplug),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: secondDeadline, stopReason: nil)
        )

        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: secondDeadline),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: .expired)
        )
        XCTAssertEqual(
            tracker.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: secondDeadline.addingTimeInterval(10)),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: nil, stopReason: nil)
        )
        let thirdUnplug = secondDeadline.addingTimeInterval(20)
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: thirdUnplug),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: thirdUnplug.addingTimeInterval(300), stopReason: nil)
        )
    }

    func testUnplugAwakeTrackerStartupOnBatteryAndZeroMinutes() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var coldBattery = UnplugAwakeTracker()
        XCTAssertEqual(
            coldBattery.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: t0),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: nil)
        )

        var zeroGrace = UnplugAwakeTracker()
        _ = zeroGrace.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 0, batteryPercent: 80, now: t0)
        XCTAssertEqual(
            zeroGrace.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 0, batteryPercent: 80, now: t0.addingTimeInterval(5)),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: nil)
        )
    }

    func testUnplugAwakeTrackerDurationChangesAndMaxCap() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var tracker = UnplugAwakeTracker()

        _ = tracker.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: t0)
        let unplug = t0.addingTimeInterval(10)
        _ = tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: unplug)
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 30, batteryPercent: 80, now: unplug.addingTimeInterval(200)),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: unplug.addingTimeInterval(1_800), stopReason: nil)
        )

        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 180, batteryPercent: 80, now: unplug.addingTimeInterval(210)),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: unplug.addingTimeInterval(7_200), stopReason: nil)
        )

        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 2, batteryPercent: 80, now: unplug.addingTimeInterval(220)),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: .expired)
        )
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 60, batteryPercent: 80, now: unplug.addingTimeInterval(230)),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: .expired)
        )

        _ = tracker.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: unplug.addingTimeInterval(300))
        let unplug2 = unplug.addingTimeInterval(310)
        _ = tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: unplug2)
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 0, batteryPercent: 80, now: unplug2.addingTimeInterval(10)),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: nil)
        )
    }

    func testUnplugAwakeTrackerLowBatteryCutoffAndReset() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var tracker = UnplugAwakeTracker()

        _ = tracker.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 30, batteryPercent: 25, now: t0)
        let unplug = t0.addingTimeInterval(10)
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 30, batteryPercent: 25, now: unplug),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: unplug.addingTimeInterval(1_800), stopReason: nil)
        )
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 30, batteryPercent: 20, now: unplug.addingTimeInterval(20)),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: .lowBattery)
        )
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 30, batteryPercent: 30, now: unplug.addingTimeInterval(30)),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: .lowBattery)
        )
        XCTAssertEqual(
            tracker.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 30, batteryPercent: 35, now: unplug.addingTimeInterval(40)),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: nil, stopReason: nil)
        )
        let unplug2 = unplug.addingTimeInterval(50)
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 30, batteryPercent: 35, now: unplug2),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: unplug2.addingTimeInterval(1_800), stopReason: nil)
        )
    }

    func testUnplugAwakeTrackerCancelTokenPolicyUnknownAndClockJump() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        var tracker = UnplugAwakeTracker()
        _ = tracker.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 10, cancelToken: "stale", batteryPercent: 80, now: t0)
        let unplug1 = t0.addingTimeInterval(10)
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 10, cancelToken: "stale", batteryPercent: 80, now: unplug1),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: unplug1.addingTimeInterval(600), stopReason: nil)
        )
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 10, cancelToken: "stop-1", batteryPercent: 80, now: unplug1.addingTimeInterval(20)),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: .cancelled)
        )
        _ = tracker.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 10, cancelToken: "stop-1", batteryPercent: 80, now: unplug1.addingTimeInterval(30))
        let unplug2 = unplug1.addingTimeInterval(40)
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 10, cancelToken: "stop-1", batteryPercent: 80, now: unplug2),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: unplug2.addingTimeInterval(600), stopReason: nil)
        )

        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: false, unplugAwakeMinutes: 10, cancelToken: "stop-1", batteryPercent: 80, now: unplug2.addingTimeInterval(10)),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: nil)
        )
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 10, cancelToken: "stop-1", batteryPercent: 80, now: unplug2.addingTimeInterval(20)),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: nil)
        )

        _ = tracker.evaluate(powerSource: .ac, policyEnabled: false, unplugAwakeMinutes: 10, batteryPercent: 80, now: unplug2.addingTimeInterval(30))
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 10, batteryPercent: 80, now: unplug2.addingTimeInterval(40)),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: nil)
        )

        _ = tracker.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 10, batteryPercent: 80, now: unplug2.addingTimeInterval(50))
        XCTAssertEqual(
            tracker.evaluate(powerSource: .unknown, policyEnabled: true, unplugAwakeMinutes: 10, batteryPercent: 80, now: unplug2.addingTimeInterval(60)),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: nil)
        )
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 10, batteryPercent: 80, now: unplug2.addingTimeInterval(70)),
            UnplugAwakeDecision(shouldDisableSleep: false, activeUntil: nil, stopReason: nil)
        )

        _ = tracker.evaluate(powerSource: .ac, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: t0)
        _ = tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: t0.addingTimeInterval(100))
        let jumpedBack = t0.addingTimeInterval(-500)
        XCTAssertEqual(
            tracker.evaluate(powerSource: .battery, policyEnabled: true, unplugAwakeMinutes: 5, batteryPercent: 80, now: jumpedBack),
            UnplugAwakeDecision(shouldDisableSleep: true, activeUntil: jumpedBack.addingTimeInterval(300), stopReason: nil)
        )
    }

    func testParsesSleepDisabledFromPMSetOutput() {
        XCTAssertEqual(
            LidAwakePolicy.parseSleepDisabled(fromPMSetOutput: "System-wide power settings:\n SleepDisabled\t\t1\n"),
            true
        )
        XCTAssertEqual(
            LidAwakePolicy.parseSleepDisabled(fromPMSetOutput: "System-wide power settings:\n SleepDisabled 0\n"),
            false
        )
        XCTAssertNil(LidAwakePolicy.parseSleepDisabled(fromPMSetOutput: "Currently in use:\n sleep 1\n"))
    }

    func testSleepsDisplayOnlyOnClosedLidWithSleepDisabledAndNoExternalDisplay() {
        XCTAssertTrue(
            LidAwakePolicy.shouldSleepDisplayOnLidClose(
                clamshellClosed: true,
                sleepDisabled: true,
                hasExternalDisplay: false
            )
        )
        XCTAssertFalse(
            LidAwakePolicy.shouldSleepDisplayOnLidClose(
                clamshellClosed: false,
                sleepDisabled: true,
                hasExternalDisplay: false
            )
        )
        XCTAssertFalse(
            LidAwakePolicy.shouldSleepDisplayOnLidClose(
                clamshellClosed: true,
                sleepDisabled: nil,
                hasExternalDisplay: false
            )
        )
        XCTAssertFalse(
            LidAwakePolicy.shouldSleepDisplayOnLidClose(
                clamshellClosed: true,
                sleepDisabled: false,
                hasExternalDisplay: false
            )
        )
        XCTAssertFalse(
            LidAwakePolicy.shouldSleepDisplayOnLidClose(
                clamshellClosed: true,
                sleepDisabled: true,
                hasExternalDisplay: true
            )
        )
    }

    func testBatteryPowerSignAndFlow() {
        XCTAssertEqual(
            LidAwakePolicy.batteryWatts(voltageMillivolts: 12_000, currentMilliamps: 1_000),
            12,
            accuracy: 0.001
        )
        XCTAssertEqual(
            LidAwakePolicy.batteryWatts(voltageMillivolts: 12_000, currentMilliamps: -1_000),
            -12,
            accuracy: 0.001
        )
        XCTAssertEqual(LidAwakePolicy.batteryFlow(forWatts: 10), .charging)
        XCTAssertEqual(LidAwakePolicy.batteryFlow(forWatts: -10), .discharging)
        XCTAssertEqual(LidAwakePolicy.batteryFlow(forWatts: 0), .idle)
        XCTAssertEqual(LidAwakePolicy.batteryFlow(forWatts: nil), .unknown)
    }

    func testBatteryFlowResolutionUsesOnePointFiveWattThreshold() {
        XCTAssertEqual(
            LidAwakePolicy.resolvedBatteryFlow(
                systemLoadWatts: 30,
                externalInputWatts: 20,
                displayedBatteryWatts: 1,
                systemIsCharging: true
            ),
            .discharging
        )
        XCTAssertEqual(
            LidAwakePolicy.resolvedBatteryFlow(
                systemLoadWatts: 20,
                externalInputWatts: 50,
                displayedBatteryWatts: 1,
                systemIsCharging: false
            ),
            .charging
        )
        XCTAssertEqual(
            LidAwakePolicy.resolvedBatteryFlow(
                systemLoadWatts: 20,
                externalInputWatts: 22.5,
                displayedBatteryWatts: 1,
                systemIsCharging: false
            ),
            .idle
        )
        XCTAssertEqual(
            LidAwakePolicy.resolvedBatteryFlow(
                systemLoadWatts: nil,
                externalInputWatts: nil,
                displayedBatteryWatts: nil,
                systemIsCharging: false
            ),
            .idle
        )
    }

    func testBatteryFlowResolverRejectsUnsynchronizedSingleFrameEvidence() {
        var resolver = BatteryFlowResolver()
        let samples: [(system: Double, input: Double, battery: Double)] = [
            (14.453, 12.499, 0.524),
            (27.898, 30.707, 0.548),
            (30.707, 27.169, 0.549),
            (28.603, 39.812, 0.545),
            (39.812, 46.032, 0.618),
            (46.032, 41.950, 0.615),
            (35.986, 35.377, 0.597),
            (16.403, 18.741, 0.553),
            (18.741, 20.616, 0.590),
            (20.616, 32.200, 0.575),
            (32.200, 19.786, 0.576),
        ]

        for sample in samples {
            XCTAssertEqual(
                resolver.resolve(
                    systemLoadWatts: sample.system,
                    externalInputWatts: sample.input,
                    displayedBatteryWatts: sample.battery,
                    systemIsCharging: false,
                    isOnACPower: true
                ),
                .idle
            )
        }
    }

    func testBatteryFlowResolverConfirmsPersistentChangesAndHandlesACDisconnect() {
        var resolver = BatteryFlowResolver()
        XCTAssertEqual(
            resolver.resolve(
                systemLoadWatts: 20,
                externalInputWatts: 20,
                displayedBatteryWatts: 1,
                systemIsCharging: false,
                isOnACPower: true
            ),
            .idle
        )

        for sample in 1...3 {
            XCTAssertEqual(
                resolver.resolve(
                    systemLoadWatts: 20,
                    externalInputWatts: 50,
                    displayedBatteryWatts: 1,
                    systemIsCharging: false,
                    isOnACPower: true
                ),
                sample < 3 ? .idle : .charging
            )
        }

        XCTAssertEqual(
            resolver.resolve(
                systemLoadWatts: 40,
                externalInputWatts: 20,
                displayedBatteryWatts: 1,
                systemIsCharging: false,
                isOnACPower: true
            ),
            .charging
        )

        for sample in 1...3 {
            XCTAssertEqual(
                resolver.resolve(
                    systemLoadWatts: 20,
                    externalInputWatts: 20,
                    displayedBatteryWatts: 1,
                    systemIsCharging: false,
                    isOnACPower: true
                ),
                sample < 3 ? .charging : .idle
            )
        }

        XCTAssertEqual(
            resolver.resolve(
                systemLoadWatts: 40,
                externalInputWatts: 0,
                displayedBatteryWatts: 1,
                systemIsCharging: false,
                isOnACPower: false
            ),
            .discharging
        )
    }

    func testChargeTimeUsesConfiguredTarget() {
        XCTAssertEqual(
            BatteryChargeTimeEstimator.minutesToTarget(
                currentPercentage: 60,
                targetPercentage: 80,
                systemMinutesToFull: 120
            ),
            60
        )
        XCTAssertEqual(
            BatteryChargeTimeEstimator.minutesToTarget(
                currentPercentage: 60,
                targetPercentage: 100,
                systemMinutesToFull: 120
            ),
            120
        )
        XCTAssertEqual(
            BatteryChargeTimeEstimator.minutesToTarget(
                currentPercentage: 85,
                targetPercentage: 85,
                systemMinutesToFull: 120
            ),
            0
        )
        XCTAssertNil(
            BatteryChargeTimeEstimator.minutesToTarget(
                currentPercentage: 60,
                targetPercentage: 85,
                systemMinutesToFull: nil
            )
        )
    }
}
