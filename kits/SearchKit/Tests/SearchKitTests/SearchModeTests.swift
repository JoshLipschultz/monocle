import Foundation
import Synchronization
import Testing
@testable import SearchKit
#if canImport(AppKit)
import AppKit
#endif

// Tests for the search-engine mode additions (SPEC §16): new defaults, tile
// presentation, name/keyword discovery, per-engine settings, search history
// and keyword-clash helpers. Fixtures only; nothing touches the network.

private func custom(_ id: String, _ keyword: String, _ name: String,
                    _ url: String = "https://example.org/?q={searchTerms}") -> SearchEngine {
    SearchEngine(id: id, keyword: keyword, name: name, urlTemplate: url)
}

/// Storage whose saves can be made to fail, with no preserve step on demand.
private final class ScriptedStorage: SearchStorage {
    struct Boom: Error {}
    let bytes: Mutex<Data?>
    let kept = Mutex<Data?>(nil)
    let failSaves = Mutex(false)
    let failLoads: Bool
    let canPreserve: Bool
    let saves = Mutex(0)
    init(_ data: Data? = nil, failLoads: Bool = false, canPreserve: Bool = true) {
        bytes = Mutex(data); self.failLoads = failLoads; self.canPreserve = canPreserve
    }
    func load() throws -> Data? { if failLoads { throw Boom() }; return bytes.withLock { $0 } }
    func save(_ data: Data) throws {
        if failSaves.withLock({ $0 }) { throw Boom() }
        saves.withLock { $0 += 1 }
        bytes.withLock { $0 = data }
    }
    func preserveUnreadable(_ data: Data) throws {
        guard canPreserve else { throw Boom() }
        kept.withLock { $0 = data }
    }
    var text: String { bytes.withLock { $0.map { String(decoding: $0, as: UTF8.self) } ?? "" } }
}

// MARK: - 1. Default engines

@Suite struct NewDefaultEngineTests {
    let table = SearchTable(engines: DefaultEngines.all)

    @Test func theFourAddedEnginesShipAfterTheOriginalFifteen() throws {
        #expect(DefaultEngines.all.count == 19)
        #expect(DefaultEngines.version == 2)
        #expect(DefaultEngines.all.suffix(4).map(\.id) == ["hackernews", "mdn", "etsy", "bing"])
        // Existing indexes the app relies on are unchanged.
        #expect(DefaultEngines.all[0].id == "google")
        #expect(DefaultEngines.all[1].id == "wikipedia")
        #expect(table.engine(forKeyword: "ebay")?.id == "ebay")
        let expected = [
            "hn": "https://hn.algolia.com/?query=lego+bricks",
            "mdn": "https://developer.mozilla.org/en-US/search?q=lego+bricks",
            "etsy": "https://www.etsy.com/search?q=lego+bricks",
            "bing": "https://www.bing.com/search?q=lego+bricks",
        ]
        for (keyword, url) in expected {
            let row = try #require(table.results(for: "\(keyword) lego bricks").first)
            #expect(row.kind == .keywordSearch)
            #expect(row.url?.absoluteString == url, "\(keyword)")
        }
        #expect(DefaultEngines.defaultFallbackIDs == ["google"])
    }

    @Test func everyDefaultIsInItsStoredFormSoNothingIsWrittenForIt() {
        for e in DefaultEngines.all {
            #expect(SearchEngineStore.normalized(e) == e, "\(e.id)")
        }
    }

    @Test func aUserEngineWithAKeywordThatIsNowShippedKeepsIt() throws {
        // A v1 user added their own MDN; v2 ships one with the same keyword.
        let storage = InMemorySearchStorage()
        let v1 = DefaultEngines.all.filter { $0.id != "mdn" }
        let mine = custom("my-mdn", "mdn", "My MDN", "https://developer.mozilla.org/de/search?q={searchTerms}")
        try SearchEngineStore(storage: storage, defaults: v1).add(mine)
        let v2 = SearchEngineStore(storage: storage)
        #expect(v2.table.engine(forKeyword: "mdn")?.id == "my-mdn")
        #expect(v2.table.inactiveEngineIDs == ["mdn"])
        // Discovery still offers the shipped one by name, not by keyword.
        let found = v2.table.engines(matching: "mdn")
        #expect(found.map(\.engine.id) == ["my-mdn", "mdn"])
        #expect(found.map(\.field) == [.keyword, .name])
    }
}

// MARK: - 2. Presentation

@Suite struct PresentationTests {
    @Test func hexParsing() throws {
        #expect(EngineTileColor(hex: "#1a73e8")?.hex == "#1A73E8")
        #expect(EngineTileColor(hex: " 1A73E8 ")?.hex == "#1A73E8")
        #expect(EngineTileColor(hex: "#fff")?.hex == "#FFFFFF")
        #expect(EngineTileColor(hex: "000")?.hex == "#000000")
        #expect(EngineTileColor(hex: "#000001")?.hex == "#000001")
        for bad in ["", "#", "#12", "#1234", "#12345", "#1234567", "#GG0000", "red", "#12 456", "+12345", "#-12345", "0x1234"] {
            #expect(EngineTileColor(hex: bad) == nil, "\(bad)")
        }
    }

