import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleWebSearch

@MainActor
final class WebSearchProviderTests: XCTestCase {
    private var f: WebSearchFixture!

    override func setUp() async throws { f = WebSearchFixture() }
    override func tearDown() async throws { f.remove() }

    // MARK: Keyword rows

    func testAKeywordAndTextSearchesThatEngine() throws {
        let rows = f.own("w cats")
        // The search asked for, and no fallback search for the keyword and the text together.
        XCTAssertEqual(rows.map(\.item.title), ["Search Wikipedia for “cats”"])
        let wiki = rows[0]
        XCTAssertEqual(wiki.item.id, ItemID(provider: "websearch", key: "keyword:wikipedia"))
        XCTAssertEqual(wiki.item.kind, .webSearch)
        XCTAssertEqual(wiki.item.subtitle, "en.wikipedia.org")
        XCTAssertEqual(wiki.item.icon, .tile(MonogramTile(colorHex: "#3A3A3C", monogram: "W")))
        XCTAssertEqual(wiki.item.scopeEntry, ScopeEntry(provider: "websearch", keyword: "w", text: "cats"),
                       "Tab takes the text into the scope when typing did not")
        XCTAssertEqual(url(wiki), "https://en.wikipedia.org/w/index.php?search=cats")
        XCTAssertEqual(wiki.pin, PinLevel.none)
        // A one-letter keyword: a little under a prefix match of the whole text, so the
        // application that matches "w" and "cats" at its word starts is above the search.
        XCTAssertEqual(wiki.score, ScoreScale.prefixMatch(queryLength: 6) - WebSearchProvider.oneLetterKeywordDeficit)
        XCTAssertEqual(f.titles("w cats").prefix(2), ["Web Cats", "Search Wikipedia for “cats”"])
        XCTAssertEqual(f.titles("g chrome").prefix(2), ["Google Chrome", "Search Google for “chrome”"])
        // A longer keyword scores as a prefix of the whole text.
        XCTAssertEqual(f.own("yt cats").first?.score, ScoreScale.prefixMatch(queryLength: 7))
    }

    func testEveryShippedKeywordBuildsItsExactURL() {
        let expected: [(String, String)] = [
            ("g swift lang", "https://www.google.com/search?q=swift+lang"),
            ("w cats", "https://en.wikipedia.org/w/index.php?search=cats"),
            ("yt lo-fi", "https://www.youtube.com/results?search_query=lo-fi"),
            ("maps coffee near me", "https://www.google.com/maps/search/?api=1&query=coffee+near+me"),
            ("img red panda", "https://www.google.com/search?tbm=isch&q=red+panda"),
            ("a usb-c cable", "https://www.amazon.com/s?k=usb-c+cable"),
            ("ebay lens", "https://www.ebay.com/sch/i.html?_nkw=lens"),
            ("ali case", "https://www.aliexpress.com/wholesale?SearchText=case"),
            ("gh monocle", "https://github.com/search?q=monocle"),
            ("so optional chaining", "https://stackoverflow.com/search?q=optional+chaining"),
            ("ddg privacy", "https://duckduckgo.com/?q=privacy"),
            ("wa integrate x^2", "https://www.wolframalpha.com/input?i=integrate+x%5E2"),
            ("tr bonjour", "https://translate.google.com/?sl=auto&tl=en&op=translate&text=bonjour"),
            ("imdb heat", "https://www.imdb.com/find/?q=heat"),
            ("r mechanical keyboards", "https://www.reddit.com/search/?q=mechanical+keyboards"),
            ("hn rust async", "https://hn.algolia.com/?query=rust+async"),
            ("mdn flexbox gap", "https://developer.mozilla.org/en-US/search?q=flexbox+gap"),
            ("etsy linen apron", "https://www.etsy.com/search?q=linen+apron"),
            ("bing c#", "https://www.bing.com/search?q=c%23"),
        ]
        XCTAssertEqual(expected.count, DefaultEngines.all.count)
        for (typed, address) in expected {
            XCTAssertEqual(url(f.own(typed).first), address, typed)
        }
    }

    func testSearchTermsAreEncodedOnce() {
        XCTAssertEqual(url(f.own("g c++ & more #1").first), "https://www.google.com/search?q=c%2B%2B+%26+more+%231")
        XCTAssertEqual(url(f.own("w São Paulo").first), "https://en.wikipedia.org/w/index.php?search=S%C3%A3o+Paulo")
        XCTAssertEqual(url(f.own("W  Cats ").first), "https://en.wikipedia.org/w/index.php?search=Cats", "keyword in capitals, extra spaces")
    }

