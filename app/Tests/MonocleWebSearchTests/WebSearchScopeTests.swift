import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleWebSearch

/// The search-engine mode (SPEC 16) as the launcher drives it, without a window: the pipeline
/// decides whether typing enters a scope and answers inside it, `LauncherState` holds the scope
/// and turns Escape and Backspace into leaving it, and actions run against `RecordingActionHost`.
/// Recent searches live in an in-memory `SearchHistoryStore`; nothing is opened or written to disk
/// outside a temporary directory.
@MainActor
final class WebSearchScopeTests: XCTestCase {
    private var f: WebSearchFixture!

    override func setUp() async throws { f = WebSearchFixture() }
    override func tearDown() async throws { f.remove() }

    /// What typing `typed` leads to: the scope it enters (asserted) and the rows inside it.
    private func enter(_ typed: String, file: StaticString = #filePath, line: UInt = #line) throws -> (SearchScope, [Candidate]) {
        f.pipeline.reloadKeywords()
        let entered = try XCTUnwrap(f.pipeline.scopeEntered(byTyping: typed), "\(typed) enters no scope", file: file, line: line)
        return (entered.scope, f.pipeline.setQuery(entered.rest, scope: entered.scope))
    }

    private func scope(_ keyword: String) throws -> SearchScope {
        f.pipeline.reloadKeywords()
        return try XCTUnwrap(f.pipeline.scope(provider: "websearch", keyword: keyword))
    }

    /// Opens a row as Return would, through the registry's default action.
    @discardableResult
    private func open(_ candidate: Candidate, query: String) throws -> ActionOutcome {
        let action = try XCTUnwrap(f.registrar.actions.defaultAction(for: candidate.item, query: query, host: f.actionHost))
        return f.run(action, on: candidate.item, query: query)
    }

    // MARK: Entering

    func testTypingAKeywordAndASpaceEntersTheEnginesScope() throws {
        f.pipeline.reloadKeywords()
        let (scope, rows) = try enter("ebay lego")
        XCTAssertEqual(scope.provider, "websearch")
        XCTAssertEqual(scope.keyword.prefix, "ebay")
        XCTAssertEqual(scope.token.title, "eBay")
        XCTAssertEqual(scope.token.placeholder, "Search eBay")
        XCTAssertEqual(scope.token.tile, MonogramTile(colorHex: "#0064D2", monogram: "eB"))
        XCTAssertEqual(f.pipeline.scopeEntered(byTyping: "ebay lego")?.rest, "lego")
        XCTAssertEqual(f.pipeline.scopeEntered(byTyping: "EBAY ")?.rest, "", "a keyword of four letters enters with its space")
        XCTAssertNil(f.pipeline.scopeEntered(byTyping: "ebaylego"))
        XCTAssertNil(f.pipeline.scopeEntered(byTyping: "ebay"))
        // One letter: only once something follows the space (the router's rule).
        XCTAssertNil(f.pipeline.scopeEntered(byTyping: "w "))
        XCTAssertEqual(f.pipeline.scopeEntered(byTyping: "w c")?.scope.token.title, "Wikipedia")
        // The decision this module took (SPEC 16, "`w cats` enters"): "g chrome" enters Google's
        // scope too, so in the live launcher it no longer lists Google Chrome. Pinned here.
        XCTAssertEqual(f.pipeline.scopeEntered(byTyping: "g chrome")?.scope.token.title, "Google")

        // Inside: the submit row and nothing else (no fallback, no discovery, no application).
        XCTAssertEqual(rows.map(\.item.title), ["Search eBay for “lego”"])
        XCTAssertEqual(url(rows.first), "https://www.ebay.com/sch/i.html?_nkw=lego")
        XCTAssertEqual(rows[0].item.icon, .tile(MonogramTile(colorHex: "#0064D2", monogram: "eB")))
        XCTAssertEqual(rows[0].item.id.key, "keyword:ebay", "the same row as typing “ebay lego” without a token")
    }

