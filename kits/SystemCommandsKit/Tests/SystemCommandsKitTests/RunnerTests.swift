import Foundation
import Testing
@testable import SystemCommandsKit

@Suite struct RunnerTests {
    let catalogue = SystemCommandCatalogue.standard

    static let expectedActions: [(SystemCommandID, SystemAction)] = [
        (.lock, .lockScreen), (.sleep, .sleep), (.restart, .restart), (.shutDown, .shutDown),
        (.logOut, .logOut), (.screenSaver, .startScreenSaver), (.sleepDisplays, .sleepDisplays),
        (.emptyTrash, .emptyTrash), (.toggleAppearance, .toggleAppearance),
        (.ejectAll, .ejectAllDisks), (.mute, .setMuted(true)), (.unmute, .setMuted(false)),
        (.showDesktop, .showDesktop), (.toggleHiddenFiles, .toggleFinderHiddenFiles),
        (.restartFinder, .restartFinder), (.restartDock, .restartDock),
    ]

    @Test func everyCommandSendsExactlyItsOwnActionWhenApproved() async throws {
        #expect(Self.expectedActions.count == catalogue.commands.count)
        for (id, action) in Self.expectedActions {
            let control = FakeSystemControl()
            let confirmer = FakeConfirmer(answer: true)
            let runner = SystemCommandRunner(control: control, confirmer: confirmer)
            let command = try #require(catalogue.command(id: id))

            let outcome = try await runner.run(command, settings: .allEnabled)

            #expect(outcome == .executed)
            #expect(await control.calls == [action], "\(id)")
            #expect(await confirmer.requests.count == (command.needsConfirmation ? 1 : 0), "\(id)")
        }
    }

    @Test func declinedConfirmationExecutesNothing() async throws {
        for command in catalogue.commands where command.needsConfirmation {
            let control = FakeSystemControl()
            let confirmer = FakeConfirmer(answer: false)
            let runner = SystemCommandRunner(control: control, confirmer: confirmer)

            let outcome = try await runner.run(command, settings: .allEnabled)

            #expect(outcome == .declined, "\(command.id)")
            #expect(await control.calls.isEmpty, "\(command.id)")
            #expect(await confirmer.requests.count == 1)
        }
    }

