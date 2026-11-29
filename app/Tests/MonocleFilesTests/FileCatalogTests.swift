import XCTest
import MonocleCore
@testable import MonocleFiles

/// The in-memory catalogue on its own: plain operations in, paths and matches out.
final class FileCatalogTests: XCTestCase {
    private let none = FileCatalog.none

    private func sample() -> FileCatalog {
        var c = FileCatalog()
        c.apply(.add(entry: 0, parent: none, name: "/home/Documents", matchName: "Documents", kind: 1, days: 10))
        c.apply(.add(entry: 1, parent: 0, name: "Plans", matchName: nil, kind: 1, days: 11))
        c.apply(.add(entry: 2, parent: 1, name: "budget.txt", matchName: nil, kind: 0, days: 12))
        c.apply(.add(entry: 3, parent: 0, name: "notes.txt", matchName: nil, kind: 0, days: 13))
        return c
    }

    private func found(_ c: inout FileCatalog, _ text: String) -> [String] {
        var hits: [Hit] = []
        _ = c.search(text, into: &hits)
        return hits.compactMap { c.entry(ofSlot: $0.id) }.compactMap { c.path(of: $0) }
    }

    func testAFrozenTreeCountsWhatWasThereBeforeLaterRemovals() {
        var c = sample()
        let tree = c.tree
        c.apply(.remove(entry: 2))
        c.apply(.remove(entry: 1))
        XCTAssertEqual(tree.subtreeCount([1]), 2, "Plans and budget.txt, as they were when it was frozen")
        XCTAssertEqual(tree.subtreeCount([0, 1]), 4, "a nested top is counted once")
        XCTAssertEqual(c.tree.subtreeCount([1]), 0, "a top that is gone counts nothing")
        XCTAssertEqual(c.tree.subtreeCount([0]), 2)
        XCTAssertEqual(tree.subtreeCount([99]), 0, "an id past the end is not read")
    }

    func testPathsAreBuiltFromParents() {
        var c = sample()
        XCTAssertEqual(c.count, 4)
        XCTAssertEqual(c.path(of: 2), "/home/Documents/Plans/budget.txt")
        XCTAssertEqual(c.folderPath(of: 2), "/home/Documents/Plans")
        XCTAssertEqual(c.path(of: 0), "/home/Documents")
        XCTAssertEqual(c.folderPath(of: 0), "/home")
        XCTAssertEqual(c.displayName(of: 0), "Documents")
        XCTAssertEqual(c.entry(forPath: "/home/Documents/Plans/budget.txt"), 2)
        XCTAssertEqual(c.entry(forPath: "/home/Documents/Plans/"), 1)
        XCTAssertEqual(c.entry(forPath: "/home/Documents"), 0)
        XCTAssertNil(c.entry(forPath: "/home/Documents/Plans/nothing"))
        XCTAssertNil(c.entry(forPath: "/home/Documentsx"))
        XCTAssertEqual(found(&c, "budget"), ["/home/Documents/Plans/budget.txt"])
        XCTAssertEqual(found(&c, "documents"), ["/home/Documents"], "a root folder is found by its name, not by its path")
        XCTAssertEqual(found(&c, "home"), [])
    }

    func testRenamingAFolderMovesEverythingInsideWithOneOperation() {
        var c = sample()
        XCTAssertTrue(c.apply(.rename(entry: 1, parent: 0, name: "Archive", matchName: nil)))
        XCTAssertEqual(c.path(of: 2), "/home/Documents/Archive/budget.txt")
        XCTAssertEqual(c.entry(forPath: "/home/Documents/Archive/budget.txt"), 2)
        XCTAssertNil(c.entry(forPath: "/home/Documents/Plans/budget.txt"))
        XCTAssertEqual(found(&c, "plans"), [])
        XCTAssertEqual(found(&c, "archive"), ["/home/Documents/Archive"])
    }

    func testMoveIntoAFolderThatIsAddedLaterInTheBatch() {
        var c = sample()
        // The kit may report the move before the folder it goes into.
        c.apply(.rename(entry: 3, parent: 7, name: "notes.txt", matchName: nil))
        XCTAssertNil(c.path(of: 3), "no path, and no trap, while the new folder is unknown")
        XCTAssertNil(c.entry(forPath: "/home/Documents/notes.txt"))
        c.apply(.add(entry: 7, parent: 0, name: "New Folder", matchName: nil, kind: 1, days: 14))
        XCTAssertEqual(c.path(of: 3), "/home/Documents/New Folder/notes.txt")
        XCTAssertEqual(c.entry(forPath: "/home/Documents/New Folder/notes.txt"), 3)
        var inside: [UInt32] = []
        c.forEachChild(of: 7) { inside.append($0) }
        XCTAssertEqual(inside, [3])
    }

