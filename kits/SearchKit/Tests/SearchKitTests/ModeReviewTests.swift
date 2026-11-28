import Foundation
import Testing
import SearchKit

// Adversarial review of the search-engine mode additions (SPEC §16).
// Each test in `ModeReviewDefects` describes a defect and FAILS until it is
// fixed. `ModeReviewProbes` pins behaviour the review checked and found
// correct (URL templates are pinned only to themselves: unverifiable offline). Public API only; fixtures and in-memory storage; no network.

@Suite struct ModeReviewDefects {

    // 1. Keyword validation helper disagrees with the store.
    //
    // `keywordClashes(for:...)` says "empty means it can be used", but it
    // runs the rule checks with `reserved: []`, so the kit's own reserved
    // keywords (`SearchValidation.defaultReservedKeywords`: = / ~ > ?) are
    // never reported. The Keywords table would show no clash for "/" or
    // "?x", then `SearchEngineStore.update` refuses it with `.reserved`.
    @Test func keywordClashesReportsTheStoresReservedKeywords() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        for keyword in ["/", "?x", "~home", ">"] {
            let clashes = SearchValidation.keywordClashes(
                for: keyword, engineID: "google", engines: store.table.engines, reserved: [])
            var google = try #require(store.table.engine(id: "google"))
            google.keyword = keyword
            let refused = (try? store.update(google)) == nil
            #expect(refused, "store accepts \(keyword)?")
            #expect(!clashes.isEmpty, "keywordClashes reports nothing for \(keyword), but the store refuses it")
        }
    }

    // 2. History off is enforced only by the `SearchEngine` value the caller
    // passes in. A stale copy (here the shipped default, as the app would
    // hold before a table change) records a query for an engine the user
    // switched history off for.
    @Test func historyOffCannotBeBypassedByAStaleEngineValue() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        let history = SearchHistoryStore(storage: InMemorySearchStorage())
        try store.setHistoryEnabled(false, engineID: "google", history: history)
        let stale = try #require(DefaultEngines.all.first { $0.id == "google" })
        _ = try history.record(query: "secret", engine: stale)
        #expect(history.entries.isEmpty, "stored a search for an engine whose history is off")
    }

}

@Suite struct ModeReviewProbes {

    @Test func suggestionsAreOffForEveryShippedEngine() throws {
        let table = SearchEngineStore(storage: InMemorySearchStorage()).table
        for e in table.engines {
            #expect(table.settings(for: e.id)?.suggestionsEnabled == false)
            #expect(table.suggestionsURLIfEnabled(engineID: e.id, query: "x") == nil)
            #expect(table.settings(for: e.id)?.historyEnabled == true)
            #expect(table.settings(for: e.id)?.includedInFallbacks == (e.id == "google"))
        }
    }

    @Test func singleLettersNeverMatchSingleLetterKeywordsAlone() {
        let table = SearchTable(engines: DefaultEngines.all + [
            SearchEngine(id: "tw", keyword: "x", name: "Twitter", urlTemplate: "https://x.com/search?q={searchTerms}"),
        ])
        #expect(table.engines(matching: "x").isEmpty)
        #expect(table.engines(matching: "X ").isEmpty)
        #expect(table.engines(matching: "a").map(\.engine.id) == ["amazon", "aliexpress", "wolframalpha"])
        #expect(table.engines(matching: "a").allSatisfy { $0.field == .name })
        #expect(table.engines(matching: "ÉBA").first?.engine.id == "ebay")
        #expect(table.engines(matching: "eb").first?.title == "eBay")
        #expect(table.engines(matching: "ebay lego").isEmpty)
    }

    @Test func shippedTilesMeetAA() {
        for e in DefaultEngines.all {
            let p = e.presentation
            #expect(!p.isColorDerived && !p.isMonogramDerived)
            #expect(p.contrastRatio >= 4.5, "\(e.id) \(p.color) \(p.contrastRatio)")
            let other: EngineTileColor = p.textStyle == .white ? .darkText : .white
            #expect(p.contrastRatio >= p.color.contrastRatio(with: other))
        }
        for c in EnginePresentation.derivedPalette {
            #expect(c.contrastRatio(with: EnginePresentation.textStyle(on: c) == .white ? .white : .darkText) >= 4.5)
        }
    }

