import XCTest
@testable import MonocleCore

/// The user's example, end to end through the pipeline: type "ch", Chess is
/// first, keep picking Google Chrome, and "ch" comes to mean Chrome.
@MainActor
final class RankerHookTests: XCTestCase {
    func testChLearnsGoogleChromeAfterRepeatedPicks() {
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: fixtureApps)
        let ranker = LearningDouble()
        let pipeline = QueryPipeline(providers: [apps], ranker: ranker)
        let when = Date(timeIntervalSince1970: 1_800_000_000)

        var rows = pipeline.setQuery("ch")
        XCTAssertEqual(Array(rows.prefix(2).map(\.item.title)), ["Chess", "Google Chrome"])

        // First pick: arrow down to Chrome, Return.
        pipeline.recordPick(item: rows[1].item, position: 1, actionID: .open, queryText: "ch", date: when)
        XCTAssertEqual(ranker.events.count, 1)
        XCTAssertEqual(ranker.events[0], PickEvent(query: "ch", item: rows[1].item, position: 1,
                                                   topItemID: ItemID(provider: "apps", key: "Chess"),
                                                   actionID: .open, date: when))
        rows = pipeline.setQuery("ch")
        XCTAssertEqual(rows.first?.item.title, "Chess", "one pick is only a boost in this double")
        XCTAssertGreaterThan(rows[1].score, 0)

        // Second pick running: now an override.
        pipeline.recordPick(item: rows[1].item, position: 1, actionID: .open, queryText: "ch", date: when)
        rows = pipeline.setQuery("ch")
        XCTAssertEqual(Array(rows.prefix(2).map(\.item.title)), ["Google Chrome", "Chess"])
        XCTAssertEqual(rows[0].pin, PinLevel.learned)
        // Other queries are untouched.
        XCTAssertEqual(pipeline.setQuery("che").first?.item.title, "Chess")

        // Forget undoes it.
        XCTAssertTrue(ranker.hasMemory(of: rows[0].item.id, query: "ch"))
        ranker.forget(itemID: rows[0].item.id, query: "ch")
        XCTAssertEqual(pipeline.setQuery("ch").first?.item.title, "Chess")
    }

    func testALearnedItemOutsideTheTopFiftyIsBroughtBack() {
        // Sixty names that beat "Zed Catalog" for the query "c": it is cut off by top-K.
        let names = (0..<60).map { "C\($0)" } + ["Zed Catalog"]
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: names)
        let ranker = LearningDouble()
        let pipeline = QueryPipeline(providers: [apps], ranker: ranker)
        XCTAssertFalse(pipeline.setQuery("c").contains { $0.item.title == "Zed Catalog" })

        let target = apps.makeItem("Zed Catalog")
        ranker.picks["c"] = [target.id: 2]
        let rows = pipeline.setQuery("c")
        XCTAssertEqual(rows.first?.item, target)
        XCTAssertEqual(rows.count, 50)
        XCTAssertEqual(Set(rows.map(\.item.id)).count, 50)

        // Brought back with its REAL text score (36 for a word start), not 0, so a boost adds to the right number.
        XCTAssertEqual(rows[0].score, 36 + 2)

        // An item that does not match the text is not brought back, whatever the ranker remembers:
        // a pick can only have been made on a row that matched.
        ranker.picks["q"] = [target.id: 2]
        XCTAssertEqual(pipeline.setQuery("q").map(\.item), [])

        // A remembered item that no longer exists is dropped without a trace.
        ranker.picks["c"] = [ItemID(provider: "apps", key: "Uninstalled"): 2, ItemID(provider: "gone", key: "x"): 2]
        XCTAssertFalse(pipeline.setQuery("c").contains { $0.item.title == "Uninstalled" })
        XCTAssertEqual(pipeline.results.count, 50)
    }

    func testLateRowsGoThroughTheRankerToo() async {
        let slow = FakeStreamProvider(id: "slow")
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: ["Chess"])
        let ranker = LearningDouble()
        let pipeline = QueryPipeline(providers: [apps, slow], ranker: ranker)
        let late = slow.row("chapter.txt", score: 1)
        ranker.picks["ch"] = [late.item.id: 2]
        let arrived = expectation(description: "merged")
        pipeline.onAsyncUpdate = { _ in arrived.fulfill() }
        _ = pipeline.setQuery("ch")
        slow.continuations["ch"]!.yield([late])
        await fulfillment(of: [arrived], timeout: 5)
        // Pinned by the ranker, but the row the user is on (row 0) still does not move.
        XCTAssertEqual(pipeline.results.map(\.item.title), ["Chess", "chapter.txt"])
        XCTAssertEqual(pipeline.results[1].pin, PinLevel.learned)
        pipeline.cancelStreams()
    }
}