    @Test func wcagNumbers() {
        #expect(EngineTileColor.white.relativeLuminance == 1)
        #expect(EngineTileColor(hex: "#000000")!.relativeLuminance == 0)
        #expect(abs(EngineTileColor.white.contrastRatio(with: EngineTileColor(hex: "#000")!) - 21) < 1e-9)
        #expect(EngineTileColor.white.contrastRatio(with: .white) == 1)
        // Mid-grey #777777 against white is the textbook 4.48:1.
        #expect(abs(EngineTileColor(hex: "#777777")!.contrastRatio(with: .white) - 4.48) < 0.01)
        #expect(EnginePresentation.textStyle(on: EngineTileColor(hex: "#FF9900")!) == .dark)
        #expect(EnginePresentation.textStyle(on: EngineTileColor(hex: "#1A73E8")!) == .white)
    }

    @Test func everyShippedTileIsLegibleAndHasItsOwnValues() {
        for e in DefaultEngines.all {
            let p = e.presentation
            #expect(!p.isColorDerived && !p.isMonogramDerived && !p.isSymbolDerived, "\(e.id)")
            #expect(p.contrastRatio >= 4.5, "\(e.id) \(p.color) \(p.contrastRatio)")
            #expect(p.monogram.count >= 1 && p.monogram.count <= EnginePresentation.maxMonogramLength, "\(e.id)")
        }
        let monograms = Dictionary(uniqueKeysWithValues: DefaultEngines.all.map { ($0.id, $0.presentation.monogram) })
        #expect(monograms["google"] == "G")
        #expect(monograms["wikipedia"] == "W")
        #expect(monograms["ebay"] == "eB")
        #expect(monograms["amazon"] == "Am")
        #expect(monograms["aliexpress"] == "Ali")
        #expect(monograms["youtube"] == "YT")
        #expect(monograms["github"] == "GH")
        #expect(monograms["stackoverflow"] == "SO")
        #expect(monograms["hackernews"] == "HN")
        let styles = Dictionary(uniqueKeysWithValues: DefaultEngines.all.map { ($0.id, $0.presentation.textStyle) })
        #expect(styles["amazon"] == .dark)
        #expect(styles["imdb"] == .dark)
        #expect(styles["hackernews"] == .dark)
        #expect(styles["google"] == .white)
        #expect(styles["github"] == .white)
    }

    @Test func derivedPaletteIsLegible() {
        #expect(Set(EnginePresentation.derivedPalette).count == EnginePresentation.derivedPalette.count)
        for c in EnginePresentation.derivedPalette {
            let style = EnginePresentation.textStyle(on: c)
            let ratio = c.contrastRatio(with: style == .white ? .white : .darkText)
            #expect(ratio >= 4.5, "\(c) \(ratio)")
        }
    }

    @Test func theRuleNeverPicksTheWorseTextColourAndHasAKnownFloor() {
        // Sweep the whole grey ramp and a coarse RGB grid.
        var worst = 21.0
        var colours: [EngineTileColor] = (0...255).map { EngineTileColor(red: UInt8($0), green: UInt8($0), blue: UInt8($0)) }
        for r in stride(from: 0, through: 255, by: 17) {
            for g in stride(from: 0, through: 255, by: 17) {
                for b in stride(from: 0, through: 255, by: 17) {
                    colours.append(EngineTileColor(red: UInt8(r), green: UInt8(g), blue: UInt8(b)))
                }
            }
        }
        for c in colours {
            let w = c.contrastRatio(with: .white), d = c.contrastRatio(with: .darkText)
            let p = EnginePresentation.textStyle(on: c)
            #expect(p == (w >= d ? .white : .dark))
            worst = min(worst, max(w, d))
        }
        // The README states "about 4.1:1" as the floor for a user's colour.
        #expect(worst > 4.0 && worst < 4.3, "\(worst)")
    }

    @Test(arguments: [
        ("Hacker News", "HN"), ("Stack Overflow", "SO"), ("GitHub", "GH"), ("YouTube", "YT"),
        ("Kagi", "K"), ("kagi", "K"), ("Wolfram|Alpha", "WA"), ("DuckDuckGo", "DD"),
        ("Ecosia search engine", "ES"), ("日本語", "日"), ("Ölwiki", "Ö"), ("  ", "X"),
    ])
    func derivedMonograms(_ name: String, _ expected: String) {
        #expect(EnginePresentation.derivedMonogram(name: name, keyword: "x") == expected)
    }

    @Test func aUserEngineGetsDerivedValuesThatAreStableAndHostBased() {
        let a = custom("A1B2", "kagi", "Kagi", "https://kagi.com/search?q={searchTerms}")
        let b = custom("C3D4", "k2", "Something Else", "https://www.kagi.com/other?q={searchTerms}")
        let p = a.presentation
        #expect(p.isColorDerived && p.isMonogramDerived && p.isSymbolDerived)
        #expect(p.monogram == "K")
        #expect(p.symbolName == "magnifyingglass")
        #expect(EnginePresentation.derivedPalette.contains(p.color))
        #expect(p.contrastRatio >= 4.5)
        // Same host (with or without www.) -> same colour, whatever the id or name.
        #expect(b.presentation.color == p.color)
        // Fixed hash: the same in every process (pinned value, FNV-1a of "kagi.com").
        #expect(p.color == EnginePresentation.derivedColor(for: a))
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "kagi.com".utf8 { hash ^= UInt64(byte); hash = hash &* 0x100_0000_01B3 }
        #expect(p.color == EnginePresentation.derivedPalette[Int(hash % 12)])
    }

