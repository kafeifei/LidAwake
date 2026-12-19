import AppKit
import Foundation
import IOKit
import IOKit.ps
import LidAwakeCore

struct BatterySnapshot {
    let percentage: Int
    let isCharging: Bool
    let isCharged: Bool
    let isOnACPower: Bool
    let timeToEmptyMinutes: Int?
    let timeToFullMinutes: Int?
    let adapterCapacityWatts: Int?
    let systemLoadWatts: Double?
    let externalInputWatts: Double?
    let batteryWatts: Double?

    var flow: BatteryFlow {
        LidAwakePolicy.batteryFlow(forWatts: batteryWatts)
    }
}

enum BatteryReader {
    private static let systemPowerSensor = SystemPowerSensor()
    private static var batteryFlowResolver = BatteryFlowResolver()

    private struct PowerTelemetry {
        let isCharging: Bool
        let isOnACPower: Bool
        let systemLoadWatts: Double?
        let externalInputWatts: Double?
        let batteryWatts: Double?
    }

    static var hasInternalBattery: Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        return sources.contains { source in
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?
                .takeUnretainedValue() as? [String: Any] else { return false }
            return description[kIOPSTypeKey as String] as? String == kIOPSInternalBatteryType as String
        }
    }

    static func read() -> BatterySnapshot? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  (description["Type"] as? String) == "InternalBattery",
                  let current = (description["Current Capacity"] as? NSNumber)?.doubleValue,
                  let maximum = (description["Max Capacity"] as? NSNumber)?.doubleValue,
                  maximum > 0 else {
                continue
            }

            let sourceState = description["Power Source State"] as? String
            let isCharging = (description["Is Charging"] as? NSNumber)?.boolValue ?? false
            let isCharged = (description["Is Charged"] as? NSNumber)?.boolValue ?? false
            let timeToEmpty = normalizedTime(description["Time to Empty"] as? NSNumber)
            let timeToFull = normalizedTime(description["Time to Full Charge"] as? NSNumber)
            let isOnACPower = sourceState == (kIOPSACPowerValue as String)
            let telemetry = readPowerTelemetry(
                isCharging: isCharging,
                isOnACPower: isOnACPower
            )

            return BatterySnapshot(
                percentage: Int((current / maximum * 100).rounded()),
                isCharging: telemetry.isCharging,
                isCharged: isCharged,
                isOnACPower: telemetry.isOnACPower,
                timeToEmptyMinutes: timeToEmpty,
                timeToFullMinutes: timeToFull,
                adapterCapacityWatts: readAdapterCapacityWatts(),
                systemLoadWatts: telemetry.systemLoadWatts,
                externalInputWatts: telemetry.externalInputWatts,
                batteryWatts: telemetry.batteryWatts
            )
        }

        return nil
    }

    private static func normalizedTime(_ number: NSNumber?) -> Int? {
        guard let value = number?.intValue, value > 0 else { return nil }
        return value
    }

    private static func readAdapterCapacityWatts() -> Int? {
        guard let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
              let watts = details["Watts"] as? NSNumber else {
            return nil
        }
        return watts.intValue
    }

    private static func readPowerTelemetry(
        isCharging: Bool,
        isOnACPower: Bool
    ) -> PowerTelemetry {
        let systemLoadWatts = systemPowerSensor?.readSystemWatts()
        let externalInputWatts = systemPowerSensor?.readExternalInputWatts()
        let batteryDischargeWatts = systemPowerSensor?.readBatteryDischargeWatts()

        guard let matching = IOServiceMatching("AppleSmartBattery") else {
            return PowerTelemetry(
                isCharging: isCharging,
                isOnACPower: isOnACPower,
                systemLoadWatts: systemLoadWatts,
                externalInputWatts: externalInputWatts,
                batteryWatts: nil
            )
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else {
            return PowerTelemetry(
                isCharging: isCharging,
                isOnACPower: isOnACPower,
                systemLoadWatts: systemLoadWatts,
                externalInputWatts: externalInputWatts,
                batteryWatts: nil
            )
        }
        defer { IOObjectRelease(service) }

        var unmanagedProperties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(
            service,
            &unmanagedProperties,
            kCFAllocatorDefault,
            0
        ) == KERN_SUCCESS,
        let properties = unmanagedProperties?.takeRetainedValue() as? [String: Any] else {
            return PowerTelemetry(
                isCharging: isCharging,
                isOnACPower: isOnACPower,
                systemLoadWatts: systemLoadWatts,
                externalInputWatts: externalInputWatts,
                batteryWatts: nil
            )
        }

        let registryIsOnACPower = (properties["ExternalConnected"] as? NSNumber)?.boolValue
            ?? isOnACPower

        let flow = batteryFlowResolver.resolve(
            systemLoadWatts: systemLoadWatts,
            externalInputWatts: externalInputWatts,
            displayedBatteryWatts: batteryDischargeWatts,
            systemIsCharging: isCharging,
            isOnACPower: registryIsOnACPower
        )
        let resolvedIsCharging = flow == .charging
        let batteryWatts: Double?
        switch flow {
        case .charging:
            batteryWatts = readChargingBatteryWatts(from: properties)
        case .discharging:
            batteryWatts = batteryDischargeWatts.map { -abs($0) }
        case .idle:
            batteryWatts = 0
        case .unknown:
            batteryWatts = nil
        }

        return PowerTelemetry(
            isCharging: resolvedIsCharging,
            isOnACPower: registryIsOnACPower,
            systemLoadWatts: systemLoadWatts,
            externalInputWatts: externalInputWatts,
            batteryWatts: batteryWatts
        )
    }

    private static func readChargingBatteryWatts(from properties: [String: Any]) -> Double? {
        guard let charger = properties["ChargerData"] as? [String: Any],
              let voltage = (properties["Voltage"] as? NSNumber)?.int64Value,
              let currentNumber = charger["ChargingCurrent"] as? NSNumber,
              voltage > 0 else {
            return nil
        }
        let current = normalizedSignedMilliamps(currentNumber.int64Value)
        guard current >= 0 else { return nil }
        return LidAwakePolicy.batteryWatts(
            voltageMillivolts: voltage,
            currentMilliamps: current
        )
    }

    private static func normalizedSignedMilliamps(_ rawValue: Int64) -> Int64 {
        if rawValue > Int64(Int16.max), rawValue <= Int64(UInt16.max) {
            return Int64(Int16(bitPattern: UInt16(rawValue)))
        }
        return rawValue
    }

}

