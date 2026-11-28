import XCTest
import MonocleCore
import MonocleTestSupport
import RunningAppsKit
@testable import MonocleRunningApps

/// Everything here runs on a fake running-app list and a recording control: no real app is
/// read, activated, hidden or quit, and the names are made up.
@MainActor
final class RunningAppsModuleTests: XCTestCase {
    private var storage: StorageRoot!
    private var registrar: ModuleRegistrar!
    private var source: FakeSource!
    private var control: FakeControl!
    private var provider: RunningAppsProvider!
    private var host: RecordingProviderHost!
    private var actionHost: RecordingActionHost!
    private var modelsMade = 0
    private var lastConfiguration: RunningAppsModel.Configuration?

    nonisolated private static func app(_ pid: Int32, _ name: String, id: String? = nil, policy: RunningApp.ActivationPolicy = .regular,
                            active: Bool = false, hidden: Bool = false, launched: TimeInterval) -> RunningApp {
        RunningApp(pid: pid, bundleID: id ?? "test.fixture.\(name.lowercased().replacingOccurrences(of: " ", with: ""))",
                   name: name, bundleURL: URL(fileURLWithPath: "/Fixture/Applications/\(name).app"),
                   activationPolicy: policy, isActive: active, isHidden: hidden,
                   launchDate: Date(timeIntervalSince1970: 1_700_000_000 + launched))
    }

    // MRU seed order: the active app, then newest launch first.
    private static let lantern = app(101, "Lantern", active: true, launched: 10)
    private static let saffron = app(102, "Saffron Notes", launched: 50)
    private static let quill = app(103, "Quill", hidden: true, launched: 40)
    private static let finder = app(104, "Finder", id: "com.apple.finder", launched: 30)
    private static let harbor = app(105, "Harbor Mail", launched: 20)
    private static let tray = app(106, "Tray Clock", policy: .accessory, launched: 15)
    private static let daemon = app(107, "Sync Daemon", policy: .prohibited, launched: 5)
    private static let launcherTwin = app(108, "Monocle Twin", id: "test.fixture.launcher", launched: 1)
    private static let standard = [lantern, saffron, quill, finder, harbor, tray, daemon, launcherTwin]

    override func setUp() async throws {
        storage = TemporaryStorage.make("monocle-runningapps")
        registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                    clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        source = FakeSource(Self.standard)
        control = FakeControl()
        host = RecordingProviderHost(storage: storage)
        actionHost = RecordingActionHost()
        modelsMade = 0
        let source = self.source!, control = self.control!
        provider = RunningAppsModule.register(in: registrar, launcherBundleID: "test.fixture.launcher",
                                              scheduleResync: { work in work() },
                                              makeModel: { [unowned self] configuration in
            self.modelsMade += 1
            self.lastConfiguration = configuration
            var c = configuration
            c.launcherPID = 9_999          // not the test process: nothing here is the real launcher
            return RunningAppsModel(source: source, control: control, configuration: c)
        })
    }

    override func tearDown() async throws {
        provider.stop()
        TemporaryStorage.remove(storage)
    }

    private func start() { registrar.startAll(host: host) }

    private func rows(_ raw: String) -> [Candidate] {
        let pipeline = QueryPipeline(providers: registrar.providers)
        pipeline.kindRank.merge(registrar.kindRanks) { _, new in new }
        return pipeline.setQuery(raw)
    }

    private func titles(_ raw: String) -> [String] { rows(raw).map(\.item.title) }

    private func item(_ title: String, in raw: String) throws -> Item {
        try XCTUnwrap(rows(raw).first { $0.item.title == title }?.item, "no row titled \(title) for \(raw)")
    }

    private func actions(_ title: String, typed raw: String) throws -> [MonocleCore.Action] {
        registrar.actions.actions(for: try item(title, in: raw), query: raw, host: actionHost)
    }

    private func run(_ action: MonocleCore.Action, _ title: String, typed raw: String) throws -> ActionOutcome {
        action.perform(ActionContext(item: try item(title, in: raw), query: raw, host: actionHost))
    }

    private func setOptions(_ edit: (inout RunningAppsOptions) -> Void) {
        var o = registrar.settings.settings.moduleSettings("RunningApps", as: RunningAppsOptions.self) ?? RunningAppsOptions()
        edit(&o)
        registrar.settings.update { $0.setModuleSettings("RunningApps", o) }
    }

