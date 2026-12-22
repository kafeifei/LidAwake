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

        if !snapshot.isOnACPower {
            guard let minutes = snapshot.timeToEmptyMinutes else { return "正在估算剩余时间…" }
            return "预计还可使用 \(duration(minutes))"
        }
        if target < 100 && snapshot.percentage >= target && !snapshot.isCharging {
            if snapshot.percentage == target {
                return "已充至 \(target)% 上限"
            }
            return "当前 \(snapshot.percentage)% · 上限 \(target)%"
        }
        if snapshot.isCharged || snapshot.percentage >= 100 { return "电池已充满" }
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
        return "已接通电源，暂未充电"
    }

    static func status(for snapshot: BatterySnapshot, chargeLimit: Int?) -> String {
        guard snapshot.isOnACPower else {
            return snapshot.timeToEmptyMinutes.map { "剩余 \(duration($0))" } ?? "电池供电 · 正在估算"
        }
        let target = min(max(chargeLimit ?? 100, 1), 100)
        if target < 100 && snapshot.percentage >= target { return "已达到充电上限" }
        if snapshot.isCharged || snapshot.percentage >= 100 { return "电量已满" }
        guard snapshot.isCharging else { return "已接通电源 · 未充电" }
        guard let minutes = BatteryChargeTimeEstimator.minutesToTarget(
            currentPercentage: snapshot.percentage, targetPercentage: target,
            systemMinutesToFull: snapshot.timeToFullMinutes
        ) else { return "充电中 · 正在估算" }
        return "充电中 · 还需 \(duration(minutes))"
    }

    static func wattNumber(_ value: Double?, signed: Bool = false) -> String? {
        guard let value, value.isFinite else { return nil }
        if abs(value) < 0.05 { return "0.0" }
        return String(format: signed ? "%+.1f" : "%.1f", value)
    }

    private static func duration(_ totalMinutes: Int) -> String {
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours == 0 { return "\(minutes) 分钟" }
        if minutes == 0 { return "\(hours) 小时" }
        return "\(hours) 小时 \(minutes) 分钟"
    }
}

/// Percentage and power state are independent. For example, a charge limit
/// can leave a plugged-in machine at 80% without drawing charge.
struct BatteryMark: Equatable {
    let percentage: Int?
    let charging: Bool
    let plugged: Bool

    init(_ percentage: Int?, charging: Bool, plugged: Bool) {
        self.percentage = percentage.map { min(100, max(0, $0)) }
        self.charging = charging
        self.plugged = plugged
    }

    var text: String { percentage.map { "\($0)%" } ?? "—" }
    var isLow: Bool { !charging && (percentage ?? 100) <= 10 }

    var color: NSColor {
        if charging { return NanoStyle.cpu }
        return isLow ? NanoStyle.low : NanoStyle.battery
    }

    var symbol: String {
        if charging { return "bolt.fill" }
        if plugged { return "powerplug.fill" }
        guard let percentage else { return "minus" }
        return "battery.\(Int((Double(percentage) / 25).rounded()) * 25)"
    }
}

