import Foundation

/// What the launcher can do to running apps.
public enum RunningAppAction: Sendable, Hashable, CaseIterable {
    /// Bring the app forward.
    case switchTo
    case hide
    case unhide
    /// Polite quit: the app may prompt to save or refuse.
    case quit
    /// Force quit: unsaved changes are lost. Needs confirmation.
    case forceQuit
    /// Hide every regular app except the kept one.
    case hideOthers
    /// Quit every regular app except the kept one, the launcher, protected apps (Finder)
    /// and the user's exclusion list. Needs confirmation.
    case quitAllOthers

    /// True for actions that must not run without the user saying yes.
    public var needsConfirmation: Bool { self == .forceQuit || self == .quitAllOthers }
    /// True for actions that touch every app but one.
    public var isBulk: Bool { self == .hideOthers || self == .quitAllOthers }
    /// True for actions that end a process.
    public var isDestructive: Bool { self == .quit || self == .forceQuit || self == .quitAllOthers }
}

/// The exact, frozen plan for one action. Only `RunningAppsModel.prepare` creates these.
public struct PreparedAction: Sendable {
    public enum Rejection: Sendable, Hashable {
        /// No target was given and no app is running to default to.
        case noTarget
        /// The target has quit (or its pid now belongs to a different process).
        case targetNotRunning
        /// The target is the launcher itself.
        case targetIsLauncher
    }

    public enum SpareReason: Sendable, Hashable {
        /// On the built-in keep list (Finder).
        case protected
        /// On the user's exclusion list.
        case userExcluded
    }

    /// A regular app that quit-all deliberately leaves running.
    public struct Spared: Sendable, Hashable {
        public let app: RunningApp
        public let reason: SpareReason
    }

    public let action: RunningAppAction
    /// The apps that will be acted on, most recently used first. Show these when asking.
    public let targets: [RunningApp]
    /// For bulk actions, the app left alone because it is the one being kept.
    public let kept: RunningApp?
    /// For quit-all, apps skipped because they are protected or excluded.
    public let spared: [Spared]
    /// Why nothing can be done, if so. `targets` is then empty.
    public let rejection: Rejection?

    /// True when `execute` will refuse to act without `confirmed: true`. An action with no
    /// targets never asks.
    public var requiresConfirmation: Bool {
        action.needsConfirmation && rejection == nil && !targets.isEmpty
    }

    init(action: RunningAppAction, targets: [RunningApp], kept: RunningApp?, spared: [Spared], rejection: Rejection?) {
        self.action = action
        self.targets = targets
        self.kept = kept
        self.spared = spared
        self.rejection = rejection
    }
}

/// What `execute` did.
public struct ActionReport: Sendable, Hashable {
    public enum Status: Sendable, Hashable {
        /// The plan ran; see `items` for each app.
        case executed
        /// Confirmation was required and not given. Nothing was called.
        case declined
        /// The plan was rejected at prepare time. Nothing was called.
        case rejected(PreparedAction.Rejection)
    }

    public enum Outcome: Sendable, Hashable {
        /// The request was delivered to the app.
        case done
        /// The app had already quit; it was not touched (or the control found it gone).
        case gone
        /// The system or the app refused.
        case failed
    }

    public struct Item: Sendable, Hashable {
        public let app: RunningApp
        public let outcome: Outcome
    }

    public let status: Status
    public let items: [Item]

    /// True when the plan ran and no app refused. Apps that had already gone count as fine.
    public var succeeded: Bool {
        status == .executed && !items.contains { $0.outcome == .failed }
    }
}