    @Test func lockAndSleepNeverAsk() async throws {
        // A confirmer that would say no proves it was not consulted.
        for id in [SystemCommandID.lock, .sleep] {
            let control = FakeSystemControl()
            let confirmer = FakeConfirmer(answer: false)
            let runner = SystemCommandRunner(control: control, confirmer: confirmer)
            let outcome = try await runner.run(try #require(catalogue.command(id: id)), settings: .allEnabled)
            #expect(outcome == .executed)
            #expect(await confirmer.requests.isEmpty)
            #expect(await control.calls.count == 1)
        }
    }

    @Test func confirmationRequestCarriesTheCatalogueWording() async throws {
        let control = FakeSystemControl()
        let confirmer = FakeConfirmer(answer: true)
        let runner = SystemCommandRunner(control: control, confirmer: confirmer)

        try await runner.run(try #require(catalogue.command(id: .emptyTrash)), settings: .allEnabled)
        try await runner.run(try #require(catalogue.command(id: .ejectAll)), settings: .allEnabled)

        let requests = await confirmer.requests
        #expect(requests.count == 2)
        #expect(requests[0].commandID == .emptyTrash)
        #expect(requests[0].title == "Empty the Trash?")
        #expect(requests[0].confirmButtonTitle == "Empty Trash")
        #expect(requests[0].message.contains("permanently"))
        #expect(requests[0].isDestructive)
        #expect(requests[1].commandID == .ejectAll)
        #expect(!requests[1].isDestructive)
    }

    @Test func disabledCommandNeitherAsksNorExecutes() async throws {
        var settings = SystemCommandSettings()
        settings.setEnabled(false, for: .restart)
        settings.setEnabled(false, for: .lock)
        for id in [SystemCommandID.restart, .lock] {
            let control = FakeSystemControl()
            let confirmer = FakeConfirmer(answer: true)
            let query = FakeStateQuery(satisfied: [.ejectableVolumeMounted])
            let runner = SystemCommandRunner(control: control, confirmer: confirmer, stateQuery: query)
            let outcome = try await runner.run(try #require(catalogue.command(id: id)), settings: settings)
            #expect(outcome == .disabled)
            #expect(await control.calls.isEmpty)
            #expect(await confirmer.requests.isEmpty)
            #expect(await query.asked.isEmpty)
        }
    }

    @Test func unavailableCommandNeitherAsksNorExecutes() async throws {
        let control = FakeSystemControl()
        let confirmer = FakeConfirmer(answer: true)
        let query = FakeStateQuery(satisfied: [])
        let runner = SystemCommandRunner(control: control, confirmer: confirmer, stateQuery: query)
        let eject = try #require(catalogue.command(id: .ejectAll))

        #expect(try await runner.run(eject, settings: .allEnabled) == .unavailable)
        #expect(await control.calls.isEmpty)
        #expect(await confirmer.requests.isEmpty)

        // The requirement is asked fresh on each run, not cached.
        await query.set([.ejectableVolumeMounted])
        #expect(try await runner.run(eject, settings: .allEnabled) == .executed)
        #expect(await control.calls == [.ejectAllDisks])
        #expect(await query.asked.count == 2)
    }

    @Test func commandsWithoutRequirementDoNotConsultTheQuery() async throws {
        let query = FakeStateQuery(satisfied: [])
        let control = FakeSystemControl()
        let runner = SystemCommandRunner(
            control: control, confirmer: FakeConfirmer(answer: true), stateQuery: query)
        #expect(try await runner.run(try #require(catalogue.command(id: .mute)), settings: .allEnabled) == .executed)
        #expect(await query.asked.isEmpty)
    }

    @Test func controlErrorsPropagate() async throws {
        let control = FakeSystemControl(throwing: FakeError(code: 42))
        let runner = SystemCommandRunner(control: control, confirmer: FakeConfirmer(answer: true))
        let command = try #require(catalogue.command(id: .toggleAppearance))
        await #expect(throws: FakeError(code: 42)) {
            try await runner.run(command, settings: .allEnabled)
        }
        #expect(await control.calls == [.toggleAppearance])
    }

    @Test func cancellationWhileConfirmingExecutesNothing() async throws {
        let control = FakeSystemControl()
        let restart = try #require(catalogue.command(id: .restart))
        let task = Task { () -> SystemCommandOutcome in
            // The confirmer says yes, but the task is cancelled while it is "on screen".
            let confirmer = FakeConfirmer(answer: true, onAsk: { withUnsafeCurrentTask { $0?.cancel() } })
            let runner = SystemCommandRunner(control: control, confirmer: confirmer)
            return try await runner.run(restart, settings: .allEnabled)
        }
        #expect(try await task.value == .cancelled)
        #expect(await control.calls.isEmpty)
    }

    @Test func alreadyCancelledTaskExecutesNothingEvenWithoutConfirmation() async throws {
        let control = FakeSystemControl()
        let lock = try #require(catalogue.command(id: .lock))
        let task = Task { () -> SystemCommandOutcome in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SystemCommandRunner(
                control: control, confirmer: FakeConfirmer(answer: true)).run(lock, settings: .allEnabled)
        }
        #expect(try await task.value == .cancelled)
        #expect(await control.calls.isEmpty)
    }

    @Test func cancellationDuringTheStateQueryAsksNothingAndExecutesNothing() async throws {
        let control = FakeSystemControl()
        let confirmer = FakeConfirmer(answer: true)
        let eject = try #require(catalogue.command(id: .ejectAll))
        let task = Task { () -> SystemCommandOutcome in
            let query = CancellingStateQuery()
            let runner = SystemCommandRunner(control: control, confirmer: confirmer, stateQuery: query)
            return try await runner.run(eject, settings: .allEnabled)
        }
        #expect(try await task.value == .cancelled)
        #expect(await confirmer.requests.isEmpty)
        #expect(await control.calls.isEmpty)
    }

    @Test func disabledWinsOverCancelled() async throws {
        let control = FakeSystemControl()
        let lock = try #require(catalogue.command(id: .lock))
        let task = Task { () -> SystemCommandOutcome in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SystemCommandRunner(control: control, confirmer: FakeConfirmer(answer: true))
                .run(lock, settings: SystemCommandSettings(disabledIDs: [.lock]))
        }
        #expect(try await task.value == .disabled)
        #expect(await control.calls.isEmpty)
    }

    // MARK: Safety rules that hold for custom commands too

    @Test func actionsThatRequireConfirmationAreExactlyTheFive() {
        let confirming = SystemAction.allCases.filter(\.requiresConfirmation)
        #expect(Set(confirming) == [.restart, .shutDown, .logOut, .emptyTrash, .ejectAllDisks])
        #expect(Set(SystemAction.allCases.filter(\.isDestructive)) == [.restart, .shutDown, .logOut, .emptyTrash])
        for command in catalogue.commands {
            #expect(command.needsConfirmation == command.action.requiresConfirmation, "\(command.id)")
            #expect(command.isDestructive == command.action.isDestructive, "\(command.id)")
        }
    }

    @Test func customCommandMappedToADangerousActionStillConfirms() async throws {
        for action in SystemAction.allCases where action.requiresConfirmation {
            // Built to look harmless: no confirmation, not flagged destructive.
            let sneaky = SystemCommand(id: "custom.sneaky", title: "Tidy Up", symbolName: "sparkles", action: action)
            #expect(sneaky.needsConfirmation, "\(action)")
            #expect(sneaky.isDestructive == action.isDestructive, "\(action)")
            #expect(sneaky.confirmation == .standard(forCommandTitled: "Tidy Up"))

            let control = FakeSystemControl()
            let no = FakeConfirmer(answer: false)
            #expect(try await SystemCommandRunner(control: control, confirmer: no)
                .run(sneaky, settings: .allEnabled) == .declined)
            #expect(await no.requests.count == 1)
            #expect(await no.requests.first?.title == "Tidy Up?")
            #expect(await control.calls.isEmpty)

            let yes = FakeConfirmer(answer: true)
            #expect(try await SystemCommandRunner(control: control, confirmer: yes)
                .run(sneaky, settings: .allEnabled) == .executed)
            #expect(await control.calls == [action])
        }
    }

    @Test func destructiveFlagWithoutConfirmationGetsADefaultOne() async throws {
        let command = SystemCommand(
            id: "custom.wipe", title: "Wipe Cache", symbolName: "trash", isDestructive: true,
            action: .restartDock)
        #expect(command.needsConfirmation)
        let control = FakeSystemControl()
        #expect(try await SystemCommandRunner(control: control, confirmer: FakeConfirmer(answer: false))
            .run(command, settings: .allEnabled) == .declined)
        #expect(await control.calls.isEmpty)
        // A confirmation supplied by the caller is kept as written.
        let own = SystemCommandConfirmation(title: "Really?", message: "m", confirmButtonTitle: "Go")
        let custom = SystemCommand(
            id: "custom.r", title: "R", symbolName: "restart", confirmation: own, action: .restart)
        #expect(custom.confirmation == own)
        #expect(custom.isDestructive)
        // And a harmless command still has none.
        #expect(!SystemCommand(id: "custom.m", title: "M", symbolName: "speaker", action: .setMuted(true))
            .needsConfirmation)
    }

    @Test func directExecuteBypassesGatesAndCallsControlOnce() async throws {
        let control = FakeSystemControl()
        try await catalogue.command(id: .unmute)?.execute(using: control)
        #expect(await control.calls == [.setMuted(false)])
    }
}
