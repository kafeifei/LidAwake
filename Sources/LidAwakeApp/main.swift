import AppKit
import Darwin
import Foundation
import LidAwakeCore
import OSLog
import ServiceManagement
import Sparkle

private enum AppConstants {
    static let helperVersion = LidAwakeProtocol.helperVersion
    static let helperLabel = LidAwakeProtocol.helperLabel
    static let installedHelperPath = "/Library/PrivilegedHelperTools/" + helperLabel
    static let installedPlistPath = "/Library/LaunchDaemons/" + helperLabel + ".plist"
    static let statusPath = LidAwakePaths.statusPath
}

private enum LoginItemRegistrationError: LocalizedError {
    case requiresApproval
    case unavailable

    var errorDescription: String? {
        switch self {
        case .requiresApproval:
            return "请在系统设置的“登录项与扩展”中允许 LidAwake"
        case .unavailable:
            return "系统无法注册 LidAwake 登录项"
        }
    }
}

private enum LoginItemRegistration {
    static func ensureRegistered() throws {
        let service = SMAppService.mainApp
        switch service.status {
        case .enabled:
            return
        case .notRegistered:
            try service.register()
        case .requiresApproval:
            throw LoginItemRegistrationError.requiresApproval
        case .notFound:
            throw LoginItemRegistrationError.unavailable
        @unknown default:
            throw LoginItemRegistrationError.unavailable
        }

        if service.status == .requiresApproval {
            throw LoginItemRegistrationError.requiresApproval
        }
    }

    static func unregister() throws {
        let service = SMAppService.mainApp
        guard service.status != .notRegistered else { return }
        try service.unregister()
    }
}

private enum MenuState {
    case starting(String)
    case awake
    case batteryAwake(minutesLeft: Int)
    case normal
    case disabled
    case error(String)

    var text: String {
        switch self {
        case .starting(let message): return message
        case .awake: return "保持清醒"
        case .batteryAwake(let minutesLeft): return "电池保持运行 · 剩余 \(minutesLeft) 分钟"
        case .normal, .disabled: return "正常睡眠"
        case .error(let message): return message
        }
    }

    var indicatorColor: NSColor {
        switch self {
        case .awake, .batteryAwake: return .systemGreen
        case .normal, .disabled: return .secondaryLabelColor
        case .starting: return .systemYellow
        case .error: return .systemRed
        }
    }
}

private enum BatteryAwakeDuration: Int, CaseIterable {
    case thirtyMinutes = 30
    case oneHour = 60
    case twoHours = 120

    var title: String {
        switch self {
        case .thirtyMinutes: return "30 分钟"
        case .oneHour: return "1 小时"
        case .twoHours: return "2 小时"
        }
    }

    var seconds: TimeInterval {
        TimeInterval(rawValue) * 60
    }
}

private final class HelperInstaller: @unchecked Sendable {
    func isCurrentVersionInstalled(configurationPath: String) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: AppConstants.installedHelperPath),
              let installedPlist = NSDictionary(contentsOfFile: AppConstants.installedPlistPath),
              let arguments = installedPlist["ProgramArguments"] as? [String],
              arguments.contains(configurationPath) else {
            return false
        }

        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: AppConstants.installedHelperPath)
        process.arguments = ["--version"]
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return false }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value == String(AppConstants.helperVersion),
                  let data = FileManager.default.contents(atPath: AppConstants.statusPath) else {
                return false
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let status = try? decoder.decode(HelperStatus.self, from: data) else { return false }
            return status.version == AppConstants.helperVersion
                && Date().timeIntervalSince(status.updatedAt) < 25
        } catch {
            return false
        }
    }

    func install(configurationPath: String) throws {
        guard let helperURL = Bundle.main.url(forResource: "LidAwakeHelper", withExtension: nil),
              let plistURL = Bundle.main.url(forResource: AppConstants.helperLabel, withExtension: "plist") else {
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

        let commands = [
            "set -e",
            "/bin/mkdir -p " + ShellEscaping.shellQuote("/Library/PrivilegedHelperTools"),
            "/bin/mkdir -p " + ShellEscaping.shellQuote("/Library/Application Support/LidAwake"),
            "/bin/launchctl bootout system/" + AppConstants.helperLabel + " >/dev/null 2>&1 || true",
            "/usr/bin/pmset disablesleep 0 || true",
            "/usr/bin/install -o root -g wheel -m 0755 " + ShellEscaping.shellQuote(helperURL.path) + " " + ShellEscaping.shellQuote(AppConstants.installedHelperPath),
            "/usr/bin/install -o root -g wheel -m 0644 " + ShellEscaping.shellQuote(renderedPlistURL.path) + " " + ShellEscaping.shellQuote(AppConstants.installedPlistPath),
            "/bin/launchctl bootstrap system " + ShellEscaping.shellQuote(AppConstants.installedPlistPath),
            "/bin/launchctl enable system/" + AppConstants.helperLabel,
            "/bin/launchctl kickstart -k system/" + AppConstants.helperLabel,
        ]

        let command = commands.joined(separator: "; ")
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
        let outputURL = directory.appendingPathComponent(AppConstants.helperLabel + ".plist")
        let outputData = try HelperPlistRenderer.render(
            templateData: data,
            configurationPath: configurationPath
        )
        try outputData.write(to: outputURL, options: .atomic)
        return outputURL
    }

}

