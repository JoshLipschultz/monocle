import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
import SelectionKit
@testable import MonocleAI
@testable import MonocleSelection
@testable import MonocleUI

/// Independent review of wave 5 (ask mode) as merged onto wave 4: correctness and privacy. Every
/// module is registered over the harness's fakes and the hand-off is wired as `AppDelegate` wires it.
/// Each test here FAILS on the merged tree and names a defect. Nothing is opened, shown or put on
/// the real pasteboard: every effect lands in the recording host, and the one panel made here is
/// never ordered front.
@MainActor
final class Wave5ReviewTests: XCTestCase {
    private var h: AppHarness!
    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil }

    private var handoff: any AskHandoff { h.registrar.service(AskHandoff.self)! }

    private func launcher() -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.confirm = { _, _ in true }
        c.ask.handoff = h.registrar.service(AskHandoff.self)   // as AppDelegate wires it
        return c
    }

    private var opened: [URL] {
        h.actionHost.effects.compactMap { if case .openURL(let u) = $0 { return u } else { return nil } }
    }

    // MARK: Escape must give the prompt back as text, not as a search on a website

    /// SPEC 21: "Escape returns to search with the text kept". `AskMode.leave(to:)` puts the prompt
    /// back through `launcher.type`, which runs `textChanged` with `mayEnterScope: true`; only the ask
    /// keyword is held back. A prompt whose first word is an engine keyword ("ebay …", "w …",
    /// "yt …") is therefore turned into that engine's scope: the first word vanishes into a token
    /// and the next Return sends the rest of the prompt to the website (SPEC 14, "nothing leaves the
    /// Mac without it being obvious"). Leaving a scope already passes `mayEnterScope: false` for this
    /// very reason; leaving ask mode should too.
    func testEscapeGivesAPromptStartingWithAnEngineKeywordBackAsText() throws {
        let c = launcher()
        c.type("why is it slow")
        XCTAssertTrue(c.ask.commandReturn())
        c.ask.typePrompt("ebay lego prices are they going up")
        c.handle(.escape)
        XCTAssertFalse(c.ask.isActive)
        XCTAssertNil(c.scope, "Escape entered the eBay scope from the prompt's first word")
        XCTAssertEqual(c.content.text, "ebay lego prices are they going up", "the text is not kept as typed")
        // Integrator: with the scope not entered, the text is plain search text, and the first row
        // is what typing "ebay lego …" gives whenever the scope is held back (after Backspace out of
        // a scope, say): a row that says it searches eBay. Return acts on that visible row, which is
        // a deliberate act, so the check is that nothing is sent invisibly: no token swallowed the
        // keyword, and the row Return will act on names eBay and the whole query.
        XCTAssertEqual(c.selectedItem?.title, "Search eBay for “lego prices are they going up”")
        c.handle(.returnKey)
        XCTAssertNil(c.scope)
        XCTAssertTrue(opened.allSatisfy { ($0.host ?? "").contains("ebay") }, "only the row on show was acted on: \(opened)")
    }

    /// Integrator: typing on after Escape must not enter the scope either: the engine keyword is
    /// held back while it stays the first word, as after Backspace out of a scope.
    func testTypingAfterEscapeKeepsAnEngineKeywordAsText() throws {
        let c = launcher()
        XCTAssertTrue(c.ask.commandReturn())
        c.ask.typePrompt("ebay lego prices")
        c.handle(.escape)
        c.type("ebay lego prices are")
        XCTAssertNil(c.scope, "the next keystroke entered the eBay scope")
        XCTAssertEqual(c.content.text, "ebay lego prices are")
        c.type("")
        c.type("ebay lego")
        XCTAssertNotNil(c.scope, "typed afresh, the keyword enters its scope as usual")
    }

    /// The same through a recent prompt: Return puts it in the field, Escape takes it back to search.
    func testEscapeAfterPickingARecentPromptStartingWithAnEngineKeywordStaysText() throws {
        handoff.recents.record("w cats in ancient egypt")
        let c = launcher()
        XCTAssertTrue(c.ask.commandReturn())
        XCTAssertEqual(c.ask.session?.shownRecents.first, "w cats in ancient egypt")
        c.handle(.returnKey)                                   // the recent row goes into the field
        XCTAssertEqual(c.ask.session?.prompt, "w cats in ancient egypt")
        c.handle(.escape)
        XCTAssertNil(c.scope, "Escape entered the Wikipedia scope from a recent prompt")
        XCTAssertEqual(c.content.text, "w cats in ancient egypt")
    }

    // MARK: Honest hints: a long Claude prompt is cut

    /// HandoffKit cuts Claude's prompt at 14,000 UTF-16 units (`HandoffLimits.default`) and reports
    /// it in `HandoffResult.truncation`, which `HandoffPerformer.perform` drops. MonocleAI's own Ask
    /// row already says so ("Opens Claude with the first 14,000 characters filled in",
    /// `AIProvider.askSubtitle`), but ask mode's hint still promises "with this filled in", and
    /// Return hands over a cut prompt as if whole. Ask mode's multi-line field is exactly where a
    /// long paste goes, so the hint must say what Return will really do (SPEC 14, SPEC 15
    /// "honest affordance").
    func testALongClaudePromptIsCutWhileTheHintSaysItIsFilledIn() throws {
        let c = launcher()
        XCTAssertTrue(c.ask.commandReturn())
        let sentence = "Please review the following paragraph carefully. "    // 49 characters, all ASCII
        let prompt = String(String(repeating: sentence, count: 320).dropLast())   // 15,679 characters
        XCTAssertGreaterThan(prompt.utf16.count, 14_000)
        c.ask.typePrompt(prompt)
        let hint = try XCTUnwrap(c.ask.session?.hint)
        c.handle(.returnKey)
        let url = try XCTUnwrap(opened.first)
        let q = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value)
        XCTAssertLessThan(q.utf16.count, prompt.utf16.count, "precondition: the kit cut the prompt")
        XCTAssertFalse(hint.hasPrefix(AskSession.returnClause(.claude)),
                       "the hint said \"\(hint)\" but Claude received \(q.utf16.count) of \(prompt.utf16.count) characters")
    }

    // MARK: Hiding forgets everything

    /// ARCHITECTURE 16: "Hiding forgets everything"; SPEC 20: a selection is never kept after the
    /// panel closes. `AskMode.teardown` removes the panel but keeps it for next time with the last
    /// prompt still in its text view and the last session (chips of a held subject included) in
    /// `AskPanelView.session`, until the next entry overwrites them.
    func testHidingLeavesTheLastPromptAndChipsInTheKeptPanel() throws {
        let c = launcher()
        let report = URL(fileURLWithPath: "/Fixtures/Home/Documents/Report.pdf")
        let file = Item(id: ItemID(provider: "files", key: "r"), kind: .file, title: "Report.pdf", payload: .file(report))
        let about = try XCTUnwrap(h.actions(for: file, query: "report").first { $0.title == "Ask Claude about this" })
        XCTAssertEqual(about.perform(ActionContext(item: file, query: "report", host: h.actionHost)), .keepOpen)
        c.ask.typePrompt("MARKERQX7 draft of my resignation letter")
        c.reset()                                              // the panel hides
        XCTAssertFalse(c.ask.isActive)
        let panel = try XCTUnwrap(c.ask.panel, "kept for the next time")
        XCTAssertEqual(panel.textView.string, "", "the hidden panel still holds the last prompt")
        XCTAssertNil(panel.session, "the hidden panel still holds the last session and its chips: \(panel.session?.attachments.map(\.name) ?? [])")
    }

    /// The prompt's text view keeps its undo stack across entries (`allowsUndo = true`; nothing
    /// ever calls `removeAllActions`), and `setPrompt` replaces the text without registering an
    /// undo. In the app the text view's undo manager is the panel's, which lives as long as Monocle.
    /// So after a prompt was typed, the panel hidden and ask mode entered again later, ⌘Z / ⇧⌘Z in
    /// the fresh, empty prompt act on the earlier session's typing (and raise, see below).
    /// The panel here is made as the app makes it and never ordered front.
    func testUndoInANewAskSessionReachesTheLastSessionsPrompt() throws {
        _ = NSApplication.shared
        let c = launcher()
        let panelController = PanelController(launcher: c, theme: Theme.fallback, recorder: nil)
        XCTAssertTrue(c.ask.commandReturn())
        let tv = try XCTUnwrap(c.ask.panel?.textView)
        XCTAssertTrue(panelController.panel.firstResponder === tv, "precondition: the prompt has the keyboard")
        tv.insertText("MARKERQX7 private question", replacementRange: tv.selectedRange())
        XCTAssertEqual(c.ask.session?.prompt, "MARKERQX7 private question")
        let undo = try XCTUnwrap(tv.undoManager, "precondition: the prompt can undo")
        c.reset()                                              // hidden: "hiding forgets everything"
        XCTAssertTrue(c.ask.commandReturn())                   // a new session, empty prompt
        XCTAssertEqual(c.ask.session?.prompt, "")
        // Not undone here: on the merged tree `undo.undo()` raises NSRangeException ("-[NSBigMutableString
        // substringWithRange:]: Range {0, 26} out of bounds; string length 0"): the stale action is
        // replayed against the new, empty prompt.
        XCTAssertFalse(undo.canUndo, "⌘Z in a fresh prompt would undo the last session's typing")
        XCTAssertFalse(panelController.isVisible, "nothing was put on screen")
    }

    // MARK: Keys

    /// A held Return never hands anything over (`perform` checks `isRepeat`), but a held ⌥Return
    /// keeps switching: every auto-repeat flips the assistant, so the one Return then goes to is
    /// whichever the key happened to stop on. ⌘Return's chord is guarded the same way as Return.
    func testAHeldOptionReturnKeepsSwitchingTheAssistant() throws {
        let c = launcher()
        c.type("why is the sky blue?")
        XCTAssertTrue(c.ask.commandReturn())
        XCTAssertEqual(c.ask.session?.assistant, .claude)
        c.ask.perform(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), modifiers: .option)
        XCTAssertEqual(c.ask.session?.assistant, .gemini)
        c.ask.perform(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), modifiers: .option, isRepeat: true)
        XCTAssertEqual(c.ask.session?.assistant, .gemini, "an auto-repeat of ⌥Return switched back")
    }

    // MARK: Integrator checks of the fixes

    /// ⌘Return while an input method is composing is the input method's: nothing is handed over
    /// without the composition (the chord declines, so the key reaches the text view).
    func testCommandReturnWhileComposingIsLeftToTheInputMethod() throws {
        let c = launcher()
        c.type("explain")
        XCTAssertTrue(c.ask.commandReturn())
        let tv = try XCTUnwrap(c.ask.panel?.textView)
        tv.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: tv.selectedRange())
        XCTAssertTrue(tv.hasMarkedText(), "precondition: composing")
        XCTAssertFalse(c.ask.commandReturn())
        XCTAssertTrue(c.ask.isActive)
        XCTAssertTrue(h.actionHost.effects.isEmpty, "nothing was handed over: \(h.actionHost.effects)")
    }

    /// The prompt's undo stack is its own and is emptied when the prompt is replaced by a recent
    /// one: ⌘Z never replays a range of the replaced text.
    func testPickingARecentPromptEmptiesTheUndoStack() throws {
        handoff.recents.record("an earlier question")
        let c = launcher()
        XCTAssertTrue(c.ask.commandReturn())
        let tv = try XCTUnwrap(c.ask.panel?.textView)
        tv.insertText("an", replacementRange: tv.selectedRange())
        XCTAssertTrue(tv.undoManager === c.ask.promptUndo, "the text view asks its delegate")
        c.handle(.down)
        c.handle(.returnKey)                                   // the recent prompt replaces "an"
        XCTAssertEqual(c.ask.session?.prompt, "an earlier question")
        XCTAssertFalse(c.ask.promptUndo.canUndo)
    }

    /// The panel kept for next time draws nothing of the last session when ask mode comes back.
    func testTheKeptPanelComesBackEmpty() throws {
        let c = launcher()
        c.type("why is the sky blue?")
        XCTAssertTrue(c.ask.commandReturn())
        c.reset()
        XCTAssertTrue(c.ask.commandReturn())
        XCTAssertEqual(c.ask.panel?.textView.string, "")
        XCTAssertEqual(c.ask.session?.prompt, "")
        XCTAssertEqual(c.ask.session?.attachments, [])
    }
}
