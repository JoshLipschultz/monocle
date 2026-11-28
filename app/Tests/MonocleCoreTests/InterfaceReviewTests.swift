import XCTest
@testable import MonocleCore

// Acceptance tests for the interface review. Each started life as a reviewer's probe that
// asserted the gap (build/review-interfaces); here it asserts the fix. Where the behaviour
// is a documented limit rather than a defect (the streamed path), the test says so.

@MainActor
final class InterfaceReviewTests: XCTestCase {

    // MARK: Settings: module values and unknown keys survive a save

    func testUnknownSettingsKeysAndModuleSettingsSurviveASave() throws {
        let storage = TemporaryStorage.make("probe")
        defer { TemporaryStorage.remove(storage) }
        let json = #"{"visibleRowCount": 7, "clipboard": {"enabled": true}, "webSearch": {"keywords": [{"k": "w"}]}, "modules": {"Calc": {"precision": 4}}}"#
        try storage.write(Data(json.utf8), to: storage.settingsFile)
        let store = SettingsStore(storage: storage)
        XCTAssertEqual(store.settings.visibleRowCount, 7)
        XCTAssertEqual(store.settings.problems, [])
        XCTAssertEqual(store.settings.unknownKeys["clipboard"], ["enabled": true])
        XCTAssertEqual(store.settings.modules["Calc"], ["precision": 4])

        struct Clip: Codable, Equatable { var enabled = false; var limit = 200 }
        XCTAssertNil(store.settings.moduleSettings("Clipboard", as: Clip.self))
        var notified = 0
        store.observe { old, new in if old.modules != new.modules { notified += 1 } }
        store.update { $0.themeName = "Monocle"; $0.setModuleSettings("Clipboard", Clip(enabled: true, limit: 50)) }
        XCTAssertEqual(notified, 1, "a module setting is a change like any other")

        let after = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: storage.settingsFile)) as? [String: Any])
        XCTAssertEqual((after["clipboard"] as? [String: Any])?["enabled"] as? Bool, true, "unknown top-level key kept")
        XCTAssertNotNil(after["webSearch"])
        XCTAssertEqual(after["visibleRowCount"] as? Int, 7)
        let modules = try XCTUnwrap(after["modules"] as? [String: Any])
        XCTAssertEqual((modules["Calc"] as? [String: Any])?["precision"] as? Int, 4)
        XCTAssertEqual((modules["Clipboard"] as? [String: Any])?["limit"] as? Int, 50)
        // A second store reads them back typed.
        XCTAssertEqual(SettingsStore(storage: storage).settings.moduleSettings("Clipboard", as: Clip.self), Clip(enabled: true, limit: 50))
    }

    func testAFileThatIsNotJSONIsNeverOverwritten() throws {
        let storage = TemporaryStorage.make("probe")
        defer { TemporaryStorage.remove(storage) }
        let store = SettingsStore(storage: storage)
        XCTAssertTrue(store.update { $0.visibleRowCount = 11 })
        // Half-way through a hand edit: not JSON.
        let broken = Data(#"{"visibleRowCount": 12,"#.utf8)
        try broken.write(to: storage.settingsFile)
        XCTAssertFalse(store.update { $0.themeName = "Monocle" }, "the save is withheld")
        XCTAssertEqual(try Data(contentsOf: storage.settingsFile), broken, "the user's half-edited file is untouched")
        XCTAssertEqual(store.settings.themeName, "Monocle", "the change still applies in memory")
        XCTAssertEqual(store.settings.visibleRowCount, 11)
        XCTAssertTrue(store.settings.problems.contains { $0.contains("not valid JSON") })
        XCTAssertTrue(store.fileIsUnparseable)
        // The edit is finished: its values are taken, and saving works again.
        try Data(#"{"visibleRowCount": 12}"#.utf8).write(to: storage.settingsFile)
        var seen: [Int] = []
        store.observe { _, new in seen.append(new.visibleRowCount) }
        XCTAssertTrue(store.reloadIfChangedOnDisk())
        XCTAssertEqual(seen, [12])
        XCTAssertFalse(store.fileIsUnparseable)
        XCTAssertFalse(store.reloadIfChangedOnDisk(), "nothing changed since")
        XCTAssertTrue(store.update { $0.themeName = "Claude Light" })
        XCTAssertEqual(SettingsStore(storage: storage).settings.visibleRowCount, 12)
        // A store that STARTS on a broken file uses defaults and leaves the file alone too.
        try broken.write(to: storage.settingsFile)
        let fresh = SettingsStore(storage: storage)
        XCTAssertEqual(fresh.settings.visibleRowCount, 9)
        XCTAssertFalse(fresh.save())
        XCTAssertEqual(try Data(contentsOf: storage.settingsFile), broken)
    }

    func testJSONValueRoundTrip() throws {
        let value: JSONValue = ["on": true, "n": 3, "x": 1.5, "s": "text", "list": [1, "two", nil], "o": ["k": false]]
        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: data), value)
        XCTAssertEqual(value["n"]?.intValue, 3)
        XCTAssertNil(value["x"]?.intValue)
        XCTAssertEqual(value["x"]?.numberValue, 1.5)
        XCTAssertEqual(value["s"]?.stringValue, "text")
        XCTAssertEqual(value["list"]?.arrayValue?.count, 3)
        XCTAssertEqual(value["o"]?["k"]?.boolValue, false)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("3.0"), "whole numbers stay whole in the file")
        struct Row: Codable, Equatable { var keyword: String; var url: String }
        let rows = [Row(keyword: "w", url: "https://example.invalid/?q=")]
        XCTAssertEqual(JSONValue(encoding: rows)?.decoded(as: [Row].self), rows)
    }

    // MARK: Engine: a per-slot priority decides who survives the cut to 50

    @MainActor final class DatedFiles: Provider {
        let id: ProviderID = "files"
        let names: [String]
        var engine: MatchEngine
        var hits: [Hit] = []
        var lastMatchCount = 0
        /// Slot number stands for the modified date in days: the last slot is the newest file.
        init(names: [String]) {
            self.names = names
            engine = MatchEngine(config: .files, names: names, priorities: names.indices.map { UInt16($0) })
        }
        func query(_ query: Query, into results: inout [Candidate]) {
            lastMatchCount = engine.query(query.text, into: &hits)
            for h in hits {
                results.append(Candidate(item: Item(id: ItemID(provider: id, key: names[h.id]), kind: .file, title: names[h.id]),
                                         score: h.score, tieBreak: TieBreak.value(provider: engine.priority(of: h.id) ?? 0)))
            }
        }
    }

    func testModifiedDateDecidesWhichFiftySurviveTheEngineCut() {
        let names = (0..<200).map { String(format: "note-%03d.txt", $0) }
        let files = DatedFiles(names: names)
        let pipeline = QueryPipeline(providers: [files])
        let rows = pipeline.setQuery("n")
        XCTAssertEqual(files.lastMatchCount, 200)
        XCTAssertEqual(rows.count, 50)
        XCTAssertEqual(Set(rows.map(\.score)).count, 1, "all 200 tie on score")
        XCTAssertEqual(rows.first?.item.title, "note-199.txt", "the newest file is on top")
        XCTAssertEqual(rows.map(\.item.title), (150..<200).reversed().map { String(format: "note-%03d.txt", $0) },
                       "the fifty newest, newest first: the date chose the survivors, not the slot order")
        // A file is modified: its priority changes in place and it moves to the top.
        files.engine.setPriority(3, to: 500)
        XCTAssertEqual(pipeline.setQuery("n").first?.item.title, "note-003.txt")
    }

    func testPriorityNeverOutvotesTheScoreAndTheEngineMatchesTheReference() {
        var rng = SeededRandom(seed: 99)
        let names = Synthetic.names(600, seed: 21)
        let priorities = names.map { _ in UInt16(rng.below(5) == 0 ? rng.below(65_536) : rng.below(3)) }
        var engine = MatchEngine(config: .files, names: names, priorities: priorities)
        var hits: [Hit] = []
        for q in Synthetic.queries {
            let matches = engine.query(q, into: &hits)
            let want = ReferenceScorer.ranked(names: names, priorities: priorities, query: q, config: .files)
            XCTAssertEqual(matches, want.count, q)
            XCTAssertEqual(hits, Array(want.prefix(MatchEngine.topK)), "order for \(q)")
            XCTAssertEqual(hits.map(\.score), hits.map(\.score).sorted(by: >), "score first, always")
        }
        // add(_:priority:) and rename keep the priority; a reused slot takes the new one.
        var small = MatchEngine(config: .files)
        let a = small.add("alpha.txt", priority: 7), b = small.add("alpha.md", priority: 9)
        XCTAssertEqual(small.query("alpha", into: &hits), 2)
        XCTAssertEqual(hits.map(\.id), [b, a])
        small.rename(a, to: "alpha2.txt")
        XCTAssertEqual(small.priority(of: a), 7)
        small.remove(b)
        XCTAssertNil(small.priority(of: b))
        let c = small.add("alpha3.txt")
        XCTAssertEqual(c, b)
        XCTAssertEqual(small.priority(of: c), 0)
        XCTAssertEqual(MatchEngine.maxSlots, 4_194_304)
    }

    /// `score(_:slot:)` is exactly what the full scan gives that slot (it is how a learned item gets its score back).
    func testSingleSlotScoreEqualsTheFullScanScore() {
        let names = Synthetic.names(400, seed: 5)
        for config in [ScoringConfig.bench, .apps, .files] {
            var engine = MatchEngine(config: config, names: names)
            for q in Synthetic.queries {
                for (slot, name) in names.enumerated() where slot % 7 == 0 {
                    XCTAssertEqual(engine.score(q, slot: slot), ReferenceScorer.score(name: name, query: q, config: config),
                                   "slot \(slot), query \(q)")
                }
            }
            engine.remove(14)
            XCTAssertNil(engine.score("a", slot: 14), "a removed slot has no score")
            XCTAssertNil(engine.score("a", slot: 99_999))
            XCTAssertNil(engine.score("", slot: 0))
            var hits: [Hit] = []
            _ = engine.query("s", into: &hits)
            XCTAssertFalse(hits.isEmpty, "scoring one slot leaves the engine usable")
        }
    }

    func testTieBreakScaleSharedByProvidersAndTheRanker() {
        let day = TieBreak.days(Date(timeIntervalSince1970: 20_800 * 86_400 + 5))
        XCTAssertEqual(day, 20_800)
        XCTAssertEqual(TieBreak.days(Date(timeIntervalSince1970: -5)), 0)
        XCTAssertEqual(TieBreak.days(Date(timeIntervalSince1970: 1e12)), 65_535)
        // Any usage outranks any date; equal usage falls back to the date.
        XCTAssertGreaterThan(TieBreak.value(provider: 0, usageSteps: 1), TieBreak.value(provider: 65_535))
        XCTAssertGreaterThan(TieBreak.value(provider: day, usageSteps: 3), TieBreak.value(provider: day - 1, usageSteps: 3))
        XCTAssertEqual(TieBreak.value(provider: 65_535, usageSteps: 1_000_000), Int32.max)
    }

    // MARK: The streamed path: a documented limit, not the path for an index

    /// A streamed row lands below the selected row however good it is (SPEC 8.2). This is why the
    /// file index must answer from the synchronous `query` (Provider's doc comment says so).
    func testAStreamedRowNeverDisplacesWhatIsShown() async {
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: ["Remote Port"])
        let slow = FakeStreamProvider(id: "files")
        let pipeline = QueryPipeline(providers: [apps, slow])
        let arrived = expectation(description: "merged")
        pipeline.onAsyncUpdate = { _ in arrived.fulfill() }
        let first = pipeline.setQuery("report")
        XCTAssertEqual(first.map(\.item.title), ["Remote Port"])
        let exact = ReferenceScorer.score(name: "report.pdf", query: "report", config: .files)!
        slow.continuations["report"]!.yield([slow.row("report.pdf", score: exact)])
        await fulfillment(of: [arrived], timeout: 5)
        XCTAssertEqual(pipeline.results.map(\.item.title), ["Remote Port", "report.pdf"])
        XCTAssertEqual(pipeline.setQuery("repor").count, 1, "and every keystroke starts again from the synchronous rows")
        pipeline.cancelStreams()
    }

    // MARK: Learned items: real score, routed, and the ranker knows about keywords

    @MainActor final class NeighbourRanker: Ranker {
        var learned: [String: ItemID] = [:]
        var seenQueries: [Query] = []
        var seenBeforeRerank: [Candidate] = []
        func learnedItemIDs(for query: Query) -> [ItemID] {
            seenQueries.append(query)
            // "Weaker boosts carry to neighbouring queries": anything typed that extends a learned text.
            return learned.filter { query.raw.hasPrefix($0.key) }.map(\.value)
        }
        func rerank(query: Query, candidates: inout [Candidate]) { seenBeforeRerank = candidates }
        func recordPick(_ event: PickEvent) {}
        func forget(itemID: ItemID, query: String?) {}
        func hasMemory(of itemID: ItemID, query: String) -> Bool { false }
    }

    @MainActor final class Web: Provider {
        let id: ProviderID = "websearch"
        var table: [String: String] = ["w": "https://example.invalid/wiki?search="]
        var keywords: [ProviderKeyword] { table.keys.sorted().map { ProviderKeyword(prefix: $0, requiresSpace: true, title: $0) } }
        func query(_ query: Query, into results: inout [Candidate]) {
            if let k = query.keyword, let base = table[k.prefix] {
                let q = query.text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                results.append(Candidate(item: Item(id: ItemID(provider: id, key: k.prefix), kind: .webSearch,
                                                    title: "Search \(k.prefix) for \(query.text)",
                                                    payload: .url(URL(string: base + q)!)),
                                         score: ScoreScale.prefixMatch(queryLength: query.text.count)))
            } else if !query.isEmpty {
                results.append(Candidate(item: Item(id: ItemID(provider: id, key: "fallback"), kind: .webSearch,
                                                    title: "Search the web for \(query.raw)"),
                                         score: 0, pin: PinLevel.fallback))
            }
        }
    }

    func testLearnedInjectionCarriesTheScoreAndRespectsRouting() {
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: (0..<60).map { "W\($0)" } + ["Zed Workshop"])
        let ranker = NeighbourRanker()
        let pipeline = QueryPipeline(providers: [apps, Web()], ranker: ranker)
        let target = apps.makeItem("Zed Workshop")
        ranker.learned["w"] = target.id

        _ = pipeline.setQuery("w")
        let injected = ranker.seenBeforeRerank.first { $0.item.id == target.id }
        XCTAssertEqual(injected?.score, ReferenceScorer.score(name: "Zed Workshop", query: "w", config: .apps),
                       "the brought-back item reaches the ranker with its real text score")
        XCTAssertNil(ranker.seenQueries.last?.keyword)
        XCTAssertEqual(ranker.seenQueries.last?.text, "w")

        // Exclusive keyword route: only the web provider answers, and the learned app stays out.
        let rows = pipeline.setQuery("w cats")
        XCTAssertEqual(ranker.seenQueries.last?.keyword?.prefix, "w", "the ranker is told an exclusive keyword is active")
        XCTAssertEqual(ranker.seenQueries.last?.text, "cats")
        XCTAssertEqual(ranker.seenQueries.last?.raw, "w cats")
        XCTAssertEqual(Set(rows.map(\.item.kind)), [.webSearch])

        // A neighbouring text the item does not match: not injected either ("wz" is no subsequence of the name).
        _ = pipeline.setQuery("wz")
        XCTAssertFalse(pipeline.results.contains { $0.item.id == target.id })
        // One it does match: injected with that text's score.
        _ = pipeline.setQuery("wo")
        XCTAssertEqual(ranker.seenBeforeRerank.first { $0.item.id == target.id }?.score,
                       ReferenceScorer.score(name: "Zed Workshop", query: "wo", config: .apps))
    }

    /// The default `candidate(for:query:)` (a provider without an engine) answers from its own
    /// `query`, so it can never inject a row the provider would not have produced.
    func testTheDefaultCandidateLookupNeverInventsARow() {
        let web = Web()
        let fallback = ItemID(provider: "websearch", key: "fallback")
        XCTAssertEqual(web.candidate(for: fallback, query: Query(raw: "cats"))?.pin, PinLevel.fallback)
        XCTAssertNil(web.candidate(for: fallback, query: Query(raw: "")))
        XCTAssertNil(web.candidate(for: ItemID(provider: "websearch", key: "w"), query: Query(raw: "cats")))
        XCTAssertNil(web.candidate(for: ItemID(provider: "other", key: "fallback"), query: Query(raw: "cats")))
    }

    func testQueryKeyIsTheFormAbbreviationsAreRememberedUnder() {
        XCTAssertEqual(Query.key(for: "Ch"), "ch")
        XCTAssertEqual(Query.key(for: " ch "), "ch")
        XCTAssertEqual(Query.key(for: "w Cats"), "w cats")
    }

    // MARK: Index changes: only that provider is asked again, and the selection stays put

    @MainActor final class Mutable: Provider {
        let id: ProviderID
        let kind: ItemKind
        var names: [String] { didSet { engine.build(names: names) } }
        var engine: MatchEngine
        var hits: [Hit] = []
        var asked = 0
        init(id: ProviderID, kind: ItemKind, names: [String]) {
            self.id = id; self.kind = kind; self.names = names
            engine = MatchEngine(config: .apps, names: names)
        }
        func item(_ n: String) -> Item { Item(id: ItemID(provider: id, key: n), kind: kind, title: n) }
        func query(_ query: Query, into results: inout [Candidate]) {
            asked += 1
            _ = engine.query(query.text, into: &hits)
            for h in hits { results.append(Candidate(item: item(names[h.id]), score: h.score)) }
        }
    }

    func testRefreshOfOneProviderKeepsTheSelectedRowAndEverythingAboveIt() {
        let apps = Mutable(id: "apps", kind: .app, names: ["Sample", "Sandbox", "Salt", "Saturn"])
        let files = Mutable(id: "files", kind: .file, names: ["sales.txt", "sand.md", "saga.txt"])
        let pipeline = QueryPipeline(providers: [apps, files])
        let before = pipeline.setQuery("sa").map(\.item.title)
        XCTAssertEqual(before.count, 7)
        pipeline.selectedIndex = 3
        let chosen = before[3]
        let askedApps = apps.asked

        // Nothing changed at all: the list is identical and the selection has not moved.
        XCTAssertEqual(pipeline.refresh(changed: "files").map(\.item.title), before)
        XCTAssertEqual(pipeline.selectedIndex, 3)
        XCTAssertEqual(apps.asked, askedApps, "the provider that did not change is not asked again")

        // A file appears that outranks everything: it lands below the selection, never above.
        files.names.append("Sa")
        var rows = pipeline.refresh(changed: "files").map(\.item.title)
        XCTAssertEqual(Array(rows.prefix(4)), Array(before.prefix(4)), "the selected row and the rows above it did not move")
        XCTAssertEqual(rows[4], "Sa", "the new best match comes right below the selection")
        XCTAssertEqual(pipeline.results[pipeline.selectedIndex].item.title, chosen)
        XCTAssertEqual(Set(rows).count, rows.count)

        // An item ABOVE the selection is deleted: it goes, and the selection follows its item up one row.
        let gone = before[1]
        let owner = pipeline.results[1].item.id.provider
        (owner == "apps" ? apps : files).names.removeAll { $0 == gone }
        rows = pipeline.refresh(changed: owner).map(\.item.title)
        XCTAssertFalse(rows.contains(gone))
        XCTAssertEqual(pipeline.selectedIndex, 2)
        XCTAssertEqual(rows[2], chosen)

        // The SELECTED item itself is deleted: the selection stays on that position.
        let chosenOwner = pipeline.results[2].item.id.provider
        (chosenOwner == "apps" ? apps : files).names.removeAll { $0 == chosen }
        rows = pipeline.refresh(changed: chosenOwner).map(\.item.title)
        XCTAssertFalse(rows.contains(chosen))
        XCTAssertEqual(pipeline.selectedIndex, 2)
        XCTAssertEqual(Array(rows.prefix(2)), [before[0], before[2]])

        // The next keystroke ranks everything afresh.
        XCTAssertEqual(pipeline.setQuery("sa").first { $0.item.kind == .file }?.item.title, "Sa")
        XCTAssertEqual(pipeline.selectedIndex, 0)
        // An unknown provider id changes nothing.
        XCTAssertEqual(pipeline.refresh(changed: "nobody").count, pipeline.results.count)
    }

    func testRefreshKeepsStreamedRowsAndRowsBeyondTheTopFifty() async {
        // 60 names tie; the user scrolled to the last visible one (row 49). An unrelated change in the
        // same provider must not drop the rows above, and a streamed row above the selection stays.
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: (0..<60).map { String(format: "C%02d", $0) })
        let slow = FakeStreamProvider(id: "slow")
        let pipeline = QueryPipeline(providers: [apps, slow])
        let arrived = expectation(description: "merged")
        pipeline.onAsyncUpdate = { _ in arrived.fulfill() }
        _ = pipeline.setQuery("c")
        pipeline.selectedIndex = 0
        slow.continuations["c"]!.yield([slow.row("c-late", score: 9000)])
        await fulfillment(of: [arrived], timeout: 5)
        XCTAssertEqual(pipeline.results[1].item.title, "c-late")
        pipeline.selectedIndex = 30
        let before = pipeline.results.map(\.item.title)
        XCTAssertEqual(pipeline.refresh(changed: "slow").map(\.item.title), before, "a stream-only provider has nothing synchronous to say")
        XCTAssertEqual(pipeline.refresh(changed: "apps").map(\.item.title), before)
        XCTAssertEqual(pipeline.selectedIndex, 30)
        pipeline.cancelStreams()
    }

    // MARK: Keywords

    func testTwoProvidersClaimingOneExclusiveKeywordAreReported() {
        var router = QueryRouter()
        router.register(provider: "web", keywords: [ProviderKeyword(prefix: "w", requiresSpace: true)])
        router.register(provider: "weather", keywords: [ProviderKeyword(prefix: "W", requiresSpace: true),
                                                         ProviderKeyword(prefix: "wx", requiresSpace: true)])
        router.register(provider: "clip", keywords: [ProviderKeyword(prefix: "w", requiresSpace: true, exclusive: false)])
        XCTAssertEqual(router.conflicts.count, 1)
        XCTAssertTrue(router.conflicts[0].contains("web") && router.conflicts[0].contains("weather"))
        XCTAssertEqual(router.resolve("w cats").exclusive?.provider, "web", "the provider registered first keeps it")
        XCTAssertEqual(router.resolve("wx cats").exclusive?.provider, "weather")
        XCTAssertNil(router.resolve("cats").exclusive)

        let a = FakeIndexProvider(id: "a", kind: .webSearch, config: .apps, names: ["x"])
        let b = FakeIndexProvider(id: "b", kind: .webSearch, config: .apps, names: ["x"])
        a.keywords = [ProviderKeyword(prefix: "/", requiresSpace: false)]
        b.keywords = [ProviderKeyword(prefix: "/", requiresSpace: false)]
        XCTAssertEqual(QueryPipeline(providers: [a, b]).keywordConflicts.count, 1)
    }

    func testBrowseQueryIsTheAgreedFormBetweenActionsAndFiles() {
        XCTAssertEqual(BrowseQuery.text(forFolder: "/Users/someone/Documents/Plans", home: "/Users/someone"), "~/Documents/Plans/")
        XCTAssertEqual(BrowseQuery.text(forFolder: "/Users/someone", home: "/Users/someone"), "~/")
        XCTAssertEqual(BrowseQuery.text(forFolder: "/Volumes/Disk/Folder/", home: "/Users/someone"), "/Volumes/Disk/Folder/")
        XCTAssertEqual(BrowseQuery.keywords.map(\.prefix), ["~/", "/"])
        XCTAssertTrue(BrowseQuery.keywords.allSatisfy { $0.exclusive && !$0.requiresSpace })
        // What MonocleFiles gets back out of a routed query.
        var router = QueryRouter()
        router.register(provider: "apps", keywords: [])
        router.register(provider: "files", keywords: BrowseQuery.keywords)
        let route = router.resolve("~/Documents/Plans/bud")
        XCTAssertEqual(route.routes.map(\.provider), ["files"])
        let parsed = BrowseQuery.parse(route.routes[0].query, home: "/Users/someone")
        XCTAssertEqual(parsed?.folder, "/Users/someone/Documents/Plans")
        XCTAssertEqual(parsed?.filter, "bud")
        let root = BrowseQuery.parse(router.resolve("/Volumes/Disk/").routes[0].query, home: "/Users/someone")
        XCTAssertEqual(root?.folder, "/Volumes/Disk")
        XCTAssertEqual(root?.filter, "")
        XCTAssertEqual(BrowseQuery.parse(router.resolve("~/re").routes[0].query, home: "/Users/someone")?.folder, "/Users/someone")
        XCTAssertNil(BrowseQuery.parse(Query(raw: "report"), home: "/Users/someone"))
    }

    // MARK: Skeletons of the other modules hold up against the interfaces

    @MainActor final class Rates: CurrencyRateSource {
        func rate(from: String, to: String) -> Double? { from == "EUR" && to == "USD" ? 1.25 : nil }
        var ratesDate: Date? { Date(timeIntervalSince1970: 0) }
        var knownCurrencies: [String] { ["EUR", "USD"] }
    }
    @MainActor final class Calc: Provider {
        let id: ProviderID = "calc"
        let registrar: ModuleRegistrar
        init(registrar: ModuleRegistrar) { self.registrar = registrar }
        var keywords: [ProviderKeyword] { [ProviderKeyword(prefix: "=", requiresSpace: false)] }
        func query(_ query: Query, into results: inout [Candidate]) {
            var answer: String?
            if query.text == "2+2" { answer = "4" }
            if query.text == "10 eur in usd", let r = registrar.service(CurrencyRateSource.self)?.rate(from: "EUR", to: "USD") {
                answer = "\(10 * r) USD"
            }
            guard let answer else { return }
            results.append(Candidate(item: Item(id: ItemID(provider: id, key: "answer"), kind: .calculation, title: answer,
                                                subtitle: query.text, icon: .symbol("equal"), payload: .text(answer)),
                                     score: 0, pin: PinLevel.answer))
        }
    }
    @MainActor final class Clip: Provider {
        let id: ProviderID = "clipboard"
        var entries = ["hello world", "second entry"]
        var keywords: [ProviderKeyword] { [ProviderKeyword(prefix: "clip", requiresSpace: true, exclusive: false)] }
        func query(_ query: Query, into results: inout [Candidate]) {
            guard query.keyword != nil else { return }
            for (n, e) in entries.enumerated() where query.text.isEmpty || e.contains(query.text) {
                results.append(Candidate(item: Item(id: ItemID(provider: id, key: "\(n)"), kind: .clipboard, title: e, payload: .text(e)),
                                         score: 0, tieBreak: Int32(entries.count - n)))
            }
        }
    }

    func testSkeletonsOfTheOtherModulesHoldUp() {
        let storage = TemporaryStorage.make("probe")
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        registrar.add(provider: FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: fixtureApps))
        registrar.add(provider: Calc(registrar: registrar))
        registrar.provide(CurrencyRateSource.self, Rates())  // registered after Calc: looked up at query time
        let web = Web()
        registrar.add(provider: web)
        registrar.add(provider: Clip())
        registrar.add(actions: ClosureActionProvider { item, _ in
            [Action(id: "copyResult", title: "Copy Result", isDefault: true) { ctx in
                ctx.host.copyToPasteboard(item.payload.text ?? ""); return .dismiss
            }]
        }, for: [.calculation, .clipboard])
        registrar.add(actions: ClosureActionProvider { item, _ in
            guard let url = item.payload.url else { return [] }
            return [Action(id: "openURL", title: "Open in Browser", isDefault: true) { ctx in ctx.host.openURL(url); return .dismiss }]
        }, for: [.webSearch])
        // AI hand-off on anything, built from the typed text (recorded, never opened). Registered for
        // all kinds and above everyone: it still never becomes what Return runs.
        registrar.actions.registerForAllKinds(ClosureActionProvider { _, _ in
            [Action(id: "askAssistant", title: "Ask Assistant") { ctx in
                var c = URLComponents(string: "assistant-fixture://new")!
                c.queryItems = [URLQueryItem(name: "q", value: ctx.query)]
                ctx.host.openURL(c.url!)
                return .dismiss
            }]
        }, priority: 99)
        let pipeline = QueryPipeline(providers: registrar.providers)
        let host = RecordingActionHost()

        // Calc: same frame, with and without the prefix, pinned above text matches.
        XCTAssertEqual(pipeline.setQuery("=2+2").map(\.item.title), ["4"])
        XCTAssertEqual(pipeline.setQuery("= 2+2 ").map(\.item.title), ["4"], "whitespace around the expression is not the provider's problem")
        XCTAssertEqual(pipeline.setQuery("2+2").first?.item.title, "4")
        XCTAssertEqual(pipeline.setQuery("=10 eur in usd").first?.item.title, "12.5 USD")
        let calcRow = pipeline.setQuery("=2+2")[0].item
        XCTAssertEqual(registrar.actions.defaultAction(for: calcRow, query: "=2+2", host: host)?.id, "copyResult")
        _ = registrar.actions.defaultAction(for: calcRow, query: "=2+2", host: host)!.perform(ActionContext(item: calcRow, query: "=2+2", host: host))

        // Web search: keyword route, fallback row at the bottom, table edited at run time.
        let w = pipeline.setQuery("w cats and dogs")
        XCTAssertEqual(w.count, 1)
        XCTAssertEqual(w[0].item.payload.url?.absoluteString, "https://example.invalid/wiki?search=cats%20and%20dogs")
        XCTAssertEqual(pipeline.setQuery("ch").last?.item.title, "Search the web for ch")
        XCTAssertEqual(pipeline.setQuery("ch").first?.item.title, "Chess")
        web.table["g"] = "https://example.invalid/g?q="
        XCTAssertEqual(pipeline.setQuery("g x").map(\.item.id.key), ["fallback"], "not routed until keywords are reloaded")
        pipeline.reloadKeywords()   // what the app does on host.keywordsDidChange
        XCTAssertEqual(pipeline.setQuery("g x").map(\.item.id.key), ["g"])
        _ = registrar.actions.defaultAction(for: w[0].item, query: "w cats and dogs", host: host)!
            .perform(ActionContext(item: w[0].item, query: "w cats and dogs", host: host))

        // Clipboard: non-exclusive keyword, recency through tieBreak.
        let clip = pipeline.setQuery("clip ")
        XCTAssertEqual(clip.filter { $0.item.kind == .clipboard }.map(\.item.title), ["hello world", "second entry"])

        // AI: the typed text reaches the action.
        let ask = registrar.actions.actions(for: calcRow, query: "explain 2+2", host: host).first { $0.id == "askAssistant" }!
        _ = ask.perform(ActionContext(item: calcRow, query: "explain 2+2", host: host))
        XCTAssertEqual(host.effects, [.copy("4"),
                                      .openURL(URL(string: "https://example.invalid/wiki?search=cats%20and%20dogs")!),
                                      .openURL(URL(string: "assistant-fixture://new?q=explain%202+2")!)])
    }

    /// A kind a module minted takes the rank the module asked for.
    func testAModuleKindTakesItsRank() {
        let notes = FakeIndexProvider(id: "notes", kind: "note", config: .apps, names: ["Plan"])
        let files = FakeIndexProvider(id: "files", kind: .file, config: .apps, names: ["Plan"])
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: ["Plan"])
        let pipeline = QueryPipeline(providers: [files, notes, apps])
        XCTAssertEqual(pipeline.setQuery("plan").map(\.item.kind), [.app, "note", .file], "an unranked kind sits at 10")
        pipeline.kindRank["note"] = -1   // what the app does with registrar.kindRanks
        XCTAssertEqual(pipeline.setQuery("plan").map(\.item.kind), ["note", .app, .file])
    }
}
