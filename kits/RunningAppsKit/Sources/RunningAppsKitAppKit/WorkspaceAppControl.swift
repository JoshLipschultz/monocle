import AppKit
import RunningAppsKit

/// The real control, backed by `NSRunningApplication`. Every call first re-resolves the
/// pid and checks it is still the same process (launch date, bundle id); if not, nothing
/// is sent and the result is `.notRunning`. It also refuses to act on its own process.
///
/// This type changes other apps' state. The kit's tests never invoke it on a live app.
public struct WorkspaceAppControl: AppControl {
    public init() {}

    /// The live application for `app`, or nil if it has quit or the pid was reused.
    /// Read-only.
    func resolve(_ app: RunningApp) -> NSRunningApplication? {
        guard app.pid > 0, app.pid != ProcessInfo.processInfo.processIdentifier,
              let live = NSRunningApplication(processIdentifier: app.pid),
              !live.isTerminated,
              RunningApp(live).isSameProcess(as: app)
        else { return nil }
        return live
    }

    private func send(_ app: RunningApp, _ request: (NSRunningApplication) -> Bool) -> AppControlResult {
        guard let live = resolve(app) else { return .notRunning }
        if request(live) { return .sent }
        return live.isTerminated ? .notRunning : .refused
    }

    public func activate(_ app: RunningApp) -> AppControlResult {
        send(app) { $0.activate(options: [.activateAllWindows]) }
    }

    public func hide(_ app: RunningApp) -> AppControlResult {
        send(app) { $0.hide() }
    }

    public func unhide(_ app: RunningApp) -> AppControlResult {
        send(app) { $0.unhide() }
    }

    public func terminate(_ app: RunningApp) -> AppControlResult {
        send(app) { $0.terminate() }
    }

    public func forceTerminate(_ app: RunningApp) -> AppControlResult {
        send(app) { $0.forceTerminate() }
    }
}
