import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleWebSearch

/// The user's keyword changes (SPEC 16, the Keywords table) with every real module registered:
/// each provider still answers under the new word, as it did under its own, and goes quiet when
/// its keyword is switched off. Through `registrar.keywordCatalog`, as the window will.
@MainActor
final class KeywordOverrideIntegrationTests: XCTestCase {
    var h: AppHarness!
    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove() }

    func entry(_ provider: ProviderID, _ keyword: String) throws -> KeywordEntry {
        try XCTUnwrap(h.registrar.keywordCatalog.entry(provider: provider, keyword: keyword), "\(provider) \(keyword)")
    }
    func own(_ text: String, _ provider: ProviderID) -> [Candidate] { h.rows(text).filter { $0.item.id.provider == provider } }

    func testRenamedAndSwitchedOffKeywordsOfTheRealModules() throws {
        let cat = h.registrar.keywordCatalog
        // Before: what each keyword brings.
        let calcBefore = own("=2+2", "calc").map(\.item.title)
        let clipBefore = own("clip meeting", "clipboard").map(\.item.title)
        let quitBefore = own("quit sl", "runningApps").map(\.item.title)
        XCTAssertFalse(calcBefore.isEmpty)
        XCTAssertFalse(clipBefore.isEmpty)
        XCTAssertFalse(quitBefore.isEmpty)

        XCTAssertNil(cat.setPrefix("#", for: try entry("calc", "=")))
        XCTAssertNil(cat.setPrefix("cb", for: try entry("clipboard", "clip")))
        XCTAssertNil(cat.setPrefix("close", for: try entry("runningApps", "quit")))
        XCTAssertEqual(own("#2+2", "calc").map(\.item.title), calcBefore, "the calculator answers under its new keyword")
        XCTAssertEqual(own("cb meeting", "clipboard").map(\.item.title), clipBefore, "the clipboard history too")
        XCTAssertEqual(own("close sl", "runningApps").map(\.item.title), quitBefore, "and Quit, as Quit")
        XCTAssertTrue(own("clip meeting", "clipboard").filter { $0.item.kind == "clipboard" }.isEmpty,
                      "the old word lists no copied items")

        XCTAssertNil(cat.setEnabled(false, for: try entry("clipboard", "clip")))
        XCTAssertTrue(own("cb meeting", "clipboard").filter { $0.item.kind == "clipboard" }.isEmpty)
        XCTAssertTrue(own("clip meeting", "clipboard").filter { $0.item.kind == "clipboard" }.isEmpty)
        XCTAssertNil(cat.setEnabled(false, for: try entry("runningApps", "quit")))
        XCTAssertNotEqual(own("quit sl", "runningApps").map(\.item.title), quitBefore)

        cat.restoreAllDefaults()
        XCTAssertEqual(own("=2+2", "calc").map(\.item.title), calcBefore)
        XCTAssertEqual(own("clip meeting", "clipboard").map(\.item.title), clipBefore)
        XCTAssertEqual(own("quit sl", "runningApps").map(\.item.title), quitBefore)
    }

    /// Quit renamed, its old word given to a search engine through the same table, then Restore
    /// Defaults: Quit keeps its new word (saying who has "quit") and the engine keeps "quit".
    func testAFreedWordAnEngineTookSurvivesRestoreAll() throws {
        let cat = h.registrar.keywordCatalog
        XCTAssertNil(cat.setPrefix("close", for: try entry("runningApps", "quit")))
        XCTAssertNil(cat.setPrefix("quit", for: try entry("websearch", "ebay")), "the old word is free for an engine")
        let web = try XCTUnwrap(h.webSearch).model
        XCTAssertEqual(web.keywordByEngine["ebay"], "quit")

        XCTAssertNil(cat.setPrefix("cb", for: try entry("clipboard", "clip")))
        let kept = cat.restoreAllDefaults()
        XCTAssertEqual(kept.map(\.entry.provider), ["runningApps"])
        XCTAssertEqual(kept.first?.problem.message, "“quit” is already used by Search eBay.")
        XCTAssertEqual(try entry("runningApps", "quit").currentPrefix, "close", "kept, not put on top of the engine")
        XCTAssertEqual(try entry("clipboard", "clip").currentPrefix, "clip", "the rest are restored")
        XCTAssertEqual(web.keywordByEngine["ebay"], "quit", "the engine did not lose its keyword")
    }

    /// A keyword kept on its change can be in the way of another's default in turn: running
    /// renamed to "status", quit renamed to "running", an engine given "quit". Quit stays on
    /// "running", so Running stays on "status" too, and no word has two owners.
    func testRestoreAllKeepsAChainOfChanges() throws {
        let cat = h.registrar.keywordCatalog
        XCTAssertNil(cat.setPrefix("status", for: try entry("runningApps", "running")))
        XCTAssertNil(cat.setPrefix("running", for: try entry("runningApps", "quit")))
        XCTAssertNil(cat.setPrefix("quit", for: try entry("websearch", "ebay")))
        let kept = cat.restoreAllDefaults()
        XCTAssertEqual(Set(kept.map(\.entry.defaultPrefix)), ["quit", "running"])
        let words = cat.entries.compactMap { $0.currentPrefix?.lowercased() }
        XCTAssertEqual(words.count, Set(words).count, "one owner per word: \(words)")
    }

    func testBrowseIntoKeywordsCannotBeChanged() throws {
        let cat = h.registrar.keywordCatalog
        let home = try entry("files", "~/")
        XCTAssertFalse(home.isEditable)
        XCTAssertEqual(cat.setPrefix("home/", for: home)?.message, "“~/” is used for browsing folders and can’t be changed.")
        XCTAssertEqual(cat.setEnabled(false, for: home)?.message, "“~/” is used for browsing folders and can’t be changed.")
        XCTAssertEqual(h.settings.settings.keywordOverrides, [])
        XCTAssertEqual(cat.validate("~", for: try entry("calc", "="))?.message, "“~/” is reserved for browsing folders.")
        // No keyword of the real modules clashes with another as shipped.
        for e in cat.entries where e.isEditable {
            XCTAssertNil(cat.validate(e.currentPrefix ?? e.defaultPrefix, for: e), "\(e.provider) \(e.defaultPrefix)")
        }
    }
}