    // MARK: Registration

    func testRegisterOnlyRegisters() throws {
        XCTAssertTrue(RunningAppsModule.isImplemented)
        XCTAssertEqual(registrar.providers.map(\.id), ["runningApps"])
        XCTAssertEqual(registrar.settingsPanes.map(\.title), ["Running Apps"])
        XCTAssertEqual(registrar.kindRanks[RunningAppsProvider.appKind], 0)
        XCTAssertNotNil(registrar.service(RunningAppsService.self))
        XCTAssertNil(registrar.ranker)
        // Nothing was read and nothing written: the model is made in start(host:).
        XCTAssertEqual(modelsMade, 0)
        XCTAssertEqual(source.readCount, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [])
        XCTAssertEqual(titles("running "), [], "before start there is nothing to list")
        XCTAssertFalse(provider.isRunning(bundleID: "test.fixture.quill"))

        start()
        XCTAssertEqual(modelsMade, 1)
        XCTAssertEqual(lastConfiguration?.launcherBundleID, "test.fixture.launcher")
        XCTAssertEqual(source.observerCount, 1)
        XCTAssertEqual(host.indexChanges, ["runningApps"])
        XCTAssertEqual(host.prewarmed.first, .fileIcon(path: "/Fixture/Applications/Lantern.app"))
        provider.stop()
        XCTAssertEqual(source.observerCount, 0)
        XCTAssertEqual(control.calls, [])
    }

    func testKeywordsNeedASpaceAndLetOthersAnswer() {
        XCTAssertEqual(provider.keywords.map(\.prefix), ["running", "quit", "switch"])
        XCTAssertTrue(provider.keywords.allSatisfy { $0.requiresSpace && !$0.title.isEmpty })
        // None is exclusive: a System Settings page is called Switch Control, a file may be
        // called "Running Log", and "quit smoking" is a web search. The rows are pinned instead.
        XCTAssertEqual(provider.keywords.map(\.exclusive), [false, false, false])
    }

    /// Under "switch" the others still answer the text as typed; the running apps stay on top.
    func testSwitchKeepsRunningAppsAboveWhatOthersAnswer() {
        start()
        let neighbour = FixtureProvider(id: "panes", kind: .text, names: ["Switch Control", "Switch Hub Manager"])
        let pipeline = QueryPipeline(providers: [neighbour] + registrar.providers)
        pipeline.kindRank.merge(registrar.kindRanks) { _, new in new }
        XCTAssertEqual(pipeline.setQuery("switch").map(\.item.title), ["Switch Control", "Switch Hub Manager"])
        XCTAssertEqual(pipeline.setQuery("switch ").map(\.item.title),
                       ["Saffron Notes", "Quill", "Finder", "Harbor Mail", "Lantern", "Switch Control", "Switch Hub Manager"],
                       "Return still goes to the previous app")
        XCTAssertEqual(pipeline.setQuery("switch hm").map(\.item.title), ["Harbor Mail", "Switch Hub Manager"],
                       "a running app found by two scattered letters is still above a title that starts with the whole text")
        XCTAssertEqual(pipeline.setQuery("switch con").map(\.item.title), ["Switch Control"])
        // "quit" and "running" behave alike: their rows are pinned, the others still answer.
        XCTAssertEqual(pipeline.setQuery("quit ").map(\.item.id.provider).filter { $0 != "runningApps" }, [])
        XCTAssertTrue(pipeline.setQuery("quit ").allSatisfy { $0.pin == PinLevel.answer })
    }

    /// Under "quit" Return quits, and the row says so; under the other keywords it does not.
    func testRowsUnderQuitSayThatReturnQuits() throws {
        start()
        XCTAssertEqual(try item("Lantern", in: "quit ").subtitle, "Return quits Lantern · Current app")
        XCTAssertEqual(try item("Quill", in: "quit ").subtitle, "Return quits Quill · Hidden")
        XCTAssertEqual(try item("Saffron Notes", in: "quit saf").subtitle, "Return quits Saffron Notes")
        XCTAssertEqual(try item("Saffron Notes", in: "running saf").subtitle, "Running")
        XCTAssertEqual(try item("Saffron Notes", in: "switch saf").subtitle, "Running")
        XCTAssertEqual(try item("Lantern", in: "running ").subtitle, "Current app")
        // The row is the same item under every keyword: same id, same actions.
        XCTAssertEqual(try item("Lantern", in: "quit ").id, try item("Lantern", in: "running ").id)
    }

