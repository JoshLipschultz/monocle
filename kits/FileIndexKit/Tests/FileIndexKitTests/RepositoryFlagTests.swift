import Foundation
import XCTest
@testable import FileIndexKit

/// The repository flag (design/WAVE6.md, dev-projects): a folder that holds a ".git" folder or
/// file is flagged while it is listed, with nothing read inside ".git", and the flag is kept in
/// the snapshot and follows the folder's events.
final class RepositoryFlagTests: XCTestCase {
    private typealias Rig = FileIndexTests.Rig

    private func isRepository(_ rig: Rig, _ rel: String) -> Bool {
        rig.index.withView { view in view.entryID(forPath: rig.tmp.p(rel)).map(view.isRepository) ?? false }
    }

    func testCrawlFlagsFoldersWithAGitFolderOrFileAndNothingElse() {
        let t = TempDir("repo")
        t.file("a/.git/HEAD", "ref: refs/heads/main\n")
        t.file("a/README.md")
        t.file("b/notes.txt")
        t.file("w/.git", "gitdir: /elsewhere/.git/worktrees/w\n")   // a worktree's .git is a file
        t.file("deep/er/r/.git/HEAD")
        let rig = Rig(tmp: t)
        XCTAssertTrue(isRepository(rig, "a"))
        XCTAssertFalse(isRepository(rig, "b"))
        XCTAssertTrue(isRepository(rig, "w"), "a .git file flags too")
        XCTAssertTrue(isRepository(rig, "deep/er/r"), "found by the crawl of a new subtree")
        XCTAssertFalse(isRepository(rig, "deep/er"))
        XCTAssertFalse(isRepository(rig, "a/README.md"))
        XCTAssertFalse(rig.paths.contains { $0.contains(".git") }, ".git itself is still not indexed")
        rig.finish()
    }

    func testTheIndexedFolderItselfCanBeARepository() {
        let t = TempDir("repo")
        t.file(".git/HEAD")
        t.file("Sources/main.swift")
        let rig = Rig(tmp: t)
        XCTAssertTrue(rig.index.withView { v in v.roots.first.map(v.isRepository) ?? false })
        rig.finish()
    }

    func testFTSStrategyFlagsLikeTheBulkOne() {
        let t = TempDir("repo")
        t.file("a/.git/HEAD")
        t.file("b/x")
        t.file(".git/HEAD")
        for strategy in CrawlStrategy.allCases {
            let result = Crawler.crawl(root: t.path, strategy: strategy)
            let flagged = (0..<result.count).filter(result.isRepository).map(result.name(of:))
            XCTAssertEqual(flagged, ["a"], "\(strategy)")
            XCTAssertTrue(result.topIsRepository, "\(strategy)")
        }
    }

    func testFlagSurvivesSnapshotSaveAndLoad() throws {
        let t = TempDir("repo")
        t.file("a/.git/HEAD")
        t.file("b/x")
        let storage = InMemorySnapshotStorage()
        let first = Rig(tmp: t, storage: storage)
        first.index.saveSnapshot()
        first.finish()
        let (table, _) = try SnapshotCodec.decode(XCTUnwrap(storage.load()))
        XCTAssertEqual(table.flags.filter { $0 != 0 }.count, 1)
        // Relaunch from the snapshot, without an event source (so nothing replays a change).
        let second = Rig(tmp: t, storage: storage, useSource: false)
        XCTAssertTrue(isRepository(second, "a"))
        XCTAssertFalse(isRepository(second, "b"))
        second.finish()
    }

    func testAVersionOneSnapshotIsRejectedSoTheIndexCrawls() throws {
        let t = TempDir("repo")
        t.file("a/.git/HEAD")
        let storage = InMemorySnapshotStorage()
        let rig = Rig(tmp: t, storage: storage)
        rig.index.saveSnapshot()
        rig.finish()
        var data = try XCTUnwrap(storage.load())
        data.replaceSubrange(8..<12, with: withUnsafeBytes(of: UInt32(1).littleEndian) { Data($0) })
        XCTAssertThrowsError(try SnapshotCodec.decode(data)) { XCTAssertEqual($0 as? SnapshotError, .unsupportedVersion(1)) }
    }

    func testAFlagOnAFileIsRejectedAsCorrupt() throws {
        var table = EntryTable()
        let root = Array("/r".utf8).withUnsafeBufferPointer {
            table.insert(name: $0, parent: noEntry, kind: EntryKind.folder.rawValue, mtime: 0, size: 0)
        }
        _ = Array("f".utf8).withUnsafeBufferPointer {
            table.insert(name: $0, parent: root, kind: EntryKind.file.rawValue, mtime: 0, size: 0, flags: EntryFlags.repository)
        }
        let meta = SnapshotMeta(savedAt: 0, roots: [RootMeta(configuredPath: "/r", canonicalPath: "/r", entryID: root,
                                                             rulesFingerprint: 0, scanComplete: true, unreadableDirectoryCount: 0)])
        let data = try SnapshotCodec.encode(table: table, meta: meta)
        XCTAssertThrowsError(try SnapshotCodec.decode(data)) { XCTAssertEqual($0 as? SnapshotError, .corruptEntries("flags")) }
    }

    func testCreatingAndRemovingGitThroughEventsUpdatesTheFlag() {
        let t = TempDir("repo")
        t.file("a/.git/HEAD")
        t.file("b/x")
        let rig = Rig(tmp: t)
        XCTAssertTrue(isRepository(rig, "a"))
        let a = rig.id("a")!

        // rm -rf a/.git: the events name the files inside and .git itself.
        rig.tmp.remove("a/.git")
        rig.recorder.clear()
        rig.send([("a/.git/HEAD", .fileRemoved, 0), ("a/.git", .dirRemoved, 0)])
        XCTAssertFalse(isRepository(rig, "a"), "the flag is cleared when a is listed again")
        XCTAssertTrue(rig.recorder.changes.contains(.modified(a)), "the consumer hears that a changed")

        // git init b
        t.file("b/.git/HEAD")
        rig.send([("b/.git", .dirCreated, 0), ("b/.git/HEAD", .fileCreated, 0)])
        XCTAssertTrue(isRepository(rig, "b"))

        // Churn inside .git lists nothing.
        rig.recorder.clear()
        rig.send([("b/.git/index", .fileCreated, 0), ("b/.git/objects/ab/cdef", .fileCreated, 0)])
        XCTAssertEqual(rig.recorder.changes, [])
        rig.finish()
    }

    func testAFlaggedFolderThatIsRemovedLeavesNoFlagForTheIdThatReusesIt() {
        let t = TempDir("repo")
        t.file("a/.git/HEAD")
        let rig = Rig(tmp: t)
        rig.tmp.remove("a")
        rig.send([("a", .dirRemoved, 0)])
        t.file("c/x")
        rig.send([("c", .dirCreated, 0)])
        XCTAssertFalse(isRepository(rig, "c"))
        rig.index.withView { v in v.forEachEntry { XCTAssertFalse(v.isRepository($0)) } }
        rig.finish()
    }
}
