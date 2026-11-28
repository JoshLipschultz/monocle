import XCTest
import MonocleCore
import MonocleTestSupport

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
