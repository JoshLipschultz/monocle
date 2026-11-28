import Foundation
import os

/// The launcher's view of running apps: most-recently-used order kept from activation
/// events, a cheap immutable snapshot for per-keystroke matching, a running indicator for
/// installed apps, and actions (switch, hide, quit, force quit, hide others, quit all
/// others) routed through an injected `AppControl`.
///
/// Thread-safe. Events may arrive on any thread; `snapshot` may be read from any thread.
/// The internal lock is never held while calling the source, the control, or the change
/// handler, so those may call back into the model.
public final class RunningAppsModel: Sendable {
    public struct Configuration: Sendable {
        /// The launcher's own pid. The launcher is never listed and never a target.
        /// Defaults to the current process, since the model runs inside the launcher; pass
        /// nil only in tests that want no launcher.
        public var launcherPID: Int32?
        /// The launcher's own bundle id (covers a second instance or helper).
        public var launcherBundleID: String?
        /// Apps "quit all other apps" always leaves running. Finder by default.
        public var protectedBundleIDs: Set<String>
        /// Apps the user chose to keep out of "quit all other apps".
        public var userExcludedBundleIDs: Set<String>
        /// Accessory apps that are tracked (running indicator, `snapshot.all`) but never
        /// listed in a view and never a default target, on top of the built-in path rules
        /// (see `RunningAppsSnapshot.withAccessory`). Fixed for the model's lifetime.
        public var unlistedAccessoryBundleIDs: Set<String>

        /// System agents that report the accessory policy. The path rules already catch
        /// them where they normally live; the ids cover a copy running from elsewhere.
        public static let systemAgentBundleIDs: Set<String> = [
            "com.apple.loginwindow", "com.apple.dock", "com.apple.systemuiserver",
            "com.apple.controlcenter", "com.apple.notificationcenterui",
            "com.apple.WindowManager", "com.apple.Spotlight", "com.apple.coreservices.uiagent",
        ]

        public init(
            launcherPID: Int32? = ProcessInfo.processInfo.processIdentifier,
            launcherBundleID: String? = nil,
            protectedBundleIDs: Set<String> = ["com.apple.finder"],
            userExcludedBundleIDs: Set<String> = [],
            unlistedAccessoryBundleIDs: Set<String> = Configuration.systemAgentBundleIDs
        ) {
            self.launcherPID = launcherPID
            self.launcherBundleID = launcherBundleID
            self.protectedBundleIDs = protectedBundleIDs
            self.userExcludedBundleIDs = userExcludedBundleIDs
            self.unlistedAccessoryBundleIDs = unlistedAccessoryBundleIDs
        }
    }

    private let source: any RunningAppsSource
    private let control: any AppControl
    let state: OSAllocatedUnfairLock<ModelState>

    /// Subscribes to the source's events, then seeds from its current list. Events that
    /// arrive at any point in between (before, during or after the list is read) are kept:
    /// see `resync()`. Seed order: the active app, then the rest by launch date, newest
    /// first.
    public init(
        source: any RunningAppsSource,
        control: any AppControl,
        configuration: Configuration = Configuration()
    ) {
        self.source = source
        self.control = control
        var initial = ModelState(configuration: configuration)
        initial.beginResync() // the window is open before the first event can arrive
        let state = OSAllocatedUnfairLock(initialState: initial)
        self.state = state
        let observation = source.observe { event in
            Self.ingest(event, into: state)
        }
        state.withLock { $0.observation = observation }
        readAndReconcile()
    }

    deinit { stop() }

    /// The current picture. Cost: one uncontended lock plus retaining the snapshot's
    /// arrays; no allocation, independent of the number of apps. Safe per keystroke.
    public var snapshot: RunningAppsSnapshot {
        state.withLock { $0.snapshot }
    }

    /// Re-reads the full list from the source and reconciles, keeping MRU order for apps
    /// that are still running. Call it when the launcher panel opens: the system posts no
    /// event when an app changes activation policy, and may post none for background-only
    /// launches. Cost: one source read plus O(n) work; not for the keystroke path.
    ///
    /// Safe from any thread, including while events arrive on another one. The list is
    /// read with no lock held, so it can be older than an event delivered meanwhile; for
    /// every app such an event was about, the event wins over the list (an app that quit
    /// is not re-added, one that launched is not dropped, an activation is not undone).
    public func resync() {
        let open = state.withLock { s -> Bool in
            guard !s.stopped else { return false }
            s.beginResync()
            return true
        }
        if open { readAndReconcile() }
    }

    /// Second half of a resync; the window must already be open (`beginResync`).
    private func readAndReconcile() {
        let fresh = source.runningApps()
        let handler: (@Sendable () -> Void)? = state.withLock { s in
            defer { s.endResync() }
            guard !s.stopped else { return nil }
            return s.reconcile(with: fresh) ? s.onChange : nil
        }
        handler?()
    }

    /// Stops listening to the source. The last snapshot stays readable; actions still work
    /// against it. Idempotent.
    public func stop() {
        let observation = state.withLock { s -> (any RunningAppsObservation)? in
            s.stopped = true
            defer { s.observation = nil }
            return s.observation
        }
        observation?.cancel()
    }

