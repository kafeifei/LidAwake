import AppKit
import Darwin
import Foundation
import LidAwakeCore
import OSLog
import ServiceManagement
import Sparkle

enum AppConstants {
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
            return "请在系统设置的“登录项与扩展”中允许 lidawake"
        case .unavailable:
            return "系统无法注册 lidawake 登录项"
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
        case .batteryAwake(let minutesLeft):
            let remaining = minutesLeft < 1 ? "不足 1 分钟" : "\(minutesLeft) 分钟"
            return "电池下继续运行 · 剩余 \(remaining)"
        case .normal, .disabled: return "正常睡眠"
        case .error(let message): return message
        }
    }

    var indicatorColor: NSColor {
        switch self {
        case .awake: return NanoStyle.cpu
        case .batteryAwake: return NanoStyle.activeText
        case .normal, .disabled: return .secondaryLabelColor
        case .starting: return .systemYellow
        case .error: return .systemRed
        }
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private let hasBattery = BatteryReader.hasInternalBattery
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let summaryView = BatterySummaryView()
    private let nano = NanoController()
    private lazy var dashboardPanel = DashboardPanel(dashboard: dashboard)
    private let dashboardDismissal = OutsideClickDismissal()
    private var sameClick = SameClickFilter()
    private let moreMenu = NSMenu()
    private lazy var dashboard = NanoDashboard(battery: hasBattery ? summaryView : nil,
                                               limit: chargeLimitView, volume: adi2VolumeView)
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
        action: #selector(checkForUpdatesFromMenu(_:)),
        keyEquivalent: ""
    )
    private let automaticCheckMenuItem = NSMenuItem(
        title: "自动检查更新",
        action: nil,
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
    private var lidDisplaySleepTrigger = LidDisplaySleepTrigger()
    /// Lazy so the delegates (`self`) exist before the updater starts; the first
    /// access happens in `configureMenu()`, so the updater still starts at launch.
    private lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: self,
        userDriverDelegate: self
    )
    /// Set when a scheduled check found an update we chose not to pop a window for.
    private var pendingUpdate: PendingUpdate?
    /// Sparkle's "install now and relaunch" handler for an automatically downloaded update.
    /// Held only until the dashboard, curve window and modal alerts are all closed.
    private let silentInstallGate = SilentInstallGate()
    private var curveWindowIsOpen = false
    private var menuIsOpen = false
    private var showingSubmenu = false
    private var suppressDeactivateOnClose = false
    private var activeRemainingMinutes: Int?
    private var latestStatus: HelperStatus?
    private var isEnsuringHelper = false
    private var helperPendingMessage: String?
    private var configuredUnplugAwakeMinutes = LidAwakePolicy.defaultUnplugAwakeMinutes
    private var currentPolicyEnabled = true
    /// Lazy so a launch that only relocates the app never opens a MIDI client.
    private lazy var adi2Controller = ADI2Controller()
    private let adi2VolumeView = ADI2VolumeView()
    private let adi2CurveMenuItem = NSMenuItem(title: "ADI-2 音量曲线…", action: nil, keyEquivalent: "")
    private lazy var adi2CurveWindow = ADI2CurveWindowController()
    private let adi2SeparatorItem = NSMenuItem.separator()
    private let volumeShortcuts = VolumeShortcuts()
    private let mappedKeys = MappedVolumeKeys()
    private let volumeKeyHold = VolumeKeyHold()
    private var screenAsleep = false
    private var sessionInactive = false
    private var volumeKeyMode = VolumeKeyMode.read()
    private var outputObserver: DefaultOutputObserver?
    private let volumeHUD = VolumeHUD()
    private var volumeKeyStatus = VolumeKeyStatus.off
    private lazy var enabledVolumeKeyMode = volumeKeyMode.enabledMode
    private let volumeLog = Logger(subsystem: "com.kafeifei.LidAwake", category: "ADI2")
    private var receivedMappedShortcut = false
    private var repeatedVolumeShortcut = false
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
        setState(.starting("正在确认状态…"))
        do {
            try ensureConfigurationExists()
            if let configuration = readConfiguration() {
                configuredUnplugAwakeMinutes = configuration.unplugAwakeMinutes
                currentPolicyEnabled = configuration.enabled
                if hasBattery {
                    updateBatteryAwakeMenuItem(
                        until: nil,
                        configuredMinutes: configuration.unplugAwakeMinutes,
                        policyEnabled: configuration.enabled
                    )
                }
            }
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
        sampleNano(force: true)

        adi2Controller.onChange = { [weak self] in
            self?.updateADI2MenuItems()
        }
        adi2Controller.onKnobChange = { [weak self] output in
            guard let self, let state = self.adi2Controller.outputs[output] else { return }
            self.volumeHUD.show(output: output, state: state, curve: self.adi2VolumeCurve)
        }
        adi2Controller.onUnconfirmedChange = { [weak self] in
            guard let self else { return }
            self.volumeKeyHold.cancelRepeat()
            var detail = "正在重新连接 MIDI…"
            if let state = self.adi2Controller.activeState, let level = state.volumeTenths {
                detail = state.muted ? "设备当前已静音" : "设备当前为 \(ADI2Volume.text(level))"
            }
            self.volumeHUD.showNotice(title: "ADI-2 未确认调节", detail: detail, success: false)
        }
        volumeShortcuts.onPress = { [weak self] in self?.pressVolumeKey($0, source: .shortcuts) }
        mappedKeys.onPress = { [weak self] in self?.pressVolumeKey($0, source: .mappedKeys) }
        // Never gate a release on the current output, connection or modifiers.
        volumeShortcuts.onRelease = { [weak self] in self?.volumeKeyHold.release($0.key) }
        mappedKeys.onRelease = volumeShortcuts.onRelease
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(keySessionChanged(_:)),
                                                             name: name, object: nil)
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidResignActiveNotification),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActiveNotification),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        outputObserver = DefaultOutputObserver { [weak self] in self?.updateADI2MenuItems() }
        updateADI2MenuItems()
    }

    func applicationWillTerminate(_ notification: Notification) {
        dashboardDismissal.stop()
        volumeHUD.dismiss()
        volumeKeyHold.reset()
        outputObserver = nil
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        mappedKeys.stop()
        volumeShortcuts.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        // A transient volume panel counts as a visible window too. It cannot take focus.
        guard !menuIsOpen, sender.modalWindow == nil else { return true }
        if adi2CurveWindow.window?.isVisible == true {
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
        alert.messageText = "请将 lidawake 移到「应用程序」文件夹"
        alert.informativeText = """
            lidawake 会按自身所在路径注册登录项并安装系统后台服务，因此必须从「应用程序」\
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

    /// With `SleepDisabled` set, a shut lid leaves the built-in display lit. Runs on every
    /// status tick and judges the current state, so the order in which the lid, the power
    /// adapter and an external display change does not matter.
    private func sleepDisplayIfLidIsClosed() {
        guard lidDisplaySleepTrigger.shouldSleepDisplay(
            clamshellClosed: ClamshellMonitor.readClamshellClosed(),
            sleepDisabled: currentSleepDisabled,
            hasExternalDisplay: ClamshellMonitor.hasExternalDisplay(),
            uptime: ProcessInfo.processInfo.systemUptime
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
                let message = "lidawake: 无法让显示器睡眠：\(error.localizedDescription)\n"
                FileHandle.standardError.write(Data(message.utf8))
            }
        }
    }

    /// A stale status says nothing about the current `SleepDisabled`.
    private var currentSleepDisabled: Bool? {
        helperIsResponding ? latestStatus?.sleepDisabled : nil
    }

    /// True while some helper, current or outdated, keeps the status file fresh.
    private var helperIsResponding: Bool {
        guard let latestStatus else { return false }
        return Date().timeIntervalSince(latestStatus.updatedAt) <= 25
    }

    private func configureMenu() {
        if hasBattery, let controller = ChargeLimitController(),
           let limits = try? controller.availableLimits(), !limits.isEmpty {
            let view = ChargeLimitView(controller: controller, limits: limits)
            chargeLimit = try? controller.currentLimit()
            view.onLimitChanged = { [weak self] limit in
                guard let self else { return }
                self.chargeLimit = limit
                self.summaryView.update(with: self.batterySnapshot, chargeLimit: limit)
            }
            view.onShowMenu = { [weak self] menu, sender in self?.showMenu(menu, from: sender) }
            chargeLimitView = view
        }
        dashboard.policy.target = self
        dashboard.policy.action = #selector(togglePolicy)
        dashboard.session.target = self
        dashboard.session.action = #selector(showSessionMenu(_:))
        dashboard.display.target = self
        dashboard.display.action = #selector(showDisplayMenu(_:))
        dashboard.more.target = self
        dashboard.more.action = #selector(showMoreMenu(_:))
        nano.meters = dashboard.meters
        nano.onChange = { [weak self] in self?.updateStatusButton() }
        dashboard.updateButton.target = self
        dashboard.updateButton.action = #selector(checkForUpdatesFromMenu(_:))
        dashboardPanel.delegate = self
        dashboardPanel.onCancel = { [weak self] in self?.closeDashboard() }
        dashboard.onCancel = { [weak self] in self?.closeDashboard() }
        dashboard.onSizeChange = { [weak self] size in
            guard let self else { return }
            let visible = self.dashboardPanel.screen?.visibleFrame
                ?? self.statusItem.button?.window?.screen?.visibleFrame
                ?? NSScreen.main?.visibleFrame
            self.dashboardPanel.updateSize(size, visibleFrame: visible)
        }

        let menu = moreMenu
        helperRetryMenuItem.target = self
        helperRetryMenuItem.action = #selector(retryHelperInstallation)
        helperRetryMenuItem.isHidden = true
        menu.addItem(helperRetryMenuItem)
        loginItemMenuItem.target = self
        loginItemMenuItem.action = #selector(openLoginItemsSettings)
        loginItemMenuItem.isHidden = true
        menu.addItem(loginItemMenuItem)
        addADI2Items(to: menu)
        checkForUpdatesMenuItem.target = self
        menu.addItem(checkForUpdatesMenuItem)
        automaticCheckMenuItem.target = self
        automaticCheckMenuItem.action = #selector(toggleAutomaticChecks)
        menu.addItem(automaticCheckMenuItem)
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
            title: "卸载 lidawake…",
            action: #selector(uninstallApp),
            keyEquivalent: ""
        )
        uninstallItem.target = self
        menu.addItem(uninstallItem)

        let quitItem = NSMenuItem(
            title: "退出 lidawake 菜单栏",
            action: #selector(quitMenuBar),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.sendAction(on: [.leftMouseDown])
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggleDashboard)
    }

    @objc private func showDisplayMenu(_ sender: NSButton) {
        showMenu(nano.displayMenu(), from: sender)
    }

    @objc private func showMoreMenu(_ sender: NSButton) {
        showMenu(moreMenu, from: sender)
    }

    private func showMenu(_ menu: NSMenu, from sender: NSButton) {
        // A choice in the dashboard's own menus can be outside its bounds.
        showingSubmenu = true
        dashboardDismissal.stop()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
        showingSubmenu = false
        guard dashboardPanel.isVisible else { return }
        if !NSApp.isActive {
            closeDashboard()
        } else {
            focusDashboardWindow()
            watchDashboard()
        }
    }

    private func focusDashboardWindow() {
        guard dashboardPanel.isVisible else { return }
        dashboardPanel.makeKeyAndOrderFront(nil)
        dashboardPanel.makeFirstResponder(dashboard)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard (notification.object as? NSWindow) === dashboardPanel,
              dashboardPanel.isVisible,
              !showingSubmenu else { return }
        closeDashboardOnFocusLoss()
    }

    @objc private func applicationDidResignActiveNotification() {
        guard dashboardPanel.isVisible, !showingSubmenu else { return }
        closeDashboardOnFocusLoss()
    }

    private func closeDashboardOnFocusLoss() {
        sameClick.didClose()
        closeDashboard()
    }

    @objc private func applicationDidBecomeActiveNotification() {
        guard dashboardPanel.isVisible, !showingSubmenu else { return }
        focusDashboardWindow()
    }

    private func watchDashboard() {
        guard dashboardPanel.isVisible else { return }
        dashboardDismissal.start(contains: { [weak self, weak button = statusItem.button] point in
            guard let self else { return false }
            let anchor = button?.window
            let region = PopoverHitRegion(
                popoverFrame: self.dashboardPanel.frame,
                statusItemFrame: anchor?.frame,
                screenTopY: anchor?.screen?.frame.maxY
            )
            return region.contains(point)
        }, dismiss: { [weak self] in self?.closeDashboardOnFocusLoss() })
    }

    private func sampleNano(force: Bool = false) {
        nano.refresh(open: menuIsOpen, hasBattery: hasBattery,
                     systemWatts: batterySnapshot?.systemLoadWatts, force: force)
    }

    @objc private func toggleDashboard() {
        guard let button = statusItem.button else { return }
        if dashboardPanel.isVisible {
            closeDashboard()
            return
        }
        guard !sameClick.alreadyClosed() else { return }
        menuIsOpen = true
        updateADI2MenuItems()
        refreshLoginItemRegistration()
        chargeLimitView?.refresh()
        refreshStatus()
        sampleNano(force: true)
        if let buttonWindow = button.window {
            let anchorRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            if let screen = buttonWindow.screen ?? NSScreen.main {
                let frame = DashboardPanelPlacement.frame(
                    for: dashboard.frame.size,
                    anchor: anchorRect.isEmpty ? buttonWindow.frame : anchorRect,
                    visibleFrame: screen.visibleFrame
                )
                dashboardPanel.updateSize(dashboard.frame.size, visibleFrame: nil)
                dashboardPanel.setFrame(frame, display: false)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        dashboardPanel.makeKeyAndOrderFront(nil)
        dashboardPanel.makeFirstResponder(dashboard)
        dashboardPanel.invalidateShadow()
        menuIsOpen = dashboardPanel.isVisible
        button.highlight(menuIsOpen)
        watchDashboard()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.dashboardPanel.isVisible, !self.showingSubmenu else { return }
            self.focusDashboardWindow()
            self.statusItem.button?.highlight(true)
        }
    }

    private func closeDashboard() {
        guard dashboardPanel.isVisible || menuIsOpen else { return }
        dashboardDismissal.stop()
        menuIsOpen = false
        dashboardPanel.orderOut(nil)
        statusItem.button?.highlight(false)
        let hasOtherKeyableWindow = NSApp.windows.contains {
            $0 !== dashboardPanel && $0.isVisible && $0.canBecomeKey
        }
        if !suppressDeactivateOnClose,
           NSApp.isActive,
           !hasOtherKeyableWindow,
           NSApp.modalWindow == nil {
            NSApp.deactivate()
        }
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
        guard !isEnsuringHelper else { return }
        let installer = HelperInstaller()
        let configurationPath = LidAwakePaths.configurationPath
        isEnsuringHelper = true
        setupError = nil
        helperRetryMenuItem.isHidden = true
        dashboard.statusDetail = nil
        helperPendingMessage = "正在确认状态…"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let readiness = installer.assessReadiness(configurationPath: configurationPath)
            switch readiness {
            case .ready:
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isEnsuringHelper = false
                    self.helperPendingMessage = nil
                    self.refreshStatus()
                }
                return
            case .waitForStartup:
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.helperPendingMessage = "正在等待后台服务…"
                    self.setState(.starting("正在等待后台服务…"))
                }
                if installer.waitUntilReady(
                    configurationPath: configurationPath,
                    initialReadiness: .waitForStartup
                ) {
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.isEnsuringHelper = false
                        self.helperPendingMessage = nil
                        self.refreshStatus()
                    }
                    return
                }
            case .needsInstall:
                break
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.helperPendingMessage = "需要管理员授权…"
                self.setState(.starting("需要管理员授权…"))
            }

            do {
                try installer.install(configurationPath: configurationPath)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isEnsuringHelper = false
                    self.helperPendingMessage = nil
                    self.setupError = nil
                    self.helperRetryMenuItem.isHidden = true
                    self.dashboard.statusDetail = nil
                    self.refreshStatus()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isEnsuringHelper = false
                    self.helperPendingMessage = nil
                    // A cancelled update leaves the previous helper in charge of sleep; say so
                    // instead of claiming nothing is installed.
                    self.refreshStatus()
                    let state = self.helperIsResponding ? "后台服务未更新，旧版仍在运行" : "后台服务未安装"
                    self.setupError = (state, error.localizedDescription)
                    self.helperRetryMenuItem.isHidden = false
                    self.helperRetryMenuItem.toolTip = error.localizedDescription
                    self.dashboard.statusDetail = error.localizedDescription
                    self.setState(.error(state))
                }
            }
        }
    }

    private func refreshStatus() {
        if hasBattery {
            batterySnapshot = BatteryReader.read()
            summaryView.update(with: batterySnapshot, chargeLimit: chargeLimit)
        }
        updateUpdateMenuItems()

        // Read the status before looking at `setupError`: a helper that could not be updated
        // is still running, and the lid display logic needs its current `SleepDisabled`.
        let data = FileManager.default.contents(atPath: AppConstants.statusPath)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        latestStatus = data.flatMap { try? decoder.decode(HelperStatus.self, from: $0) }

        if let setupError {
            dashboard.statusDetail = setupError.detail
            setState(.error(setupError.state))
            return
        }

        guard data != nil else {
            if isEnsuringHelper { helperRetryMenuItem.isHidden = true }
            setState(.starting(isEnsuringHelper ? (helperPendingMessage ?? "正在确认状态…") : "正在等待后台服务…"))
            return
        }

        guard let status = latestStatus else {
            if isEnsuringHelper {
                helperRetryMenuItem.isHidden = true
                setState(.starting(helperPendingMessage ?? "正在确认状态…"))
                return
            }
            setState(.error("状态文件异常"))
            return
        }

        if !helperIsResponding {
            if isEnsuringHelper {
                helperRetryMenuItem.isHidden = true
                setState(.starting(helperPendingMessage ?? "正在确认状态…"))
                return
            }
            // Offer the reinstall here too; otherwise the only way out is restarting the app.
            helperRetryMenuItem.isHidden = false
            helperRetryMenuItem.toolTip = "后台服务超过 25 秒没有更新状态"
            setState(.error("后台服务无响应"))
            return
        }
        helperRetryMenuItem.isHidden = true

        configuredUnplugAwakeMinutes = status.unplugAwakeMinutes
        currentPolicyEnabled = status.policyEnabled
        dashboard.policy.state = status.policyEnabled ? .on : .off
        if hasBattery {
            updateBatteryAwakeMenuItem(
                until: status.batteryAwakeUntil,
                configuredMinutes: status.unplugAwakeMinutes,
                policyEnabled: status.policyEnabled
            )
        }

        dashboard.statusDetail = status.batteryAwakeStopReason == .lowBattery && status.mode == .normal
            ? "电量低于阈值，已停止拔电后保持运行"
            : nil

        if !status.policyEnabled {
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
        let text: String
        switch state {
        case .awake: text = hasBattery ? "已接通电源 · 合盖保持运行" : "已阻止 Mac 自动休眠"
        case .normal, .disabled: text = hasBattery ? "合盖时睡眠" : "允许 Mac 自动休眠"
        default: text = state.text
        }
        if case .error = state {
            dashboard.showState(text, color: state.indicatorColor, displayError: true)
        } else {
            dashboard.showState(text, color: state.indicatorColor)
        }
        updateStatusButton()
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }
        nano.update(button, hasBattery: hasBattery, battery: batterySnapshot, badge: pendingUpdate != nil)
        var text = "lidawake · " + menuState.text
        if let battery = batterySnapshot {
            text += " · 电池 \(battery.percentage)%"
            if battery.isOnACPower { text += battery.isCharging ? " 充电中" : " 已接通电源" }
        }
        if let pendingUpdate { text += " · " + pendingUpdate.tooltipDetail }
        if button.toolTip != text {
            button.setAccessibilityLabel(text)
            button.toolTip = text
        }
    }

    private func updateUpdateMenuItems() {
        checkForUpdatesMenuItem.title = pendingUpdate?.menuItemTitle ?? "检查更新…"
        let updater = updaterController.updater
        dashboard.updateButton.isEnabled = updater.canCheckForUpdates
        automaticCheckMenuItem.state = updater.automaticallyChecksForUpdates ? .on : .off
        // `allowsAutomaticUpdates` is false when automatic checks are off or disallowed.
        automaticUpdateMenuItem.isHidden = !updater.allowsAutomaticUpdates
        automaticUpdateMenuItem.state = updater.automaticallyDownloadsUpdates ? .on : .off
    }

    private var currentUpdateIdleState: UpdateIdleState {
        UpdateIdleState(
            popoverOpen: menuIsOpen,
            curveWindowOpen: curveWindowIsOpen,
            modalOpen: NSApp.modalWindow != nil
        )
    }

    /// Invokes Sparkle's silent install only while the dashboard, curve window and modal alerts
    /// are all closed, so the app never relaunches mid-interaction.
    private func installPendingUpdateIfIdle() {
        guard silentInstallGate.hasPendingInstall else { return }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.installPendingUpdateIfIdle() }
            return
        }
        if silentInstallGate.flushIfIdle(currentUpdateIdleState) {
            setPendingUpdate(nil)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkForUpdatesFromMenu(_:)) {
            return updaterController.updater.canCheckForUpdates
        }
        return true
    }

    private func ensureConfigurationExists() throws {
        guard readConfiguration() == nil else { return }
        try writeConfiguration(LidAwakeConfiguration(enabled: true))
    }

    private func readConfiguration() -> LidAwakeConfiguration? {
        LidAwakeConfiguration.decode(FileManager.default.contents(atPath: LidAwakePaths.configurationPath))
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
        var configuration = readConfiguration() ?? .unreadableFallback
        configuration.enabled.toggle()
        do {
            try writeConfiguration(configuration)
            currentPolicyEnabled = configuration.enabled
            dashboard.policy.state = configuration.enabled ? .on : .off
            if hasBattery {
                updateBatteryAwakeMenuItem(
                    until: configuration.enabled ? latestStatus?.batteryAwakeUntil : nil,
                    configuredMinutes: configuration.unplugAwakeMinutes,
                    policyEnabled: configuration.enabled
                )
            }
            notifyConfigurationChanged()
        } catch {
            setState(.error("无法保存开关状态"))
        }
    }

    @objc private func selectUnplugAwakeDuration(_ sender: NSMenuItem) {
        let minutes = LidAwakePolicy.clampedUnplugAwakeMinutes(sender.tag)
        var configuration = readConfiguration() ?? .unreadableFallback
        configuration.unplugAwakeMinutes = minutes
        configuration.unplugAwakeCancelToken = nil
        do {
            try writeConfiguration(configuration)
            configuredUnplugAwakeMinutes = minutes
            updateBatteryAwakeMenuItem(
                until: minutes == 0 ? nil : latestStatus?.batteryAwakeUntil,
                configuredMinutes: minutes,
                policyEnabled: configuration.enabled
            )
            notifyConfigurationChanged()
        } catch {
            setState(.error("无法保存拔电保持时长"))
        }
    }

    @objc private func cancelCurrentUnplugAwake() {
        var configuration = readConfiguration() ?? .unreadableFallback
        configuration.unplugAwakeCancelToken = UUID().uuidString
        do {
            try writeConfiguration(configuration)
            updateBatteryAwakeMenuItem(
                until: nil,
                configuredMinutes: configuration.unplugAwakeMinutes,
                policyEnabled: configuration.enabled
            )
            notifyConfigurationChanged()
        } catch {
            setState(.error("无法停止本次维持"))
        }
    }

    @MainActor @objc private func showSessionMenu(_ sender: NSButton) {
        let menu = UnplugAwakeMenu.build(
            configuredMinutes: configuredUnplugAwakeMinutes,
            isCountdownActive: dashboard.sessionActive,
            remainingMinutes: activeRemainingMinutes,
            target: self,
            selectAction: #selector(selectUnplugAwakeDuration(_:)),
            cancelAction: #selector(cancelCurrentUnplugAwake)
        )
        showMenu(menu, from: sender)
    }

    private func updateBatteryAwakeMenuItem(
        until: Date?,
        configuredMinutes: Int,
        policyEnabled: Bool
    ) {
        activeRemainingMinutes = until.map { remainingMinutes(until: $0) }
        dashboard.updateSession(
            minutes: activeRemainingMinutes,
            configuredMinutes: configuredMinutes,
            policyEnabled: policyEnabled
        )
    }

    private func remainingMinutes(until: Date) -> Int {
        LidAwakePolicy.remainingDisplayMinutes(until: until, now: Date())
    }

    @objc private func statusTimerFired() {
        refreshStatus()
        sleepDisplayIfLidIsClosed()
        sampleNano()
        adi2Controller.tick()
        if menuIsOpen && !adi2Controller.isConnected {
            adi2VolumeView.update(system: SystemVolume.read())
        }
        // Re-evaluate the output, keyboard connection and device reading.
        refreshVolumeKeys()
        installPendingUpdateIfIdle()
    }

    // MARK: ADI-2 DAC volume

    private var canAdjustCurrentDAC: Bool {
        adi2Controller.isConnected && adi2Controller.activeState?.volumeTenths != nil && DefaultOutputDevice.isADI2DAC()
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
        volumeKeyHold.cancelRepeat()
        let defaults = UserDefaults.standard
        defaults.set(curve.ceilingTenths, forKey: Self.adi2VolumeLimitDefaultsKey)
        defaults.set(curve.pressCount, forKey: Self.adi2CurvePressCountDefaultsKey)
        defaults.set(curve.bendX, forKey: Self.adi2CurveBendXDefaultsKey)
        defaults.set(curve.bendY, forKey: Self.adi2CurveBendYDefaultsKey)
        updateADI2MenuItems()
    }

    @objc private func showADI2CurveWindow() {
        suppressDeactivateOnClose = true
        closeDashboard()
        suppressDeactivateOnClose = false
        volumeHUD.dismissLimit()
        adi2CurveWindow.onChange = { [weak self] curve in
            self?.saveADI2VolumeCurve(curve)
        }
        adi2CurveWindow.onKeyboardChange = { [weak self] enabled in
            guard let self else { return }
            self.setVolumeKeyMode(enabled ? self.enabledVolumeKeyMode : .menu)
        }
        adi2CurveWindow.onClose = { [weak self] in
            guard let self else { return }
            self.curveWindowIsOpen = false
            self.installPendingUpdateIfIdle()
        }
        curveWindowIsOpen = true
        updateKeyboardSetting()
        adi2CurveWindow.update(curve: adi2VolumeCurve, currentTenths: adi2Controller.activeState?.volumeTenths)
        adi2CurveWindow.present()
    }

    private func addADI2Items(to menu: NSMenu) {
        adi2VolumeView.onOpenCurve = { [weak self] in self?.showADI2CurveWindow() }
        volumeHUD.onOpenCurve = adi2VolumeView.onOpenCurve
        adi2VolumeView.onSystemChange = { [weak self] in
            self?.adi2VolumeView.update(system: SystemVolume.read())
        }
        volumeHUD.menuView = adi2VolumeView
        adi2VolumeView.onVolumeChanged = { [weak self] tenths in
            guard let self, let output = self.adi2Controller.activeOutput,
                  self.adi2Controller.activeState?.locked == false else { return }
            self.adi2Controller.setVolume(tenths, on: output)
        }
        adi2VolumeView.onButton = { [weak self] key in
            self?.adjustVolume(key, fine: NSEvent.modifierFlags.contains([.option, .shift]), showHUD: false)
        }
        adi2CurveMenuItem.target = self
        adi2CurveMenuItem.action = #selector(showADI2CurveWindow)
        menu.addItem(adi2CurveMenuItem)
        menu.addItem(adi2SeparatorItem)
    }

    private func updateKeyboardSetting() {
        adi2CurveWindow.updateKeyboard(enabled: volumeKeyMode != .menu,
                                       shortcuts: enabledVolumeKeyMode == .shortcuts,
                                       problem: volumeKeyStatus.problem)
    }

    private func setVolumeKeyMode(_ selected: VolumeKeyMode) {
        guard selected != volumeKeyMode else { return }
        volumeKeyHold.reset()
        volumeKeyMode = selected
        selected.save()
        refreshVolumeKeys()
    }

    @objc private func keySessionChanged(_ event: Notification) {
        switch event.name {
        case NSWorkspace.screensDidSleepNotification: screenAsleep = true
        case NSWorkspace.screensDidWakeNotification: screenAsleep = false
        case NSWorkspace.sessionDidResignActiveNotification: sessionInactive = true
        case NSWorkspace.sessionDidBecomeActiveNotification: sessionInactive = false
        default: return
        }
        if screenAsleep || sessionInactive {
            volumeKeyHold.reset()
            volumeHUD.dismiss()
            closeDashboard()
        }
        refreshVolumeKeys()
    }

    private func pressVolumeKey(_ binding: VolumeShortcuts.Binding, source: VolumeKeyMode) {
        guard volumeKeyMode == source, volumeKeyStatus.isRunning, canAdjustCurrentDAC,
              !screenAsleep, !sessionInactive, let output = adi2Controller.activeOutput else { return }
        if source == .mappedKeys, !receivedMappedShortcut {
            receivedMappedShortcut = true
            volumeLog.info("Initial mapped volume shortcut received")
        }

        // Pin the gesture to one DAC output. A held key must never start
        // adjusting newly connected headphones or undo a physical knob turn.
        var previousLevel: Int?
        volumeKeyHold.press(binding.key) { [weak self] in
            guard let self, self.volumeKeyMode == source, self.volumeKeyStatus.isRunning,
                  !self.screenAsleep, !self.sessionInactive, self.canAdjustCurrentDAC,
                  self.adi2Controller.activeOutput == output, let state = self.adi2Controller.activeState,
                  let level = state.volumeTenths else { return false }
            if source == .mappedKeys && !self.mappedKeys.isRunning { return false }
            if let previousLevel {
                guard !state.locked, !state.muted, level == previousLevel else { return false }
                if !self.repeatedVolumeShortcut {
                    self.repeatedVolumeShortcut = true
                    self.volumeLog.info("Initial held volume shortcut repeated")
                }
            }
            self.adjustVolume(binding.key, fine: binding.fine, showHUD: true)
            guard binding.key != .mute, self.adi2Controller.activeOutput == output,
                  let next = self.adi2Controller.activeState?.volumeTenths, next != level else { return false }
            previousLevel = next
            return binding.key == .up ? next < self.adi2VolumeCurve.ceilingTenths : next > ADI2Volume.minimumTenths
        }
    }

    private func updateADI2MenuItems() {
        let curve = adi2VolumeCurve
        adi2VolumeView.curve = curve
        if !adi2Controller.isConnected || (adi2Controller.activeState?.volumeTenths ?? ADI2Volume.minimumTenths) < curve.ceilingTenths {
            volumeHUD.dismissLimit()
        }
        if adi2CurveWindow.window?.isVisible == true {
            adi2CurveWindow.update(curve: curve, currentTenths: adi2Controller.activeState?.volumeTenths)
        }
        if adi2Controller.isConnected {
            adi2VolumeView.update(output: adi2Controller.activeOutput, state: adi2Controller.activeState,
                                  timedOut: adi2Controller.timedOut)
        } else {
            adi2VolumeView.update(system: SystemVolume.read())
        }
        refreshVolumeKeys()
    }

    private func refreshVolumeKeys() {
        let connected = adi2Controller.isConnected
        adi2CurveMenuItem.isHidden = !connected
        adi2SeparatorItem.isHidden = !connected

        let status = VolumeKeyStatus.refresh(
            mode: volumeKeyMode,
            connected: connected,
            defaultOutput: DefaultOutputDevice.isADI2DAC(),
            hasLevel: adi2Controller.activeState?.volumeTenths != nil,
            timedOut: adi2Controller.timedOut,
            shortcuts: volumeShortcuts,
            mapped: mappedKeys,
            mappingPaused: screenAsleep || sessionInactive
        )
        if !status.isRunning { volumeKeyHold.reset() }
        if adi2Controller.activeState?.locked == true { volumeKeyHold.cancelRepeat() }
        guard status != volumeKeyStatus else { return }
        let previous = volumeKeyStatus
        volumeKeyStatus = status
        // Info messages aren't kept on disk. Status changes are rare and explain later reports.
        volumeLog.notice("Volume keys: \(String(describing: status), privacy: .public)")
        if adi2CurveWindow.window?.isVisible == true { updateKeyboardSetting() }
        if previous.isRunning, status == .checkMIDI {
            volumeHUD.showNotice(title: "ADI-2 暂无响应", detail: "检查 USB 连接和 MIDI Control", success: false)
        }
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

    @objc private func checkForUpdatesFromMenu(_ sender: Any?) {
        closeDashboard()
        updaterController.checkForUpdates(sender)
    }

    @objc private func toggleAutomaticChecks() {
        updaterController.updater.automaticallyChecksForUpdates.toggle()
        updateUpdateMenuItems()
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
        alert.messageText = "卸载 lidawake？"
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
        alert.messageText = "无法卸载 lidawake"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    fileprivate func setPendingUpdate(_ update: PendingUpdate?) {
        guard pendingUpdate != update else { return }
        pendingUpdate = update
        dashboard.updatePendingUpdate(update)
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
        let installedNow = silentInstallGate.enqueue(
            version: version,
            install: {
                let message = "lidawake: 正在安装更新 \(version) 并重新启动\n"
                FileHandle.standardError.write(Data(message.utf8))
                immediateInstallHandler()
            },
            idleState: currentUpdateIdleState
        )
        if installedNow {
            setPendingUpdate(nil)
        }
        return true
    }

    func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        silentInstallGate.clear()
        updateUpdateMenuItems()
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
        setPendingUpdate(PendingUpdate(
            version: update.displayVersionString,
            requiresUserAttention: update.isMajorUpgrade
        ))
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        setPendingUpdate(nil)
    }

    func standardUserDriverWillFinishUpdateSession() {
        setPendingUpdate(nil)
    }
}

if CommandLine.arguments.dropFirst().first == MappingCleanup.flag {
    MappingCleanup.run()
}

// The uninstall script puts the login item back when the administrator step is cancelled.
if CommandLine.arguments.dropFirst().first == "--register-login-item" {
    do {
        try LoginItemRegistration.ensureRegistered()
        exit(EXIT_SUCCESS)
    } catch {
        let message = "lidawake: 无法注册登录项：\(error.localizedDescription)\n"
        FileHandle.standardError.write(Data(message.utf8))
        exit(EXIT_FAILURE)
    }
}

if CommandLine.arguments.dropFirst().first == "--unregister-login-item" {
    do {
        try LoginItemRegistration.unregister()
        exit(EXIT_SUCCESS)
    } catch {
        let message = "lidawake: 无法取消登录项：\(error.localizedDescription)\n"
        FileHandle.standardError.write(Data(message.utf8))
        exit(EXIT_FAILURE)
    }
}

private let application = NSApplication.shared
private let applicationDelegate = AppDelegate()
application.delegate = applicationDelegate
application.run()
