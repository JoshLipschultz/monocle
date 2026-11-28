import Foundation

/// A monotonic clock in seconds. Event timestamps given to ``HoldDetector`` must be in the
/// same timebase.
public protocol HoldClock: Sendable {
    var now: TimeInterval { get }
}

/// `ProcessInfo.systemUptime`: seconds since boot, not counting sleep.
///
/// Carbon's `GetEventTime(event)` is documented as seconds since boot too and is believed
/// to share this timebase (UNVERIFIED). If in doubt, pass `nil` timestamps and the
/// detector uses this clock at delivery.
public struct SystemUptimeClock: HoldClock {
    public init() {}
    public var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// A pending one-shot timer.
@MainActor public protocol HoldScheduledTask: AnyObject {
    func cancel()
}

/// Runs a closure once, on the main actor, after a delay. The detector never assumes the
/// timer is exact: it re-checks the clock when the timer fires.
@MainActor public protocol HoldScheduler {
    func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> any HoldScheduledTask
}

/// The production scheduler: `DispatchQueue.main.asyncAfter`.
public struct MainQueueHoldScheduler: HoldScheduler {
    public init() {}

    public func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> any HoldScheduledTask {
        let task = MainQueueTask()
        let item = DispatchWorkItem {
            MainActor.assumeIsolated {
                guard !task.isCancelled else { return }
                action()
            }
        }
        task.item = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, seconds), execute: item)
        return task
    }

    private final class MainQueueTask: HoldScheduledTask, @unchecked Sendable {
        // Only touched on the main actor.
        var isCancelled = false
        var item: DispatchWorkItem?
        func cancel() {
            isCancelled = true
            item?.cancel()
            item = nil
        }
    }
}
