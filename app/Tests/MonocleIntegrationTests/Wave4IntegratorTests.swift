import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
import SelectionKit
@testable import MonocleSelection
@testable import MonocleUI

/// The integrator's checks of the wave 4 merge (rows, settings, Instant Send, copy) over every
/// real module on fakes (`AppHarness`). Nothing is opened, shown or written outside the harness.
@MainActor
final class Wave4IntegratorTests: XCTestCase {
    private var h: AppHarness!

    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil }

    /// Every SF Symbol a row or an action shows for a spread of queries resolves on this system
    /// (the copy pass changed several: Open With…, Copy Link, clipboard files, Learning).
    func testEverySymbolOnTheRowsAndTheirActionsResolves() {
        var names = Set<String>()
        func collect(_ icon: ItemIcon) { if case .symbol(let s) = icon { names.insert(s) } }
        for text in ["safari", "notes", "budget", "recipes", "2+2", "lock", "restart", "trash", "clip", "running", ":smile", "w cats",
                     "ask why", "sleep", "display", "learning", "100 usd in eur"] {
            for row in h.pipeline.setQuery(text) {
                collect(row.item.icon)
                for action in h.registrar.actions.actions(for: row.item, query: text, host: h.actionHost) { collect(action.icon) }
            }
        }
        XCTAssertGreaterThan(names.count, 10, "\(names.sorted())")
        for name in names.sorted() {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
    }

    /// SPEC 19 with the copy pass: an application row says nothing but its name; a file row's
    /// trailing text is its folder's name, never a path.
    func testApplicationsHaveNoSecondaryTextAndFilesTheirFolderName() throws {
        let app = try XCTUnwrap(h.pipeline.setQuery("safari").first { $0.item.kind == .app }?.item)
        XCTAssertEqual(app.subtitle, "")
        XCTAssertEqual(LauncherController.secondaryText(for: app), "")
        let files = h.pipeline.setQuery("budget").map(\.item).filter { $0.kind == .file }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let shown = LauncherController.secondaryText(for: file)
            XCTAssertFalse(shown.contains("/"), shown)
            XCTAssertEqual(shown, file.payload.fileURL?.deletingLastPathComponent().lastPathComponent)
            XCTAssertEqual(file.subtitle, shown, "the provider's subtitle and the drawn text agree")
        }
    }

    // MARK: Round 2: the review's findings (Instant Send's send hook and the rows)

    private func launcher(_ send: InstantSend) -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.confirm = { _, _ in true }
        send.session.liveSubject = { [weak c] in c?.subject }
        c.ask.handoff = h.registrar.service(AskHandoff.self)   // as AppDelegate wires it (wave 5 merge)
        return c
    }

    private func present(_ files: [URL], _ c: LauncherController, _ send: InstantSend) {
        let subject = InstantSendFixture.pickUp(files, in: send)
        send.session.liveSubject = { [weak c] in c?.subject }
        c.present(subject: subject)
    }

    private func presentText(_ text: String, _ c: LauncherController, _ send: InstantSend) {
        let item = SelectedItem.text(text)
        let made = InstantSendSubjects.make(item: item, displayTitle: item.displayTitle(), symbolName: item.symbolName,
                                            files: [], hold: 7)!
        send.session.begin(made.subject, made.contents)
        send.session.liveSubject = { [weak c] in c?.subject }
        c.present(subject: made.subject)
    }

    /// "claude summarise this" with a file held, as the app wires it (wave 5 merge): ask mode takes
    /// the keyword, the file rides along as a chip, and the hint says the prompt goes on the clipboard
    /// (SPEC 21's correction). Return copies the prompt, then opens Cowork with the file.
    func testAskClaudeWithFilesEntersAskModeAndSaysThePromptIsOnTheClipboard() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present([URL(fileURLWithPath: "/Fixtures/Home/Documents/Report.pdf")], c, send)
        c.type("claude summarise this")
        XCTAssertTrue(c.ask.isActive)
        XCTAssertEqual(c.ask.session?.attachments.map(\.name), ["Report.pdf"])
        XCTAssertEqual(c.ask.session?.prompt, "summarise this")
        XCTAssertEqual(c.ask.session?.hint,
                       "Return opens Claude with the files · your prompt is on the clipboard · ⌥Return switches to Gemini")
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects, [.copy("summarise this"),
                                              .openURL(URL(string: "claude://cowork/new?file=%2FFixtures%2FHome%2FDocuments%2FReport.pdf")!)])
        XCTAssertNil(c.subject, "handed over: the panel hid, and the subject went with it")
    }

    /// A question without the keyword ("summarise this report?") with a file held: Return on the
    /// Ask Claude row still says Cowork cannot be given the question (wave 4), and the notice
    /// points at Tab, which asks with the file attached.
    func testAskRowWithFilesStillSaysTheQuestionCannotGoAlongByReturn() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present([URL(fileURLWithPath: "/Fixtures/Home/Documents/Report.pdf")], c, send)
        c.type("summarise this report?")
        while c.selectedItem.flatMap(AskAssistant.of(askRow:)) != .claude, c.selectedItem != nil { c.handle(.down) }
        XCTAssertEqual(c.selectedItem.flatMap(AskAssistant.of(askRow:)), .claude)
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects, [], "nothing went to Claude")
        XCTAssertEqual(c.mode, .actions)
        XCTAssertTrue(c.shownActions.first?.title.contains("Tab") ?? false, "\(c.shownActions.map(\.title))")
        c.handle(.escape)
        c.handle(.tab)
        XCTAssertTrue(c.ask.isActive, "Tab on the Ask Claude row asks with the file attached")
        XCTAssertEqual(c.ask.session?.prompt, "summarise this report?")
        XCTAssertEqual(c.ask.session?.attachments.map(\.name), ["Report.pdf"])
    }

    /// "claude explain this" with text held: the question first, then the selection quoted.
    func testAskClaudeWithTextSendsTheQuestionThenTheSelection() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        presentText("first line\nsecond line", c, send)
        c.type("claude explain this")
        c.handle(.returnKey)
        guard case .openURL(let url)? = h.actionHost.effects.last else { return XCTFail("\(h.actionHost.effects)") }
        let sent = url.absoluteString.removingPercentEncoding ?? ""
        XCTAssertTrue(sent.contains("explain this\n\n> first line\n> second line"), sent)
    }

    /// Return on the folder the files are already in offers nothing to confirm: the row says the
    /// subject cannot go there (the real transfer would refuse after the alert).
    func testTheFolderTheFilesAreInIsNotADestination() throws {
        let send = try XCTUnwrap(h.instantSend)
        let report = URL(fileURLWithPath: "/Fixtures/Home/Documents/Report.pdf")
        _ = InstantSendFixture.pickUp([report], in: send)
        let subject = try XCTUnwrap(send.session.heldSubject?.item)
        func folderRow(_ path: String) -> Item {
            Item(id: ItemID(provider: "files", key: path), kind: .folder, title: (path as NSString).lastPathComponent,
                 payload: .file(URL(fileURLWithPath: path, isDirectory: true)))
        }
        let actions = h.registrar.actions
        XCTAssertNil(actions.sendAction(subject: subject, to: ActionContext(item: folderRow("/Fixtures/Home/Documents"),
                                                                            query: "doc", host: h.actionHost)))
        XCTAssertNotNil(actions.sendAction(subject: subject, to: ActionContext(item: folderRow("/Fixtures/Home/Desktop"),
                                                                               query: "desk", host: h.actionHost)))
    }

    /// Open and Show in Finder on more than ten picked-up items ask first, as Finder does; on a
    /// few they do not.
    func testOpeningManyItemsAsksFirst() throws {
        let send = try XCTUnwrap(h.instantSend)
        func open(_ count: Int) throws -> [Action] {
            let files = (0..<count).map { URL(fileURLWithPath: "/Fixtures/Home/Documents/File \($0).txt") }
            let subject = InstantSendFixture.pickUp(files, in: send)
            return h.registrar.actions.actions(for: subject.item, query: "", host: h.actionHost)
                .filter { $0.id == .open || $0.id.rawValue == "instantSend.reveal" }
        }
        let few = try open(3), many = try open(11)
        XCTAssertEqual(few.count, 2)
        XCTAssertEqual(many.count, 2)
        XCTAssertFalse(few.contains(where: \.needsConfirmation))
        XCTAssertTrue(many.allSatisfy(\.needsConfirmation))
        XCTAssertEqual(many.first?.confirmationMessage, "Are you sure you want to open 11 items?")
    }

    /// SPEC 16's Tab hint is drawn on an engine row whatever the theme says about the Command-digit
    /// hints, and not while a subject is held (Tab then lists the subject's actions).
    func testTheTabHintIsDrawnOnEngineRowsButNotWithASubject() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        XCTAssertFalse(c.content.style.theme.list.showsShortcuts)
        c.type("ebay")
        XCTAssertTrue(c.content.list.shownRows.contains { $0.hint == RowLayout.scopeHintText }, "\(c.content.list.shownRows)")
        XCTAssertTrue(RowModel.isScopeHint(RowLayout.scopeHintText) && RowModel.isScopeHint(RowLayout.returnHintText))
        XCTAssertFalse(RowModel.isScopeHint("\u{2318}1"))
        presentText("hello there", c, send)
        c.type("ebay")
        XCTAssertFalse(c.content.list.shownRows.contains { $0.hint == RowLayout.scopeHintText }, "\(c.content.list.shownRows)")
    }

    /// Rows of an action list that open a further list end in a chevron (Open With…).
    func testActionsThatOpenAListHaveAChevron() throws {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        h.actionHost.applicationsToOpen = [URL(fileURLWithPath: "/Applications/Preview.app")]
        c.type("budget")
        XCTAssertEqual(c.selectedItem?.kind, .file)
        c.handle(.tab)
        XCTAssertEqual(c.mode, .actions)
        let rows = zip(c.content.list.shownRows.map(\.title), c.content.list.shownDetails.map(\.browsable))
        let chevrons = rows.filter(\.1).map(\.0)
        XCTAssertTrue(chevrons.contains("Open With\u{2026}"), "\(Array(rows))")
        XCTAssertFalse(chevrons.contains("Copy Path"))
    }

    /// The permission explainer's next step is drawn (as its trailing text) and the header names
    /// Instant Send, not the idle "Monocle".
    func testTheExplainerShowsItsNextStepAndItsOwnHeader() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        send.notices.show(PermissionNotice(permission: .finderAutomation, status: .denied))
        c.indexChanged()
        XCTAssertEqual(c.selectedItem?.kind, InstantSendIDs.noticeKind)
        XCTAssertEqual(c.content.list.shownDetails.first?.subtitle, "Then hold the shortcut again")
        guard case .item(let header) = c.content.header else { return XCTFail("item header expected") }
        XCTAssertEqual(header.name, LauncherController.explainerHeaderTitle)
        XCTAssertFalse(header.isPlaceholder)
    }
}
