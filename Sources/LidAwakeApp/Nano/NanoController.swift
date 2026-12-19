import AppKit

/// Data reads stay off the main thread. Only the status metrics are sampled
/// while collapsed, and the popover uses the app's existing one-second tick.
final class NanoController: NSObject {
    private static let ringsKey = "NanoMenuBarRings"
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "com.kafeifei.LidAwake.telemetry", qos: .utility)
    private let sampler = NanoMonitor()
    private var metrics: Set<NanoMetric>
    private var rings: Bool
    private var busy = false
    private var snapshot = NanoSnapshot()
    private var previous: Presentation?
    private var lastSample: TimeInterval?
    weak var meters: NanoMetersView?
    var onChange: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        metrics = NanoMetric.load(from: defaults)
        rings = defaults.bool(forKey: Self.ringsKey)
    }

    func refresh(open: Bool, hasBattery: Bool, systemWatts: Double?, force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard !busy else { return }
        if !force, let lastSample, now - lastSample < (open ? 0.75 : 1.75) { return }
        lastSample = now
        busy = true
        let visible = open ? Set(NanoMetric.allCases) : metrics
        queue.async { [weak self, sampler] in
            let sample = sampler.sample(visible, menuOpen: open, now: now)
            let power = open ? sampler.power.sample() : ChipPower()
            let total = open && !hasBattery ? sampler.desktopSensor?.readSystemWatts() : systemWatts
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.busy = false
                self.snapshot = sample
                self.meters?.update(snapshot: sample, power: power, systemWatts: total)
                self.onChange?()
            }
        }
    }

    private struct Presentation: Equatable {
        let bar: NanoBar
        let hasBattery: Bool
        let percentage: Int?
        let charging: Bool
        let plugged: Bool
        let badge: Bool
        let appearance: NSAppearance.Name
    }

    func update(_ button: NSStatusBarButton, hasBattery: Bool, battery: BatterySnapshot?, badge: Bool) {
        let appearance = button.effectiveAppearance
        let bar = NanoBar(metrics: metrics, snapshot: snapshot, rings: rings)
        let next = Presentation(bar: bar, hasBattery: hasBattery, percentage: battery?.percentage,
                                charging: battery?.isCharging == true, plugged: battery?.isOnACPower == true,
                                badge: badge, appearance: appearance.name)
        guard next != previous else { return }
        previous = next
        let icon = hasBattery
            ? BatteryMenuBarIcon.make(percentage: next.percentage, isCharging: next.charging,
                                      isOnACPower: next.plugged, rings: bar.rings,
                                      showsUpdateBadge: badge, appearance: appearance)
            : BatteryMenuBarIcon.desktop(hasMetrics: !metrics.isEmpty, showsUpdateBadge: badge,
                                         appearance: appearance, rings: rings)
        button.image = bar.image(beside: icon, appearance: appearance)
    }

    func displayMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "菜单栏显示", action: nil, keyEquivalent: "")
        for metric in NanoMetric.allCases {
            let item = menu.addItem(withTitle: metric.title, action: #selector(toggle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = metric.rawValue
            item.state = metrics.contains(metric) ? .on : .off
        }
        menu.addItem(.separator())
        for (index, title) in ["迷你柱条", "三合一圆环"].enumerated() {
            let item = menu.addItem(withTitle: title, action: #selector(style(_:)), keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: NanoGauge(rings: index == 1).menuSymbol, accessibilityDescription: nil)
            item.tag = index
            if index == 1 {
                item.toolTip = "左侧 CPU，右侧 GPU。合计超过 100% 时两侧同比例压缩、加深。\n圆心高度表示内存用量，颜色表示内存压力。"
            }
            item.state = (index == 1) == rings ? .on : .off
        }
        return menu
    }

    @objc private func toggle(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let metric = NanoMetric(rawValue: name) else { return }
        if !metrics.insert(metric).inserted { metrics.remove(metric) }
        defaults.set(metrics.map(\.rawValue).sorted(), forKey: NanoMetric.defaultsKey)
        onChange?()
    }

    @objc private func style(_ sender: NSMenuItem) {
        rings = sender.tag == 1
        defaults.set(rings, forKey: Self.ringsKey)
        onChange?()
    }
}