    @Test func badStoredValuesFallBackInsteadOfDroppingTheRow() {
        var e = custom("x", "x1", "Example")
        e.colorHex = "not a colour"
        e.monogram = "   "
        e.symbolName = ""
        let p = e.presentation
        #expect(p.isColorDerived && p.isMonogramDerived && p.isSymbolDerived)
        #expect(p.monogram == "E")
        #expect(EnginePresentation.normalizedMonogram(" Ali ") == "Ali")
        #expect(EnginePresentation.normalizedMonogram("ABCDE") == "ABC")
        #expect(EnginePresentation.normalizedMonogram("a b") == nil)
        #expect(EnginePresentation.normalizedMonogram("a\u{200B}b") == nil)
        #expect(EnginePresentation.normalizedMonogram("") == nil)
    }

    @Test func presentationIsEditableAndPersisted() throws {
        let dir = TempDir()
        let storage = FileSearchStorage(directory: dir.url)
        let store = SearchEngineStore(storage: storage)
        try store.setPresentation(colorHex: "#00ff00", monogram: " Bay ", symbolName: "cart", engineID: "ebay")
        try store.add(SearchEngine(id: "kagi", keyword: "kagi", name: "Kagi",
                                   urlTemplate: "https://kagi.com/search?q={searchTerms}",
                                   colorHex: "zzz", monogram: "Kg", symbolName: "leaf"))
        let reloaded = SearchEngineStore(storage: storage).table
        let ebay = try #require(reloaded.engine(id: "ebay"))
        #expect(ebay.colorHex == "#00FF00")
        #expect(ebay.monogram == "Bay")
        #expect(ebay.symbolName == "cart")
        #expect(ebay.presentation.textStyle == .dark)
        let kagi = try #require(reloaded.engine(id: "kagi"))
        #expect(kagi.colorHex == nil)                       // invalid -> derived
        #expect(kagi.monogram == "Kg")
        #expect(kagi.symbolName == "leaf")
        // Back to derived for a shipped engine: nil everywhere is a real
        // change from the shipped values, so it is stored.
        try store.setPresentation(colorHex: nil, monogram: nil, symbolName: nil, engineID: "google")
        #expect(SearchEngineStore(storage: storage).table.engine(id: "google")?.presentation.isColorDerived == true)
        // Setting the shipped values again removes the override.
        try store.setPresentation(colorHex: "#1A73E8", monogram: "G", symbolName: "magnifyingglass", engineID: "google")
        #expect(!store.isModifiedDefault(id: "google"))
        #expect(throws: SearchStoreError.unknownEngine("nope")) {
            try store.setPresentation(colorHex: nil, monogram: nil, symbolName: nil, engineID: "nope")
        }
    }

    @Test func presentationFollowsTheShippedTableFieldByField() throws {
        let storage = InMemorySearchStorage()
        try SearchEngineStore(storage: storage).setPresentation(
            colorHex: "#123456", monogram: "eB", symbolName: "tag", engineID: "ebay")   // colour changed only
        var v2 = DefaultEngines.all
        let i = try #require(v2.firstIndex { $0.id == "ebay" })
        v2[i].colorHex = "#E53238"
        v2[i].monogram = "E"
        v2[i].symbolName = "tag.fill"
        let ebay = try #require(SearchEngineStore(storage: storage, defaults: v2).table.engine(id: "ebay"))
        #expect(ebay.colorHex == "#123456")      // the user's
        #expect(ebay.monogram == "E")            // shipped update arrives
        #expect(ebay.symbolName == "tag.fill")
    }

    @Test func aVersion1FileWithoutTheNewFieldsStillLoads() throws {
        let json = """
            {"version":1,"defaultsVersion":1,
             "overrides":[{"id":"wikipedia","keyword":"wiki","name":"Wikipedia",
               "urlTemplate":"https://en.wikipedia.org/w/index.php?search={searchTerms}",
               "base":{"id":"wikipedia","keyword":"w","name":"Wikipedia",
                 "urlTemplate":"https://en.wikipedia.org/w/index.php?search={searchTerms}"}}],
             "custom":[{"id":"k","keyword":"kagi","name":"Kagi","urlTemplate":"https://kagi.com/search?q={searchTerms}"}]}
            """
        let store = SearchEngineStore(storage: InMemorySearchStorage(Data(json.utf8)))
        #expect(store.loadIssue == nil)
        let wiki = try #require(store.table.engine(id: "wikipedia"))
        #expect(wiki.keyword == "wiki")
        // Old base had no presentation, so the shipped values come through.
        #expect(wiki.colorHex == "#3A3A3C")
        #expect(wiki.monogram == "W")
        #expect(store.table.engine(id: "k")?.presentation.isColorDerived == true)
        #expect(store.table.settings(for: "k") == SearchEngineSettings(includedInFallbacks: false))
    }

    #if canImport(AppKit)
    /// Loads each shipped symbol name off-screen (no window): it must exist
    /// on this system.
    @Test func everyShippedSymbolExists() {
        for e in DefaultEngines.all {
            let name = e.presentation.symbolName
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(e.id): \(name)")
        }
        #expect(NSImage(systemSymbolName: EnginePresentation.defaultSymbolName, accessibilityDescription: nil) != nil)
    }
    #endif
}

