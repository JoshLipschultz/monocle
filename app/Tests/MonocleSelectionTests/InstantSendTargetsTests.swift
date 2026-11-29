import XCTest
import MonocleCore
import MonocleTestSupport
import SelectionKit
@testable import MonocleSelection
@testable import MonocleUI

/// Stands in for the kinds' owners (MonocleApps, MonocleActions): Open as the default for apps,
/// files and folders, plus one more action each, so the tests can see what Instant Send replaces
/// and what it leaves alone.
@MainActor
final class OwnerActions: ActionProvider {
    func actions(for context: ActionContext) -> [Action] {
        guard let url = context.item.payload.fileURL else { return [] }
        return [Action(id: .open, title: "Open", icon: .symbol("arrow.up.forward.app"), isDefault: true) { ctx in
                    ctx.host.open(url)
                    return .dismiss
                },
                Action(id: "reveal", title: "Show in Finder", icon: .symbol("folder")) { ctx in
                    ctx.host.reveal(url)
                    return .dismiss
                }]
    }
}

/// The ordinary rows Instant Send can send to: apps and folders, over the real engine.
@MainActor
final class DestinationRows: Provider {
    let id: ProviderID = "fixture"
    var rows: [Item]
    private var engine: MatchEngine
    private var hits: [Hit] = []
    init(_ rows: [Item]) {
        self.rows = rows
        engine = MatchEngine(config: .apps, names: rows.map(\.title))
    }
    func query(_ query: Query, into results: inout [Candidate]) {
        _ = engine.query(query.text, into: &hits)
        for h in hits { results.append(Candidate(item: rows[h.id], score: h.score)) }
    }
    func item(for id: ItemID) -> Item? { rows.first { $0.id == id } }

    static func app(_ url: URL) -> Item {
        Item(id: ItemID(provider: "fixture", key: url.path), kind: .app, title: url.deletingPathExtension().lastPathComponent,
             icon: .fileIcon(path: url.path), payload: .file(url))
    }
    static func folder(_ url: URL) -> Item {
        Item(id: ItemID(provider: "fixture", key: url.path), kind: .folder, title: url.lastPathComponent,
             icon: .fileIcon(path: url.path), payload: .file(url))
    }
}

/// The two routes to a destination, in a registry built as the app builds it: the send hook
/// (`SubjectTargets`) for result rows, and the subject's own list after the owners' actions.
@MainActor
final class InstantSendTargetsTests: XCTestCase {
    private var storage: StorageRoot!
    private var registrar: ModuleRegistrar!
    private var send: InstantSend!
    private var live: LauncherSubject?
    private let host = RecordingActionHost()
    /// The files filed through the host, as (operation, item names, folder).
    private var filed: [(FilingOperation, [String], URL)] {
        host.effects.compactMap { if case .file(let op, let items, let folder) = $0 { return (op, items.map(\.name), folder) }; return nil }
    }
    private let folders = FixedFolders([Fixture.desk, Fixture.projects, Fixture.invoices])

    override func setUp() async throws {
        storage = TemporaryStorage.make()
        registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        InstantSendModule.register(in: registrar, environment: makeEnvironment(folders: folders))
        registrar.add(actions: OwnerActions(), for: [.app, .file, .folder])
        InstantSendTargetsModule.register(in: registrar)
        send = try XCTUnwrap(registrar.service(InstantSend.self))
        send.session.liveSubject = { [unowned self] in self.live }
        host.applicationsToOpen = [Fixture.viewer, Fixture.reader, Fixture.claude]
    }

    override func tearDown() async throws {
        TemporaryStorage.remove(storage)
    }

    /// Makes `files` (or `text`) the live subject, as a hold would.
    @discardableResult
    private func pickUp(_ files: [URL] = [], text: String? = nil) -> LauncherSubject {
        let item: SelectedItem = text.map { .text($0) } ?? .files(files)
        let classified = InstantSendSubjects.classify(item, isDirectory: { $0.hasDirectoryPath })
        let made = InstantSendSubjects.make(item: item, displayTitle: item.displayTitle(), symbolName: item.symbolName,
                                            files: classified, hold: 7)!
        send.session.begin(made.subject, made.contents)
        live = made.subject
        return made.subject
    }

