import Foundation
import XCTest
import MonocleCore
import MonocleTestSupport
import SelectionKit
@testable import MonocleSelection
@testable import MonocleUI

/// Instant Send in the harness: its two modules over fakes. Nothing moves a file, asks for a
/// permission or lists a folder; Claude "is installed" at the harness's made-up path.
@MainActor
enum InstantSendFixture {
    final class Transfer: FileTransferring {
        var moves: [(files: [URL], folder: URL, copy: Bool)] = []
        func problem(moving files: [SubjectFile], into folder: URL) -> String? { nil }
        func transfer(_ files: [SubjectFile], into folder: URL, copy: Bool) { moves.append((files.map(\.url), folder, copy)) }
    }
    final class Folders: FolderDestinationSource {
        func folders() -> [URL] { [URL(fileURLWithPath: "/Fixtures/Projects", isDirectory: true)] }
    }
    final class Permissions: PermissionChecking {
        func status(of permission: SelectionPermission) async -> PermissionStatus { .unknown }
        func request(_ permission: SelectionPermission) async -> PermissionStatus { .unknown }
    }

    static func register(in registrar: ModuleRegistrar) -> InstantSend? {
        // The calculator and the templates through the registrar's services, as InstantSendSystem wires them.
        let environment = InstantSendEnvironment(
            transfer: Transfer(), folders: Folders(), claudeApplication: { AppHarness.claudeApp }, engines: { [] },
            permissions: Permissions(),
            calculate: { [weak registrar] in registrar?.service(CalcService.self)?.answer(forHeldText: $0) },
            templateActions: { [weak registrar] in registrar?.service(PromptTemplateSource.self)?.templateActions(for: $0) ?? [] })
        InstantSendModule.register(in: registrar, environment: environment)
        return registrar.service(InstantSend.self)
    }

    /// Makes `text` the live subject, as a hold of selected text would; returned as the launcher shows it.
    static func pickUp(text: String, in send: InstantSend) -> LauncherSubject {
        let item = SelectedItem.text(text)
        let made = InstantSendSubjects.make(item: item, displayTitle: item.displayTitle(), symbolName: item.symbolName,
                                            files: [], hold: 2)!
        return send.session.begin(made.subject, made.contents, sourceApp: "Notes")
    }

    /// Makes `files` the live subject, as a hold would.
    static func pickUp(_ files: [URL], in send: InstantSend) -> LauncherSubject {
        let item = SelectedItem.files(files)
        let made = InstantSendSubjects.make(item: item, displayTitle: item.displayTitle(), symbolName: item.symbolName,
                                            files: InstantSendSubjects.classify(item, isDirectory: { $0.hasDirectoryPath }),
                                            hold: 1)!
        send.session.begin(made.subject, made.contents)
        send.session.liveSubject = { made.subject }
        return made.subject
    }
}