    func testInsideAScopeOnlyTheEngineAnswers() throws {
        let google = try scope("g")
        let rows = f.pipeline.setQuery("chrome", scope: google)
        XCTAssertEqual(rows.map(\.item.title), ["Search Google for “chrome”"], "Google Chrome is not asked")
        XCTAssertEqual(url(rows.first), "https://www.google.com/search?q=chrome")
        XCTAssertEqual(f.pipeline.query.raw, "g chrome", "the ranker and the actions see what typing it would give")
        // Encoded once, as by keyword.
        XCTAssertEqual(url(f.pipeline.setQuery("c++ & more", scope: google).first), "https://www.google.com/search?q=c%2B%2B+%26+more")
        // Another keyword typed inside the scope is only text for this engine.
        XCTAssertEqual(f.pipeline.setQuery("yt cats", scope: google).map(\.item.title), ["Search Google for “yt cats”"])
        // An empty scoped field: nothing yet (no recent searches).
        XCTAssertEqual(f.pipeline.setQuery("", scope: google), [])
        XCTAssertEqual(f.pipeline.setQuery("   ", scope: google), [])
    }

    func testEveryEngineCanBeEnteredAndSearchedInItsScope() throws {
        for engine in DefaultEngines.all {
            let typed = engine.keyword + " " + "x y"
            let (scope, rows) = try enter(typed)
            XCTAssertEqual(scope.token.title, engine.name, typed)
            XCTAssertEqual(scope.token.placeholder, "Search \(engine.name)")
            XCTAssertEqual(rows.map(\.item.title), ["Search \(engine.name) for “x y”"], typed)
            XCTAssertEqual(rows.first?.item.payload.url, f.provider.model.table.searchURL(engineID: engine.id, query: "x y"), typed)
        }
    }

    // MARK: Leaving, through the launcher's state

    func testEscapeAndBackspaceLeaveTheScopeOneLevelAtATime() throws {
        var state = LauncherState(visibleRows: 8)
        let (scope, rows) = try enter("ebay lego")
        state.enterScope(scope)
        state.results.reset(count: rows.count)
        XCTAssertEqual(state.scope?.token.title, "eBay")

        // Tab on the submit row, inside its own scope: the controller opens the actions (the
        // row's scope is the one active), and Escape closes them first.
        XCTAssertEqual(state.handle(.tab), .openActions(row: 0))
        XCTAssertEqual(f.pipeline.scope(for: try XCTUnwrap(rows[0].item.scopeEntry)), scope, "names the scope already active")
        let actions = f.actions(for: rows[0].item, query: "ebay lego")
        XCTAssertEqual(actions.map(\.title), ["Open in Browser", "Copy Link", "Search With…"])
        state.enterActions(count: actions.count)
        XCTAssertEqual(state.handle(.escape), .closeActions)
        state.leaveActions()
        XCTAssertEqual(state.scope, scope, "the scope stays while the actions were open")
        // Then the scope, then the panel.
        XCTAssertEqual(state.handle(.escape), .leaveScope(byBackspace: false))
        XCTAssertNil(state.scope)
        XCTAssertEqual(state.handle(.escape), .hide)

        // Backspace in the empty field takes the token away; out of a scope it does nothing.
        state.enterScope(scope)
        XCTAssertEqual(f.pipeline.setQuery("", scope: scope), [])
        XCTAssertEqual(state.handle(.deleteBackwardInEmptyField), .leaveScope(byBackspace: true))
        XCTAssertNil(state.scope)
        XCTAssertEqual(state.handle(.deleteBackwardInEmptyField), .none)
        // Out of the scope the text is ordinary again: "ebay" alone offers the engine.
        XCTAssertEqual(f.own("ebay").map(\.item.title), ["eBay", "Search Google for “ebay”"])
    }

    // MARK: Tab on a fallback row

