import Foundation
import Testing
import SearchKit

// Fixes for the findings of the search-engine mode review (ModeReviewTests).
// Public API only; fixtures and in-memory storage; no network.

@Suite struct ModeReviewFixTests {

    // Finding 1: keywordClashes agrees with the store's reserved keywords.
    @Test func keywordClashesAndTheStoreAgreeOnReservedKeywords() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        for keyword in ["/", "?x", "~home", ">", "=", "=calc"] {
            let clashes = SearchValidation.keywordClashes(
                for: keyword, engineID: "google", engines: store.table.engines, reserved: [])
            #expect(clashes.map(\.kind) == [.invalid(.reserved)], "\(keyword)")
            #expect(clashes.first?.message == "\u{201C}\(keyword)\u{201D} is used by Monocle itself.")
            #expect(store.keywordClashes(for: keyword, engineID: "google", reserved: []) == clashes)
        }
        // Keywords both accept.
        for keyword in ["gg", "x?"] {
            #expect(store.keywordClashes(for: keyword, engineID: "google", reserved: []).isEmpty)
            var google = try #require(store.table.engine(id: "google"))
            google.keyword = keyword
            #expect((try? store.update(google)) != nil)
        }
    }

    @Test func aStoreWithItsOwnReservedSetIsHonoured() {
        let store = SearchEngineStore(storage: InMemorySearchStorage(), reservedKeywords: ["!"])
        #expect(store.keywordClashes(for: "!bang", engineID: nil, reserved: []).map(\.kind) == [.invalid(.reserved)])
        // "/" is not reserved by this store, so it is not reported against it.
        #expect(store.keywordClashes(for: "/", engineID: nil, reserved: []).isEmpty)
        // The explicit parameter works the same way.
        #expect(SearchValidation.keywordClashes(
            for: "!x", engineID: nil, engines: [], reserved: [], builtIn: ["!"]).map(\.kind) == [.invalid(.reserved)])
    }

    @Test func theTableFormReportsReservedKeywordsToo() {
        let engines = [SearchEngine(id: "u", keyword: "?q", name: "Q", urlTemplate: "https://q.example/?q={searchTerms}")]
        #expect(SearchValidation.keywordClashes(engines: engines, reserved: [])["u"]?.map(\.kind) == [.invalid(.reserved)])
    }

    // Finding 2: history off is kept by the history store itself.
    @Test func aStaleEngineValueCannotRecordOnceHistoryIsOff() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        let storage = InMemorySearchStorage()
        let history = SearchHistoryStore(storage: storage)
        let stale = try #require(store.table.engine(id: "google"))
        #expect(try history.record(query: "before", engine: stale))
        try store.setHistoryEnabled(false, engineID: "google", history: history)
        #expect(history.entries.isEmpty)
        #expect(history.isEnabled(engineID: "google") == false)
        #expect(try history.record(query: "secret", engine: stale) == false)
        #expect(try history.record(query: "secret", engineID: "google", in: SearchTable(engines: DefaultEngines.all)) == false)
        #expect(history.entries.isEmpty)
        // Persisted: a reopened store still refuses.
        let reopened = SearchHistoryStore(storage: storage)
        #expect(reopened.disabledEngineIDs == ["google"])
        #expect(try reopened.record(query: "secret", engine: stale) == false)
        #expect(reopened.entries.isEmpty)
        // Other engines are unaffected.
        #expect(try reopened.record(query: "lego", engineID: "ebay", in: store.table))
        // Turning it back on works.
        try store.setHistoryEnabled(true, engineID: "google", history: reopened)
        #expect(try reopened.record(query: "again", engine: stale))
        #expect(reopened.recent(engineID: "google").map(\.query) == ["again"])
    }

    @Test func recentListsNothingForAnEngineSwitchedOffInTheHistoryStore() throws {
        let table = SearchTable(engines: DefaultEngines.all)
        let history = SearchHistoryStore(storage: InMemorySearchStorage())
        try history.record(query: "a", engineID: "ebay", in: table)
        try history.setEnabled(false, engineID: "ebay")
        #expect(history.recent(engineID: "ebay").isEmpty)
        #expect(history.entries.isEmpty)
    }

    @Test func offWinsUntilSwitchedBackOn() throws {
        let history = SearchHistoryStore(storage: InMemorySearchStorage())
        let google = try #require(DefaultEngines.all.first { $0.id == "google" })
        try history.setEnabled(false, engineID: "google")
        #expect(try history.record(query: "x", engine: google) == false)
        try history.setEnabled(true, engineID: "google")
        #expect(try history.record(query: "x", engine: google))
    }

    @Test func pruneSetsTheListToTheTablesSwitches() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        let history = SearchHistoryStore(storage: InMemorySearchStorage())
        try history.setEnabled(false, engineID: "ebay")   // the table has eBay on
        try history.setEnabled(false, engineID: "gone")   // not in the table
        try store.setHistoryEnabled(false, engineID: "reddit")  // two-argument form: history not told
        try history.prune(keeping: store.table)
        #expect(history.disabledEngineIDs == ["reddit"])
        #expect(history.isEnabled(engineID: "ebay"))
    }

    @Test func twoArgumentOffThenPruneStopsAStaleValue() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        let history = SearchHistoryStore(storage: InMemorySearchStorage())
        let stale = try #require(store.table.engine(id: "reddit"))
        try store.setHistoryEnabled(false, engineID: "reddit")
        try history.prune(keeping: store.table)
        #expect(try history.record(query: "secret", engine: stale) == false)
        #expect(history.entries.isEmpty)
    }

    @Test func recentWithTheTableHidesSearchesAfterTheTwoArgumentSetter() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        let history = SearchHistoryStore(storage: InMemorySearchStorage())
        try history.record(query: "lego", engineID: "ebay", in: store.table)
        #expect(history.recent(engineID: "ebay", in: store.table).map(\.query) == ["lego"])
        try store.setHistoryEnabled(false, engineID: "ebay")
        #expect(history.recent(engineID: "ebay", prefix: "le", in: store.table).isEmpty)
        #expect(history.entries.count == 1, "not deleted until prune or a refused record")
        #expect(history.recent(engineID: "unknown", in: store.table).isEmpty)
    }

    @Test func aHistoryFileWithoutTheSwitchListStillLoads() throws {
        let json = #"{"version":1,"entries":[{"engineID":"ebay","query":"lego","date":0}]}"#
        let history = SearchHistoryStore(storage: InMemorySearchStorage(Data(json.utf8)))
        #expect(history.loadIssue == nil)
        #expect(history.disabledEngineIDs.isEmpty)
        #expect(history.recent(engineID: "ebay").map(\.query) == ["lego"])
    }

    @Test func entriesStoredForASwitchedOffEngineAreDroppedOnLoad() throws {
        let json = #"{"version":1,"disabledEngineIDs":["ebay"],"entries":[{"engineID":"ebay","query":"lego","date":0},{"engineID":"google","query":"x","date":0}]}"#
        let history = SearchHistoryStore(storage: InMemorySearchStorage(Data(json.utf8)))
        #expect(history.entries.map(\.engineID) == ["google"])
        #expect(history.isEnabled(engineID: "ebay") == false)
    }

    // Finding 3: a flat (no base) override keeps the shipped tile.
    @Test func aFlatOverrideKeepsTheShippedTile() throws {
        let json = """
        {"version":1,"overrides":[{"id":"ebay","keyword":"e","name":"eBay UK","urlTemplate":"https://www.ebay.co.uk/sch/i.html?_nkw={searchTerms}"}]}
        """
        let store = SearchEngineStore(storage: InMemorySearchStorage(Data(json.utf8)))
        let shipped = try #require(DefaultEngines.all.first { $0.id == "ebay" })
        let ebay = try #require(store.table.engine(id: "ebay"))
        #expect(ebay.colorHex == shipped.colorHex)
        #expect(ebay.presentation.monogram == "eB")
        #expect(ebay.name == "eBay UK")
        // A tile the user did set in that shape is kept.
        let own = """
        {"version":1,"overrides":[{"id":"ebay","keyword":"e","name":"eBay","urlTemplate":"https://www.ebay.com/sch/i.html?_nkw={searchTerms}","colorHex":"#112233"}]}
        """
        let store2 = SearchEngineStore(storage: InMemorySearchStorage(Data(own.utf8)))
        #expect(store2.table.engine(id: "ebay")?.colorHex == "#112233")
        #expect(store2.table.engine(id: "ebay")?.monogram == shipped.monogram)
    }

    // Finding 4: per-part setters and a reset keep the shipped parts.
    @Test func changingOnePartKeepsTheOthers() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        let shipped = try #require(store.defaults.first { $0.id == "ebay" })
        try store.setColor("#112233", engineID: "ebay")
        var ebay = try #require(store.table.engine(id: "ebay"))
        #expect(ebay.colorHex == "#112233")
        #expect(ebay.monogram == shipped.monogram)
        #expect(ebay.symbolName == shipped.symbolName)
        try store.setMonogram("Eb", engineID: "ebay")
        try store.setColor(nil, engineID: "ebay")
        ebay = try #require(store.table.engine(id: "ebay"))
        #expect(ebay.colorHex == shipped.colorHex)
        #expect(ebay.monogram == "Eb")
        try store.setSymbolName("cart", engineID: "ebay")
        #expect(store.table.engine(id: "ebay")?.symbolName == "cart")
        try store.resetPresentation(engineID: "ebay")
        #expect(store.table.engine(id: "ebay") == shipped)
    }

    @Test func resetOnAUserEngineMeansDerived() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        let added = try store.add(SearchEngine(id: "u", keyword: "uu", name: "Union", urlTemplate: "https://u.example/?q={searchTerms}"))
        try store.setPresentation(colorHex: "#112233", monogram: "Un", symbolName: "star", engineID: added.id)
        try store.setMonogram(nil, engineID: added.id)
        #expect(store.table.engine(id: added.id)?.monogram == nil)
        #expect(store.table.engine(id: added.id)?.colorHex == "#112233")
        try store.resetPresentation(engineID: added.id)
        let e = try #require(store.table.engine(id: added.id))
        #expect(e.colorHex == nil && e.monogram == nil && e.symbolName == nil)
        #expect(e.presentation.isColorDerived && e.presentation.isMonogramDerived)
    }
}