// MARK: - 3. Discovery

@Suite struct DiscoveryTests {
    let table = SearchTable(engines: DefaultEngines.all)

    func ids(_ typed: String, in t: SearchTable? = nil, limit: Int = 10) -> [String] {
        (t ?? table).engines(matching: typed, limit: limit).map(\.engine.id)
    }

    @Test func keywordAndNamePrefixes() throws {
        let eb = try #require(table.engines(matching: "eb").first)
        #expect(eb.engine.id == "ebay")
        // Both the name and the keyword start with "eb"; the name ranks higher.
        #expect(eb.field == .name && !eb.isExactKeyword)
        #expect(eb.title == "eBay")
        #expect(eb.subtitle == "Search eBay")
        #expect(eb.id == "engine:ebay")
        #expect(ids("ebay") == ["ebay"])
        #expect(table.engines(matching: "ebay").first?.isExactKeyword == true)
        #expect(ids("e") == ["ebay", "etsy"])
        #expect(ids("ama") == ["amazon"])
        #expect(ids("hack") == ["hackernews"])
        #expect(ids("news") == ["hackernews"])           // a later word
        #expect(ids("over") == ["stackoverflow"])
        #expect(ids("stack ov") == ["stackoverflow"])     // across a space
        #expect(ids("hub").isEmpty)                       // not a word start
        #expect(ids("ogle").isEmpty)
        #expect(ids("zzz").isEmpty)
    }

    @Test func rankingIsExactKeywordThenNameThenKeywordThenLaterWord() {
        // "maps": exact keyword of Google Maps first.
        #expect(ids("maps").first == "google-maps")
        // "gh": GitHub's exact keyword beats nothing else matching.
        #expect(ids("gh") == ["github"])
        // "im": IMDb (name start), then Google Images (later word).
        #expect(ids("im") == ["imdb", "google-images"])
        // "img": exact keyword.
        #expect(ids("img") == ["google-images"])
        // "g": names starting with G in table order (the single-letter
        // keyword `g` itself does not count).
        #expect(ids("g") == ["google", "google-maps", "google-images", "github", "google-translate"])
        // limit
        #expect(ids("g", limit: 2) == ["google", "google-maps"])
        #expect(ids("g", limit: 0).isEmpty)
        #expect(table.engines(matching: "g").count == 5)  // default limit
    }

    @Test func singleLetterRule() {
        let t = SearchTable(engines: DefaultEngines.all + [
            custom("twitter", "x", "Twitter"),
            custom("qwant", "q", "Qwant"),
        ])
        // `x` alone is not Twitter: single typed letter vs single-letter keyword.
        #expect(ids("x", in: t).isEmpty)
        // The name still finds it.
        #expect(ids("t", in: t).contains("twitter"))
        // `q` matches Qwant by name (name also starts with it).
        #expect(t.engines(matching: "q").map(\.field) == [.name])
        // Amazon's `a` is found through its name, not its keyword.
        let a = t.engines(matching: "a")
        #expect(a.map(\.engine.id) == ["amazon", "aliexpress", "wolframalpha"])   // "Alpha": a later word
        #expect(a.map(\.field) == [.name, .name, .name])
        // Two letters do match a two-letter keyword.
        #expect(ids("yt", in: t) == ["youtube"])
        // A single letter does match the start of a longer keyword.
        #expect(ids("y", in: t) == ["youtube"])
    }

    @Test func caseDiacriticAndWidthInsensitive() {
        #expect(ids("EBAY") == ["ebay"])
        #expect(ids("Éb") == ["ebay"])
        #expect(ids("ＥＢＡＹ") == ["ebay"])               // full-width
        #expect(ids("  ebay  ") == ["ebay"])
        let t = SearchTable(engines: [custom("ol", "olw", "Ölwiki"), custom("jp", "jp", "日本語辞書")])
        #expect(ids("ol", in: t) == ["ol"])
        #expect(ids("öl", in: t) == ["ol"])
        #expect(ids("ÖLW", in: t) == ["ol"])
        #expect(ids("日本", in: t) == ["jp"])
    }

    @Test func unusableEnginesAndInputs() {
        let t = SearchTable(engines: [
            custom("broken", "brk", "Broken Engine", "ftp://nope/{searchTerms}"),
            custom("first", "dup", "First"),
            custom("second", "dup", "Duplicate Second"),
        ])
        #expect(ids("bro", in: t).isEmpty)            // invalid template: never offered
        #expect(ids("dup", in: t) == ["first", "second"]) // shadowed one by name only
        #expect(t.engines(matching: "dup").map(\.field) == [.keyword, .name])
        #expect(ids("").isEmpty)
        #expect(ids("   ").isEmpty)
        #expect(ids(String(repeating: "e", count: SearchTable.maxDiscoveryBytes + 1)).isEmpty)
        #expect(ids(String(repeating: "e", count: 100_000)).isEmpty)
        var buffer = table.engines(matching: "e")
        table.engines(matching: "", into: &buffer)
        #expect(buffer.isEmpty)
    }