    // MARK: Listing

    func testRunningListsMostRecentFirstThenCommands() {
        start()
        XCTAssertEqual(titles("running "),
                       ["Lantern", "Saffron Notes", "Quill", "Finder", "Harbor Mail", "Hide Others", "Quit All Other Apps"],
                       "apps most recently used first, then the commands, the harmless one first")
        let list = rows("running ")
        XCTAssertEqual(list[0].item.kind, RunningAppsProvider.appKind)
        XCTAssertEqual(list[0].item.subtitle, "Current app")
        XCTAssertEqual(list[1].item.subtitle, "Running")
        XCTAssertEqual(list[2].item.subtitle, "Hidden")
        XCTAssertEqual(list[0].item.icon, .fileIcon(path: "/Fixture/Applications/Lantern.app"))
        XCTAssertEqual(list[0].item.id, ItemID(provider: "runningApps", key: "test.fixture.lantern"))
        XCTAssertEqual(list[5].item.subtitle, "Hides 3 apps · Keeps Lantern")
        XCTAssertEqual(list[6].item.subtitle, "Quits 3 apps · Keeps Lantern and Finder")
        XCTAssertEqual(list[6].item.icon, .symbol("xmark.circle"))
        XCTAssertEqual(list[6].item.kind, RunningAppsProvider.commandKind)
    }

    func testNeverListsTheLauncherBackgroundProcessesOrByDefaultMenuBarApps() {
        start()
        let all = titles("running ")
        XCTAssertFalse(all.contains("Monocle Twin"))
        XCTAssertFalse(all.contains("Sync Daemon"))
        XCTAssertFalse(all.contains("Tray Clock"))
        setOptions { $0.includeMenuBarApps = true }
        XCTAssertTrue(titles("running ").contains("Tray Clock"))
        XCTAssertEqual(try item("Tray Clock", in: "running ").subtitle, "Menu bar app")
        XCTAssertFalse(titles("running ").contains("Sync Daemon"))
    }

    func testSwitchPutsThePreviousAppFirstAndOffersNoCommands() {
        start()
        XCTAssertEqual(titles("switch "), ["Saffron Notes", "Quill", "Finder", "Harbor Mail", "Lantern"])
    }

    func testQuitListsAppsAndQuitAll() {
        start()
        XCTAssertEqual(titles("quit "), ["Lantern", "Saffron Notes", "Quill", "Finder", "Harbor Mail", "Quit All Other Apps"])
    }

    func testTypingAfterTheKeywordFilters() {
        start()
        XCTAssertEqual(titles("quit saf"), ["Saffron Notes"])
        XCTAssertEqual(titles("switch hm"), ["Harbor Mail"])
        XCTAssertEqual(titles("quit all"), ["Quit All Other Apps"])
        XCTAssertEqual(titles("Running  HARBOR "), ["Harbor Mail"])
        XCTAssertEqual(titles("quit zzzz"), [])
        XCTAssertEqual(titles("switch others"), [], "switch offers no commands")
    }

    func testWithoutAKeywordOnlyTheCommandsAnswer() {
        start()
        XCTAssertEqual(titles("hide others"), ["Hide Others"])
        XCTAssertEqual(titles("quit all"), ["Quit All Other Apps"])
        XCTAssertEqual(titles("quit"), ["Quit All Other Apps"], "no space yet: the command shows what the keyword can do")
        XCTAssertEqual(titles("saffron"), [], "installed apps are the apps provider's rows")
        XCTAssertEqual(titles("q"), [])
        XCTAssertEqual(titles(""), [])
    }

    /// Without a keyword a command answers to the start of its own name and to nothing else:
    /// not to scattered letters ("the", "hot" and "her" used to find Hide Others, which runs
    /// unasked) and not to a later word.
    func testWithoutAKeywordACommandAnswersOnlyToTheStartOfItsName() {
        start()
        for text in ["the", "hot", "her", "ies", "tes", "ot", "al", "all", "others", "other apps", "apps", "ho", "qa"] {
            XCTAssertEqual(titles(text), [], text)
        }
        XCTAssertEqual(titles("hi"), ["Hide Others"])
        XCTAssertEqual(titles("Hide  o"), ["Hide Others"], "case and doubled spaces aside")
        XCTAssertEqual(titles("qu"), ["Quit All Other Apps"])
        XCTAssertEqual(titles("quit all other apps"), ["Quit All Other Apps"])
        XCTAssertEqual(titles("quit all other apps now"), [])
        // Under a keyword the user has asked for these rows: the looser matching stays.
        XCTAssertEqual(titles("running others").first, "Hide Others")
        XCTAssertEqual(titles("quit oth"), ["Quit All Other Apps"])
    }

