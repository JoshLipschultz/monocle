import XCTest
import MonocleCore
import MonocleTestSupport
import ActionsKit
@testable import MonocleActions

/// Everything here acts on made-up items in a fresh temporary folder and on `RecordingActionHost`.
/// Nothing is opened, revealed, copied, trashed, quit or hidden for real.
@MainActor
final class ActionsModuleTests: XCTestCase {
    private typealias Effect = RecordingActionHost.Effect

    private var root: URL!
    private var host: RecordingActionHost!
    private let terminal = URL(fileURLWithPath: "/Fixture/Applications/FixtureTerm.app")

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("monocle-actions-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        host = RecordingActionHost()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Fixtures

    private func makeFile(_ name: String = "Fixture Notes.txt") throws -> Item {
        let url = root.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return Item(id: ItemID(provider: "files", key: url.path), kind: .file, title: name, subtitle: root.path,
                    icon: .fileIcon(path: url.path), payload: .file(url))
    }

    private func makeFolder(_ name: String = "Fixture Plans") throws -> Item {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return Item(id: ItemID(provider: "files", key: url.path), kind: .folder, title: name, subtitle: root.path,
                    icon: .fileIcon(path: url.path), payload: .file(url))
    }

    private func makeApp(_ name: String = "Fixture", bundleIdentifier: String? = "example.fixture.app") throws -> Item {
        let url = root.appendingPathComponent(name + ".app")
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        if let bundleIdentifier {
            let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": bundleIdentifier],
                                                           format: .xml, options: 0)
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
        }
        return Item(id: ItemID(provider: "apps", key: url.path), kind: .app, title: name, subtitle: root.path,
                    icon: .fileIcon(path: url.path), payload: .file(url))
    }

    private func url(_ item: Item) -> URL { item.payload.fileURL! }

    private func provider(terminal: Bool = true) -> ContextualActions {
        let app = self.terminal
        return ContextualActions(terminalApplication: { terminal ? app : nil }, home: root.path)
    }

    private func context(_ item: Item) -> ActionContext { ActionContext(item: item, query: "fix", host: host) }

    private func list(_ item: Item, _ provider: ContextualActions? = nil) -> [MonocleCore.Action] {
        (provider ?? self.provider()).actions(for: context(item))
    }

    private func ids(_ actions: [MonocleCore.Action]) -> [String] { actions.map(\.id.rawValue) }

    @discardableResult
    private func run(_ id: MonocleCore.ActionID, on item: Item, _ provider: ContextualActions? = nil,
                     file: StaticString = #filePath, line: UInt = #line) -> MonocleCore.ActionOutcome? {
        guard let action = list(item, provider).first(where: { $0.id == id }) else {
            XCTFail("no action \(id)", file: file, line: line)
            return nil
        }
        return action.perform(context(item))
    }

    /// What MonocleApps registers for `.app` (the test target cannot import it): same ids, Open the default.
    private func appsStandIn() -> ClosureActionProvider {
        ClosureActionProvider(context: { context in
            guard let url = context.item.payload.fileURL else { return [] }
            return [
                MonocleCore.Action(id: .open, title: "Open", subtitle: "from MonocleApps", isDefault: true) { ctx in
                    ctx.host.open(url)
                    return .dismiss
                },
                MonocleCore.Action(id: .showInFinder, title: "Show in Finder", subtitle: "from MonocleApps") { ctx in
                    ctx.host.reveal(url)
                    return .dismiss
                },
            ]
        })
    }

    private func registry(_ provider: ContextualActions) -> MonocleCore.ActionRegistry {
        let registry = MonocleCore.ActionRegistry()
        registry.register(appsStandIn(), for: [.app])
        registry.register(provider, for: [.file, .folder, .app])
        return registry
    }

    // MARK: Lists

