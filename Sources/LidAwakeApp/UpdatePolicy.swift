import Foundation

struct PendingUpdate: Equatable {
    let version: String
    let requiresUserAttention: Bool

    var menuItemTitle: String { "有新版本 \(version)…" }
    var bannerTitle: String { "有新版本 \(version) · 点击更新" }
    var tooltipDetail: String {
        requiresUserAttention
            ? "有新版本 \(version)（需确认并更新后台服务）"
            : "有新版本 \(version)"
    }
}

struct UpdateIdleState: Equatable {
    let popoverOpen: Bool
    let curveWindowOpen: Bool
    let modalOpen: Bool

    var isIdle: Bool {
        !popoverOpen && !curveWindowOpen && !modalOpen
    }
}

final class SilentInstallGate {
    private var pendingInstall: (() -> Void)?
    private(set) var pendingVersion: String?

    var hasPendingInstall: Bool {
        pendingInstall != nil
    }

    @discardableResult
    func enqueue(version: String, install: @escaping () -> Void, idleState: UpdateIdleState) -> Bool {
        pendingVersion = version
        pendingInstall = install
        return flushIfIdle(idleState)
    }

    @discardableResult
    func flushIfIdle(_ idleState: UpdateIdleState) -> Bool {
        guard idleState.isIdle, let install = pendingInstall else { return false }
        pendingInstall = nil
        pendingVersion = nil
        install()
        return true
    }

    func clear() {
        pendingInstall = nil
        pendingVersion = nil
    }
}