    func testKeywordSilencesOtherProviders() {
        start()
        let neighbour = FixtureProvider(id: "apps", kind: .app, names: ["Quitter", "Saffron Notes"])
        let pipeline = QueryPipeline(providers: [neighbour] + registrar.providers)
        XCTAssertEqual(pipeline.setQuery("quit saf").map(\.item.id.provider), ["runningApps"])
        XCTAssertEqual(pipeline.setQuery("saf").map(\.item.id.provider), ["apps"])
        XCTAssertEqual(pipeline.keywordConflicts, [])
    }

    func testTwoInstancesOfOneAppGetDistinctStableIDs() {
        source.set(Self.standard + [Self.app(120, "Quill", launched: 2)])
        start()
        let ids = rows("running quill").filter { $0.item.kind == RunningAppsProvider.appKind }.map(\.item.id.key)
        XCTAssertEqual(Set(ids), ["test.fixture.quill", "test.fixture.quill#120"])
        XCTAssertEqual(provider.item(for: ItemID(provider: "runningApps", key: "test.fixture.quill"))?.title, "Quill")
        XCTAssertEqual(provider.item(for: ItemID(provider: "runningApps", key: "quitAllOthers"))?.title, "Quit All Other Apps")
        XCTAssertNil(provider.item(for: ItemID(provider: "runningApps", key: "test.fixture.gone")))
    }

    func testCandidateForALearnedItemKeepsItsScore() throws {
        start()
        let query = Query(raw: "quit saf", text: "saf", keyword: RunningAppsProvider.quitKeyword)
        let id = ItemID(provider: "runningApps", key: "test.fixture.saffronnotes")
        XCTAssertEqual(provider.candidate(for: id, query: query)?.score, rows("quit saf").first?.score)
        XCTAssertNil(provider.candidate(for: ItemID(provider: "runningApps", key: "test.fixture.quill"), query: query))
    }

    // MARK: Actions on one app

    func testActionListAndDefault() throws {
        start()
        let list = try actions("Saffron Notes", typed: "running ")
        XCTAssertEqual(list.map(\.title), ["Switch To", "Hide", "Show in Finder", "Quit", "Force Quit"],
                       "the two that end the app come last")
        XCTAssertEqual(list.filter(\.isDefault).map(\.id), ["switchTo"])
        XCTAssertEqual(list.filter(\.needsConfirmation).map(\.id), ["forceQuit"])
        XCTAssertEqual(list.filter(\.isDestructive).map(\.id), ["quit", "forceQuit"])
        XCTAssertEqual(list[4].confirmationMessage, "Do you want to force “Saffron Notes” to quit?", "the system's own wording")
        XCTAssertEqual(list[4].confirmationDetail, "You will lose any unsaved changes.")
        XCTAssertEqual(list[4].confirmationButton, "Force Quit")
        XCTAssertTrue(list.allSatisfy { $0.icon != .none })
        XCTAssertEqual(try actions("Quill", typed: "running ").map(\.title)[1], "Show", "a hidden app offers Show, not Hide")
        XCTAssertEqual(control.calls, [], "building a list touches nothing")
    }

    func testReturnSwitchesAndUnderQuitItQuits() throws {
        start()
        let switchTo = try XCTUnwrap(registrar.actions.defaultAction(for: try item("Saffron Notes", in: "switch saf"),
                                                                     query: "switch saf", host: actionHost))
        XCTAssertEqual(switchTo.id, "switchTo")
        XCTAssertEqual(try run(switchTo, "Saffron Notes", typed: "switch saf"), .dismiss)
        XCTAssertEqual(control.calls, [.init(op: .activate, pid: 102)])

        let quit = try XCTUnwrap(registrar.actions.defaultAction(for: try item("Harbor Mail", in: "quit har"),
                                                                 query: "quit har", host: actionHost))
        XCTAssertEqual(quit.id, "quit")
        XCTAssertFalse(quit.needsConfirmation, "a polite quit lets the app ask about unsaved work itself")
        XCTAssertEqual(try actions("Harbor Mail", typed: "quit har").map(\.title),
                       ["Quit", "Switch To", "Hide", "Show in Finder", "Force Quit"])
        XCTAssertEqual(try run(quit, "Harbor Mail", typed: "quit har"), .dismiss)
        XCTAssertEqual(control.calls.last, .init(op: .terminate, pid: 105))
        XCTAssertEqual(actionHost.effects, [], "the host is not asked to quit anything")
    }

