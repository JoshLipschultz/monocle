import XCTest
@testable import MonocleCore
import MonocleTestSupport

/// Ask mode's pure state (SPEC 15, SPEC 21): switching, chips, Backspace, recent prompts, the hint
/// line's words, what Return hands over, what Escape gives back, the keyword matcher and the store.
@MainActor
final class AskSessionTests: XCTestCase {
    let report = AskAttachment(url: URL(fileURLWithPath: "/tmp/fixture/Report.pdf"), isFolder: false)
    let notes = AskAttachment(url: URL(fileURLWithPath: "/tmp/fixture/Notes"), isFolder: true)

    func testAssistantsAndTheirApps() {
        XCTAssertEqual(AskAssistant.claude.bundleIdentifier, "com.anthropic.claudefordesktop")
        XCTAssertEqual(AskAssistant.gemini.bundleIdentifier, "com.google.GeminiMacOS")
        XCTAssertEqual(AskAssistant.claude.accentHex, "#D97757")
        XCTAssertEqual(AskAssistant.gemini.accentHex, "#6F6AF8")
        XCTAssertEqual(AskAssistant.claude.other, .gemini)
        XCTAssertEqual(AskAssistant.gemini.other, .claude)
    }

    func testAskRowsAreRecognisedByKindProviderAndKey() {
        func row(_ key: String, kind: ItemKind = .askPrompt, provider: ProviderID = "ai") -> Item {
            Item(id: ItemID(provider: provider, key: key), kind: kind, title: "Ask", payload: .text("why"))
        }
        XCTAssertEqual(AskAssistant.of(askRow: row("handoff.claude.ask")), .claude)
        XCTAssertEqual(AskAssistant.of(askRow: row("handoff.gemini.ask")), .gemini)
        XCTAssertNil(AskAssistant.of(askRow: row("handoff.gemini.newchat")))
        XCTAssertNil(AskAssistant.of(askRow: row("handoff.claude.ask", kind: .webSearch)))
        XCTAssertNil(AskAssistant.of(askRow: row("handoff.claude.ask", provider: "other")))
    }

    func testAttachmentsComeFromFileFolderAndProjectRowsOnly() {
        let file = Item(id: ItemID(provider: "files", key: "1"), kind: .file, title: "Report.pdf", payload: .file(report.url))
        let folder = Item(id: ItemID(provider: "files", key: "2"), kind: .folder, title: "Notes", payload: .file(notes.url))
        let app = Item(id: ItemID(provider: "apps", key: "3"), kind: .app, title: "X", payload: .file(URL(fileURLWithPath: "/tmp/X.app")))
        XCTAssertEqual(AskAttachment(item: file), report)
        XCTAssertEqual(AskAttachment(item: folder), notes)
        XCTAssertNil(AskAttachment(item: app))
        let project = Item(id: ItemID(provider: "projects", key: notes.url.path), kind: .project, title: "Notes",
                           payload: .file(notes.url))
        XCTAssertEqual(AskAttachment(item: project), notes, "a project is attached as the folder it is")
        XCTAssertEqual(report.name, "Report.pdf")
    }

    // MARK: State machine

    func testSwitchKeepsPromptAndChips() {
        var s = AskSession(assistant: .claude, prompt: "why is the sky blue?", attachments: [report])
        s.switchAssistant()
        XCTAssertEqual(s.assistant, .gemini)
        XCTAssertEqual(s.prompt, "why is the sky blue?")
        XCTAssertEqual(s.attachments, [report])
        s.switchAssistant()
        XCTAssertEqual(s.assistant, .claude)
    }

    func testChipsAreNotAttachedTwiceAndGoByIndex() {
        var s = AskSession(assistant: .claude)
        s.attach(report)
        s.attach(report)
        s.attach(notes)
        XCTAssertEqual(s.attachments, [report, notes])
        s.removeAttachment(at: 5)
        XCTAssertEqual(s.attachments.count, 2)
        s.removeAttachment(at: 0)
        XCTAssertEqual(s.attachments, [notes])
    }

