import XCTest
import MonocleTestSupport
@testable import MonocleCore

/// A ranker that makes one item the learned override for one text, as two picks running would.
@MainActor
private final class OverrideRanker: Ranker {
    var overrides: [String: ItemID] = [:]
    func learnedItemIDs(for query: Query) -> [ItemID] { overrides[Query.key(for: query.raw)].map { [$0] } ?? [] }
    func rerank(query: Query, candidates: inout [Candidate]) {
        guard let id = overrides[Query.key(for: query.raw)] else { return }
        for i in candidates.indices where candidates[i].item.id == id { candidates[i].pin = PinLevel.learned }
    }
    func recordPick(_ event: PickEvent) {}
    func forget(itemID: ItemID, query: String?) {}
    func hasMemory(of itemID: ItemID, query: String) -> Bool { false }
}

/// Hand-assigned abbreviations (SPEC 24): the store, the clash check both ways, and the pin.
@MainActor
final class AbbreviationTests: XCTestCase {
    private var storage: StorageRoot!
    override func setUp() async throws { storage = TemporaryStorage.make("monocle-abbreviations") }
    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    private let folders = FixtureProvider(id: "files", kind: .folder, names: ["Downloads", "Fjord Files", "Offers"])
    private func item(_ name: String) -> Item { folders.makeItem(name) }