    @Test func benchmarkDiscovery() {
        let inputs = ["e", "eb", "eba", "g", "go", "goo", "stack ov", "x", "Éb", "zzzz", "hacker", "w"]
        var buffer: [EngineMatch] = []
        var found = 0
        let iterations = 20_000
        let elapsed = ContinuousClock().measure {
            for i in 0..<iterations {
                table.engines(matching: inputs[i % inputs.count], into: &buffer)
                found += buffer.count
            }
        }
        let ns = (Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9) / Double(iterations)
        print(String(format: "BENCH engines(matching:) %.0f ns/call (%.1f matches/call, %d engines)  [debug or release per build config]",
                     ns, Double(found) / Double(iterations), table.engines.count))
        #expect(found > 0)
        #expect(ns < 1_000_000)   // loose: a 1000x regression guard only
    }
}

// MARK: - 5. Settings

@Suite struct EngineSettingsTests {
    @Test func defaults() {
        let table = SearchTable(engines: DefaultEngines.all)
        for e in DefaultEngines.all {
            let s = table.settings(for: e.id)
            #expect(s?.suggestionsEnabled == false, "\(e.id)")
            #expect(s?.historyEnabled == true, "\(e.id)")
            #expect(s?.includedInFallbacks == (e.id == "google"), "\(e.id)")
            #expect(table.suggestionsURLIfEnabled(engineID: e.id, query: "x") == nil)
        }
        #expect(table.settings(for: "nope") == nil)
        #expect(SearchEngineSettings.suggestionsPrivacyNote.contains("sent to the site"))
        #expect(custom("k", "k1", "K").isSuggestionsEnabled == false)
        #expect(custom("k", "k1", "K").isHistoryEnabled == true)
    }

    @Test func switchesPersistWithTheEngine() throws {
        let dir = TempDir()
        let storage = FileSearchStorage(directory: dir.url)
        let store = SearchEngineStore(storage: storage)
        try store.setSuggestionsEnabled(true, engineID: "google")
        try store.setHistoryEnabled(false, engineID: "wikipedia")
        try store.setIncludedInFallbacks(true, engineID: "duckduckgo")
        let t = SearchEngineStore(storage: storage).table
        #expect(t.settings(for: "google") == SearchEngineSettings(suggestionsEnabled: true, historyEnabled: true, includedInFallbacks: true))
        #expect(t.settings(for: "wikipedia") == SearchEngineSettings(suggestionsEnabled: false, historyEnabled: false, includedInFallbacks: false))
        #expect(t.fallbackIDs == ["google", "duckduckgo"])
        #expect(t.suggestionsURLIfEnabled(engineID: "google", query: "a b")?.absoluteString.contains("q=a+b") == true)
        #expect(t.suggestionsURLIfEnabled(engineID: "duckduckgo", query: "a") == nil)   // template, but switch off
        #expect(t.suggestionsURL(engineID: "duckduckgo", query: "a") != nil)            // old API unchanged

        let text = try String(contentsOf: storage.fileURL, encoding: .utf8)
        #expect(text.contains("\"suggestionsEnabled\" : true"))
        #expect(text.contains("\"historyEnabled\" : false"))

        // Back to the defaults: overrides disappear.
        try store.setSuggestionsEnabled(false, engineID: "google")
        try store.setHistoryEnabled(true, engineID: "wikipedia")
        try store.setIncludedInFallbacks(false, engineID: "duckduckgo")
        #expect(!store.isModifiedDefault(id: "google"))
        #expect(!store.isModifiedDefault(id: "wikipedia"))
        #expect(store.table.fallbackIDs == ["google"])
        try store.setIncludedInFallbacks(false, engineID: "google")
        #expect(store.table.fallbackIDs.isEmpty)
        #expect(store.table.results(for: "cats").isEmpty)
    }

    @Test func switchesWorkOnUserAndShadowedEngines() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        try store.add(custom("kagi", "kagi", "Kagi", "https://kagi.com/search?q={searchTerms}"))
        try store.setHistoryEnabled(false, engineID: "kagi")
        #expect(store.table.engine(id: "kagi")?.isHistoryEnabled == false)
        try store.setIncludedInFallbacks(true, engineID: "kagi")
        try store.remove(id: "kagi")
        #expect(store.table.fallbackIDs == ["google"])
    }

    @Test func switchOnAShadowedDefault() throws {
        let storage = InMemorySearchStorage()
        let v1 = DefaultEngines.all.filter { $0.id != "bing" }
        try SearchEngineStore(storage: storage, defaults: v1).add(custom("mybing", "bing", "My Bing"))
        let store = SearchEngineStore(storage: storage)
        try #require(store.table.inactiveEngineIDs == ["bing"])
        try store.setSuggestionsEnabled(true, engineID: "bing")
        #expect(store.table.engine(id: "bing")?.isSuggestionsEnabled == true)
        #expect(throws: SearchStoreError.unknownEngine("nope")) { try store.setHistoryEnabled(false, engineID: "nope") }
        #expect(throws: SearchStoreError.unknownEngine("nope")) { try store.setIncludedInFallbacks(true, engineID: "nope") }
    }
}

// MARK: - 4. History

