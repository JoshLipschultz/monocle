import XCTest
@testable import MonocleCore

@MainActor
final class PipelineTests: XCTestCase {
    struct Row: Equatable { var id: String; var score: Int }
    func row(_ id: String, _ score: Int) -> Row { Row(id: id, score: score) }
    let byScore: (Row, Row) -> Bool = { $0.score > $1.score }

    // MARK: Merge rule (pure)

    func testLateRowsNeverMoveWhatIsAtOrAboveTheSelection() {
        let shown = [row("A", 90), row("B", 80), row("C", 70), row("D", 60)]
        let late = [row("Z", 10), row("X", 100), row("Y", 75)]
        // Selection on row 1 (B): A and B are frozen even though X outranks both.
        let merged = MergePolicy.merge(existing: shown, incoming: late, frozenCount: 2, limit: 50, precedes: byScore)
        XCTAssertEqual(merged.map(\.id), ["A", "B", "X", "Y", "C", "D", "Z"])
    }

    func testRowsAlreadyShownKeepTheirRelativeOrder() {
        var rng = SeededRandom(seed: 5)
        for _ in 0..<200 {
            let existing = (0..<rng.below(30)).map { row("e\($0)", 1000 - $0 * 7) }
            let incoming = (0..<rng.below(30)).map { row("n\($0)", rng.below(1200)) }
            let frozen = existing.isEmpty ? 0 : rng.below(existing.count) + 1
            let limit = 10 + rng.below(45)
            let merged = MergePolicy.merge(existing: existing, incoming: incoming, frozenCount: frozen, limit: limit, precedes: byScore)
            XCTAssertEqual(Array(merged.prefix(frozen)), Array(existing.prefix(frozen)), "frozen prefix moved")
            let survivors = merged.filter { $0.id.hasPrefix("e") }
            XCTAssertEqual(survivors, Array(existing.prefix(survivors.count)), "shown rows were reordered or dropped out of order")
            XCTAssertLessThanOrEqual(merged.count, max(limit, frozen))
            XCTAssertEqual(Set(merged.map(\.id)).count, merged.count)
            // Below the frozen part the new rows are in rank order among themselves.
            let news = merged.filter { $0.id.hasPrefix("n") }.map(\.score)
            XCTAssertEqual(news, news.sorted(by: >))
        }
    }

    func testLimitDropsFromTheEndButNeverTheFrozenRows() {
        let shown = (0..<6).map { row("e\($0)", 100 - $0) }
        let merged = MergePolicy.merge(existing: shown, incoming: [row("n", 500)], frozenCount: 6, limit: 4, precedes: byScore)
        XCTAssertEqual(merged.map(\.id), ["e0", "e1", "e2", "e3", "e4", "e5"])
        let merged2 = MergePolicy.merge(existing: shown, incoming: [row("n", 500)], frozenCount: 1, limit: 4, precedes: byScore)
        XCTAssertEqual(merged2.map(\.id), ["e0", "n", "e1", "e2"])
    }

    // MARK: Pipeline