    /// A one-letter keyword alone is ordinary text: the engine whose name starts with the letter
    /// is offered once, in the fallback tier, above the fallback search.
    func testAKeywordAloneOffersTheEngine() throws {
        for typed in ["w", "W"] {
            let rows = f.own(typed)
            XCTAssertEqual(rows.map(\.item.title), ["Wikipedia", "Search Google for “\(typed)”"], typed)
            let engine = rows[0]
            XCTAssertEqual(engine.item.id.key, "engine:wikipedia")
            XCTAssertEqual(engine.item.subtitle, "Search Wikipedia")
            XCTAssertEqual(engine.item.payload, .none, "nothing to open yet")
            XCTAssertEqual(engine.item.scopeEntry, ScopeEntry(provider: "websearch", keyword: "w"))
            XCTAssertEqual(engine.pin, PinLevel.fallback, "a letter alone triggers nothing")
            XCTAssertGreaterThan(engine.score, rows[1].score)
        }
        // The keyword and its space, before a character makes it a search: nothing to offer yet
        // (no recent searches have been made).
        XCTAssertEqual(f.own("w "), [])
    }

    func testAnUnknownKeywordGivesOnlyTheFallback() {
        XCTAssertEqual(f.own("zz cats").map(\.item.title), ["Search Google for “zz cats”"])
        XCTAssertEqual(f.own("wcats").map(\.item.title), ["Search Google for “wcats”"], "the keyword is a whole word")
    }

    // MARK: Fallback

    func testTheFallbackSitsUnderRealResults() {
        let rows = f.rows("reed")
        XCTAssertEqual(rows.map(\.item.title), ["Reeder", "Search Google for “reed”"])
        XCTAssertEqual(rows[1].pin, PinLevel.fallback)
        XCTAssertEqual(url(rows[1]), "https://www.google.com/search?q=reed")
        XCTAssertEqual(rows[1].item.id.key, "fallback:google")
        // Below a row asked for by keyword in the same tier ("ask …" scores a three-letter prefix), above a plain one.
        XCTAssertLessThan(rows[1].score, ScoreScale.prefixMatch(queryLength: 3))
        XCTAssertGreaterThan(rows[1].score, 0)
    }

    func testNothingForAnEmptyField() {
        XCTAssertEqual(f.rows(""), [])
        XCTAssertEqual(f.rows("   "), [])
    }

    func testNoFallbackForTextTheCalculatorAnswers() {
        f.remove()
        // A stand-in for the calculator: it answers "2+2" and nothing else.
        let calculator = FixtureProvider(id: "calc", kind: .calculation, names: ["2+2"])
        f = WebSearchFixture(neighbours: [calculator])
        XCTAssertEqual(f.titles("2+2"), ["2+2"], "the answer and nothing else")
        XCTAssertEqual(f.own("cats").map(\.item.title), ["Search Google for “cats”"])
        // The calculator was asked the text as typed, without a keyword.
        XCTAssertEqual(calculator.queries.last, Query(raw: "cats", text: "cats"))
        // Asked for by keyword, a sum is searched like any text.
        XCTAssertEqual(f.own("g 2+2").map(\.item.title), ["Search Google for “2+2”"])
    }

    /// Numbers and signs alone never get a search row, whole or half typed, calculator or not:
    /// typing "42*2" does not flash a web search at "4", "42" and "42*".
    func testNumbersAndSumsHaveNoFallback() {
        for text in ["4", "42", "42*", "42*2", "2+2", "(3+", "1,234.5", "-7", "50%", " 12 "] {
            XCTAssertEqual(f.own(text), [], text)
            XCTAssertTrue(WebSearchProvider.isOnlyNumbers(text), text)
        }
        for text in ["3d printer", "iphone 16", "1e-", "5 km", "cats", "c++", "?", "what is 2+2"] {
            XCTAssertEqual(f.own(text).map(\.item.title), ["Search Google for “\(text)”"], text)
        }
        XCTAssertEqual(url(f.own("192.168.1.1").first), "http://192.168.1.1", "an address made of numbers is still offered")
        XCTAssertEqual(f.own("192.168.1.1").count, 1)
        // A number long enough to be looked up (a ZIP code, a year, an order number) is searched.
        for text in ["90210", "2026", "#10442", "555 0123"] {
            XCTAssertFalse(WebSearchProvider.isNumberToLookUp(text) == false, text)
            XCTAssertEqual(f.own(text).map(\.item.title), ["Search Google for “\(text)”"], text)
        }
    }

    // MARK: Web addresses

    func testATypedAddressIsOfferedAboveTheFallback() {
        let rows = f.own("example.com")
        XCTAssertEqual(rows.map(\.item.title), ["Open example.com", "Search Google for “example.com”"])
        XCTAssertEqual(url(rows[0]), "https://example.com")
        XCTAssertEqual(rows[0].item.subtitle, "https://example.com")
        XCTAssertEqual(rows[0].item.id.key, "url")
        XCTAssertEqual(rows[0].item.icon, .symbol("globe"))
        XCTAssertEqual(rows[0].pin, PinLevel.none)
        XCTAssertEqual(f.rows("example.com").first?.item.title, "Open example.com")

        XCTAssertEqual(url(f.own("localhost:3000").first), "http://localhost:3000")
        XCTAssertEqual(f.own("localhost:3000").first?.item.title, "Open localhost")
        XCTAssertEqual(url(f.own("https://example.com/a?b=c#d").first), "https://example.com/a?b=c#d")
        XCTAssertEqual(url(f.own("192.168.1.1").first), "http://192.168.1.1")
        // Not addresses.
        for text in ["readme.md", "hello world", "3.14", "example"] {
            XCTAssertFalse(f.own(text).contains { $0.item.id.key == "url" }, text)
        }
    }

