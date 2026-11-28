import Foundation
import Testing
@testable import SystemCommandsKit

/// These tests look at plans as data and run them through a recording executor. No
/// AppleScript is compiled, no process is launched.
@Suite struct MechanismTests {
    @Test func everyActionHasANonEmptyDocumentedPlan() {
        for action in SystemAction.allCases {
            for strategy in [LockScreenStrategy.keyboardShortcut, .privateLoginFramework] {
                let plan = SystemMechanismPlan.plan(for: action, lockStrategy: strategy)
                #expect(!plan.steps.isEmpty, "\(action)")
                #expect(!plan.note.isEmpty, "\(action)")
            }
        }
    }

    @Test func scriptsThatAddressAnAppDeclareItsAutomationPrompt() {
        for action in SystemAction.allCases {
            let plan = SystemMechanismPlan.plan(for: action)
            for step in plan.steps {
                guard case .appleScript(let source) = step else { continue }
                for app in ["System Events", "Finder"] where source.contains("tell application \"\(app)\"") {
                    #expect(plan.permissions.contains(.automation(application: app)), "\(action)")
                }
                if source.contains("keystroke") || source.contains("key code") {
                    #expect(plan.permissions.contains(.accessibility), "\(action)")
                }
            }
            for step in plan.steps {
                if case .launchProcess(let executable, _, _) = step {
                    #expect(executable.hasPrefix("/usr/bin/") || executable.hasPrefix("/System/"))
                }
            }
        }
    }

    @Test func exactPlans() {
        func steps(_ action: SystemAction) -> [SystemMechanism] {
            SystemMechanismPlan.plan(for: action).steps
        }
        #expect(steps(.sleep) == [.powerManagementSleep])
        #expect(steps(.restart) == [.appleScript("tell application \"System Events\" to restart")])
        #expect(steps(.shutDown) == [.appleScript("tell application \"System Events\" to shut down")])
        #expect(steps(.logOut) == [.appleScript("tell application \"System Events\" to log out")])
        #expect(steps(.emptyTrash) == [.appleScript("tell application \"Finder\" to empty trash")])
        #expect(steps(.setMuted(true)) == [.appleScript("set volume output muted true")])
        #expect(steps(.setMuted(false)) == [.appleScript("set volume output muted false")])
        #expect(steps(.sleepDisplays) == [
            .launchProcess(executable: "/usr/bin/pmset", arguments: ["displaysleepnow"], waitsForExit: true)
        ])
        #expect(steps(.restartDock) == [
            .launchProcess(executable: "/usr/bin/killall", arguments: ["Dock"], waitsForExit: true)
        ])
        #expect(steps(.restartFinder) == [
            .launchProcess(executable: "/usr/bin/killall", arguments: ["Finder"], waitsForExit: true)
        ])
        #expect(steps(.toggleFinderHiddenFiles) == [
            .toggleFinderShowAllFilesPreference,
            .launchProcess(executable: "/usr/bin/killall", arguments: ["Finder"], waitsForExit: true),
        ])
        #expect(steps(.ejectAllDisks) == [.unmountEjectableVolumes])
        #expect(SystemMechanismPlan.plan(for: .ejectAllDisks).permissions.isEmpty)
        #expect(SystemMechanismPlan.plan(for: .setMuted(true)).permissions.isEmpty)
        #expect(SystemMechanismPlan.plan(for: .sleep).permissions.isEmpty)
    }

    @Test func lockStrategySelectsThePlan() {
        let shortcut = SystemMechanismPlan.plan(for: .lockScreen, lockStrategy: .keyboardShortcut)
        #expect(shortcut.steps == [
            .appleScript("tell application \"System Events\" to keystroke \"q\" using {control down, command down}")
        ])
        #expect(Set(shortcut.permissions) == [.automation(application: "System Events"), .accessibility])
        let privateAPI = SystemMechanismPlan.plan(for: .lockScreen, lockStrategy: .privateLoginFramework)
        #expect(privateAPI.steps == [.privateLockScreen])
        #expect(privateAPI.permissions.isEmpty)
        // The strategy affects nothing else.
        #expect(SystemMechanismPlan.plan(for: .sleep, lockStrategy: .privateLoginFramework)
            == SystemMechanismPlan.plan(for: .sleep))
    }

    @Test func controlFeedsStepsToTheExecutorInOrder() async throws {
        let executor = FakeExecutor()
        let control = MechanismSystemControl(executor: executor, lockStrategy: .privateLoginFramework)
        try await control.perform(.toggleFinderHiddenFiles)
        #expect(await executor.executed == SystemMechanismPlan.plan(for: .toggleFinderHiddenFiles).steps)
    }

    @Test func controlStopsAtTheFirstFailingStep() async {
        let executor = FakeExecutor(failOn: .toggleFinderShowAllFilesPreference)
        let control = MechanismSystemControl(executor: executor, lockStrategy: .privateLoginFramework)
        await #expect(throws: FakeError(code: 7)) {
            try await control.perform(.toggleFinderHiddenFiles)
        }
        // Finder was not killed because the preference write failed.
        #expect(await executor.executed == [.toggleFinderShowAllFilesPreference])
    }

    @Test func aFailedLaterStepRollsBackTheEarlierOne() async {
        // killall fails after the preference was flipped: the flip is undone, so a retry
        // does not toggle the setting back and forth.
        let killall = SystemMechanism.launchProcess(
            executable: "/usr/bin/killall", arguments: ["Finder"], waitsForExit: true)
        let executor = FakeExecutor(failOn: killall)
        let control = MechanismSystemControl(executor: executor, lockStrategy: .privateLoginFramework)
        await #expect(throws: FakeError(code: 7)) {
            try await control.perform(.toggleFinderHiddenFiles)
        }
        #expect(await executor.executed == [
            .toggleFinderShowAllFilesPreference, killall, .toggleFinderShowAllFilesPreference,
        ])
    }

    @Test func onlyMultiStepPlansHaveARollbackAndAFirstStepFailureDoesNotRunIt() async {
        for action in SystemAction.allCases {
            let plan = SystemMechanismPlan.plan(for: action)
            if plan.steps.count == 1 { #expect(plan.rollback.isEmpty, "\(action)") }
        }
        #expect(SystemMechanismPlan.plan(for: .toggleFinderHiddenFiles).rollback
            == [.toggleFinderShowAllFilesPreference])
        // Single-step failure: nothing extra is executed.
        let script = SystemMechanism.appleScript("tell application \"System Events\" to restart")
        let executor = FakeExecutor(failOn: script)
        let control = MechanismSystemControl(executor: executor, lockStrategy: .privateLoginFramework)
        await #expect(throws: FakeError(code: 7)) { try await control.perform(.restart) }
        #expect(await executor.executed == [script])
    }

    @Test func controlHonoursLockStrategy() async throws {
        let executor = FakeExecutor()
        try await MechanismSystemControl(executor: executor, lockStrategy: .privateLoginFramework)
            .perform(.lockScreen)
        #expect(await executor.executed == [.privateLockScreen])
    }

    @Test func runnerThroughMechanismControlDeclinedReachesNoExecutor() async throws {
        let executor = FakeExecutor()
        let runner = SystemCommandRunner(
            control: MechanismSystemControl(executor: executor, lockStrategy: .privateLoginFramework),
            confirmer: FakeConfirmer(answer: false))
        let shutDown = try #require(SystemCommandCatalogue.standard.command(id: .shutDown))
        #expect(try await runner.run(shutDown, settings: .allEnabled) == .declined)
        #expect(await executor.executed.isEmpty)
    }
}