    func testTabOnTheFallbackRowEntersGooglesScopeWithTheText() throws {
        let rows = f.own("cats")
        XCTAssertEqual(rows.map(\.item.title), ["Search Google for “cats”"])
        let fallback = rows[0].item
        XCTAssertEqual(fallback.icon, .tile(MonogramTile(colorHex: "#1A73E8", monogram: "G")))
        let entry = try XCTUnwrap(fallback.scopeEntry)
        XCTAssertEqual(entry, ScopeEntry(provider: "websearch", keyword: "g", text: "cats"))
        var state = LauncherState(visibleRows: 8)
        state.results.reset(count: 1)
        XCTAssertEqual(state.handle(.tab), .openActions(row: 0), "the controller enters the scope the row names")
        let scope = try XCTUnwrap(f.pipeline.scope(for: entry))
        XCTAssertEqual(scope.token.title, "Google")
        state.enterScope(scope)
        let inside = f.pipeline.setQuery(entry.text, scope: scope)
        XCTAssertEqual(inside.map(\.item.title), ["Search Google for “cats”"])
        XCTAssertEqual(inside[0].item.id.key, "keyword:google")
        XCTAssertEqual(url(inside.first), "https://www.google.com/search?q=cats")

        // The question after "ask" is what is carried.
        XCTAssertEqual(f.own("ask why is the sky blue").first?.item.scopeEntry?.text, "why is the sky blue")
    }

    // MARK: Return

    func testReturnInTheScopeOpensTheExactURLAndRemembersTheSearch() throws {
        let (_, rows) = try enter("ebay lego technic")
        XCTAssertEqual(try open(rows[0], query: "ebay lego technic"), .dismiss)
        XCTAssertEqual(f.actionHost.effects, [.openURL(URL(string: "https://www.ebay.com/sch/i.html?_nkw=lego+technic")!)])
        XCTAssertEqual(f.provider.model.history?.entries.map(\.query), ["lego technic"])
        XCTAssertEqual(f.provider.model.history?.entries.first?.engineID, "ebay")
        XCTAssertEqual(f.provider.model.history?.entries.first?.date, Date(timeIntervalSince1970: 1_800_000_000), "the registrar's clock")
    }

    // MARK: Recent searches

    func testRecentSearchesAreListedUnderTheSubmitRow() throws {
        let ebay = try scope("ebay")
        for text in ["lego technic", "lens 50mm", "lego"] {
            try open(try XCTUnwrap(f.pipeline.setQuery(text, scope: ebay).first), query: "ebay " + text)
        }
        // On another engine: never listed for eBay.
        try open(try XCTUnwrap(f.own("a legos").first), query: "a legos")

        // Starting with the text, newest first, under the submit row; the text itself is the submit row.
        let le = f.pipeline.setQuery("le", scope: ebay)
        XCTAssertEqual(le.map(\.item.title), ["Search eBay for “le”", "lego", "lens 50mm", "lego technic"])
        XCTAssertEqual(le[1].item.icon, .symbol(WebSearchProvider.recentSymbol))
        XCTAssertEqual(url(le[1]), "https://www.ebay.com/sch/i.html?_nkw=lego")
        XCTAssertEqual(le[1].item.id.key, "recent:ebay:lego")
        let tail = Array(le.map(\.score).dropFirst())
        XCTAssertEqual(tail, tail.sorted(by: >))
        XCTAssertTrue(le.dropFirst().allSatisfy { $0.pin == PinLevel.fallback && $0.score < le[0].score })
        XCTAssertEqual(f.pipeline.setQuery("lego", scope: ebay).map(\.item.title), ["Search eBay for “lego”", "lego technic"])
        XCTAssertEqual(f.pipeline.setQuery("LÉGO T", scope: ebay).map(\.item.title).last, "lego technic", "case and accents ignored")
        // The empty scope lists them all, newest first.
        XCTAssertEqual(f.pipeline.setQuery("", scope: ebay).map(\.item.title), ["lego", "lens 50mm", "lego technic"])
        XCTAssertEqual(f.pipeline.setQuery("", scope: try scope("a")).map(\.item.title), ["legos"])

        // Return on a recent search opens it, moves it to the top, and is not learned as a pick.
        let recent = try XCTUnwrap(f.pipeline.setQuery("", scope: ebay).last)
        let action = try XCTUnwrap(f.registrar.actions.defaultAction(for: recent.item, query: "ebay ", host: f.actionHost))
        XCTAssertFalse(action.countsAsPick)
        XCTAssertEqual(f.run(action, on: recent.item, query: "ebay "), .dismiss)
        XCTAssertEqual(f.actionHost.effects.last, .openURL(URL(string: "https://www.ebay.com/sch/i.html?_nkw=lego+technic")!))
        XCTAssertEqual(f.pipeline.setQuery("", scope: ebay).map(\.item.title), ["lego technic", "lego", "lens 50mm"])

        // Tab on it: the usual actions and a way to forget it.
        let row = try XCTUnwrap(f.pipeline.setQuery("lens", scope: ebay).last)
        let actions = f.actions(for: row.item, query: "ebay lens")
        XCTAssertEqual(actions.map(\.title), ["Open in Browser", "Copy Link", "Search With…", "Remove from Recent Searches"])
        XCTAssertEqual(f.run(actions[3], on: row.item, query: "ebay lens"), .keepOpen)
        XCTAssertEqual(f.pipeline.setQuery("", scope: ebay).map(\.item.title), ["lego technic", "lego"])
    }