    func testRemovalInEitherOrderAndReuseOfIds() {
        var c = sample()
        // Folder first, then what was inside it.
        c.apply(.remove(entry: 1))
        XCTAssertNil(c.path(of: 2), "an entry under a folder that is gone has no path")
        c.apply(.remove(entry: 2))
        XCTAssertEqual(c.count, 2)
        XCTAssertFalse(c.apply(.remove(entry: 2)), "removing twice changes nothing")
        // The ids come back for other entries; nothing of the old ones shows through.
        c.apply(.add(entry: 2, parent: 0, name: "Photos", matchName: nil, kind: 1, days: 1))
        c.apply(.add(entry: 1, parent: 2, name: "beach.jpg", matchName: nil, kind: 0, days: 2))
        XCTAssertEqual(c.path(of: 1), "/home/Documents/Photos/beach.jpg")
        var top: [String] = []
        c.forEachChild(of: 0) { top.append(c.displayName(of: $0) ?? "?") }
        XCTAssertEqual(top.sorted(), ["Photos", "notes.txt"])
        XCTAssertEqual(found(&c, "budget"), [])
        // Children first, then the folder.
        c.apply(.remove(entry: 1))
        c.apply(.remove(entry: 2))
        top = []
        c.forEachChild(of: 0) { top.append(c.displayName(of: $0) ?? "?") }
        XCTAssertEqual(top, ["notes.txt"])
        // A root goes too.
        c.apply(.remove(entry: 3))
        c.apply(.remove(entry: 0))
        XCTAssertEqual(c.count, 0)
        XCTAssertEqual(c.roots, [])
        XCTAssertNil(c.entry(forPath: "/home/Documents"))
    }

    func testModifiedDateIsTheEnginePriority() {
        var c = sample()
        XCTAssertEqual(c.days(of: 3), 13)
        XCTAssertFalse(c.apply(.modify(entry: 3, days: 13)), "the same day is not a change worth a redraw")
        XCTAssertTrue(c.apply(.modify(entry: 3, days: 20)))
        XCTAssertEqual(c.days(of: 3), 20)
        XCTAssertFalse(c.apply(.modify(entry: 99, days: 1)))
    }

    func testChurnKeepsSiblingListsConsistent() {
        var c = FileCatalog()
        c.apply(.add(entry: 0, parent: none, name: "/r", matchName: "r", kind: 1, days: 0))
        var live = Set<UInt32>()
        var generator = SystemRandomNumberGenerator()
        for step in 0..<4_000 {
            let entry = UInt32.random(in: 1...60, using: &generator)
            if live.contains(entry) {
                if step % 3 == 0 {
                    c.apply(.rename(entry: entry, parent: 0, name: "n\(entry)-\(step)", matchName: nil))
                } else {
                    c.apply(.remove(entry: entry))
                    live.remove(entry)
                }
            } else {
                c.apply(.add(entry: entry, parent: 0, name: "n\(entry)", matchName: nil, kind: 0, days: 0))
                live.insert(entry)
            }
            if step % 97 == 0 {
                var seen = Set<UInt32>()
                c.forEachChild(of: 0) { seen.insert($0) }
                XCTAssertEqual(seen, live)
                XCTAssertEqual(c.count, live.count + 1)
            }
        }
    }

    func testMatchNameForTheEngine() {
        XCTAssertNil(IndexBridge.matchName("report.txt", isRoot: false))
        XCTAssertEqual(IndexBridge.matchName("/home/Documents", isRoot: true), "Documents")
        let decomposed = "cafe\u{301}.txt"
        XCTAssertEqual(IndexBridge.matchName(decomposed, isRoot: false).map { Array($0.utf8) }, Array("caf\u{e9}.txt".utf8),
                       "a decomposed name is matched in the composed form a keyboard types")
        XCTAssertNil(IndexBridge.matchName("caf\u{e9}.txt", isRoot: false))
    }
}
