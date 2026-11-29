import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleAI
@testable import MonocleActions
@testable import MonocleApps
@testable import MonocleCalc
@testable import MonocleEmoji
@testable import MonocleRunningApps
@testable import MonocleSettingsPanes

/// The Tab list with every module's actions registered: one default, no id twice, the
/// destructive ones last whoever added them. Everything acts on made-up items in the test's
/// temporary folder and lands in `RecordingActionHost`.
@MainActor
final class ActionIntegrationTests: XCTestCase {
    private var h: AppHarness!
    private var folder: URL!

    override func setUp() async throws {
        h = await AppHarness()
        folder = h.storage.url.appendingPathComponent("Fixture Things", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { h.remove(); h = nil }

    private func makeApp(_ name: String = "Fixture Player") throws -> Item {
        let url = folder.appendingPathComponent("\(name).app", isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleName": name, "CFBundleIdentifier": "example.fixture.player", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
        return Item(id: ItemID(provider: AppsProvider.providerID, key: url.path), kind: .app, title: name,
                    icon: .fileIcon(path: url.path), payload: .file(url))
    }

    private func makeFile(_ name: String = "Fixture Notes.txt") throws -> Item {
        let url = folder.appendingPathComponent(name)
        try Data("made up".utf8).write(to: url)
        return Item(id: ItemID(provider: "files", key: url.path), kind: .file, title: name, icon: .fileIcon(path: url.path), payload: .file(url))
    }

    private func makeFolder(_ name: String = "Fixture Plans") throws -> Item {
        let url = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return Item(id: ItemID(provider: "files", key: url.path), kind: .folder, title: name, icon: .fileIcon(path: url.path), payload: .file(url))
    }

    private func ids(_ actions: [MonocleCore.Action]) -> [String] { actions.map(\.id.rawValue) }

    /// What every action list must satisfy.
    private func assertWellFormed(_ actions: [MonocleCore.Action], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(actions.isEmpty, "\(what): no actions, so Return does nothing", file: file, line: line)
        XCTAssertEqual(Set(actions.map(\.id)).count, actions.count, "\(what): an action id twice: \(ids(actions))", file: file, line: line)
        XCTAssertEqual(actions.filter(\.isDefault).count, 1, "\(what): exactly one default: \(ids(actions))", file: file, line: line)
        XCTAssertEqual(actions.first?.isDefault, true, "\(what): the default is first", file: file, line: line)
        XCTAssertTrue(actions.allSatisfy { !$0.title.isEmpty && $0.icon != .none }, "\(what): a row without a title or an icon", file: file, line: line)
        // After the default, nothing harmless sits under a destructive action.
        let rest = actions.dropFirst().map(\.isDestructive)
        XCTAssertEqual(rest, rest.sorted { !$0 && $1 }, "\(what): destructive actions are last: \(ids(actions))", file: file, line: line)
        for a in actions where a.needsConfirmation {
            // (Asking does not imply destructive: Eject All Disks asks and loses nothing.)
            XCTAssertNotNil(a.confirmationMessage, "\(what): \(a.id) asks without a question of its own", file: file, line: line)
            XCTAssertNotNil(a.confirmationButton, "\(what): \(a.id) asks without naming its button", file: file, line: line)
        }
        for a in actions where a.losesData {
            XCTAssertTrue(a.needsConfirmation && a.isDestructive, "\(what): \(a.id) loses data without asking, or is not marked destructive",
                          file: file, line: line)
            XCTAssertFalse((a.confirmationDetail ?? "").isEmpty, "\(what): \(a.id) does not say what is lost", file: file, line: line)
        }
    }

    func testAnApplicationRowHasOneOpenAndTheExtrasOfMonocleActions() throws {
        let app = try makeApp()
        let url = app.payload.fileURL!
        // Not running: the owner's two rows, then the extras.
        var list = h.actions(for: app)
        XCTAssertEqual(ids(list), ["open", "showInFinder", "getInfo", "copyBundleIdentifier", "copyPath", "assignAbbreviation"])
        assertWellFormed(list, "app")
        XCTAssertEqual(list[0].subtitle, app.title, "Open is MonocleApps' row, not the duplicate")

        // Running: Hide joins the middle, Quit and Force Quit close the list.
        h.actionHost.runningApplications = [url]
        list = h.actions(for: app)
        XCTAssertEqual(ids(list), ["open", "showInFinder", "hide", "getInfo", "copyBundleIdentifier", "copyPath", "assignAbbreviation", "quit", "forceQuit"])
        assertWellFormed(list, "running app")
        XCTAssertEqual(list.filter(\.needsConfirmation).map(\.id), ["forceQuit"])

        let context = ActionContext(item: app, query: "fix", host: h.actionHost)
        XCTAssertEqual(h.registrar.actions.defaultAction(for: context)?.perform(context), .dismiss)
        XCTAssertEqual(list.first { $0.id == "hide" }?.perform(context), .dismiss)
        XCTAssertEqual(list.first { $0.id == "forceQuit" }?.perform(context), .dismiss)
        XCTAssertEqual(h.actionHost.effects, [.open(url), .hide(url), .forceQuit(url)])
    }

    /// The list a file row gets: MonocleActions' (it owns the kind), then MonocleAI's hand-off,
    /// then Forget when there is something to forget, with Move to Trash last of all.
    func testAFileGetsOpenTheHandOffAndTrashLast() throws {
        let file = try makeFile()
        let url = file.payload.fileURL!
        let list = h.actions(for: file)
        assertWellFormed(list, "file")
        XCTAssertEqual(ids(list).prefix(11), ["open", "showInFinder", "filing.moveTo", "filing.copyTo", "filing.aliasIn",
                                              "openWith", "quickLook", "copyPath", "copyFile", "copyName", "getInfo"])
        XCTAssertEqual(list.last?.id, "trash", "Move to Trash stays last although MonocleAI registered after MonocleActions")
        let claude = list.filter { $0.title == "Send to Claude" }
        XCTAssertEqual(claude.count, 1)
        XCTAssertFalse(claude[0].isDefault)
        XCTAssertFalse(list.contains { $0.title == "Open in Claude Code" }, "folders only")

        let trash = list.last!
        XCTAssertTrue(trash.needsConfirmation)
        XCTAssertEqual(trash.confirmationMessage, "Move “Fixture Notes.txt” to the Trash?")
        XCTAssertEqual(trash.confirmationDetail, "You can put it back from the Trash in Finder.")
        XCTAssertEqual(trash.confirmationButton, "Move to Trash")

        let context = ActionContext(item: file, query: "fix", host: h.actionHost)
        XCTAssertEqual(h.registrar.actions.defaultAction(for: context)?.id, .open, "Return opens")
        XCTAssertEqual(list[0].perform(context), .dismiss)
        XCTAssertEqual(claude[0].perform(context), .dismiss)
        XCTAssertEqual(h.actionHost.effects.first, .open(url))
        guard case .openURL(let link)? = h.actionHost.effects.last else { return XCTFail("the hand-off is a link") }
        XCTAssertEqual(link.scheme, "claude")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the recording host does nothing")
    }

    func testAFolderAlsoGetsBrowseTerminalAndClaudeCode() throws {
        let item = try makeFolder()
        let list = h.actions(for: item)
        assertWellFormed(list, "folder")
        XCTAssertEqual(list.first?.id, .open)
        XCTAssertEqual(list.last?.id, "trash")
        let titles = list.map(\.title)
        for expected in ["Browse Into", "Show in Finder", "Open in Terminal", "Send to Claude", "Open in Claude Code", "Move to Trash"] {
            XCTAssertTrue(titles.contains(expected), "\(expected) is missing from \(titles)")
        }
        let browse = list.first { $0.title == "Browse Into" }!
        guard case .setQuery(let text) = browse.perform(ActionContext(item: item, query: "fix", host: h.actionHost)) else {
            return XCTFail("Browse Into changes the query")
        }
        XCTAssertTrue(text.hasSuffix("/Fixture Plans/"), text)
        XCTAssertEqual(h.actionHost.effects, [])
    }

    /// Whatever a typical query puts on row 0, Return has exactly one meaning for it.
    func testTheTopRowOfEveryTypicalQueryHasAWellFormedActionList() {
        for text in ["saf", "2+2", "100 usd in eur", "bluetooth", "lock screen", ":smile", ":command", "ask why is the sky blue?",
                     "quit", "quit ", "running s", "hide others", "restart", "empty trash", "new gem", "sleep", "eject",
                     "budget", "garden", "~/Projects/", "w cats", "w ", "example.com", "zzzzqq", "clip ", "clip", "clear clip", "école"] {
            guard let top = h.top(text) else { XCTFail("nothing for \"\(text)\""); continue }
            assertWellFormed(h.actions(for: top, query: text), "\"\(text)\" → \(top.title)")
        }
        XCTAssertEqual(h.actionHost.effects, [], "building lists does nothing")
        XCTAssertEqual(h.appControl.calls, [])
        XCTAssertEqual(h.systemControl.actions, [])
    }

    /// Every row a typical query shows, not only the first, can be acted on.
    func testEveryRowOfAMixedListHasActions() {
        for text in ["s", "lock", "blue", "dis", "ch", "no", "hide", "sound", "b", "bud", "plan", "~/Documents/", "w cats", "g", "a",
                     "example.com", "clip ", "clip", "why is the sky blue?"] {
            for row in h.rows(text) {
                assertWellFormed(h.actions(for: row.item, query: text), "\"\(text)\" → \(row.item.title) <\(row.item.kind)>")
            }
        }
    }

    // MARK: One wording for one thing

    /// Force Quit asks the same question whichever row it was reached from: an application row
    /// (MonocleActions) or a running-app row (MonocleRunningApps). The system's own words.
    func testForceQuitAsksTheSameQuestionFromBothRows() throws {
        let app = try makeApp("Slack")
        h.actionHost.runningApplications = [try XCTUnwrap(app.payload.fileURL)]
        let fromAppRow = try XCTUnwrap(h.actions(for: app).first { $0.title == "Force Quit" })
        let running = try XCTUnwrap(h.rows("running sl").first { $0.item.title == "Slack" }).item
        let fromRunningRow = try XCTUnwrap(h.actions(for: running, query: "running sl").first { $0.title == "Force Quit" })
        XCTAssertEqual(fromAppRow.confirmationMessage, "Do you want to force “Slack” to quit?")
        XCTAssertEqual(fromAppRow.confirmationMessage, fromRunningRow.confirmationMessage)
        XCTAssertEqual(fromAppRow.confirmationDetail, "You will lose any unsaved changes.")
        XCTAssertEqual(fromAppRow.confirmationDetail, fromRunningRow.confirmationDetail)
        XCTAssertEqual(fromAppRow.confirmationButton, fromRunningRow.confirmationButton)
        XCTAssertEqual(fromAppRow.subtitle, fromRunningRow.subtitle)
        XCTAssertTrue(fromAppRow.losesData && fromRunningRow.losesData, "unsaved changes are gone: the critical alert, from both rows")
        // Quit and Hide say the same thing from both rows too.
        for title in ["Quit", "Hide"] {
            XCTAssertEqual(h.actions(for: app).first { $0.title == title }?.subtitle,
                           h.actions(for: running, query: "running sl").first { $0.title == title }?.subtitle, title)
        }
    }

    /// The critical alert is for what cannot be got back, and only for that: of every action the
    /// launcher can list, exactly Force Quit, Empty Trash and Clear Clipboard History say so.
    /// Restart, Shut Down, Log Out, Quit All Other Apps, Eject All Disks and Move to Trash ask in
    /// the ordinary style, as the system's own dialogs do.
    func testOnlyActsThatLoseDataForGoodGetTheCriticalAlert() throws {
        var critical = Set<String>(), ordinary = Set<String>()
        func note(_ item: Item, _ query: String = "") {
            for action in h.actions(for: item, query: query) where action.needsConfirmation {
                if action.losesData { critical.insert(action.title) } else { ordinary.insert(action.title) }
            }
        }
        let app = try makeApp("Slack")
        h.actionHost.runningApplications = [try XCTUnwrap(app.payload.fileURL)]
        note(app)
        note(try makeFile())
        note(try makeFolder())
        for text in ["running ", "quit ", "quit", "restart", "shut down", "log out", "empty trash", "eject", "relaunch", "hidden files",
                     "clear clipboard", "clip ", "s", "budget", "w cats"] {
            for row in h.rows(text) { note(row.item, text) }
        }
        XCTAssertEqual(critical, ["Force Quit", "Empty Trash", "Clear Clipboard History"])
        for title in ["Restart", "Shut Down", "Log Out", "Quit All Other Apps", "Move to Trash", "Eject All Disks"] {
            XCTAssertTrue(ordinary.contains(title), "\(title) asks in the ordinary style; asked: \(ordinary.sorted())")
        }
    }

    /// Show in Finder names the folder that will open, the home folder as "~", in every module.
    func testShowInFinderNamesTheEnclosingFolderEverywhere() throws {
        let home = "/Fixtures/Home"
        XCTAssertEqual(AppActions.enclosingFolder(of: URL(fileURLWithPath: "\(home)/Applications/Solar.app"), home: home), "~/Applications")
        XCTAssertEqual(AppActions.enclosingFolder(of: URL(fileURLWithPath: "/Fixtures/Applications/Solar.app"), home: home), "/Fixtures/Applications")
        XCTAssertEqual(RunningAppsText.abbreviated("\(home)/Applications", home: home), "~/Applications")
        XCTAssertEqual(RunningAppsText.abbreviated(home, home: home), "~")
        // As listed: an installed application, a running app and a file agree on the form.
        let installed = try XCTUnwrap(h.top("solar"))
        XCTAssertEqual(h.actions(for: installed).first { $0.id == .showInFinder }?.subtitle, "/Fixtures/Applications")
        let running = try XCTUnwrap(h.rows("running sl").first).item
        XCTAssertEqual(h.actions(for: running, query: "running sl").first { $0.id == .showInFinder }?.subtitle, "/Fixtures/Applications")
        let file = try makeFile()
        let shown = try XCTUnwrap(h.actions(for: file).first { $0.id == .showInFinder }?.subtitle)
        XCTAssertFalse(shown.hasSuffix(file.title), "the folder, not the file: \(shown)")
    }

    /// Every action that copies closes the launcher (the panel closing is the acknowledgement),
    /// has the Copy symbol unless it has a better one of its own, and names what it copies.
    func testCopyActionsBehaveAlikeAcrossModules() throws {
        var copies: [(String, MonocleCore.Action, Item, String)] = []
        func collect(_ item: Item, _ query: String = "") {
            // Copy to… files a copy into a folder (a list, then a notice), not onto the clipboard.
            for action in h.actions(for: item, query: query) where action.title.hasPrefix("Copy") && action.id != FileFiling.copyToID {
                copies.append((item.title, action, item, query))
            }
        }
        collect(try makeApp())
        collect(try makeFile())
        collect(try XCTUnwrap(h.top("2+2")), "2+2")
        collect(try XCTUnwrap(h.top("5 km in miles")), "5 km in miles")
        collect(try XCTUnwrap(h.top(":rocket")), ":rocket")
        collect(try XCTUnwrap(h.top("bluetooth")), "bluetooth")
        collect(try XCTUnwrap(h.top("ask why is the sky blue?")), "ask why is the sky blue?")
        collect(try XCTUnwrap(h.top("w cats")), "w cats")
        collect(try XCTUnwrap(h.top("example.com")), "example.com")
        collect(try XCTUnwrap(h.top("clip meet")), "clip meet")
        collect(try XCTUnwrap(h.top("budget")), "budget")
        collect(try XCTUnwrap(h.top("garden")), "garden")
        XCTAssertGreaterThanOrEqual(copies.count, 20)
        XCTAssertFalse(copies.contains { $0.1.title == "Copy to Clipboard" }, "every copy action names its object")
        for (row, action, item, query) in copies {
            let before = h.actionHost.effects.count
            XCTAssertEqual(action.perform(ActionContext(item: item, query: query, host: h.actionHost)), .dismiss, "\(row): \(action.title)")
            XCTAssertEqual(h.actionHost.effects.count, before + 1, "\(row): \(action.title) copies one thing")
            XCTAssertNotEqual(action.icon, .symbol("doc.on.clipboard"), "\(row): \(action.title) shows the Paste glyph")
        }
        // The name an emoji's Copy Name shows is the name it copies.
        let rocket = try XCTUnwrap(h.top(":rocket"))
        let copyName = try XCTUnwrap(h.actions(for: rocket, query: ":rocket").first { $0.title == "Copy Name" })
        _ = copyName.perform(ActionContext(item: rocket, query: ":rocket", host: h.actionHost))
        XCTAssertEqual(h.actionHost.effects.last, .copy(copyName.subtitle))
    }

    /// The information window is called Get Info for an application as for a file.
    func testGetInfoHasOneName() throws {
        XCTAssertTrue(h.actions(for: try makeApp()).contains { $0.title == "Get Info" })
        XCTAssertTrue(h.actions(for: try makeFile()).contains { $0.title == "Get Info" })
        XCTAssertFalse(h.actions(for: try makeApp()).contains { $0.title == "Show Info" })
    }
}