    func testFileListIsTheKitCatalogueInOrderWithOpenAsDefault() throws {
        let actions = list(try makeFile())
        XCTAssertEqual(ids(actions), ["open", "showInFinder", "openWith", "quickLook", "copyPath", "copyFile", "copyName",
                                      "getInfo", "trash"])
        XCTAssertEqual(actions.map(\.title), ["Open", "Show in Finder", "Open With…", "Quick Look", "Copy Path", "Copy",
                                              "Copy Name", "Get Info", "Move to Trash"])
        XCTAssertEqual(actions.filter(\.isDefault).map(\.id), [.open])
        XCTAssertEqual(actions.filter(\.needsConfirmation).map(\.id.rawValue), ["trash"])
        for action in actions {
            guard case .symbol(let name) = action.icon else { return XCTFail("\(action.id) has no symbol") }
            XCTAssertFalse(name.isEmpty)
        }
    }

    func testFolderListAddsBrowseIntoAndOpenInTerminal() throws {
        let folder = try makeFolder()
        XCTAssertEqual(ids(list(folder)), ["open", "browseInto", "showInFinder", "openWith", "quickLook", "openInTerminal",
                                           "copyPath", "copyFile", "copyName", "getInfo", "trash"])
        XCTAssertEqual(list(folder).filter(\.isDefault).map(\.id), [.open])
        // No terminal application: the row is not offered.
        XCTAssertFalse(ids(list(folder, provider(terminal: false))).contains("openInTerminal"))
        // Claude Code hand-off belongs to another module.
        XCTAssertFalse(ids(list(folder)).contains("claudeCodeSession"))
    }

    func testPackageFolderIsNotBrowsed() throws {
        let package = try makeFolder("Fixture Library.app")   // a folder item that the Finder shows as one file
        XCTAssertFalse(ids(list(package)).contains("browseInto"))
        XCTAssertTrue(ids(list(package)).contains("open"))
    }

    func testSubtitlesSayWhatTheRowActsOn() throws {
        let folder = try makeFolder()
        let byID = Dictionary(uniqueKeysWithValues: list(folder).map { ($0.id.rawValue, $0.subtitle) })
        // What each row does; the item's own name is the list's header, not every subtitle.
        XCTAssertEqual(byID["open"], "Opens in Finder")
        XCTAssertEqual(byID["openWith"], "Choose an app")
        XCTAssertEqual(byID["quickLook"], "Shows a preview")
        XCTAssertEqual(byID["copyFile"], "Copies the folder, ready to paste in Finder")
        XCTAssertEqual(byID["copyName"], "Fixture Plans", "the name is what Copy Name copies")
        XCTAssertEqual(byID["getInfo"], "Opens Finder’s Info window")
        XCTAssertEqual(byID["showInFinder"], "~")
        XCTAssertEqual(byID["copyPath"], url(folder).path)
        XCTAssertEqual(byID["browseInto"], "~/Fixture Plans/")
        XCTAssertEqual(byID["openInTerminal"], "FixtureTerm")
        let app = try makeApp()
        XCTAssertEqual(list(app).first { $0.id == "copyBundleIdentifier" }?.subtitle, "example.fixture.app")
        // A file opens in its default application, as the host names it.
        let file = try makeFile()
        host.applicationsToOpen = [URL(fileURLWithPath: "/Fixtures/Applications/Fixture Editor.app")]
        XCTAssertEqual(list(file).first { $0.id == .open }?.subtitle, "Opens in Fixture Editor")
        XCTAssertEqual(list(file).first { $0.id == "copyFile" }?.subtitle, "Copies the file, ready to paste in Finder")
    }

    func testOtherKindsAndPayloadsGetNothing() throws {
        let file = try makeFile()
        let note = Item(id: ItemID(provider: "x", key: "1"), kind: .clipboard, title: "t", payload: .file(url(file)))
        let text = Item(id: ItemID(provider: "x", key: "2"), kind: .file, title: "t", payload: .text("t"))
        let web = Item(id: ItemID(provider: "x", key: "3"), kind: .file, title: "t", payload: .url(URL(string: "https://example.invalid/")!))
        XCTAssertTrue(list(note).isEmpty)
        XCTAssertTrue(list(text).isEmpty)
        XCTAssertTrue(list(web).isEmpty)
    }