    func testHideShowForceQuitAndShowInFinder() throws {
        start()
        func action(_ id: ActionID, _ title: String) throws -> MonocleCore.Action {
            try XCTUnwrap(try actions(title, typed: "running ").first { $0.id == id })
        }
        XCTAssertEqual(try run(action("hide", "Saffron Notes"), "Saffron Notes", typed: "running "), .dismiss)
        XCTAssertEqual(try run(action("unhide", "Quill"), "Quill", typed: "running "), .dismiss)
        XCTAssertEqual(try run(action("forceQuit", "Harbor Mail"), "Harbor Mail", typed: "running "), .dismiss)
        XCTAssertEqual(control.calls, [.init(op: .hide, pid: 102), .init(op: .unhide, pid: 103), .init(op: .forceTerminate, pid: 105)])
        XCTAssertEqual(try run(action(.showInFinder, "Quill"), "Quill", typed: "running "), .dismiss)
        XCTAssertEqual(actionHost.effects, [.reveal(URL(fileURLWithPath: "/Fixture/Applications/Quill.app"))])
    }

    func testAnAppThatQuitOrRefusesGivesAMessageNotACall() throws {
        start()
        let stale = try actions("Harbor Mail", typed: "running ")
        let row = try item("Harbor Mail", in: "running ")
        source.emit(.terminated(Self.harbor))
        let outcome = stale[0].perform(ActionContext(item: row, query: "running ", host: actionHost))
        XCTAssertEqual(outcome, .failed("“Harbor Mail” is no longer running"))
        // A list built after it quit refuses too.
        let late = registrar.actions.actions(for: row, query: "running ", host: actionHost)
        XCTAssertEqual(late[0].perform(ActionContext(item: row, query: "running ", host: actionHost)),
                       .failed("“Harbor Mail” is no longer running"))
        XCTAssertEqual(control.calls, [])

        control.setResult(.refused, for: 102)
        let quit = try XCTUnwrap(try actions("Saffron Notes", typed: "running ").first { $0.id == "quit" })
        XCTAssertEqual(try run(quit, "Saffron Notes", typed: "running "),
                       .failed("“Saffron Notes” did not accept the request to quit"))
        control.setResult(.notRunning, for: 103)
        let hide = try XCTUnwrap(try actions("Quill", typed: "running ").first { $0.id == "switchTo" })
        XCTAssertEqual(try run(hide, "Quill", typed: "running "), .failed("“Quill” is no longer running"))
    }

    // MARK: Commands

    func testQuitAllOthersAsksWithTheExactListAndSparesFinderLauncherAndExclusions() throws {
        setOptions { $0.keepRunning = [" TEST.fixture.Quill ", ""] }
        start()
        XCTAssertEqual(lastConfiguration?.userExcludedBundleIDs, ["TEST.fixture.Quill"])
        let row = try item("Quit All Other Apps", in: "quit all")
        XCTAssertEqual(row.subtitle, "Quits 2 apps · Keeps Lantern, Quill and Finder")
        let action = try XCTUnwrap(registrar.actions.defaultAction(for: row, query: "quit all", host: actionHost))
        XCTAssertTrue(action.isDefault)
        XCTAssertTrue(action.needsConfirmation)
        XCTAssertEqual(action.confirmationMessage, "Quit Saffron Notes and Harbor Mail?")
        XCTAssertEqual(action.confirmationDetail, "Lantern, Quill and Finder stay open.")
        XCTAssertEqual(action.confirmationButton, "Quit 2 Apps")
        XCTAssertTrue(action.isDestructive)
        XCTAssertEqual(control.calls, [], "asking touches nothing")

        // The plan was frozen when the question was built: an app launched since is left alone.
        source.emit(.launched(Self.app(130, "Latecomer", launched: 99)))
        XCTAssertEqual(action.perform(ActionContext(item: row, query: "quit all", host: actionHost)), .dismiss)
        XCTAssertEqual(control.calls, [.init(op: .terminate, pid: 102), .init(op: .terminate, pid: 105)])
    }

