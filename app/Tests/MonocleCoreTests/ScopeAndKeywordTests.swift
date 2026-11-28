import XCTest
import MonocleTestSupport
@testable import MonocleCore

/// A provider that declares search engines the way MonocleWebSearch will (SPEC 16): one
/// non-exclusive keyword per engine, each opening a scope. It records every query it is asked.
@MainActor
final class EngineFixture: Provider {
    let id: ProviderID = "engines"
    var keywords: [ProviderKeyword]
    private(set) var queries: [Query] = []

    static let ebay = ProviderKeyword(prefix: "ebay", requiresSpace: true, exclusive: false, title: "Search eBay",
                                      scope: ScopeToken(title: "eBay", tile: MonogramTile(colorHex: "#0064D2", monogram: "eB")))
    static let wiki = ProviderKeyword(prefix: "w", requiresSpace: true, exclusive: false, title: "Search Wikipedia",
                                      scope: ScopeToken(title: "Wikipedia", tile: MonogramTile(colorHex: "#E8E8E8", monogram: "W",
                                                                                               darkText: true)))
    static let google = ProviderKeyword(prefix: "g", requiresSpace: true, exclusive: false, title: "Search Google",
                                        scope: ScopeToken(title: "Google", tile: MonogramTile(colorHex: "#4285F4", monogram: "G"),
                                                          entersWhenTyped: false))

    init(keywords: [ProviderKeyword] = [EngineFixture.ebay, EngineFixture.wiki, EngineFixture.google]) {
        self.keywords = keywords
    }

    func query(_ query: Query, into results: inout [Candidate]) {
        queries.append(query)
        guard let k = query.keyword, !query.text.isEmpty else { return }
        results.append(Candidate(item: Item(id: ItemID(provider: id, key: k.prefix + ":" + query.text), kind: .webSearch,
                                            title: "Search \(k.scope?.title ?? k.prefix) for “\(query.text)”"),
                                 score: ScoreScale.prefixMatch(queryLength: query.raw.count)))
    }
}

@MainActor
final class KeywordOverrideRoutingTests: XCTestCase {
    func calc() -> FixtureProvider {
        let p = FixtureProvider(id: "calc", kind: .calculation, names: ["2+2"])
        p.keywords = [ProviderKeyword(prefix: "=", requiresSpace: false, exclusive: true, title: "Calculate")]
        return p
    }
    func clip() -> FixtureProvider {
        let p = FixtureProvider(id: "clipboard", kind: .clipboard, names: ["copied text"])
        p.keywords = [ProviderKeyword(prefix: "clip", requiresSpace: true, exclusive: false, title: "Clipboard History")]
        return p
    }

    func testARenamedKeywordReachesItsProviderAsDeclared() {
        var router = QueryRouter()
        router.register(provider: "calc", keywords: calc().keywords,
                        overrides: [KeywordOverride(provider: "calc", keyword: "=", change: .rename("#"))])
        let r = router.resolve("#2+2")
        XCTAssertEqual(r.exclusive?.provider, "calc")
        XCTAssertEqual(r.exclusive?.query.keyword?.prefix, "=", "the provider is handed the keyword it declared")
        XCTAssertEqual(r.exclusive?.query.raw, "=2+2", "and the text spelled with it")
        XCTAssertEqual(r.exclusive?.query.text, "2+2")
        XCTAssertNil(router.resolve("=2+2").exclusive, "the old prefix no longer routes")
    }

