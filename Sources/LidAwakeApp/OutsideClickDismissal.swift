import AppKit

/// Keeps a popover open across clicks anywhere inside its frame or its status
/// item strip, including the top edge of the menu bar above `button.bounds`.
struct PopoverHitRegion {
    let popoverFrame: NSRect
    let statusItemFrame: NSRect?
    let screenTopY: CGFloat?

    func contains(_ point: NSPoint) -> Bool {
        if Self.containsInclusive(popoverFrame, point) { return true }
        guard var bar = statusItemFrame else { return false }
        if let screenTopY, screenTopY > bar.maxY {
            bar.size.height = screenTopY - bar.minY
        }
        return Self.containsInclusive(bar, point)
    }

    private static func containsInclusive(_ rect: NSRect, _ point: NSPoint) -> Bool {
        guard !rect.isEmpty else { return false }
        return point.x >= rect.minX && point.x <= rect.maxX
            && point.y >= rect.minY && point.y <= rect.maxY
    }
}

/// A press on the top screen edge first returns focus to the app behind, which
/// closes the dashboard, and reaches the status item a few milliseconds later.
/// Recognize that second delivery so one click does not reopen the dashboard.
struct SameClickFilter {
    private let count: () -> UInt32
    private let now: () -> TimeInterval
    private var closed: (count: UInt32, time: TimeInterval)?

    init(count: @escaping () -> UInt32 = {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
    }, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.count = count
        self.now = now
    }

    mutating func didClose() {
        closed = (count(), now())
    }

    /// The time limit keeps keyboard and accessibility presses working after
    /// focus was lost without a click.
    mutating func alreadyClosed() -> Bool {
        defer { closed = nil }
        guard let closed else { return false }
        return closed.count == count() && now() - closed.time < 0.5
    }
}

/// A nonactivating panel can be displayed above a window that already has
/// focus. Clicking that window again won't generate a focus change. Check
/// only the three mouse-down counts while the panel is visible. No event
/// tap, keyboard access, or interception of another application's clicks.
final class OutsideClickDismissal {
    private let count: () -> UInt32
    private let pointer: () -> NSPoint
    private var last: UInt32 = 0
    private var timer: Timer?
    private var localClicks: Any?
    private var contains: ((NSPoint) -> Bool)?
    private var dismiss: (() -> Void)?
    var isWatching: Bool { timer != nil }

    init(count: @escaping () -> UInt32 = {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
            &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
            &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
    }, pointer: @escaping () -> NSPoint = { NSEvent.mouseLocation }) {
        self.count = count
        self.pointer = pointer
    }

    deinit { stop() }

    func start(contains: @escaping (NSPoint) -> Bool, dismiss: @escaping () -> Void) {
        guard !isWatching else { return }
        self.contains = contains
        self.dismiss = dismiss
        last = count()
        // Use AppKit's exact down location for local clicks. A slider drag
        // may finish far outside the window before normal tracking resumes.
        localClicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            if let self, let window = event.window {
                self.last = self.count()
                self.check(window.convertPoint(toScreen: event.locationInWindow))
            }
            return event
        }
        // Default mode pauses during a native control's tracking loop.
        let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.checkForClick()
        }
        timer.tolerance = 0.01
        self.timer = timer
    }

    func checkForClick() {
        guard isWatching else { return }
        let current = count()
        guard current != last else { return }
        last = current
        check(pointer())
    }

    private func check(_ point: NSPoint) {
        guard let contains, let dismiss, !contains(point) else { return }
        stop()
        dismiss()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let localClicks { NSEvent.removeMonitor(localClicks) }
        localClicks = nil
        contains = nil
        dismiss = nil
    }
}
