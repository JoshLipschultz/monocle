import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleLearning

/// Move to…'s recent destinations (SPEC 24): folders picked under 'monocle.dest', the last one first.
@MainActor
final class RecentPicksTests: XCTestCase {
    private var storage: StorageRoot!

    override func setUp() async throws { storage = TemporaryStorage.make("monocle-recent-picks") }
    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    private func folder(_ name: String) -> Item {
        Item(id: id("files", "/Fixtures/" + name), kind: .folder, title: name, payload: .file(URL(fileURLWithPath: "/Fixtures/" + name)))
    }

    private func pick(_ item: Item, _ rig: Rig, query: String = FileFiling.destinationQuery) {
        rig.ranker.recordPick(PickEvent(query: query, item: item, position: 0, topItemID: nil, actionID: "filing.destination",
                                        date: rig.clock.now()))
        rig.clock.advance(seconds: 30)
    }

    func testTheLastPickedComesFirstWhateverTheCounts() {
        let rig = Rig(storage: storage)
        let x = folder("X"), y = folder("Y"), z = folder("Z")
        pick(x, rig)
        pick(x, rig)
        pick(y, rig)
        XCTAssertEqual(rig.ranker.recentPicks(forQuery: FileFiling.destinationQuery, limit: 8), [y.id, x.id])
        pick(z, rig)
        XCTAssertEqual(rig.ranker.recentPicks(forQuery: FileFiling.destinationQuery, limit: 2), [z.id, y.id], "at most the limit")
    }

    func testOnlyPicksUnderExactlyThatKey() {
        let rig = Rig(storage: storage)
        pick(folder("Typed"), rig, query: "monocle")
        pick(folder("Chosen"), rig)
        XCTAssertEqual(rig.ranker.recentPicks(forQuery: FileFiling.destinationQuery, limit: 8), [folder("Chosen").id])
    }

    func testNothingWhileLearningIsOff() {
        let rig = Rig(storage: storage)
        pick(folder("X"), rig)
        rig.ranker.isEnabled = false
        XCTAssertEqual(rig.ranker.recentPicks(forQuery: FileFiling.destinationQuery, limit: 8), [])
    }
}