    func testWithHistoryOffNothingIsRecordedOrShown() throws {
        let ebay = try scope("ebay")
        try open(try XCTUnwrap(f.pipeline.setQuery("lego", scope: ebay).first), query: "ebay lego")
        XCTAssertEqual(f.pipeline.setQuery("", scope: ebay).map(\.item.title), ["lego"])

        // The page's switch: every engine, and what was kept is deleted.
        let history = f.field("history")
        XCTAssertEqual(history.get(), .bool(true), "on by default")
        history.set(.bool(false))
        XCTAssertEqual(history.get(), .bool(false))
        XCTAssertEqual(f.provider.model.history?.entries, [])
        XCTAssertEqual(f.pipeline.setQuery("", scope: ebay), [])
        try open(try XCTUnwrap(f.pipeline.setQuery("duplo", scope: ebay).first), query: "ebay duplo")
        try open(try XCTUnwrap(f.own("w cats").first), query: "w cats")
        XCTAssertEqual(f.actionHost.effects.count, 3, "the searches still open")
        XCTAssertEqual(f.provider.model.history?.entries, [], "nothing recorded")
        XCTAssertEqual(f.pipeline.setQuery("du", scope: ebay).map(\.item.title), ["Search eBay for “du”"])
        // Saved in the engine table, so it holds at the next launch.
        XCTAssertEqual(SearchEngineStore(storage: f.memory).table.settings(for: "ebay")?.historyEnabled, false)

        history.set(.bool(true))
        try open(try XCTUnwrap(f.pipeline.setQuery("duplo", scope: ebay).first), query: "ebay duplo")
        XCTAssertEqual(f.pipeline.setQuery("", scope: ebay).map(\.item.title), ["duplo"])
    }

    /// One engine switched off by the kit's own setter: hidden at once (`recent(…, in: table)`),
    /// and deleted when the table change prunes the history.
    func testOneEngineSwitchedOffInTheTable() throws {
        let ebay = try scope("ebay"), wiki = try scope("w")
        try open(try XCTUnwrap(f.pipeline.setQuery("lego", scope: ebay).first), query: "ebay lego")
        try open(try XCTUnwrap(f.pipeline.setQuery("cats", scope: wiki).first), query: "w cats")
        try XCTUnwrap(f.provider.model.store).setHistoryEnabled(false, engineID: "ebay")
        f.provider.model.refresh()
        XCTAssertEqual(f.pipeline.setQuery("", scope: ebay), [])
        XCTAssertEqual(f.provider.model.history?.entries.map(\.engineID), ["wikipedia"], "pruned")
        try open(try XCTUnwrap(f.pipeline.setQuery("duplo", scope: ebay).first), query: "ebay duplo")
        XCTAssertEqual(f.provider.model.history?.entries.map(\.query), ["cats"])
        XCTAssertEqual(f.pipeline.setQuery("", scope: wiki).map(\.item.title), ["cats"])
        // Removing an engine forgets its searches.
        f.setTable(f.tableRows().filter { $0[1] != "Wikipedia" })
        XCTAssertEqual(f.provider.model.history?.entries, [])
    }

