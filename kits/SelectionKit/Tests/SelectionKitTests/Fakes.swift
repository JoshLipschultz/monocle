import Foundation
import os
@testable import SelectionKit

/// A clock the test moves by hand.
final class FakeClock: HoldClock, Sendable {
    private let value: OSAllocatedUnfairLock<TimeInterval>
    init(_ start: TimeInterval = 0) { value = OSAllocatedUnfairLock(initialState: start) }
    var now: TimeInterval { value.withLock { $0 } }
    func set(_ t: TimeInterval) { value.withLock { $0 = t } }
}

/// A scheduler driven by `advance(to:)`, which also moves the clock. Options simulate a
/// timer that ignores `cancel()` and one that fires early.
@MainActor final class FakeScheduler: HoldScheduler {
    final class Item: HoldScheduledTask {
        let fireAt: TimeInterval
        let action: @MainActor @Sendable () -> Void
        var cancelled = false
        init(fireAt: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) {
            self.fireAt = fireAt
            self.action = action
        }
        func cancel() { cancelled = true }
    }

    let clock: FakeClock
    var honoursCancel = true
    /// The next scheduled timer fires this many seconds before the requested time.
    var nextFiresEarlyBy: TimeInterval = 0
    private(set) var items: [Item] = []
    private(set) var requestedDelays: [TimeInterval] = []

    init(clock: FakeClock) { self.clock = clock }

    func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> any HoldScheduledTask {
        requestedDelays.append(seconds)
        let item = Item(fireAt: clock.now + seconds - nextFiresEarlyBy, action: action)
        nextFiresEarlyBy = 0
        items.append(item)
        return item
    }

    var pendingCount: Int { items.filter { !$0.cancelled }.count }

    /// Fires the single earliest timer that is due at the CURRENT clock reading, without
    /// moving the clock back: models a stalled main thread that runs one queued item at a
    /// time (the timer sees the late clock). Returns false when nothing is due.
    @discardableResult
    func fireNextDue() -> Bool {
        let now = clock.now
        let due = items.enumerated()
            .filter { $0.element.fireAt <= now && (!$0.element.cancelled || !honoursCancel) }
            .min { $0.element.fireAt < $1.element.fireAt }
        guard let (index, item) = due else { return false }
        items.remove(at: index)
        item.action()
        return true
    }

    /// Moves time forward, firing due timers in order (each at its own time).
    func advance(to t: TimeInterval) {
        while true {
            let due = items.enumerated()
                .filter { $0.element.fireAt <= t && (!$0.element.cancelled || !honoursCancel) }
                .min { $0.element.fireAt < $1.element.fireAt }
            guard let (index, item) = due else { break }
            items.remove(at: index)
            clock.set(max(clock.now, item.fireAt))
            item.action()
        }
        clock.set(max(clock.now, t))
    }
}

/// Returns a fixed (or scripted) result and records every request.
actor FakeSource: SelectionSource {
    private var results: [SelectionReadResult]
    private(set) var requests: [SelectionRequest] = []

    init(_ results: SelectionReadResult...) { self.results = results }

    func readSelection(_ request: SelectionRequest) async -> SelectionReadResult {
        requests.append(request)
        if results.count > 1 { return results.removeFirst() }
        return results.first ?? .nothingSelected
    }

    var callCount: Int { requests.count }
}

/// Never returns until `release()` is called and ignores cancellation, like a blocked
/// Apple Event send.
final class HangingSource: SelectionSource, Sendable {
    private let state = OSAllocatedUnfairLock<(waiters: [CheckedContinuation<Void, Never>], released: Bool, calls: Int)>(
        initialState: ([], false, 0))
    let result: SelectionReadResult

    init(result: SelectionReadResult = .text("late")) { self.result = result }

    func readSelection(_ request: SelectionRequest) async -> SelectionReadResult {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let resumeNow = state.withLock { s -> Bool in
                s.calls += 1
                if s.released { return true }
                s.waiters.append(c)
                return false
            }
            if resumeNow { c.resume() }
        }
        return result
    }

    var calls: Int { state.withLock { $0.calls } }

    func release() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.released = true
            defer { s.waiters = [] }
            return s.waiters
        }
        waiters.forEach { $0.resume() }
    }
}

let finderApp = SourceApp(bundleID: "com.apple.finder", name: "Finder", pid: 400)
let textEditApp = SourceApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 500)

/// A fresh token, as the detector would mint it.
func freshToken(clock: FakeClock) -> HoldToken {
    HoldToken(id: HoldToken.nextID(), pressedAt: clock.now - 0.3, recognisedAt: clock.now)
}

/// Hangs like `HangingSource` and keeps the request it was given.
final class RecordingHangingSource: SelectionSource, Sendable {
    private let inner = HangingSource()
    private let stored = OSAllocatedUnfairLock<SelectionRequest?>(initialState: nil)
    var request: SelectionRequest? { stored.withLock { $0 } }
    func readSelection(_ request: SelectionRequest) async -> SelectionReadResult {
        stored.withLock { $0 = request }
        return await inner.readSelection(request)
    }
    func release() { inner.release() }
}

/// Records whether the request looked abandoned while the read was in progress.
final class AbandonProbeSource: SelectionSource, Sendable {
    private let seen = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    var sawAbandonedDuringRead: Bool? { seen.withLock { $0 } }
    func readSelection(_ request: SelectionRequest) async -> SelectionReadResult {
        seen.withLock { $0 = request.isAbandoned }
        return .nothingSelected
    }
}
