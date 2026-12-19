import Foundation

/// A registered hot key provides down/up edges. Drive repeat locally so a
/// keyboard that also sends repeated downs can't make the DAC step twice.
final class VolumeKeyHold {
    static let delay: TimeInterval = 0.35
    static let interval: TimeInterval = 0.10

    private let schedule: (Timer) -> Void
    private var pressed: Set<VolumeKey> = []
    private var activeKey: VolumeKey?
    private var timer: Timer?

    init(schedule: @escaping (Timer) -> Void = { RunLoop.main.add($0, forMode: .common) }) {
        self.schedule = schedule
    }

    /// Perform one step immediately. A false result ends the gesture at a
    /// limit or an unusable route, even if more down events arrive.
    func press(_ key: VolumeKey, step: @escaping () -> Bool) {
        guard pressed.insert(key).inserted else { return }
        cancelRepeat()
        activeKey = key
        let canContinue = step()
        // A step may synchronously disconnect the device and reset this hold.
        guard activeKey == key else { return }
        guard key != .mute, canContinue else {
            cancelRepeat()
            return
        }
        let timer = Timer(fire: Date(timeIntervalSinceNow: Self.delay), interval: Self.interval,
                          repeats: true) { [weak self] timer in
            guard let self, self.timer === timer else {
                timer.invalidate()
                return
            }
            if !step(), self.timer === timer { self.cancelRepeat() }
        }
        self.timer = timer
        schedule(timer)
    }

    func release(_ key: VolumeKey) {
        pressed.remove(key)
        if activeKey == key { cancelRepeat() }
    }

    func cancelRepeat() {
        timer?.invalidate()
        timer = nil
        activeKey = nil
    }

    func reset() {
        cancelRepeat()
        pressed.removeAll()
    }

    deinit { timer?.invalidate() }
}
