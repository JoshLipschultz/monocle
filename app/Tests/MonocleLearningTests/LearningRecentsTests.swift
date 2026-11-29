import XCTest
import LearningKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleLearning

/// The ranker's side of the recent items on the empty field (SPEC 24): which items were used
/// last, from the use it already keeps.
@MainActor
final class LearningRecentsTests: XCTestCase {
    private var storage: StorageRoot!

    override func setUp() async throws { storage = TemporaryStorage.make("monocle-learning-recents") }
    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    func testTheLastUsedComeFirstAndThePipelineGivesTheirRows() {
        let rig = Rig(storage: storage)
        rig.pick("Safari", for: "sa")
        rig.clock.advance(seconds: 60)
        rig.pick("Budget.xlsx", for: "bud")
        rig.clock.advance(seconds: 60)
        rig.pick("Chess", for: "ch")
        rig.clock.advance(seconds: 60)
        rig.pick("Safari", for: "saf")
        XCTAssertEqual(rig.ranker.recentItemIDs(limit: 10).map(\.key), ["Safari", "Chess", "Budget.xlsx"], "distinct, newest first")
        XCTAssertEqual(rig.ranker.recentItemIDs(limit: 2).map(\.key), ["Safari", "Chess"])
        // FixtureProvider files are not on disk: the pipeline's check is handed what exists.
        XCTAssertEqual(rig.pipeline.recentItems(limit: 6, fileExists: { _ in true }).map(\.title), ["Safari", "Chess", "Budget.xlsx"])
    }

    func testNothingWhileLearningIsOff() {
        let rig = Rig(storage: storage)
        rig.pick("Safari", for: "sa")
        rig.ranker.isEnabled = false
        XCTAssertTrue(rig.ranker.recentItemIDs(limit: 6).isEmpty)
    }

    func testAPickFromTheRecentItemsCountsAsUseAndTeachesNoText() throws {
        let rig = Rig(storage: storage)
        let safari = try XCTUnwrap(rig.row("Safari", for: "sa")).item
        rig.ranker.recordPick(PickEvent(query: "", item: safari, position: 0, topItemID: nil, actionID: .open,
                                        date: rig.clock.now(), fromRecents: true))
        XCTAssertEqual(rig.ranker.recentItemIDs(limit: 6), [safari.id])
        XCTAssertFalse(rig.ranker.hasMemory(of: safari.id, query: ""))
        XCTAssertTrue(rig.ranker.learnedPicks().isEmpty, "no learned pick, for the empty text or any other")
    }

    func testRemoveFromRecentsForgetsTheUse() throws {
        let rig = Rig(storage: storage)
        let safari = try XCTUnwrap(rig.pick("Safari", for: "sa"))
        let listing = ActionContext(item: safari, query: "", host: rig.host, listing: true)
        let action = try XCTUnwrap(rig.registrar.actions.actions(for: listing).first { $0.id == .forget })
        XCTAssertEqual(action.title, "Remove from Recents")
        XCTAssertFalse(action.countsAsPick)
        XCTAssertEqual(action.perform(ActionContext(item: safari, query: "", host: rig.host)), .keepOpen)
        XCTAssertTrue(rig.ranker.recentItemIDs(limit: 6).isEmpty)
        XCTAssertTrue(rig.ranker.hasMemory(of: safari.id, query: "sa"), "its use goes, the pick for \"sa\" stays")
        XCTAssertFalse(rig.registrar.actions.actions(for: listing).contains { $0.id == .forget })
    }
}
