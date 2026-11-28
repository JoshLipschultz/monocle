import XCTest
import AppKit
import MonocleCore
import MonocleTestSupport
import SystemCommandsKit
import SystemCommandsKitSystem   // for the error type only; nothing live is constructed here
@testable import MonocleSystemCommands

@MainActor
final class SystemCommandsModuleTests: XCTestCase {

    // MARK: Registration

    func testRegistersProviderKindActionsPaneAndService() async throws {
        let f = await Fixture(start: false)
        defer { f.remove() }
        XCTAssertTrue(SystemCommandsModule.isImplemented)
        XCTAssertEqual(f.registrar.providers.map(\.id), ["system"])
        XCTAssertEqual(f.registrar.kindRanks[.systemCommand], 4)
        XCTAssertGreaterThan(f.registrar.kindRanks[.systemCommand]!, QueryPipeline.standardKindRank[.app]!)
        XCTAssertEqual(f.registrar.settingsPanes.map(\.title), ["System Commands"])
        XCTAssertTrue(f.registrar.service(SystemCommandsService.self) === f.service)
        XCTAssertNil(f.registrar.ranker)
        XCTAssertTrue(f.registrar.menuCommands.isEmpty)
        // Registering reads and writes nothing; starting and stopping only reads.
        XCTAssertFalse(f.service.isLoaded)
        f.registrar.startAll(host: f.host)
        await f.provider.availabilityTask?.value
        f.registrar.stopAll()
        XCTAssertTrue(f.service.isLoaded)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.storage.url.path), [])
        XCTAssertTrue(f.control.actions.isEmpty)
        XCTAssertEqual(f.host.prewarmed.count, 16)
    }

    func testLockScreenRouteNeedsNoAccessibility() {
        XCTAssertEqual(SystemCommandsModule.lockStrategy, .privateLoginFramework)
        let plan = SystemMechanismPlan.plan(for: .lockScreen, lockStrategy: SystemCommandsModule.lockStrategy)
        XCTAssertEqual(plan.permissions, [])
        XCTAssertEqual(plan.steps, [.privateLockScreen])
    }

    // MARK: Matching and rows

    func testFindsCommandsByTitleAliasAndWord() async {
        let f = await Fixture()
        defer { f.remove() }
        XCTAssertEqual(f.titles(""), [])
        XCTAssertEqual(f.titles("rest").first, "Restart")
        XCTAssertEqual(Set(f.titles("rest")), ["Restart", "Restart Finder", "Restart Dock"])
        XCTAssertEqual(f.titles("reboot"), ["Restart"])
        XCTAssertEqual(f.titles("lock"), ["Lock Screen"])
        XCTAssertEqual(f.titles("dark"), ["Toggle Dark Mode"])
        XCTAssertEqual(f.titles("shut-down"), ["Shut Down"])
        XCTAssertEqual(f.titles("SLEEP ").first, "Sleep")
        XCTAssertEqual(f.titles("un").first, "Unmute", "a title match comes before an alias match")
        XCTAssertTrue(f.titles("un").contains("Eject All Disks"))
        // Stricter than subsequence matching: scattered letters and mid-word text find nothing.
        XCTAssertEqual(f.titles("rstrt"), [])
        XCTAssertEqual(f.titles("tart"), [])
        XCTAssertEqual(f.titles(String(repeating: "x", count: 500)), [])
    }

    func testRowsAreConsideredItems() async {
        let f = await Fixture()
        defer { f.remove() }
        let rows = f.pipeline().setQuery("empty")
        XCTAssertEqual(rows.count, 1)
        let item = rows[0].item
        XCTAssertEqual(item.id, ItemID(provider: "system", key: "system.empty-trash"))
        XCTAssertEqual(item.kind, .systemCommand)
        XCTAssertEqual(item.title, "Empty Trash")
        XCTAssertEqual(item.subtitle, "Permanently delete the items in the Trash")
        XCTAssertEqual(item.icon, .symbol("trash"))
        XCTAssertEqual(item.payload, .none)
        XCTAssertEqual(f.provider.item(for: item.id), item)
        XCTAssertNil(f.provider.item(for: ItemID(provider: "apps", key: "system.empty-trash")))
        XCTAssertEqual(f.provider.status.itemCount, 16)
        for entry in f.service.entries {
            XCTAssertNotEqual(entry.detail, "System Command", "\(entry.id) has no description")
        }
    }

    func testEverySymbolExistsOnThisSystem() async {
        let f = await Fixture()
        defer { f.remove() }
        for entry in f.service.entries {
            XCTAssertNotNil(NSImage(systemSymbolName: entry.symbolName, accessibilityDescription: nil),
                            "no SF Symbol named \(entry.symbolName) for \(entry.id)")
        }
        XCTAssertNotNil(NSImage(systemSymbolName: f.registrar.settingsPanes[0].symbol, accessibilityDescription: nil))
    }

    func testCandidateForLearnedItemHasTheSameScoreAsTheQuery() async {
        let f = await Fixture()
        defer { f.remove() }
        let row = f.pipeline().setQuery("mut").first { $0.item.title == "Mute" }!
        XCTAssertEqual(f.provider.candidate(for: row.item.id, query: Query(raw: "mut")), row)
        XCTAssertNil(f.provider.candidate(for: row.item.id, query: Query(raw: "zzz")))
    }

    // MARK: Ranking against applications

    func testSameTextScoreRanksBelowAnApplication() async {
        let f = await Fixture()
        defer { f.remove() }
        for systemFirst in [true, false] {
            let apps = FixtureProvider(id: "apps", kind: .app, names: ["Sleep", "Restart", "Mute"])
            let p = f.pipeline(with: [apps], systemFirst: systemFirst)
            for text in ["sl", "sleep", "rest", "restart", "mu", "mute"] {
                let rows = p.setQuery(text)
                let app = rows.firstIndex { $0.item.kind == .app }!
                let command = rows.firstIndex { $0.item.kind == .systemCommand }!
                XCTAssertEqual(rows[app].score, rows[command].score, "\(text): the scores are on one scale")
                XCTAssertLessThan(app, command, "\(text): the application comes first")
                XCTAssertEqual(rows[app].item.title, rows[command].item.title)
            }
        }
    }

    func testABetterTextMatchStillBeatsAnApplication() async {
        let f = await Fixture()
        defer { f.remove() }
        let apps = FixtureProvider(id: "apps", kind: .app, names: ["Clockwork"])
        let rows = f.pipeline(with: [apps]).setQuery("lock")
        XCTAssertEqual(rows.first?.item.title, "Lock Screen")
    }

    // MARK: Actions and confirmation

    func testConfirmingCommandsAskThroughCore() async {
        let f = await Fixture()
        defer { f.remove() }
        var confirming: Set<SystemCommandID> = []
        for command in f.service.catalogue.commands {
            let actions = f.registrar.actions.actions(for: f.item(command.id), query: "", host: f.actionHost)
            XCTAssertEqual(actions.map(\.id), ["system.run"])
            let action = actions[0]
            XCTAssertTrue(action.isDefault)
            XCTAssertEqual(action.title, command.title)
            XCTAssertEqual(action.needsConfirmation, command.needsConfirmation)
            XCTAssertEqual(action.confirmationMessage, command.confirmation?.title)
            XCTAssertEqual(action.confirmationDetail, command.confirmation?.message)
            XCTAssertEqual(action.confirmationButton, command.confirmation?.confirmButtonTitle)
            XCTAssertEqual(action.isDestructive, command.isDestructive)
            if action.needsConfirmation { confirming.insert(command.id) }
        }
        XCTAssertEqual(confirming, [.restart, .shutDown, .logOut, .emptyTrash, .ejectAll])
        XCTAssertEqual(f.defaultAction(.restart)?.confirmationMessage, "Restart this Mac?")
        XCTAssertEqual(f.defaultAction(.emptyTrash)?.confirmationMessage, "Empty the Trash?")
        XCTAssertEqual(f.defaultAction(.lock)?.needsConfirmation, false)
        XCTAssertTrue(f.control.actions.isEmpty, "building action lists runs nothing")
    }

    func testNoActionsForForeignItems() async {
        let f = await Fixture()
        defer { f.remove() }
        let foreign = Item(id: ItemID(provider: "other", key: "system.restart"), kind: .systemCommand, title: "Restart")
        XCTAssertTrue(f.registrar.actions.actions(for: foreign, query: "", host: f.actionHost).isEmpty)
        let unknown = Item(id: ItemID(provider: "system", key: "system.nope"), kind: .systemCommand, title: "Nope")
        XCTAssertTrue(f.registrar.actions.actions(for: unknown, query: "", host: f.actionHost).isEmpty)
    }

    func testRunningSendsExactlyTheCommandsActionToTheControl() async {
        let f = await Fixture()
        defer { f.remove() }
        let expected: [(SystemCommandID, SystemAction)] = [
            (.lock, .lockScreen), (.sleep, .sleep), (.mute, .setMuted(true)), (.unmute, .setMuted(false)),
            (.restart, .restart), (.emptyTrash, .emptyTrash), (.ejectAll, .ejectAllDisks),
        ]
        for (id, action) in expected {
            let before = f.control.actions.count
            let outcome = await f.run(id)
            XCTAssertEqual(outcome, .dismiss)
            XCTAssertEqual(Array(f.control.actions.dropFirst(before)), [action])
        }
        XCTAssertNil(f.service.lastFailure)
        XCTAssertTrue(f.actionHost.effects.isEmpty, "nothing goes through the action host")
    }

    func testTheRunnersConfirmationIsAnsweredOnlyForTheCommandTheLauncherAskedAbout() async {
        let yes = await ConfirmedByLauncher(commandID: .restart).confirm(Self.request(.restart))
        let other = await ConfirmedByLauncher(commandID: .restart).confirm(Self.request(.shutDown))
        let none = await ConfirmedByLauncher(commandID: nil).confirm(Self.request(.restart))
        XCTAssertTrue(yes)
        XCTAssertFalse(other)
        XCTAssertFalse(none)
    }

    /// The kit's request has no public initializer; get one from a runner with a capturing confirmer.
    private static func request(_ id: SystemCommandID) async -> SystemCommandConfirmationRequest {
        final class Capture: SystemCommandConfirming, @unchecked Sendable {
            var request: SystemCommandConfirmationRequest?
            func confirm(_ request: SystemCommandConfirmationRequest) async -> Bool { self.request = request; return false }
        }
        let capture = Capture()
        let runner = SystemCommandRunner(control: RecordingControl(), confirmer: capture)
        _ = try? await runner.run(SystemCommandCatalogue.standard.command(id: id)!, settings: .allEnabled)
        return capture.request!
    }

    func testAFailingControlIsReportedNotThrown() async {
        let f = await Fixture()
        defer { f.remove() }
        f.control.failNext(with: LiveSystemError.appleScript(number: -1743, message: "not allowed"))
        let outcome = await f.run(.screenSaver)
        XCTAssertEqual(outcome, .dismiss)
        XCTAssertEqual(f.control.actions, [.startScreenSaver])
        XCTAssertEqual(f.service.lastFailure,
                       "Screen Saver needs permission: allow Monocle under System Settings > Privacy & Security > Automation.")
        XCTAssertEqual(f.provider.status.message, f.service.lastFailure)
        XCTAssertEqual(f.registrar.settingsPanes[0].fields().first?.id, "lastFailure")
        // The next success clears it.
        _ = await f.run(.mute)
        XCTAssertNil(f.service.lastFailure)
    }

    func testFailureTextNeverNamesVolumes() {
        let command = SystemCommandCatalogue.standard.command(id: .ejectAll)!
        let text = SystemCommandText.failure(command, LiveSystemError.ejectFailed(volumes: ["FIXTURE-VOLUME", "OTHER"]))
        XCTAssertEqual(text, "2 disks could not be ejected. They may be in use.")
        XCTAssertEqual(SystemCommandText.failure(command, RecordingControl.Failure()), "Eject All Disks did not work.")
    }

    // MARK: Switches

    func testSwitchingACommandOffHidesItSavesItAndRefusesAStaleRow() async throws {
        let f = await Fixture()
        defer { f.remove() }
        XCTAssertTrue(f.host.indexChanges.isEmpty)
        f.service.setEnabled(false, for: .restartDock)
        XCTAssertEqual(f.host.indexChanges, ["system"])
        XCTAssertEqual(f.titles("dock"), [])
        XCTAssertEqual(f.titles("restart d"), [])
        XCTAssertNil(f.provider.item(for: ItemID(provider: "system", key: "system.restart-dock")))
        XCTAssertEqual(f.service.entries.filter { !$0.isEnabled }.map(\.id), [.restartDock])
        XCTAssertEqual(f.service.entries.count, 16, "the settings list still shows it")

        // Saved in the kit's file under the module's storage folder.
        let file = f.storage.moduleDirectory("SystemCommands").appendingPathComponent("system-commands.json")
        XCTAssertEqual(f.service.settingsFile, file)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        XCTAssertEqual(json?["disabled"] as? [String], ["system.restart-dock"])

        // A row still on screen says why and runs nothing.
        let outcome = await f.run(.restartDock)
        XCTAssertEqual(outcome, .failed("“Restart Dock” is turned off in Monocle’s settings"))
        XCTAssertTrue(f.control.actions.isEmpty)

        // A second launch on the same storage reads it back.
        let again = await Fixture(storage: f.storage)
        XCTAssertFalse(again.service.isEnabled(.restartDock))
        XCTAssertEqual(again.titles("dock"), [])
        again.service.setEnabled(true, for: .restartDock)
        XCTAssertEqual(again.titles("dock"), ["Restart Dock"])
        XCTAssertEqual(again.host.indexChanges, ["system"])
    }

    func testSettingsPaneHasOneSwitchPerCommand() async {
        let f = await Fixture()
        defer { f.remove() }
        let pane = f.registrar.settingsPanes[0]
        XCTAssertEqual(pane.id, "SystemCommands")
        let fields = pane.fields()
        XCTAssertEqual(fields.map(\.label), f.service.catalogue.commands.map(\.title))
        XCTAssertTrue(fields.allSatisfy { $0.kind == .toggle && $0.get() == .bool(true) })
        let restart = fields.first { $0.id == "system.restart" }!
        XCTAssertEqual(restart.help, "Quit all apps and restart this Mac. Asks before running.")
        restart.set(.bool(false))
        XCTAssertEqual(pane.fields().first { $0.id == "system.restart" }!.get(), .bool(false))
        XCTAssertFalse(f.titles("rest").contains("Restart"))
        restart.set(.string("nonsense"))
        XCTAssertFalse(f.service.isEnabled(.restart))
        restart.set(.bool(true))
        XCTAssertEqual(f.titles("rest").first, "Restart")
    }

    func testAnUnreadableSettingsFileIsLeftAlone() async throws {
        let storage = TemporaryStorage.make("monocle-systemcommands")
        defer { TemporaryStorage.remove(storage) }
        let dir = storage.moduleDirectory("SystemCommands")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("system-commands.json")
        let garbage = Data("{ not json".utf8)
        try garbage.write(to: file)

        let f = await Fixture(storage: storage)
        XCTAssertNotNil(f.service.settingsProblem)
        XCTAssertEqual(f.registrar.settingsPanes[0].fields().first?.id, "settingsProblem")
        XCTAssertEqual(f.titles("mute"), ["Mute"])
        f.service.setEnabled(false, for: .mute)
        XCTAssertEqual(f.titles("mute"), [], "the change holds for the session")
        XCTAssertEqual(try Data(contentsOf: file), garbage, "the file is not overwritten")
    }

    func testReindexReadsAHandEditedFile() async throws {
        let f = await Fixture()
        defer { f.remove() }
        let dir = f.storage.moduleDirectory("SystemCommands")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"disabled":["system.sleep"],"version":1}"#.utf8).write(to: dir.appendingPathComponent("system-commands.json"))
        XCTAssertEqual(f.titles("sleep").first, "Sleep")
        f.registrar.reindexAll()
        await f.provider.availabilityTask?.value
        XCTAssertEqual(f.titles("sleep"), ["Sleep Displays"])
        XCTAssertEqual(f.host.indexChanges, ["system"])
    }

    // MARK: Availability

    func testEjectIsHiddenWhenNothingCanBeEjected() async {
        let f = await Fixture(ejectable: false)
        defer { f.remove() }
        XCTAssertEqual(f.titles("eject"), [])
        XCTAssertEqual(f.provider.status.itemCount, 15)
        XCTAssertEqual(f.host.indexChanges, ["system"], "the first capture removed the row")
        let outcome = await f.run(.ejectAll)
        XCTAssertEqual(outcome, .failed("There are no disks to eject"))
        XCTAssertTrue(f.control.actions.isEmpty)
        XCTAssertTrue(f.service.entries.contains { $0.id == .ejectAll && $0.isEnabled }, "still listed in settings")
    }

    func testTheRequirementIsAskedAgainWhenTheCommandRuns() async {
        let f = await Fixture(ejectable: true)
        defer { f.remove() }
        XCTAssertEqual(f.titles("eject"), ["Eject All Disks"])
        f.state.satisfied = false                       // the disk went away after the snapshot
        let outcome = await f.run(.ejectAll)
        XCTAssertEqual(outcome, .dismiss)
        XCTAssertTrue(f.control.actions.isEmpty, "the runner asked afresh and did not call the control")
        XCTAssertEqual(f.service.lastFailure, "There are no disks to eject")
        XCTAssertEqual(f.titles("eject"), [], "and the snapshot was refreshed")
    }

    func testShowingTheLauncherRefreshesAStaleSnapshotAndTypingNeverDoes() async {
        let f = await Fixture(ejectable: true)
        defer { f.remove() }
        let callsAfterStart = f.state.calls
        f.provider.launcherDidShow()
        await f.provider.availabilityTask?.value
        XCTAssertEqual(f.state.calls, callsAfterStart, "a fresh snapshot is not asked for again")

        f.state.satisfied = false
        f.clock.advance(SystemCommandsProvider.availabilityMaxAge + 1)
        XCTAssertEqual(f.titles("eject"), ["Eject All Disks"], "a keystroke answers from the snapshot")
        XCTAssertEqual(f.titles("ejec"), ["Eject All Disks"])
        await f.provider.availabilityTask?.value
        XCTAssertEqual(f.state.calls, callsAfterStart, "and asks the machine nothing, however old the snapshot is")

        // The pipeline passes the launcher's cue on to every provider.
        f.pipeline().launcherDidShow()
        await f.provider.availabilityTask?.value
        XCTAssertEqual(f.state.calls, callsAfterStart + 1)
        XCTAssertEqual(f.host.indexChanges, ["system"])
        XCTAssertEqual(f.titles("eject"), [])
    }

    func testACommandFoundByAnotherNameScoresJustUnderATitleMatch() async {
        let f = await Fixture()
        defer { f.remove() }
        // "display" is another name of Sleep Displays; a row titled "Displays" (a settings pane, say)
        // matched as a prefix keeps the place above it, whatever the kind ranks are.
        let pane = FixtureProvider(id: "panes", kind: "pane", names: ["Displays"])
        let p = f.pipeline(with: [pane])
        p.kindRank["pane"] = 99
        let rows = p.setQuery("display")
        XCTAssertEqual(rows.map(\.item.title).prefix(2), ["Displays", "Sleep Displays"])
        XCTAssertEqual(rows[0].score - rows[1].score, 1)
        // Found by its title, a command still ties with a prefix match elsewhere.
        XCTAssertEqual(f.pipeline().setQuery("sleep").first?.score, ScoreScale.prefixMatch(queryLength: 5))
    }
}