    func testFoldedLookupPersistenceAndRemoval() {
        let file = AbbreviationStore.file(in: storage)
        let store = AbbreviationStore(file: file)
        XCTAssertNil(store.itemID(forQuery: "ff"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "nothing written while there is nothing")
        store.set("FF", for: item("Downloads"))
        for typed in ["ff", "FF", "fF", " ff "] { XCTAssertEqual(store.itemID(forQuery: typed), item("Downloads").id, typed) }
        XCTAssertNil(store.itemID(forQuery: "f"), "not a prefix")
        XCTAssertNil(store.itemID(forQuery: "fff"))
        store.set("été", for: item("Offers"))
        XCTAssertEqual(store.itemID(forQuery: "ete"), item("Offers").id, "folded as the matcher folds")
        XCTAssertEqual(store.itemID(forQuery: "E\u{0301}te\u{0301}"), item("Offers").id)

        // One per item: a new one replaces the old.
        store.set("dl", for: item("Downloads"))
        XCTAssertNil(store.itemID(forQuery: "ff"))
        XCTAssertEqual(store.abbreviation(for: item("Downloads").id)?.text, "dl")

        let reloaded = AbbreviationStore(file: file)
        XCTAssertEqual(reloaded.entries.map(\.text), ["dl", "été"], "kept on disk, local only")
        XCTAssertEqual(reloaded.abbreviation(for: item("Downloads").id)?.title, "Downloads", "with the title as it was")
        reloaded.remove(item("Downloads").id)
        XCTAssertNil(AbbreviationStore(file: file).itemID(forQuery: "dl"))
    }

    func testTheItemComesFirstAboveALearnedPickWhetherOrNotItsNameMatches() throws {
        let ranker = OverrideRanker()
        let pipeline = QueryPipeline(providers: [folders], ranker: ranker)
        let store = AbbreviationStore(file: nil)
        pipeline.abbreviations = store
        ranker.overrides["ff"] = item("Fjord Files").id     // learned for exactly "ff"
        XCTAssertEqual(pipeline.setQuery("ff").first?.item.title, "Fjord Files")

        store.set("ff", for: item("Downloads"))
        let rows = pipeline.setQuery("ff")
        XCTAssertEqual(rows.first?.item.title, "Downloads", "the abbreviation wins over the learned pick")
        XCTAssertEqual(rows.first?.pin, PinLevel.abbreviation)
        XCTAssertEqual(rows.dropFirst().first?.item.title, "Fjord Files")
        XCTAssertEqual(pipeline.setQuery("FF").first?.item.title, "Downloads", "case-insensitive")
        XCTAssertNotEqual(pipeline.setQuery("f").first?.item.title, "Downloads", "\"f\" is not \"ff\"")

        // An index change keeps it where it is, though "ff" does not match its name.
        _ = pipeline.setQuery("ff")
        XCTAssertEqual(pipeline.refresh(changed: "files").first?.item.title, "Downloads")
        // Not inside a scope.
        XCTAssertNil(pipeline.setQuery("ff", scope: SearchScope(provider: "files", keyword: ProviderKeyword(prefix: "x", requiresSpace: true),
                                                                 token: ScopeToken(title: "X", tile: MonogramTile(colorHex: "#000000", monogram: "X"))))
            .first { $0.pin == PinLevel.abbreviation })
    }

    private func catalog(_ store: AbbreviationStore) -> KeywordCatalog {
        let engines = EngineFixture()
        let calc = FixtureProvider(id: "calc", kind: .calculation, names: [])
        calc.keywords = [ProviderKeyword(prefix: "=", requiresSpace: false, exclusive: true, title: "Calculate")]
        return KeywordCatalog(providers: { [engines, calc] }, settings: SettingsStore(storage: storage), abbreviations: store)
    }

    func testAKeywordsWordIsRefusedNamingItsOwnerAndNothingIsStored() {
        let store = AbbreviationStore(file: nil)
        let catalog = catalog(store)
        XCTAssertEqual(catalog.assignAbbreviation("w", to: item("Downloads")), .keyword(prefix: "w", owner: "Wikipedia"))
        XCTAssertEqual(AbbreviationProblem.keyword(prefix: "w", owner: "Wikipedia").message, "\u{201C}w\u{201D} is Wikipedia\u{2019}s keyword")
        XCTAssertTrue(store.entries.isEmpty, "nothing stored")
        XCTAssertEqual(catalog.validateAbbreviation("W", for: item("Downloads").id), .keyword(prefix: "w", owner: "Wikipedia"))
        XCTAssertEqual(catalog.validateAbbreviation("=x", for: item("Downloads").id),
                       .startsWithKeyword(text: "=x", prefix: "=", owner: "Calculate"))
        XCTAssertEqual(catalog.validateAbbreviation("~/d", for: item("Downloads").id), .reserved(prefix: "~/", use: "browsing folders"))
        XCTAssertEqual(catalog.validateAbbreviation("", for: item("Downloads").id), .empty)
        XCTAssertEqual(catalog.validateAbbreviation("f f", for: item("Downloads").id), .containsWhitespace)
        XCTAssertEqual(catalog.validateAbbreviation("abcdefghijklm", for: item("Downloads").id), .tooLong(limit: 12))
        XCTAssertNil(catalog.validateAbbreviation("abcdefghijkl", for: item("Downloads").id), "twelve is fine")
        XCTAssertNil(catalog.validateAbbreviation("wi", for: item("Downloads").id), "a keyword that needs a space does not start it")
    }

    func testAnotherItemsAbbreviationIsRefusedAndAKeywordCannotTakeOne() throws {
        let store = AbbreviationStore(file: nil)
        let catalog = catalog(store)
        XCTAssertNil(catalog.assignAbbreviation("ff", to: item("Downloads")))
        XCTAssertEqual(catalog.assignAbbreviation("FF", to: item("Offers")), .taken(text: "ff", title: "Downloads"))
        XCTAssertEqual(AbbreviationProblem.taken(text: "ff", title: "Downloads").message, "\u{201C}ff\u{201D} already opens Downloads")
        XCTAssertNil(catalog.validateAbbreviation("ff", for: item("Downloads").id), "its own is not a clash")
        XCTAssertNil(catalog.renameAbbreviation(of: item("Downloads").id, to: "dl"))
        XCTAssertEqual(store.itemID(forQuery: "dl"), item("Downloads").id)

        // The other way: renaming a keyword to an abbreviation is refused.
        let ebay = try XCTUnwrap(catalog.entries.first { $0.defaultPrefix == "ebay" })
        XCTAssertEqual(catalog.validate("dl", for: ebay), .clash(prefix: "dl", other: "dl", title: "Downloads", relation: .same))
        let calc = try XCTUnwrap(catalog.entries.first { $0.defaultPrefix == "=" })
        XCTAssertEqual(catalog.validate("d", for: calc), .clash(prefix: "d", other: "dl", title: "Downloads", relation: .hides),
                       "a keyword without a space would take the abbreviation's text")
    }

    /// The keystroke's share: one lookup, with 200 abbreviations in the store.
    func testTheLookupCostsUnderAMicrosecondWithTwoHundredAbbreviations() {
        let store = AbbreviationStore(file: nil)
        let many = FixtureProvider(id: "files", kind: .file, names: (0..<200).map { "Item \($0)" })
        for i in 0..<200 { store.set("a\(i)", for: many.makeItem("Item \(i)")) }
        let typed = ["s", "sa", "saf", "safa", "safar", "safari", "a12", "A12", "w cats"]
        var hits = 0
        let rounds = 20_000
        let t0 = CACurrentMediaTime()
        for r in 0..<rounds { if store.itemID(forQuery: typed[r % typed.count]) != nil { hits += 1 } }
        let perLookup = (CACurrentMediaTime() - t0) / Double(rounds) * 1e6
        print("abbreviation lookup: \(perLookup) µs")
        XCTAssertGreaterThan(hits, 0)
        #if DEBUG
        XCTAssertLessThan(perLookup, 5, "a debug build; the release build is held to 1 µs")
        #else
        XCTAssertLessThan(perLookup, 1)
        #endif
    }
}
