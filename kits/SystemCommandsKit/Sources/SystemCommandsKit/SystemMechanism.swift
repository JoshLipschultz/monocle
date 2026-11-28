import Foundation

/// A macOS permission the user may be prompted for the first time a mechanism runs.
public enum SystemPermission: Sendable, Hashable {
    /// Privacy & Security > Automation: "<launcher> wants access to control <application>".
    case automation(application: String)
    /// Privacy & Security > Accessibility (needed to synthesise key presses).
    case accessibility
}

/// One low-level step. Pure data: building one does nothing.
public enum SystemMechanism: Sendable, Hashable {
    /// Run AppleScript source. The real executor does this out of process
    /// (`/usr/bin/osascript -e <source>`) with a timeout, never on the main thread.
    case appleScript(String)
    /// Launch an executable by absolute path. `waitsForExit` false means fire and forget.
    case launchProcess(executable: String, arguments: [String], waitsForExit: Bool)
    /// IOKit `IOPMSleepSystem`.
    case powerManagementSleep
    /// Flip `AppleShowAllFiles` in the `com.apple.finder` preferences domain (CFPreferences).
    case toggleFinderShowAllFilesPreference
    /// `SACLockScreenImmediate` from the private login framework, resolved with `dlsym`.
    case privateLockScreen
    /// Unmount and eject every volume Foundation reports as ejectable
    /// (`FileManager.unmountVolume`), the same list the availability query uses.
    case unmountEjectableVolumes
}

/// How the lock command is carried out. Neither route is a supported public API.
public enum LockScreenStrategy: Sendable, Hashable {
    /// Synthesise the system Lock Screen shortcut (Control-Command-Q) via System Events.
    case keyboardShortcut
    /// Call the private `SACLockScreenImmediate`.
    case privateLoginFramework
}

/// The steps, permissions and caveats for one ``SystemAction``.
public struct SystemMechanismPlan: Sendable, Equatable {
    /// Steps run in order; the first failure stops the plan.
    public let steps: [SystemMechanism]
    /// Steps run (best effort, errors ignored) when a step after the first fails, to undo
    /// what the earlier steps changed. Empty for single-step plans.
    public let rollback: [SystemMechanism]
    /// Prompts the user can expect on first use.
    public let permissions: [SystemPermission]
    /// Caveats and the considered alternative, for documentation.
    public let note: String

    public init(
        steps: [SystemMechanism],
        rollback: [SystemMechanism] = [],
        permissions: [SystemPermission],
        note: String
    ) {
        self.steps = steps
        self.rollback = rollback
        self.permissions = permissions
        self.note = note
    }

