import Foundation
import Testing
@testable import SearchKit

@Suite struct TableTests {
    let table = SearchTable(engines: DefaultEngines.all)

    @Test func defaultsAreCompleteAndValid() {
        let expected = [
            "g": "Google", "w": "Wikipedia", "yt": "YouTube", "maps": "Google Maps",
            "img": "Google Images", "a": "Amazon", "ebay": "eBay", "ali": "AliExpress",
            "gh": "GitHub", "so": "Stack Overflow", "ddg": "DuckDuckGo", "wa": "Wolfram Alpha",
            "tr": "Google Translate", "imdb": "IMDb", "r": "Reddit",
            // Table version 2 (SPEC §16).
            "hn": "Hacker News", "mdn": "MDN", "etsy": "Etsy", "bing": "Bing",
        ]
        #expect(DefaultEngines.all.count == expected.count)
        #expect(table.inactiveEngineIDs.isEmpty)
        #expect(Set(DefaultEngines.all.map(\.id)).count == expected.count)
        for (keyword, name) in expected {
            #expect(table.engine(forKeyword: keyword)?.name == name)
        }
        for engine in DefaultEngines.all {
            #expect(SearchValidation.validate(engine, others: DefaultEngines.all).isEmpty, "\(engine.id)")
            let url = table.searchURL(engineID: engine.id, query: "black cats & dogs")
            #expect(url?.scheme == "https", "\(engine.id)")
            #expect(url?.absoluteString.contains("black+cats+%26+dogs") == true, "\(engine.id)")
            if engine.suggestionsTemplate != nil {
                #expect(table.suggestionsURL(engineID: engine.id, query: "x y")?.absoluteString.contains("x+y") == true)
            } else {
                #expect(table.suggestionsURL(engineID: engine.id, query: "x") == nil)
            }
        }
        #expect(DefaultEngines.defaultFallbackIDs == ["google"])
    }

    @Test func keywordSearch() throws {
        let rows = table.results(for: "w cats")
        #expect(rows.map(\.kind) == [.keywordSearch, .fallbackSearch])
        let row = try #require(rows.first)
        #expect(row.engineID == "wikipedia")
        #expect(row.title == "Search Wikipedia for “cats”")
        #expect(row.subtitle == "en.wikipedia.org")
        #expect(row.url?.absoluteString == "https://en.wikipedia.org/w/index.php?search=cats")
        #expect(row.query == "cats")
        #expect(row.id == "keyword:wikipedia")
        // The fallback searches for the whole text, keyword included.
        #expect(rows[1].title == "Search Google for “w cats”")
        #expect(rows[1].url?.absoluteString == "https://www.google.com/search?q=w+cats")
        #expect(rows[1].id == "fallback:google")
    }

    @Test func keywordIsCaseInsensitiveAndWhitespaceTolerant() {
        for input in ["W cats", "  w   cats  ", "w\tcats", "w\u{00A0}cats", "w\ncats"] {
            let row = table.results(for: input).first
            #expect(row?.kind == .keywordSearch, "\(input.debugDescription)")
            #expect(row?.query == "cats", "\(input.debugDescription)")
        }
        #expect(table.results(for: "YT Never Gonna").first?.query == "Never Gonna")
        #expect(table.results(for: "w  big   cats").first?.query == "big   cats")
    }

    @Test func keywordAloneIsAHint() throws {
        for input in ["w", "w ", " W  "] {
            let rows = table.results(for: input)
            #expect(rows.map(\.kind) == [.keywordHint, .fallbackSearch], "\(input.debugDescription)")
            let hint = try #require(rows.first)
            #expect(hint.url == nil)
            #expect(hint.title == "Search Wikipedia")
            #expect(hint.subtitle == "Type a query to search en.wikipedia.org")
            #expect(hint.query == "")
            #expect(hint.engineID == "wikipedia")
            #expect(hint.id == "keyword:wikipedia")  // same row id as the search it becomes
            #expect(rows[1].query.lowercased() == "w")  // the fallback keeps what was typed
        }
    }

    @Test func unknownKeywordGetsOnlyFallbacks() {
        let rows = table.results(for: "zz cats")
        #expect(rows.map(\.kind) == [.fallbackSearch])
        #expect(rows[0].query == "zz cats")
        // A keyword must be a whole token.
        #expect(table.results(for: "wcats").map(\.kind) == [.fallbackSearch])
        #expect(table.results(for: "ww cats").map(\.kind) == [.fallbackSearch])
        #expect(table.results(for: "cats w").map(\.kind) == [.fallbackSearch])
    }

