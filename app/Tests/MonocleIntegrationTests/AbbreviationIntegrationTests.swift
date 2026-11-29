import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleUI
@testable import MonocleWebSearch

/// Hand-assigned abbreviations and action search words with every module registered (SPEC 24).
@MainActor
final class AbbreviationIntegrationTests: XCTestCase {
    private var harnesses: [AppHarness] = []

    override func tearDown() async throws {
        for h in harnesses { h.remove() }
        harnesses = []
    }

    private func launcher() async -> (LauncherController, AppHarness) {
        let h = await AppHarness()
        harnesses.append(h)
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.onRequestHide = { [unowned c] in c.reset() }
        c.confirm = { _, _ in true }
        return (c, h)
    }

    /// Tab on the row titled `title` for `text`, then Return on the action titled `action`.
    private func openAction(_ c: LauncherController, _ text: String, _ title: String, _ action: String) throws {
        c.type(text)
        let row = try XCTUnwrap(c.results.firstIndex { $0.item.title == title }, "\(c.results.map(\.item.title))")
        for _ in 0..<row { c.handle(.down) }
        c.handle(.tab)
        let index = try XCTUnwrap(c.shownActions.firstIndex { $0.title.hasPrefix(action) }, "\(c.shownActions.map(\.title))")
        for _ in 0..<index { c.handle(.down) }
        c.handle(.returnKey)
    }

    func testAssigningFromTheTabListThenTypingItPutsTheFolderFirst() async throws {
        let (c, h) = await launcher()
        try openAction(c, "Zeppelin", "Zeppelin", "Assign Abbreviation")
        XCTAssertEqual(c.content.placeholderText, "Abbreviation for Zeppelin", "the field is the input")
        c.type("zz")
        XCTAssertEqual(c.shownActions.map(\.title), ["Save Abbreviation"], "typing does not filter it away")
        c.handle(.returnKey)
        XCTAssertEqual(c.notice?.message, "Typing \u{201C}zz\u{201D} now opens Zeppelin")
        XCTAssertEqual(c.mode, .results)

        c.type("zz")
        XCTAssertEqual(c.results.first?.item.title, "Zeppelin")
        XCTAssertEqual(c.results.first?.pin, PinLevel.abbreviation)
        c.type("z")
        XCTAssertNotEqual(c.results.first?.pin, PinLevel.abbreviation, "a prefix is not the abbreviation")
        XCTAssertEqual(h.registrar.abbreviations.entries.map(\.text), ["zz"])
    }

    /// Change… starts the input with the abbreviation as it is, as a Mac rename field does.
    func testChangeStartsWithTheCurrentAbbreviation() async throws {
        let (c, h) = await launcher()
        try openAction(c, "Zeppelin", "Zeppelin", "Assign Abbreviation")
        c.type("zz")
        c.handle(.returnKey)
        try openAction(c, "Zeppelin", "Zeppelin", "Abbreviation: zz")
        XCTAssertEqual(c.shownActions.first?.title, "Change\u{2026}")
        c.handle(.returnKey)
        XCTAssertEqual(c.content.placeholderText, "Abbreviation for Zeppelin")
        XCTAssertEqual(c.content.text, "zz", "the current one, to edit")
        c.type("zep")
        c.handle(.returnKey)
        XCTAssertEqual(c.notice?.message, "Typing \u{201C}zep\u{201D} now opens Zeppelin")
        XCTAssertEqual(h.registrar.abbreviations.entries.map(\.text), ["zep"])
    }

    func testWikipediasKeywordIsRefusedNamingWikipediaAndNothingIsStored() async throws {
        let (c, h) = await launcher()
        try openAction(c, "Zeppelin", "Zeppelin", "Assign Abbreviation")
        c.type("w")
        c.handle(.returnKey)
        XCTAssertEqual(c.notice?.style, .failure)
        XCTAssertEqual(c.notice?.message, "\u{201C}w\u{201D} is Wikipedia\u{2019}s keyword")
        XCTAssertTrue(h.registrar.abbreviations.entries.isEmpty)
        c.handle(.escape)
        XCTAssertEqual(c.content.placeholderText, "Abbreviation for Zeppelin", "Escape goes back to the input")
    }

    /// The clash check holds the other way for the keywords the engine table keeps itself: an
    /// engine added or edited there cannot take an abbreviation as its keyword.
    func testAnEngineCannotTakeAnAbbreviationAsItsKeyword() async throws {
        let (c, h) = await launcher()
        c.type("Zeppelin")
        let zeppelin = try XCTUnwrap(c.results.first { $0.item.title == "Zeppelin" }).item
        let model = try XCTUnwrap(h.webSearch).model
        func webRows(_ text: String) -> [String] {
            c.type(text)
            return c.results.filter { $0.item.id.provider == WebSearchProvider.providerID }.map(\.item.title)
        }
        let engines = model.keywordByEngine
        let before = ["zz cats", "zz "].map(webRows)
        XCTAssertNil(h.registrar.keywordCatalog.assignAbbreviation("zz", to: zeppelin))
        XCTAssertEqual(model.keywordProblem("ZZ", engineID: nil), "\u{201C}zz\u{201D} is already used by the abbreviation for Zeppelin.")
        XCTAssertEqual(model.keywordProblem("zz", engineID: "wikipedia"), "\u{201C}zz\u{201D} is already used by the abbreviation for Zeppelin.")
        // Checked when an engine is edited only: the engines and the searches offered are as before.
        XCTAssertEqual(model.keywordByEngine, engines)
        XCTAssertEqual(["zz cats", "zz "].map(webRows), before)
        XCTAssertNil(model.keywordProblem("zep", engineID: nil))
        h.registrar.abbreviations.remove(zeppelin.id)
        XCTAssertNil(model.keywordProblem("zz", engineID: nil), "free again once removed")
    }

    /// An abbreviation pins above learned picks, which rank above inline answers: text the
    /// calculator reads as a sum is refused, so "1+1" keeps showing its answer first.
    func testTextThatIsACalculationIsRefused() async throws {
        let (c, h) = await launcher()
        c.type("Zeppelin")
        let zeppelin = try XCTUnwrap(c.results.first { $0.item.title == "Zeppelin" }).item
        let catalog = h.registrar.keywordCatalog
        for sum in ["2e3", "1+1", "2*3"] {
            XCTAssertEqual(catalog.assignAbbreviation(sum, to: zeppelin), .calculation(text: sum), sum)
        }
        XCTAssertEqual(AbbreviationProblem.calculation(text: "1+1").message, "\u{201C}1+1\u{201D} is a calculation")
        XCTAssertTrue(h.registrar.abbreviations.entries.isEmpty)
        for word in ["ff", "tax", "zep", "pi"] { XCTAssertNil(catalog.validateAbbreviation(word, for: zeppelin.id), word) }
    }

    func testAFilesActionListIsFoundBySearchWordsAndDrawnByTitle() async throws {
        let (c, _) = await launcher()
        c.type("Pancakes")
        c.handle(.tab)
        c.type("delete")
        XCTAssertEqual(c.shownActions.first?.title, "Move to Trash")
        XCTAssertEqual(c.content.list.shownRows.first?.title.hasPrefix("Move to Trash"), true, "the title is what draws")
        c.type("reveal")
        XCTAssertEqual(c.shownActions.first?.title, "Show in Finder")
        c.type("peek")
        XCTAssertEqual(c.shownActions.first?.title, "Quick Look")
        c.type("path")
        XCTAssertEqual(c.shownActions.first?.title, "Copy Path")
        XCTAssertEqual(Set(c.shownActions.map(\.id)).count, c.shownActions.count, "each action once")
    }
}