    func testBackspaceInTheEmptyPromptRemovesTheLastChipThenLeaves() {
        var s = AskSession(assistant: .claude, attachments: [report, notes])
        XCTAssertEqual(s.deleteBackwardInEmptyPrompt(), .removedChip)
        XCTAssertEqual(s.attachments, [report])
        XCTAssertEqual(s.deleteBackwardInEmptyPrompt(), .removedChip)
        XCTAssertEqual(s.attachments, [])
        XCTAssertEqual(s.deleteBackwardInEmptyPrompt(), .leave)
    }

    func testEscapeGivesTheTextBackAsOneLine() {
        var s = AskSession(assistant: .claude, prompt: "first line\nsecond", entry: .other)
        XCTAssertEqual(s.searchText(), "first line second")
        XCTAssertEqual(s.searchText(byBackspace: true), "")
        s = AskSession(assistant: .claude, prompt: "code", entry: .keyword("Claude"))
        XCTAssertEqual(s.searchText(), "Claude code", "the keyword as typed comes back with the text")
        XCTAssertEqual(s.searchText(byBackspace: true), "Claude", "Backspace undoes the space that entered")
        s.prompt = ""
        XCTAssertEqual(s.searchText(), "Claude")
    }

    func testRequestIsTrimmedAndNeedsTextOrAChip() {
        var s = AskSession(assistant: .gemini, prompt: "  \n ")
        XCTAssertNil(s.request, "white space alone is nothing to send")
        s.prompt = "  why?\n"
        XCTAssertEqual(s.request, AskRequest(assistant: .gemini, prompt: "why?"))
        s = AskSession(assistant: .claude, prompt: "", attachments: [report, notes])
        let r = try? XCTUnwrap(s.request)
        XCTAssertEqual(r?.prompt, "")
        XCTAssertEqual(r?.filePaths, ["/tmp/fixture/Report.pdf"])
        XCTAssertEqual(r?.folderPaths, ["/tmp/fixture/Notes"])
    }

    // MARK: Recent prompts

    func testRecentsShowWhileThePromptIsEmptyAndTypingFiltersThem() {
        var s = AskSession(assistant: .claude, recents: ["a", "b", "c"], maxRecentRows: 2)
        XCTAssertEqual(s.shownRecents, ["a", "b"])
        XCTAssertEqual(s.selectedRecent, 0)
        XCTAssertTrue(s.moveRecentSelection(by: 1))
        XCTAssertEqual(s.selectedRecent, 1)
        XCTAssertFalse(s.moveRecentSelection(by: 1), "never wraps")
        s.prompt = "x"
        XCTAssertEqual(s.shownRecents, [], "nothing contains x")
        XCTAssertNil(s.selectedRecent)
        s.prompt = ""
        XCTAssertEqual(s.shownRecents, ["a", "b"])
        XCTAssertEqual(s.selectedRecent, 0, "the selection starts at the top again")
        s.moveRecentSelection(by: 1)
        XCTAssertTrue(s.acceptSelectedRecent())
        XCTAssertEqual(s.prompt, "b", "picking a recent prompt puts it in the field to edit")
        XCTAssertEqual(s.shownRecents, [], "the prompt itself is not offered back")
        XCTAssertNil(s.selectedRecent, "Return now hands it over")
    }

    func testTypingFiltersTheRecentsWithoutHighlightingOne() {
        let recents = ["Plan a trip to Zürich", "What changed in Swift?", "why is the sky blue?", "Swift concurrency"]
        var s = AskSession(assistant: .claude, recents: recents)
        s.prompt = "swift"
        XCTAssertEqual(s.shownRecents, ["What changed in Swift?", "Swift concurrency"], "case-insensitive, anywhere in the prompt")
        XCTAssertNil(s.selectedRecent, "Return hands the typed prompt over")
        XCTAssertEqual(s.hint, "Return opens Claude with this filled in · ⌥Return switches to Gemini")
        s.prompt = "  zurich "
        XCTAssertEqual(s.shownRecents, ["Plan a trip to Zürich"], "accents ignored, spaces trimmed")
        XCTAssertFalse(s.moveRecentSelection(by: -1), "↑ from no highlight stays in the field")
        XCTAssertTrue(s.moveRecentSelection(by: 1), "↓ highlights the first row")
        XCTAssertEqual(s.selectedRecent, 0)
        XCTAssertEqual(s.hint, "Return puts the recent prompt in the field to edit · ⌥Return switches to Gemini")
        XCTAssertTrue(s.moveRecentSelection(by: -1), "↑ from the first row goes back to the field")
        XCTAssertNil(s.selectedRecent)
        s.prompt = "Swift concurrency"
        XCTAssertEqual(s.shownRecents, [], "an exact match is the prompt itself")
    }