    /// The plan for `action`. Pure and cheap; every plan is UNVERIFIED (never executed).
    /// `lockStrategy` only affects `.lockScreen`.
    public static func plan(
        for action: SystemAction,
        lockStrategy: LockScreenStrategy = .keyboardShortcut
    ) -> SystemMechanismPlan {
        let systemEvents = SystemPermission.automation(application: "System Events")
        let finder = SystemPermission.automation(application: "Finder")
        func events(_ command: String) -> SystemMechanism {
            .appleScript("tell application \"System Events\" to \(command)")
        }
        func killall(_ name: String) -> SystemMechanism {
            .launchProcess(executable: "/usr/bin/killall", arguments: [name], waitsForExit: true)
        }
        switch action {
        case .lockScreen:
            switch lockStrategy {
            case .keyboardShortcut:
                return SystemMechanismPlan(
                    steps: [events("keystroke \"q\" using {control down, command down}")],
                    permissions: [systemEvents, .accessibility],
                    note: "No public lock API exists. Sends the system Lock Screen shortcut; fails if the user remapped it.")
            case .privateLoginFramework:
                return SystemMechanismPlan(
                    steps: [.privateLockScreen],
                    permissions: [],
                    note: "Private API (login.framework SACLockScreenImmediate); may vanish in any macOS release.")
            }
        case .sleep:
            return SystemMechanismPlan(
                steps: [.powerManagementSleep], permissions: [],
                note: "IOKit IOPMSleepSystem. Alternative: System Events 'sleep' (Automation prompt).")
        case .restart:
            return SystemMechanismPlan(
                steps: [events("restart")], permissions: [systemEvents],
                note: "System Events Power Suite. Apps with unsaved documents can still veto. Alternative: kAERestart Apple event to loginwindow.")
        case .shutDown:
            return SystemMechanismPlan(
                steps: [events("shut down")], permissions: [systemEvents],
                note: "System Events Power Suite. Alternative: kAEShutDown Apple event to loginwindow.")
        case .logOut:
            return SystemMechanismPlan(
                steps: [events("log out")], permissions: [systemEvents],
                note: "System Events Power Suite; macOS may show its own log-out dialog as well. Alternative: kAEReallyLogOut Apple event to loginwindow.")
        case .startScreenSaver:
            return SystemMechanismPlan(
                steps: [events("start current screen saver")], permissions: [systemEvents],
                note: "System Events Screen Saver Suite. Alternative: launch ScreenSaverEngine.app.")
        case .sleepDisplays:
            return SystemMechanismPlan(
                steps: [.launchProcess(
                    executable: "/usr/bin/pmset", arguments: ["displaysleepnow"], waitsForExit: true)],
                permissions: [],
                note: "pmset displaysleepnow. No public framework call for display sleep is known.")
        case .emptyTrash:
            return SystemMechanismPlan(
                steps: [.appleScript("tell application \"Finder\" to empty trash")],
                permissions: [finder],
                note: "Finder scripting. Finder may show its own warning if 'Show warning before emptying the Trash' is on; the script waits for it, off the main thread, up to the executor's timeout.")
        case .toggleAppearance:
            return SystemMechanismPlan(
                steps: [events("tell appearance preferences to set dark mode to not dark mode")],
                permissions: [systemEvents],
                note: "System Events appearance preferences. If Appearance is set to Auto this switches it to a fixed mode.")
        case .ejectAllDisks:
            return SystemMechanismPlan(
                steps: [.unmountEjectableVolumes],
                permissions: [],
                note: "FileManager.unmountVolume(at:options:[.allPartitionsAndEjectDisk, .withoutUI]) for each volume whose volumeIsEjectable is true: the same list the availability query reads, so the row is shown exactly when there is something this would eject. Network shares are not 'ejectable' and are left mounted. A busy volume is reported as an error, with no dialog. Alternative: Finder scripting 'eject (every disk whose ejectable is true)' (Automation prompt, Finder's own notion of ejectable).")
        case .setMuted(let muted):
            return SystemMechanismPlan(
                steps: [.appleScript("set volume output muted \(muted)")],
                permissions: [],
                note: "Standard Additions 'set volume', which addresses no other application, so no Automation prompt is expected. Alternative: CoreAudio kAudioDevicePropertyMute.")
        case .showDesktop:
            return SystemMechanismPlan(
                steps: [.launchProcess(
                    executable: "/System/Applications/Mission Control.app/Contents/MacOS/Mission Control",
                    arguments: ["1"], waitsForExit: false)],
                permissions: [],
                note: "Undocumented: Mission Control's binary with argument 1 toggles Show Desktop. Alternative: synthesise the Show Desktop key (F11 by default) via System Events (Automation + Accessibility).")
        case .toggleFinderHiddenFiles:
            return SystemMechanismPlan(
                steps: [.toggleFinderShowAllFilesPreference, killall("Finder")],
                rollback: [.toggleFinderShowAllFilesPreference],
                permissions: [],
                note: "Writes AppleShowAllFiles in com.apple.finder, then relaunches Finder (launchd restarts it) so it takes effect. If killall fails the preference is flipped back, so a failed run changes nothing and a retry does not undo itself. Only works unsandboxed.")
        case .restartFinder:
            return SystemMechanismPlan(
                steps: [killall("Finder")], permissions: [],
                note: "killall Finder; launchd relaunches it. In-progress Finder copies are interrupted.")
        case .restartDock:
            return SystemMechanismPlan(
                steps: [killall("Dock")], permissions: [],
                note: "killall Dock; launchd relaunches it.")
        }
    }
}

/// Carries out one ``SystemMechanism``. The real one lives in `SystemCommandsKitSystem`.
public protocol SystemMechanismExecutor: Sendable {
    func execute(_ mechanism: SystemMechanism) async throws
}

/// A ``SystemControl`` that turns each action into its ``SystemMechanismPlan`` and feeds
/// the steps to an injected executor, stopping at the first error. If the failing step is
/// not the first, the plan's ``SystemMechanismPlan/rollback`` steps are run (errors
/// ignored) before the original error is rethrown.
public struct MechanismSystemControl: SystemControl {
    private let executor: any SystemMechanismExecutor
    private let lockStrategy: LockScreenStrategy

    /// - Parameter lockStrategy: required, with no default, because both routes have a
    ///   cost the app's owner must accept: `.keyboardShortcut` needs the Accessibility
    ///   permission, `.privateLoginFramework` calls a private function.
    public init(executor: any SystemMechanismExecutor, lockStrategy: LockScreenStrategy) {
        self.executor = executor
        self.lockStrategy = lockStrategy
    }

    public func perform(_ action: SystemAction) async throws {
        let plan = SystemMechanismPlan.plan(for: action, lockStrategy: lockStrategy)
        for (index, step) in plan.steps.enumerated() {
            do {
                try await executor.execute(step)
            } catch {
                if index > 0 {
                    for undo in plan.rollback { try? await executor.execute(undo) }
                }
                throw error
            }
        }
    }
}