    func testQuitAllOthersWithNothingToQuitDoesNotAsk() throws {
        source.set([Self.lantern, Self.finder, Self.daemon])
        start()
        let row = try item("Quit All Other Apps", in: "quit ")
        XCTAssertEqual(row.subtitle, "No other apps to quit")
        let action = try XCTUnwrap(registrar.actions.defaultAction(for: row, query: "quit ", host: actionHost))
        XCTAssertFalse(action.needsConfirmation)
        XCTAssertEqual(action.perform(ActionContext(item: row, query: "quit ", host: actionHost)),
                       .failed("There are no other apps to quit"))
        XCTAssertEqual(control.calls, [])
    }

    func testQuitAllOthersReportsAppsThatRefused() throws {
        start()
        control.setResult(.refused, for: 105)
        let row = try item("Quit All Other Apps", in: "quit all")
        let action = try XCTUnwrap(registrar.actions.defaultAction(for: row, query: "quit all", host: actionHost))
        XCTAssertEqual(action.confirmationMessage, "Quit Saffron Notes, Quill and Harbor Mail?")
        XCTAssertEqual(action.confirmationDetail, "Lantern and Finder stay open.")
        XCTAssertEqual(action.perform(ActionContext(item: row, query: "quit all", host: actionHost)),
                       .failed("Harbor Mail could not be quit"))
        XCTAssertEqual(control.calls.map(\.pid), [102, 103, 105])
    }

    func testHideOthersHidesVisibleAppsWithoutAsking() throws {
        start()
        let row = try item("Hide Others", in: "hide others")
        let action = try XCTUnwrap(registrar.actions.defaultAction(for: row, query: "hide others", host: actionHost))
        XCTAssertFalse(action.needsConfirmation)
        XCTAssertEqual(action.perform(ActionContext(item: row, query: "hide others", host: actionHost)), .dismiss)
        // Not the app in use, not the one already hidden; Finder is hidden as the system command does.
        XCTAssertEqual(control.calls, [.init(op: .hide, pid: 102), .init(op: .hide, pid: 104), .init(op: .hide, pid: 105)])
    }

    func testListWording() {
        XCTAssertEqual(RunningAppsText.list([]), "")
        XCTAssertEqual(RunningAppsText.list(["A"]), "A")
        XCTAssertEqual(RunningAppsText.list(["A", "B"]), "A and B")
        XCTAssertEqual(RunningAppsText.list(["A", "B", "C", "D"]), "A, B, C and D")
        XCTAssertEqual(RunningAppsText.list(["A", "B", "C", "D", "E", "F"]), "A, B, C and 3 more")
        XCTAssertEqual(RunningAppsText.apps(1), "1 app")
    }

    // MARK: Changes

    func testEventsUpdateTheListTheServiceAndTheHost() async throws {
        start()
        let service = try XCTUnwrap(registrar.service(RunningAppsService.self))
        XCTAssertTrue(service.isRunning(bundleID: "TEST.fixture.Quill"))
        XCTAssertTrue(service.isRunning(bundleID: "test.fixture.syncdaemon"), "background processes count as running")
        XCTAssertTrue(service.isRunning(bundlePath: "/Fixture/Applications/Quill.app"))
        XCTAssertFalse(service.isRunning(bundleID: "test.fixture.newcomer"))
        let before = service.generation
        var heard = 0
        let token = service.addChangeListener { heard += 1 }

        let changed = expectation(description: "index change reaches the host on the main actor")
        host.onIndexChange = { _ in changed.fulfill() }
        let source = self.source!
        let newcomer = Self.app(140, "Newcomer", launched: 200)
        DispatchQueue.global().async { source.emit(.launched(newcomer)) }
        await fulfillment(of: [changed], timeout: 5)
        host.onIndexChange = nil

        XCTAssertEqual(heard, 1)
        XCTAssertGreaterThan(service.generation, before)
        XCTAssertTrue(service.isRunning(bundleID: "test.fixture.newcomer"))
        XCTAssertEqual(Array(titles("running ").prefix(2)), ["Lantern", "Newcomer"], "a new app sits just behind the one in use")

        // The list is right the moment the model changes, even before the hop to the main actor.
        service.removeChangeListener(token)
        source.emit(.activated(Self.harbor))
        XCTAssertEqual(titles("running ").first, "Harbor Mail")
        XCTAssertEqual(titles("switch ").first, "Lantern")
        XCTAssertEqual(heard, 1)
    }