    func testEveryCatalogueActionIsMappedOrDeliberatelyLeftOut() {
        let catalogue = StandardActions.fileActions + StandardActions.folderActions + StandardActions.appActions
        let unmapped = Set(catalogue.map(\.id)).subtracting(ContextualActions.supported)
        XCTAssertEqual(unmapped, [StandardActions.claudeCodeID])
    }

    // MARK: Apps: no duplicates of MonocleApps' rows, never the default

    func testAppListExtendsMonocleAppsWithoutDuplicates() throws {
        let app = try makeApp()
        let registry = registry(provider())
        let stopped = registry.actions(for: context(app))
        XCTAssertEqual(ids(stopped), ["open", "showInFinder", "getInfo", "copyBundleIdentifier", "copyPath"])
        XCTAssertEqual(stopped.map(\.subtitle).prefix(2), ["from MonocleApps", "from MonocleApps"], "the owner's rows are kept")
        XCTAssertEqual(stopped.filter(\.isDefault).map(\.id), [.open])
        XCTAssertEqual(stopped.first { $0.id == "getInfo" }?.title, "Get Info", "Finder's name for it, for apps as for files")
        XCTAssertEqual(stopped.first { $0.id == "copyPath" }?.icon, .symbol("link"), "its own symbol, not the Paste one nor Copy's")

        host.runningApplications = [url(app)]
        XCTAssertEqual(ids(registry.actions(for: context(app))),
                       ["open", "showInFinder", "hide", "getInfo", "copyBundleIdentifier", "copyPath", "quit", "forceQuit"])
        // On its own this module never claims Return for an app.
        XCTAssertTrue(list(app).allSatisfy { !$0.isDefault })
        // Return runs the owner's Open.
        XCTAssertEqual(registry.defaultAction(for: context(app))?.perform(context(app)), .dismiss)
        XCTAssertEqual(host.effects, [.open(url(app))])
    }

    func testRegisteredBeforeTheOwnerStillOneOpenAndItIsTheDefault() throws {
        let app = try makeApp()
        let registry = MonocleCore.ActionRegistry()
        registry.register(provider(), for: [.file, .folder, .app])
        registry.register(appsStandIn(), for: [.app])
        let actions = registry.actions(for: context(app))
        XCTAssertEqual(ids(actions).filter { $0 == "open" || $0 == "showInFinder" }, ["open", "showInFinder"])
        XCTAssertEqual(actions.first?.id, .open)
        XCTAssertEqual(actions.filter(\.isDefault).count, 1)
    }

    func testAppWithoutBundleIdentifierHasNoCopyIdentifier() throws {
        let app = try makeApp("Bare", bundleIdentifier: nil)
        XCTAssertEqual(ids(list(app)), ["open", "showInFinder", "getInfo", "copyPath"])
    }

    func testQuitIsListedOnlyWhileRunningAndGoesThroughTheHost() throws {
        let app = try makeApp()
        XCTAssertFalse(ids(list(app)).contains("quit"))
        host.runningApplications = [url(app)]
        let quit = try XCTUnwrap(list(app).first { $0.id == "quit" })
        XCTAssertFalse(quit.needsConfirmation, "the application asks about unsaved work itself")
        XCTAssertEqual(ids(list(app)).suffix(2), ["quit", "forceQuit"])
        XCTAssertEqual(quit.perform(context(app)), .dismiss)
        XCTAssertEqual(host.effects, [.quit(url(app))])
    }

    func testQuitOnAnAppThatStoppedMeanwhileSaysSo() throws {
        let app = try makeApp()
        host.runningApplications = [url(app)]
        let quit = try XCTUnwrap(list(app).first { $0.id == "quit" })
        host.runningApplications = []
        XCTAssertEqual(quit.perform(context(app)), .failed("Fixture is not running"))
        XCTAssertEqual(host.effects, [])
    }