    @Test func emptyInput() {
        #expect(table.results(for: "").isEmpty)
        #expect(table.results(for: "   \t\n").isEmpty)
    }

    @Test func urlInput() throws {
        let rows = table.results(for: " example.com/x ")
        #expect(rows.map(\.kind) == [.openURL, .fallbackSearch])
        let row = try #require(rows.first)
        #expect(row.url?.absoluteString == "https://example.com/x")
        #expect(row.title == "Open example.com")
        #expect(row.subtitle == "https://example.com/x")
        #expect(row.engineID == nil)
        #expect(table.results(for: "localhost:3000").first?.url?.absoluteString == "http://localhost:3000")
        #expect(table.results(for: "https://a.com/?q=1 2").map(\.kind) == [.fallbackSearch])
        // A keyword followed by a URL is a search for that text, not an open.
        #expect(table.results(for: "g example.com").map(\.kind) == [.keywordSearch, .fallbackSearch])
    }

    @Test func specialCharactersEndToEnd() {
        let row = table.results(for: "g c++ & c# 100% é").first
        #expect(row?.url?.absoluteString == "https://www.google.com/search?q=c%2B%2B+%26+c%23+100%25+%C3%A9")
        let maps = table.results(for: "maps 10 Downing St, London").first
        #expect(maps?.url?.absoluteString == "https://www.google.com/maps/search/?api=1&query=10+Downing+St%2C+London")
    }

    @Test func fallbackListIsConfigurable() {
        let t = SearchTable(engines: DefaultEngines.all, fallbackIDs: ["duckduckgo", "nope", "wikipedia", "duckduckgo"])
        #expect(t.fallbackIDs == ["duckduckgo", "wikipedia"])
        let rows = t.results(for: "cats")
        #expect(rows.map(\.id) == ["fallback:duckduckgo", "fallback:wikipedia"])
        #expect(rows[0].title == "Search DuckDuckGo for “cats”")
        #expect(SearchTable(engines: DefaultEngines.all, fallbackIDs: []).results(for: "cats").isEmpty)
        #expect(SearchTable(engines: []).results(for: "w cats").isEmpty)
    }

    @Test func collisionsAndInvalidEngines() {
        let engines = [
            SearchEngine(id: "one", keyword: "x", name: "One", urlTemplate: "https://one.com/?q={searchTerms}"),
            SearchEngine(id: "two", keyword: "X", name: "Two", urlTemplate: "https://two.com/?q={searchTerms}"),
            SearchEngine(id: "bad", keyword: "b", name: "Bad", urlTemplate: "https://bad.com/"),
            SearchEngine(id: "one", keyword: "dup", name: "Dup id", urlTemplate: "https://dup.com/?q={searchTerms}"),
            SearchEngine(id: "", keyword: "e", name: "Empty id", urlTemplate: "https://e.com/?q={searchTerms}"),
            SearchEngine(id: "nokey", keyword: "", name: "No key", urlTemplate: "https://n.com/?q={searchTerms}"),
        ]
        let t = SearchTable(engines: engines, fallbackIDs: ["bad", "nokey"])
        #expect(t.engines.map(\.id) == ["one", "two", "bad", "nokey"])
        #expect(t.inactiveEngineIDs == ["two", "bad", "nokey"])
        #expect(t.engine(forKeyword: "x")?.id == "one")
        #expect(t.results(for: "b cats").map(\.kind) == [.fallbackSearch])
        #expect(t.fallbackIDs == ["nokey"])  // usable without a keyword; "bad" is not
        #expect(t.searchURL(engineID: "bad", query: "x") == nil)
        #expect(t.searchURL(engineID: "missing", query: "x") == nil)
        // Priority flips the keyword owner.
        let p = SearchTable(engines: engines, keywordPriority: ["two"])
        #expect(p.engine(forKeyword: "x")?.id == "two")
        #expect(p.inactiveEngineIDs.contains("one"))
    }

    @Test func unicodeKeyword() {
        let t = SearchTable(engines: [
            SearchEngine(id: "u", keyword: "é", name: "Accent", urlTemplate: "https://u.com/{searchTerms}")
        ], fallbackIDs: [])
        #expect(t.results(for: "É déjà vu").first?.url?.absoluteString == "https://u.com/d%C3%A9j%C3%A0%20vu")
    }

    @Test func bufferVariantClearsAndReuses() {
        var buffer: [SearchResult] = []
        table.results(for: "w cats", into: &buffer)
        #expect(buffer.count == 2)
        table.results(for: "", into: &buffer)
        #expect(buffer.isEmpty)
    }