    private func defaultAction(_ item: Item) -> Action? { registrar.actions.defaultAction(for: item, query: "", host: host) }
    private func list(_ item: Item) -> [Action] { registrar.actions.actions(for: item, query: "", host: host) }
    /// What the launcher runs on Return while `live` is its subject: the send hook's answer.
    private func send(to item: Item, subject: LauncherSubject? = nil) -> Action? {
        guard let subject = subject ?? live else { return nil }
        return registrar.actions.sendAction(subject: subject.item, to: ActionContext(item: item, query: "", host: host))
    }
    private func run(_ action: Action?, on item: Item) -> ActionOutcome? {
        action?.perform(ActionContext(item: item, query: "", host: host))
    }

    // MARK: Return on a result row (the send hook)

    func testWithNoSubjectAnAppRowOpensAsAlways() {
        let app = DestinationRows.app(Fixture.viewer)
        XCTAssertEqual(defaultAction(app)?.title, "Open")
        _ = run(defaultAction(app), on: app)
        XCTAssertEqual(host.effects, [.open(Fixture.viewer)])
    }

    func testReturnOnAnAppOpensTheSubjectWithIt() {
        pickUp([Fixture.report])
        let app = DestinationRows.app(Fixture.viewer)
        let action = send(to: app)
        XCTAssertEqual(action?.title, "Open \u{201C}Report.pdf\u{201D} with Sample Viewer")
        XCTAssertEqual(action?.countsAsPick, true, "sending to Preview after typing \"pre\" teaches \"pre\", as opening it would")
        XCTAssertEqual(run(action, on: app), .dismiss)
        XCTAssertEqual(host.effects, [.openWith(Fixture.report, application: Fixture.viewer)])
        // The hook is separate from the row's own actions: its Open and list are untouched.
        XCTAssertEqual(defaultAction(app)?.title, "Open")
        XCTAssertEqual(list(app).map(\.title), ["Open", "Show in Finder"])
    }

    func testOnceTheLauncherDropsTheSubjectNothingIsSent() {
        let subject = pickUp([Fixture.report])
        live = nil                                    // Escape: the launcher dropped it
        let app = DestinationRows.app(Fixture.viewer)
        XCTAssertNil(send(to: app, subject: subject), "nothing of the dropped subject is sent")
        XCTAssertEqual(defaultAction(app)?.title, "Open")
    }

    func testReturnOnClaudeHandsTheFilesToCowork() throws {
        pickUp([Fixture.report, Fixture.photos])
        let claude = DestinationRows.app(Fixture.claude)
        let action = try XCTUnwrap(send(to: claude))
        XCTAssertEqual(action.title, "Send to Claude")
        XCTAssertEqual(run(action, on: claude), .dismiss)
        XCTAssertEqual(host.effects,
                       [.openURL(URL(string: "claude://cowork/new?file=%2FFixtures%2FDesk%2FReport.pdf&folder=%2FFixtures%2FDesk%2FPhotos")!)])
    }

    func testReturnOnClaudeAsksAboutSelectedText() throws {
        pickUp(text: "what is a monocle")
        let claude = DestinationRows.app(Fixture.claude)
        let action = try XCTUnwrap(send(to: claude))
        XCTAssertEqual(action.title, "Ask Claude")
        _ = run(action, on: claude)
        XCTAssertEqual(host.effects, [.openURL(URL(string: "claude://claude.ai/new?q=what%20is%20a%20monocle")!)])
    }