    func testHideAndForceQuitAreListedWhileRunningAndGoThroughTheHost() throws {
        let app = try makeApp()
        XCTAssertFalse(ids(list(app)).contains("hide"))
        XCTAssertFalse(ids(list(app)).contains("forceQuit"))

        host.runningApplications = [url(app)]
        XCTAssertEqual(ids(list(app)),
                       ["open", "showInFinder", "hide", "getInfo", "copyBundleIdentifier", "copyPath", "quit", "forceQuit"])
        let force = try XCTUnwrap(list(app).first { $0.id == "forceQuit" })
        XCTAssertTrue(force.needsConfirmation)
        XCTAssertTrue(force.isDestructive)
        XCTAssertEqual(force.confirmationMessage, "Do you want to force “Fixture” to quit?", "the system's own wording")
        XCTAssertEqual(force.confirmationDetail, "You will lose any unsaved changes.")
        XCTAssertEqual(force.subtitle, "Unsaved changes are lost")
        XCTAssertEqual(list(app).first { $0.id == "quit" }?.subtitle, "Fixture may ask to save changes")
        XCTAssertEqual(force.confirmationButton, "Force Quit")
        XCTAssertEqual(force.perform(context(app)), .dismiss)
        XCTAssertEqual(run("hide", on: app), .dismiss)
        XCTAssertEqual(host.effects, [.forceQuit(url(app)), .hide(url(app))])
        let hide = try XCTUnwrap(list(app).first { $0.id == "hide" })
        XCTAssertFalse(hide.needsConfirmation)
        XCTAssertFalse(hide.isDestructive)

        // The app quit while the list was showing: a notice, and nothing is asked of the host.
        host.effects = []
        host.runningApplications = []
        XCTAssertEqual(force.perform(context(app)), .failed("Fixture is not running"))
        XCTAssertEqual(hide.perform(context(app)), .failed("Fixture is not running"))
        XCTAssertEqual(host.effects, [])
    }

    func testAppExtrasActThroughTheHost() throws {
        let app = try makeApp()
        XCTAssertEqual(run("getInfo", on: app), .dismiss)
        // Copying closes the launcher, as it does everywhere else in the app: that is the acknowledgement.
        XCTAssertEqual(run("copyBundleIdentifier", on: app), .dismiss)
        XCTAssertEqual(run("copyPath", on: app), .dismiss)
        XCTAssertEqual(host.effects, [.showInfo(url(app)), .copy("example.fixture.app"), .copy(url(app).path)])
    }

    // MARK: Files and folders: effects

    func testFileActionsCallTheHost() throws {
        let file = try makeFile()
        let u = url(file)
        XCTAssertEqual(run(.open, on: file), .dismiss)
        XCTAssertEqual(run(.showInFinder, on: file), .dismiss)
        // The preview opens beside the launcher, which stays open with the keyboard (SPEC 23).
        XCTAssertEqual(run("quickLook", on: file), .keepOpen)
        XCTAssertEqual(run("copyPath", on: file), .dismiss)
        XCTAssertEqual(run("copyFile", on: file), .dismiss)
        XCTAssertEqual(run("copyName", on: file), .dismiss)
        XCTAssertEqual(run("getInfo", on: file), .dismiss)
        XCTAssertEqual(host.effects, [.open(u), .reveal(u), .quickLook(u), .copy(u.path), .copyFile(u),
                                      .copy("Fixture Notes.txt"), .showInfo(u)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: u.path))
    }

    func testReturnOnAFileRunsOpenThroughTheRegistry() throws {
        let file = try makeFile()
        let registry = registry(provider())
        let action = try XCTUnwrap(registry.defaultAction(for: context(file)))
        XCTAssertEqual(action.id, .open)
        XCTAssertEqual(action.perform(context(file)), .dismiss)
        XCTAssertEqual(host.effects, [.open(url(file))])
    }

