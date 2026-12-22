import AppKit

/// Computes screen coordinates for the menu bar dashboard panel, keeping it
/// anchored below its status item and clamped within the display's visible frame.
struct DashboardPanelPlacement {
    static func frame(
        for size: NSSize,
        anchor: NSRect,
        visibleFrame: NSRect,
        margin: CGFloat = 8,
        gap: CGFloat = 6
    ) -> NSRect {
        let minX = visibleFrame.minX + margin
        let maxX = visibleFrame.maxX - size.width - margin
        let x: CGFloat
        if maxX < minX {
            x = visibleFrame.minX
        } else {
            x = min(max(round(anchor.midX - size.width / 2), minX), maxX)
        }

        let top = min(anchor.minY, visibleFrame.maxY) - gap
        let minY = visibleFrame.minY + margin
        let rawY = round(top - size.height)
        let y: CGFloat
        if size.height + 2 * margin > visibleFrame.height {
            y = visibleFrame.minY
        } else {
            y = max(rawY, minY)
        }
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    static func resizedFrame(
        from current: NSRect,
        to size: NSSize,
        visibleFrame: NSRect?,
        margin: CGFloat = 8
    ) -> NSRect {
        var x = current.minX
        var y = round(current.maxY - size.height)
        if let visibleFrame {
            let minX = visibleFrame.minX + margin
            let maxX = visibleFrame.maxX - size.width - margin
            if maxX < minX {
                x = visibleFrame.minX
            } else {
                x = min(max(x, minX), maxX)
            }
            if size.height + 2 * margin > visibleFrame.height {
                y = visibleFrame.minY
            } else {
                y = max(y, visibleFrame.minY + margin)
            }
        }
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }
}

private final class DashboardRimView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: DashboardPanel.cornerRadius,
            yRadius: DashboardPanel.cornerRadius
        )
        NanoStyle.rim.withAlphaComponent(dark ? 0.24 : 0.65).setStroke()
        path.lineWidth = NanoStyle.hairline(in: self)
        path.stroke()
    }
}

/// Borderless activating panel replacing `NSPopover` so controls and backdrop
/// always render in their active state while the dashboard is open.
final class DashboardPanel: NSPanel {
    static let cornerRadius: CGFloat = 16
    let backdrop = NSVisualEffectView()
    private let dashboard: NSView
    private let rim = DashboardRimView()
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(dashboard: NSView) {
        self.dashboard = dashboard
        let size = dashboard.frame.size
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        // Set `isFloatingPanel` before `level`, since changing it resets `level`.
        isFloatingPanel = false
        becomesKeyOnlyIfNeeded = false
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        backdrop.frame = NSRect(origin: .zero, size: size)
        backdrop.material = .popover
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = Self.cornerRadius
        backdrop.layer?.masksToBounds = true

        dashboard.frame = backdrop.bounds
        dashboard.autoresizingMask = []
        rim.frame = backdrop.bounds
        rim.autoresizingMask = []
        backdrop.addSubview(dashboard)
        backdrop.addSubview(rim)
        contentView = backdrop
    }

    func updateSize(_ size: NSSize, visibleFrame: NSRect?) {
        if isVisible {
            let next = DashboardPanelPlacement.resizedFrame(
                from: frame,
                to: size,
                visibleFrame: visibleFrame
            )
            setFrame(next, display: true)
        } else {
            setContentSize(size)
        }
        let bounds = NSRect(origin: .zero, size: size)
        backdrop.frame = bounds
        dashboard.frame = bounds
        rim.frame = bounds
        invalidateShadow()
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
            return
        }
        super.keyDown(with: event)
    }
}