    func testClearSearchHistory() throws {
        let ebay = try scope("ebay")
        for text in ["lego", "duplo"] { try open(try XCTUnwrap(f.pipeline.setQuery(text, scope: ebay).first), query: "ebay " + text) }
        let clear = f.field("clearHistory")
        XCTAssertEqual(clear.kind, .button(title: "Clear Search History…"))
        XCTAssertEqual(clear.confirmation?.message, "Clear the recent web searches?")
        XCTAssertEqual(clear.confirmation?.detail, "2 recent searches will be deleted. You can’t undo this.")
        XCTAssertEqual(clear.confirmation?.button, "Clear History")
        XCTAssertEqual(clear.confirmation?.losesData, true)
        clear.set(.null)
        XCTAssertEqual(f.pipeline.setQuery("", scope: ebay), [])
        XCTAssertEqual(f.field("clearHistory").confirmation?.detail, "No searches are stored. You can’t undo this.")
    }

    func testSearchWithFromTheScopeRemembersTheOtherEngine() throws {
        let (_, rows) = try enter("ebay lego")
        let with = try XCTUnwrap(f.actions(for: rows[0].item, query: "ebay lego").first { $0.title == "Search With…" })
        guard case .showActions(let title, let list) = f.run(with, on: rows[0].item, query: "ebay lego") else { return XCTFail("no list") }
        XCTAssertEqual(title, "Search for “lego” with")
        XCTAssertEqual(list.map(\.title), DefaultEngines.all.map(\.name).filter { $0 != "eBay" })
        let amazon = try XCTUnwrap(list.first { $0.title == "Amazon" })
        XCTAssertEqual(amazon.icon, .tile(MonogramTile(colorHex: "#FF9900", monogram: "a", darkText: true)), "Amazon’s own lower-case a, not the kit’s “Am”")
        XCTAssertEqual(f.run(amazon, on: rows[0].item, query: "ebay lego"), .dismiss)
        XCTAssertEqual(f.actionHost.effects, [.openURL(URL(string: "https://www.amazon.com/s?k=lego")!)])
        XCTAssertEqual(f.provider.model.history?.entries.map(\.engineID), ["amazon"])
        // Copy Link copies exactly what its subtitle shows, and is no search.
        let copy = try XCTUnwrap(f.actions(for: rows[0].item, query: "ebay lego").first { $0.title == "Copy Link" })
        XCTAssertEqual(copy.subtitle, "https://www.ebay.com/sch/i.html?_nkw=lego")
        _ = f.run(copy, on: rows[0].item, query: "ebay lego")
        XCTAssertEqual(f.actionHost.effects.last, .copy("https://www.ebay.com/sch/i.html?_nkw=lego"))
        XCTAssertEqual(f.provider.model.history?.entries.count, 1)
    }

    /// The fallback search under ordinary text and a typed address are not "searches on an
    /// engine" the user chose, so they are not remembered.
    func testFallbackSearchesAndAddressesAreNotRemembered() throws {
        try open(try XCTUnwrap(f.own("best coffee").first), query: "best coffee")
        try open(try XCTUnwrap(f.own("example.com").first), query: "example.com")
        XCTAssertEqual(f.actionHost.effects, [.openURL(URL(string: "https://www.google.com/search?q=best+coffee")!),
                                              .openURL(URL(string: "https://example.com")!)])
        XCTAssertEqual(f.provider.model.history?.entries, [])
    }

    // MARK: Discovery