/// Instant Send among every real module: while a subject is live, Return on a result row sends it
/// there (the send hook); the owners' own actions are untouched; a subject's list starts with the
/// owners' own actions.
@MainActor
final class InstantSendIntegrationTests: XCTestCase {
    private var h: AppHarness!
    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil }

    private let report = URL(fileURLWithPath: "/Fixtures/Home/Documents/Report.pdf")

    private func launcher(_ send: InstantSend) -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.confirm = { _, _ in true }
        send.session.liveSubject = { [weak c] in c?.subject }
        c.ask.handoff = h.registrar.service(AskHandoff.self)   // as AppDelegate wires it (wave 5 merge)
        return c
    }

    /// Makes `report` the subject and puts the launcher in the Instant Send state, as a hold does.
    private func present(_ c: LauncherController, _ send: InstantSend) {
        let subject = InstantSendFixture.pickUp([report], in: send)
        send.session.liveSubject = { [weak c] in c?.subject }
        c.present(subject: subject)
    }

    func testTheOwnersOpenIsUntouchedByASubject() throws {
        let send = try XCTUnwrap(h.instantSend)
        let app = try XCTUnwrap(h.pipeline.setQuery("safari").first { $0.item.kind == .app }?.item)
        _ = InstantSendFixture.pickUp([report], in: send)
        XCTAssertEqual(h.registrar.actions.defaultAction(for: app, query: "safari", host: h.actionHost)?.title, "Open")
        let sent = try XCTUnwrap(h.registrar.actions.sendAction(subject: send.session.heldSubject!.item,
                                                                to: ActionContext(item: app, query: "safari", host: h.actionHost)))
        XCTAssertEqual(sent.title, "Open \u{201C}Report.pdf\u{201D} with \(app.title)")
        send.session.clear()
        XCTAssertNil(h.registrar.actions.sendAction(subject: app, to: ActionContext(item: app, query: "", host: h.actionHost)))
    }

    /// Return, Command-1 and a click all send; nothing is opened as itself; the pick is the app's.
    func testReturnCommandDigitAndAClickSendTheSubjectToTheRow() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        for (i, press) in [{ c.handle(.returnKey) }, { c.handle(.commandDigit(1)) }, { c.click(slot: 0) }].enumerated() {
            present(c, send)
            c.type("safari")
            let safari = try XCTUnwrap(c.selectedItem)
            XCTAssertEqual(safari.kind, .app)
            press()
            XCTAssertEqual(h.actionHost.effects.last, .openWith(report, application: try XCTUnwrap(safari.payload.fileURL)), "press \(i)")
            XCTAssertEqual(h.actionHost.effects.count, i + 1)
            XCTAssertNil(c.subject, "the send dismissed the panel, and the subject with it")
            XCTAssertTrue(h.pipeline.ranker.hasMemory(of: safari.id, query: "safari"), "the send taught \"safari\" → Safari")
        }
        XCTAssertFalse(h.actionHost.effects.contains(.open(URL(fileURLWithPath: "/Fixtures/Applications/Safari.app"))))
    }

    /// Typing "claude" finds Claude; Return hands it the file.
    func testClaudeGetsTheFile() async throws {
        h.remove()
        h = await AppHarness(appNames: fixtureAppNames + ["Claude"])
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present(c, send)
        c.type("claude")
        XCTAssertEqual(c.selectedItem?.payload.fileURL?.standardizedFileURL.path, AppHarness.claudeApp.standardizedFileURL.path)
        c.handle(.returnKey)
        guard case .openURL(let url)? = h.actionHost.effects.last else { return XCTFail("\(h.actionHost.effects)") }
        XCTAssertEqual(url.scheme, "claude")
        XCTAssertTrue(url.absoluteString.contains("Report.pdf"), url.absoluteString)
    }

    /// A row the subject cannot go to (an answer) runs nothing and says why; Escape drops the
    /// subject and Return is ordinary again.
    func testARowThatIsNoTargetSaysSoAndRunsNothing() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present(c, send)
        c.type("2+2")
        XCTAssertEqual(c.selectedItem?.kind, .calculation)
        c.handle(.returnKey)
        XCTAssertTrue(h.actionHost.effects.isEmpty, "\(h.actionHost.effects)")
        XCTAssertEqual(c.mode, .actions)
        XCTAssertEqual(c.shownActions.first?.title, "\u{201C}Report.pdf\u{201D} can\u{2019}t be sent to \u{201C}\(c.actionItem?.title ?? "")\u{201D}")
        c.handle(.escape)                                   // the notice
        XCTAssertEqual(c.mode, .results)
        XCTAssertNotNil(c.subject)
        c.handle(.escape)                                   // the subject
        XCTAssertNil(c.subject)
        c.type("2+2")
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects, [.copy("4")], "without a subject Return copies the answer as always")
    }

    /// The subject's Tab list with every module: no Forget (nothing was learned about a hold), one
    /// Send to Claude, and the subject itself is never recorded as a pick.
    func testTheSubjectsTabListWithEveryModule() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present(c, send)
        c.type("pre")                                       // typed towards a target, then Tab after all
        c.handle(.tab)
        XCTAssertEqual(c.mode, .actions)
        let titles = c.shownActions.map(\.title)
        XCTAssertFalse(titles.contains { $0.hasPrefix("Forget") }, "\(titles)")
        XCTAssertEqual(titles.filter { $0 == "Send to Claude" }.count, 1, "\(titles)")
        XCTAssertEqual(titles.first, "Open")
        let id = try XCTUnwrap(c.subject?.item.id)
        c.type("copy path")
        XCTAssertEqual(c.shownActions.first?.title, "Copy Path")
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects, [.copy(report.path)])
        XCTAssertFalse(h.pipeline.ranker.hasMemory(of: id, query: "pre"), "the subject is not a pick")
        XCTAssertFalse(h.pipeline.ranker.hasMemory(of: id, query: ""), "the subject is not a pick")
    }

    func testASingleFileSubjectListsTheOwnersActionsFirst() throws {
        let send = try XCTUnwrap(h.instantSend)
        let subject = InstantSendFixture.pickUp([report], in: send)
        h.actionHost.applicationsToOpen = [URL(fileURLWithPath: "/Fixtures/Applications/Preview.app")]
        let titles = h.registrar.actions.actions(for: subject.item, query: "", host: h.actionHost).map(\.title)
        let open = try XCTUnwrap(titles.firstIndex(of: "Open"))
        let preview = try XCTUnwrap(titles.firstIndex(of: "Preview"), "\(titles)")
        let projects = try XCTUnwrap(titles.firstIndex(of: "Projects"), "\(titles)")
        XCTAssertEqual(open, 0)
        XCTAssertTrue(titles.contains("Send to Claude"), "MonocleAI's hand-off is there for a single file: \(titles)")
        XCTAssertLessThan(try XCTUnwrap(titles.firstIndex(of: "Send to Claude")), preview)
        XCTAssertLessThan(preview, projects)
    }
}