    func testASpaceKeywordRenamedOrSwitchedOff() {
        var router = QueryRouter()
        router.register(provider: "clipboard", keywords: clip().keywords,
                        overrides: [KeywordOverride(provider: "clipboard", keyword: "CLIP", change: .rename("cb"))])
        let routed = router.resolve("cb note").routes[0].query
        XCTAssertEqual(routed.keyword?.prefix, "clip")
        XCTAssertEqual(routed.raw, "clip note")
        XCTAssertEqual(routed.text, "note")
        XCTAssertNil(router.resolve("clip note").routes[0].query.keyword)

        var off = QueryRouter()
        off.register(provider: "clipboard", keywords: clip().keywords,
                     overrides: [KeywordOverride(provider: "clipboard", keyword: "clip", change: .disable)])
        let plain = off.resolve("clip note").routes[0].query
        XCTAssertNil(plain.keyword, "a switched-off keyword is ordinary text")
        XCTAssertEqual(plain.raw, "clip note")
        XCTAssertEqual(plain.text, "clip note")
    }

    func testAnOverrideForAnotherProviderChangesNothing() {
        var router = QueryRouter()
        router.register(provider: "calc", keywords: calc().keywords,
                        overrides: [KeywordOverride(provider: "other", keyword: "=", change: .disable)])
        XCTAssertEqual(router.resolve("=1").exclusive?.provider, "calc")
    }

    func testARenameIntoAnotherExclusiveKeywordIsAConflict() {
        var router = QueryRouter()
        router.register(provider: "calc", keywords: calc().keywords)
        let emoji = [ProviderKeyword(prefix: ":", requiresSpace: false, exclusive: true)]
        router.register(provider: "emoji", keywords: emoji, overrides: [KeywordOverride(provider: "emoji", keyword: ":", change: .rename("="))])
        XCTAssertEqual(router.conflicts.count, 1)
        XCTAssertEqual(router.resolve("=1").exclusive?.provider, "calc", "the one registered first keeps it")
    }

    func testThePipelineFollowsTheSettings() throws {
        let storage = TemporaryStorage.make()
        defer { TemporaryStorage.remove(storage) }
        let store = SettingsStore(storage: storage)
        let registrar = ModuleRegistrar(storage: storage, settings: store, clock: FixedClock(date: Date()))
        let c = calc()
        registrar.add(provider: c)
        let pipeline = registrar.makePipeline()
        pipeline.setQuery("=2+2")
        XCTAssertEqual(c.queries.last?.keyword?.prefix, "=")
        store.update { $0.keywordOverrides = [KeywordOverride(provider: "calc", keyword: "=", change: .rename("#"))] }
        XCTAssertEqual(pipeline.keywordOverrides.count, 1, "the pipeline read the change")
        pipeline.setQuery("#2+2")
        XCTAssertEqual(c.queries.last?.raw, "=2+2")
        XCTAssertEqual(c.queries.last?.keyword?.prefix, "=")
        store.update { $0.keywordOverrides = [] }
        pipeline.setQuery("#2+2")
        XCTAssertNil(c.queries.last?.keyword)
    }
}