enum BatteryTextFormatter {
    static func estimate(for snapshot: BatterySnapshot, chargeLimit: Int?) -> String {
        let target = min(max(chargeLimit ?? 100, 1), 100)

        if snapshot.isOnACPower && target < 100 && snapshot.percentage >= target && !snapshot.isCharging {
            if snapshot.percentage == target {
                return "已充至 \(target)% 上限"
            }
            return "当前 \(snapshot.percentage)% · 上限 \(target)%"
        }
        if snapshot.isCharged || snapshot.percentage >= 100 {
            return target < 100 ? "已充至 \(target)% 上限" : "电池已充满"
        }
        if snapshot.isCharging {
            guard let minutes = BatteryChargeTimeEstimator.minutesToTarget(
                currentPercentage: snapshot.percentage,
                targetPercentage: target,
                systemMinutesToFull: snapshot.timeToFullMinutes
            ) else {
                return "正在估算充至 \(target)% 的时间…"
            }
            if minutes == 0 { return "已充至 \(target)% 上限" }
            return "预计 \(duration(minutes))后充至 \(target)%"
        }
        if !snapshot.isOnACPower {
            guard let minutes = snapshot.timeToEmptyMinutes else { return "正在估算剩余时间…" }
            return "预计还可使用 \(duration(minutes))"
        }
        return "已接通电源，暂未充电"
    }

    static func watts(_ value: Double?) -> String {
        guard let value else { return "—" }
        if abs(value) < 0.05 { return "0.0 W" }
        return String(format: "%.1f W", value)
    }

    static func powerTitle(adapterCapacityWatts: Int?) -> String {
        adapterCapacityWatts.map { "电源 \($0)W" } ?? "电源"
    }

    private static func duration(_ totalMinutes: Int) -> String {
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours == 0 { return "\(minutes) 分钟" }
        if minutes == 0 { return "\(hours) 小时" }
        return "\(hours) 小时 \(minutes) 分钟"
    }
}