    /// The AI module's Claude rows ("New Claude Chat") are Claude too; Gemini's are not targets.
    func testAClaudeRowOfTheAIModuleGetsTheSubject() throws {
        pickUp(text: "what is a monocle")
        let row = Item(id: ItemID(provider: "ai", key: "handoff.claude.newchat"), kind: "ai.command", title: "New Claude Chat")
        _ = run(try XCTUnwrap(send(to: row)), on: row)
        XCTAssertEqual(host.effects, [.openURL(URL(string: "claude://claude.ai/new?q=what%20is%20a%20monocle")!)])
        XCTAssertNil(send(to: Item(id: ItemID(provider: "ai", key: "handoff.gemini.newchat"), kind: "ai.command", title: "New Gemini Chat")))
    }

    /// "w" ↩ with selected text searches Wikipedia for it (SPEC 20).
    func testSelectedTextSentToAnEngineRowSearchesIt() throws {
        pickUp(text: "monocle history")
        let engineRow = Item(id: ItemID(provider: "webSearch", key: "engine:wikipedia"), kind: .webSearch, title: "Wikipedia",
                             subtitle: "Search Wikipedia", scopeEntry: ScopeEntry(provider: "webSearch", keyword: "w"))
        let action = try XCTUnwrap(send(to: engineRow))
        XCTAssertEqual(action.title, "Search Wikipedia for the text")
        XCTAssertEqual(run(action, on: engineRow), .dismiss)
        XCTAssertEqual(host.effects, [.openURL(URL(string: "https://en.wikipedia.org/w/index.php?search=monocle%20history")!)])
        // Files are not searched for; an engine the table does not have is no target.
        pickUp([Fixture.report])
        XCTAssertNil(send(to: engineRow))
        pickUp(text: "x")
        XCTAssertNil(send(to: Item(id: ItemID(provider: "webSearch", key: "engine:ebay"), kind: .webSearch, title: "eBay",
                                   scopeEntry: ScopeEntry(provider: "webSearch", keyword: "ebay"))))
    }

    /// The rows the pipeline ranks first while text is held (`queryTargets`, SPEC 20): exactly the
    /// ones Return sends the text to as a query, so the top row never answers "can't be sent".
    func testQueryTargetsAreTheRowsThatTakeTheTextAsAQuery() throws {
        let subject = pickUp(text: "monocle history")
        let takes = try XCTUnwrap(registrar.actions.queryTargets(for: subject.item))
        let wikipedia = Item(id: ItemID(provider: "webSearch", key: "engine:wikipedia"), kind: .webSearch, title: "Wikipedia",
                             scopeEntry: ScopeEntry(provider: "webSearch", keyword: "W"))
        let claudeApp = DestinationRows.app(Fixture.claude)
        let newChat = Item(id: ItemID(provider: "ai", key: "handoff.claude.newchat"), kind: "ai.command", title: "New Claude Chat")
        for row in [wikipedia, claudeApp, newChat] {
            XCTAssertTrue(takes(row), row.title)
            XCTAssertNotNil(send(to: row), "\(row.title) is ranked first, so Return must send to it")
        }
        let rejected: [Item] = [
            DestinationRows.app(Fixture.viewer),                                       // cannot take text
            Item(id: ItemID(provider: "webSearch", key: "engine:ebay"), kind: .webSearch, title: "eBay",
                 scopeEntry: ScopeEntry(provider: "webSearch", keyword: "ebay")),       // not in the table
            Item(id: ItemID(provider: "webSearch", key: "fallback:w"), kind: .webSearch, title: "Search Wikipedia for \u{201C}w\u{201D}",
                 scopeEntry: ScopeEntry(provider: "webSearch", keyword: "w", text: "w")), // searches what was typed
            Item(id: ItemID(provider: "ai", key: "handoff.claude.ask"), kind: SubjectTargets.askKind, title: "Ask Claude: w",
                 payload: .text("w")),                                                 // stands for what was typed
            Item(id: ItemID(provider: "ai", key: "handoff.gemini.newchat"), kind: "ai.command", title: "New Gemini Chat"),
            DestinationRows.folder(Fixture.projects),
        ]
        for row in rejected { XCTAssertFalse(takes(row), row.title) }
    }

