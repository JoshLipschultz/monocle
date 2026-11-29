import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleUI

/// The hand-off as ask mode sees it: records what Return hands over and answers with `outcome`.
/// Nothing is opened.
@MainActor
final class FakeAskHandoff: AskHandoff {
    var defaultAssistant: AskAssistant = .claude
    var installed: Set<AskAssistant> = [.claude, .gemini]
    var apps: [AskAssistant: URL] = [.claude: URL(fileURLWithPath: "/Fixtures/Applications/Claude.app", isDirectory: true),
                                     .gemini: URL(fileURLWithPath: "/Fixtures/Applications/Gemini.app", isDirectory: true)]
    var outcome: ActionOutcome = .dismiss
    private(set) var submitted: [AskRequest] = []
    let recents: AskRecentsStore
    var onAskAbout: (@MainActor (AskAssistant, AskAttachment) -> Bool)?

    init(recents: AskRecentsStore) { self.recents = recents }

    func isAvailable(_ assistant: AskAssistant) -> Bool { installed.contains(assistant) }
    var prefillLimits: [AskAssistant: Int] = [.claude: 14_000]
    func prefillLimit(for assistant: AskAssistant) -> Int? { prefillLimits[assistant] }
    func applicationURL(for assistant: AskAssistant) -> URL? { installed.contains(assistant) ? apps[assistant] : nil }
    func submit(_ request: AskRequest, host: any ActionHost) -> ActionOutcome {
        submitted.append(request)
        return outcome
    }
}

/// Rows shaped like MonocleAI's: "Ask Claude: <text>" / "Ask Gemini: <text>" (kind ai.prompt, provider "ai") under
/// the keywords ask, claude and gemini or for text that reads like a question, and a web search.
@MainActor
final class FakeAskProvider: Provider {
    let id: ProviderID = AskAssistant.providerID
    let keywords = [ProviderKeyword(prefix: "ask", requiresSpace: true, exclusive: false, title: "Ask"),
                    ProviderKeyword(prefix: "claude", requiresSpace: true, exclusive: false, title: "Ask Claude"),
                    ProviderKeyword(prefix: "gemini", requiresSpace: true, exclusive: false, title: "Ask Gemini")]
    var appIcons: [AskAssistant: ItemIcon] = [:]

    func query(_ query: Query, into results: inout [Candidate]) {
        let text = query.text
        guard !text.isEmpty else { return }
        var assistants = AskAssistant.allCases
        if let k = query.keyword {
            if k.prefix == "claude" { assistants = [.claude] } else if k.prefix == "gemini" { assistants = [.gemini] }
        } else if !(text.hasSuffix("?") || text.split(separator: " ").count >= 3) {
            assistants = []
        }
        for (i, a) in assistants.enumerated() {
            results.append(Candidate(item: Item(id: ItemID(provider: id, key: "handoff.\(a.rawValue).ask"), kind: .askPrompt,
                                                title: "Ask \(a.displayName): \(text)", icon: appIcons[a] ?? .symbol("text.bubble"),
                                                payload: .text(text)),
                                     score: 100 - Int32(i), pin: PinLevel.fallback))
        }
        results.append(Candidate(item: Item(id: ItemID(provider: id, key: "web"), kind: .webSearch,
                                            title: "Search the Web for “\(text)”", icon: .symbol("magnifyingglass")),
                                 score: 0, pin: PinLevel.fallback))
    }
    func item(for id: ItemID) -> Item? { nil }
}

/// One file row, "Report.pdf".
@MainActor
final class FileRowProvider: Provider {
    let id: ProviderID = "files"
    func query(_ query: Query, into results: inout [Candidate]) {
        guard "report.pdf".hasPrefix(query.text.lowercased()), !query.text.isEmpty else { return }
        results.append(Candidate(item: Item(id: ItemID(provider: id, key: "r"), kind: .file, title: "Report.pdf",
                                            icon: .fileIcon(path: "/tmp/fixture/Report.pdf"),
                                            payload: .file(URL(fileURLWithPath: "/tmp/fixture/Report.pdf"))), score: 10_000))
    }
    func item(for id: ItemID) -> Item? { nil }
}

/// MonocleAI's "Ask Claude about this", over the fake hand-off.
@MainActor
final class AskAboutFake: ActionProvider {
    let handoff: FakeAskHandoff
    init(handoff: FakeAskHandoff) { self.handoff = handoff }
    func actions(for context: ActionContext) -> [Action] {
        guard let a = AskAttachment(item: context.item), let enter = handoff.onAskAbout else { return [] }
        return [Action(id: "ask.claude.about", title: "Ask Claude about this", countsAsPick: false) { _ in
            enter(.claude, a) ? .keepOpen : .failed("no")
        }]
    }
}

@MainActor
final class AskModeTests: XCTestCase {
    private var storage: StorageRoot!
    private var handoff: FakeAskHandoff!
    private var provider: FakeAskProvider!
    private let report = AskAttachment(url: URL(fileURLWithPath: "/tmp/fixture/Report.pdf"), isFolder: false)
    private let notes = AskAttachment(url: URL(fileURLWithPath: "/tmp/fixture/Notes"), isFolder: true)