@Suite struct HistoryTests {
    let wiki = DefaultEngines.all[1]
    let google = DefaultEngines.all[0]
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func recordListAndDeduplicate() throws {
        let h = SearchHistoryStore(storage: InMemorySearchStorage())
        try h.record(query: "cats", engine: wiki, date: t0)
        try h.record(query: "  dogs ", engine: wiki, date: t0 + 1)
        try h.record(query: "cars", engine: google, date: t0 + 2)
        try h.record(query: "Cats", engine: wiki, date: t0 + 3)       // again: moves to top, new spelling
        let recent = h.recent(engineID: "wikipedia")
        #expect(recent.map(\.query) == ["Cats", "dogs"])
        #expect(recent.first?.date == t0 + 3)
        #expect(h.recent(engineID: "google").map(\.query) == ["cars"])
        #expect(h.entries.count == 3)
        #expect(h.recent(engineID: "wikipedia", limit: 1).map(\.query) == ["Cats"])
        #expect(h.recent(engineID: "wikipedia", limit: 0).isEmpty)
        #expect(h.recent(engineID: "nope").isEmpty)
    }

    @Test func prefixFilterIsCaseAndDiacriticInsensitive() throws {
        let h = SearchHistoryStore(storage: InMemorySearchStorage())
        for (i, q) in ["café au lait", "Cafeteria", "cat", "Zürich", "dog"].enumerated() {
            try h.record(query: q, engine: wiki, date: t0 + Double(i))
        }
        #expect(h.recent(engineID: "wikipedia", prefix: "caf").map(\.query) == ["Cafeteria", "café au lait"])
        #expect(h.recent(engineID: "wikipedia", prefix: "CAFÉ").map(\.query) == ["Cafeteria", "café au lait"])
        #expect(h.recent(engineID: "wikipedia", prefix: "zur").map(\.query) == ["Zürich"])
        #expect(h.recent(engineID: "wikipedia", prefix: " ca ").map(\.query) == ["cat", "Cafeteria", "café au lait"])
        #expect(h.recent(engineID: "wikipedia", prefix: "").count == 5)
        #expect(h.recent(engineID: "wikipedia", prefix: "lait").isEmpty)   // prefix, not substring
        // café and cafe are two different entries.
        try h.record(query: "cafe au lait", engine: wiki, date: t0 + 9)
        #expect(h.recent(engineID: "wikipedia", prefix: "cafe au").count == 2)
    }

    @Test func deleteClearAndClearAll() throws {
        let storage = InMemorySearchStorage()
        let h = SearchHistoryStore(storage: storage)
        try h.record(query: "a1", engine: wiki, date: t0)
        try h.record(query: "a2", engine: wiki, date: t0)
        try h.record(query: "b1", engine: google, date: t0)
        try h.delete(engineID: "wikipedia", query: " A1 ")
        #expect(h.recent(engineID: "wikipedia").map(\.query) == ["a2"])
        try h.clear(engineID: "wikipedia")
        #expect(h.recent(engineID: "wikipedia").isEmpty)
        #expect(h.recent(engineID: "google").count == 1)
        try h.clearAll()
        #expect(h.entries.isEmpty)
        #expect(SearchHistoryStore(storage: storage).entries.isEmpty)
    }

    @Test func bounded() throws {
        let h = SearchHistoryStore(storage: InMemorySearchStorage(), maxEntriesPerEngine: 3, maxEntries: 5)
        for i in 0..<10 { try h.record(query: "w\(i)", engine: wiki, date: t0 + Double(i)) }
        #expect(h.recent(engineID: "wikipedia").map(\.query) == ["w9", "w8", "w7"])
        for i in 0..<3 { try h.record(query: "g\(i)", engine: google, date: t0 + Double(20 + i)) }
        #expect(h.entries.map(\.query) == ["g2", "g1", "g0", "w9", "w8"])   // oldest dropped
        // A file written with larger bounds is trimmed on load.
        let big = InMemorySearchStorage()
        let wide = SearchHistoryStore(storage: big)
        for i in 0..<20 { try wide.record(query: "q\(i)", engine: wiki, date: t0) }
        #expect(SearchHistoryStore(storage: big, maxEntriesPerEngine: 4).entries.map(\.query) == ["q19", "q18", "q17", "q16"])
    }

    @Test func nothingIsStoredWhenHistoryIsOff() throws {
        let storage = ScriptedStorage()
        let h = SearchHistoryStore(storage: storage)
        var off = wiki
        off.historyEnabled = false
        #expect(try h.record(query: "secret", engine: off, date: t0) == false)
        let table = SearchTable(engines: [off, google])
        #expect(try h.record(query: "secret", engineID: "wikipedia", in: table, date: t0) == false)
        #expect(try h.record(query: "x", engineID: "unknown", in: table, date: t0) == false)
        #expect(try h.record(query: "   ", engine: google, date: t0) == false)
        #expect(try h.record(query: String(repeating: "x", count: SearchTable.maxInputBytes + 1), engine: google, date: t0) == false)
        #expect(storage.saves.withLock { $0 } == 0)
        #expect(storage.bytes.withLock { $0 } == nil)
        #expect(try h.record(query: "public", engineID: "google", in: table, date: t0) == true)
        #expect(!storage.text.contains("secret"))
        #expect(storage.text.contains("public"))
    }

