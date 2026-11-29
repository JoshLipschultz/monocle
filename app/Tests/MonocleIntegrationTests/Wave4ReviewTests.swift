import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
import SelectionKit
@testable import MonocleSelection
@testable import MonocleUI

/// Independent review of wave 4 (correctness and privacy of Instant Send's send hook), over every
/// real module on fakes (`AppHarness`). Each test here FAILS on the integrated tree and names a
/// defect; nothing is opened, shown, read from the machine or written outside the harness.
///
/// The harness's Instant Send fixture has no search engines (`engines: { [] }`), so these tests
/// add a second `SubjectTargets` over the web-search module's real engine table, as
/// `InstantSendSystem.environment` does in the app. It is asked after the fixture's, which answers
/// nil for every engine row, so only engine rows reach it.
@MainActor
final class Wave4ReviewTests: XCTestCase {
    private var h: AppHarness!
    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil }

    /// Something that must never leave the machine unless the panel shows that it is being sent.
    private let selected = "MARKERQX7 confidential draft"
    private let marker = "MARKERQX7"

    private func launcher(_ send: InstantSend) -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.confirm = { _, _ in true }
        send.session.liveSubject = { [weak c] in c?.subject }
        c.ask.handoff = h.registrar.service(AskHandoff.self)   // as AppDelegate wires it (wave 5 merge)
        return c
    }

    /// The send hook with the real engine table (see the type's comment).
    private func addEngineTargets(_ send: InstantSend) {
        let registrar = h.registrar
        let environment = InstantSendEnvironment(
            filing: send.environment.filing, folders: send.environment.folders,
            claudeApplication: { AppHarness.claudeApp },
            engines: { registrar.service(SearchEngineSettingsSource.self)?.engines ?? [] },
            permissions: send.environment.permissions)
        registrar.actions.registerSubjectTargets(SubjectTargets(session: send.session, environment: environment))
    }

    /// Selected text becomes the subject, as a hold in another app with text reading on would make it.
    private func presentText(_ text: String, _ c: LauncherController, _ send: InstantSend) {
        let item = SelectedItem.text(text)
        let made = InstantSendSubjects.make(item: item, displayTitle: item.displayTitle(), symbolName: item.symbolName,
                                            files: [], hold: 42)!
        send.session.begin(made.subject, made.contents)
        send.session.liveSubject = { [weak c] in c?.subject }
        c.present(subject: made.subject)
    }

    private var sentURLs: [URL] {
        h.actionHost.effects.compactMap { if case .openURL(let u) = $0 { return u } else { return nil } }
    }

    private func decoded(_ url: URL) -> String { url.absoluteString.removingPercentEncoding ?? url.absoluteString }

    // MARK: Privacy: the subject goes out only where the panel says it goes

    /// "w cats" with selected text held: the token turns the header into the search field, so the
    /// subject and its Send badge are no longer on screen, and the only row reads
    /// "Search Wikipedia for “cats”". Return then sends the SELECTED TEXT to Wikipedia instead of
    /// "cats" (`SubjectTargets.sendAction`, case `(.webSearch, .text)`, ignores the row's own text).
    /// SPEC 20 may well mean the scope to search for the selection ("w" plus text-mode); then the
    /// panel must say so (keep the subject and its badge, name it on the submit row). Either fix
    /// passes; what fails is the selection going to a web site from a panel that does not show it.
    func testAScopedSearchDoesNotSendTheSelectionWhileThePanelShowsOnlyTheTypedText() throws {
        let send = try XCTUnwrap(h.instantSend)
        addEngineTargets(send)
        let c = launcher(send)
        presentText(selected, c, send)
        c.type("w cats")
        XCTAssertNotNil(c.scope, "\"w cats\" entered the Wikipedia scope")
        let row = try XCTUnwrap(c.selectedItem)
        XCTAssertEqual(row.title, "Search Wikipedia for \u{201C}cats\u{201D}")
        var showsSubject = false
        if case .item(let header) = c.content.header, header.sends { showsSubject = true }
        c.handle(.returnKey)
        let url = try XCTUnwrap(sentURLs.last, "\(h.actionHost.effects)")
        let sentSelection = decoded(url).contains(marker)
        XCTAssertFalse(sentSelection && !showsSubject,
                       "the selected text went to \(url.host ?? "?") while the header showed the search field and the row said \(row.title)")
    }

    /// A row's title says what Return will do. With selected text held, "zzzq" (a mistyped
    /// target) finds only the fallback row "Search Google for “zzzq”"; Return sends the selected
    /// text to Google instead, under a title that names something else. Either the row names the
    /// subject (as the app and folder sends do: "Open “Report.pdf” with …") or it searches what it says.
    func testAFallbackRowSendsWhatItsTitleSays() throws {
        let send = try XCTUnwrap(h.instantSend)
        addEngineTargets(send)
        let c = launcher(send)
        presentText(selected, c, send)
        c.type("zzzq")
        let row = try XCTUnwrap(c.selectedItem)
        XCTAssertEqual(row.kind, .webSearch)
        let drawnTitle = row.title
        c.handle(.returnKey)
        let url = try XCTUnwrap(sentURLs.last, "\(h.actionHost.effects)")
        let sent = decoded(url)
        XCTAssertFalse(sent.contains(marker) && drawnTitle.contains("zzzq") && !drawnTitle.contains(marker),
                       "the row said \(drawnTitle) and Return sent \(sent)")
    }

    /// "claude explain this" with selected text held: the row says "Ask Claude: explain this", and
    /// Return opens a new Claude chat holding only the selection. The question the user typed is
    /// silently dropped (`SendTargets.sendToClaude` builds `.newChat(text: selection)`). Either fix
    /// passes: send the question with the selection, or retitle the row to say only the selection
    /// goes (or decline the send).
    func testAskClaudeWithASubjectDoesNotDropTheTypedQuestion() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        presentText(selected, c, send)
        c.type("claude explain this")
        let row = try XCTUnwrap(c.selectedItem)
        XCTAssertEqual(row.kind.rawValue, "ai.prompt")
        let drawnTitle = row.title
        c.handle(.returnKey)
        guard let url = sentURLs.last else { return }       // declined: nothing went out
        let sent = decoded(url)
        XCTAssertFalse(drawnTitle.contains("explain this") && !sent.contains("explain this"),
                       "the row said \(drawnTitle) and Return sent \(sent)")
    }

    // MARK: The permission explainer

    /// The explainer for Automation never asked says what to do next only in its subtitle
    /// ("macOS asks once. Then press and hold the shortcut again."), and SPEC 19's single-line rows
    /// draw no subtitle for this kind (`LauncherController.secondaryText` gives ""), so the
    /// instruction to hold again is never on screen (instant-send-permission-ask-*.png). The first
    /// consent dialog will usually also close the panel and drop the hold, so this line matters.
    func testTheExplainerRowShowsItsNextStep() throws {
        let notice = PermissionNotice(permission: .finderAutomation, status: .notDetermined)
        let send = try XCTUnwrap(h.instantSend)
        send.notices.show(notice)
        let item = try XCTUnwrap(send.notices.item)
        let drawn = item.title + " " + LauncherController.secondaryText(for: item)
        XCTAssertTrue(drawn.localizedCaseInsensitiveContains("again"),
                      "drawn: \(drawn); the instruction is only in the undrawn subtitle: \(item.subtitle)")
    }

    // MARK: Move Here / Copy Here: where is "here"?

    /// Return on a folder row with a file held lists "Move Here…" and "Copy Here…". The list's title
    /// (“Report.pdf” to “Recipes”) is only the field's placeholder, and with a subject the header is
    /// the subject's (never the field), so nothing on screen names the folder the file would go to
    /// (see instant-send-folder-choice-system-light.png). The alert names it, but the choice is
    /// made blind.
    func testTheMoveOrCopyListNamesTheDestinationOnScreen() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        let file = URL(fileURLWithPath: h.home.canonical + "/Documents/Budget 2026.xlsx")
        let subject = InstantSendFixture.pickUp([file], in: send)
        send.session.liveSubject = { [weak c] in c?.subject }
        c.present(subject: subject)
        c.type("recipes")
        let folder = try XCTUnwrap(c.selectedItem)
        XCTAssertEqual(folder.kind, .folder)
        c.handle(.returnKey)
        XCTAssertEqual(c.mode, .actions)
        // Integrator: retitled from "Move Here" / "Copy Here" to name the folder (the fix this test asks for).
        XCTAssertEqual(c.shownActions.map(\.title), ["Move to \u{201C}Recipes\u{201D}", "Copy to \u{201C}Recipes\u{201D}",
                                                    "Make Alias in \u{201C}Recipes\u{201D}"])
        var onScreen = c.shownActions.map(\.title)
        switch c.content.header {
        case .item(let header): onScreen += [header.name, header.typed]
        case .field: onScreen.append(c.content.placeholderText)
        }
        XCTAssertTrue(onScreen.contains { $0.contains("Recipes") }, "nothing on screen names the folder: \(onScreen)")
    }
}