    func testMoveToTrashAsksFirstAndReportsFailure() throws {
        let file = try makeFile()
        let trash = try XCTUnwrap(list(file).first { $0.id == "trash" })
        XCTAssertTrue(trash.needsConfirmation)
        XCTAssertEqual(trash.confirmationMessage, "Move “Fixture Notes.txt” to the Trash?")
        XCTAssertEqual(trash.confirmationDetail, "You can put it back from the Trash in Finder.")
        XCTAssertEqual(trash.confirmationButton, "Move to Trash")
        XCTAssertTrue(trash.isDestructive)
        XCTAssertEqual(list(file).last?.id, "trash", "destructive actions stay at the end")

        XCTAssertEqual(trash.perform(context(file)), .dismiss)
        XCTAssertEqual(host.effects, [.trash(url(file))])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url(file).path), "the recording host moves nothing")

        host.trashSucceeds = false
        XCTAssertEqual(trash.perform(context(file)), .failed("“Fixture Notes.txt” could not be moved to the Trash"))
    }

    func testLockedFileOffersNoTrash() throws {
        let file = try makeFile()
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url(file).path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url(file).path) }
        XCTAssertFalse(ids(list(file)).contains("trash"))
        XCTAssertTrue(ids(list(file)).contains("copyFile"))
    }

    func testOpenWithListsTheHostsApplicationsDefaultFirst() throws {
        let file = try makeFile()
        let first = URL(fileURLWithPath: "/Fixture/Applications/Alpha Editor.app")
        let second = URL(fileURLWithPath: "/Fixture/Applications/Beta Viewer.app")
        host.applicationsToOpen = [first, second, URL(fileURLWithPath: "/Fixture/Applications/Alpha Editor.app/")]

        guard case .showActions(let title, let choices)? = run("openWith", on: file) else { return XCTFail("expected a list") }
        XCTAssertEqual(title, "Open “Fixture Notes.txt” with")
        XCTAssertEqual(choices.map(\.title), ["Alpha Editor", "Beta Viewer"], "the same application twice is one row")
        XCTAssertEqual(choices.map(\.subtitle), ["Default", ""])
        XCTAssertEqual(choices.map(\.id.rawValue), ["openWith:" + first.path, "openWith:" + second.path])
        XCTAssertEqual(choices.map(\.icon), [.fileIcon(path: first.path), .fileIcon(path: second.path)])
        XCTAssertEqual(host.effects, [], "listing opens nothing")

        XCTAssertEqual(choices[1].perform(context(file)), .dismiss)
        XCTAssertEqual(host.effects, [.openWith(url(file), application: second)])
    }

    /// Tab on a file (a list to show): the other applications are rows of their own, after the
    /// actions, and Open With… goes. Return's lookup (not listing) pays nothing for them.
    func testTabOnAFileListsTheOtherApplicationsInline() throws {
        let file = try makeFile()
        let first = URL(fileURLWithPath: "/Fixture/Applications/Alpha Editor.app")
        let second = URL(fileURLWithPath: "/Fixture/Applications/Beta Viewer.app")
        host.applicationsToOpen = [first, second]
        let shown = provider().actions(for: ActionContext(item: file, query: "fix", host: host, listing: true))
        XCTAssertFalse(ids(shown).contains("openWith"), "the apps are in the list itself")
        XCTAssertEqual(shown.last?.title, "Open with Beta Viewer")
        XCTAssertFalse(shown.contains { $0.title == "Open with Alpha Editor" }, "the default is Open's own row")
        XCTAssertEqual(shown.first?.id, .open, "Return still opens")
        XCTAssertEqual(shown.last?.perform(context(file)), .dismiss)
        XCTAssertEqual(host.effects, [.openWith(url(file), application: second)])

        XCTAssertTrue(ids(list(file)).contains("openWith"), "not listing: unchanged")
        host.applicationsToOpen = [first]
        let onlyDefault = provider().actions(for: ActionContext(item: file, query: "fix", host: host, listing: true))
        XCTAssertTrue(ids(onlyDefault).contains("openWith"), "no other app: the row stays and says so when run")
        let folder = try makeFolder()
        XCTAssertTrue(ids(provider().actions(for: ActionContext(item: folder, query: "", host: host, listing: true))).contains("openWith"),
                      "folders keep Open With…")
    }

    /// Only the rows whose Return opens a further list (Open With…) or goes into the item (Browse
    /// Into) say so, and the row draws them with a submenu chevron (SPEC 19).
    func testOnlyRowsThatOpenAListSayTheyDo() throws {
        XCTAssertEqual(list(try makeFile()).filter(\.opensList).map(\.id.rawValue), ["openWith"])
        XCTAssertEqual(list(try makeFolder()).filter(\.opensList).map(\.id.rawValue), ["browseInto", "openWith"])
    }

    func testOpenWithWithoutApplicationsFails() throws {
        let file = try makeFile()
        XCTAssertEqual(run("openWith", on: file), .failed("No application can open “Fixture Notes.txt”"))
        XCTAssertEqual(host.effects, [])
    }

    func testBrowseIntoSetsTheBrowseQueryAndIsNotAPick() throws {
        let folder = try makeFolder()
        let browse = try XCTUnwrap(list(folder).first { $0.id == "browseInto" })
        XCTAssertFalse(browse.countsAsPick)
        XCTAssertEqual(browse.perform(context(folder)), .setQuery("~/Fixture Plans/"))
        XCTAssertEqual(host.effects, [])
        XCTAssertTrue(list(folder).filter { $0.id != "browseInto" }.allSatisfy(\.countsAsPick))

        // Outside the home folder the text is the absolute path, as BrowseQuery defines it.
        let elsewhere = ContextualActions(home: "/Fixture/Home")
        let outcome = elsewhere.actions(for: context(folder)).first { $0.id == "browseInto" }?.perform(context(folder))
        XCTAssertEqual(outcome, .setQuery(BrowseQuery.text(forFolder: url(folder).path, home: "/Fixture/Home")))
    }

    func testOpenInTerminalHandsTheFolderToTheTerminalApplication() throws {
        let folder = try makeFolder()
        XCTAssertEqual(run("openInTerminal", on: folder), .dismiss)
        XCTAssertEqual(host.effects, [.openWith(url(folder), application: terminal)])
    }

    // MARK: Items that are gone

    func testMissingFileKeepsOpenAsDefaultAndSaysWhatIsWrong() throws {
        let file = try makeFile()
        try FileManager.default.removeItem(at: url(file))
        let actions = list(file)
        XCTAssertEqual(ids(actions), ["open", "copyPath", "copyName"])
        XCTAssertEqual(actions.filter(\.isDefault).map(\.id), [.open], "Return must not fall through to Copy Path")
        XCTAssertEqual(actions[0].perform(context(file)), .failed("“Fixture Notes.txt” is no longer there"))
        XCTAssertEqual(actions[1].perform(context(file)), .dismiss)
        XCTAssertEqual(host.effects, [.copy(url(file).path)])
    }

    func testItemRemovedBetweenListingAndRunningDoesNothing() throws {
        let folder = try makeFolder()
        let actions = list(folder)
        try FileManager.default.removeItem(at: url(folder))
        for id in ["open", "showInFinder", "openWith", "quickLook", "copyFile", "getInfo", "trash", "browseInto", "openInTerminal"] {
            let action = try XCTUnwrap(actions.first { $0.id.rawValue == id })
            XCTAssertEqual(action.perform(context(folder)), .failed("“Fixture Plans” is no longer there"), id)
        }
        XCTAssertEqual(host.effects, [])
    }

    func testItemThatComesBackOpensAgain() throws {
        let file = try makeFile()
        try FileManager.default.removeItem(at: url(file))
        let open = try XCTUnwrap(list(file).first)
        try Data("x".utf8).write(to: url(file))
        XCTAssertEqual(open.perform(context(file)), .dismiss)
        XCTAssertEqual(host.effects, [.open(url(file))])
    }

    // MARK: The module

    func testModuleRegistersActionsForFilesFoldersAndApps() throws {
        let storage = TemporaryStorage.make("monocle-actions")
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                        clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        registrar.register(modules: [ActionsModule.self])
        XCTAssertTrue(ActionsModule.isImplemented)
        XCTAssertEqual(registrar.registeredModules, ["Actions"])
        XCTAssertTrue(registrar.providers.isEmpty)
        XCTAssertNil(registrar.ranker)
        XCTAssertTrue(registrar.menuCommands.isEmpty)

        let file = try makeFile()
        XCTAssertEqual(ids(registrar.actions.actions(for: context(file))),
                       ["open", "showInFinder", "filing.moveTo", "filing.copyTo", "filing.aliasIn",
                        "openWith", "quickLook", "copyPath", "copyFile", "copyName", "getInfo", "trash"])
        XCTAssertEqual(registrar.actions.defaultAction(for: context(file))?.id, .open)

        let app = try makeApp()
        host.runningApplications = [url(app)]
        XCTAssertEqual(ids(registrar.actions.actions(for: context(app))),
                       ["open", "showInFinder", "hide", "getInfo", "copyBundleIdentifier", "copyPath", "quit", "forceQuit"])
        XCTAssertEqual(host.effects, [])
    }

    func testSettingsPaneEditsTheTerminalApplication() throws {
        let storage = TemporaryStorage.make("monocle-actions")
        defer { TemporaryStorage.remove(storage) }
        let store = SettingsStore(storage: storage)
        let registrar = ModuleRegistrar(storage: storage, settings: store,
                                        clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        registrar.register(modules: [ActionsModule.self])
        XCTAssertEqual(registrar.settingsPanes.map(\.id), ["Actions"])
        XCTAssertEqual(registrar.settingsPanes[0].title, "Open in Terminal")
        // The one setting is about folder rows: until there is a file index the page is empty
        // (and the settings window leaves an empty page out).
        XCTAssertTrue(registrar.settingsPanes[0].fields().isEmpty)
        registrar.provide(IndexStatusSource.self, FixtureIndex())
        let field = try XCTUnwrap(registrar.settingsPanes[0].fields().first)
        XCTAssertEqual(field.get().stringValue, "", "Terminal itself is \"none chosen\", so the placeholder says what is used")
        XCTAssertEqual(field.kind, .application(placeholder: ActionsModule.Options.defaultTerminal),
                       "chosen with an open panel, not typed as a path; the default is shown as itself")

        field.set(.string("  /Fixture/Applications/FixtureTerm.app "))
        XCTAssertEqual(store.settings.moduleSettings("Actions", as: ActionsModule.Options.self)?.terminalApplication,
                       "/Fixture/Applications/FixtureTerm.app")
        XCTAssertEqual(field.get().stringValue, "/Fixture/Applications/FixtureTerm.app")
        field.set(.string(""))
        XCTAssertEqual(field.get().stringValue, "")
        XCTAssertEqual(store.settings.moduleSettings("Actions", as: ActionsModule.Options.self)?.terminalApplication,
                       ActionsModule.Options.defaultTerminal)
    }

    /// A file index that exists and holds nothing.
    @MainActor private final class FixtureIndex: IndexStatusSource {
        var indexFolders: [IndexFolderStatus] { [] }
        func rescan() {}
        var onChange: (@MainActor () -> Void)?
    }

    func testTerminalResolution() throws {
        typealias Options = ActionsModule.Options
        let custom = "/Fixture/Applications/FixtureTerm.app"
        XCTAssertEqual(Options(terminalApplication: custom).resolvedTerminal { _ in true }?.path, custom)
        // The chosen one is not installed: Terminal stands in.
        XCTAssertEqual(Options(terminalApplication: custom).resolvedTerminal { $0 == Options.defaultTerminal }?.path,
                       Options.defaultTerminal)
        XCTAssertNil(Options(terminalApplication: custom).resolvedTerminal { _ in false })
        XCTAssertEqual(Options(terminalApplication: "").resolvedTerminal { _ in true }?.path, Options.defaultTerminal)
        // Tolerant decoding: an empty or odd object takes the default.
        XCTAssertEqual(try JSONDecoder().decode(Options.self, from: Data("{}".utf8)), Options())
        XCTAssertEqual(try JSONDecoder().decode(Options.self, from: Data(#"{"terminalApplication": 7}"#.utf8)), Options())
    }
}