    func testTheStartOfAnEnginesNameOrKeywordOffersTheEngine() throws {
        f.remove()
        f = WebSearchFixture(neighbours: [FixtureProvider(id: "apps", kind: .app, names: ["Ebay Sniper", "Wikipedia Reader", "Overcast"])])
        // Below an application whose name starts with the same text.
        XCTAssertEqual(f.titles("eba"), ["Ebay Sniper", "eBay", "Search Google for “eba”"])
        XCTAssertEqual(f.titles("wiki"), ["Wikipedia Reader", "Wikipedia", "Search Google for “wiki”"])
        let ebay = try XCTUnwrap(f.own("eba").first)
        XCTAssertEqual(ebay.item.id.key, "engine:ebay")
        XCTAssertEqual(ebay.item.title, "eBay")
        XCTAssertEqual(ebay.item.subtitle, "Search eBay")
        XCTAssertEqual(ebay.item.kind, .webSearch)
        XCTAssertEqual(ebay.item.icon, .tile(MonogramTile(colorHex: "#0064D2", monogram: "eB")))
        XCTAssertEqual(ebay.item.scopeEntry, ScopeEntry(provider: "websearch", keyword: "ebay"))
        XCTAssertEqual(ebay.item.payload, .none)
        XCTAssertEqual(ebay.pin, PinLevel.none, "among the real results")
        XCTAssertEqual(ebay.score, ScoreScale.prefixMatch(queryLength: 3))
        // Tab names a declared scope, entered with an empty field.
        let scope = try XCTUnwrap(f.pipeline.scope(for: try XCTUnwrap(ebay.item.scopeEntry)))
        XCTAssertEqual(scope.token.title, "eBay")
        XCTAssertEqual(f.pipeline.setQuery("", scope: scope), [])

        // Several engines share a start; the kit's order, at most five.
        XCTAssertEqual(f.own("goo").map(\.item.title), ["Google", "Google Maps", "Google Images", "Google Translate",
                                                         "Search Google for “goo”"])
        // The keyword typed whole, though the name does not show it.
        XCTAssertEqual(f.own("gh").first?.item.title, "GitHub")
        // A later word of the name, or the start of a keyword the title does not show: under every
        // row whose title starts a word with the text.
        let over = f.rows("over")
        XCTAssertEqual(over.map(\.item.title), ["Overcast", "Stack Overflow", "Search Google for “over”"])
        XCTAssertEqual(over[1].score, ScoreScale.wordStartMatch(queryLength: 4) - 1)
        // Not with a keyword: "ebay lego" is a search, not a name.
        XCTAssertFalse(f.own("ebay lego").contains { $0.item.id.key.hasPrefix("engine:") })
    }

    func testASingleLetterOffersOneEngineByNameUnderEverythingElse() {
        // An engine whose name starts with the letter: one row, in the fallback tier.
        XCTAssertEqual(f.own("e").map(\.item.title), ["eBay", "Search Google for “e”"])
        XCTAssertEqual(f.own("e").first?.pin, PinLevel.fallback)
        XCTAssertEqual(f.own("y").map(\.item.title), ["YouTube", "Search Google for “y”"])
        // Under every application that matched.
        let g = f.rows("g")
        let engine = g.firstIndex { $0.item.title == "Google" }!
        XCTAssertTrue(g[..<engine].allSatisfy { $0.item.kind == .app }, "\(g.map(\.item.title))")
        XCTAssertGreaterThan(engine, 0)
        // A later word or a keyword's start is not enough for a single letter.
        XCTAssertEqual(f.own("o").map(\.item.title), ["Search Google for “o”"], "Stack Overflow is a later word")
        XCTAssertEqual(f.own("x").map(\.item.title), ["Search Google for “x”"])
    }

    // MARK: Keywords

    /// A keyword switched off in settings (an override written before this provider kept its
    /// keywords itself) is not read as a search, whatever the text starts with.
    func testASwitchedOffKeywordIsOrdinaryText() throws {
        _ = f.registrar.settings.update { $0.keywordOverrides = [KeywordOverride(provider: "websearch", keyword: "w", change: .disable)] }
        XCTAssertEqual(f.own("w cats").map(\.item.title), ["Search Google for “w cats”"])
        XCTAssertNil(f.pipeline.scopeEntered(byTyping: "w cats"))
        XCTAssertEqual(f.own("w").map(\.item.title).last, "Search Google for “w”")
    }

    func testTheKeywordsTableRenamesAnEngineInTheEngineTable() throws {
        let catalog = f.registrar.keywordCatalog
        let entry = try XCTUnwrap(catalog.entry(provider: "websearch", keyword: "ebay"))
        XCTAssertTrue(entry.isManagedByProvider)
        XCTAssertTrue(entry.opensScope)
        XCTAssertEqual(entry.defaultPrefix, "ebay")
        XCTAssertNil(catalog.setPrefix("eb", for: entry))
        XCTAssertEqual(SearchEngineStore(storage: f.memory).table.engine(id: "ebay")?.keyword, "eb", "saved in the engine table")
        XCTAssertEqual(f.registrar.settings.settings.keywordOverrides, [], "not in settings")
        XCTAssertEqual(f.tableRows()[6][0], "eb", "the Search Engines table shows the same keyword")
        XCTAssertEqual(url(f.own("eb lego").first), "https://www.ebay.com/sch/i.html?_nkw=lego")
        XCTAssertEqual(f.pipeline.scopeEntered(byTyping: "eb lego")?.scope.token.title, "eBay")
        XCTAssertNil(f.pipeline.scopeEntered(byTyping: "ebay lego"))

        let renamed = try XCTUnwrap(catalog.entry(provider: "websearch", keyword: "eb"))
        XCTAssertEqual(renamed.defaultPrefix, "ebay", "the shipped keyword")
        XCTAssertTrue(renamed.isChanged)
        XCTAssertEqual(catalog.setEnabled(false, for: renamed)?.message,
                       "A search keeps its keyword. To stop using eBay, turn it off in Search Engines.")
        XCTAssertNil(catalog.restoreDefault(for: renamed))
        XCTAssertEqual(f.provider.model.table.engine(id: "ebay")?.keyword, "ebay")
    }

