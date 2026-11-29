import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleWebSearch

/// SPEC 16: a feature keyword the user renamed or switched off on the Keywords page gives up its
/// old word, so a search engine can take it; until then the word stays the feature's, even when
/// the feature's module is not registered.
@MainActor
final class WebSearchFreedKeywordTests: XCTestCase {
    private var f: WebSearchFixture!
    override func tearDown() async throws { f?.remove(); f = nil }

    private func runningApps() -> FixtureProvider {
        let p = FixtureProvider(id: "runningApps", kind: .app, names: [])
        p.keywords = [ProviderKeyword(prefix: "quit", requiresSpace: true, exclusive: false, title: "Quit Applications")]
        return p
    }

    private func ebay() throws -> ProviderKeyword { try XCTUnwrap(f.provider.keywords.first { $0.title == "Search eBay" }) }

    func testARenamedFeatureKeywordCanBeAnEnginesKeyword() throws {
        f = WebSearchFixture(neighbours: [runningApps()])
        XCTAssertEqual(f.provider.setKeyword(try ebay(), to: "quit"), "“quit” is already used by Quit Applications.",
                       "control: the word is the feature’s while it has it")

        let catalog = f.registrar.keywordCatalog
        XCTAssertNil(catalog.setPrefix("close", for: try XCTUnwrap(catalog.entry(provider: "runningApps", keyword: "quit"))))
        XCTAssertFalse(f.provider.model.reserved.contains("quit"), "the old word is free")
        XCTAssertTrue(f.provider.model.reserved.contains("close"), "the new one is the feature’s")

        // Through the Keywords table, as the window does it, and declared to the router.
        let entry = try XCTUnwrap(catalog.entry(provider: "websearch", keyword: "ebay"))
        XCTAssertNil(catalog.setPrefix("quit", for: entry))
        XCTAssertEqual(f.provider.model.table.engine(id: "ebay")?.keyword, "quit")
        XCTAssertEqual(f.provider.model.keywordByEngine["ebay"], "quit", "declared, not blocked")
        f.pipeline.reloadKeywords()
        XCTAssertEqual(f.pipeline.scopeEntered(byTyping: "quit lego")?.scope.token.title, "eBay")
    }

    /// The Search Engines sheet, the route the user takes.
    func testTheEngineSheetAcceptsARenamedFeaturesOldWord() throws {
        f = WebSearchFixture(neighbours: [runningApps()])
        let source = try XCTUnwrap(f.registrar.service(SearchEngineSettingsSource.self))
        let draft = SearchEngineDraft(name: "Quitter", keyword: "quit", urlTemplate: "https://example.org/?q={searchTerms}",
                                      colorHex: "#336699", monogram: "")
        XCTAssertEqual(source.problems(with: draft, editing: nil).map(\.message), ["“quit” is already used by Quit Applications."])
        let catalog = f.registrar.keywordCatalog
        XCTAssertNil(catalog.setPrefix("close", for: try XCTUnwrap(catalog.entry(provider: "runningApps", keyword: "quit"))))
        XCTAssertEqual(source.save(draft, editing: nil), [])
        XCTAssertTrue(f.provider.keywords.contains { $0.prefix == "quit" && $0.title == "Search Quitter" }, "declared")
    }

    /// The word stays free while the renamed feature's module is not loaded (the override is still there).
    func testAWordStaysFreeWhileItsModuleIsAway() throws {
        f = WebSearchFixture()
        _ = f.registrar.settings.update { $0.keywordOverrides = [KeywordOverride(provider: "runningApps", keyword: "quit", change: .rename("close"))] }
        XCTAssertNil(f.provider.setKeyword(try ebay(), to: "quit"))
        XCTAssertEqual(f.provider.model.keywordByEngine["ebay"], "quit")
    }

    func testASwitchedOffFeatureKeywordIsFreeToo() throws {
        f = WebSearchFixture(neighbours: [runningApps()])
        let catalog = f.registrar.keywordCatalog
        XCTAssertNil(catalog.setEnabled(false, for: try XCTUnwrap(catalog.entry(provider: "runningApps", keyword: "quit"))))
        XCTAssertNil(f.provider.setKeyword(try ebay(), to: "quit"))
        XCTAssertEqual(f.provider.model.keywordByEngine["ebay"], "quit")
    }

    /// The old Settings pane's table goes by the same rule.
    func testTheSettingsPaneTableAcceptsAFreedWord() throws {
        f = WebSearchFixture(neighbours: [runningApps()])
        let rows = f.tableRows() + [["quit", "Mine", "https://example.org/?q={searchTerms}"]]
        f.setTable(rows)
        XCTAssertEqual(f.status, "Row 20: “quit” is already used by Quit Applications")
        let catalog = f.registrar.keywordCatalog
        XCTAssertNil(catalog.setPrefix("close", for: try XCTUnwrap(catalog.entry(provider: "runningApps", keyword: "quit"))))
        // The draft row is typed in again (a row the store refused is kept as typed until it is).
        f.setTable(Array(rows.dropLast()) + [["quit", "My Search", "https://example.org/?q={searchTerms}"]])
        XCTAssertEqual(f.status, "")
        XCTAssertTrue(f.provider.model.keywordByEngine.values.contains("quit"))
    }

    /// A shipped feature word is held while its module is not registered, so no engine has it
    /// when that module comes back.
    func testAShippedFeatureWordIsHeldWithoutItsModule() throws {
        f = WebSearchFixture()
        XCTAssertEqual(f.provider.setKeyword(try ebay(), to: "quit"), "“quit” is used by Monocle itself.")
        f.setTable(f.tableRows() + [["ask", "Mine", "https://example.org/?q={searchTerms}"]])
        XCTAssertEqual(f.status, "Row 20: The keyword “ask” is used by Monocle itself")
    }

    func testTheReservedSetFollowsTheFeatures() {
        XCTAssertEqual(WebSearchModel.reserved(FeatureKeywords()), WebSearchModel.launcherKeywords)
        let renamed = FeatureKeywords(claimed: [ReservedKeyword(keyword: "close", owner: "Quit")], released: ["quit"])
        XCTAssertEqual(WebSearchModel.reserved(renamed),
                       WebSearchModel.launcherKeywords.subtracting(["quit"]).union(["close"]))
        // The fixed prefixes are never released.
        XCTAssertTrue(WebSearchModel.reserved(FeatureKeywords(released: ["/", "~"])).isSuperset(of: ["/", "~"]))
    }
}
