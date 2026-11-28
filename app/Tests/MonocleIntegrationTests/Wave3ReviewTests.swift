import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleLearning
@testable import MonocleSettingsUI
@testable import MonocleUI
@testable import MonocleWebSearch

/// An independent correctness review of wave 3 (SPEC 16, 17 stage 2), over every real module
/// registered on fakes (`AppHarness`). Each test states one defect the review found and fails
/// until it is fixed.
///
/// Nothing is opened (links land in `RecordingActionHost`), no window is shown (the panel is
/// built and never ordered front), no pasteboard is touched and no file outside the harness's
/// temporary storage is read or written.
@MainActor
final class Wave3ReviewTests: XCTestCase {
    private var h: AppHarness!

    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil }

    private func launcher() -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.confirm = { _, _ in true }
        return c
    }

    private var web: WebSearchModel { h.webSearch!.model }
    private func titles(_ c: LauncherController) -> [String] { c.results.map(\.item.title) }

    private func select(_ title: String, in c: LauncherController, file: StaticString = #filePath, line: UInt = #line) throws {
        _ = try XCTUnwrap(c.results.firstIndex { $0.item.title == title }, "\(title) in \(titles(c))", file: file, line: line)
        while c.selectedItem?.title != title, c.selectedItem != nil { c.handle(.down) }
        XCTAssertEqual(c.selectedItem?.title, title, file: file, line: line)
    }

    /// Backspace in the empty field, as the field editor reports it.
    private func backspace(_ c: LauncherController) {
        _ = c.control(c.content.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.deleteBackward(_:)))
    }

    private func enginesPage() -> SearchEnginesPageModel {
        SearchEnginesPageModel(services: SearchEnginesPageServices(
            source: { [registrar = h.registrar] in registrar.service(SearchEngineSettingsSource.self) },
            confirmer: RefusingConfirmer()))
    }

    // MARK: History privacy

    /// "Remember searches" off for eBay: SearchKit's history stays empty, but the launcher's pick
    /// is still recorded with the typed text ("ebay <terms>") for the item "keyword:ebay"
    /// (`LearnedRanker.learnsUsageOnly` exempts only the fallback rows), so the search terms are
    /// written to the learning store on disk and listed on the Learning page. Clear Search
    /// History does not remove them either.
    func testWithRememberSearchesOffTheSearchTermsAreNotWrittenAnywhere() throws {
        let learning = try XCTUnwrap(h.learning)
        XCTAssertTrue(learning.isEnabled, "learning is on, as in a fresh installation")
        let page = enginesPage()
        page.setRemembersSearches(false, for: "ebay")
        XCTAssertNil(page.notice)
        XCTAssertEqual(page.engines.first { $0.id == "ebay" }?.remembersSearches, false)

        let secret = "pregnancy test"
        let c = launcher()
        c.type("ebay \(secret)")
        XCTAssertEqual(c.scope?.token.title, "eBay")
        XCTAssertEqual(c.results.first?.item.title, "Search eBay for “\(secret)”")
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects.count, 1, "the search opened (recorded, not opened)")
        XCTAssertEqual(web.history?.entries ?? [], [], "SearchKit's history kept nothing")

        h.learningScheduler.runAll()
        learning.flush()
        let learned = learning.learnedPicks().map(\.query)
        XCTAssertFalse(learned.contains { $0.contains("pregnancy") },
                       "with Remember searches off the terms must not be kept by the learning store either: \(learned)")
        XCTAssertFalse(storageMentions("pregnancy"), "no file under the storage root holds the search terms")
    }

    /// Clear Search History says every remembered search is deleted from this Mac; the terms
    /// learned for a scoped search (with history on) outlive it. Whether Clear Search History
    /// should also forget the learned searches is the owner's call; this test states the case.
    func testClearSearchHistoryLeavesNoSearchTermsBehind() throws {
        let learning = try XCTUnwrap(h.learning)
        let c = launcher()
        c.type("ebay rare stamps")
        c.handle(.returnKey)
        XCTAssertEqual(web.recent(engineID: "ebay", prefix: "").map(\.query), ["rare stamps"])

        XCTAssertNil(WebSearchEngineSource(model: web).clearSearchHistory())
        XCTAssertEqual(web.historyCount, 0)
        h.learningScheduler.runAll()
        learning.flush()
        let learned = learning.learnedPicks().map(\.query)
        XCTAssertFalse(learned.contains { $0.contains("stamps") }, "cleared history, but learned under: \(learned)")
    }

    /// Whether any file under the harness's storage root contains `needle` (UTF-8).
    private func storageMentions(_ needle: String) -> Bool {
        let root = h.storage.url
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return false }
        for case let url as URL in walker {
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { continue }
            if text.contains(needle) { return true }
        }
        return false
    }

    // MARK: Leaving a scope by Backspace

    /// `suppressedScopeWord` is matched as a text PREFIX, not as the typed word: after
    /// Backspace takes the Wikipedia token away ("w" back in the field), typing "wa " never
    /// enters Wolfram Alpha's scope, because "wa …" still starts with "w".
    func testBackspaceOutOfAOneLetterScopeDoesNotBlockLongerKeywords() {
        let control = launcher()
        control.type("wa 2+2")
        XCTAssertEqual(control.scope?.token.title, "Wolfram Alpha", "control: \"wa \" enters Wolfram Alpha")

        let c = launcher()
        c.type("w c")
        XCTAssertEqual(c.scope?.token.title, "Wikipedia")
        c.type("")                      // the query deleted
        backspace(c)                    // the token goes, "w" comes back
        XCTAssertNil(c.scope)
        XCTAssertEqual(c.content.text, "w")
        c.type("wa")
        c.type("wa ")
        c.type("wa 2+2")
        XCTAssertEqual(c.scope?.token.title, "Wolfram Alpha", "\"wa \" enters Wolfram Alpha whatever was backspaced before")
    }

    /// After Backspace out of eBay the field holds "ebay" and the eBay engine row is offered;
    /// its default (Return) puts "ebay " in the field, but the suppression keeps that from
    /// entering the scope, so Return only adds a space.
    func testReturnOnTheEngineRowAfterBackspaceEntersTheScope() throws {
        let control = launcher()
        control.type("ebay")
        try select("eBay", in: control)
        control.handle(.returnKey)
        XCTAssertEqual(control.scope?.token.title, "eBay", "control: Return on the engine row enters eBay")

        let c = launcher()
        c.type("ebay ")
        XCTAssertEqual(c.scope?.token.title, "eBay")
        backspace(c)
        XCTAssertNil(c.scope)
        XCTAssertEqual(c.content.text, "ebay")
        try select("eBay", in: c)
        c.handle(.returnKey)
        XCTAssertEqual(c.scope?.token.title, "eBay", "Return on the engine row enters its scope; field: \(c.content.text)")
    }

    // MARK: Keyword clashes with renamed keywords

    /// The Search Engines sheet checks a keyword against the other features' DECLARED keywords
    /// (`WebSearchModel.features`), not against what the user renamed them to. After "clip" is
    /// renamed to "cb" on the Keywords page, an engine with the keyword "cb" is accepted, and
    /// typing "cb …" enters that engine's scope instead of reaching Clipboard History.
    func testTheEngineSheetRefusesAKeywordAnotherFeatureWasRenamedTo() throws {
        let catalog = h.registrar.keywordCatalog
        let clip = try XCTUnwrap(catalog.entry(provider: "clipboard", keyword: "clip"))
        XCTAssertNil(catalog.setPrefix("cb", for: clip))
        XCTAssertEqual(catalog.entry(provider: "clipboard", keyword: "clip")?.currentPrefix, "cb")
        let before = launcher()
        before.type("cb meeting")
        XCTAssertTrue(before.results.contains { $0.item.kind == .clipboard }, "control: “cb” reaches Clipboard History")

        let page = enginesPage()
        page.addEngine()
        let editor = try XCTUnwrap(page.editor)
        editor.draft = SearchEngineDraft(name: "Codeberg", keyword: "cb", urlTemplate: "https://codeberg.org/explore/repos?q={searchTerms}",
                                         colorHex: "#2185D0", monogram: "")
        XCTAssertEqual(editor.problems.map(\.field), [.keyword], "“cb” is Clipboard History’s keyword now: \(editor.problems)")
        page.commitEditor()

        // Whatever the sheet said, the launcher must not have two owners for "cb".
        let c = launcher()
        c.type("cb meeting")
        XCTAssertNil(c.scope, "“cb ” is Clipboard History’s keyword; it must not enter an engine’s scope")
        XCTAssertTrue(c.results.contains { $0.item.kind == .clipboard }, "\(titles(c))")
    }

    /// The same clash the other way round: a feature keyword renamed to the keyword of an engine
    /// that is switched off is accepted (the engine declares nothing while off); switching the
    /// engine on again is not checked, so "ebay" then has two owners and the scope wins.
    func testSwitchingAnEngineOnDoesNotTakeARenamedFeatureKeyword() throws {
        let page = enginesPage()
        page.setEnabled(false, for: "ebay")
        let catalog = h.registrar.keywordCatalog
        let clip = try XCTUnwrap(catalog.entry(provider: "clipboard", keyword: "clip"))
        XCTAssertNil(catalog.setPrefix("ebay", for: clip), "accepted: eBay is off and declares no keyword")

        page.setEnabled(true, for: "ebay")
        let owners = catalog.entries.filter { $0.currentPrefix?.lowercased() == "ebay" }.map(\.title)
        XCTAssertEqual(owners.count, 1, "one keyword, one owner: \(owners); notice: \(page.notice ?? "none")")
    }

    // MARK: Keyword overrides from the settings file

    /// settings.json is edited by hand (or by an older build) to `{"provider": "emoji",
    /// "keyword": ":", "prefix": ""}`. The router skips an empty prefix, so Emoji's ":" is
    /// silently off, while the Keywords table lists it as on with an empty keyword: the two
    /// disagree, and nothing says why ":" stopped working.
    func testAnEmptyRenameFromTheSettingsFileIsNotShownAsOn() throws {
        let file = #"{"keywordOverrides": [{"provider": "emoji", "keyword": ":", "prefix": ""}]}"#
        let read = try JSONDecoder().decode(Settings.self, from: Data(file.utf8))
        h.settings.update { $0.keywordOverrides = read.keywordOverrides }
        let entry = try XCTUnwrap(h.registrar.keywordCatalog.entry(provider: "emoji", keyword: ":"))
        let routes = h.rows(":smile").contains { $0.item.kind == "emoji" }
        XCTAssertEqual(entry.isEnabled && !(entry.currentPrefix ?? "").isEmpty, routes,
                       "the table and the router agree: shown \(String(describing: entry.currentPrefix)), routes \(routes)")
        XCTAssertFalse(entry.isEnabled && entry.currentPrefix == "", "an empty keyword is never listed as on")
    }

    // MARK: Chords through the panel

    private func keyDown(_ characters: String, ignoring: String, _ modifiers: NSEvent.ModifierFlags, keyCode: UInt16,
                         window: Int) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window, context: nil,
                                       characters: characters, charactersIgnoringModifiers: ignoring, isARepeat: false,
                                       keyCode: keyCode))
    }

    /// Command-comma on a non-Latin layout (Russian): with Command held the layout gives the
    /// Latin character (`characters` is ","), but `charactersIgnoringModifiers` is the layout's
    /// own character ("б" on that key), and the chord table reads only the latter, so it never
    /// sees ",". The same goes for Command-V/A/Z and Option-Command-I ("ш").
    func testCommandCommaOnARussianLayout() throws {
        _ = NSApplication.shared
        let c = launcher()
        let panelController = PanelController(launcher: c, theme: Theme.fallback, recorder: nil)
        var settings = 0
        panelController.onShowSettings = { settings += 1 }
        let handler = try XCTUnwrap(panelController.panel.keyEquivalentHandler)
        // The comma key (key code 43) on a Russian (ЙЦУКЕН) layout, with Command, as recalled
        // (not captured from a real keyboard): Latin with Command, Cyrillic without modifiers.
        XCTAssertTrue(handler(try keyDown(",", ignoring: "б", .command, keyCode: 43, window: panelController.panel.windowNumber)))
        XCTAssertEqual(settings, 1, "Command-comma opens Settings whatever the keyboard layout")
    }
}
