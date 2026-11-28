import Foundation
import os

/// Sleeps for the given number of seconds; throws on cancellation. Injected so tests can
/// control time.
public typealias SelectionSleeper = @Sendable (TimeInterval) async throws -> Void

public let taskSleeper: SelectionSleeper = { seconds in
    try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
}

enum DeadlineResult<T: Sendable>: Sendable {
    case value(T)
    case timedOut
    case cancelled
}

/// Runs `operation` against a deadline and returns on whichever comes first, WITHOUT
/// waiting for the loser. A task group would wait for every child, and the real readers
/// block in Apple Event / Accessibility calls that ignore cancellation, so this resumes a
/// continuation exactly once and abandons (cancels, then forgets) the other side. A late
/// value is dropped on the floor.
func runWithDeadline<T: Sendable>(
    _ seconds: TimeInterval,
    sleeper: @escaping SelectionSleeper,
    _ operation: @escaping @Sendable () async -> T
) async -> DeadlineResult<T> {
    let gate = OneShot<DeadlineResult<T>>()
    let result = await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<DeadlineResult<T>, Never>) in
            gate.install(continuation)
            let work = Task.detached {
                let value = await operation()
                gate.finish(.value(value))
            }
            let timer = Task.detached {
                do {
                    try await sleeper(seconds)
                    gate.finish(.timedOut)
                } catch {
                    // Cancelled because the work won; nothing to do.
                }
            }
            gate.attach([work, timer])
        }
    } onCancel: {
        gate.finish(.cancelled)
    }
    gate.cancelTasks()
    return result
}

final class OneShot<T: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<T, Never>?
        var pending: T?
        var done = false
        var tasks: [Task<Void, Never>] = []
        var tasksCancelled = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func install(_ continuation: CheckedContinuation<T, Never>) {
        let ready: T? = state.withLock { s in
            if s.done, let value = s.pending {
                s.pending = nil
                return value
            }
            s.continuation = continuation
            return nil
        }
        if let ready { continuation.resume(returning: ready) }
    }

    /// First caller wins; later calls are ignored.
    func finish(_ value: T) {
        let continuation: CheckedContinuation<T, Never>? = state.withLock { s in
            guard !s.done else { return nil }
            s.done = true
            if let c = s.continuation {
                s.continuation = nil
                return c
            }
            s.pending = value
            return nil
        }
        continuation?.resume(returning: value)
    }

    func attach(_ tasks: [Task<Void, Never>]) {
        let cancelNow = state.withLock { s -> Bool in
            if s.tasksCancelled { return true }
            s.tasks = tasks
            return false
        }
        if cancelNow { tasks.forEach { $0.cancel() } }
    }

    func cancelTasks() {
        let tasks = state.withLock { s -> [Task<Void, Never>] in
            s.tasksCancelled = true
            defer { s.tasks = [] }
            return s.tasks
        }
        tasks.forEach { $0.cancel() }
    }
}