    func testWithAChipTheRecentsShowButNoneIsHighlighted() {
        var s = AskSession(assistant: .claude, attachments: [report], recents: ["a", "b"])
        XCTAssertEqual(s.shownRecents, ["a", "b"])
        XCTAssertNil(s.selectedRecent, "Return sends the chip, so no row looks chosen")
        XCTAssertEqual(s.hint, "Return opens Claude with this file attached · ⌥Return switches to Gemini")
        XCTAssertTrue(s.moveRecentSelection(by: 1))
        XCTAssertEqual(s.selectedRecent, 0)
        XCTAssertEqual(s.deleteBackwardInEmptyPrompt(), .removedChip)
        XCTAssertEqual(s.selectedRecent, 0, "without chips the first row is Return's again")
        s.attach(report)
        XCTAssertNil(s.selectedRecent)
    }

    // MARK: Hint line

    func testHintsAreTheMockupWords() {
        var s = AskSession(assistant: .claude, prompt: "why is the sky blue?")
        XCTAssertEqual(s.hint, "Return opens Claude with this filled in · ⌥Return switches to Gemini")
        s.switchAssistant()
        XCTAssertEqual(s.hint, "Return opens a new Gemini chat with this on the clipboard · ⌥Return switches to Claude")
        s = AskSession(assistant: .claude, prompt: "", recents: ["why is the sky blue?"])
        XCTAssertEqual(s.placeholder, "Ask Claude")
        XCTAssertEqual(s.hint, "Type a prompt, or pick a recent one · ⌥Return switches to Gemini")
    }

    func testClaudeWithAChipAndAPromptSaysThePromptGoesOnTheClipboard() {
        // SPEC 21, correction at merge: no confirmed Claude route carries text and files together.
        // Cowork takes the files and AskHandoffService puts the prompt on the clipboard; the hint
        // says so in the owner's words and never "with this filled in".
        var s = AskSession(assistant: .claude, prompt: "Summarise the findings and list the three biggest risks", attachments: [report])
        XCTAssertEqual(s.hint, "Return opens Claude with the files · your prompt is on the clipboard · ⌥Return switches to Gemini")
        XCTAssertFalse(s.hint.contains("filled in"))
        s.attach(AskAttachment(url: URL(fileURLWithPath: "/tmp/fixture/Notes"), isFolder: true))
        XCTAssertEqual(s.hint, "Return opens Claude with the files · your prompt is on the clipboard · ⌥Return switches to Gemini")
        s.prompt = "  "
        XCTAssertFalse(s.hint.contains("clipboard"), "no prompt: nothing is copied, so the line does not say so")
        XCTAssertEqual(s.hint, "Return opens Claude with these items attached · ⌥Return switches to Gemini",
                       "a file and a folder are items")
    }

    func testTheChipsClauseCallsAFolderAFolder() {
        let budget = AskAttachment(url: URL(fileURLWithPath: "/tmp/fixture/Budget.xlsx"), isFolder: false)
        let shed = AskAttachment(url: URL(fileURLWithPath: "/tmp/fixture/Shed"), isFolder: true)
        XCTAssertEqual(AskSession.filesOnlyClause([report]), "Return opens Claude with this file attached")
        XCTAssertEqual(AskSession.filesOnlyClause([notes]), "Return opens Claude with this folder attached")
        XCTAssertEqual(AskSession.filesOnlyClause([report, budget]), "Return opens Claude with these files attached")
        XCTAssertEqual(AskSession.filesOnlyClause([notes, shed]), "Return opens Claude with these folders attached")
        XCTAssertEqual(AskSession.filesOnlyClause([report, budget, shed]), "Return opens Claude with these items attached")
    }

