import QuartzCore
import UIKit

final class FramePacer {
    private struct RateWindow {
        private var start: CFTimeInterval = 0
        private var intervals = 0
        private(set) var value: Double = 0

        mutating func record(_ timestamp: CFTimeInterval) {
            guard timestamp.isFinite else { return }
            guard start > 0 else {
                start = timestamp
                return
            }
            intervals += 1
            let elapsed = timestamp - start
            guard elapsed >= 0.5 else { return }
            value = Double(intervals) / elapsed
            start = timestamp
            intervals = 0
        }

        mutating func reset() {
            start = 0
            intervals = 0
            value = 0
        }
    }

    static let shared = FramePacer()

    private let lock = NSLock()
    private var link: CADisplayLink?
    private var onFrame: (() -> Void)?
    private var displayLinkRate = RateWindow()
    private var guestFrameRate = RateWindow()
    private var presentedFrameRate = RateWindow()
    private(set) var targetFrameRate = 60

    private init() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(applicationDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(applicationWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return link != nil
    }

    var currentFPS: Double {
        lock.lock()
        defer { lock.unlock() }
        return displayLinkRate.value
    }

    var guestFrameFPS: Double {
        lock.lock()
        defer { lock.unlock() }
        return guestFrameRate.value
    }

    var presentedFPS: Double {
        lock.lock()
        defer { lock.unlock() }
        return presentedFrameRate.value
    }

    var minimumPresentationDuration: CFTimeInterval {
        guard targetFrameRate > 0 else { return 0 }
        let maximum = max(1, DisplayCapabilities.maximumFramesPerSecond)
        let target = min(max(1, targetFrameRate), maximum)
        return 1.0 / Double(target)
    }

    func start(targetFrameRate: Int, onFrame: @escaping () -> Void) {
        precondition(Thread.isMainThread)
        stop()
        self.targetFrameRate = Self.normalizedTarget(targetFrameRate)
        self.onFrame = onFrame

        let display = CADisplayLink(target: self, selector: #selector(tick(_:)))
        configure(display)
        lock.lock()
        link = display
        lock.unlock()
        display.add(to: .main, forMode: .common)
    }

    func updateConfiguration(targetFrameRate: Int) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.updateConfiguration(targetFrameRate: targetFrameRate)
            }
            return
        }
        self.targetFrameRate = Self.normalizedTarget(targetFrameRate)
        lock.lock()
        let display = link
        lock.unlock()
        if let display { configure(display) }
    }

    func stop() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.stop() }
            return
        }
        lock.lock()
        let previous = link
        link = nil
        onFrame = nil
        displayLinkRate.reset()
        guestFrameRate.reset()
        presentedFrameRate.reset()
        lock.unlock()
        previous?.invalidate()
    }

    func recordGuestFrame() {
        lock.lock()
        guard link != nil else {
            lock.unlock()
            return
        }
        guestFrameRate.record(CACurrentMediaTime())
        lock.unlock()
    }

    func recordPresentedFrame() {
        lock.lock()
        guard link != nil else {
            lock.unlock()
            return
        }
        presentedFrameRate.record(CACurrentMediaTime())
        lock.unlock()
    }

    private static func normalizedTarget(_ value: Int) -> Int {
        value == 0 ? 0 : min(max(value, 24), 120)
    }

    private func configure(_ display: CADisplayLink) {
        let maximum = max(1, DisplayCapabilities.maximumFramesPerSecond)
        let target = targetFrameRate == 0 ? maximum : min(targetFrameRate, maximum)
        if #available(iOS 15.0, *) {
            let minimum = targetFrameRate == 0 ? min(30, maximum) : target
            display.preferredFrameRateRange = CAFrameRateRange(
                minimum: Float(minimum),
                maximum: Float(target),
                preferred: Float(target)
            )
        } else {
            display.preferredFramesPerSecond = targetFrameRate == 0 ? 0 : target
        }
    }

    @objc private func tick(_ display: CADisplayLink) {
        lock.lock()
        displayLinkRate.record(display.timestamp)
        let callback = onFrame
        lock.unlock()
        callback?()
    }

    @objc private func applicationDidEnterBackground() {
        link?.isPaused = true
        lock.lock()
        displayLinkRate.reset()
        presentedFrameRate.reset()
        lock.unlock()
    }

    @objc private func applicationWillEnterForeground() {
        lock.lock()
        displayLinkRate.reset()
        presentedFrameRate.reset()
        lock.unlock()
        link?.isPaused = false
    }
}