final class KeywordOverrideSettingsTests: XCTestCase {
    func testRoundTripAndTolerantDecoding() throws {
        var s = Settings()
        s.keywordOverrides = [KeywordOverride(provider: "calc", keyword: "=", change: .rename("#")),
                              KeywordOverride(provider: "clipboard", keyword: "clip", change: .disable)]
        let data = try JSONEncoder().encode(s)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains(##""prefix":"#""##), json)
        XCTAssertTrue(json.contains(#""disabled":true"#), json)
        let back = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertEqual(back.keywordOverrides, s.keywordOverrides)
        XCTAssertEqual(back, s)
        // Nothing is written while there is nothing to say.
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(Settings()), as: UTF8.self).contains("keywordOverrides"))

        let mixed = ##"{"keywordOverrides":[{"provider":"calc","keyword":"=","prefix":"#"},{"provider":"x"},7]}"##
        let decoded = try JSONDecoder().decode(Settings.self, from: Data(mixed.utf8))
        XCTAssertEqual(decoded.keywordOverrides, [KeywordOverride(provider: "calc", keyword: "=", change: .rename("#"))])
        XCTAssertEqual(decoded.problems.count, 2, "each bad entry is reported on its own: \(decoded.problems)")
        let wrong = try JSONDecoder().decode(Settings.self, from: Data(#"{"keywordOverrides":"no"}"#.utf8))
        XCTAssertEqual(wrong.keywordOverrides, [])
        XCTAssertEqual(wrong.problems.count, 1)
    }

    func testTheLastEntryForAKeywordWins() {
        let list = [KeywordOverride(provider: "calc", keyword: "=", change: .rename("#")),
                    KeywordOverride(provider: "calc", keyword: "=", change: .disable)]
        XCTAssertEqual(KeywordOverride.change(for: "calc", prefix: "=", in: list), .disable)
        XCTAssertNil(KeywordOverride.change(for: "calc", prefix: "+", in: list))
    }

    func testAFreshInstallFollowsTheSystemAppearance() {
        XCTAssertEqual(Settings().themeName, "System", "SPEC 18: the default theme is System")
    }
}

/// A provider that keeps one of its keywords itself, as the web searches keep an engine's.
@MainActor
final class SelfEditingProvider: KeywordEditingProvider {
    let id: ProviderID = "engines"
    var keywords = [ProviderKeyword(prefix: "ebay", requiresSpace: true, exclusive: false, title: "Search eBay")]
    var calls: [String?] = []
    var refusal: String?
    func query(_ query: Query, into results: inout [Candidate]) {}
    func managesKeyword(_ keyword: ProviderKeyword) -> Bool { keyword.prefix != "keep" }
    func defaultPrefix(of keyword: ProviderKeyword) -> String { "ebay" }
    func setKeyword(_ keyword: ProviderKeyword, to prefix: String?) -> String? {
        calls.append(prefix)
        if let refusal { return refusal }
        if let prefix { keywords[0].prefix = prefix }
        return nil
    }
}

@MainActor
final class KeywordCatalogTests: XCTestCase {
    var storage: StorageRoot!
    var store: SettingsStore!
    var registrar: ModuleRegistrar!

    override func setUp() async throws {
        storage = TemporaryStorage.make()
        store = SettingsStore(storage: storage)
        registrar = ModuleRegistrar(storage: storage, settings: store, clock: FixedClock(date: Date()))
    }
    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    func provider(_ id: ProviderID, _ keywords: [ProviderKeyword]) -> FixtureProvider {
        let p = FixtureProvider(id: id, kind: ItemKind(id.rawValue), names: ["x"])
        p.keywords = keywords
        registrar.add(provider: p)
        return p
    }

    func standard() {
        _ = provider("calc", [ProviderKeyword(prefix: "=", requiresSpace: false, exclusive: true, title: "Calculate")])
        _ = provider("emoji", [ProviderKeyword(prefix: ":", requiresSpace: false, exclusive: true, title: "Emoji & Symbols"),
                               ProviderKeyword(prefix: "emoji", requiresSpace: true, exclusive: false, title: "Emoji & Symbols")])
        _ = provider("clipboard", [ProviderKeyword(prefix: "clip", requiresSpace: true, exclusive: false, title: "Clipboard History"),
                                   ProviderKeyword(prefix: "clipboard", requiresSpace: true, exclusive: false, title: "Clipboard History")])
        registrar.add(provider: EngineFixture())
    }

    func entry(_ provider: ProviderID, _ keyword: String) throws -> KeywordEntry {
        try XCTUnwrap(registrar.keywordCatalog.entry(provider: provider, keyword: keyword))
    }

    func testEveryDeclaredKeywordIsListed() throws {
        standard()
        let all = registrar.keywordCatalog.entries
        XCTAssertEqual(all.map { "\($0.provider):\($0.defaultPrefix)" },
                       ["calc:=", "emoji::", "emoji:emoji", "clipboard:clip", "clipboard:clipboard", "engines:ebay", "engines:w", "engines:g"])
        let calc = try entry("calc", "=")
        XCTAssertEqual(calc.title, "Calculate")
        XCTAssertEqual(calc.currentPrefix, "=")
        XCTAssertTrue(calc.exclusive)
        XCTAssertFalse(calc.requiresSpace)
        XCTAssertFalse(calc.opensScope)
        XCTAssertFalse(calc.isChanged)
        XCTAssertTrue(try entry("engines", "ebay").opensScope)
        XCTAssertTrue(try entry("engines", "EBAY").requiresSpace, "looked up without regard to case")
    }

    func testProblemsAreSaidInPlainWords() throws {
        standard()
        let cat = registrar.keywordCatalog
        let calc = try entry("calc", "=")
        let clip = try entry("clipboard", "clip")
        XCTAssertEqual(cat.validate("", for: calc)?.message, "Type a keyword.")
        XCTAssertEqual(cat.validate("   ", for: calc)?.message, "Type a keyword.")
        XCTAssertEqual(cat.validate("a b", for: clip)?.message, "A keyword can’t contain spaces.")
        XCTAssertEqual(cat.validate(String(repeating: "x", count: 25), for: clip)?.message,
                       "A keyword can be at most 24 characters long.")
        XCTAssertEqual(cat.validate("~/", for: calc)?.message, "“~/” is reserved for browsing folders.")
        XCTAssertEqual(cat.validate("~", for: calc)?.message, "“~/” is reserved for browsing folders.",
                       "a prefix that needs no space and starts a reserved one would hide it")
        XCTAssertEqual(cat.validate("ebay", for: clip)?.message, "“ebay” is already used by Search eBay.")
        XCTAssertEqual(cat.validate("EBAY", for: clip)?.message, "“EBAY” is already used by Search eBay.")
        XCTAssertEqual(cat.validate("c", for: calc)?.message, "“c” would hide “clip”, used by Clipboard History.")
        XCTAssertEqual(cat.validate(":x", for: calc)?.message, "“:x” starts with “:”, used by Emoji & Symbols.")
        XCTAssertNil(cat.validate("cb", for: clip), "a new word clashes with nothing")
        XCTAssertNil(cat.validate(" cb ", for: clip), "spaces around it are dropped")
        XCTAssertNil(cat.validate("clip", for: clip), "its own prefix is no clash")
        XCTAssertNil(cat.validate("c", for: clip), "a keyword that needs a space hides nothing")
        XCTAssertNil(cat.validate("emojis", for: clip), "two space keywords overlap only when equal")
    }

    func testChangesAreStoredAndRouted() throws {
        standard()
        let cat = registrar.keywordCatalog
        let pipeline = registrar.makePipeline()
        let calcProvider = registrar.providers[0] as! FixtureProvider

        XCTAssertEqual(cat.setPrefix("c", for: try entry("calc", "=")), .clash(prefix: "c", other: "clip", title: "Clipboard History",
                                                                               relation: .hides))
        XCTAssertEqual(store.settings.keywordOverrides, [], "a refused change writes nothing")

        XCTAssertNil(cat.setPrefix(" # ", for: try entry("calc", "=")))
        XCTAssertEqual(store.settings.keywordOverrides, [KeywordOverride(provider: "calc", keyword: "=", change: .rename("#"))])
        XCTAssertEqual(try entry("calc", "=").currentPrefix, "#")
        XCTAssertTrue(try entry("calc", "=").isChanged)
        pipeline.setQuery("#1+1")
        XCTAssertEqual(calcProvider.queries.last?.raw, "=1+1", "the next keystroke routes by the new keyword")

        XCTAssertNil(cat.setEnabled(false, for: try entry("calc", "=")))
        XCTAssertNil(try entry("calc", "=").currentPrefix)
        XCTAssertNil(cat.validate("#", for: try entry("clipboard", "clip")), "a switched-off keyword clashes with nothing")
        pipeline.setQuery("=1+1")
        XCTAssertNil(calcProvider.queries.last?.keyword)

        XCTAssertNil(cat.setEnabled(true, for: try entry("calc", "=")))
        XCTAssertEqual(try entry("calc", "=").currentPrefix, "=", "switched on again as declared")
        XCTAssertEqual(store.settings.keywordOverrides, [])

        XCTAssertNil(cat.setPrefix("cb", for: try entry("clipboard", "clip")))
        XCTAssertNil(cat.setPrefix("CLIP", for: try entry("clipboard", "clip")))
        XCTAssertEqual(store.settings.keywordOverrides, [], "the default in other letters is the default")
        XCTAssertNil(cat.setPrefix("cb", for: try entry("clipboard", "clip")))
        XCTAssertNil(cat.restoreDefault(for: try entry("clipboard", "clip")))
        XCTAssertEqual(store.settings.keywordOverrides, [])

        XCTAssertNil(cat.setPrefix("cb", for: try entry("clipboard", "clip")))
        XCTAssertNil(cat.setPrefix("#", for: try entry("calc", "=")))
        cat.restoreAllDefaults()
        XCTAssertEqual(store.settings.keywordOverrides, [])
        XCTAssertEqual(pipeline.keywordOverrides, [])
    }

    func testSwitchingOnAgainIsRefusedWhenTheKeywordWasTaken() throws {
        standard()
        let cat = registrar.keywordCatalog
        XCTAssertNil(cat.setEnabled(false, for: try entry("clipboard", "clip")))
        XCTAssertNil(cat.setPrefix("clip", for: try entry("emoji", "emoji")))
        XCTAssertEqual(cat.setEnabled(true, for: try entry("clipboard", "clip"))?.message,
                       "“clip” is already used by Emoji & Symbols.")
        XCTAssertNil(try entry("clipboard", "clip").currentPrefix)
    }

    func testReservedKeywordsCannotBeChanged() throws {
        _ = provider("files", BrowseQuery.keywords)
        let cat = registrar.keywordCatalog
        let home = try entry("files", "~/")
        XCTAssertFalse(home.isEditable)
        XCTAssertEqual(cat.setPrefix("h/", for: home), .fixed(prefix: "~/", use: "browsing folders"))
        XCTAssertEqual(cat.validate("h/", for: home)?.message, "“~/” is used for browsing folders and can’t be changed.")
        XCTAssertNil(cat.validate("~/", for: home), "its own prefix stays acceptable")
        XCTAssertNotNil(cat.setEnabled(false, for: home))
        XCTAssertNil(cat.setEnabled(true, for: home))
        XCTAssertEqual(store.settings.keywordOverrides, [])
    }

    func testAKeywordItsProviderKeepsGoesToTheProvider() throws {
        let p = SelfEditingProvider()
        registrar.add(provider: p)
        let cat = registrar.keywordCatalog
        let e = try entry("engines", "ebay")
        XCTAssertTrue(e.isManagedByProvider)
        XCTAssertNil(cat.setPrefix("eb", for: e))
        XCTAssertEqual(p.calls, ["eb"])
        XCTAssertEqual(store.settings.keywordOverrides, [], "nothing in settings for a keyword its provider keeps")
        let renamed = try entry("engines", "eb")
        XCTAssertEqual(renamed.defaultPrefix, "ebay")
        XCTAssertTrue(renamed.isChanged)
        p.refusal = "That engine is switched off."
        XCTAssertEqual(cat.setEnabled(false, for: renamed)?.message, "That engine is switched off.")
    }
}

@MainActor
final class SearchScopeRoutingTests: XCTestCase {
    func router(overrides: [KeywordOverride] = []) -> QueryRouter {
        var r = QueryRouter()
        r.register(provider: "apps", keywords: [])
        r.register(provider: "engines", keywords: EngineFixture().keywords, overrides: overrides)
        return r
    }

    func testTypingAKeywordAndASpaceEntersItsScope() throws {
        let r = router()
        let entered = try XCTUnwrap(r.scopeEntered(byTyping: "ebay lego"))
        XCTAssertEqual(entered.scope.provider, "engines")
        XCTAssertEqual(entered.scope.keyword, EngineFixture.ebay)
        XCTAssertEqual(entered.scope.token.title, "eBay")
        XCTAssertEqual(entered.scope.token.placeholder, "Search eBay")
        XCTAssertEqual(entered.rest, "lego")
        XCTAssertEqual(r.scopeEntered(byTyping: "ebay ")?.rest, "")
        XCTAssertEqual(r.scopeEntered(byTyping: "eBay  lego")?.rest, "lego", "case and extra spaces do not matter")
        XCTAssertNil(r.scopeEntered(byTyping: "ebay"), "no space yet")
        XCTAssertNil(r.scopeEntered(byTyping: "ebayer x"))
        XCTAssertNil(r.scopeEntered(byTyping: "lego ebay "))
        // A one-letter keyword needs one more character after the space (SPEC 16).
        XCTAssertNil(r.scopeEntered(byTyping: "w "))
        XCTAssertNil(r.scopeEntered(byTyping: "w   "))
        XCTAssertEqual(r.scopeEntered(byTyping: "w c")?.rest, "c")
        // A scope that only Tab enters.
        XCTAssertNil(r.scopeEntered(byTyping: "g chrome"))
        XCTAssertNotNil(r.scope(provider: "engines", keyword: "G"), "it is still there for Tab")
    }

    func testRenamedAndSwitchedOffScopeKeywords() throws {
        let renamed = router(overrides: [KeywordOverride(provider: "engines", keyword: "ebay", change: .rename("eb"))])
        XCTAssertEqual(renamed.scopeEntered(byTyping: "eb lego")?.scope.keyword.prefix, "ebay")
        XCTAssertNil(renamed.scopeEntered(byTyping: "ebay lego"))
        XCTAssertNotNil(renamed.scope(for: ScopeEntry(provider: "engines", keyword: "ebay")), "Tab names it as declared")
        let off = router(overrides: [KeywordOverride(provider: "engines", keyword: "ebay", change: .disable)])
        XCTAssertNil(off.scopeEntered(byTyping: "ebay lego"))
        XCTAssertNil(off.scope(for: ScopeEntry(provider: "engines", keyword: "ebay")))
        XCTAssertNil(router().scope(for: ScopeEntry(provider: "apps", keyword: "ebay")), "only what was declared")
    }

    func testAScopedQueryGoesToItsProviderAloneAsIfTyped() throws {
        let apps = FixtureProvider(id: "apps", kind: .app, names: ["Lego Builder"])
        let engines = EngineFixture()
        let pipeline = QueryPipeline(providers: [apps, engines])
        let scope = try XCTUnwrap(pipeline.scopeEntered(byTyping: "ebay lego")?.scope)
        let rows = pipeline.setQuery("lego ", scope: scope)
        XCTAssertEqual(rows.map(\.item.title), ["Search eBay for “lego”"], "the applications are not asked")
        XCTAssertTrue(apps.queries.isEmpty)
        let q = try XCTUnwrap(engines.queries.last)
        XCTAssertEqual(q.raw, "ebay lego ")
        XCTAssertEqual(q.text, "lego")
        XCTAssertEqual(q.keyword, EngineFixture.ebay)
        XCTAssertEqual(pipeline.query.keyword, EngineFixture.ebay, "the ranker sees the keyword, as for an exclusive one")
        XCTAssertEqual(pipeline.scope, scope)
        XCTAssertEqual(pipeline.typedText, "lego ")
        // Running it again (the ranker's memory changed) and reading the keywords again keep the scope.
        pipeline.refresh()
        XCTAssertEqual(engines.queries.last?.raw, "ebay lego ")
        pipeline.reloadKeywords()
        pipeline.refresh(changed: "engines")
        XCTAssertEqual(engines.queries.last?.raw, "ebay lego ")
        XCTAssertTrue(apps.queries.isEmpty)
        // Out of the scope again: everyone answers.
        pipeline.setQuery("lego")
        XCTAssertNil(pipeline.scope)
        XCTAssertEqual(apps.queries.count, 1)
    }

    func testScopeRaw() {
        let scope = SearchScope(provider: "engines", keyword: EngineFixture.ebay, token: EngineFixture.ebay.scope!)
        XCTAssertEqual(scope.raw(for: "lego"), "ebay lego")
        XCTAssertEqual(scope.raw(for: ""), "ebay ")
        XCTAssertTrue(scope.matches(ScopeEntry(provider: "engines", keyword: "EBay")))
        XCTAssertFalse(scope.matches(ScopeEntry(provider: "other", keyword: "ebay")))
    }

    func testAnItemCarriesItsScopeEntry() throws {
        let item = Item(id: ItemID(provider: "engines", key: "fallback"), kind: .webSearch, title: "Search Google for “cats”",
                        icon: .tile(MonogramTile(colorHex: "#4285F4", monogram: "G")),
                        scopeEntry: ScopeEntry(provider: "engines", keyword: "g", text: "cats"))
        let back = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(back, item)
        // An item stored before scopes existed still decodes.
        let old = #"{"id":{"provider":"apps","key":"x"},"kind":"app","title":"X","subtitle":"","icon":{"none":{}},"payload":{"none":{}}}"#
        let decoded = try JSONDecoder().decode(Item.self, from: Data(old.utf8))
        XCTAssertNil(decoded.scopeEntry)
    }
}

@MainActor
final class LauncherStateScopeTests: XCTestCase {
    let scope = SearchScope(provider: "engines", keyword: EngineFixture.ebay, token: EngineFixture.ebay.scope!)

    func testEscapeGoesBackOneLevelAtATime() {
        var s = LauncherState(visibleRows: 9)
        s.results.reset(count: 3)
        s.enterScope(scope)
        s.enterActions(count: 2)
        XCTAssertEqual(s.handle(.escape), .closeActions)
        s.leaveActions()
        XCTAssertEqual(s.scope, scope, "closing the action list keeps the scope")
        XCTAssertEqual(s.handle(.escape), .leaveScope(byBackspace: false))
        XCTAssertNil(s.scope)
        XCTAssertEqual(s.handle(.escape), .hide)
    }

    func testBackspaceInTheEmptyFieldRemovesTheTokenOnlyInTheResults() {
        var s = LauncherState(visibleRows: 9)
        XCTAssertEqual(s.handle(.deleteBackwardInEmptyField), .none, "nothing to remove")
        s.enterScope(scope)
        s.enterActions(count: 2)
        XCTAssertEqual(s.handle(.deleteBackwardInEmptyField), .none, "the action list's filter is not the scope")
        XCTAssertEqual(s.scope, scope)
        s.leaveActions()
        XCTAssertEqual(s.handle(.deleteBackwardInEmptyField), .leaveScope(byBackspace: true))
        XCTAssertNil(s.scope)
    }

    func testResetLeavesTheScope() {
        var s = LauncherState(visibleRows: 9)
        s.enterScope(scope)
        s.resetAll()
        XCTAssertNil(s.scope)
    }
}

final class ItemSizeTests: XCTestCase {
    /// Rows are copied many times per keystroke: the scope additions cost one reference, not three strings.
    func testTheScopeAdditionsKeepAnItemSmall() {
        XCTAssertLessThanOrEqual(MemoryLayout<ItemIcon>.size, 17, "a tile is boxed")
        XCTAssertLessThanOrEqual(MemoryLayout<Item>.size, 136, "\(MemoryLayout<Item>.size)")
    }
}