    /// Integrator (review): HandoffKit cuts Claude's prefill at 14,000 UTF-16 units; the hint says
    /// so instead of "with this filled in". The prompt is measured as Return hands it over (trimmed).
    func testALongClaudePromptSaysOnlyTheFirstCharactersAreFilledIn() {
        var s = AskSession(assistant: .claude, prompt: String(repeating: "a", count: 14_000) + "   \n",
                           prefillLimits: [.claude: 14_000])
        XCTAssertEqual(s.hint, "Return opens Claude with this filled in · ⌥Return switches to Gemini", "exactly the limit, once trimmed")
        s.prompt = String(repeating: "a", count: 14_001)
        XCTAssertEqual(s.hint, "Return opens Claude with the first 14,000 characters filled in · ⌥Return switches to Gemini")
        s.switchAssistant()
        XCTAssertEqual(s.hint, "Return opens a new Gemini chat with this on the clipboard · ⌥Return switches to Claude",
                       "the clipboard is never cut")
        s.switchAssistant()
        s.attach(report)
        XCTAssertEqual(s.hint, "Return opens Claude with the files · your prompt is on the clipboard · ⌥Return switches to Gemini",
                       "with files the prompt goes on the clipboard, whole")
    }

    /// Integrator (review): only invisible characters is no prompt, as HandoffKit sees it.
    func testAPromptOfInvisibleCharactersIsBlank() {
        XCTAssertTrue(AskSession.isBlank("\u{200B}\u{200B}"))
        XCTAssertTrue(AskSession.isBlank(" \u{2060}\n\u{FE0F}\u{0007}"))
        XCTAssertFalse(AskSession.isBlank("\u{200B}a"))
        XCTAssertFalse(AskSession.isBlank("?"))
        var s = AskSession(assistant: .claude, prompt: "\u{200B}\u{200B}")
        XCTAssertNil(s.request)
        XCTAssertEqual(s.hint, "Type a prompt · ⌥Return switches to Gemini")
        s.attach(report)
        XCTAssertEqual(s.request?.prompt, "", "nothing invisible goes on the clipboard")
    }

    /// Integrator (review): ⌥Return does not move to an assistant that is not installed.
    func testSwitchingToAnAssistantThatIsNotInstalledDoesNothing() {
        var s = AskSession(assistant: .claude, prompt: "x", available: [.claude])
        XCTAssertFalse(s.switchAssistant())
        XCTAssertEqual(s.assistant, .claude)
        XCTAssertEqual(s.hint, "Return opens Claude with this filled in")
    }

    func testHintsForStatesTheMockupsDoNotShow() {
        var s = AskSession(assistant: .claude, prompt: "")
        XCTAssertEqual(s.hint, "Type a prompt · ⌥Return switches to Gemini")
        s = AskSession(assistant: .gemini, prompt: "x", attachments: [report])
        XCTAssertEqual(s.hint, "Gemini can’t take files from Monocle yet · remove them to send the text · ⌥Return switches to Claude")
        s = AskSession(assistant: .gemini, prompt: "", attachments: [report])
        XCTAssertEqual(s.hint, "Gemini can’t take files from Monocle yet · ⌥Return switches to Claude", "no text to send")
        s = AskSession(assistant: .claude, prompt: "", attachments: [report])
        XCTAssertEqual(s.hint, "Return opens Claude with this file attached · ⌥Return switches to Gemini")
        s = AskSession(assistant: .claude, prompt: "x", available: [.claude])
        XCTAssertEqual(s.hint, "Return opens Claude with this filled in", "no switch to an app that is not installed")
        s = AskSession(assistant: .gemini, prompt: "x", available: [.claude])
        XCTAssertEqual(s.hint, "Gemini is not installed · ⌥Return switches to Claude")
        s.setNotice("Gemini is not installed")
        XCTAssertEqual(s.hint, "Gemini is not installed")
        s.prompt = "xy"
        XCTAssertEqual(s.hint, "Gemini is not installed · ⌥Return switches to Claude", "an edit clears the notice")
    }