    func testSyncResultsAreSortedAcrossProvidersWithAppsBeforeFilesOnTies() {
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: ["Notes", "Safari"])
        let files = FakeIndexProvider(id: "files", kind: .file, config: .apps, names: ["Notes", "notes v2.txt"])
        let pipeline = QueryPipeline(providers: [files, apps])
        let rows = pipeline.setQuery("notes")
        XCTAssertEqual(rows.map(\.item.id.description), ["apps:Notes", "files:Notes", "files:notes v2.txt"])
        XCTAssertEqual(rows[0].score, rows[1].score, "same name, same config: only the kind breaks the tie")
        XCTAssertTrue(pipeline.setQuery("").isEmpty)
    }

    func testResultsAreCappedAtFifty() {
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: (0..<80).map { "App \($0)" })
        let files = FakeIndexProvider(id: "files", kind: .file, config: .files, names: (0..<80).map { "app-\($0).txt" })
        let pipeline = QueryPipeline(providers: [apps, files])
        XCTAssertEqual(pipeline.setQuery("ap").count, 50)
    }

    func testLateResultsMergeBelowTheSelectionAndStaleStreamsAreIgnored() async {
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: ["Safari", "Sample", "Sandbox", "Salt"])
        let slow = FakeStreamProvider(id: "slow")
        let pipeline = QueryPipeline(providers: [apps, slow])
        var updates: [[String]] = []
        let arrived = expectation(description: "late batch merged")
        pipeline.onAsyncUpdate = { rows in
            updates.append(rows.map(\.item.title))
            arrived.fulfill()
        }
        _ = pipeline.setQuery("s")
        let staleStream = slow.continuations["s"]!
        let before = pipeline.setQuery("sa").map(\.item.title)
        XCTAssertEqual(before.count, 4)
        pipeline.selectedIndex = 1

        // A batch for the previous query must never show up.
        staleStream.yield([slow.row("STALE", score: 9999)])
        // A late batch for the current query: one row that outranks everything, one weak row, one duplicate id.
        slow.continuations["sa"]!.yield([slow.row("late-best", score: 9000), slow.row("late-weak", score: 1),
                                         slow.row("late-best", score: 5)])
        await fulfillment(of: [arrived], timeout: 5)
        let after = pipeline.results.map(\.item.title)
        XCTAssertEqual(Array(after.prefix(2)), Array(before.prefix(2)), "rows at or above the selection moved")
        XCTAssertEqual(after, [before[0], before[1], "late-best", before[2], before[3], "late-weak"])
        XCTAssertFalse(after.contains("STALE"))
        XCTAssertEqual(updates.count, 1)
        pipeline.cancelStreams()
    }

    // MARK: Keyword routing

    func testKeywordRouting() {
        var router = QueryRouter()
        router.register(provider: "apps", keywords: [])
        router.register(provider: "calc", keywords: [ProviderKeyword(prefix: "=", requiresSpace: false)])
        router.register(provider: "web", keywords: [ProviderKeyword(prefix: "w", requiresSpace: true),
                                                    ProviderKeyword(prefix: "wiki", requiresSpace: true)])
        router.register(provider: "clip", keywords: [ProviderKeyword(prefix: "c", requiresSpace: true, exclusive: false)])

        XCTAssertEqual(router.routes(for: "=2+2"), [.init(provider: "calc", query: Query(raw: "=2+2", text: "2+2", keyword: ProviderKeyword(prefix: "=", requiresSpace: false)))])
        let w = router.routes(for: "W cats")
        XCTAssertEqual(w.map(\.provider), ["web"])
        XCTAssertEqual(w[0].query.text, "cats")
        XCTAssertEqual(router.routes(for: "wiki cats")[0].query.text, "cats", "the longest keyword wins")
        XCTAssertEqual(router.routes(for: "wiki cats")[0].query.keyword?.prefix, "wiki")
        // No space yet: not a keyword, everybody answers the raw text.
        XCTAssertEqual(router.routes(for: "w").map(\.provider), ["apps", "calc", "web", "clip"])
        XCTAssertTrue(router.routes(for: "wcats").allSatisfy { $0.query.keyword == nil && $0.query.text == "wcats" })
        // A non-exclusive keyword: its owner gets the stripped text, the rest the raw text.
        let c = router.routes(for: "c invoice")
        XCTAssertEqual(c.map(\.provider), ["apps", "calc", "web", "clip"])
        XCTAssertEqual(c[3].query.text, "invoice")
        XCTAssertEqual(c[0].query.text, "c invoice")
        XCTAssertEqual(router.routes(for: "").count, 4)
    }

    func testTieBreakOrdersEqualScoresWithinAKindOnly() {
        @MainActor final class Dated: Provider {
            let id: ProviderID = "dated"
            func query(_ query: Query, into results: inout [Candidate]) {
                func row(_ name: String, _ kind: ItemKind, _ score: Int32, _ day: Int32) -> Candidate {
                    Candidate(item: Item(id: ItemID(provider: "dated", key: name), kind: kind, title: name), score: score, tieBreak: day)
                }
                results += [row("old.txt", .file, 50, 100), row("new.txt", .file, 50, 900), row("mid.txt", .file, 50, 500),
                            row("App", .app, 50, 0), row("best.txt", .file, 60, 1), row("zzz-newest-but-worse.txt", .file, 40, 9999)]
            }
        }
        let rows = QueryPipeline(providers: [Dated()]).setQuery("x")
        // Score first, then kind (the app before files whatever their dates), then the newer file.
        XCTAssertEqual(rows.map(\.item.title), ["best.txt", "App", "new.txt", "mid.txt", "old.txt", "zzz-newest-but-worse.txt"])
    }

    func testKeywordsAreReadAgainWhenAProviderSaysTheyChanged() {
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: ["Maps"])
        let web = FakeIndexProvider(id: "web", kind: .webSearch, config: .apps, names: ["maps search"])
        web.keywords = [ProviderKeyword(prefix: "w", requiresSpace: true)]
        let pipeline = QueryPipeline(providers: [apps, web])
        XCTAssertEqual(pipeline.setQuery("w maps").map(\.item.title), ["maps search"])
        XCTAssertEqual(pipeline.setQuery("g maps").map(\.item.title), [], "g is not a keyword yet: nobody matches \"g maps\"")
        // The user edits the keyword table: "w" becomes "g".
        web.keywords = [ProviderKeyword(prefix: "g", requiresSpace: true)]
        pipeline.reloadKeywords()
        XCTAssertEqual(pipeline.setQuery("g maps").map(\.item.title), ["maps search"])
        XCTAssertEqual(web.queries.last?.text, "maps")
        XCTAssertTrue(pipeline.setQuery("w maps").isEmpty)
    }

    func testAnExclusiveKeywordSilencesOtherProviders() {
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: ["Calculator"])
        let calc = FakeIndexProvider(id: "calc", kind: .calculation, config: .apps, names: ["calc row"])
        calc.keywords = [ProviderKeyword(prefix: "=", requiresSpace: false)]
        let pipeline = QueryPipeline(providers: [apps, calc])
        XCTAssertEqual(pipeline.setQuery("=c").map(\.item.title), ["calc row"])
        XCTAssertEqual(calc.queries.last?.text, "c")
        XCTAssertEqual(apps.queries.count, 0)
        XCTAssertEqual(pipeline.setQuery("c").map(\.item.title), ["Calculator", "calc row"])
    }
}