    @Test func newDefaultsAndKeywords() throws {
        let t = SearchTable(engines: DefaultEngines.all)
        #expect(t.engine(forKeyword: "ebay")?.id == "ebay")
        #expect(t.searchURL(engineID: "hackernews", query: "rust")?.absoluteString == "https://hn.algolia.com/?query=rust")
        #expect(t.searchURL(engineID: "mdn", query: "fetch")?.absoluteString == "https://developer.mozilla.org/en-US/search?q=fetch")
        #expect(t.searchURL(engineID: "etsy", query: "mug")?.absoluteString == "https://www.etsy.com/search?q=mug")
        #expect(t.searchURL(engineID: "bing", query: "x")?.absoluteString == "https://www.bing.com/search?q=x")
    }

    @Test func historyFileSurvivesAndDeduplicates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let table = SearchTable(engines: DefaultEngines.all)
        let h = SearchHistoryStore(storage: FileSearchStorage.history(directory: dir), maxEntriesPerEngine: 3)
        for q in ["a1", "a2", "A1", "a3", "a4"] { try h.record(query: q, engineID: "ebay", in: table) }
        #expect(h.recent(engineID: "ebay").map(\.query) == ["a4", "a3", "A1"])
        let reopened = SearchHistoryStore(storage: FileSearchStorage.history(directory: dir))
        #expect(reopened.recent(engineID: "ebay", prefix: "a").map(\.query) == ["a4", "a3", "A1"])
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("search-engines.json").path) == false)
    }

    @Test func aV1UserEngineKeepsAKeywordANewDefaultNowShips() throws {
        let json = """
        {"version":1,"custom":[
          {"id":"u1","keyword":"mdn","name":"My MDN","urlTemplate":"https://developer.mozilla.org/search?q={searchTerms}"},
          {"id":"u2","keyword":"hn","name":"HN","urlTemplate":"https://hn.example/?q={searchTerms}"},
          {"id":"u3","keyword":"bing","name":"Bing UK","urlTemplate":"https://www.bing.co.uk/search?q={searchTerms}"}]}
        """
        let store = SearchEngineStore(storage: InMemorySearchStorage(Data(json.utf8)))
        #expect(store.loadIssue == nil)
        for (kw, id, shipped) in [("mdn", "u1", "mdn"), ("hn", "u2", "hackernews"), ("bing", "u3", "bing")] {
            #expect(store.table.engine(forKeyword: kw)?.id == id)
            #expect(store.table.results(for: "\(kw) fetch").first?.engineID == id)
            #expect(store.table.inactiveEngineIDs.contains(shipped))
            var e = try #require(store.table.engine(id: id))
            #expect(store.validate(e).isEmpty)
            e.name += "!"
            try store.update(e)
            #expect(store.table.engine(forKeyword: kw)?.id == id)
        }
    }

    @Test func corruptHistoryIsKeptAsideAndLeavesTheEngineFileAlone() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let engines = SearchEngineStore(storage: FileSearchStorage(directory: dir))
        try engines.setSuggestionsEnabled(true, engineID: "wikipedia")
        let engineBytes = try Data(contentsOf: dir.appendingPathComponent("search-engines.json"))
        for bad in [Data("{not json".utf8), Data(#"{"version":9,"entries":[]}"#.utf8)] {
            try bad.write(to: dir.appendingPathComponent("search-history.json"))
            let h = SearchHistoryStore(storage: FileSearchStorage.history(directory: dir))
            #expect(h.loadIssue != nil)
            #expect(try Data(contentsOf: dir.appendingPathComponent("search-history.unreadable.json")) == bad)
            #expect(try h.record(query: "q", engineID: "google", in: engines.table))
            #expect(SearchHistoryStore(storage: FileSearchStorage.history(directory: dir)).entries.map(\.query) == ["q"])
        }
        #expect(try Data(contentsOf: dir.appendingPathComponent("search-engines.json")) == engineBytes)
    }
}