enum BatteryMenuBarIcon {
    /// Metrics alone form the desktop button. Keep a small, clickable entry
    /// when all four are disabled, and preserve Sparkle's update indicator.
    static func desktop(hasMetrics: Bool, showsUpdateBadge: Bool, appearance: NSAppearance,
                        rings: Bool = false) -> NSImage? {
        guard !hasMetrics || showsUpdateBadge else { return nil }
        let width: CGFloat = hasMetrics ? 8 : (showsUpdateBadge ? 25 : 18)
        return NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
            appearance.performAsCurrentDrawingAppearance {
                if !hasMetrics {
                    let symbol = NanoGauge(rings: rings).menuSymbol
                    NanoStyle.drawSymbol(symbol, in: NSRect(x: 0, y: 0, width: 18, height: 18), ink: .labelColor)
                }
                if showsUpdateBadge { drawUpdateBadge(width: width) }
            }
            return true
        }
    }

    /// One gauge in either style. The exact level remains in the popover and tooltip.
    static func make(
        percentage: Int?, isCharging: Bool, isOnACPower: Bool, rings: Bool = false,
        showsUpdateBadge: Bool = false, appearance: NSAppearance? = nil
    ) -> NSImage {
        let mark = BatteryMark(percentage, charging: isCharging, plugged: isOnACPower)
        let style = NanoGauge(rings: rings)
        let width = style.markWidth + (showsUpdateBadge ? 7 : 0)
        return NSImage(size: NSSize(width: width, height: 18), flipped: false) { rect in
            let draw = {
                if rings {
                    let center = NSPoint(x: style.markWidth / 2, y: rect.midY)
                    NanoGauge.ring(center: center, radius: 8, width: 2,
                                   progress: CGFloat(mark.percentage ?? 0) / 100,
                                   color: mark.color, track: NSColor.labelColor.withAlphaComponent(0.19))
                    let box = NSRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)
                    NanoStyle.drawSymbol(mark.symbol, in: box, ink: mark.isLow ? NanoStyle.low : .labelColor)
                } else {
                    let body = NSRect(x: 0, y: rect.midY - 8, width: style.markWidth, height: 14)
                    drawCell(mark, in: body)
                }
                if showsUpdateBadge { drawUpdateBadge(width: width) }
            }
            if let appearance { appearance.performAsCurrentDrawingAppearance(draw) } else { draw() }
            return true
        }
    }

    /// The terminal and the power symbol share the same 8 × 16 pt footprint as a load bar.
    private static func drawCell(_ mark: BatteryMark, in box: NSRect) {
        let ink = mark.isLow ? NanoStyle.low : NSColor.labelColor
        NanoGauge.bar(value: mark.percentage, color: mark.color, track: ink, in: box)
        let cap = NSRect(x: box.midX - 2, y: box.maxY + 1, width: 4, height: 1)
        ink.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: cap, xRadius: 0.5, yRadius: 0.5).fill()
        if mark.percentage == nil {
            NanoStyle.drawSymbol(mark.symbol, in: box.insetBy(dx: 1, dy: 3), ink: ink)
            return
        }
        guard mark.plugged || mark.charging else { return }

        // Draw upright at menu-bar scale so both shapes fit inside the cell.
        let symbol = NSBezierPath()
        if mark.charging {
            symbol.move(to: NSPoint(x: -2.6, y: -0.4))
            symbol.line(to: NSPoint(x: 1.2, y: 4.3))
            symbol.line(to: NSPoint(x: 0.4, y: 0.6))
            symbol.line(to: NSPoint(x: 2.6, y: 0.6))
            symbol.line(to: NSPoint(x: -1.2, y: -4.3))
            symbol.line(to: NSPoint(x: -0.4, y: -0.4))
            symbol.close()
        } else {
            symbol.appendRoundedRect(NSRect(x: -2.7, y: -2, width: 5.4, height: 4), xRadius: 1.2, yRadius: 1.2)
            for x: CGFloat in [-2, 0.7] {
                symbol.appendRoundedRect(NSRect(x: x, y: 1, width: 1.3, height: 3), xRadius: 0.5, yRadius: 0.5)
            }
            symbol.appendRoundedRect(NSRect(x: -0.8, y: -4, width: 1.6, height: 3), xRadius: 0.5, yRadius: 0.5)
        }
        symbol.transform(using: AffineTransform(translationByX: box.midX, byY: box.midY))
        symbol.lineJoinStyle = .round
        symbol.lineWidth = 1.5
        NSColor.textBackgroundColor.withAlphaComponent(0.9).setStroke()
        symbol.stroke()
        NSColor.labelColor.setFill()
        symbol.fill()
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
    var mark = BatteryMark(nil, charging: false, plugged: false) {
        didSet { if mark != oldValue { needsDisplay = true } }
    }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let tint = mark.percentage == nil ? NanoStyle.secondary : (mark.isLow ? NanoStyle.low : NanoStyle.charging)
        NanoGauge.ring(center: NSPoint(x: bounds.midX, y: bounds.midY), radius: 19.5, width: 4,
                       progress: CGFloat(mark.percentage ?? 0) / 100,
                       color: tint, track: NanoStyle.track, flipped: true)
        NanoStyle.drawSymbol(mark.symbol, in: bounds.insetBy(dx: 10.5, dy: 10.5), ink: tint)
    }
}

final class BatterySummaryView: NSView {
    private static let size = NSSize(width: NanoDashboard.contentWidth, height: 126)
    private let gauge = BatteryGaugeView(frame: NSRect(x: 11, y: 9, width: 43, height: 43))
    private let percentageLabel = NSTextField(labelWithString: "—")
    private let estimateLabel = NSTextField(labelWithString: "")
    private let inputIcon = NSImageView()
    private let inputTitle = NSTextField(labelWithString: "电源输入")
    private let inputValue = NSTextField(labelWithString: "—")
    private let systemValue = NSTextField(labelWithString: "—")
    private let batteryValue = NSTextField(labelWithString: "—")
    private let dividerX: [CGFloat] = [134, 234]

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { Self.size }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        percentageLabel.font = .monospacedDigitSystemFont(ofSize: 26, weight: .semibold)
        percentageLabel.textColor = NanoStyle.ink
        percentageLabel.frame = NSRect(x: 64, y: 4, width: 155, height: 32)
        estimateLabel.font = .systemFont(ofSize: 12)
        estimateLabel.textColor = NanoStyle.secondary
        estimateLabel.frame = NSRect(x: 64, y: 37, width: 170, height: 19)
        estimateLabel.lineBreakMode = .byTruncatingTail
        addSubview(gauge)
        addSubview(percentageLabel)
        addSubview(estimateLabel)

