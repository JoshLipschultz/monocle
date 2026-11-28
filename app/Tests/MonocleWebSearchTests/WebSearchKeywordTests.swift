import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleWebSearch

/// The engine keywords next to the keywords the other modules already own.
@MainActor
final class WebSearchKeywordTests: XCTestCase {
    /// What the other providers declare (ARCHITECTURE section 14, and `BrowseQuery.keywords` for
    /// the file index to come): prefix, needs a space, exclusive.
    static let existing: [(provider: ProviderID, keyword: ProviderKeyword)] = [
        ("runningApps", ProviderKeyword(prefix: "running", requiresSpace: true, exclusive: false)),
        ("runningApps", ProviderKeyword(prefix: "quit", requiresSpace: true, exclusive: false)),
        ("runningApps", ProviderKeyword(prefix: "switch", requiresSpace: true, exclusive: false)),
        ("files", BrowseQuery.keywords[0]),
        ("files", BrowseQuery.keywords[1]),
        ("calc", ProviderKeyword(prefix: "=", requiresSpace: false, exclusive: true)),
        ("emoji", ProviderKeyword(prefix: ":", requiresSpace: false, exclusive: true)),
        ("emoji", ProviderKeyword(prefix: "emoji", requiresSpace: true, exclusive: false)),
        ("ai", ProviderKeyword(prefix: "ask", requiresSpace: true, exclusive: false)),
        ("ai", ProviderKeyword(prefix: "claude", requiresSpace: true, exclusive: false)),
        ("ai", ProviderKeyword(prefix: "gemini", requiresSpace: true, exclusive: false)),
    ]

    private func neighbours() -> [FixtureProvider] {
        var byID: [ProviderID: FixtureProvider] = [:]
        var order: [FixtureProvider] = []
        for (id, keyword) in WebSearchKeywordTests.existing {
            let p = byID[id] ?? {
                let p = FixtureProvider(id: id, kind: ItemKind(id.rawValue), names: ["Smile \(id.rawValue)", "W Cats \(id.rawValue)"])
                byID[id] = p
                order.append(p)
                return p
            }()
            p.keywords.append(keyword)
        }
        return order
    }

    func testOneNonExclusiveKeywordPerEngine() {
        let f = WebSearchFixture()
        defer { f.remove() }
        XCTAssertEqual(f.provider.keywords.map(\.prefix), ["g", "w", "yt", "maps", "img", "a", "ebay", "ali", "gh", "so", "ddg", "wa", "tr", "imdb", "r",
                                                      "hn", "mdn", "etsy", "bing"])
        XCTAssertTrue(f.provider.keywords.allSatisfy { $0.requiresSpace }, "“wcats” is not a search")
        XCTAssertTrue(f.provider.keywords.allSatisfy { !$0.exclusive }, "a keyword never silences the applications")
        XCTAssertEqual(f.provider.keywords.first?.title, "Search Google")
        // Each opens its engine's scope: the name, the tile and "Search <Name>".
        XCTAssertEqual(f.provider.keywords.map { $0.scope?.title }, DefaultEngines.all.map(\.name))
        XCTAssertTrue(f.provider.keywords.allSatisfy { $0.scope?.placeholder == "Search \($0.scope?.title ?? "")" })
        XCTAssertTrue(f.provider.keywords.allSatisfy { $0.scope?.entersWhenTyped == true })
        let ebay = try? XCTUnwrap(f.provider.keywords.first { $0.prefix == "ebay" }?.scope)
        XCTAssertEqual(ebay?.tile, MonogramTile(colorHex: "#0064D2", monogram: "eB", darkText: false))
        XCTAssertEqual(f.provider.keywords.first { $0.prefix == "imdb" }?.scope?.tile,
                       MonogramTile(colorHex: "#F5C518", monogram: "IM", darkText: true))
    }

    /// The router reports a clash only between exclusive keywords, so the check here is on the
    /// prefixes themselves: none has two owners, and none of the launcher's own is an engine's.
    func testNoKeywordIsClaimedTwice() {
        let f = WebSearchFixture(neighbours: neighbours())
        defer { f.remove() }
        var router = QueryRouter()
        var owners: [String: Set<String>] = [:]
        for p in f.registrar.providers {
            router.register(provider: p.id, keywords: p.keywords)
            for k in p.keywords { owners[k.prefix.lowercased(), default: []].insert(p.id.rawValue) }
        }
        XCTAssertEqual(router.conflicts, [])
        XCTAssertEqual(f.pipeline.keywordConflicts, [])
        XCTAssertEqual(owners.filter { $0.value.count > 1 }.keys.sorted(), [])
        XCTAssertEqual(owners.count, WebSearchKeywordTests.existing.count + DefaultEngines.all.count)
        let shipped = Set(DefaultEngines.all.map(\.keyword))
        XCTAssertEqual(shipped.intersection(WebSearchModel.launcherKeywords), [], "a shipped keyword would have to be renamed")
        for (_, keyword) in WebSearchKeywordTests.existing {
            XCTAssertTrue(f.provider.model.reserved.contains(keyword.prefix), "\(keyword.prefix) is not kept from the table")
        }
    }