    /// The provider's own check, in the kit's words: another feature's keyword names its owner.
    func testAnotherFeaturesKeywordIsRefusedByName() throws {
        f.remove()
        let clipboard = FixtureProvider(id: "clipboard", kind: .clipboard, names: [])
        clipboard.keywords = [ProviderKeyword(prefix: "clip", requiresSpace: true, exclusive: false, title: "Clipboard History")]
        let emoji = FixtureProvider(id: "emoji", kind: .text, names: [])
        emoji.keywords = [ProviderKeyword(prefix: ":", requiresSpace: false, exclusive: true, title: "Emoji")]
        f = WebSearchFixture(neighbours: [clipboard, emoji])
        let ebay = try XCTUnwrap(f.provider.keywords.first { $0.prefix == "ebay" })
        XCTAssertEqual(f.provider.setKeyword(ebay, to: "clip"), "“clip” is already used by Clipboard History.")
        XCTAssertEqual(f.provider.setKeyword(ebay, to: "g"), "“g” is already the keyword for Google.")
        XCTAssertEqual(f.provider.model.table.engine(id: "ebay")?.keyword, "ebay", "nothing changed")
        // And in the Search Engines table.
        f.setTable(f.tableRows() + [["clip", "Mine", "https://example.org/?q={searchTerms}"]])
        XCTAssertEqual(f.status, "Row 20: “clip” is already used by Clipboard History")
    }

    // MARK: Suggestions

    func testSuggestionsStayOffAndSaySo() {
        let line = f.field("suggestions")
        XCTAssertEqual(line.kind, .info)
        XCTAssertEqual(line.get(), .string("Off for every search"))
        XCTAssertEqual(line.help, SearchEngineSettings.suggestionsPrivacyNote)
        for engine in DefaultEngines.all {
            XCTAssertNil(f.provider.model.table.suggestionsURLIfEnabled(engineID: engine.id, query: "lego"), engine.id)
        }
    }

    // MARK: On disk

    func testRecentSearchesAreWrittenOnlyWhenASearchIsMade() throws {
        f.remove()
        let storage = TemporaryStorage.make("monocle-websearch-history")
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                        clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        registrar.register(modules: [WebSearchModule.self])
        let pipeline = registrar.makePipeline()
        registrar.startAll(host: RecordingProviderHost(storage: storage))
        let scope = try XCTUnwrap(pipeline.scopeEntered(byTyping: "ebay lego"))
        _ = pipeline.setQuery("", scope: scope.scope)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [], "reading and pruning write nothing")

        let row = try XCTUnwrap(pipeline.setQuery(scope.rest, scope: scope.scope).first)
        let host = RecordingActionHost()
        let action = try XCTUnwrap(registrar.actions.defaultAction(for: row.item, query: "ebay lego", host: host))
        _ = action.perform(ActionContext(item: row.item, query: "ebay lego", host: host))
        let file = storage.moduleDirectory("WebSearch").appendingPathComponent("search-history.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        registrar.stopAll()

        // The next launch lists it.
        let again = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        again.register(modules: [WebSearchModule.self])
        let next = again.makePipeline()
        again.startAll(host: RecordingProviderHost(storage: storage))
        let ebay = try XCTUnwrap(next.scope(provider: "websearch", keyword: "ebay"))
        XCTAssertEqual(next.setQuery("", scope: ebay).map(\.item.title), ["lego"])
        again.stopAll()
        f = WebSearchFixture()
    }
}