    override func tearDown() async throws {
        if let storage { TemporaryStorage.remove(storage) }
        storage = nil
        handoff = nil
    }

    private func launcher(theme name: String = "System Light", renderer: IconCache.Renderer? = nil) throws -> (LauncherController, IconCache) {
        storage = TemporaryStorage.make("monocle-ask-ui")
        handoff = FakeAskHandoff(recents: AskRecentsStore(file: AskRecentsStore.file(in: storage)))
        provider = FakeAskProvider()
        let theme = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find(name))
        let icons = IconCache(renderer: renderer ?? { icon, px in syntheticIcon(icon, px) })
        let pipeline = QueryPipeline(providers: [provider], ranker: RecordingRanker())
        let c = LauncherController(theme: theme, visibleRows: 9, scale: 2, pipeline: pipeline, actions: ActionRegistry(),
                                   icons: icons, actionHost: RecordingHost(),
                                   clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)), settleDelay: 0)
        c.ask.handoff = handoff
        return (c, icons)
    }

    private func session(_ c: LauncherController) throws -> AskSession { try XCTUnwrap(c.ask.session) }

    // MARK: Entering

    func testKeywordAndSpaceEnterWithTheTextAfterIt() throws {
        let (c, _) = try launcher()
        c.type("claude")
        XCTAssertFalse(c.ask.isActive, "no space yet")
        c.type("claude why is the sky blue")
        XCTAssertTrue(c.ask.isActive)
        XCTAssertEqual(try session(c).assistant, .claude)
        XCTAssertEqual(try session(c).prompt, "why is the sky blue")
        XCTAssertEqual(c.ask.panel?.textView.string, "why is the sky blue")
        c.reset()
        XCTAssertFalse(c.ask.isActive)

        c.type("gemini ")
        XCTAssertEqual(try session(c).assistant, .gemini)
        XCTAssertEqual(try session(c).prompt, "")
        c.reset()
        handoff.defaultAssistant = .gemini
        c.type("ask why")
        XCTAssertEqual(try session(c).assistant, .gemini, "ask: the default assistant")
    }

    func testKeywordForAnAppThatIsNotInstalledStaysASearch() throws {
        let (c, _) = try launcher()
        handoff.installed = [.claude]
        c.type("gemini why")
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(c.content.text, "gemini why")
        handoff.defaultAssistant = .gemini
        c.type("ask why")
        XCTAssertEqual(try session(c).assistant, .claude, "ask: the one that is installed")
    }

    func testRenamedKeywordEntersAndTheOldOneDoesNot() throws {
        let (c, _) = try launcher()
        c.pipeline.keywordOverrides = [KeywordOverride(provider: "ai", keyword: "claude", change: .rename("cl"))]
        c.type("claude why")
        XCTAssertFalse(c.ask.isActive)
        c.type("cl why")
        XCTAssertTrue(c.ask.isActive)
        XCTAssertEqual(try session(c).entry, .keyword("cl"))
    }

    func testTabOnAnAskRowEntersWithTheTypedText() throws {
        let (c, _) = try launcher()
        c.type("why is the sky blue?")
        XCTAssertEqual(c.selectedItem?.title, "Ask Claude: why is the sky blue?", "MonocleAI's own title")
        XCTAssertEqual(c.headerName, "Ask Claude", "the item header until ask mode starts (mockup 1), the name alone")
        XCTAssertEqual(c.content.list.shownRows.first?.title, "Ask Claude")
        XCTAssertEqual(c.content.list.shownDetails.map(\.subtitle), [AskMode.commandReturnHint, "", ""])
        XCTAssertEqual(c.content.list.shownDetails.map(\.browsable), [true, true, false])
        c.handle(.down)
        c.handle(.tab)
        XCTAssertEqual(try session(c).assistant, .gemini)
        XCTAssertEqual(try session(c).prompt, "why is the sky blue?")
    }

    func testCommandReturnEntersWithTheDefaultAssistant() throws {
        let (c, _) = try launcher()
        XCTAssertTrue(AskMode.isCommandReturn(modifiers: .command, characters: "\r"))
        XCTAssertTrue(AskMode.isCommandReturn(modifiers: [.command, .capsLock], characters: "\u{3}"))
        XCTAssertFalse(AskMode.isCommandReturn(modifiers: [.command, .shift], characters: "\r"))
        XCTAssertFalse(AskMode.isCommandReturn(modifiers: [], characters: "\r"))
        c.type("hello there")
        XCTAssertTrue(c.ask.commandReturn())
        XCTAssertEqual(try session(c).assistant, .claude)
        XCTAssertEqual(try session(c).prompt, "hello there")
        // In ask mode ⌘Return hands the prompt over.
        XCTAssertTrue(c.ask.commandReturn())
        XCTAssertEqual(handoff.submitted, [AskRequest(assistant: .claude, prompt: "hello there")])
    }

    func testAskAboutThisEntersWithAChipAndAddsMore() throws {
        let (c, _) = try launcher()
        let enter = try XCTUnwrap(handoff.onAskAbout)
        XCTAssertTrue(enter(.claude, report))
        XCTAssertEqual(try session(c).attachments, [report])
        XCTAssertTrue(enter(.claude, notes))
        XCTAssertEqual(try session(c).attachments, [report, notes])
    }

    func testAnInstantSendFileRidesAlongAsAChip() throws {
        let (c, _) = try launcher()
        let file = Item(id: ItemID(provider: "files", key: "r"), kind: .file, title: "Report.pdf", payload: .file(report.url))
        c.present(subject: LauncherSubject(item: file, title: "Report.pdf"))
        c.type("claude summarise")
        XCTAssertEqual(try session(c).attachments, [report])
        XCTAssertEqual(try session(c).prompt, "summarise")
    }

    // MARK: Keys in ask mode

    func testOptionReturnSwitchesKeepingTheText() throws {
        let (c, _) = try launcher()
        c.type("claude why")
        XCTAssertTrue(c.ask.perform(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))))
        XCTAssertEqual(try session(c).assistant, .gemini)
        XCTAssertEqual(try session(c).prompt, "why")
        XCTAssertEqual(try session(c).hint,
                       "Return opens a new Gemini chat with this on the clipboard · ⌥Return switches to Claude")
        XCTAssertEqual(c.ask.panel?.accent, AskMetrics.accent(.gemini, theme: c.content.style.theme))
        c.ask.perform(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
        XCTAssertEqual(try session(c).assistant, .claude)
    }

    func testEscapeReturnsToSearchKeepingTheText() throws {
        let (c, _) = try launcher()
        c.type("why is the sky blue?")
        c.handle(.tab)
        c.ask.typePrompt("why is the sky blue? and\nsunsets")
        XCTAssertTrue(c.ask.perform(#selector(NSResponder.cancelOperation(_:))))
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(c.content.text, "why is the sky blue? and sunsets")
        XCTAssertEqual(c.itemQuery, "why is the sky blue? and sunsets")
        XCTAssertFalse(c.content.field.superview?.isHidden ?? true, "the launcher's own body is back")
        XCTAssertNil(c.ask.panel?.superview)
        c.handle(.escape)
        XCTAssertEqual(c.content.text, "", "a second Escape hides (and resets)")
    }

    func testEscapeAfterAKeywordGivesTheKeywordBackAndHoldsItBack() throws {
        let (c, _) = try launcher()
        c.type("claude code")
        XCTAssertTrue(c.ask.isActive)
        c.handle(.escape)
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(c.content.text, "claude code", "the search for “claude code” can still be made")
        c.type("claude codes")
        XCTAssertFalse(c.ask.isActive, "held back while it stays the first word")
        c.type("gemini x")
        XCTAssertTrue(c.ask.isActive, "another first word ends the hold")
    }

    func testBackspaceRemovesChipsThenLeaves() throws {
        let (c, _) = try launcher()
        _ = handoff.onAskAbout?(.claude, report)
        _ = handoff.onAskAbout?(.claude, notes)
        let delete = #selector(NSResponder.deleteBackward(_:))
        XCTAssertTrue(c.ask.perform(delete))
        XCTAssertEqual(try session(c).attachments, [report])
        XCTAssertTrue(c.ask.perform(delete))
        XCTAssertEqual(try session(c).attachments, [])
        XCTAssertTrue(c.ask.perform(delete))
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(c.content.text, "")
    }

    func testBackspaceAfterAKeywordPutsTheWordBackWithoutReentering() throws {
        let (c, _) = try launcher()
        c.type("claude ")
        XCTAssertTrue(c.ask.isActive)
        XCTAssertFalse(c.ask.perform(#selector(NSResponder.deleteBackward(_:)), hasMarkedText: true), "an input method keeps it")
        XCTAssertTrue(c.ask.perform(#selector(NSResponder.deleteBackward(_:))))
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(c.content.text, "claude")
        c.type("claude ")
        XCTAssertFalse(c.ask.isActive, "“claude ” right after Backspace stays text, as a scope keyword does")
    }

    func testBackspaceWithTextIsTheTextViewsOwn() throws {
        let (c, _) = try launcher()
        c.type("claude why")
        XCTAssertFalse(c.ask.perform(#selector(NSResponder.deleteBackward(_:))))
        XCTAssertTrue(c.ask.isActive)
    }

    func testReturnHandsOverRemembersAndHides() throws {
        let (c, _) = try launcher()
        var hidden = 0
        c.onRequestHide = { hidden += 1; c.reset() }
        c.type("claude why is the sky blue?")
        XCTAssertFalse(c.ask.perform(#selector(NSResponder.insertNewline(_:)), modifiers: .shift), "⇧Return is a new line")
        XCTAssertTrue(c.ask.perform(#selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(handoff.submitted, [AskRequest(assistant: .claude, prompt: "why is the sky blue?")])
        XCTAssertEqual(hidden, 1)
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(handoff.recents.prompts, ["why is the sky blue?"])
    }

    func testAFailedHandOverSaysWhyAndStays() throws {
        let (c, _) = try launcher()
        handoff.outcome = .failed("Gemini can’t take files from Monocle yet")
        _ = handoff.onAskAbout?(.claude, report)
        c.ask.switchAssistant()
        c.ask.typePrompt("x")
        c.handle(.returnKey)
        XCTAssertTrue(c.ask.isActive)
        XCTAssertEqual(try session(c).hint, "Gemini can’t take files from Monocle yet")
        XCTAssertEqual(handoff.recents.prompts, [], "nothing handed over, nothing remembered")
    }

    /// A notice from the hand-over is said on ask mode's hint line, as `.failed` is.
    func testANoticeFromTheHandOverIsItsHint() throws {
        let (c, _) = try launcher()
        handoff.outcome = .notice(.failure("Claude is busy"))
        c.type("claude why?")
        c.handle(.returnKey)
        XCTAssertTrue(c.ask.isActive)
        XCTAssertEqual(try session(c).hint, "Claude is busy")
    }

    func testReturnWithNothingToSendDoesNothing() throws {
        let (c, _) = try launcher()
        c.type("claude   ")
        c.handle(.returnKey)
        XCTAssertEqual(handoff.submitted, [])
        XCTAssertTrue(c.ask.isActive)
    }

    func testRecentPromptsAreRowsWhileThePromptIsEmpty() throws {
        let (c, _) = try launcher()
        for p in ["Plan a trip", "What changed in Swift?", "why is the sky blue?"] { handoff.recents.record(p) }
        c.type("claude ")
        XCTAssertEqual(try session(c).shownRecents, ["why is the sky blue?", "What changed in Swift?", "Plan a trip"])
        XCTAssertEqual(c.ask.panel?.recentList.shownRows.map(\.title), ["why is the sky blue?", "What changed in Swift?", "Plan a trip"])
        XCTAssertEqual(try session(c).hint, "Type a prompt, or pick a recent one · ⌥Return switches to Gemini")
        XCTAssertTrue(c.ask.perform(#selector(NSResponder.moveDown(_:))))
        XCTAssertEqual(try session(c).selectedRecent, 1)
        c.handle(.returnKey)
        XCTAssertEqual(try session(c).prompt, "What changed in Swift?", "Return puts it in the field to edit")
        XCTAssertEqual(c.ask.panel?.textView.string, "What changed in Swift?")
        XCTAssertEqual(handoff.submitted, [])
        XCTAssertEqual(c.ask.panel?.recentList.isHidden, true)
        XCTAssertFalse(c.ask.perform(#selector(NSResponder.moveDown(_:))), "without rows the arrows move the caret")
    }

    func testTypingFiltersTheRecentRowsAndReturnStillHandsOver() throws {
        let (c, _) = try launcher()
        for p in ["Plan a trip", "What changed in Swift?", "Swift concurrency"] { handoff.recents.record(p) }
        c.type("claude ")
        c.ask.typePrompt("swift")
        XCTAssertEqual(c.ask.panel?.recentList.shownRows.map(\.title), ["Swift concurrency", "What changed in Swift?"],
                       "typing filters the recent prompts (README)")
        XCTAssertEqual(c.ask.panel?.recentList.isHidden, false)
        XCTAssertNil(try session(c).selectedRecent)
        c.handle(.returnKey)
        XCTAssertEqual(handoff.submitted, [AskRequest(assistant: .claude, prompt: "swift")], "Return sends what was typed")
    }

    func testDownThenReturnPicksAFilteredRecentRow() throws {
        let (c, _) = try launcher()
        for p in ["What changed in Swift?", "Swift concurrency"] { handoff.recents.record(p) }
        c.type("claude swi")
        XCTAssertTrue(c.ask.perform(#selector(NSResponder.moveDown(_:))))
        XCTAssertEqual(try session(c).selectedRecent, 0)
        c.handle(.returnKey)
        XCTAssertEqual(try session(c).prompt, "Swift concurrency")
        XCTAssertEqual(c.ask.panel?.textView.string, "Swift concurrency")
        XCTAssertEqual(handoff.submitted, [])
        c.ask.typePrompt("Swift\nconcurrency")
        XCTAssertFalse(c.ask.perform(#selector(NSResponder.moveDown(_:))), "in a prompt of several lines the arrows move the caret")
    }

    func testWithAChipNoRecentRowIsHighlightedAndReturnSendsTheChip() throws {
        let (c, _) = try launcher()
        handoff.recents.record("why is the sky blue?")
        _ = handoff.onAskAbout?(.claude, report)
        XCTAssertEqual(try session(c).shownRecents, ["why is the sky blue?"])
        XCTAssertNil(try session(c).selectedRecent, "the row does not look chosen while Return sends the file")
        c.handle(.returnKey)
        XCTAssertEqual(handoff.submitted, [AskRequest(assistant: .claude, prompt: "", attachments: [report])])
    }

    func testShiftTabParksThePromptAndChipsForTheNextEntry() throws {
        let (c, _) = try launcher()
        c.type("why is the sky blue?")
        XCTAssertTrue(c.ask.commandReturn())
        _ = handoff.onAskAbout?(.claude, report)
        c.ask.typePrompt("compare these")
        XCTAssertTrue(c.ask.perform(#selector(NSResponder.insertBacktab(_:))))
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(c.content.text, "why is the sky blue?", "back to the same search, to pick another result")
        XCTAssertEqual(c.itemQuery, "why is the sky blue?")
        XCTAssertTrue(c.ask.commandReturn())
        XCTAssertEqual(try session(c).prompt, "compare these", "the parked prompt wins over the search text")
        XCTAssertTrue(c.ask.perform(#selector(NSResponder.insertBacktab(_:))))
        _ = handoff.onAskAbout?(.claude, notes)
        XCTAssertEqual(try session(c).attachments, [report, notes])
        XCTAssertEqual(try session(c).prompt, "compare these")
        c.reset()
        _ = handoff.onAskAbout?(.claude, notes)
        XCTAssertEqual(try session(c).attachments, [notes], "hiding forgets what was parked")
    }

    func testAThemeChangeWhileAskingRestylesThePanel() throws {
        let (c, _) = try launcher(theme: "System Light")
        c.type("claude why")
        let dark = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find("System Dark"))
        c.apply(theme: dark, scale: 2)
        XCTAssertTrue(c.ask.isActive)
        XCTAssertEqual(c.ask.panel?.style.theme, c.content.style.theme, "restyled at once, not on the next entry")
        XCTAssertEqual(c.ask.panel?.accent, AskMetrics.accent(.claude, theme: dark))
    }

    func testNewTextAfterShiftTabIsANewPromptWithTheParkedChips() throws {
        let (c, _) = try launcher()
        _ = handoff.onAskAbout?(.claude, report)
        c.ask.typePrompt("compare these")
        c.ask.perform(#selector(NSResponder.insertBacktab(_:)))
        c.type("a different question entirely")
        XCTAssertTrue(c.ask.commandReturn())
        XCTAssertEqual(try session(c).prompt, "a different question entirely", "what was typed is not dropped")
        XCTAssertEqual(try session(c).attachments, [report])
    }

    func testShiftTabAfterAskClaudeAboutThisGoesBackToTheSameResults() throws {
        let files = FileRowProvider()
        let actions = ActionRegistry()
        let (c0, _) = try launcher()
        _ = c0
        actions.register(AskAboutFake(handoff: handoff), for: [.file])
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2,
                                   pipeline: QueryPipeline(providers: [files, provider], ranker: RecordingRanker()),
                                   actions: actions, icons: IconCache(renderer: { icon, px in syntheticIcon(icon, px) }),
                                   actionHost: RecordingHost(), clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)),
                                   settleDelay: 0)
        c.ask.handoff = handoff
        c.type("report")
        c.handle(.tab)
        c.handle(.returnKey)
        XCTAssertTrue(c.ask.isActive)
        c.ask.typePrompt("compare with last year")
        XCTAssertTrue(c.ask.perform(#selector(NSResponder.insertBacktab(_:))))
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(c.content.text, "report", "the search that found the file comes back")
        XCTAssertEqual(c.itemQuery, "report")
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.selectedItem?.title, "Report.pdf", "to pick it, or another result, again")
        XCTAssertFalse(c.ask.isActive, "the search text does not enter ask mode by itself")
        c.handle(.tab)
        c.handle(.returnKey)
        XCTAssertEqual(try session(c).prompt, "compare with last year", "the parked prompt comes back")
        XCTAssertEqual(try session(c).attachments, [report], "the same file is not attached twice")
    }

    func testChipCrossRemovesIt() throws {
        let (c, _) = try launcher()
        _ = handoff.onAskAbout?(.claude, report)
        _ = handoff.onAskAbout?(.claude, notes)
        let panel = try XCTUnwrap(c.ask.panel)
        XCTAssertEqual(panel.chipCloseFrames.count, 2)
        panel.onRemoveChip?(0)
        XCTAssertEqual(try session(c).attachments, [notes])
    }

    // MARK: Review fixes

    func testTheAppIconArrivesAfterEnteringFromTheIdleLauncher() async throws {
        let (c, icons) = try launcher()
        // As in the app: the hand-off is wired before the providers start, when no app path is known yet.
        let paths = handoff.apps
        handoff.apps = [:]
        c.ask.handoff = handoff
        handoff.apps = paths
        XCTAssertTrue(c.ask.commandReturn(), "⌘Return from the empty launcher")
        XCTAssertNil(c.ask.panel?.shownMark, "not rendered yet: the neutral tile")
        for _ in 0..<600 where icons.pendingCount > 0 { try? await Task.sleep(nanoseconds: 2_000_000) }
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertNotNil(c.ask.panel?.shownMark, "the icon is drawn once it lands, without another keystroke")
    }

    /// Selected text held (Instant Send): ask mode stays out, by keyword, Tab and ⌘Return, so wave
    /// 4's send hook hands "claude summarise" over with the selection quoted under it, and the
    /// selection never reaches a prompt or the recent prompts (wave 5 merge).
    func testSelectedTextFromInstantSendKeepsAskModeOut() throws {
        let (c, _) = try launcher()
        let text = Item(id: ItemID(provider: "selection", key: "t"), kind: .text, title: "secret words", payload: .text("secret words"))
        c.present(subject: LauncherSubject(item: text, title: "secret words"))
        c.type("claude summarise")
        XCTAssertFalse(c.ask.isActive, "the keyword is the send hook's with text held")
        XCTAssertFalse(c.ask.commandReturn(), "⌘Return goes on to the field as Return")
        XCTAssertFalse(c.ask.isActive)
        c.type("why is the sky blue?")
        XCTAssertEqual(c.selectedItem.flatMap(AskAssistant.of(askRow:)), .claude)
        XCTAssertFalse(c.content.list.shownDetails.contains { $0.browsable }, "no chevron: Tab lists the subject's actions")
        c.handle(.tab)
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(handoff.submitted, [])
        XCTAssertEqual(handoff.recents.prompts, [])
    }

    func testAHeldReturnDoesNotHandOver() throws {
        let (c, _) = try launcher()
        handoff.recents.record("why is the sky blue?")
        c.type("claude ")
        XCTAssertTrue(c.ask.perform(#selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(try session(c).prompt, "why is the sky blue?", "the first Return picks the recent prompt")
        XCTAssertTrue(c.ask.perform(#selector(NSResponder.insertNewline(_:)), isRepeat: true))
        XCTAssertEqual(handoff.submitted, [], "the key still held does not send it")
    }

    func testTypingIntoTheTextViewUpdatesThePromptIn17Point() throws {
        let (c, _) = try launcher()
        c.type("claude ")
        let tv = try XCTUnwrap(c.ask.panel?.textView)
        tv.insertText("why", replacementRange: tv.selectedRange())
        XCTAssertEqual(try session(c).prompt, "why", "textDidChange reaches the session")
        let attrs = tv.textStorage?.attributes(at: 0, effectiveRange: nil) ?? [:]
        XCTAssertEqual((attrs[.font] as? NSFont)?.pointSize, 17)
        XCTAssertEqual((attrs[.paragraphStyle] as? NSParagraphStyle)?.minimumLineHeight, 22)
        XCTAssertEqual(try session(c).hint, "Return opens Claude with this filled in · ⌥Return switches to Gemini")
    }

    func testAskClaudeAboutThisFromTheTabListStaysInAskMode() throws {
        let (c0, _) = try launcher()
        _ = c0
        // A launcher with a file row and the Tab action MonocleAI adds, over this fake hand-off.
        let files = FileRowProvider()
        let actions = ActionRegistry()
        let about = AskAboutFake(handoff: handoff)
        actions.register(about, for: [.file])
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2,
                                   pipeline: QueryPipeline(providers: [files, provider], ranker: RecordingRanker()),
                                   actions: actions, icons: IconCache(renderer: { icon, px in syntheticIcon(icon, px) }),
                                   actionHost: RecordingHost(), clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)),
                                   settleDelay: 0)
        c.ask.handoff = handoff
        c.type("report")
        XCTAssertEqual(c.selectedItem?.title, "Report.pdf")
        c.handle(.tab)
        XCTAssertEqual(c.mode, .actions)
        c.handle(.returnKey)
        XCTAssertTrue(c.ask.isActive, "the action's .keepOpen does not undo ask mode")
        XCTAssertEqual(try session(c).attachments.map(\.name), ["Report.pdf"])
        XCTAssertEqual(c.mode, .results)
        c.ask.typePrompt("Summarise")
        c.handle(.returnKey)
        XCTAssertEqual(handoff.submitted, [AskRequest(assistant: .claude, prompt: "Summarise", attachments: [report])])
    }

    // MARK: Geometry

    func testTheFieldGrowsToFourLinesThenScrolls() throws {
        let (c, _) = try launcher()
        c.type("claude why")
        XCTAssertEqual(c.content.bounds.height, 100, "8 + 56 + 4 + 24 + 8")
        c.ask.typePrompt(AskRenderTests.longPrompt)
        XCTAssertEqual(c.ask.panel?.lineCount, 4)
        XCTAssertEqual(c.content.bounds.height, 166, "56 + 3 × 22")
        c.ask.typePrompt(AskRenderTests.longPrompt + " " + AskRenderTests.longPrompt)
        XCTAssertGreaterThan(c.ask.panel?.lineCount ?? 0, 4)
        XCTAssertEqual(c.content.bounds.height, 166, "no taller than four lines")
        c.ask.typePrompt("a\nb")
        XCTAssertEqual(c.ask.panel?.lineCount, 2, "line breaks count")
        _ = handoff.onAskAbout?(.claude, report)
        XCTAssertEqual(c.content.bounds.height, 8 + 78 + 8 + 24 + 4 + 24 + 8)
        c.handle(.escape)
        XCTAssertEqual(c.content.bounds.height, c.content.preferredHeight(rows: c.content.list.shownRowCount),
                       "the launcher's own height comes back")
    }

    /// Integrator (review): the approved mockups' accents, not taken toward black (System Light's
    /// clay went brick-brown at 3:1). They are the caret, border and glow, not text; they still stand
    /// 2:1 on every shipped theme's field, the floor below which they would be darkened.
    func testTheAccentIsTheApprovedColourAndStandsTwoToOneOnTheField() throws {
        for name in ThemeStore.shippedOrder {
            let theme = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find(name))
            for a in AskAssistant.allCases {
                let accent = AskMetrics.accent(a, theme: theme)
                XCTAssertEqual(accent, RGBA(hex: a.accentHex), "\(name) \(a)")
                XCTAssertGreaterThanOrEqual(RGBA.contrast(accent, theme.resolvedSearchBackground), AskMetrics.minimumAccentContrast,
                                            "\(name) \(a)")
            }
        }
    }
}

/// Off-screen renders of the six approved ask-mode states (design/ask-mockups) in System Light,
/// System Dark and Claude Dark, written to build/snapshots/ as `ask-*.png` with a contact sheet per
/// theme. The assistant marks are synthetic stand-ins (`askFixtureIcon`: a clay squircle for the
/// Claude fixture bundle, a blue-violet one for Gemini's, laid out as a real app icon) unless
/// MONOCLE_ASK_REAL_ICONS=1 is set, in which case the installed apps' own icons are read (a
/// read-only Launch Services lookup; nothing is launched).
@MainActor
final class AskRenderTests: XCTestCase {
    static let longPrompt = "why is the sky blue? Explain Rayleigh scattering the way you would to a curious twelve-year-old, then tell me why sunsets turn red and orange, and why the sky on Mars looks butterscotch by day but blue at sunset. Keep it under two hundred words and end with one experiment I can try at home."
    static let shortPrompt = "why is the sky blue?"

    private var storages: [StorageRoot] = []
    override func tearDown() async throws {
        for s in storages { TemporaryStorage.remove(s) }
        storages = []
    }

    static var useRealIcons: Bool { ProcessInfo.processInfo.environment["MONOCLE_ASK_REAL_ICONS"] == "1" }

    func make(_ themeName: String) async throws -> (LauncherController, IconCache, FakeAskHandoff) {
        let storage = TemporaryStorage.make("monocle-ask-render")
        storages.append(storage)
        let handoff = FakeAskHandoff(recents: AskRecentsStore(file: AskRecentsStore.file(in: storage)))
        if AskRenderTests.useRealIcons {
            for a in AskAssistant.allCases {
                handoff.apps[a] = NSWorkspace.shared.urlForApplication(withBundleIdentifier: a.bundleIdentifier)
            }
        }
        let provider = FakeAskProvider()
        for a in AskAssistant.allCases {
            if let url = handoff.apps[a] { provider.appIcons[a] = .fileIcon(path: url.path) }
        }
        let theme = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find(themeName))
        let synthetic: IconCache.Renderer = { icon, px in askFixtureIcon(icon, px) ?? syntheticIcon(icon, px) }
        let icons = IconCache(renderer: AskRenderTests.useRealIcons ? IconCache.systemRenderer : synthetic)
        let c = LauncherController(theme: theme, visibleRows: 9, scale: 2, pipeline: QueryPipeline(providers: [provider], ranker: RecordingRanker()),
                                   actions: ActionRegistry(), icons: icons, actionHost: RecordingHost(),
                                   clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)), settleDelay: 0)
        c.panelMaterial = theme.material?.lowercased() == "glass" ? PanelMaterial.glass : PanelMaterial.standard
        c.ask.handoff = handoff
        let appIcons = provider.appIcons.values.map { $0 }
        icons.prewarm(appIcons + [.symbol("magnifyingglass"), .symbol(AskMode.recentSymbol), .symbol("text.bubble")])
        icons.prewarmHeader(appIcons)
        try await settle(icons)
        return (c, icons, handoff)
    }

    func settle(_ icons: IconCache) async throws {
        for _ in 0..<600 {
            try? await Task.sleep(nanoseconds: 2_000_000)
            if icons.pendingCount == 0 { break }
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }

    func shot(_ c: LauncherController, _ icons: IconCache) async throws -> CGImage {
        try await settle(icons)
        c.ask.refresh()
        return try XCTUnwrap(c.content.renderImage())
    }

    func testSixApprovedStatesInThreeThemes() async throws {
        for (name, slug) in [("System Light", "system-light"), ("System Dark", "system-dark"), ("Claude Dark", "claude-dark")] {
            var shots: [(String, CGImage)] = []
            func keep(_ state: String, _ image: CGImage) throws {
                try writeSnapshot(image, "ask-\(slug)-\(state).png")
                shots.append((state, image))
            }

            // 1. Entering: the typed text, "Ask Claude" selected with ⌘↩ and a chevron.
            let (c, icons, handoff) = try await make(name)
            c.type(AskRenderTests.shortPrompt)
            try keep("1-entering", try await shot(c, icons))
            XCTAssertEqual(c.headerName, "Ask Claude")

            // 2. Claude, the long prompt, grown to four lines, caret at the end.
            c.handle(.tab)
            c.ask.typePrompt(AskRenderTests.longPrompt)
            let claude = try await shot(c, icons)
            try keep("2-ask-claude", claude)
            XCTAssertEqual(c.content.bounds.height, 166)
            XCTAssertEqual(claude.height, 332)

            // 3. Gemini, the same prompt, "Rayleigh scattering" selected.
            c.ask.switchAssistant()
            let range = (AskRenderTests.longPrompt as NSString).range(of: "Rayleigh scattering")
            c.ask.panel?.textView.setSelectedRange(range)
            try keep("3-ask-gemini", try await shot(c, icons))

            // 4. A chip: "Report.pdf".
            c.reset()
            _ = handoff.onAskAbout?(.claude, AskAttachment(url: URL(fileURLWithPath: "/tmp/fixture/Report.pdf"), isFolder: false))
            c.ask.typePrompt("Summarise the findings and list the three biggest risks")
            try keep("4-attachment", try await shot(c, icons))
            XCTAssertEqual(c.content.bounds.height, 132)
            // Not in the mockups: two chips, and SPEC 21's corrected hint (the longest line).
            _ = handoff.onAskAbout?(.claude, AskAttachment(url: URL(fileURLWithPath: "/tmp/fixture/Notes"), isFolder: true))
            try writeSnapshot(try await shot(c, icons), "ask-\(slug)-9-two-chips.png")
            XCTAssertEqual(c.ask.session?.hint,
                           "Return opens Claude with the files · your prompt is on the clipboard · ⌥Return switches to Gemini")

            // 5. The empty prompt: recent prompts as rows.
            c.reset()
            for p in ["Plan a three-day trip to Lisbon in March", "What changed in Swift 6.2 concurrency?",
                      "Rewrite this paragraph so it reads more plainly", AskRenderTests.shortPrompt] { handoff.recents.record(p) }
            c.type("claude ")
            try keep("5-recent", try await shot(c, icons))
            XCTAssertEqual(c.content.bounds.height, 100 + 8 + 4 * 44)
            // Not in the mockups: typing filters the recent rows (README), none highlighted.
            c.ask.typePrompt("swift")
            try writeSnapshot(try await shot(c, icons), "ask-\(slug)-8-filtered.png")
            XCTAssertEqual(c.ask.session?.shownRecents, ["What changed in Swift 6.2 concurrency?"])

            // 6. Switching: both end states side by side.
            c.reset()
            c.type("claude " + AskRenderTests.shortPrompt)
            let left = try await shot(c, icons)
            c.ask.switchAssistant()
            let right = try await shot(c, icons)
            try keep("6-switch", try XCTUnwrap(AskRenderTests.pair(left, right, dark: c.content.style.theme.isDark)))

            try writeSnapshot(try XCTUnwrap(sheet(shots, dark: c.content.style.theme.isDark)), "ask-sheet-\(slug).png")

            // Not in the mockups: Gemini not installed. The hint offers no switch and ⌥Return stays
            // on Claude (integrator, review: it used to move to Gemini, whose Return then failed).
            handoff.installed = [.claude]
            c.reset()
            c.type("claude " + AskRenderTests.shortPrompt)
            c.ask.switchAssistant()
            try writeSnapshot(try await shot(c, icons), "ask-\(slug)-7-not-installed.png")
            XCTAssertEqual(c.ask.session?.assistant, .claude)
            XCTAssertEqual(c.ask.session?.hint, "Return opens Claude with this filled in")
            handoff.installed = [.claude, .gemini]
        }
    }

    /// Two panels with the switch key between them, as mockup 6 shows.
    static func pair(_ a: CGImage, _ b: CGImage, dark: Bool) -> CGImage? {
        let gap = 128, w = a.width + b.width + gap, h = max(a.height, b.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(a, in: CGRect(x: 0, y: h - a.height, width: a.width, height: a.height))
        ctx.draw(b, in: CGRect(x: a.width + gap, y: h - b.height, width: b.width, height: b.height))
        let ink = dark ? CGColor(gray: 1, alpha: 0.8) : CGColor(gray: 0, alpha: 0.7)
        let label = TextLine("⌥Return", font: .systemFont(ofSize: 22, weight: .medium), color: ink)
        label.draw(x: CGFloat(a.width) + CGFloat(gap) / 2 - label.width / 2, baseline: CGFloat(h) - 76, in: ctx)
        if let arrows = SymbolMask.make("arrow.left.arrow.right", pointSize: 30, weight: .medium, scale: 1) {
            arrows.draw(centredOn: CGPoint(x: CGFloat(a.width) + CGFloat(gap) / 2, y: CGFloat(h) - 40), color: ink, scale: 1, in: ctx)
        }
        return ctx.makeImage()
    }

    func sheet(_ shots: [(String, CGImage)], dark: Bool) -> CGImage? {
        let gap = 48
        let width = (shots.map(\.1.width).max() ?? 0) + 2 * gap
        let height = shots.reduce(gap) { $0 + $1.1.height + gap }
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(dark ? CGColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1) : CGColor(srgbRed: 0.8, green: 0.83, blue: 0.88, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var y = gap
        for (_, image) in shots {
            ctx.draw(image, in: CGRect(x: gap, y: height - y - image.height, width: image.width, height: image.height))
            y += image.height + gap
        }
        return ctx.makeImage()
    }
}