enum BatteryMenuBarIcon {
    /// Metrics alone form the desktop button. Keep a small, clickable entry
    /// when all four are disabled, and preserve Sparkle's update indicator.
    static func desktop(hasMetrics: Bool, showsUpdateBadge: Bool, appearance: NSAppearance) -> NSImage? {
        guard !hasMetrics || showsUpdateBadge else { return nil }
        let width: CGFloat = hasMetrics ? 8 : 18
        return NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
            appearance.performAsCurrentDrawingAppearance {
                if !hasMetrics {
                    NSColor.labelColor.setFill()
                    for x in [2, 7.5, 13] {
                        NSBezierPath(ovalIn: NSRect(x: x, y: 7.5, width: 3, height: 3)).fill()
                    }
                }
                if showsUpdateBadge { drawUpdateBadge(width: width) }
            }
            return true
        }
    }

    /// Keep the percentage legible even at very low charge. The adjacent
    /// symbol distinguishes active charging from a connected idle adapter.
    static func make(
        percentage: Int?, isCharging: Bool, isOnACPower: Bool,
        showsUpdateBadge: Bool = false, appearance: NSAppearance? = nil
    ) -> NSImage {
        let width: CGFloat = isOnACPower ? 49 : 37
        return NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
            let draw = {
                let level = percentage.map { min(100, max(0, $0)) }
                let box = NSRect(x: 0, y: 2, width: 33, height: 14)
                let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
                let ink = NSColor.labelColor
                let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let inverse: NSColor = dark ? .black : .white
                ink.withAlphaComponent(0.68).setFill()
                path.fill()
                NSBezierPath(roundedRect: NSRect(x: 34, y: 7, width: 2, height: 4), xRadius: 1, yRadius: 1).fill()
                let text = (level.map { "\($0)%" } ?? "—") as NSString
                let font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
                let size = text.size(withAttributes: [.font: font])
                let origin = NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2)
                text.draw(at: origin, withAttributes: [.font: font, .foregroundColor: inverse])
                if let level {
                    NSGraphicsContext.saveGraphicsState()
                    path.addClip()
                    NSRect(x: 0, y: 2, width: 33 * CGFloat(level) / 100, height: 14).clip()
                    let fill = isCharging ? NSColor(srgbRed: 0.35, green: 0.89, blue: 0.69, alpha: 1)
                        : level <= 10 ? .systemRed : ink
                    fill.setFill()
                    box.fill()
                    let textInk: NSColor = isCharging || level <= 10 ? .black : inverse
                    text.draw(at: origin, withAttributes: [.font: font, .foregroundColor: textInk])
                    NSGraphicsContext.restoreGraphicsState()
                }
                if isOnACPower {
                    let rect = NSRect(x: 38, y: 2, width: 11, height: 14)
                    let symbol = isCharging ? "bolt.fill" : "powerplug.fill"
                    NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.draw(in: rect)
                    ink.setFill()
                    rect.fill(using: .sourceAtop)
                }
                if showsUpdateBadge { drawUpdateBadge(width: width) }
            }
            if let appearance { appearance.performAsCurrentDrawingAppearance(draw) } else { draw() }
            return true
        }
    }

    /// A filled red dot in the top-right corner, with the artwork behind it cleared so the
    /// dot keeps a visible gap from the battery outline.
    private static func drawUpdateBadge(width: CGFloat) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let diameter: CGFloat = 6
        let inset: CGFloat = 0.5
        let badgeRect = NSRect(
            x: width - diameter - inset,
            y: 18 - diameter - inset,
            width: diameter,
            height: diameter
        )

        context.saveGState()
        context.setBlendMode(.clear)
        NSBezierPath(ovalIn: badgeRect.insetBy(dx: -1, dy: -1)).fill()
        context.restoreGState()

        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: badgeRect).fill()
    }

}

private final class BatteryGaugeView: NSView {
    var percentage = 0 { didSet { if percentage != oldValue { needsDisplay = true } } }
    var isCharging = false { didSet { if isCharging != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let fraction = CGFloat(min(max(percentage, 0), 100)) / 100
        let rect = NSRect(x: 0, y: 1, width: bounds.width - 4, height: bounds.height - 2)
        let body = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        NSColor.labelColor.withAlphaComponent(0.17).setFill()
        body.fill()
        NSColor.secondaryLabelColor.setFill()
        let terminal = NSRect(x: rect.maxX + 1.5, y: bounds.midY - 3, width: 2, height: 6)
        NSBezierPath(roundedRect: terminal, xRadius: 1, yRadius: 1).fill()

        let mint = NSColor(srgbRed: 0.35, green: 0.88, blue: 0.69, alpha: 1)
        let color: NSColor = isCharging ? mint : (percentage <= 10 ? .systemRed : .labelColor)
        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        color.setFill()
        NSRect(x: 0, y: rect.minY, width: rect.width * fraction, height: rect.height).fill()
        NSGraphicsContext.restoreGraphicsState()

        if isCharging {
            let bolt = NSBezierPath()
            bolt.move(to: NSPoint(x: 19, y: 0))
            bolt.line(to: NSPoint(x: 11, y: 11))
            bolt.line(to: NSPoint(x: 16, y: 11))
            bolt.line(to: NSPoint(x: 15, y: 20))
            bolt.line(to: NSPoint(x: 23, y: 8))
            bolt.line(to: NSPoint(x: 18, y: 8))
            bolt.close()
            mint.setStroke()
            bolt.lineWidth = 1
            bolt.stroke()
            NSColor(srgbRed: 0.07, green: 0.2, blue: 0.18, alpha: 1).setFill()
            bolt.fill()
        }
    }
}

final class BatterySummaryView: NSView {
    private static let size = NSSize(width: 294, height: 77)
    private let gauge = BatteryGaugeView(frame: NSRect(x: 7, y: 6, width: 38, height: 20))
    private let percentageLabel = NSTextField(labelWithString: "—")
    private let estimateLabel = NSTextField(labelWithString: "正在读取电池…")
    private let adapterValue = NSTextField(labelWithString: "—")
    private let inputValue = NSTextField(labelWithString: "—")
    private let systemValue = NSTextField(labelWithString: "—")
    private let batteryValue = NSTextField(labelWithString: "—")

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { Self.size }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        percentageLabel.font = .systemFont(ofSize: 21, weight: .semibold)
        percentageLabel.frame = NSRect(x: 50, y: 2, width: 62, height: 28)
        estimateLabel.font = .systemFont(ofSize: 12)
        estimateLabel.textColor = .secondaryLabelColor
        estimateLabel.alignment = .right
        estimateLabel.lineBreakMode = .byTruncatingTail
        addSubview(gauge)
        addSubview(percentageLabel)
        addSubview(estimateLabel)