    func testRoutingNextToTheOtherKeywords() {
        let f = WebSearchFixture(neighbours: neighbours())
        defer { f.remove() }
        var router = QueryRouter()
        for p in f.registrar.providers { router.register(provider: p.id, keywords: p.keywords) }

        // An engine keyword routes to everyone; this provider gets the rest of the text.
        let search = router.resolve("w cats")
        XCTAssertNil(search.exclusive)
        XCTAssertEqual(search.routes.count, f.registrar.providers.count)
        let mine = search.routes.first { $0.provider == "websearch" }?.query
        XCTAssertEqual(mine?.text, "cats")
        XCTAssertEqual(mine?.keyword?.prefix, "w")
        XCTAssertEqual(search.routes.first { $0.provider == "ai" }?.query.text, "w cats")

        // Someone else's exclusive keyword: this provider is not asked at all.
        for text in [":smile", "=2+2", "~/Documents", "/usr"] {
            XCTAssertNotNil(router.resolve(text).exclusive, text)
            XCTAssertEqual(f.own(text), [], text)
        }
        // The word keywords are not exclusive: a phrase that starts with one is searched as typed.
        XCTAssertEqual(f.own("quit smoking").map(\.item.title), ["Search Google for “quit smoking”"])
        XCTAssertEqual(f.own("running ").map(\.item.title), [])
        // A non-exclusive one: the fallback still shows under the others. After an assistant's
        // keyword it searches the question; after another word keyword, the phrase as typed; a
        // keyword alone gets none.
        XCTAssertEqual(f.own("ask why").map(\.item.title), ["Search Google for “why”"])
        XCTAssertEqual(f.own("switch s").map(\.item.title), ["Search Google for “switch s”"])
        XCTAssertEqual(f.own("switch ").map(\.item.title), [])
        XCTAssertEqual(f.own("ask ").map(\.item.title), [])
        // And a neighbour whose name starts with what was typed is above the search.
        XCTAssertTrue(f.titles("w cats").first?.hasPrefix("W Cats") == true)
    }

    /// An engine cannot be given a keyword of the launcher: refused in settings, and without
    /// effect when it is in the file anyway.
    func testAnEngineHoldingAnotherProvidersKeywordGetsNone() throws {
        let memory = InMemorySearchStorage()
        // Written by a store that knows no reserved words, as a hand edit would.
        let permissive = SearchEngineStore(storage: memory, reservedKeywords: [])
        try permissive.add(SearchEngine(id: "askjeeves", keyword: "ask", name: "Ask Jeeves", urlTemplate: "https://example.org/?q={searchTerms}"))
        try permissive.add(SearchEngine(id: "peek", keyword: "peek", name: "Peek", urlTemplate: "https://peek.example/?q={searchTerms}"))
        let other = FixtureProvider(id: "other", kind: "other", names: ["Peekaboo"])
        other.keywords = [ProviderKeyword(prefix: "peek", requiresSpace: true, exclusive: false)]
        let f = WebSearchFixture(neighbours: [other], memory: memory)
        defer { f.remove() }

        XCTAssertEqual(f.provider.model.blockedEngineIDs, ["askjeeves", "peek"], "one by the fixed list, one by the provider registered")
        XCTAssertFalse(f.provider.keywords.contains { $0.prefix == "ask" || $0.prefix == "peek" })
        XCTAssertEqual(f.provider.keywords.count, 19)
        XCTAssertEqual(f.own("ask why").map(\.item.title), ["Search Google for “why”"])
        XCTAssertEqual(f.own("peek x").map(\.item.title), ["Search Google for “peek x”"])
        XCTAssertEqual(f.own("ask").map(\.item.title), ["Search Google for “ask”"], "no hint either")
        XCTAssertEqual(f.status, "“ask” belongs to another command, so Ask Jeeves has no keyword")
        // It can still be searched by name.
        let row = try XCTUnwrap(f.own("w cats").first)
        let with = try XCTUnwrap(f.actions(for: row.item, query: "w cats").first { $0.title == "Search With…" })
        guard case .showActions(_, let list) = f.run(with, on: row.item, query: "w cats") else { return XCTFail("no list") }
        XCTAssertTrue(list.contains { $0.title == "Ask Jeeves" })
    }

    func testStartingAnnouncesKeywordsOnlyWhenTheStoredTableDiffers() throws {
        let plain = WebSearchFixture()
        defer { plain.remove() }
        XCTAssertEqual(plain.host.keywordChanges, [], "the shipped table was already declared")
        XCTAssertEqual(plain.host.indexChanges, [])

        let memory = InMemorySearchStorage()
        try SearchEngineStore(storage: memory).add(SearchEngine(keyword: "kagi", name: "Kagi", urlTemplate: "https://kagi.com/search?q={searchTerms}"))
        let edited = WebSearchFixture(memory: memory)
        defer { edited.remove() }
        XCTAssertEqual(edited.host.keywordChanges, ["websearch"])
        XCTAssertEqual(url(edited.own("kagi fetch").first), "https://kagi.com/search?q=fetch")
    }

    func testRescanReadsAHandEditedTable() throws {
        let f = WebSearchFixture()
        defer { f.remove() }
        XCTAssertEqual(f.own("kagi fetch").map(\.item.title), ["Search Google for “kagi fetch”"])
        // Another writer on the same storage, as a hand edit of the file would be.
        try SearchEngineStore(storage: f.memory).add(SearchEngine(keyword: "kagi", name: "Kagi", urlTemplate: "https://kagi.com/search?q={searchTerms}"))
        var paneChanges: [String] = []
        let token = f.registrar.observeSettingsPanes { paneChanges.append($0) }
        defer { f.registrar.removeSettingsPaneObserver(token) }
        f.registrar.reindexAll()
        XCTAssertEqual(url(f.own("kagi fetch").first), "https://kagi.com/search?q=fetch")
        XCTAssertEqual(f.host.keywordChanges, ["websearch"])
        XCTAssertEqual(f.host.indexChanges, ["websearch"])
        XCTAssertEqual(paneChanges, ["WebSearch"], "the settings page is read again")
        XCTAssertEqual(f.tableRows().last, ["kagi", "Kagi", "https://kagi.com/search?q={searchTerms}"])
        // Nothing changed: nothing announced.
        f.registrar.reindexAll()
        XCTAssertEqual(f.host.keywordChanges, ["websearch"])
    }
}