    // MARK: Keywords

    func testKeywordsEnterWithTheTextAfterThem() {
        let keywords = [ProviderKeyword(prefix: "ask", requiresSpace: true, exclusive: false),
                        ProviderKeyword(prefix: "claude", requiresSpace: true, exclusive: false),
                        ProviderKeyword(prefix: "gemini", requiresSpace: true, exclusive: false)]
        let m = AskKeywordMatcher(keywords: keywords, overrides: [])
        XCTAssertNil(m.match("claude"), "no space yet")
        XCTAssertNil(m.match("claudette x"))
        XCTAssertNil(m.match("why is the sky blue"))
        let claude = m.match("Claude  why")
        XCTAssertEqual(claude?.assistant, .some(.claude))
        XCTAssertEqual(claude?.typedWord, "Claude")
        XCTAssertEqual(claude?.rest, "why")
        XCTAssertEqual(m.match("gemini ")?.assistant, .some(.gemini))
        XCTAssertEqual(m.match("gemini ")?.rest, "")
        let ask = m.match("ask why")
        XCTAssertNotNil(ask)
        XCTAssertEqual(ask?.assistant, .some(nil), "ask: the default assistant")
    }

    func testRenamedAndSwitchedOffKeywordsAreFollowed() {
        let keywords = [ProviderKeyword(prefix: "ask", requiresSpace: true, exclusive: false),
                        ProviderKeyword(prefix: "claude", requiresSpace: true, exclusive: false)]
        let m = AskKeywordMatcher(keywords: keywords, overrides: [
            KeywordOverride(provider: "ai", keyword: "claude", change: .rename("cl")),
            KeywordOverride(provider: "ai", keyword: "ask", change: .disable),
        ])
        XCTAssertEqual(m.match("cl why")?.assistant, .some(.claude))
        XCTAssertNil(m.match("claude why"))
        XCTAssertNil(m.match("ask why"))
    }

    // MARK: The store

    func testRecentPromptsPersistBoundedAndClear() throws {
        let storage = TemporaryStorage.make("ask-recents")
        defer { TemporaryStorage.remove(storage) }
        let file = AskRecentsStore.file(in: storage)
        XCTAssertTrue(file.path.hasPrefix(storage.url.path), "kept under the storage root")
        let store = AskRecentsStore(file: file)
        XCTAssertEqual(store.prompts, [])
        store.record("first")
        store.record("  second \n")
        store.record("first")
        store.record("   ")
        XCTAssertEqual(store.prompts, ["first", "second"], "newest first, trimmed, once each, blanks not kept")
        XCTAssertEqual(AskRecentsStore(file: file).prompts, ["first", "second"], "read back from disk")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600, "the user's prompts are readable by this account only")
        store.record("third")
        let after = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(after?.intValue, 0o600, "still after the atomic write replaced the file")
        let names = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        XCTAssertEqual(names, [file.lastPathComponent], "no temporary file is left beside it")

        for i in 0..<(AskRecentsStore.maxCount + 10) { store.record("p\(i)") }
        XCTAssertEqual(store.prompts.count, AskRecentsStore.maxCount)
        XCTAssertEqual(store.prompts.first, "p\(AskRecentsStore.maxCount + 9)")
        store.record(String(repeating: "x", count: AskRecentsStore.maxLength + 100))
        XCTAssertEqual(store.prompts.first?.count, AskRecentsStore.maxLength)

        store.clear()
        XCTAssertEqual(store.prompts, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(AskRecentsStore(file: file).prompts, [])
    }

    func testAMalformedFileReadsAsEmpty() throws {
        let storage = TemporaryStorage.make("ask-recents-bad")
        defer { TemporaryStorage.remove(storage) }
        let file = AskRecentsStore.file(in: storage)
        try storage.write(Data("not json".utf8), to: file)
        XCTAssertEqual(AskRecentsStore(file: file).prompts, [])
    }
}