    func testFilesAreNoQueryForAnyRow() {
        let subject = pickUp([Fixture.report])
        XCTAssertNil(registrar.actions.queryTargets(for: subject.item), "a file subject leaves the ranking as it is")
    }

    func testTextIsNotSentToAnOrdinaryApp() {
        pickUp(text: "hello")
        XCTAssertNil(send(to: DestinationRows.app(Fixture.viewer)))
    }

    func testReturnOnAFolderMovesCopiesOrMakesAnAliasAfterAConfirmation() throws {
        pickUp([Fixture.report])
        let folder = DestinationRows.folder(Fixture.projects)
        let action = try XCTUnwrap(send(to: folder))
        XCTAssertEqual(action.title, "Move or Copy \u{201C}Report.pdf\u{201D} Here")
        guard case .showActions(let title, let choices)? = run(action, on: folder) else { return XCTFail("a choice first") }
        XCTAssertEqual(title, "\u{201C}Report.pdf\u{201D} to \u{201C}Projects\u{201D}")
        XCTAssertEqual(choices.map(\.title), ["Move to \u{201C}Projects\u{201D}", "Copy to \u{201C}Projects\u{201D}",
                                              "Make Alias in \u{201C}Projects\u{201D}"])
        XCTAssertTrue(choices.allSatisfy(\.needsConfirmation), "nothing moves without the alert")
        XCTAssertEqual(choices[0].confirmationMessage, "Move \u{201C}Report.pdf\u{201D} to \u{201C}Projects\u{201D}?")
        XCTAssertEqual(choices[0].confirmationDetail, "It will no longer be in \u{201C}Desk\u{201D}.")
        XCTAssertEqual(choices[0].confirmationButton, "Move")
        XCTAssertEqual(choices[2].confirmationMessage, "Make an alias of \u{201C}Report.pdf\u{201D} in \u{201C}Projects\u{201D}?")
        XCTAssertTrue(filed.isEmpty, "choosing the folder moved nothing")
        guard case .notice(let moved)? = run(choices[0], on: folder) else { return XCTFail("a notice") }
        XCTAssertEqual(moved.message, "Moved to Projects")
        XCTAssertEqual(moved.undo?.title, "Undo Move")
        _ = run(choices[1], on: folder)
        _ = run(choices[2], on: folder)
        XCTAssertEqual(filed.map(\.0), [.move, .copy, .alias])
        XCTAssertEqual(filed.map(\.1), [["Report.pdf"], ["Report.pdf"], ["Report.pdf alias"]])
        XCTAssertEqual(Set(filed.map(\.2)), [Fixture.projects])
    }

    func testCommandOptionReturnOnAFolderFilesAtOnce() throws {
        pickUp([Fixture.report])
        let folder = DestinationRows.folder(Fixture.projects)
        for (modifiers, operation) in [(ActionModifiers.command, FilingOperation.move), (.option, .copy), ([.command, .option], .alias)] {
            let context = ActionContext(item: folder, query: "", host: host, modifiers: modifiers)
            let action = try XCTUnwrap(registrar.actions.sendAction(subject: try XCTUnwrap(live).item, to: context))
            guard case .notice(let notice) = action.perform(context) else { return XCTFail("filed at once, no list") }
            XCTAssertEqual(notice.style, .success)
            XCTAssertEqual(filed.last?.0, operation)
        }
        XCTAssertEqual(filed.count, 3)
        // Shift alone is no choice: the list, as for Return.
        let context = ActionContext(item: folder, query: "", host: host, modifiers: .shift)
        guard case .showActions? = registrar.actions.sendAction(subject: try XCTUnwrap(live).item, to: context)?.perform(context)
        else { return XCTFail("the list") }
    }

