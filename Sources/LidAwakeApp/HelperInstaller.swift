import AppKit
import CoreFoundation
import Foundation
import LidAwakeCore

enum HelperReadiness: Equatable {
    case ready
    case waitForStartup
    case needsInstall
}

final class HelperInstaller: @unchecked Sendable {
    private let expectedVersion: Int
    private let helperLabel: String
    private let installedHelperPath: String
    private let installedPlistPath: String
    private let freshStatusThreshold: TimeInterval
    private let earlyBootGraceSeconds: TimeInterval
    private let startupWaitTimeout: TimeInterval
    private let startupPollInterval: TimeInterval
    private let rePokeInterval: TimeInterval

    private let isExecutable: (String) -> Bool
    private let readPlistArguments: (String) -> [String]?
    private let readInstalledVersion: () -> String?
    private let readStatus: () -> HelperStatus?
    private let isDaemonLoaded: () -> Bool
    private let notifyHelper: () -> Void
    private let now: () -> Date
    private let systemUptime: () -> TimeInterval
    private let sleep: (TimeInterval) -> Void

    init(
        expectedVersion: Int = AppConstants.helperVersion,
        helperLabel: String = AppConstants.helperLabel,
        installedHelperPath: String = AppConstants.installedHelperPath,
        installedPlistPath: String = AppConstants.installedPlistPath,
        freshStatusThreshold: TimeInterval = 25,
        earlyBootGraceSeconds: TimeInterval = 90,
        startupWaitTimeout: TimeInterval = 20,
        startupPollInterval: TimeInterval = 0.5,
        rePokeInterval: TimeInterval = 5,
        isExecutable: ((String) -> Bool)? = nil,
        readPlistArguments: ((String) -> [String]?)? = nil,
        readInstalledVersion: (() -> String?)? = nil,
        readStatus: (() -> HelperStatus?)? = nil,
        isDaemonLoaded: (() -> Bool)? = nil,
        notifyHelper: (() -> Void)? = nil,
        now: (() -> Date)? = nil,
        systemUptime: (() -> TimeInterval)? = nil,
        sleep: ((TimeInterval) -> Void)? = nil
    ) {
        self.expectedVersion = expectedVersion
        self.helperLabel = helperLabel
        self.installedHelperPath = installedHelperPath
        self.installedPlistPath = installedPlistPath
        self.freshStatusThreshold = freshStatusThreshold
        self.earlyBootGraceSeconds = earlyBootGraceSeconds
        self.startupWaitTimeout = startupWaitTimeout
        self.startupPollInterval = startupPollInterval
        self.rePokeInterval = rePokeInterval

        self.isExecutable = isExecutable ?? { path in
            FileManager.default.isExecutableFile(atPath: path)
        }
        self.readPlistArguments = readPlistArguments ?? { path in
            guard let plist = NSDictionary(contentsOfFile: path) else { return nil }
            return plist["ProgramArguments"] as? [String]
        }
        self.readInstalledVersion = readInstalledVersion ?? {
            Self.defaultReadInstalledVersion(atPath: installedHelperPath)
        }
        self.readStatus = readStatus ?? {
            Self.defaultReadStatus(atPath: AppConstants.statusPath)
        }
        self.isDaemonLoaded = isDaemonLoaded ?? {
            Self.defaultIsDaemonLoaded(helperLabel: helperLabel)
        }
        self.notifyHelper = notifyHelper ?? {
            CFNotificationCenterPostNotification(
                CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(LidAwakePaths.configurationChangedNotification as CFString),
                nil,
                nil,
                true
            )
        }
        self.now = now ?? { Date() }
        self.systemUptime = systemUptime ?? { ProcessInfo.processInfo.systemUptime }
        self.sleep = sleep ?? { Thread.sleep(forTimeInterval: $0) }
    }

    func assessReadiness(configurationPath: String) -> HelperReadiness {
        guard isExecutable(installedHelperPath),
              let arguments = readPlistArguments(installedPlistPath),
              arguments.contains(configurationPath),
              readInstalledVersion() == String(expectedVersion) else {
            return .needsInstall
        }

        if let status = readStatus(),
           now().timeIntervalSince(status.updatedAt) < freshStatusThreshold {
            return status.version == expectedVersion ? .ready : .needsInstall
        }

        if isDaemonLoaded() || systemUptime() < earlyBootGraceSeconds {
            return .waitForStartup
        }
        return .needsInstall
    }

    func waitUntilReady(
        configurationPath: String,
        initialReadiness: HelperReadiness? = nil
    ) -> Bool {
        let readiness = initialReadiness ?? assessReadiness(configurationPath: configurationPath)
        switch readiness {
        case .ready:
            return true
        case .needsInstall:
            return false
        case .waitForStartup:
            notifyHelper()
            var elapsed: TimeInterval = 0
            var didRePoke = false
            while elapsed < startupWaitTimeout {
                sleep(startupPollInterval)
                elapsed += startupPollInterval

                if let status = readStatus(),
                   now().timeIntervalSince(status.updatedAt) < freshStatusThreshold {
                    return status.version == expectedVersion
                }

                let loaded = isDaemonLoaded()
                if !loaded && systemUptime() >= earlyBootGraceSeconds {
                    return false
                }
                if !didRePoke && loaded && elapsed >= rePokeInterval {
                    didRePoke = true
                    notifyHelper()
                }
            }
            return false
        }
    }

