import XCTest
import LearningKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleLearning

/// A pick is learned for what was typed only when that text plausibly names the item: a fuzzy
/// match on its name. Anything else (a browsed path, unrelated text) counts as a use only.
@MainActor
final class LearningHeuristicTests: XCTestCase {
    private var storage: StorageRoot!
    override func setUp() async throws { storage = TemporaryStorage.make("monocle-learning-heuristic") }
    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    func testWhatCountsAsNamingTheItem() {
        func names(_ t: String, _ title: String) -> Bool { LearnedRanker.fuzzyNames(t, title) }
        XCTAssertTrue(names("ch", "Chess"))
        XCTAssertTrue(names("gc", "Google Chrome"), "initials")
        XCTAssertTrue(names("chrm", "Chrome"), "letters skipped inside the name")
        XCTAssertTrue(names("chrome", "Google Chrome"), "a later word")
        XCTAssertTrue(names("gpt", "ChatGPT"), "a capital after a small letter starts a word")
        XCTAssertTrue(names("dscf", "DSCF0001.JPG"))
        XCTAssertTrue(names("0001", "DSCF0001.JPG"), "digits after letters start a word")
        XCTAssertTrue(names("annual report", "Annual Report 2024.pdf"))
        XCTAssertTrue(names("cafe", "Café Menu.pdf"), "accents do not count")
        XCTAssertTrue(names("SAF", "Safari"), "case does not count")
        XCTAssertFalse(names("desktop", "DSCF0001.JPG"))
        XCTAssertTrue(names("no", "Keynote"), "together inside the name")
        XCTAssertFalse(names("hs", "Chess"), "with gaps, the first letter must start a word")
        XCTAssertFalse(names("xyz", "Xcode"))
        XCTAssertFalse(names("", "Chess"))
        XCTAssertFalse(names("~/", "Chess"))
    }

    func testABrowsedPathIsAUseNotALearnedPick() {
        let rig = Rig(storage: storage)
        let photo = Item(id: ItemID(provider: "files", key: "/fixture/Desktop/DSCF0001.JPG"), kind: .file, title: "DSCF0001.JPG")
        for text in ["~/desktop/", "~/Desktop/DS", "/Users/fixture/Desktop/", "desktop"] {
            rig.ranker.recordPick(PickEvent(query: text, item: photo, position: 0, topItemID: nil, actionID: .open, date: rig.clock.now()))
            XCTAssertFalse(rig.ranker.hasMemory(of: photo.id, query: text), text)
        }
        XCTAssertTrue(rig.ranker.recentItemIDs(limit: 5).contains(photo.id), "the use still counts")
        rig.ranker.recordPick(PickEvent(query: "dscf", item: photo, position: 2, topItemID: nil, actionID: .open, date: rig.clock.now()))
        XCTAssertTrue(rig.ranker.hasMemory(of: photo.id, query: "dscf"), "a text that names it is learned")
    }
}