    func testAMoveOntoATakenNameAsksReplaceKeepBothOrStop() throws {
        pickUp([Fixture.report])
        host.filingStateAnswer = FilingState(namesInFolder: ["Report.pdf"])
        let folder = DestinationRows.folder(Fixture.projects)
        guard case .showActions(_, let choices)? = run(send(to: folder), on: folder) else { return XCTFail() }
        guard case .showActions(let title, let clash)? = run(choices[0], on: folder) else { return XCTFail("the clash list") }
        XCTAssertEqual(title, "\u{201C}Report.pdf\u{201D} is already in \u{201C}Projects\u{201D}")
        XCTAssertEqual(clash.map(\.title), ["Replace \u{201C}Report.pdf\u{201D}", "Keep Both", "Stop"])
        XCTAssertTrue(filed.isEmpty)
        XCTAssertEqual(run(clash[2], on: folder), .keepOpen, "Stop files nothing")
        XCTAssertTrue(filed.isEmpty)
        _ = run(clash[1], on: folder)
        XCTAssertEqual(filed.last?.1, ["Report 2.pdf"])
    }

    func testAFolderCannotGoIntoItself() {
        pickUp([Fixture.projects])
        XCTAssertNil(send(to: DestinationRows.folder(Fixture.invoices)))
        XCTAssertNil(send(to: DestinationRows.folder(Fixture.projects)))
    }

    func testTheSubjectsOwnRowIsNotADestination() throws {
        let subject = pickUp([Fixture.projects])
        XCTAssertNil(send(to: subject.item))
        // A folder subject has kind .folder; its Open is the owner's, never "move into itself".
        XCTAssertEqual(defaultAction(subject.item)?.title, "Open")
    }

    // MARK: The subject's own list (Tab, and typing while it shows)

    func testOneFileListsItsActionsThenAppsThenFolders() {
        let subject = pickUp([Fixture.report])
        let titles = list(subject.item).map(\.title)
        // The owners' actions first, then every app that can open it, then the folders (not the
        // one it is already in). Claude is offered by MonocleAI for a single file, not here.
        XCTAssertEqual(titles, ["Open", "Show in Finder", "Sample Viewer", "Page Reader", "Projects", "Invoices"])
        XCTAssertEqual(folders.asked, 1)
        _ = list(subject.item)
        XCTAssertEqual(folders.asked, 1, "the folders are listed once per subject")
    }

    func testTypingFindsTheDestination() throws {
        let subject = pickUp([Fixture.report])
        let actions = list(subject.item)
        // What the launcher does with the text typed in an action list.
        var engine = MatchEngine(config: .apps)
        engine.build(names: actions.map(\.title))
        var hits: [Hit] = []
        _ = engine.query("sam", into: &hits)
        let first = try XCTUnwrap(hits.first.map { actions[$0.id] })
        XCTAssertEqual(first.title, "Sample Viewer")
        XCTAssertEqual(run(first, on: subject.item), .dismiss)
        XCTAssertEqual(host.effects, [.openWith(Fixture.report, application: Fixture.viewer)])

        _ = engine.query("proj", into: &hits)
        let folder = try XCTUnwrap(hits.first.map { actions[$0.id] })
        XCTAssertEqual(folder.title, "Projects")
        guard case .showActions(_, let choices)? = run(folder, on: subject.item) else { return XCTFail() }
        XCTAssertEqual(choices.map(\.title), ["Move to \u{201C}Projects\u{201D}", "Copy to \u{201C}Projects\u{201D}",
                                              "Make Alias in \u{201C}Projects\u{201D}"])
    }

    func testSeveralItemsHaveTheirOwnActions() throws {
        let subject = pickUp([Fixture.report, Fixture.notes, Fixture.photos])
        let actions = list(subject.item)
        XCTAssertEqual(actions.map(\.title), ["Open", "Show in Finder", "Copy Paths", "Send to Claude", "Sample Viewer",
                                              "Page Reader", "Projects", "Invoices", "Move to Trash"])
        XCTAssertEqual(run(actions[0], on: subject.item), .dismiss)
        XCTAssertEqual(host.effects, [.open(Fixture.report), .open(Fixture.notes), .open(Fixture.photos)])
        let trash = try XCTUnwrap(actions.last)
        XCTAssertTrue(trash.needsConfirmation)
        XCTAssertTrue(trash.isDestructive)
        XCTAssertEqual(trash.confirmationMessage, "Move 3 items to the Trash?")
    }