    @Test func switchingHistoryOffDeletesWhatWasStored() throws {
        let dir = TempDir()
        let engines = SearchEngineStore(storage: FileSearchStorage(directory: dir.url))
        let storage = FileSearchStorage.history(directory: dir.url)
        let h = SearchHistoryStore(storage: storage)
        try h.record(query: "private thing", engineID: "reddit", in: engines.table, date: t0)
        try h.record(query: "other thing", engineID: "google", in: engines.table, date: t0)
        try engines.setHistoryEnabled(false, engineID: "reddit", history: h)
        #expect(h.recent(engineID: "reddit").isEmpty)
        var text = try String(contentsOf: storage.fileURL, encoding: .utf8)
        #expect(!text.contains("private thing"))
        #expect(text.contains("other thing"))
        #expect(engines.table.settings(for: "reddit")?.historyEnabled == false)

        // Switched off without clearing: the next refused record deletes it.
        try h.record(query: "older", engineID: "google", in: engines.table, date: t0)
        try engines.setHistoryEnabled(false, engineID: "google")
        #expect(try h.record(query: "new", engineID: "google", in: engines.table, date: t0) == false)
        text = try String(contentsOf: storage.fileURL, encoding: .utf8)
        #expect(!text.contains("older") && !text.contains("other thing") && !text.contains("\"new\""))
        #expect(h.entries.isEmpty)
    }

    @Test func pruneDropsSwitchedOffAndRemovedEngines() throws {
        let storage = InMemorySearchStorage()
        let h = SearchHistoryStore(storage: storage)
        try h.record(query: "w", engine: wiki, date: t0)
        try h.record(query: "g", engine: google, date: t0)
        try h.record(query: "gone", engine: custom("old", "old", "Old"), date: t0)
        var off = wiki
        off.historyEnabled = false
        try h.prune(keeping: SearchTable(engines: [off, google]))
        #expect(h.entries.map(\.engineID) == ["google"])
        let text = String(decoding: storage.current ?? Data(), as: UTF8.self)
        // Since the mode-review fix the file names "wikipedia" in its list of
        // engines with history off, so check the stored entries instead.
        #expect(SearchHistoryStore(storage: storage).entries.map(\.engineID) == ["google"])
        #expect(!text.contains("\"old\""))
    }

    @Test func persistedAtomicallyBesideTheEngineFile() throws {
        let dir = TempDir()
        let engines = SearchEngineStore(storage: FileSearchStorage(directory: dir.url))
        try engines.setHistoryEnabled(false, engineID: "bing")
        let storage = FileSearchStorage.history(directory: dir.url)
        let h = SearchHistoryStore(storage: storage)
        try h.record(query: "lego technic", engineID: "ebay", in: engines.table, date: t0)
        try h.record(query: "never", engineID: "bing", in: engines.table, date: t0)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.url.path).sorted()
        #expect(files == [FileSearchStorage.fileName, FileSearchStorage.historyFileName].sorted())  // no temp files left
        let reloaded = SearchHistoryStore(storage: FileSearchStorage.history(directory: dir.url))
        #expect(reloaded.loadIssue == nil)
        #expect(reloaded.entries == [SearchHistoryEntry(engineID: "ebay", query: "lego technic", date: t0)])
        let text = try String(contentsOf: storage.fileURL, encoding: .utf8)
        #expect(!text.contains("never"))
        // The engine file was not touched by history writes.
        #expect(SearchEngineStore(storage: FileSearchStorage(directory: dir.url)).table.engine(id: "bing")?.isHistoryEnabled == false)
    }

    @Test func failedSaveLeavesHistoryUnchanged() throws {
        let storage = ScriptedStorage()
        let h = SearchHistoryStore(storage: storage)
        try h.record(query: "kept", engine: wiki, date: t0)
        storage.failSaves.withLock { $0 = true }
        #expect(throws: ScriptedStorage.Boom.self) { try h.record(query: "lost", engine: wiki, date: t0) }
        #expect(throws: ScriptedStorage.Boom.self) { try h.clearAll() }
        #expect(h.entries.map(\.query) == ["kept"])
        // Nothing to change means no write at all.
        #expect(throws: Never.self) { try h.clear(engineID: "nope") }
    }

    @Test(arguments: ["not json", "{}", "[]", "{\"version\":2,\"entries\":[]}", "{\"version\":1,\"entries\":7}"])
    func unusableFileIsKeptAsideAndHistoryStartsEmpty(_ contents: String) throws {
        let storage = ScriptedStorage(Data(contents.utf8))
        let h = SearchHistoryStore(storage: storage)
        #expect(h.loadIssue != nil)
        #expect(h.entries.isEmpty)
        #expect(storage.kept.withLock { $0 } == Data(contents.utf8))
        #expect(!h.isWritingBlocked)
        try h.record(query: "fresh", engine: wiki, date: t0)
    }

    @Test func malformedRowsAreSkippedAndCounted() throws {
        let json = """
            {"version":1,"entries":[
              {"engineID":"wikipedia","query":"good","date":1800000000},
              {"engineID":"wikipedia","qery":"typo","date":1800000000},
              {"engineID":"","query":"no engine","date":1800000000},
              {"engineID":"google","query":"  ","date":1800000000}
            ]}
            """
        let storage = ScriptedStorage(Data(json.utf8))
        let h = SearchHistoryStore(storage: storage)
        #expect(h.loadIssue == .skippedRows(3))
        #expect(h.entries.map(\.query) == ["good"])
        #expect(storage.kept.withLock { $0 } != nil)
    }

    @Test func writesAreRefusedWhenTheFileCannotBeReadOrKept() throws {
        let unreadable = SearchHistoryStore(storage: ScriptedStorage(failLoads: true))
        #expect(unreadable.isWritingBlocked)
        #expect(throws: SearchHistoryError.storageNotLoaded) { try unreadable.record(query: "x", engine: wiki, date: t0) }
        let storage = ScriptedStorage(Data("garbage".utf8), canPreserve: false)
        let h = SearchHistoryStore(storage: storage)
        #expect(h.isWritingBlocked)
        #expect(throws: SearchHistoryError.storageNotLoaded) { try h.clearAll() }
        #expect(storage.text == "garbage")
        try h.overwriteUnreadableStorage()
        #expect(!h.isWritingBlocked)
        try h.record(query: "x", engine: wiki, date: t0)
    }

    @Test func concurrentRecordsAreAllKept() async throws {
        let h = SearchHistoryStore(storage: InMemorySearchStorage(), maxEntriesPerEngine: 500)
        let wiki = self.wiki, t0 = self.t0
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<100 {
                group.addTask { _ = try? h.record(query: "q\(i)", engine: wiki, date: t0) }
            }
        }
        #expect(h.recent(engineID: "wikipedia", limit: 1000).count == 100)
    }
}

