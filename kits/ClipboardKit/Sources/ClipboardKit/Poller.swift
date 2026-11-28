import Foundation

/// A pending scheduled action.
public protocol ClipboardScheduledTask: Sendable {
    /// Prevents the action from running if it has not run yet.
    func cancel()
}

/// Runs an action once after a delay. Injected so tests drive time by hand.
public protocol ClipboardScheduler: Sendable {
    func schedule(after delay: TimeInterval, _ action: @escaping @Sendable () -> Void) -> any ClipboardScheduledTask
}

/// The real scheduler: `DispatchQueue.asyncAfter` on a queue (main by default,
/// which is where `NSPasteboard` is conventionally read).
public struct DispatchClipboardScheduler: ClipboardScheduler {
    private let queue: DispatchQueue
    public init(queue: DispatchQueue = .main) { self.queue = queue }

    public func schedule(after delay: TimeInterval, _ action: @escaping @Sendable () -> Void) -> any ClipboardScheduledTask {
        let task = Task(action)
        queue.asyncAfter(deadline: .now() + max(0, delay)) { task.fire() }
        return task
    }

    private final class Task: ClipboardScheduledTask, @unchecked Sendable {
        private let lock = NSLock()
        private var action: (@Sendable () -> Void)?
        init(_ action: @escaping @Sendable () -> Void) { self.action = action }
        func fire() {
            lock.lock()
            let a = action
            action = nil
            lock.unlock()
            a?()
        }
        func cancel() {
            lock.lock()
            action = nil
            lock.unlock()
        }
    }
}

/// Polling cadence.
public struct ClipboardPollerConfiguration: Sendable, Equatable {
    /// Interval while the clipboard is in use.
    public var baseInterval: TimeInterval
    /// Longest interval reached when idle.
    public var maxInterval: TimeInterval
    /// Factor applied to the interval on each idle tick once backing off (> 1).
    public var backoffMultiplier: Double
    /// Unchanged ticks at the base interval before back-off begins.
    public var idleTicksBeforeBackoff: Int

    public init(baseInterval: TimeInterval = 0.5, maxInterval: TimeInterval = 3.0,
                backoffMultiplier: Double = 1.5, idleTicksBeforeBackoff: Int = 20) {
        self.baseInterval = max(0.01, baseInterval)
        self.maxInterval = max(self.baseInterval, maxInterval)
        self.backoffMultiplier = max(1.0, backoffMultiplier)
        self.idleTicksBeforeBackoff = max(0, idleTicksBeforeBackoff)
    }
}

/// Watches a pasteboard's `changeCount` and feeds changes to a `ClipboardHistory`.
///
/// - Nothing happens until `start()`. Starting (and resuming) takes the
///   current `changeCount` as the baseline, so whatever was copied before
///   the history was enabled, or while it was paused, is never recorded.
/// - Each tick costs one `changeCount` read plus an O(n) retention check;
///   pasteboard data is read only when the count changed.
/// - While nothing changes, the interval grows from `baseInterval` to
///   `maxInterval`; any change (or `pollNow()`) snaps it back.
/// - While paused or stopped no timer is scheduled at all.
public final class ClipboardPoller: @unchecked Sendable {
    private let pasteboard: any ClipboardPasteboard
    private let history: ClipboardHistory
    private let scheduler: any ClipboardScheduler
    private let configuration: ClipboardPollerConfiguration
    private let sourceApp: @Sendable () -> SourceApp?
    private let onOutcome: (@Sendable (CaptureOutcome) -> Void)?

    private let lock = NSLock()       // guards the state below
    private let pollLock = NSLock()   // serialises polls (timer vs pollNow)
    private var running = false
    private var paused = false
    private var epoch: UInt64 = 0
    private var pending: (any ClipboardScheduledTask)?
    private var lastChangeCount = 0
    private var idleTicks = 0
    private var interval: TimeInterval

    /// - Parameters:
    ///   - sourceApp: asked once per detected change for the app to attribute
    ///     it to (typically the frontmost app). Called on the scheduler's thread.
    ///   - onOutcome: called after every detected change with what happened,
    ///     including skips. Called on the scheduler's thread, outside all locks.
    public init(pasteboard: any ClipboardPasteboard,
                history: ClipboardHistory,
                scheduler: any ClipboardScheduler,
                configuration: ClipboardPollerConfiguration = ClipboardPollerConfiguration(),
                sourceApp: @escaping @Sendable () -> SourceApp? = { nil },
                onOutcome: (@Sendable (CaptureOutcome) -> Void)? = nil) {
        self.pasteboard = pasteboard
        self.history = history
        self.scheduler = scheduler
        self.configuration = configuration
        self.sourceApp = sourceApp
        self.onOutcome = onOutcome
        self.interval = configuration.baseInterval
    }

