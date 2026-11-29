import XCTest
import LearningKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleLearning

/// Wave 6 merge (SPEC 24): a developer project's row ("projects:<path>") takes over from the
/// folder row file search listed before ("files:<path>"), and what was learned for the folder
/// counts for the project until the project has memory of its own.
@MainActor
final class ProjectLearningAliasTests: XCTestCase {
    private var storage: StorageRoot!

    override func setUp() async throws { storage = TemporaryStorage.make("monocle-learning-projects") }
    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    private let path = "/fixture/dev/api"
    private var folder: Item { Item(id: ItemID(provider: "files", key: path), kind: .folder, title: "api") }
    private var project: Item { Item(id: ItemID(provider: "projects", key: path), kind: .project, title: "api") }
    private var other: Item { Item(id: ItemID(provider: "projects", key: "/fixture/dev/apiary"), kind: .project, title: "apiary") }

    private func ranker() -> (LearnedRanker, TestClock) {
        let clock = TestClock()
        let r = LearnedRanker(storage: storage, clock: clock, scheduler: ManualScheduler())
        r.load()
        return (r, clock)
    }

    private func pick(_ item: Item, _ query: String, _ r: LearnedRanker, _ clock: TestClock) {
        r.recordPick(PickEvent(query: query, item: item, position: 1, topItemID: nil, actionID: .open, date: clock.now()))
        clock.advance(seconds: 5)
    }

    private func reranked(_ r: LearnedRanker, _ text: String, _ items: [Item]) -> [MonocleCore.Candidate] {
        var rows = items.map { MonocleCore.Candidate(item: $0, score: 100) }
        r.rerank(query: Query(raw: text), candidates: &rows)
        return rows
    }

    func testTheFoldersPicksLiftTheProjectRow() {
        let (r, clock) = ranker()
        pick(folder, "api", r, clock)
        pick(folder, "api", r, clock)
        let rows = reranked(r, "api", [other, project])
        XCTAssertGreaterThan(rows[1].score, rows[0].score, "the folder's picks count for its project row")
        XCTAssertEqual(rows[1].pin, PinLevel.learned, "picked twice running under exactly this text")
        XCTAssertEqual(rows[0].score, 100, "another project is not lifted")
        XCTAssertTrue(r.hasMemory(of: project, query: "api"), "so Forget is offered on the project row")
    }

    func testForgetOnTheProjectRowForgetsTheFoldersPick() {
        let (r, clock) = ranker()
        pick(folder, "api", r, clock)
        r.forget(itemID: project.id, query: "api")
        XCTAssertFalse(r.hasMemory(of: project, query: "api"))
        XCTAssertFalse(r.hasMemory(of: folder, query: "api"), "one memory, forgotten from either row")
        XCTAssertEqual(reranked(r, "api", [project])[0].pin, PinLevel.none)
    }

    func testAProjectWithMemoryOfItsOwnUsesItsOwn() {
        let (r, clock) = ranker()
        pick(folder, "api", r, clock)
        pick(folder, "api", r, clock)
        pick(project, "zz", r, clock)
        XCTAssertNotEqual(reranked(r, "api", [project])[0].pin, PinLevel.learned,
                          "once the project row has a history of its own the folder's is not merged in")
        XCTAssertEqual(r.recentItemIDs(limit: 1), [project.id], "its own pick, so recent items show the project")
        // The folder's use is still there below it: the recent items show it as the project
        // (FilesProvider.recentItem), and the pipeline keeps the newer of the two.
        XCTAssertEqual(r.recentItemIDs(limit: 8), [project.id, folder.id])
    }

    func testTheFoldersUseMakesTheProjectRecentAndRemoveFromRecentsForgetsBoth() {
        let (r, clock) = ranker()
        pick(folder, "api", r, clock)
        XCTAssertTrue(r.isRecent(project.id), "the recent items show the folder's use as the project")
        XCTAssertFalse(r.isRecent(other.id))
        pick(project, "zz", r, clock)
        r.forgetUse(of: project.id)
        XCTAssertEqual(r.recentItemIDs(limit: 8), [], "neither row's use is left")
        XCTAssertFalse(r.isRecent(project.id))
        XCTAssertTrue(r.hasMemory(of: folder, query: "api"), "what was typed to find it stays")
    }

    func testOnlyProjectRowsLookAtTheFolder() {
        let (r, clock) = ranker()
        pick(folder, "api", r, clock)
        let app = Item(id: ItemID(provider: "apps", key: path), kind: .app, title: "api")
        XCTAssertEqual(reranked(r, "api", [app])[0].score, 100, "an app with the same key is not the folder")
    }
}
