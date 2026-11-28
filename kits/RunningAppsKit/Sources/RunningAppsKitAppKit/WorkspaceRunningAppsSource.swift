import AppKit
import RunningAppsKit

extension RunningApp {
    /// Reads the current state of an `NSRunningApplication` into a plain value.
    public init(_ app: NSRunningApplication) {
        let policy: ActivationPolicy
        switch app.activationPolicy {
        case .regular: policy = .regular
        case .accessory: policy = .accessory
        case .prohibited: policy = .prohibited
        @unknown default: policy = .prohibited
        }
        self.init(
            pid: app.processIdentifier,
            bundleID: app.bundleIdentifier,
            name: app.localizedName ?? "",
            bundleURL: app.bundleURL,
            activationPolicy: policy,
            isActive: app.isActive,
            isHidden: app.isHidden,
            launchDate: app.launchDate
        )
    }
}

/// The real source: `NSWorkspace.shared.runningApplications` plus the workspace's
/// launch / terminate / activate / deactivate / hide / unhide notifications.
///
/// Strictly read-only. Notifications are delivered on the thread that posts them (the main
/// thread in practice), and the list itself is only refreshed by the main run loop, so the
/// host app must be running one.
public struct WorkspaceRunningAppsSource: RunningAppsSource {
    public init() {}

    public func runningApps() -> [RunningApp] {
        // A process that has already exited can linger in the list until the main run
        // loop catches up; it is not running.
        NSWorkspace.shared.runningApplications.compactMap { $0.isTerminated ? nil : RunningApp($0) }
    }

    public func observe(_ handler: @escaping @Sendable (RunningAppEvent) -> Void) -> any RunningAppsObservation {
        let center = NSWorkspace.shared.notificationCenter
        let kinds: [(Notification.Name, Bool, @Sendable (RunningApp) -> RunningAppEvent)] = [
            (NSWorkspace.didLaunchApplicationNotification, false, { .launched($0) }),
            (NSWorkspace.didTerminateApplicationNotification, true, { .terminated($0) }),
            (NSWorkspace.didActivateApplicationNotification, false, { .activated($0) }),
            (NSWorkspace.didDeactivateApplicationNotification, false, { .deactivated($0) }),
            (NSWorkspace.didHideApplicationNotification, false, { .hidden($0) }),
            (NSWorkspace.didUnhideApplicationNotification, false, { .unhidden($0) }),
        ]
        let tokens = kinds.map { name, isTerminate, make in
            center.addObserver(forName: name, object: nil, queue: nil) { note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else { return }
                // A late notification about a process that has already exited says nothing
                // useful; only the terminate notification itself is forwarded for it.
                if app.isTerminated && !isTerminate { return }
                handler(make(RunningApp(app)))
            }
        }
        return WorkspaceObservation(center: center, tokens: tokens)
    }
}

private final class WorkspaceObservation: RunningAppsObservation, @unchecked Sendable {
    private let lock = NSLock()
    private let center: NotificationCenter
    private var tokens: [any NSObjectProtocol]

    init(center: NotificationCenter, tokens: [any NSObjectProtocol]) {
        self.center = center
        self.tokens = tokens
    }

    func cancel() {
        lock.lock()
        let pending = tokens
        tokens = []
        lock.unlock()
        for token in pending { center.removeObserver(token) }
    }

    deinit { cancel() }
}