        let columns = [
            ("电源", "powerplug", "电源适配器额定功率", adapterValue),
            ("输入", "arrow.down.to.line", "实时外部输入功率", inputValue),
            ("电脑", "laptopcomputer", "电脑整机功率", systemValue),
            ("电池", "battery.75", "电池净功率，正值为充电，负值为放电", batteryValue),
        ]
        let width = bounds.width / CGFloat(columns.count)
        for (index, column) in columns.enumerated() {
            let (name, symbol, hint, value) = column
            let center = (width * (CGFloat(index) + 0.5)).rounded()
            if index > 0 {
                let rule = NSBox(frame: NSRect(x: (width * CGFloat(index)).rounded(), y: 37, width: 1, height: 32))
                rule.boxType = .separator
                addSubview(rule)
            }

            let icon = NSImageView(frame: NSRect(x: center - 20, y: 37, width: 14, height: 14))
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon.contentTintColor = .secondaryLabelColor
            icon.imageScaling = .scaleProportionallyUpOrDown
            let title = NSTextField(labelWithString: name)
            title.font = .systemFont(ofSize: 11)
            title.textColor = .secondaryLabelColor
            title.frame = NSRect(x: center - 5, y: 36, width: 28, height: 16)
            value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            value.alignment = .center
            value.frame = NSRect(x: center - 36, y: 53, width: 72, height: 17)
            for view in [icon, title, value] as [NSView] {
                view.toolTip = hint
                addSubview(view)
            }
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityChildren([])
        update(with: nil)
    }

    required init?(coder: NSCoder) { nil }

    func update(with snapshot: BatterySnapshot?, chargeLimit: Int? = nil) {
        gauge.percentage = snapshot?.percentage ?? 0
        gauge.isCharging = snapshot?.isCharging ?? false
        percentageLabel.stringValue = snapshot.map { "\($0.percentage)%" } ?? "—"
        let estimate = snapshot.map {
            BatteryTextFormatter.estimate(for: $0, chargeLimit: chargeLimit)
        } ?? "正在读取电池…"
        let left = percentageLabel.frame.minX + percentageLabel.intrinsicContentSize.width + 7
        estimateLabel.frame = NSRect(x: left, y: 8, width: bounds.width - left - 5, height: 18)
        let normalFont = NSFont.systemFont(ofSize: 12)
        let textWidth = (estimate as NSString).size(withAttributes: [.font: normalFont]).width
        estimateLabel.font = textWidth + 5 > estimateLabel.frame.width ? .systemFont(ofSize: 11) : normalFont
        estimateLabel.stringValue = estimate
        estimateLabel.toolTip = estimate

        adapterValue.stringValue = snapshot?.adapterCapacityWatts.map { "\($0) W" }
            ?? (snapshot?.isOnACPower == false ? "未连接" : "—")
        inputValue.stringValue = BatteryTextFormatter.watts(snapshot?.externalInputWatts)
        systemValue.stringValue = BatteryTextFormatter.watts(snapshot?.systemLoadWatts)
        let watts = snapshot?.batteryWatts
        let prefix = (watts ?? 0) >= 0.05 ? "+" : ""
        batteryValue.stringValue = prefix + BatteryTextFormatter.watts(watts)
        setAccessibilityLabel([
            "电池 \(percentageLabel.stringValue)",
            estimateLabel.stringValue,
            "电源适配器 \(adapterValue.stringValue)",
            "实时输入 \(inputValue.stringValue)",
            "电脑 \(systemValue.stringValue)",
            "电池净功率 \(batteryValue.stringValue)",
        ].joined(separator: "，"))
    }
}