    func testOnlyAppsThatOpenEveryFileAreOffered() {
        final class PickyHost: ActionHost {
            let inner = RecordingActionHost()
            var ranker: any Ranker { inner.ranker }
            func open(_ url: URL) {}
            func open(_ url: URL, withApplicationAt appURL: URL) {}
            func openURL(_ url: URL) {}
            func reveal(_ url: URL) {}
            func copyToPasteboard(_ string: String) {}
            func copyFile(_ url: URL) {}
            func quickLook(_ url: URL) {}
            func moveToTrash(_ url: URL) -> Bool { false }
            func isApplicationRunning(at url: URL) -> Bool { false }
            func applications(toOpen url: URL) -> [URL] {
                url.pathExtension == "pdf" ? [Fixture.viewer, Fixture.reader] : [Fixture.reader]
            }
            func quitApplication(at url: URL) {}
            func hideApplication(at url: URL) {}
            func forceQuitApplication(at url: URL) {}
            func showInfo(_ url: URL) {}
        }
        XCTAssertEqual(SendTargets.applications(for: [SubjectFile(url: Fixture.report, isDirectory: false),
                                                      SubjectFile(url: Fixture.notes, isDirectory: false)], host: PickyHost()),
                       [Fixture.reader])
    }

    func testSelectedTextCanBeCopiedAskedAboutOrSearched() throws {
        let subject = pickUp(text: "monocle history")
        let actions = list(subject.item)
        // Copy first, Ask Claude after it and the engines last; wave 6's held-text rows (the
        // transforms, Large Type, …) sit in between (InstantSendTextTargetsTests).
        XCTAssertEqual(Array(actions.map(\.title).prefix(2)), ["Copy", "Ask Claude"])
        XCTAssertEqual(actions.last?.title, "Wikipedia")
        XCTAssertTrue(actions[0].isDefault)
        let wikipedia = try XCTUnwrap(actions.last)
        XCTAssertEqual(wikipedia.subtitle, "Search Wikipedia for \u{201C}monocle history\u{201D}")
        XCTAssertEqual(run(wikipedia, on: subject.item), .dismiss)
        XCTAssertEqual(host.effects, [.openURL(URL(string: "https://en.wikipedia.org/w/index.php?search=monocle%20history")!)])
    }

    func testNoClaudeNoClaudeRows() {
        let storage = TemporaryStorage.make()
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        InstantSendModule.register(in: registrar, environment: makeEnvironment(claude: nil, engines: []))
        InstantSendTargetsModule.register(in: registrar)
        let send = registrar.service(InstantSend.self)!
        let made = InstantSendSubjects.make(item: .text("hi"), displayTitle: "hi", symbolName: "text.quote", files: [], hold: 1)!
        send.session.begin(made.subject, made.contents)
        send.session.liveSubject = { made.subject }
        let titles = registrar.actions.actions(for: made.subject.item, query: "", host: host).map(\.title)
        XCTAssertFalse(titles.contains { $0.contains("Claude") }, "\(titles)")
        XCTAssertEqual(titles.first, "Copy")
    }

    func testAStaleSubjectItemGetsNothing() {
        let old = pickUp([Fixture.report])
        pickUp([Fixture.notes])
        // The item of an earlier hold (same kind, another id) is not the live subject.
        let staleTitles = list(Item(id: ItemID(provider: InstantSendIDs.provider, key: "hold-1"), kind: .file, title: "x",
                                    payload: .file(Fixture.report))).map(\.title)
        XCTAssertEqual(staleTitles, ["Open", "Show in Finder"])
        XCTAssertNotEqual(old.item.id.key, "hold-1")
    }
}
