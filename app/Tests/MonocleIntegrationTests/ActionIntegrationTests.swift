import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleAI
@testable import MonocleActions
@testable import MonocleApps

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
    }

    func testAnApplicationRowHasOneOpenAndTheExtrasOfMonocleActions() throws {
        let app = try makeApp()
        let url = app.payload.fileURL!
        // Not running: the owner's two rows, then the extras.
        var list = h.actions(for: app)
        XCTAssertEqual(ids(list), ["open", "showInFinder", "getInfo", "copyBundleIdentifier", "copyPath"])
        assertWellFormed(list, "app")
        XCTAssertEqual(list[0].subtitle, app.title, "Open is MonocleApps' row, not the duplicate")

        // Running: Hide joins the middle, Quit and Force Quit close the list.
        h.actionHost.runningApplications = [url]
        list = h.actions(for: app)
        XCTAssertEqual(ids(list), ["open", "showInFinder", "hide", "getInfo", "copyBundleIdentifier", "copyPath", "quit", "forceQuit"])
        assertWellFormed(list, "running app")
        XCTAssertEqual(list.filter(\.needsConfirmation).map(\.id), ["forceQuit"])

        let context = ActionContext(item: app, query: "fix", host: h.actionHost)
        XCTAssertEqual(h.registrar.actions.defaultAction(for: context)?.perform(context), .dismiss)
        XCTAssertEqual(list.first { $0.id == "hide" }?.perform(context), .dismiss)
        XCTAssertEqual(list.first { $0.id == "forceQuit" }?.perform(context), .dismiss)
        XCTAssertEqual(h.actionHost.effects, [.open(url), .hide(url), .forceQuit(url)])
    }

    /// File rows do not exist yet (MonocleFiles is a stub), but their actions are registered:
    /// when rows of kind `.file` arrive, this is the list they get.
    func testAFileGetsOpenTheHandOffAndTrashLast() throws {
        let file = try makeFile()
        let url = file.payload.fileURL!
        let list = h.actions(for: file)
        assertWellFormed(list, "file")
        XCTAssertEqual(ids(list).prefix(8), ["open", "showInFinder", "openWith", "quickLook", "copyPath", "copyFile", "copyName", "getInfo"])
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
                     "quit", "quit ", "running s", "hide others", "restart", "empty trash", "new gem", "sleep", "eject"] {
            guard let top = h.top(text) else { XCTFail("nothing for \"\(text)\""); continue }
            assertWellFormed(h.actions(for: top, query: text), "\"\(text)\" → \(top.title)")
        }
        XCTAssertEqual(h.actionHost.effects, [], "building lists does nothing")
        XCTAssertEqual(h.appControl.calls, [])
        XCTAssertEqual(h.systemControl.actions, [])
    }

    /// Every row a typical query shows, not only the first, can be acted on.
    func testEveryRowOfAMixedListHasActions() {
        for text in ["s", "lock", "blue", "dis", "ch", "no", "hide", "sound"] {
            for row in h.rows(text) {
                assertWellFormed(h.actions(for: row.item, query: text), "\"\(text)\" → \(row.item.title) <\(row.item.kind)>")
            }
        }
    }
}
