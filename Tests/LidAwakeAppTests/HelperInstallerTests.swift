import Foundation
import LidAwakeCore
import XCTest
@testable import LidAwakeApp

final class HelperInstallerTests: XCTestCase {
    private let configPath = "/tmp/lidawake-test-config.json"

    private func makeStatus(version: Int, age: TimeInterval, now: Date) -> HelperStatus {
        HelperStatus(
            version: version,
            policyEnabled: true,
            mode: .awake,
            powerSource: .ac,
            sleepDisabled: true,
            updatedAt: now.addingTimeInterval(-age),
            trigger: "timer"
        )
    }

    func testAssessReadinessReturnsReadyWhenInstalledAndFresh() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let installer = HelperInstaller(
            expectedVersion: 8,
            isExecutable: { _ in true },
            readPlistArguments: { _ in ["/helper", "--configuration", self.configPath] },
            readInstalledVersion: { "8" },
            readStatus: { self.makeStatus(version: 8, age: 5, now: now) },
            isDaemonLoaded: { false },
            notifyHelper: { XCTFail("Should not notify when already ready") },
            now: { now },
            systemUptime: { 500 },
            sleep: { _ in }
        )

        XCTAssertEqual(installer.assessReadiness(configurationPath: configPath), .ready)
        XCTAssertTrue(installer.waitUntilReady(configurationPath: configPath))
    }

    func testAssessReadinessWaitsWhenDaemonLoadedAndStaleThenSucceedsAfterPoke() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var polls = 0
        var pokes = 0
        let installer = HelperInstaller(
            expectedVersion: 8,
            startupWaitTimeout: 20,
            startupPollInterval: 0.5,
            rePokeInterval: 5,
            isExecutable: { _ in true },
            readPlistArguments: { _ in ["/helper", "--configuration", self.configPath] },
            readInstalledVersion: { "8" },
            readStatus: {
                polls += 1
                // Stale during assessment and first two wait polls, then fresh on third poll.
                return polls >= 4 ? self.makeStatus(version: 8, age: 0, now: now) : self.makeStatus(version: 8, age: 60, now: now)
            },
            isDaemonLoaded: { true },
            notifyHelper: { pokes += 1 },
            now: { now },
            systemUptime: { 500 },
            sleep: { _ in }
        )

        let readiness = installer.assessReadiness(configurationPath: configPath)
        XCTAssertEqual(readiness, .waitForStartup)
        XCTAssertTrue(installer.waitUntilReady(configurationPath: configPath, initialReadiness: readiness))
        XCTAssertEqual(pokes, 1)
    }

    func testAssessReadinessWaitsDuringEarlyBootAndRePokesBeforeBecomingReady() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var statusChecks = 0
        var pokes = 0
        var daemonLoaded = false
        let installer = HelperInstaller(
            expectedVersion: 8,
            earlyBootGraceSeconds: 90,
            startupWaitTimeout: 20,
            startupPollInterval: 1,
            rePokeInterval: 5,
            isExecutable: { _ in true },
            readPlistArguments: { _ in ["/helper", "--configuration", self.configPath] },
            readInstalledVersion: { "8" },
            readStatus: {
                statusChecks += 1
                if statusChecks == 4 { daemonLoaded = true }
                return statusChecks >= 8 ? self.makeStatus(version: 8, age: 0, now: now) : nil
            },
            isDaemonLoaded: { daemonLoaded },
            notifyHelper: { pokes += 1 },
            now: { now },
            systemUptime: { 12 },
            sleep: { _ in }
        )

        let readiness = installer.assessReadiness(configurationPath: configPath)
        XCTAssertEqual(readiness, .waitForStartup)
        XCTAssertTrue(installer.waitUntilReady(configurationPath: configPath, initialReadiness: readiness))
        XCTAssertEqual(pokes, 2)
    }

    func testAssessReadinessNeedsInstallWhenFreshStatusReportsOldVersion() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let installer = HelperInstaller(
            expectedVersion: 8,
            isExecutable: { _ in true },
            readPlistArguments: { _ in ["/helper", "--configuration", self.configPath] },
            readInstalledVersion: { "8" },
            readStatus: { self.makeStatus(version: 7, age: 2, now: now) },
            isDaemonLoaded: { true },
            notifyHelper: { XCTFail("Should not notify outdated running helper") },
            now: { now },
            systemUptime: { 10 },
            sleep: { _ in }
        )

        XCTAssertEqual(installer.assessReadiness(configurationPath: configPath), .needsInstall)
        XCTAssertFalse(installer.waitUntilReady(configurationPath: configPath))
    }

    func testAssessReadinessNeedsInstallOnMismatchesAndUnloadedAfterBoot() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let wrongVersion = HelperInstaller(
            expectedVersion: 8,
            isExecutable: { _ in true },
            readPlistArguments: { _ in ["/helper", "--configuration", self.configPath] },
            readInstalledVersion: { "7" },
            readStatus: { self.makeStatus(version: 8, age: 1, now: now) },
            isDaemonLoaded: { true },
            now: { now },
            systemUptime: { 10 },
            sleep: { _ in }
        )
        XCTAssertEqual(wrongVersion.assessReadiness(configurationPath: configPath), .needsInstall)

        let wrongPlist = HelperInstaller(
            expectedVersion: 8,
            isExecutable: { _ in true },
            readPlistArguments: { _ in ["/helper", "--configuration", "/other/config.json"] },
            readInstalledVersion: { "8" },
            readStatus: { self.makeStatus(version: 8, age: 1, now: now) },
            isDaemonLoaded: { true },
            now: { now },
            systemUptime: { 10 },
            sleep: { _ in }
        )
        XCTAssertEqual(wrongPlist.assessReadiness(configurationPath: configPath), .needsInstall)

        let unloadedStale = HelperInstaller(
            expectedVersion: 8,
            earlyBootGraceSeconds: 90,
            isExecutable: { _ in true },
            readPlistArguments: { _ in ["/helper", "--configuration", self.configPath] },
            readInstalledVersion: { "8" },
            readStatus: { self.makeStatus(version: 8, age: 60, now: now) },
            isDaemonLoaded: { false },
            now: { now },
            systemUptime: { 500 },
            sleep: { _ in }
        )
        XCTAssertEqual(unloadedStale.assessReadiness(configurationPath: configPath), .needsInstall)
    }

    func testWaitUntilReadyReturnsFalseOnTimeoutAndEarlyOnWrongVersion() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var sleepCount = 0
        var pokes = 0
        let wedged = HelperInstaller(
            expectedVersion: 8,
            startupWaitTimeout: 10,
            startupPollInterval: 1,
            rePokeInterval: 5,
            isExecutable: { _ in true },
            readPlistArguments: { _ in ["/helper", "--configuration", self.configPath] },
            readInstalledVersion: { "8" },
            readStatus: { self.makeStatus(version: 8, age: 60, now: now) },
            isDaemonLoaded: { true },
            notifyHelper: { pokes += 1 },
            now: { now },
            systemUptime: { 500 },
            sleep: { _ in sleepCount += 1 }
        )
        XCTAssertFalse(wedged.waitUntilReady(configurationPath: configPath, initialReadiness: .waitForStartup))
        XCTAssertEqual(sleepCount, 10)
        XCTAssertEqual(pokes, 2)

        var wrongVersionPolls = 0
        let wrongVersionAppears = HelperInstaller(
            expectedVersion: 8,
            startupWaitTimeout: 10,
            startupPollInterval: 1,
            rePokeInterval: 5,
            isExecutable: { _ in true },
            readPlistArguments: { _ in ["/helper", "--configuration", self.configPath] },
            readInstalledVersion: { "8" },
            readStatus: {
                wrongVersionPolls += 1
                return wrongVersionPolls >= 2 ? self.makeStatus(version: 7, age: 0, now: now) : self.makeStatus(version: 8, age: 60, now: now)
            },
            isDaemonLoaded: { true },
            notifyHelper: {},
            now: { now },
            systemUptime: { 500 },
            sleep: { _ in }
        )
        XCTAssertFalse(wrongVersionAppears.waitUntilReady(configurationPath: configPath, initialReadiness: .waitForStartup))
        XCTAssertEqual(wrongVersionPolls, 2)
    }

    func testInstallCommandSyntaxAndRetriesThroughBootoutAndError37() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("lidawake-installer-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        let helperDstDir = root.appendingPathComponent("PrivilegedHelperTools", isDirectory: true)
        let plistDstDir = root.appendingPathComponent("LaunchDaemons", isDirectory: true)
        let supportDir = root.appendingPathComponent("Support", isDirectory: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: plistDstDir, withIntermediateDirectories: true)

        let helperSrc = root.appendingPathComponent("LidAwakeHelper")
        let plistSrc = root.appendingPathComponent("helper.plist")
        let helperDst = helperDstDir.appendingPathComponent("com.kafeifei.LidAwake.helper")
        let plistDst = plistDstDir.appendingPathComponent("com.kafeifei.LidAwake.helper.plist")
        try Data("#!/bin/sh\necho 8\n".utf8).write(to: helperSrc)
        try Data("<plist/>".utf8).write(to: plistSrc)

        let logFile = root.appendingPathComponent("calls.log")
        let printCountFile = root.appendingPathComponent("print.count")
        let bootstrapCountFile = root.appendingPathComponent("bootstrap.count")
        let maxLoadedPollsFile = root.appendingPathComponent("max-loaded.txt")
        let maxBootstrapFailsFile = root.appendingPathComponent("max-bootstrap-fails.txt")

        let launchctlStub = binDir.appendingPathComponent("launchctl")
        let launchctlScript = """
        #!/bin/sh
        echo "launchctl $*" >> '\(logFile.path)'
        cmd="$1"
        if [ "$cmd" = "print" ]; then
            c=$(cat '\(printCountFile.path)' 2>/dev/null || echo 0)
            c=$((c + 1))
            echo "$c" > '\(printCountFile.path)'
            max=$(cat '\(maxLoadedPollsFile.path)')
            if [ "$c" -le "$max" ]; then
                exit 0
            fi
            exit 113
        fi
        if [ "$cmd" = "bootstrap" ]; then
            c=$(cat '\(bootstrapCountFile.path)' 2>/dev/null || echo 0)
            c=$((c + 1))
            echo "$c" > '\(bootstrapCountFile.path)'
            max=$(cat '\(maxBootstrapFailsFile.path)')
            if [ "$c" -le "$max" ]; then
                echo "Bootstrap failed: 37: Operation already in progress" >&2
                exit 37
            fi
            exit 0
        fi
        exit 0
        """
        try Data(launchctlScript.utf8).write(to: launchctlStub)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launchctlStub.path)

        let pmsetStub = binDir.appendingPathComponent("pmset")
        try Data("#!/bin/sh\necho \"pmset $*\" >> '\(logFile.path)'\nexit 0\n".utf8).write(to: pmsetStub)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pmsetStub.path)

        let sleepStub = binDir.appendingPathComponent("sleep")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: sleepStub)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sleepStub.path)

        let command = HelperInstaller.installCommand(
            helperSourcePath: helperSrc.path,
            renderedPlistPath: plistSrc.path,
            installedHelperPath: helperDst.path,
            installedPlistPath: plistDst.path,
            supportDirectory: supportDir.path,
            launchctlPath: launchctlStub.path,
            pmsetPath: pmsetStub.path,
            sleepPath: sleepStub.path,
            skipOwnerFlags: true
        )

        // Verify valid POSIX shell syntax.
        let syntax = runShell(["-n", "-c", command])
        XCTAssertEqual(syntax.status, 0, syntax.stderr)

        // Scenario A: old daemon lingers for 2 print checks; bootstrap hits error 37 twice then succeeds.
        try Data("2\n".utf8).write(to: maxLoadedPollsFile)
        try Data("2\n".utf8).write(to: maxBootstrapFailsFile)
        let okResult = runShell(["-c", command])
        XCTAssertEqual(okResult.status, 0, okResult.stderr)
        let callsA = try String(contentsOf: logFile, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(callsA.filter { $0.hasPrefix("launchctl bootstrap ") }.count, 3)
        XCTAssertEqual(callsA.filter { $0.hasPrefix("launchctl print ") }.count, 4)
        XCTAssertTrue(callsA.contains { $0 == "launchctl kickstart system/com.kafeifei.LidAwake.helper" })
        XCTAssertFalse(callsA.contains { $0.contains("kickstart -k") })
        XCTAssertTrue(fm.fileExists(atPath: helperDst.path))
        XCTAssertTrue(fm.fileExists(atPath: plistDst.path))

        // Scenario B: persistent error 37 fails cleanly with stderr after 15 attempts.
        try? fm.removeItem(at: logFile)
        try? fm.removeItem(at: printCountFile)
        try? fm.removeItem(at: bootstrapCountFile)
        try Data("0\n".utf8).write(to: maxLoadedPollsFile)
        try Data("99\n".utf8).write(to: maxBootstrapFailsFile)
        let failResult = runShell(["-c", command])
        XCTAssertNotEqual(failResult.status, 0)
        XCTAssertTrue(failResult.stderr.contains("37: Operation already in progress"), failResult.stderr)
        let callsB = try String(contentsOf: logFile, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(callsB.filter { $0.hasPrefix("launchctl bootstrap ") }.count, 15)

        // Scenario C: daemon stays loaded past initial 30 polls -> SIGKILL fallback runs before bootstrap.
        try? fm.removeItem(at: logFile)
        try? fm.removeItem(at: printCountFile)
        try? fm.removeItem(at: bootstrapCountFile)
        try Data("32\n".utf8).write(to: maxLoadedPollsFile)
        try Data("0\n".utf8).write(to: maxBootstrapFailsFile)
        let killResult = runShell(["-c", command])
        XCTAssertEqual(killResult.status, 0, killResult.stderr)
        let callsC = try String(contentsOf: logFile, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertTrue(callsC.contains { $0 == "launchctl kill SIGKILL system/com.kafeifei.LidAwake.helper" })
    }

    private func runShell(_ arguments: [String]) -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = arguments
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (
                process.terminationStatus,
                String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? ""
            )
        } catch {
            return (-1, "", error.localizedDescription)
        }
    }
}