    deinit { pending?.cancel() }

    /// True between `start()` and `stop()`, paused or not.
    public var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
    /// True after `pause()` until `resume()`.
    public var isPaused: Bool { lock.lock(); defer { lock.unlock() }; return paused }
    /// True when changes are actually being recorded.
    public var isCapturing: Bool { lock.lock(); defer { lock.unlock() }; return running && !paused }
    /// The delay that was used for the currently scheduled tick.
    public var currentInterval: TimeInterval { lock.lock(); defer { lock.unlock() }; return interval }

    /// Begins polling. No effect when already running.
    public func start() {
        let count = pasteboard.changeCount
        lock.lock(); defer { lock.unlock() }
        guard !running else { return }
        running = true
        lastChangeCount = count
        if !paused { rescheduleLocked(resetInterval: true) }
    }

    /// Stops polling and cancels the timer. `pause` state is kept.
    public func stop() {
        lock.lock(); defer { lock.unlock() }
        running = false
        cancelLocked()
    }

    /// Stops recording until `resume()`. Can be called before `start()`.
    public func pause() {
        lock.lock(); defer { lock.unlock() }
        paused = true
        cancelLocked()
    }

    /// Resumes recording. Anything copied while paused is ignored.
    public func resume() {
        let count = pasteboard.changeCount
        lock.lock(); defer { lock.unlock() }
        guard paused else { return }
        paused = false
        lastChangeCount = count
        if running { rescheduleLocked(resetInterval: true) }
    }

    /// Checks the pasteboard immediately (for example when the launcher
    /// opens) and returns the outcome if a change was found. Resets the
    /// interval to `baseInterval`. Returns nil when stopped, paused or unchanged.
    @discardableResult
    public func pollNow() -> CaptureOutcome? {
        lock.lock()
        guard running, !paused else { lock.unlock(); return nil }
        lock.unlock()
        let outcome = poll()
        lock.lock()
        if running, !paused { rescheduleLocked(resetInterval: true) }
        lock.unlock()
        return outcome
    }

    /// Tells the poller that the host itself just wrote the pasteboard (for
    /// example to restore a history item), so that write is not recorded as
    /// a new copy. Call it right after writing. Without it the restored item
    /// is simply re-captured: it moves to the top, its copy count goes up and
    /// its source app becomes whatever the host reports.
    public func ignoreCurrentContents() {
        pollLock.lock(); defer { pollLock.unlock() }
        let count = pasteboard.changeCount
        lock.lock(); defer { lock.unlock() }
        lastChangeCount = count
    }

    private func fire(_ firedEpoch: UInt64) {
        lock.lock()
        guard running, !paused, firedEpoch == epoch else { lock.unlock(); return }
        pending = nil
        lock.unlock()
        let outcome = poll()
        lock.lock()
        if running, !paused, firedEpoch == epoch {
            if outcome != nil {
                idleTicks = 0
                interval = configuration.baseInterval
            } else {
                idleTicks += 1
                if idleTicks > configuration.idleTicksBeforeBackoff {
                    interval = min(configuration.maxInterval, interval * configuration.backoffMultiplier)
                }
            }
            rescheduleLocked(resetInterval: false)
        }
        lock.unlock()
    }

    /// One check. Returns nil when the change count is unchanged.
    private func poll() -> CaptureOutcome? {
        pollLock.lock(); defer { pollLock.unlock() }
        let count = pasteboard.changeCount
        lock.lock()
        let changed = running && !paused && count != lastChangeCount
        if changed { lastChangeCount = count }
        lock.unlock()
        history.prune()
        guard changed else { return nil }
        let outcome = history.capture(from: pasteboard, sourceApp: sourceApp())
        onOutcome?(outcome)
        return outcome
    }

    private func cancelLocked() {
        epoch &+= 1
        pending?.cancel()
        pending = nil
    }

    private func rescheduleLocked(resetInterval: Bool) {
        cancelLocked()
        if resetInterval {
            idleTicks = 0
            interval = configuration.baseInterval
        }
        let e = epoch
        pending = scheduler.schedule(after: interval) { [weak self] in self?.fire(e) }
    }
}