    func testTypingAKeywordRefreshesTheListAtMostEveryFewSeconds() {
        start()
        XCTAssertEqual(source.readCount, 1)
        _ = rows("running ")
        XCTAssertEqual(provider.resyncCount, 0, "the list read at start is still fresh")
        host.clock = FixedClock(date: Date(timeIntervalSince1970: 1_800_000_010))
        source.set(Self.standard.filter { $0.pid != 105 })          // quit without an event
        _ = rows("running ")
        XCTAssertEqual(provider.resyncCount, 1)
        XCTAssertFalse(titles("running ").contains("Harbor Mail"))
        _ = rows("quit ")
        _ = rows("quit s")
        XCTAssertEqual(provider.resyncCount, 1, "not again within the interval, and never while filtering")
        provider.reindex()
        XCTAssertEqual(provider.resyncCount, 2)
        XCTAssertEqual(source.readCount, 3)
        // Showing the launcher is the usual cue; it follows the same interval.
        provider.launcherDidShow()
        XCTAssertEqual(provider.resyncCount, 2)
        host.clock = FixedClock(date: Date(timeIntervalSince1970: 1_800_000_020))
        provider.launcherDidShow()
        XCTAssertEqual(provider.resyncCount, 3)
        XCTAssertEqual(source.readCount, 4)
    }

    // MARK: Settings

    func testTurningTheModuleOffRemovesKeywordsAndRowsButKeepsTheIndicator() {
        start()
        setOptions { $0.enabled = false }
        XCTAssertEqual(provider.keywords.count, 0)
        XCTAssertEqual(host.keywordChanges, ["runningApps"])
        XCTAssertEqual(titles("hide others"), [])
        XCTAssertEqual(titles("running "), [])
        XCTAssertTrue(provider.isRunning(bundleID: "test.fixture.quill"))
        setOptions { $0.enabled = true }
        XCTAssertEqual(provider.keywords.count, 3)
        XCTAssertEqual(titles("hide others"), ["Hide Others"])
    }

    func testKeepRunningChangesApplyAtOnce() throws {
        start()
        XCTAssertEqual(try item("Quit All Other Apps", in: "quit ").subtitle, "Quits 3 apps · Keeps Lantern and Finder")
        let pane = try XCTUnwrap(registrar.settingsPanes.first)
        let fields = pane.fields()
        XCTAssertEqual(fields.map(\.id), ["enabled", "includeMenuBarApps", "keepRunning"])
        XCTAssertEqual(fields[2].kind, .applicationList, "chosen from the applications, kept by bundle identifier")
        fields[2].set(.array([.string("test.fixture.harbormail"), .string(" "), .string("TEST.FIXTURE.HARBORMAIL")]))
        XCTAssertEqual(pane.fields()[2].get(), .array([.string("test.fixture.harbormail")]))
        XCTAssertEqual(try item("Quit All Other Apps", in: "quit ").subtitle,
                       "Quits 2 apps · Keeps Lantern, Finder and Harbor Mail")
        fields[1].set(.bool(true))
        XCTAssertEqual(pane.fields()[1].get(), .bool(true))
        XCTAssertTrue(titles("running ").contains("Tray Clock"))
        fields[0].set(.bool(false))
        XCTAssertEqual(pane.fields()[0].get(), .bool(false))
    }

    func testOptionsDecodeTolerantly() throws {
        let decoded = try JSONDecoder().decode(RunningAppsOptions.self,
                                               from: Data(#"{"enabled":"yes","keepRunning":["a.b"," a.B ",""],"extra":1}"#.utf8))
        XCTAssertTrue(decoded.enabled)
        XCTAssertFalse(decoded.includeMenuBarApps)
        XCTAssertEqual(decoded.keepRunning, ["a.b"])
        XCTAssertEqual(try JSONDecoder().decode(RunningAppsOptions.self, from: Data("{}".utf8)), RunningAppsOptions())
    }
}
