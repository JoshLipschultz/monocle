import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
import SelectionKit
@testable import MonocleAI
@testable import MonocleSelection
@testable import MonocleUI

/// The wave 5 merge: ask mode and Instant Send together, every module registered over the
/// harness's fakes and wired as `AppDelegate` wires them (`launcher.ask.handoff`, the session's
/// live subject), with subjects made by `InstantSendSubjects.make` as a hold makes them. Nothing is
/// opened and the real pasteboard is never touched: every effect is in the recording host.
@MainActor
final class AskInstantSendIntegrationTests: XCTestCase {
    private var h: AppHarness!
    private var hides = 0

    override func setUp() async throws { h = await AppHarness(appNames: fixtureAppNames + ["Claude", "Gemini"]) }
    override func tearDown() async throws { h.remove(); h = nil }

    private let report = URL(fileURLWithPath: "/Fixtures/Home/Documents/Report.pdf")
    private let notes = URL(fileURLWithPath: "/Fixtures/Home/Documents/Notes", isDirectory: true)
    private var handoff: any AskHandoff { h.registrar.service(AskHandoff.self)! }

    private func launcher(_ send: InstantSend) -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.confirm = { _, _ in true }
        c.ask.handoff = h.registrar.service(AskHandoff.self)
        c.onRequestHide = { [weak self, weak c] in
            self?.hides += 1
            send.session.clear()
            c?.reset()
        }
        send.session.liveSubject = { [weak c] in c?.subject }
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
                                            files: [], hold: 9)!
        send.session.begin(made.subject, made.contents)
        send.session.liveSubject = { [weak c] in c?.subject }
        c.present(subject: made.subject)
    }

    private func sends(_ c: LauncherController) -> Bool {
        if case .item(let header) = c.content.header { return header.sends }
        return false
    }

    private func selectClaudeApp(_ c: LauncherController) throws {
        c.type("claude")
        XCTAssertEqual(c.selectedItem?.kind, .app)
        XCTAssertEqual(c.selectedItem?.payload.fileURL?.standardizedFileURL.path, AppHarness.claudeApp.standardizedFileURL.path)
    }

    // MARK: Entering with files held

    /// Integrator (review): "claude" Tab with files held enters with an empty prompt; Escape on the
    /// still-empty prompt gives back "claude", not an empty field (SPEC 21: Escape keeps the text).
    func testEscapeAfterClaudeTabWithFilesHeldGivesBackTheTypedName() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present([report], c, send)
        try selectClaudeApp(c)
        c.handle(.tab)
        XCTAssertTrue(c.ask.isActive)
        XCTAssertEqual(c.ask.session?.prompt, "")
        c.handle(.escape)
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(c.content.text, "claude")
        XCTAssertNotNil(c.subject, "the subject stays for the next Escape")
        // With words typed and erased the same holds; with words kept, they come back.
        c.handle(.tab)
        c.ask.typePrompt("Summarise it")
        c.handle(.escape)
        XCTAssertEqual(c.content.text, "Summarise it")
    }

    /// Hold on two items in Finder, type "claude", Tab: ask mode for Claude, both items as chips,
    /// an empty prompt (the typed name found the row; it is not the question).
    func testClaudeTabWithSeveralItemsEntersAskModeWithEveryChip() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present([report, notes], c, send)
        XCTAssertEqual(c.subject?.title, "2 items")
        try selectClaudeApp(c)
        XCTAssertEqual(c.content.list.shownDetails.first?.browsable, true, "the chevron says Tab goes further on Claude's row")
        c.handle(.tab)
        XCTAssertTrue(c.ask.isActive)
        XCTAssertEqual(c.ask.session?.assistant, .claude)
        XCTAssertEqual(c.ask.session?.prompt, "")
        XCTAssertEqual(c.ask.session?.attachments, [AskAttachment(url: report, isFolder: false), AskAttachment(url: notes, isFolder: true)])
        XCTAssertEqual(c.ask.session?.hint, "Return opens Claude with these items attached · ⌥Return switches to Gemini")
        c.ask.typePrompt("What do these have in common?")
        XCTAssertEqual(c.ask.session?.hint,
                       "Return opens Claude with the files · your prompt is on the clipboard · ⌥Return switches to Gemini")
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects, [
            .copy("What do these have in common?"),
            .openURL(URL(string: "claude://cowork/new?file=%2FFixtures%2FHome%2FDocuments%2FReport.pdf&folder=%2FFixtures%2FHome%2FDocuments%2FNotes")!),
        ])
        XCTAssertEqual(hides, 1)
        XCTAssertNil(c.subject)
        XCTAssertEqual(handoff.recents.prompts, ["What do these have in common?"])
    }

    /// The same with ⌘Return on Claude's row.
    func testClaudeCommandReturnWithAFileEntersAskModeWithItsChip() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present([report], c, send)
        try selectClaudeApp(c)
        XCTAssertTrue(c.ask.commandReturn())
        XCTAssertEqual(c.ask.session?.assistant, .claude)
        XCTAssertEqual(c.ask.session?.prompt, "", "not \"claude\"")
        XCTAssertEqual(c.ask.session?.attachments.map(\.name), ["Report.pdf"])
    }

    /// Gemini takes no files: Tab on its row keeps wave 4's subject actions.
    func testGeminiTabWithAFileListsTheSubjectsActions() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present([report], c, send)
        c.type("gemini")
        XCTAssertEqual(c.selectedItem?.payload.fileURL?.standardizedFileURL.path, AppHarness.geminiApp.standardizedFileURL.path)
        XCTAssertEqual(c.content.list.shownDetails.first?.browsable, false)
        c.handle(.tab)
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(c.mode, .actions)
        XCTAssertEqual(c.shownActions.first?.title, "Open")
    }

    /// Tab on any other row (or the empty field) still lists the subject's actions.
    func testTabElsewhereStillListsTheSubjectsActions() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present([report], c, send)
        c.handle(.tab)
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(c.mode, .actions)
        XCTAssertTrue(c.shownActions.contains { $0.title == "Ask Claude about this" }, "\(c.shownActions.map(\.title))")
        // "Ask Claude about this" from the subject's own list: one chip, not two.
        let i = try XCTUnwrap(c.shownActions.firstIndex { $0.title == "Ask Claude about this" })
        c.type("ask claude about")
        XCTAssertEqual(c.shownActions.first?.title, "Ask Claude about this", "filtered to it (was \(i))")
        c.handle(.returnKey)
        XCTAssertTrue(c.ask.isActive)
        XCTAssertEqual(c.ask.session?.attachments.map(\.name), ["Report.pdf"])
    }

    // MARK: Escape, ⇧Tab and Backspace

    /// Escape backs out one level at a time: ask mode → the Instant Send search (subject, Send
    /// badge and text still there) → the ordinary launcher → hidden.
    func testEscapeOrderWithASubject() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present([report], c, send)
        c.type("claude summarise")
        XCTAssertTrue(c.ask.isActive)
        c.handle(.escape)
        XCTAssertFalse(c.ask.isActive)
        XCTAssertNotNil(c.subject, "the first Escape leaves ask mode only")
        XCTAssertEqual(c.content.text, "claude summarise")
        XCTAssertTrue(sends(c), "the header shows the subject with its Send badge again")
        c.handle(.escape)
        XCTAssertNil(c.subject, "the second drops the subject")
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(hides, 0)
        c.handle(.escape)
        XCTAssertEqual(hides, 1, "the third hides the panel")
        XCTAssertEqual(h.actionHost.effects, [])
    }

    /// ⇧Tab parks the prompt and chips; dropping the subject forgets them: no chip of a dropped
    /// hold comes back.
    func testDroppingTheSubjectForgetsTheParkedChips() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present([report], c, send)
        try selectClaudeApp(c)
        c.handle(.tab)
        c.ask.typePrompt("summarise")
        c.handle(.backTab)
        XCTAssertFalse(c.ask.isActive)
        XCTAssertNotNil(c.ask.parked)
        XCTAssertEqual(c.content.text, "claude", "⇧Tab puts back the search ask mode was entered from")
        c.handle(.escape)
        XCTAssertNil(c.subject)
        XCTAssertNil(c.ask.parked)
        XCTAssertTrue(c.ask.commandReturn())
        XCTAssertEqual(c.ask.session?.attachments, [])
    }

    /// Backspace in the empty prompt removes the subject's chip (the subject stays held), a second
    /// one leaves; Tab on Claude's row brings the chip back.
    func testBackspaceRemovesTheSubjectsChipThenLeaves() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present([report], c, send)
        try selectClaudeApp(c)
        c.handle(.tab)
        c.handle(.deleteBackwardInEmptyField)
        XCTAssertTrue(c.ask.isActive)
        XCTAssertEqual(c.ask.session?.attachments, [])
        XCTAssertNotNil(c.subject)
        c.handle(.deleteBackwardInEmptyField)
        XCTAssertFalse(c.ask.isActive)
        XCTAssertNotNil(c.subject)
        try selectClaudeApp(c)
        c.handle(.tab)
        XCTAssertEqual(c.ask.session?.attachments.map(\.name), ["Report.pdf"])
    }

    // MARK: The send hook for everything that is not ask mode

    /// With a file held, Return on an app, Claude's own row, a folder and an engine row does what
    /// wave 4 does; ask mode is not involved and no prompt is remembered.
    func testTheSendHookStillWorksForEveryOtherTarget() async throws {
        await h.settleFiles()
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present([report], c, send)
        c.type("safari")
        let safari = try XCTUnwrap(c.selectedItem?.payload.fileURL)
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects.last, .openWith(report, application: safari))

        present([report], c, send)
        try selectClaudeApp(c)
        c.handle(.returnKey)
        XCTAssertFalse(c.ask.isActive, "Return on Claude's row sends the file directly")
        XCTAssertEqual(h.actionHost.effects.last, .openURL(URL(string: "claude://cowork/new?file=%2FFixtures%2FHome%2FDocuments%2FReport.pdf")!))

        present([report], c, send)
        c.type("zeppelin")
        let folder = try XCTUnwrap(c.selectedItem)
        XCTAssertEqual(folder.kind, .folder)
        c.handle(.returnKey)
        XCTAssertEqual(c.mode, .actions, "a folder offers Move and Copy")
        XCTAssertTrue(c.shownActions.first?.title.hasPrefix("Move to") ?? false, "\(c.shownActions.map(\.title))")
        XCTAssertFalse(c.ask.isActive)

        XCTAssertEqual(hides, 2)
        XCTAssertEqual(handoff.recents.prompts, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: AskRecentsStore.file(in: h.storage).path))
    }

    /// ⌘Return in ask mode belongs to the prompt: with files held and a folder row under the
    /// prompt it never files them there.
    func testCommandReturnInAskModeNeverFilesIntoTheFolderBelow() async throws {
        await h.settleFiles()
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        present([report], c, send)
        c.type("zeppelin")
        XCTAssertEqual(c.selectedItem?.kind, .folder)
        XCTAssertTrue(c.ask.commandReturn())
        XCTAssertTrue(c.ask.isActive)
        XCTAssertFalse(c.sendSelection(modifiers: .command))
        XCTAssertFalse(c.sendSelection(modifiers: [.command, .option]))
        XCTAssertFalse(h.actionHost.effects.contains { if case .file = $0 { return true }; return false })
    }

    // MARK: Selected text

    /// With selected text held, "claude explain this" is wave 4's send: the question, then the
    /// selection quoted. Ask mode stays out (keyword, Tab, ⌘Return) and nothing reaches the recent prompts.
    func testRecentPromptsNeverHoldSelectedText() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        let secret = "MARKER selected words"
        presentText(secret, c, send)
        c.type("claude explain this")
        XCTAssertFalse(c.ask.isActive)
        XCTAssertFalse(c.ask.commandReturn())
        XCTAssertEqual(c.selectedItem?.kind, .askPrompt)
        c.handle(.tab)
        XCTAssertFalse(c.ask.isActive, "Tab lists the subject's actions, as wave 4 has it")
        c.handle(.escape)
        c.handle(.returnKey)
        guard case .openURL(let url)? = h.actionHost.effects.last else { return XCTFail("\(h.actionHost.effects)") }
        let sent = url.absoluteString.removingPercentEncoding ?? ""
        XCTAssertTrue(sent.contains("explain this\n\n> MARKER selected words"), sent)
        XCTAssertEqual(handoff.recents.prompts, [])

        // Later, without a subject, a prompt of its own is remembered: and only that.
        c.type("claude why is the sky blue?")
        c.handle(.returnKey)
        XCTAssertEqual(handoff.recents.prompts, ["why is the sky blue?"])
        let stored = (try? String(contentsOf: AskRecentsStore.file(in: h.storage), encoding: .utf8)) ?? ""
        XCTAssertFalse(stored.contains("MARKER"), stored)
    }

    // MARK: ⌘Return in the panel's chord table

    private func keyDown(_ characters: String, _ modifiers: NSEvent.ModifierFlags, keyCode: UInt16, window: Int,
                         isRepeat: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window, context: nil,
                                       characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat,
                                       keyCode: keyCode))
    }

    /// ⌘Return is one of `PanelChord`'s chords (wave 4's one table): it enters ask mode, a held key
    /// does nothing more, the next press hands the prompt over, and with selected text held it goes
    /// on to the field. The panel is made as the app makes it and never ordered front.
    func testCommandReturnIsAPanelChord() throws {
        _ = NSApplication.shared
        XCTAssertEqual(PanelChord.chord(modifiers: .command, characters: "\r"), .commandReturn)
        XCTAssertEqual(PanelChord.chord(modifiers: [.command, .capsLock], characters: "\u{3}"), .commandReturn, "Enter, Caps Lock on")
        XCTAssertNil(PanelChord.chord(modifiers: [.command, .shift], characters: "\r"))
        XCTAssertEqual(PanelChord.chord(modifiers: [.command, .option], characters: "\r"), .commandOptionReturn,
                       "filing: an alias into a held folder row, never ask mode")
        XCTAssertNil(PanelChord.chord(modifiers: [], characters: "\r"))

        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        let panelController = PanelController(launcher: c, theme: Theme.fallback, recorder: nil)
        let handler = try XCTUnwrap(panelController.panel.keyEquivalentHandler)
        let w = panelController.panel.windowNumber
        c.type("why is the sky blue?")
        XCTAssertTrue(handler(try keyDown("\r", .command, keyCode: 36, window: w)))
        XCTAssertTrue(c.ask.isActive)
        XCTAssertEqual(c.ask.session?.prompt, "why is the sky blue?")
        XCTAssertTrue(handler(try keyDown("\r", .command, keyCode: 36, window: w, isRepeat: true)))
        XCTAssertEqual(h.actionHost.effects, [], "the held key hands nothing over")
        XCTAssertTrue(handler(try keyDown("\r", .command, keyCode: 36, window: w)))
        XCTAssertEqual(h.actionHost.effects, [.openURL(URL(string: "claude://claude.ai/new?q=why%20is%20the%20sky%20blue%3F")!)])

        presentText("selected words", c, send)
        c.type("explain")
        XCTAssertFalse(handler(try keyDown("\r", .command, keyCode: 36, window: w)), "selected text: on to the field")
        XCTAssertFalse(c.ask.isActive)
        XCTAssertFalse(panelController.isVisible, "nothing was put on screen")
    }
}
