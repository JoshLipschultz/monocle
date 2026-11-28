import Foundation
import RunningAppsKit

final class FakeSource: RunningAppsSource, @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [RunningApp]
    private var handlers: [Int: @Sendable (RunningAppEvent) -> Void] = [:]
    private var nextID = 0
    private(set) var cancelCount = 0
    private(set) var readCount = 0
    /// Runs inside `observe`, before the model has taken its first snapshot.
    var onObserve: (@Sendable (FakeSource) -> Void)?

    init(_ apps: [RunningApp] = []) { self.apps = apps }

    func set(_ apps: [RunningApp]) { lock.withLock { self.apps = apps } }

    func runningApps() -> [RunningApp] {
        lock.withLock { readCount += 1; return apps }
    }

    var observerCount: Int { lock.withLock { handlers.count } }

    func observe(_ handler: @escaping @Sendable (RunningAppEvent) -> Void) -> any RunningAppsObservation {
        let id: Int = lock.withLock {
            nextID += 1
            handlers[nextID] = handler
            return nextID
        }
        onObserve?(self)
        return Token { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                self.cancelCount += 1
                self.handlers[id] = nil
            }
        }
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

final class FakeControl: AppControl, @unchecked Sendable {
    enum Op: String { case activate, hide, unhide, terminate, forceTerminate }
    struct Call: Equatable {
        let op: Op
        let pid: Int32
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _apps: [RunningApp] = []
    /// Scripted result per pid; default `.sent`.
    var results: [Int32: AppControlResult] = [:]
    /// Runs during each call, with no fake lock held (to simulate things changing mid-action).
    var onCall: ((Call) -> Void)?

    var calls: [Call] { lock.withLock { _calls } }
    var receivedApps: [RunningApp] { lock.withLock { _apps } }

    private func record(_ op: Op, _ app: RunningApp) -> AppControlResult {
        let call = Call(op: op, pid: app.pid)
        lock.withLock { _calls.append(call); _apps.append(app) }
        onCall?(call)
        return results[app.pid] ?? .sent
    }

    func activate(_ app: RunningApp) -> AppControlResult { record(.activate, app) }
    func hide(_ app: RunningApp) -> AppControlResult { record(.hide, app) }
    func unhide(_ app: RunningApp) -> AppControlResult { record(.unhide, app) }
    func terminate(_ app: RunningApp) -> AppControlResult { record(.terminate, app) }
    func forceTerminate(_ app: RunningApp) -> AppControlResult { record(.forceTerminate, app) }
}

let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

func app(
    _ pid: Int32, _ name: String, id: String? = nil,
    policy: RunningApp.ActivationPolicy = .regular,
    active: Bool = false, hidden: Bool = false, launched: TimeInterval? = nil
) -> RunningApp {
    let bundleID = id ?? "com.example.\(name.lowercased())"
    return RunningApp(
        pid: pid, bundleID: bundleID, name: name,
        bundleURL: URL(fileURLWithPath: "/Applications/\(name).app"),
        activationPolicy: policy, isActive: active, isHidden: hidden,
        launchDate: t0.addingTimeInterval(launched ?? TimeInterval(pid))
    )
}

let finder = app(1, "Finder", id: "com.apple.finder")
let launcher = app(99, "Monocle", id: "dev.monocle.app", policy: .accessory)

func makeModel(
    _ apps: [RunningApp],
    excluded: Set<String> = []
) -> (RunningAppsModel, FakeSource, FakeControl) {
    let source = FakeSource(apps)
    let control = FakeControl()
    let model = RunningAppsModel(
        source: source, control: control,
        configuration: .init(launcherPID: 99, launcherBundleID: "dev.monocle.app", userExcludedBundleIDs: excluded)
    )
    return (model, source, control)
}

extension RunningAppsModel {
    var names: [String] { snapshot.regular.titles }
    var allNames: [String] { snapshot.all.map(\.name) }
}