        func column(_ x: CGFloat, _ width: CGFloat, _ icon: NSImageView, _ symbol: String,
                    _ heading: NSTextField, _ value: NSTextField, _ hint: String?) {
            icon.frame = NSRect(x: x, y: 70, width: 14, height: 15)
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            icon.contentTintColor = NanoStyle.secondary
            icon.imageScaling = .scaleProportionallyUpOrDown
            heading.font = .systemFont(ofSize: 11.5)
            heading.textColor = NanoStyle.secondary
            heading.frame = NSRect(x: x + 17, y: 69, width: width - 17, height: 18)
            value.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
            value.textColor = NanoStyle.ink
            value.frame = NSRect(x: x - 2, y: 89, width: width, height: 22)
            for view in [icon, heading, value] as [NSView] {
                view.toolTip = hint
                addSubview(view)
            }
        }
        column(11, 119, inputIcon, "powerplug", inputTitle, inputValue, nil)
        column(dividerX[0] + 17, 81, NSImageView(), "laptopcomputer", NSTextField(labelWithString: "整机功耗"),
               systemValue, "电脑整机功率，与下方 Σ 相同")
        column(dividerX[1] + 17, 88, NSImageView(), "battery.75", NSTextField(labelWithString: "电池净功率"),
               batteryValue, "电池净功率，正值为充电，负值为放电")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityChildren([])
        update(with: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NanoStyle.separator.setFill()
        for x in dividerX {
            NSRect(x: x, y: 73, width: NanoStyle.hairline(in: self), height: 33).fill()
        }
    }

    private func reading(_ number: String?, in field: NSTextField, rating: Int? = nil) {
        // A rating alone must never look like measured input.
        let detail = rating.map { " / \($0) W" } ?? (number == nil ? "" : " W")
        let digits = number ?? "—"
        guard field.stringValue != digits + detail else { return }
        let value = NSMutableAttributedString(attributedString: NanoStyle.text(digits, size: 16, weight: .semibold))
        value.append(NanoStyle.text(detail, size: 12, color: NanoStyle.secondary))
        field.attributedStringValue = value
    }

    func update(with snapshot: BatterySnapshot?, chargeLimit: Int? = nil) {
        let mark = BatteryMark(snapshot?.percentage, charging: snapshot?.isCharging == true,
                               plugged: snapshot?.isOnACPower == true)
        gauge.mark = mark
        percentageLabel.stringValue = mark.text
        let estimate = snapshot.map {
            BatteryTextFormatter.estimate(for: $0, chargeLimit: chargeLimit)
        } ?? "正在读取电池…"
        estimateLabel.stringValue = snapshot.map {
            BatteryTextFormatter.status(for: $0, chargeLimit: chargeLimit)
        } ?? estimate
        for view in [gauge, percentageLabel, estimateLabel] as [NSView] where view.toolTip != estimate {
            view.toolTip = estimate
        }

        // The adapter and SMC can still report the last sample after unplugging.
        let external = snapshot.flatMap { $0.isOnACPower ? $0 : nil }
        let rating = external?.adapterCapacityWatts.flatMap { $0 > 0 ? $0 : nil }
        let input = BatteryTextFormatter.wattNumber(external?.externalInputWatts)
        let unplugged = snapshot?.isOnACPower == false
        let hint: String
        if unplugged {
            hint = "电源未连接"
        } else if rating == nil {
            hint = "实时输入功率，适配器额定功率未知"
        } else {
            hint = "实时输入功率 / 适配器额定功率"
        }
        if inputValue.toolTip != hint {
            inputValue.toolTip = hint
            inputIcon.toolTip = hint
            inputTitle.toolTip = hint
        }
        reading(input, in: inputValue, rating: rating)
        reading(BatteryTextFormatter.wattNumber(snapshot?.systemLoadWatts), in: systemValue)
        reading(BatteryTextFormatter.wattNumber(snapshot?.batteryWatts, signed: true), in: batteryValue)
        setAccessibilityLabel([
            "电池 \(percentageLabel.stringValue)",
            estimate,
            "实时输入 " + (input.map { "\($0) W" } ?? "—"),
            unplugged ? hint : "适配器额定功率 " + (rating.map { "\($0) W" } ?? "—"),
            "电脑 \(systemValue.stringValue)",
            "电池净功率 \(batteryValue.stringValue)",
        ].joined(separator: "，"))
    }
}