private final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let hasBattery = BatteryReader.hasInternalBattery
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let summaryMenuItem = NSMenuItem()
    private let summaryView = BatterySummaryView()
    private let statusMenuItem = NSMenuItem(title: "当前：正在确认…", action: nil, keyEquivalent: "")
    private let enabledMenuItem = NSMenuItem(title: "插电时合盖保持运行", action: nil, keyEquivalent: "")
    private let batteryAwakeMenuItem = NSMenuItem(title: "电池下也保持运行", action: nil, keyEquivalent: "")
    private let loginItemMenuItem = NSMenuItem(
        title: "允许登录时启动…",
        action: nil,
        keyEquivalent: ""
    )
    private let helperRetryMenuItem = NSMenuItem(
        title: "重试安装后台服务…",
        action: nil,
        keyEquivalent: ""
    )
    private let checkForUpdatesMenuItem = NSMenuItem(
        title: "检查更新…",
        action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
        keyEquivalent: ""
    )
    private let automaticUpdateMenuItem = NSMenuItem(
        title: "自动安装更新",
        action: nil,
        keyEquivalent: ""
    )
    private var chargeLimitView: ChargeLimitView?
    private var timer: Timer?
    private var setupError: (state: String, detail: String)?
    private var batterySnapshot: BatterySnapshot?
    private var chargeLimit: Int?
    private var menuState = MenuState.starting("正在确认状态…")
    private var batteryAwakeSubmenuShowsStop = false
    private let clamshellMonitor = ClamshellMonitor()
    /// Lazy so the delegates (`self`) exist before the updater starts; the first
    /// access happens in `configureMenu()`, so the updater still starts at launch.
    private lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: self,
        userDriverDelegate: self
    )
    /// Set when a scheduled check found an update we chose not to pop a window for.
    private var pendingUpdateVersion: String?
    /// Sparkle's "install now and relaunch" handler for an automatically downloaded update.
    /// Held only until the status menu is off screen, so the app never restarts mid-click.
    private var pendingImmediateInstall: (() -> Void)?
    private var menuIsOpen = false
    private var latestStatus: HelperStatus?
    private var lidCloseCheckIsScheduled = false
    /// Lazy so a launch that only relocates the app never opens a MIDI client.
    private lazy var adi2Controller = ADI2Controller()
    private let adi2VolumeView = ADI2VolumeView()
    private let adi2VolumeMenuItem = NSMenuItem()
    private let adi2VolumeKeysMenuItem = NSMenuItem(title: "用音量键控制 ADI-2 DAC", action: nil, keyEquivalent: "")
    private let adi2CurveMenuItem = NSMenuItem(title: "ADI-2 音量曲线…", action: nil, keyEquivalent: "")
    private lazy var adi2CurveWindow = ADI2CurveWindowController()
    private let adi2SeparatorItem = NSMenuItem.separator()
    private let volumeKeyTap = VolumeKeyTap()
    private let volumeHUD = VolumeHUD()
    private var volumeKeyStatus = VolumeKeyStatus.off
    private var volumeKeyRestoration = VolumeKeyRestoration.waiting
    private var volumeKeySetup: VolumeKeySetup?
    private let volumeLog = Logger(subsystem: "com.kafeifei.LidAwake", category: "ADI2")
    private var didRequestInputMonitoring = false
    private var showedVolumeKeyHint = false
    private static let adi2VolumeKeysDefaultsKey = "ADI2VolumeKeysEnabled"
    private static let adi2VolumeLimitDefaultsKey = "ADI2VolumeLimitTenths"
    private static let adi2CurvePressCountDefaultsKey = "ADI2CurvePressCount"
    private static let adi2CurveBendXDefaultsKey = "ADI2CurveBendX"
    private static let adi2CurveBendYDefaultsKey = "ADI2CurveBendY"

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // The login item and the system helper are registered against this bundle's path, so a
        // copy running from anywhere else is moved before anything is registered.
        guard enforceInstallLocation() else { return }
        configureMenu()
        refreshLoginItemRegistration()
        batterySnapshot = BatteryReader.read()
        summaryView.update(with: batterySnapshot, chargeLimit: chargeLimit)
        setState(.starting("正在确认状态…"))
        do {
            try ensureConfigurationExists()
            ensureHelperInstalled()
        } catch {
            setupError = ("无法创建配置文件", error.localizedDescription)
            setState(.error("无法创建配置文件"))
        }
        refreshStatus()
        let refreshTimer = Timer(
            timeInterval: 1,
            target: self,
            selector: #selector(statusTimerFired),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(refreshTimer, forMode: .common)
        timer = refreshTimer

        clamshellMonitor.onLidClosed = { [weak self] in
            self?.scheduleLidCloseDisplaySleep()
        }
        clamshellMonitor.start()

        adi2Controller.onChange = { [weak self] in
            self?.updateADI2MenuItems()
        }
        adi2Controller.onKnobChange = { [weak self] output in
            guard let self, let state = self.adi2Controller.outputs[output] else { return }
            self.volumeHUD.show(output: output, state: state, curve: self.adi2VolumeCurve)
        }
        adi2Controller.onUnconfirmedChange = { [weak self] in
            guard let self else { return }
            var detail = "正在重新连接 MIDI…"
            if let state = self.adi2Controller.activeState, let level = state.volumeTenths {
                detail = state.muted ? "设备当前已静音" : "设备当前为 \(ADI2Volume.text(level))"
            }
            self.volumeHUD.showNotice(title: "ADI-2 未确认调节", detail: detail, success: false)
        }
        volumeKeyTap.handler = { [weak self] event, modifiers in
            self?.handleVolumeKey(event, modifiers: modifiers) ?? false
        }
        updateADI2MenuItems()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        // A transient volume panel counts as a visible window too. It cannot take focus.
        guard !menuIsOpen, sender.modalWindow == nil else { return true }
        if volumeKeySetup?.window?.isVisible == true {
            volumeKeySetup?.present(volumeKeyStatus)
        } else if adi2CurveWindow.window?.isVisible == true {
            adi2CurveWindow.present()
        } else {
            statusItem.button?.performClick(nil)
        }
        return true
    }

    /// Returns false when this launch must stop: the app is either moving itself to
    /// `/Applications` and reopening from there, or quitting at the user's request.
    private func enforceInstallLocation() -> Bool {
        guard InstallLocation.needsRelocation(bundlePath: Bundle.main.bundlePath) else { return true }

        activateForAlert()
        let alert = NSAlert()
        alert.messageText = "请将 LidAwake 移到「应用程序」文件夹"
        alert.informativeText = """
            LidAwake 会按自身所在路径注册登录项并安装系统后台服务，因此必须从「应用程序」\
            （\(InstallLocation.requiredPath)）运行，否则重启后登录项会指向旧位置。\
            可以现在自动移动并重新打开。
            """
        alert.addButton(withTitle: "移动并重新打开")
        alert.addButton(withTitle: "退出")
        guard alert.runModal() == .alertFirstButtonReturn else {
            NSApp.terminate(nil)
            return false
        }

        do {
            try InstallLocation.relocate(from: Bundle.main.bundlePath)
        } catch {
            let failure = NSAlert()
            failure.messageText = "无法移到「应用程序」文件夹"
            failure.informativeText = error.localizedDescription
            failure.addButton(withTitle: "好")
            failure.runModal()
            NSApp.terminate(nil)
        }
        return false
    }

    /// An accessory app has no windows of its own, so it has to come forward for a modal alert.
    private func activateForAlert() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// The helper may still be reacting to the lid event, so the decision waits a second and
    /// then re-checks every input. One lid close schedules at most one check.
    private func scheduleLidCloseDisplaySleep() {
        guard !lidCloseCheckIsScheduled else { return }
        lidCloseCheckIsScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self else { return }
            self.lidCloseCheckIsScheduled = false
            self.sleepDisplayIfLidIsStillClosed()
        }
    }

    private func sleepDisplayIfLidIsStillClosed() {
        refreshStatus()
        guard LidAwakePolicy.shouldSleepDisplayOnLidClose(
            clamshellClosed: clamshellMonitor.readClamshellClosed() == true,
            sleepDisabled: currentSleepDisabled,
            hasExternalDisplay: ClamshellMonitor.hasExternalDisplay()
        ) else {
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["displaysleepnow"]
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                let message = "LidAwake: 无法让显示器睡眠：\(error.localizedDescription)\n"
                FileHandle.standardError.write(Data(message.utf8))
            }
        }
    }

    /// A stale status says nothing about the current `SleepDisabled`.
    private var currentSleepDisabled: Bool? {
        guard let latestStatus, Date().timeIntervalSince(latestStatus.updatedAt) <= 25 else {
            return nil
        }
        return latestStatus.sleepDisabled
    }

    private func configureMenu() {
        let menu = NSMenu()
        menu.delegate = self
        summaryMenuItem.view = summaryView
        statusMenuItem.isEnabled = false
        if hasBattery {
            menu.addItem(summaryMenuItem)
        } else {
            addADI2Items(to: menu)
            enabledMenuItem.title = "阻止 Mac 自动休眠"
        }

        if hasBattery, let controller = ChargeLimitController(),
           (try? controller.availableLimits())?.isEmpty == false {
            menu.addItem(.separator())
            let chargeLimitItem = NSMenuItem()
            let view = ChargeLimitView(controller: controller)
            chargeLimit = try? controller.currentLimit()
            view.onLimitChanged = { [weak self] limit in
                guard let self else { return }
                self.chargeLimit = limit
                self.summaryView.update(with: self.batterySnapshot, chargeLimit: limit)
            }
            chargeLimitItem.view = view
            chargeLimitView = view
            menu.addItem(chargeLimitItem)
        }

        if hasBattery { menu.addItem(.separator()) }

        enabledMenuItem.target = self
        enabledMenuItem.action = #selector(togglePolicy)
        menu.addItem(enabledMenuItem)
        if hasBattery {
            menu.addItem(batteryAwakeMenuItem)
            updateBatteryAwakeMenuItem(until: nil)
        }
        menu.addItem(statusMenuItem)
        helperRetryMenuItem.target = self
        helperRetryMenuItem.action = #selector(retryHelperInstallation)
        helperRetryMenuItem.isHidden = true
        menu.addItem(helperRetryMenuItem)
        loginItemMenuItem.target = self
        loginItemMenuItem.action = #selector(openLoginItemsSettings)
        loginItemMenuItem.isHidden = true
        menu.addItem(loginItemMenuItem)
        menu.addItem(.separator())

        if hasBattery { addADI2Items(to: menu) }

        checkForUpdatesMenuItem.target = updaterController
        menu.addItem(checkForUpdatesMenuItem)
        automaticUpdateMenuItem.target = self
        automaticUpdateMenuItem.action = #selector(toggleAutomaticUpdates)
        menu.addItem(automaticUpdateMenuItem)
        updateUpdateMenuItems()
        menu.addItem(.separator())

        if hasBattery {
            let batterySettingsItem = NSMenuItem(
                title: "电池设置…",
                action: #selector(openBatterySettings),
                keyEquivalent: ","
            )
            batterySettingsItem.target = self
            menu.addItem(batterySettingsItem)
            menu.addItem(.separator())
        }

        let uninstallItem = NSMenuItem(
            title: "卸载 LidAwake…",
            action: #selector(uninstallApp),
            keyEquivalent: ""
        )
        uninstallItem.target = self
        menu.addItem(uninstallItem)

        let quitItem = NSMenuItem(
            title: "退出 LidAwake 菜单栏",
            action: #selector(quitMenuBar),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem.menu = menu
        statusItem.button?.imagePosition = .imageOnly
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
        updateADI2MenuItems()
        refreshLoginItemRegistration()
        chargeLimitView?.refresh()
        refreshStatus()
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
        installPendingUpdateIfIdle()
    }

    private func refreshLoginItemRegistration() {
        do {
            try LoginItemRegistration.ensureRegistered()
            loginItemMenuItem.isHidden = true
            loginItemMenuItem.toolTip = nil
        } catch {
            loginItemMenuItem.isHidden = false
            loginItemMenuItem.toolTip = error.localizedDescription
        }
    }

    private func ensureHelperInstalled() {
        let installer = HelperInstaller()
        let configurationPath = LidAwakePaths.configurationPath
        guard !installer.isCurrentVersionInstalled(configurationPath: configurationPath) else {
            setupError = nil
            helperRetryMenuItem.isHidden = true
            statusMenuItem.toolTip = nil
            return
        }
        setupError = nil
        helperRetryMenuItem.isHidden = true
        setState(.starting("需要管理员授权…"))

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try installer.install(configurationPath: configurationPath)
                DispatchQueue.main.async {
                    self?.setupError = nil
                    self?.helperRetryMenuItem.isHidden = true
                    self?.statusMenuItem.toolTip = nil
                    self?.refreshStatus()
                }
            } catch {
                DispatchQueue.main.async {
                    self?.setupError = ("后台服务未安装", error.localizedDescription)
                    self?.helperRetryMenuItem.isHidden = false
                    self?.helperRetryMenuItem.toolTip = error.localizedDescription
                    self?.statusMenuItem.toolTip = error.localizedDescription
                    self?.setState(.error("后台服务未安装"))
                }
            }
        }
    }

    private func refreshStatus() {
        batterySnapshot = BatteryReader.read()
        summaryView.update(with: batterySnapshot, chargeLimit: chargeLimit)
        updateUpdateMenuItems()
        updateStatusButton()

        if let setupError {
            statusMenuItem.toolTip = setupError.detail
            setState(.error(setupError.state))
            return
        }

        guard let data = FileManager.default.contents(atPath: AppConstants.statusPath) else {
            latestStatus = nil
            setState(.starting("正在等待后台服务…"))
            return
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let status = try? decoder.decode(HelperStatus.self, from: data) else {
            latestStatus = nil
            setState(.error("状态文件异常"))
            return
        }

        latestStatus = status

        if Date().timeIntervalSince(status.updatedAt) > 25 {
            setState(.error("后台服务无响应"))
            return
        }

        enabledMenuItem.state = status.policyEnabled ? .on : .off
        if hasBattery { updateBatteryAwakeMenuItem(until: status.batteryAwakeUntil) }

        let sessionIsActive = status.batteryAwakeUntil != nil
        statusMenuItem.toolTip = status.batteryAwakeStopReason == .lowBattery && status.mode == .normal
            ? "电量低于阈值，已停止电池保持运行"
            : nil

        if !status.policyEnabled && !sessionIsActive {
            setState(.disabled)
        } else {
            switch status.mode {
        case .awake:
            if status.powerSource == .battery, let until = status.batteryAwakeUntil {
                setState(.batteryAwake(minutesLeft: remainingMinutes(until: until)))
            } else {
                setState(.awake)
            }
        case .normal:
            setState(.normal)
        case .starting:
            setState(.starting("正在确认状态…"))
        case .error:
            if status.sleepDisabled == false {
                setState(.error("异常 · 已恢复正常睡眠"))
            } else {
                setState(.error("异常 · 无法确认睡眠状态"))
            }
            }
        }

    }

    private func setState(_ state: MenuState) {
        menuState = state
        let title = NSMutableAttributedString(
            string: "●  ",
            attributes: [.foregroundColor: state.indicatorColor]
        )
        title.append(NSAttributedString(
            string: "当前：" + state.text,
            attributes: [.foregroundColor: NSColor.secondaryLabelColor]
        ))
        statusMenuItem.attributedTitle = title
        updateStatusButton()
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }
        let showsUpdateBadge = pendingUpdateVersion != nil
        // Read the live appearance every tick so the badged icon follows light/dark changes.
        let appearance = showsUpdateBadge ? button.effectiveAppearance : nil
        var updateSuffix = pendingUpdateVersion.map { " · 有新版本 \($0)" } ?? ""
        if volumeKeyStatus.menuAction == .configure {
            updateSuffix += " · " + volumeKeyStatus.title
        }
        if !hasBattery {
            button.image = BatteryMenuBarIcon.desktop(showsUpdateBadge: showsUpdateBadge, appearance: appearance)
            button.title = ""
            let text = "LidAwake · " + menuState.text + updateSuffix
            button.setAccessibilityLabel(text)
            button.toolTip = text
            return
        }
        if let snapshot = batterySnapshot {
            button.image = BatteryMenuBarIcon.make(
                percentage: snapshot.percentage,
                isCharging: snapshot.isCharging,
                isOnACPower: snapshot.isOnACPower,
                showsUpdateBadge: showsUpdateBadge,
                appearance: appearance
            )
            button.title = ""
            button.setAccessibilityLabel("电池 \(snapshot.percentage)%，\(menuState.text)\(updateSuffix)")
            button.toolTip = "电池 \(snapshot.percentage)% · \(menuState.text)\(updateSuffix)"
        } else {
            button.image = BatteryMenuBarIcon.make(
                percentage: nil,
                isCharging: false,
                isOnACPower: false,
                showsUpdateBadge: showsUpdateBadge,
                appearance: appearance
            )
            button.title = ""
            button.setAccessibilityLabel(menuState.text + updateSuffix)
            button.toolTip = menuState.text + updateSuffix
        }
    }

    private func updateUpdateMenuItems() {
        checkForUpdatesMenuItem.title = pendingUpdateVersion.map { "有新版本 \($0)…" } ?? "检查更新…"
        let updater = updaterController.updater
        // `allowsAutomaticUpdates` is false when the option cannot be turned on at all; a dead
        // toggle would only confuse, so the item disappears instead.
        automaticUpdateMenuItem.isHidden = !updater.allowsAutomaticUpdates
        automaticUpdateMenuItem.state = updater.automaticallyDownloadsUpdates ? .on : .off
    }

    /// Invokes Sparkle's silent install only while the status menu is off screen, so the app
    /// never relaunches out from under an open menu.
    private func installPendingUpdateIfIdle() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.installPendingUpdateIfIdle() }
            return
        }
        guard !menuIsOpen, let install = pendingImmediateInstall else { return }
        pendingImmediateInstall = nil
        setPendingUpdateVersion(nil)
        install()
    }

    private func ensureConfigurationExists() throws {
        guard readConfiguration() == nil else { return }
        try writeConfiguration(LidAwakeConfiguration(enabled: true))
    }

    private func readConfiguration() -> LidAwakeConfiguration? {
        guard let data = FileManager.default.contents(atPath: LidAwakePaths.configurationPath) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LidAwakeConfiguration.self, from: data)
    }

    private func writeConfiguration(_ configuration: LidAwakeConfiguration) throws {
        let url = URL(fileURLWithPath: LidAwakePaths.configurationPath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(configuration)
        try data.write(to: url, options: .atomic)
    }

    private func notifyConfigurationChanged() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(LidAwakePaths.configurationChangedNotification as CFString),
            nil,
            nil,
            true
        )
    }

    @objc private func togglePolicy() {
        var configuration = readConfiguration() ?? LidAwakeConfiguration(enabled: true)
        configuration.enabled.toggle()
        do {
            try writeConfiguration(configuration)
            enabledMenuItem.state = configuration.enabled ? .on : .off
            notifyConfigurationChanged()
        } catch {
            setState(.error("无法保存开关状态"))
        }
    }

    @objc private func startBatteryAwakeSession(_ sender: NSMenuItem) {
        guard let duration = BatteryAwakeDuration(rawValue: sender.tag) else { return }
        writeBatteryAwakeUntil(Date().addingTimeInterval(duration.seconds))
    }

    @objc private func stopBatteryAwakeSession() {
        writeBatteryAwakeUntil(nil)
    }

    private func writeBatteryAwakeUntil(_ until: Date?) {
        var configuration = readConfiguration() ?? LidAwakeConfiguration(enabled: true)
        configuration.batteryAwakeUntil = until
        do {
            try writeConfiguration(configuration)
            updateBatteryAwakeMenuItem(until: until)
            notifyConfigurationChanged()
        } catch {
            setState(.error("无法保存电池会话"))
        }
    }

    /// Rebuilds the submenu so the running session offers 停止 and a restart of each duration.
    /// The submenu itself only changes when the session starts or stops; the title refreshes every tick.
    private func updateBatteryAwakeMenuItem(until: Date?) {
        let sessionIsActive = until != nil
        if batteryAwakeMenuItem.submenu == nil || sessionIsActive != batteryAwakeSubmenuShowsStop {
            let submenu = NSMenu()
            if sessionIsActive {
                let stopItem = NSMenuItem(
                    title: "停止",
                    action: #selector(stopBatteryAwakeSession),
                    keyEquivalent: ""
                )
                stopItem.target = self
                submenu.addItem(stopItem)
                submenu.addItem(.separator())
            }
            for duration in BatteryAwakeDuration.allCases {
                let item = NSMenuItem(
                    title: duration.title,
                    action: #selector(startBatteryAwakeSession(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.tag = duration.rawValue
                submenu.addItem(item)
            }
            batteryAwakeMenuItem.submenu = submenu
            batteryAwakeSubmenuShowsStop = sessionIsActive
        }

        if let until {
            batteryAwakeMenuItem.title = "电池下保持运行 · " + remainingText(until: until)
            batteryAwakeMenuItem.state = .on
        } else {
            batteryAwakeMenuItem.title = "电池下也保持运行"
            batteryAwakeMenuItem.state = .off
        }
    }

    private func remainingMinutes(until: Date) -> Int {
        Int((until.timeIntervalSinceNow / 60).rounded(.up))
    }

    private func remainingText(until: Date) -> String {
        let minutes = remainingMinutes(until: until)
        return minutes < 1 ? "剩余不足 1 分钟" : "剩余 \(minutes) 分钟"
    }

    @objc private func statusTimerFired() {
        refreshStatus()
        adi2Controller.tick()
        // Re-evaluate the route and permission in both directions, including revocation.
        refreshVolumeKeys()
    }

    // MARK: ADI-2 DAC volume

    private var adi2VolumeKeysEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.adi2VolumeKeysDefaultsKey)
    }

    /// The curve the keys, the slider and the HUD follow; the volume limit is its ceiling.
    private var adi2VolumeCurve: ADI2VolumeCurve {
        let defaults = UserDefaults.standard
        let standard = ADI2VolumeCurve.standard
        return ADI2VolumeCurve(
            pressCount: defaults.object(forKey: Self.adi2CurvePressCountDefaultsKey) as? Int ?? standard.pressCount,
            ceilingTenths: defaults.object(forKey: Self.adi2VolumeLimitDefaultsKey) as? Int ?? standard.ceilingTenths,
            bendX: defaults.object(forKey: Self.adi2CurveBendXDefaultsKey) as? Double ?? standard.bendX,
            bendY: defaults.object(forKey: Self.adi2CurveBendYDefaultsKey) as? Double ?? standard.bendY
        )
    }

    private func saveADI2VolumeCurve(_ curve: ADI2VolumeCurve) {
        let defaults = UserDefaults.standard
        defaults.set(curve.ceilingTenths, forKey: Self.adi2VolumeLimitDefaultsKey)
        defaults.set(curve.pressCount, forKey: Self.adi2CurvePressCountDefaultsKey)
        defaults.set(curve.bendX, forKey: Self.adi2CurveBendXDefaultsKey)
        defaults.set(curve.bendY, forKey: Self.adi2CurveBendYDefaultsKey)
        updateADI2MenuItems()
    }

    @objc private func showADI2CurveWindow() {
        adi2CurveWindow.onChange = { [weak self] curve in
            self?.saveADI2VolumeCurve(curve)
        }
        adi2CurveWindow.update(curve: adi2VolumeCurve, currentTenths: adi2Controller.activeState?.volumeTenths)
        adi2CurveWindow.present()
    }

    private func addADI2Items(to menu: NSMenu) {
        adi2VolumeMenuItem.view = adi2VolumeView
        volumeHUD.menuView = adi2VolumeView
        adi2VolumeView.onVolumeChanged = { [weak self] tenths in
            guard let self, let output = self.adi2Controller.activeOutput,
                  self.adi2Controller.activeState?.locked == false else { return }
            self.adi2Controller.setVolume(tenths, on: output)
        }
        adi2VolumeView.onButton = { [weak self] key in
            self?.adjustVolume(key, fine: NSEvent.modifierFlags.contains([.option, .shift]), showHUD: false)
        }
        menu.addItem(adi2VolumeMenuItem)
        adi2VolumeKeysMenuItem.target = self
        adi2VolumeKeysMenuItem.action = #selector(toggleADI2VolumeKeys)
        menu.addItem(adi2VolumeKeysMenuItem)
        adi2CurveMenuItem.target = self
        adi2CurveMenuItem.action = #selector(showADI2CurveWindow)
        menu.addItem(adi2CurveMenuItem)
        menu.addItem(adi2SeparatorItem)
        adi2VolumeKeysMenuItem.toolTip = VolumeKeyStatus.off.detail
    }

    @objc private func toggleADI2VolumeKeys() {
        switch volumeKeyStatus.menuAction {
        case .disable:
            disableVolumeKeys()
            return
        case .enable:
            UserDefaults.standard.set(true, forKey: Self.adi2VolumeKeysDefaultsKey)
        case .configure:
            break
        }
        showedVolumeKeyHint = true
        refreshVolumeKeys()
        if volumeKeyStatus.isRunning { return }
        if volumeKeySetup == nil {
            volumeKeySetup = VolumeKeySetup()
            volumeKeySetup?.onAction = { [weak self] action in self?.performVolumeKeySetup(action) }
        }
        volumeKeySetup?.present(volumeKeyStatus)
    }

    private func disableVolumeKeys() {
        UserDefaults.standard.set(false, forKey: Self.adi2VolumeKeysDefaultsKey)
        volumeKeySetup?.close()
        refreshVolumeKeys()
    }

    private func performVolumeKeySetup(_ action: VolumeKeySetup.Action) {
        switch action {
        case .inputMonitoring:
            // A request can return without a dialog (for example after a denial).
            // Keep a direct route to the pane even if the request was already made.
            if !didRequestInputMonitoring, !CGPreflightListenEventAccess() {
                didRequestInputMonitoring = true
                _ = CGRequestListenEventAccess()
            }
            refreshVolumeKeys()
            guard volumeKeyStatus == .needsPermission else { return }
            openSettings("com.apple.preference.security?Privacy_ListenEvent")
        case .sound:
            openSettings("com.apple.Sound-Settings.extension")
        case .reconnect:
            adi2Controller.connect(force: true)
            updateADI2MenuItems()
            if !adi2Controller.isConnected {
                volumeKeySetup?.showFailure("仍找不到 MIDI 端口。请检查 USB 连接和 DAC 的 MIDI Control 设置。")
            }
        case .retry:
            volumeKeyTap.stop()
            refreshVolumeKeys()
            if volumeKeyStatus == .failed {
                volumeKeySetup?.showFailure("重试后仍无法启动。请退出并重新打开 LidAwake。")
            }
        case .relaunch:
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) {
                [weak self] app, _ in
                DispatchQueue.main.async {
                    if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                        NSApp.terminate(nil)
                    } else {
                        self?.volumeKeySetup?.showFailure("无法自动重启。请从菜单退出 LidAwake，再重新打开。")
                    }
                }
            }
        case .disable:
            disableVolumeKeys()
        case .done:
            volumeKeySetup?.close()
        }
    }

    private func openSettings(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:" + pane),
              NSWorkspace.shared.open(url) else {
            volumeKeySetup?.showFailure("无法自动打开。请从苹果菜单打开“系统设置”，按照上面的说明操作。")
            return
        }
    }

    private func updateADI2MenuItems() {
        let curve = adi2VolumeCurve
        adi2VolumeView.curve = curve
        if adi2CurveWindow.window?.isVisible == true {
            adi2CurveWindow.update(curve: curve, currentTenths: adi2Controller.activeState?.volumeTenths)
        }
        adi2VolumeView.update(output: adi2Controller.activeOutput, state: adi2Controller.activeState,
                              timedOut: adi2Controller.timedOut)
        refreshVolumeKeys()
    }

    private func refreshVolumeKeys() {
        let requested = adi2VolumeKeysEnabled
        let connected = adi2Controller.isConnected
        let isDefault = DefaultOutputDevice.isADI2DAC()
        // Even if the MIDI endpoints disappear, let the user see and fix a pending request.
        adi2VolumeMenuItem.isHidden = !connected
        adi2CurveMenuItem.isHidden = !connected
        adi2VolumeKeysMenuItem.isHidden = !(connected || requested || isDefault)
        adi2SeparatorItem.isHidden = adi2VolumeKeysMenuItem.isHidden

        let now = ProcessInfo.processInfo.systemUptime
        volumeKeyRestoration.prepareForRefresh(volumeKeyTap, at: now)
        let status = VolumeKeyStatus.refresh(
            requested: requested,
            connected: connected,
            defaultOutput: isDefault,
            hasLevel: adi2Controller.activeState?.volumeTenths != nil,
            timedOut: adi2Controller.timedOut,
            tap: volumeKeyTap
        )
        volumeKeyRestoration.observe(status, at: now)
        guard status != volumeKeyStatus else { return }
        let previous = volumeKeyStatus
        volumeKeyStatus = status
        volumeLog.info("Volume keys: \(String(describing: status), privacy: .public)")
        adi2VolumeKeysMenuItem.state = status.isRunning ? .on : .off
        adi2VolumeKeysMenuItem.title = status.title
        adi2VolumeKeysMenuItem.toolTip = status.detail
        adi2VolumeKeysMenuItem.image = status.menuAction == .configure
            ? NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: "需要设置") : nil
        volumeKeySetup?.update(status)
        updateStatusButton()
        if status.isRunning {
            // A permission change can relaunch the entire app. The new process starts
            // from .reading, so it never saw the previous process's .needsPermission.
            if !previous.isRunning, let output = adi2Controller.activeOutput,
               let state = adi2Controller.activeState, let level = state.volumeTenths {
                let value = state.muted ? "已静音" : ADI2Volume.text(level)
                volumeHUD.showNotice(title: state.locked ? "ADI-2 音量已锁定" : "ADI-2 音量键已连接",
                                     detail: state.locked ? "请检查 DAC 的 Lock Volume" : "\(output.title) · \(value)",
                                     success: !state.locked)
            }
            showedVolumeKeyHint = false
        } else if previous.isRunning, status == .checkMIDI {
            volumeHUD.showNotice(title: "ADI-2 暂无响应", detail: "检查 USB 连接和 MIDI Control", success: false)
        } else if !showedVolumeKeyHint, status == .needsPermission || status == .failed {
            // Also cover upgrades with an enabled preference but no working permission.
            showedVolumeKeyHint = true
            volumeHUD.showNotice(title: "ADI-2 音量键未启用", detail: "点菜单栏的 LidAwake 继续设置", success: false)
        }
    }

    /// Check the route again at key time so switching outputs never changes the old device.
    private func handleVolumeKey(_ event: VolumeKeyEvent, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard adi2VolumeKeysEnabled, adi2Controller.isConnected,
              adi2Controller.activeState?.volumeTenths != nil, DefaultOutputDevice.isADI2DAC() else {
            return false
        }
        if event.isDown { volumeKeyRestoration = .finished }
        if event.shouldAdjust {
            adjustVolume(event.key, fine: modifiers.contains([.option, .shift]), showHUD: true)
        }
        return true
    }

    private func adjustVolume(_ key: VolumeKey, fine: Bool, showHUD: Bool) {
        adi2Controller.adjust(key, fine: fine, curve: adi2VolumeCurve)
        if showHUD { showCurrentVolume() }
    }

    private func showCurrentVolume() {
        guard let output = adi2Controller.activeOutput, let state = adi2Controller.activeState else { return }
        volumeHUD.show(output: output, state: state, curve: adi2VolumeCurve)
    }

    @objc private func retryHelperInstallation() {
        ensureHelperInstalled()
    }

    @objc private func openBatterySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    @objc private func toggleAutomaticUpdates() {
        updaterController.updater.automaticallyDownloadsUpdates.toggle()
        updateUpdateMenuItems()
    }

    @objc private func quitMenuBar() {
        NSApp.terminate(nil)
    }

    /// Runs the bundled uninstall script and returns. The script quits this app and deletes the
    /// bundle it lives in, so waiting for it here would deadlock the uninstall.
    @objc private func uninstallApp() {
        activateForAlert()
        let alert = NSAlert()
        alert.messageText = "卸载 LidAwake？"
        alert.informativeText = "将恢复正常睡眠，移除后台服务、登录项、配置并删除应用本体；过程中会请求一次管理员授权。"
        alert.addButton(withTitle: "卸载")
        alert.addButton(withTitle: "取消")
        alert.buttons[0].hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        guard let scriptURL = Bundle.main.url(forResource: "uninstall", withExtension: "sh") else {
            presentUninstallFailure("应用包缺少卸载脚本")
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [scriptURL.path]
        do {
            try process.run()
        } catch {
            presentUninstallFailure(error.localizedDescription)
        }
    }

    private func presentUninstallFailure(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "无法卸载 LidAwake"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    fileprivate func setPendingUpdateVersion(_ version: String?) {
        guard pendingUpdateVersion != version else { return }
        pendingUpdateVersion = version
        updateUpdateMenuItems()
        updateStatusButton()
    }
}

/// Sparkle would otherwise sit on an automatically downloaded update until the app quits, which
/// a menu bar app rarely does. Taking over the install lets it run and relaunch on its own.
extension AppDelegate: SPUUpdaterDelegate {
    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        pendingImmediateInstall = {
            let message = "LidAwake: 正在安装更新 \(version) 并重新启动\n"
            FileHandle.standardError.write(Data(message.utf8))
            immediateInstallHandler()
        }
        installPendingUpdateIfIdle()
        return true
    }
}

/// Scheduled checks stay quiet: instead of Sparkle's window we badge the menu bar icon and
/// retitle the update menu item, which still opens Sparkle's own dialog when clicked.
extension AppDelegate: SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard !state.userInitiated else { return }
        // `displayVersionString` already falls back to `versionString` when the appcast
        // carries no short version string.
        setPendingUpdateVersion(update.displayVersionString)
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        setPendingUpdateVersion(nil)
    }

    func standardUserDriverWillFinishUpdateSession() {
        setPendingUpdateVersion(nil)
    }
}

if CommandLine.arguments.dropFirst().first == "--unregister-login-item" {
    do {
        try LoginItemRegistration.unregister()
        exit(EXIT_SUCCESS)
    } catch {
        let message = "LidAwake: 无法取消登录项：\(error.localizedDescription)\n"
        FileHandle.standardError.write(Data(message.utf8))
        exit(EXIT_FAILURE)
    }
}

private let application = NSApplication.shared
private let applicationDelegate = AppDelegate()
application.delegate = applicationDelegate
application.run()