    /// Called (on whichever thread delivered the event) after the snapshot changed. Read
    /// `snapshot` inside it. Pass nil to remove.
    public func setChangeHandler(_ handler: (@Sendable () -> Void)?) {
        // Swap inside the lock, release the old closure outside it: its captures may have
        // a deinit that reads the model, and the lock is not recursive.
        let old = state.withLock { s -> (@Sendable () -> Void)? in
            let previous = s.onChange
            s.onChange = handler
            return previous
        }
        _ = old
    }

    /// Replaces the user's "never quit these in quit-all" list (bundle ids).
    public func setUserExcludedBundleIDs(_ ids: Set<String>) {
        state.withLock { $0.configuration.userExcludedBundleIDs = ids }
    }

    public var configuration: Configuration {
        state.withLock { $0.configuration }
    }

    private static func ingest(_ event: RunningAppEvent, into state: OSAllocatedUnfairLock<ModelState>) {
        let handler: (@Sendable () -> Void)? = state.withLock { s in
            guard !s.stopped else { return nil }
            return s.apply(event) ? s.onChange : nil
        }
        handler?()
    }

    // MARK: Actions

    /// Works out exactly which apps an action would touch, without doing anything.
    ///
    /// - Parameter target: for single-app actions, the app to act on; for `hideOthers` and
    ///   `quitAllOthers`, the app to keep. Nil means `snapshot.mostRecent`: the app the
    ///   user was last in, never a background-only process, system agent or helper.
    ///
    /// The target list is frozen here: `execute` never adds apps launched afterwards.
    public func prepare(_ action: RunningAppAction, target: RunningApp? = nil) -> PreparedAction {
        state.withLock { s in
            func rejected(_ r: PreparedAction.Rejection) -> PreparedAction {
                PreparedAction(action: action, targets: [], kept: nil, spared: [], rejection: r)
            }
            let subject: RunningApp
            if let target {
                if s.isLauncher(target) { return rejected(.targetIsLauncher) }
                guard let live = s.current(target) else { return rejected(.targetNotRunning) }
                subject = live
            } else {
                guard let i = s.defaultTargetIndex else { return rejected(.noTarget) }
                subject = s.order[i]
            }
            guard action.isBulk else {
                return PreparedAction(action: action, targets: [subject], kept: nil, spared: [], rejection: nil)
            }
            var targets: [RunningApp] = []
            var spared: [PreparedAction.Spared] = []
            let protected = Set(s.configuration.protectedBundleIDs.map(FoldedID.init))
            let excluded = Set(s.configuration.userExcludedBundleIDs.map(FoldedID.init))
            for app in s.order where app.activationPolicy == .regular && app.pid != subject.pid {
                if action == .hideOthers {
                    if !app.isHidden { targets.append(app) }
                    continue
                }
                if let id = app.bundleID {
                    if protected.contains(FoldedID(id)) {
                        spared.append(.init(app: app, reason: .protected)); continue
                    }
                    if excluded.contains(FoldedID(id)) {
                        spared.append(.init(app: app, reason: .userExcluded)); continue
                    }
                }
                targets.append(app)
            }
            return PreparedAction(action: action, targets: targets, kept: subject, spared: spared, rejection: nil)
        }
    }

    /// Carries out a prepared action.
    ///
    /// If the action needs confirmation and `confirmed` is false, nothing is called and the
    /// report's status is `.declined`. Each target is re-checked just before its call: one
    /// that has quit (or whose pid now belongs to another process) is reported `.gone` and
    /// not touched. The model does not update itself optimistically; the source's events
    /// do that.
    public func execute(_ prepared: PreparedAction, confirmed: Bool = false) -> ActionReport {
        if let rejection = prepared.rejection {
            return ActionReport(status: .rejected(rejection), items: [])
        }
        if prepared.requiresConfirmation && !confirmed {
            return ActionReport(status: .declined, items: [])
        }
        var items: [ActionReport.Item] = []
        items.reserveCapacity(prepared.targets.count)
        for target in prepared.targets {
            guard let live = state.withLock({ $0.current(target) }) else {
                items.append(.init(app: target, outcome: .gone))
                continue
            }
            let result: AppControlResult
            switch prepared.action {
            case .switchTo: result = control.activate(live)
            case .hide, .hideOthers: result = control.hide(live)
            case .unhide: result = control.unhide(live)
            case .quit, .quitAllOthers: result = control.terminate(live)
            case .forceQuit: result = control.forceTerminate(live)
            }
            switch result {
            case .sent: items.append(.init(app: live, outcome: .done))
            case .notRunning: items.append(.init(app: live, outcome: .gone))
            case .refused: items.append(.init(app: live, outcome: .failed))
            }
        }
        return ActionReport(status: .executed, items: items)
    }

    /// Prepare, ask if needed, execute. `confirm` is only called when the prepared action
    /// requires confirmation; returning false means nothing is done. For a UI that
    /// confirms asynchronously, call `prepare` and `execute` separately instead.
    public func perform(
        _ action: RunningAppAction,
        target: RunningApp? = nil,
        confirm: (PreparedAction) -> Bool
    ) -> ActionReport {
        let prepared = prepare(action, target: target)
        guard prepared.rejection == nil, prepared.requiresConfirmation else {
            return execute(prepared)
        }
        return execute(prepared, confirmed: confirm(prepared))
    }
}
