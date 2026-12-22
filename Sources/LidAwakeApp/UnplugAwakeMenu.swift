import AppKit
import LidAwakeCore

enum UnplugAwakeMenu {
    @MainActor
    static func build(
        configuredMinutes: Int,
        isCountdownActive: Bool,
        remainingMinutes: Int? = nil,
        target: AnyObject?,
        selectAction: Selector,
        cancelAction: Selector
    ) -> NSMenu {
        let clamped = LidAwakePolicy.clampedUnplugAwakeMinutes(configuredMinutes)
        let menu = NSMenu()
        let headerTitle: String
        if isCountdownActive, let remaining = remainingMinutes {
            let remainingText = remaining < 1 ? "不足 1 分钟" : UnplugAwakeDuration.title(forMinutes: remaining)
            headerTitle = "电池下继续运行 · 剩余 \(remainingText)"
        } else if clamped == 0 {
            headerTitle = "电池下继续运行 · 关闭"
        } else {
            headerTitle = "电池下继续运行 \(UnplugAwakeDuration.title(forMinutes: clamped))"
        }
        let header = menu.addItem(
            withTitle: headerTitle,
            action: nil,
            keyEquivalent: ""
        )
        header.toolTip = "合盖运行开启时，拔掉电源后继续运行所选时长；重新插上电源后重置计时。"

        if isCountdownActive {
            let cancel = menu.addItem(
                withTitle: "立即停止本次维持",
                action: cancelAction,
                keyEquivalent: ""
            )
            cancel.target = target
            menu.addItem(.separator())
        }

        let offItem = menu.addItem(
            withTitle: UnplugAwakeDuration.off.title,
            action: selectAction,
            keyEquivalent: ""
        )
        offItem.target = target
        offItem.tag = UnplugAwakeDuration.off.minutes
        offItem.state = clamped == 0 ? .on : .off
        offItem.toolTip = "拔掉电源后立即恢复正常睡眠"

        menu.addItem(.separator())

        for duration in UnplugAwakeDuration.allCases where duration != .off {
            let item = menu.addItem(
                withTitle: duration.title,
                action: selectAction,
                keyEquivalent: ""
            )
            item.target = target
            item.tag = duration.minutes
            item.state = clamped == duration.minutes ? .on : .off
        }

        if clamped > 0 && UnplugAwakeDuration(rawValue: clamped) == nil {
            let custom = menu.addItem(
                withTitle: UnplugAwakeDuration.title(forMinutes: clamped),
                action: selectAction,
                keyEquivalent: ""
            )
            custom.target = target
            custom.tag = clamped
            custom.state = .on
        }

        return menu
    }
}
