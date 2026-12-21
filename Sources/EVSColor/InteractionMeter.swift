import AppKit
import os

/// Measures a drag while it happens, so the interface's speed is a number rather than
/// an impression: how long the main thread is busy each time it wakes, how long each
/// frame takes to prepare, and how long a change waits before it is drawn.
///
/// The summary goes to the system log at debug level when the drag ends, where it
/// costs nothing unless someone is reading it:
///
///     log stream --level debug --predicate 'subsystem == "com.evs.color"'
@MainActor
final class InteractionMeter {
    static let shared = InteractionMeter()

    private let log = Logger(subsystem: "com.evs.color", category: "speed")
    private var observer: CFRunLoopObserver?
    private var wokeAt: CFTimeInterval = 0
    private var turns: [Double] = []
    private var frames: [Double] = []
    private var waits: [Double] = []
    private var changes = 0
    private var began: CFTimeInterval = 0
    private var worstTurn = 0.0
    private var worstTurnAt = 0.0

    private var sawFirstPicture = false

    var isRunning: Bool { observer != nil }

    /// A picture reached the screen. The first time, notes how long that took from launch.
    func notePicture() {
        guard !sawFirstPicture else { return }
        sawFirstPicture = true
        guard let launched = NSRunningApplication.current.launchDate else { return }
        let milliseconds = Date().timeIntervalSince(launched) * 1000
        log.debug("first picture \(milliseconds, format: .fixed(precision: 0)) ms after launch")
    }

    func begin() {
        guard observer == nil else { return }
        turns = []
        frames = []
        waits = []
        changes = 0
        wokeAt = 0
        worstTurn = 0
        worstTurnAt = 0
        began = CACurrentMediaTime()
        // After everything else that runs before the loop sleeps, Core Animation's
        // commit included, so a turn covers all the work one wake-up caused.
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { [weak self] _, activity in
            MainActor.assumeIsolated {
                self?.loopTurned(activity)
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    private func loopTurned(_ activity: CFRunLoopActivity) {
        let now = CACurrentMediaTime()
        if activity == .afterWaiting {
            wokeAt = now
        } else if wokeAt > 0 {
            let turn = now - wokeAt
            turns.append(turn)
            if turn > worstTurn {
                worstTurn = turn
                worstTurnAt = wokeAt - began
            }
            wokeAt = 0
        }
    }

    /// A setting changed.
    func noteChange() {
        if isRunning {
            changes += 1
        }
    }

    /// A frame was handed to the GPU: how long preparing it took, and how long the
    /// change it shows had been waiting.
    func noteFrame(preparing: Double, waited: Double?) {
        guard isRunning else { return }
        frames.append(preparing)
        if let waited {
            waits.append(waited)
        }
    }

    func end() {
        guard let observer else { return }
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = nil
        guard changes > 0 else { return }
        let milliseconds = (CACurrentMediaTime() - began) * 1000
        let changeCount = changes
        let turnCount = turns.count
        let frameCount = frames.count
        let turnMean = Self.mean(turns)
        let turnWorst = Self.worst(turns)
        let frameMean = Self.mean(frames)
        let frameWorst = Self.worst(frames)
        let waitMean = Self.mean(waits)
        let waitWorst = Self.worst(waits)
        let worstAt = worstTurnAt * 1000
        log.debug("""
            drag: \(changeCount) changes in \(milliseconds, format: .fixed(precision: 0)) ms; \
            main thread per wake-up: mean \(turnMean, format: .fixed(precision: 2)) ms, \
            worst \(turnWorst, format: .fixed(precision: 2)) ms (\(worstAt, format: .fixed(precision: 0)) ms in) \
            over \(turnCount) wake-ups; \
            frames: \(frameCount), preparing mean \(frameMean, format: .fixed(precision: 2)) ms, \
            worst \(frameWorst, format: .fixed(precision: 2)) ms; \
            change to frame: mean \(waitMean, format: .fixed(precision: 2)) ms, \
            worst \(waitWorst, format: .fixed(precision: 2)) ms
            """)
    }

    private static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) * 1000
    }

    private static func worst(_ values: [Double]) -> Double {
        (values.max() ?? 0) * 1000
    }
}