    @Test func benchmarkKeystrokePath() {
        let inputs = ["w", "w c", "w cats", "g how to percent-encode a url in swift", "example.com",
                      "localhost:3000", "plain text with no keyword", "zz", "yt café 日本語", "x"]
        var buffer: [SearchResult] = []
        var rows = 0
        let iterations = 20_000
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for i in 0..<iterations {
                table.results(for: inputs[i % inputs.count], into: &buffer)
                rows += buffer.count
            }
        }
        let template = try! SearchTemplate("https://www.google.com/search?q={searchTerms}")
        var bytes = 0
        let expand = clock.measure {
            for i in 0..<iterations { bytes += template.expand(inputs[i % inputs.count]).utf8.count }
        }
        var hits = 0
        let detect = clock.measure {
            for i in 0..<iterations where URLDetector.detect(inputs[i % inputs.count]) != nil { hits += 1 }
        }
        func ns(_ d: Duration) -> Double {
            Double(d.components.seconds) * 1e9 / Double(iterations) + Double(d.components.attoseconds) / 1e9 / Double(iterations)
        }
        print(String(format: "BENCH results(for:) %.0f ns/call (%.1f rows/call); template.expand %.0f ns; URLDetector.detect %.0f ns  [debug or release per build config]",
                     ns(elapsed), Double(rows) / Double(iterations), ns(expand), ns(detect)))
        #expect(rows > 0 && bytes > 0 && hits > 0)
        // Deliberately loose: guards against an accidental 1000x regression only.
        #expect(ns(elapsed) < 1_000_000)
    }
}

@Suite struct ValidationTests {
    let others = DefaultEngines.all

    func engine(_ keyword: String, id: String = "new", name: String = "New",
                url: String = "https://new.example/?q={searchTerms}", suggestions: String? = nil) -> SearchEngine {
        SearchEngine(id: id, keyword: keyword, name: name, urlTemplate: url, suggestionsTemplate: suggestions)
    }

    @Test func validEngine() {
        #expect(SearchValidation.validate(engine("new"), others: others).isEmpty)
        #expect(SearchValidation.validate(engine("d!"), others: others).isEmpty)
        #expect(SearchValidation.validate(engine("字"), others: others).isEmpty)
    }

    @Test func duplicateKeyword() {
        #expect(SearchValidation.validate(engine("w"), others: others)
            == [.init(field: .keyword, reason: .duplicate(of: "wikipedia"))])
        #expect(SearchValidation.validate(engine(" W "), others: others)
            == [.init(field: .keyword, reason: .duplicate(of: "wikipedia"))])
        // Editing an engine does not clash with itself.
        var wiki = others.first { $0.id == "wikipedia" }!
        wiki.name = "Wikipedia (EN)"
        #expect(SearchValidation.validate(wiki, others: others).isEmpty)
    }

    @Test func keywordRules() {
        func reasons(_ k: String, reserved: Set<String> = SearchValidation.defaultReservedKeywords) -> [SearchValidationIssue.Reason] {
            SearchValidation.validateKeyword(k, engineID: nil, others: [], reserved: reserved)
        }
        #expect(reasons("") == [.empty])
        #expect(reasons("   ") == [.empty])
        #expect(reasons("two words") == [.containsWhitespace])
        #expect(reasons("a\u{00A0}b") == [.containsWhitespace])
        #expect(reasons("a\u{7}b") == [.containsWhitespace])
        #expect(reasons(String(repeating: "k", count: 25)) == [.tooLong])
        #expect(reasons(String(repeating: "k", count: 24)).isEmpty)
        #expect(reasons("=") == [.reserved])
        #expect(reasons("=x") == [.reserved])
        #expect(reasons("/usr") == [.reserved])
        #expect(reasons("~") == [.reserved])
        #expect(reasons("clip", reserved: ["Clip"]) == [.reserved])
        #expect(reasons("clipper", reserved: ["clip", "c"]).isEmpty)  // word keywords are exact-match only
        #expect(reasons("a.com") == [.looksLikeURL])
        #expect(reasons("localhost") == [.looksLikeURL])
        #expect(reasons("a.b").isEmpty)
    }

    @Test func otherFields() {
        let issues = SearchValidation.validate(
            engine("ok", id: "", name: "  ", url: "https://x.com/", suggestions: "ftp://x.com/{searchTerms}"),
            others: others)
        #expect(issues == [
            .init(field: .id, reason: .empty),
            .init(field: .name, reason: .empty),
            .init(field: .urlTemplate, reason: .template(.missingPlaceholder)),
            .init(field: .suggestionsTemplate, reason: .template(.unsupportedScheme("ftp"))),
        ])
    }
}
