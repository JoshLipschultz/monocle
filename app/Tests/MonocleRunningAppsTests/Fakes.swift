import Foundation
import RunningAppsKit

/// A running-app list that only exists in the test. Never reads the real system.
final class FakeSource: RunningAppsSource, @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [RunningApp]
    private var handlers: [Int: @Sendable (RunningAppEvent) -> Void] = [:]
    private var nextID = 0
    private var _readCount = 0

    init(_ apps: [RunningApp] = []) { self.apps = apps }

    var readCount: Int { lock.withLock { _readCount } }
    var observerCount: Int { lock.withLock { handlers.count } }

    func set(_ apps: [RunningApp]) { lock.withLock { self.apps = apps } }

    func runningApps() -> [RunningApp] { lock.withLock { _readCount += 1; return apps } }

    func observe(_ handler: @escaping @Sendable (RunningAppEvent) -> Void) -> any RunningAppsObservation {
        let id: Int = lock.withLock { nextID += 1; handlers[nextID] = handler; return nextID }
        return Token { [weak self] in self?.lock.withLock { self?.handlers[id] = nil } }
    }

    func emit(_ event: RunningAppEvent) {
        let current = lock.withLock { Array(handlers.values) }
        for h in current { h(event) }
    }

    struct Token: RunningAppsObservation {
        let onCancel: @Sendable () -> Void
        func cancel() { onCancel() }
    }
}

/// Writes down what it was asked to do. Nothing is activated, hidden or quit.
final class FakeControl: AppControl, @unchecked Sendable {
    enum Op: String { case activate, hide, unhide, terminate, forceTerminate }
    struct Call: Equatable {
        let op: Op
        let pid: Int32
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _results: [Int32: AppControlResult] = [:]

    var calls: [Call] { lock.withLock { _calls } }
    func setResult(_ result: AppControlResult, for pid: Int32) { lock.withLock { _results[pid] = result } }

    private func record(_ op: Op, _ app: RunningApp) -> AppControlResult {
        lock.withLock { _calls.append(Call(op: op, pid: app.pid)); return _results[app.pid] ?? .sent }
    }

    func activate(_ app: RunningApp) -> AppControlResult { record(.activate, app) }
    func hide(_ app: RunningApp) -> AppControlResult { record(.hide, app) }
    func unhide(_ app: RunningApp) -> AppControlResult { record(.unhide, app) }
    func terminate(_ app: RunningApp) -> AppControlResult { record(.terminate, app) }
    func forceTerminate(_ app: RunningApp) -> AppControlResult { record(.forceTerminate, app) }
}