// MARK: - 6. Keyword clashes

@Suite struct KeywordClashTests {
    let reserved = [
        ReservedKeyword(keyword: ":", owner: "Emoji", matchesAsPrefix: true),
        ReservedKeyword(keyword: "=", owner: "Calculator", matchesAsPrefix: true),
        ReservedKeyword(keyword: "clip", owner: "Clipboard History"),
        ReservedKeyword(keyword: "Ask", owner: "Ask Claude"),
    ]

    @Test func plainWordsForEachKind() {
        let engines = DefaultEngines.all
        #expect(SearchValidation.keywordClashes(for: "kagi", engineID: nil, engines: engines, reserved: reserved).isEmpty)

        let clip = SearchValidation.keywordClashes(for: " CLIP ", engineID: nil, engines: engines, reserved: reserved)
        #expect(clip == [KeywordClash(keyword: "clip", kind: .feature(owner: "Clipboard History"),
                                      message: "“clip” is already used by Clipboard History.")])
        #expect(SearchValidation.keywordClashes(for: "ask", engineID: nil, engines: engines, reserved: reserved).first?.kind
                == .feature(owner: "Ask Claude"))

        let emoji = SearchValidation.keywordClashes(for: ":x", engineID: nil, engines: engines, reserved: reserved)
        #expect(emoji.map(\.kind) == [.featurePrefix(owner: "Emoji", prefix: ":")])
        #expect(emoji.first?.message == "Text starting with “:” goes to Emoji, so “:x” would never reach this search.")
        // Not a prefix feature: "clipper" is fine.
        #expect(SearchValidation.keywordClashes(for: "clipper", engineID: nil, engines: engines, reserved: reserved).isEmpty)

        let dup = SearchValidation.keywordClashes(for: "EBAY", engineID: nil, engines: engines, reserved: reserved)
        #expect(dup.map(\.kind) == [.engine(id: "ebay", name: "eBay")])
        #expect(dup.first?.message == "“ebay” is already the keyword for eBay.")
        // Not a clash with itself.
        #expect(SearchValidation.keywordClashes(for: "ebay", engineID: "ebay", engines: engines, reserved: reserved).isEmpty)

        let bad = SearchValidation.keywordClashes(for: "a b", engineID: nil, engines: engines, reserved: reserved)
        #expect(bad.map(\.kind) == [.invalid(.containsWhitespace)])
        #expect(bad.first?.message == "A keyword cannot contain spaces.")
        #expect(SearchValidation.keywordClashes(for: "", engineID: nil, engines: engines, reserved: reserved).map(\.message)
                == ["Enter a keyword."])
        #expect(SearchValidation.keywordClashes(for: "a.com", engineID: nil, engines: engines, reserved: reserved).map(\.kind)
                == [.invalid(.looksLikeURL)])
    }

    @Test func wholeTableReportsBothSidesOfADuplicate() {
        let engines = [custom("one", "dup", "One"), custom("two", "DUP", "Two"),
                       custom("three", "clip", "Three"), custom("four", "fine", "Four")]
        let clashes = SearchValidation.keywordClashes(engines: engines, reserved: reserved)
        #expect(Set(clashes.keys) == ["one", "two", "three"])
        #expect(clashes["one"]?.map(\.kind) == [.engine(id: "two", name: "Two")])
        #expect(clashes["two"]?.map(\.kind) == [.engine(id: "one", name: "One")])
        #expect(clashes["three"]?.first?.message == "“clip” is already used by Clipboard History.")
        // The shipped table has no clash with the app's launcher keywords.
        let launcher = ["=", ":", "/", "~", ">", "?", "ask", "claude", "gemini", "emoji", "running", "quit", "switch", "clip"]
            .map { ReservedKeyword(keyword: $0, owner: "Monocle", matchesAsPrefix: $0.count == 1) }
        #expect(SearchValidation.keywordClashes(engines: DefaultEngines.all, reserved: launcher).isEmpty)
    }

    @Test func everyReasonHasAMessage() {
        let reasons: [SearchValidationIssue.Reason] = [.empty, .duplicate(of: "x"), .reserved, .containsWhitespace,
                                                       .tooLong, .looksLikeURL, .invisibleCharacters, .template(.empty)]
        for r in reasons {
            #expect(!SearchValidation.message(for: r, keyword: "k").isEmpty)
        }
    }
}