    // MARK: Next to applications

    func testAOneLetterKeywordDoesNotSwallowAnApplicationQuery() {
        // One letter: applications whose name starts with it, then the hint and the fallback.
        for letter in ["a", "g", "w", "r"] {
            let rows = f.rows(letter)
            XCTAssertEqual(rows.first?.item.kind, .app, "\"\(letter)\": \(rows.map(\.item.title))")
            let firstOwn = rows.firstIndex { $0.item.id.provider == "websearch" }!
            XCTAssertTrue(rows[firstOwn...].allSatisfy { $0.item.id.provider == "websearch" }, "every application before the first search row")
        }
        XCTAssertEqual(f.titles("a").suffix(2), ["Amazon", "Search Google for “a”"])
        // The keyword and a space: still not a search.
        XCTAssertEqual(f.rows("a ").first?.item.kind, .app)
        XCTAssertEqual(f.own("a "), [])
    }

    func testAnApplicationWhoseNameStartsWithTheTypedTextStaysFirst() {
        XCTAssertEqual(f.titles("a b").prefix(2), ["A Better Finder", "Search Amazon for “b”"])
        XCTAssertEqual(f.titles("a better f").prefix(2), ["A Better Finder", "Search Amazon for “better f”"])
        XCTAssertEqual(f.titles("maps").first, "Maps", "a keyword that is also an application's name")
    }

    /// Round 3: a one-letter keyword is also how names start. An application that matches the
    /// letter at its name start and the rest at a later word ("g chrome", "a m") is what the text
    /// spells, so it is above the search (it used to be the other way round); the search is next.
    func testAnApplicationMatchingAtItsWordStartsIsAboveAOneLetterKeywordSearch() {
        XCTAssertEqual(f.titles("g chrome").prefix(2), ["Google Chrome", "Search Google for “chrome”"])
        XCTAssertEqual(f.titles("g ch").prefix(2), ["Google Chrome", "Search Google for “ch”"])
        XCTAssertEqual(f.titles("w cats").prefix(2), ["Web Cats", "Search Wikipedia for “cats”"])
        XCTAssertEqual(f.titles("w r").prefix(2), ["Wikipedia Reader", "Search Wikipedia for “r”"])
        XCTAssertEqual(f.titles("a m").prefix(2), ["Amazon Music", "Search Amazon for “m”"])
        // Names that only contain the letters stay under the search.
        XCTAssertEqual(f.titles("g it").first, "Search Google for “it”")
        // A longer keyword still scores as a prefix of the whole text.
        XCTAssertEqual(f.titles("yt cats").first, "Search YouTube for “cats”")
    }

    // MARK: Lookup

    func testRowsAreFoundAgainByID() throws {
        let rows = f.own("w cats")
        // As the router hands it over: the keyword set, the text after it.
        let routed = Query(raw: "w cats", text: "cats", keyword: f.provider.keywords.first { $0.prefix == "w" })
        for row in rows {
            XCTAssertEqual(f.provider.item(for: row.item.id), row.item)
            XCTAssertEqual(f.provider.candidate(for: row.item.id, query: routed), row)
        }
        XCTAssertNil(f.provider.candidate(for: rows[0].item.id, query: Query(raw: "w cats")),
                     "without the keyword (switched off) the text is not a Wikipedia search")
        XCTAssertNil(f.provider.item(for: ItemID(provider: "apps", key: "keyword:wikipedia")))
        // The row for the text typed last.
        _ = f.own("w dogs")
        XCTAssertEqual(f.provider.item(for: rows[0].item.id)?.payload.url?.absoluteString,
                       "https://en.wikipedia.org/w/index.php?search=dogs")
        XCTAssertNil(f.provider.candidate(for: rows[0].item.id, query: Query(raw: "zz")), "no keyword row for that text")
        XCTAssertEqual(f.provider.status.itemCount, 19)
    }

    func testAHugePasteGivesNoRows() {
        XCTAssertEqual(f.own(String(repeating: "x", count: SearchTable.maxInputBytes + 1)), [])
    }

    func testAnswersFromTheShippedTableBeforeItIsStarted() {
        f.remove()
        f = WebSearchFixture(start: false)
        XCTAssertNil(f.provider.model.store, "nothing is read at registration")
        XCTAssertEqual(url(f.own("w cats").first), "https://en.wikipedia.org/w/index.php?search=cats")
        XCTAssertEqual(f.provider.keywords.count, 19)
    }
}