    static func installCommand(
        helperSourcePath: String,
        renderedPlistPath: String,
        installedHelperPath: String = AppConstants.installedHelperPath,
        installedPlistPath: String = AppConstants.installedPlistPath,
        supportDirectory: String = LidAwakePaths.systemSupportDirectory,
        helperLabel: String = AppConstants.helperLabel,
        mkdirPath: String = "/bin/mkdir",
        launchctlPath: String = "/bin/launchctl",
        pmsetPath: String = "/usr/bin/pmset",
        installPath: String = "/usr/bin/install",
        sleepPath: String = "/bin/sleep",
        skipOwnerFlags: Bool = false
    ) -> String {
        let installedHelperDir = (installedHelperPath as NSString).deletingLastPathComponent
        let target = "system/" + helperLabel
        let quotedTarget = ShellEscaping.shellQuote(target)
        let quotedPlist = ShellEscaping.shellQuote(installedPlistPath)
        let ownerFlags = skipOwnerFlags ? "" : "-o root -g wheel "
        let mkdir = ShellEscaping.shellQuote(mkdirPath)
        let launchctl = ShellEscaping.shellQuote(launchctlPath)
        let pmset = ShellEscaping.shellQuote(pmsetPath)
        let install = ShellEscaping.shellQuote(installPath)
        let sleep = ShellEscaping.shellQuote(sleepPath)

        let commands = [
            "set -e",
            "\(mkdir) -p " + ShellEscaping.shellQuote(installedHelperDir),
            "\(mkdir) -p " + ShellEscaping.shellQuote(supportDirectory),
            "\(launchctl) bootout \(quotedTarget) >/dev/null 2>&1 || true",
            "i=0; while \(launchctl) print \(quotedTarget) >/dev/null 2>&1 && [ $i -lt 30 ]; do \(sleep) 0.1; i=$((i + 1)); done",
            "if \(launchctl) print \(quotedTarget) >/dev/null 2>&1; then \(launchctl) kill SIGKILL \(quotedTarget) >/dev/null 2>&1 || true; \(launchctl) bootout \(quotedTarget) >/dev/null 2>&1 || true; i=0; while \(launchctl) print \(quotedTarget) >/dev/null 2>&1 && [ $i -lt 20 ]; do \(sleep) 0.1; i=$((i + 1)); done; fi",
            "\(pmset) disablesleep 0 || true",
            "\(install) \(ownerFlags)-m 0755 " + ShellEscaping.shellQuote(helperSourcePath) + " " + ShellEscaping.shellQuote(installedHelperPath),
            "\(install) \(ownerFlags)-m 0644 " + ShellEscaping.shellQuote(renderedPlistPath) + " " + quotedPlist,
            "\(launchctl) enable \(quotedTarget) >/dev/null 2>&1 || true",
            "b=0; while :; do err=$(\(launchctl) bootstrap system \(quotedPlist) 2>&1) && break; b=$((b + 1)); if [ $b -ge 15 ]; then echo \"$err\" >&2; exit 1; fi; \(sleep) 0.2; done",
            "\(launchctl) enable \(quotedTarget)",
            "\(launchctl) kickstart \(quotedTarget) >/dev/null 2>&1 || true",
        ]

        return commands.joined(separator: "; ")
    }

    func install(configurationPath: String) throws {
        guard let helperURL = Bundle.main.url(forResource: "LidAwakeHelper", withExtension: nil),
              let plistURL = Bundle.main.url(forResource: helperLabel, withExtension: "plist") else {
            throw NSError(
                domain: "LidAwake",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "应用包缺少后台服务文件"]
            )
        }

        let renderedPlistURL = try renderHelperPlist(
            templateURL: plistURL,
            configurationPath: configurationPath
        )
        defer { try? FileManager.default.removeItem(at: renderedPlistURL.deletingLastPathComponent()) }

        let command = Self.installCommand(
            helperSourcePath: helperURL.path,
            renderedPlistPath: renderedPlistURL.path,
            installedHelperPath: installedHelperPath,
            installedPlistPath: installedPlistPath,
            helperLabel: helperLabel
        )
        let script = "do shell script \"\(ShellEscaping.appleScriptEscaped(command))\" with administrator privileges"
        var errorInfo: NSDictionary?
        guard let appleScript = NSAppleScript(source: script) else {
            throw NSError(
                domain: "LidAwake",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "无法创建管理员安装脚本"]
            )
        }
        appleScript.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "管理员授权被取消或安装失败"
            throw NSError(domain: "LidAwake", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private func renderHelperPlist(templateURL: URL, configurationPath: String) throws -> URL {
        let data = try Data(contentsOf: templateURL)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LidAwake-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        let outputURL = directory.appendingPathComponent(helperLabel + ".plist")
        let outputData = try HelperPlistRenderer.render(
            templateData: data,
            configurationPath: configurationPath
        )
        try outputData.write(to: outputURL, options: .atomic)
        return outputURL
    }

    private static func defaultReadInstalledVersion(atPath path: String) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }

    private static func defaultReadStatus(atPath path: String) -> HelperStatus? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(HelperStatus.self, from: data)
    }

    private static func defaultIsDaemonLoaded(helperLabel: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["print", "system/" + helperLabel]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}
