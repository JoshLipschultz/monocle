import Foundation
import XCTest
@testable import FileIndexKit

// Tests added while fixing the adversarial review's findings: the neighbouring cases the
// review's own tests (AdversarialReviewTests.swift) do not cover. Temp directories only.

private func diskPaths(_ root: String, rules: ExclusionRules = .standard) -> Set<String> {
    Crawler.crawl(root: root, rules: rules).relativePaths
}

private typealias Rig = FileIndexTests.Rig

final class ReviewFixTests: XCTestCase {

    // MARK: Folder identity

    /// `rmdir F && mv G F` in one batch: F is another folder now. G's entries keep their ids.
    func testEmptyFolderDeletedAndPopulatedFolderRenamedOverIt() {
        let t = TempDir("fix-over")
        t.dir("F")
        t.file("G/doc.txt")
        t.file("G/sub/deep.txt")
        let rig = Rig(tmp: t)
        let g = rig.id("G")!, doc = rig.id("G/doc.txt")!, deep = rig.id("G/sub/deep.txt")!, f = rig.id("F")!
        let inoF = inode(t.p("F")), inoG = inode(t.p("G"))
        t.remove("F")
        t.move("G", "F")
        rig.recorder.clear()
        rig.send([("F", .dirRemoved, inoF), ("G", .dirRenamed, inoG), ("F", .dirRenamed, inoG)])
        XCTAssertEqual(rig.paths, diskPaths(t.path))
        XCTAssertEqual(rig.paths, ["F", "F/doc.txt", "F/sub", "F/sub/deep.txt"])
        XCTAssertEqual(rig.id("F"), g, "the folder now called F is the one that was G")
        XCTAssertEqual(rig.id("F/doc.txt"), doc)
        XCTAssertEqual(rig.id("F/sub/deep.txt"), deep)
        XCTAssertEqual(rig.recorder.structuralChanges, [.removed(f), .renamed(g, oldName: "G", oldParent: rig.index.id(t.path))])
        rig.finish()
    }

    /// A swap through a temporary name (`A -> tmp, B -> A, tmp -> B`): both folders keep their
    /// ids and their contents; the pairing must be worked out before anything moves.
    func testThreeStepFolderSwapKeepsBothIDs() {
        let t = TempDir("fix-swap3")
        t.file("A/a.txt")
        t.file("B/b.txt")
        let rig = Rig(tmp: t)
        let a = rig.id("A")!, b = rig.id("B")!, fa = rig.id("A/a.txt")!, fb = rig.id("B/b.txt")!
        let inoA = inode(t.p("A")), inoB = inode(t.p("B"))
        t.move("A", "swap-tmp"); t.move("B", "A"); t.move("swap-tmp", "B")
        rig.recorder.clear()
        rig.send([
            ("A", .dirRenamed, inoA), ("swap-tmp", .dirRenamed, inoA),
            ("B", .dirRenamed, inoB), ("A", .dirRenamed, inoB),
            ("swap-tmp", .dirRenamed, inoA), ("B", .dirRenamed, inoA),
        ])
        XCTAssertEqual(rig.paths, ["A", "A/b.txt", "B", "B/a.txt"])
        XCTAssertEqual(rig.id("B"), a)
        XCTAssertEqual(rig.id("A"), b)
        XCTAssertEqual(rig.id("B/a.txt"), fa)
        XCTAssertEqual(rig.id("A/b.txt"), fb)
        XCTAssertFalse(rig.recorder.changes.contains { if case .removed = $0 { return true } else { return false } })
        rig.finish()
    }

    /// The swap, with ids: both folders and their files keep their ids, and events for paths
    /// inside the swapped folders in the same batch do no harm.
    func testFolderSwapKeepsIDsAndToleratesEventsInside() {
        let t = TempDir("fix-swap-ids")
        t.file("current/old-release.txt")
        t.file("next/new-release.txt")
        let rig = Rig(tmp: t)
        let cur = rig.id("current")!, nxt = rig.id("next")!
        let old = rig.id("current/old-release.txt")!, new = rig.id("next/new-release.txt")!
        let inoCurrent = inode(t.p("current")), inoNext = inode(t.p("next"))
        t.move("current", "previous")
        t.move("next", "current")
        t.file("current/extra.txt")
        t.file("previous/note.txt")
        rig.send([
            ("current/extra.txt", .fileCreated, inode(t.p("current/extra.txt"))),
            ("current", .dirRenamed, inoCurrent), ("previous", .dirRenamed, inoCurrent),
            ("next", .dirRenamed, inoNext), ("current", .dirRenamed, inoNext),
            ("previous/note.txt", .fileCreated, inode(t.p("previous/note.txt"))),
        ])
        XCTAssertEqual(rig.paths, diskPaths(t.path))
        XCTAssertEqual(rig.id("previous"), cur)
        XCTAssertEqual(rig.id("current"), nxt)
        XCTAssertEqual(rig.id("previous/old-release.txt"), old)
        XCTAssertEqual(rig.id("current/new-release.txt"), new)
        // A second delivery of the same events changes nothing.
        rig.recorder.clear()
        rig.send([
            ("current", .dirRenamed, inoCurrent), ("previous", .dirRenamed, inoCurrent),
            ("next", .dirRenamed, inoNext), ("current", .dirRenamed, inoNext),
        ])
        XCTAssertEqual(rig.recorder.structuralChanges, [])
        XCTAssertEqual(rig.paths, diskPaths(t.path))
        rig.finish()
    }

    /// After a relaunch no inode is on record (they are not in the snapshot). A swap replayed
    /// then is still reconciled correctly, from the events alone (no rescan), even when the
    /// replay is split so that an earlier batch lists the parent before the batch that carries
    /// the renames.
    func testFolderSwapAfterRelaunchWithNoInodesOnRecord() {
        for split in [false, true] {
            let t = TempDir("fix-relaunch")
            t.file("current/old-release.txt")
            t.file("current/keep/k.txt")
            t.file("next/new-release.txt")
            t.file("next/keep/other.txt")
            let storage = InMemorySnapshotStorage()
            let source = FakeEventSource()
            let first = Rig(tmp: t, storage: storage, source: source)
            first.finish()

            let rig = Rig(tmp: t, storage: storage, source: source)
            XCTAssertFalse(rig.recorder.batches.contains { $0.cause == .scan }, "restored and replayed, not rescanned")
            let inoCurrent = inode(t.p("current")), inoNext = inode(t.p("next"))
            t.move("current", "previous")
            t.move("next", "current")
            t.file("unrelated.txt")
            let unrelated: [(String, FileEventFlags, UInt64)] = [("unrelated.txt", .fileCreated, inode(t.p("unrelated.txt")))]
            let renames: [(String, FileEventFlags, UInt64)] = [
                ("current", .dirRenamed, inoCurrent), ("previous", .dirRenamed, inoCurrent),
                ("next", .dirRenamed, inoNext), ("current", .dirRenamed, inoNext),
            ]
            if split { rig.send(unrelated); rig.send(renames) } else { rig.send(unrelated + renames) }
            XCTAssertEqual(rig.paths, diskPaths(t.path), "split: \(split)")
            XCTAssertFalse(rig.recorder.batches.contains { $0.cause == .scan }, "fixed by the event pass, not by a rescan")
            XCTAssertEqual(rig.status.state, .idle)
            rig.finish()
        }
    }

    /// The same without any inode in the events (a source that cannot supply them).
    func testFolderReplacedWithEventsCarryingNoInodes() {
        let t = TempDir("fix-noinode")
        t.file("proj/src/main.swift")
        let rig = Rig(tmp: t)
        t.move("proj", "proj-old")
        t.file("proj/src/other.swift")
        rig.send([("proj", .dirRenamed, 0), ("proj-old", .dirRenamed, 0), ("proj", .dirCreated, 0)])
        XCTAssertEqual(rig.paths, diskPaths(t.path))
        rig.finish()
    }

    // MARK: Moves into a folder created in the same batch

    /// A folder moved into a new folder keeps its id and so does everything inside it.
    func testFolderMovedIntoFolderCreatedInTheSameBatchKeepsItsSubtree() {
        let t = TempDir("fix-move-folder")
        t.file("album/one.jpg")
        t.file("album/raw/two.dng")
        t.file("loose.txt")
        let rig = Rig(tmp: t)
        let album = rig.id("album")!, one = rig.id("album/one.jpg")!, two = rig.id("album/raw/two.dng")!, loose = rig.id("loose.txt")!
        let inoAlbum = inode(t.p("album")), inoLoose = inode(t.p("loose.txt"))
        t.dir("2026/trips")
        t.move("album", "2026/trips/album")
        t.move("loose.txt", "2026/loose.txt")
        t.file("2026/trips/album/three.jpg")
        rig.recorder.clear()
        rig.send([
            ("2026", .dirCreated, inode(t.p("2026"))),
            ("album", .dirRenamed, inoAlbum), ("2026/trips/album", .dirRenamed, inoAlbum),
            ("loose.txt", .fileRenamed, inoLoose), ("2026/loose.txt", .fileRenamed, inoLoose),
        ])
        XCTAssertEqual(rig.paths, diskPaths(t.path))
        XCTAssertEqual(rig.id("2026/trips/album"), album)
        XCTAssertEqual(rig.id("2026/trips/album/one.jpg"), one)
        XCTAssertEqual(rig.id("2026/trips/album/raw/two.dng"), two)
        XCTAssertEqual(rig.id("2026/loose.txt"), loose)
        XCTAssertNotNil(rig.id("2026/trips/album/three.jpg"), "the moved folder is reconciled at its new place")
        XCTAssertFalse(rig.recorder.changes.contains { if case .removed = $0 { return true } else { return false } })
        rig.finish()
    }

    /// `mkdir new && mv a.txt new/ && touch a.txt`: a new file took the old name. Whatever the
    /// ids, both files are in the index.
    func testMoveIntoNewFolderWhileANewFileTakesTheOldName() {
        let t = TempDir("fix-move-retake")
        t.file("a.txt", "payload")
        let rig = Rig(tmp: t)
        let ino = inode(t.p("a.txt"))
        t.dir("new")
        t.move("a.txt", "new/a.txt")
        t.file("a.txt", "x")
        rig.send([
            ("new", .dirCreated, inode(t.p("new"))),
            ("a.txt", .fileRenamed, ino), ("new/a.txt", .fileRenamed, ino),
            ("a.txt", .fileCreated, inode(t.p("a.txt"))),
        ])
        XCTAssertEqual(rig.paths, ["a.txt", "new", "new/a.txt"])
        XCTAssertEqual(rig.index.record(t.p("a.txt"))?.size, 1)
        XCTAssertEqual(rig.index.record(t.p("new/a.txt"))?.size, 7)
        rig.finish()
    }

    /// `mkdir new && mv d new/d && mkdir d` with a file in the new `d`. With inodes on record
    /// the moved folder keeps its id; restored from a snapshot (none on record) the table cannot
    /// tell the new `d` from the old one, so the old entry must stay at its name and be
    /// reconciled there, never moved away leaving `d` out of the index.
    func testFolderMovedIntoNewFolderWhileANewFolderTakesTheOldName() {
        for restored in [false, true] {
            let t = TempDir("fix-move-retake-dir")
            t.file("d/old.txt")
            let storage = InMemorySnapshotStorage()
            let source = FakeEventSource()
            var rig = Rig(tmp: t, storage: storage, source: source)
            if restored {
                rig.finish()
                rig = Rig(tmp: t, storage: storage, source: source)
                XCTAssertFalse(rig.recorder.batches.contains { $0.cause == .scan })
            }
            let d = rig.id("d")!, old = rig.id("d/old.txt")!
            let inoD = inode(t.p("d"))
            t.dir("new")
            t.move("d", "new/d")
            t.file("d/fresh.txt")
            let events: [(String, FileEventFlags, UInt64)] = [
                ("new", .dirCreated, inode(t.p("new"))),
                ("d", .dirRenamed, inoD), ("new/d", .dirRenamed, inoD),
                ("d", .dirCreated, inode(t.p("d"))),
            ]
            rig.send(events)
            XCTAssertEqual(rig.paths, diskPaths(t.path), "restored: \(restored)")
            XCTAssertEqual(rig.paths, ["d", "d/fresh.txt", "new", "new/d", "new/d/old.txt"])
            if !restored {
                XCTAssertEqual(rig.id("new/d"), d)
                XCTAssertEqual(rig.id("new/d/old.txt"), old)
            }
            // The reconciled folder's identity is on record now: the same events again are
            // checked against it and change nothing.
            rig.recorder.clear()
            rig.send(events)
            XCTAssertEqual(rig.recorder.structuralChanges, [], "restored: \(restored)")
            XCTAssertEqual(rig.paths, diskPaths(t.path))
            rig.finish()
        }
    }

    /// A hard link in a new folder has the inode of an entry that still exists under its old
    /// name: that is not a move, even if a rename event names the old entry.
    func testHardLinkInNewFolderIsNotTakenForAMove() {
        let t = TempDir("fix-hardlink")
        t.file("a.txt")
        let rig = Rig(tmp: t)
        let id = rig.id("a.txt")!
        let ino = inode(t.p("a.txt"))
        t.dir("new")
        XCTAssertEqual(link(t.p("a.txt"), t.p("new/a.txt")), 0)
        rig.send([("new", .dirCreated, inode(t.p("new"))), ("a.txt", .fileRenamed, ino)])
        XCTAssertEqual(rig.paths, ["a.txt", "new", "new/a.txt"])
        XCTAssertEqual(rig.id("a.txt"), id)
        XCTAssertNotEqual(rig.id("new/a.txt"), id)
        rig.finish()
    }

    // MARK: Owed rescans and status

    /// A root that is denied (or missing) keeps saying so when a rescan of it is cancelled
    /// before it starts: `.incomplete` is only for roots that looked up to date.
    func testCancelledRescanDoesNotHideAccessDeniedOrMissing() throws {
        try XCTSkipIf(getuid() == 0, "root ignores permissions")
        let t = TempDir("fix-denied")
        t.file("locked/a.txt")
        XCTAssertEqual(chmod(t.p("locked"), 0o000), 0)
        defer { _ = chmod(t.p("locked"), 0o755) }
        let rig = Rig(tmp: t, roots: [RootConfiguration(path: t.p("locked")), RootConfiguration(path: t.p("absent"))])
        XCTAssertEqual(rig.index.statuses.map(\.state), [.accessDenied, .missing])
        // Rescan on demand, cancelled before it starts.
        rig.index.rescan()
        rig.index.withView { _ in rig.index.cancelScans() }
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.index.statuses.map(\.state), [.accessDenied, .missing])
        // Rescan owed because of a rule change, cancelled before it starts.
        var rules = ExclusionRules.standard
        rules.globPatterns = ["*.tmp"]
        rig.index.setConfiguration(IndexConfiguration(
            roots: [RootConfiguration(path: t.p("locked")), RootConfiguration(path: t.p("absent"))], rules: rules))
        rig.index.withView { _ in rig.index.cancelScans() }
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.index.statuses.map(\.state), [.accessDenied, .missing])
        rig.finish()
    }

    /// An up-to-date root whose on-demand rescan is cancelled before it starts stays `.idle`
    /// (nothing is owed), and a root left `.incomplete` by a cancelled owed rescan is brought
    /// back by the next rescan.
    func testIncompleteOnlyWhenARescanIsOwedAndRescanClearsIt() {
        let t = TempDir("fix-owed")
        t.file("build/output.o")
        t.file("keep.txt")
        let rig = Rig(tmp: t)
        rig.index.rescan()
        rig.index.withView { _ in rig.index.cancelScans() }
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.status.state, .idle)

        var relaxed = ExclusionRules.standard
        relaxed.skippedDirectoryNames.remove("build")
        rig.index.setConfiguration(IndexConfiguration(roots: [RootConfiguration(path: t.path)], rules: relaxed))
        rig.index.withView { _ in rig.index.cancelScans() }
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.status.state, .incomplete)
        rig.index.rescan()
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.status.state, .idle)
        XCTAssertEqual(rig.paths, diskPaths(t.path, rules: relaxed))
        rig.finish()
    }

    /// A batch that demands a full rescan, with nothing interfering: the rescan runs, the root
    /// is idle again and the stored event id covers the batch.
    func testEventDemandedRescanRunsAndSettlesTheDebt() throws {
        let t = TempDir("fix-demand")
        t.file("a.txt")
        let storage = InMemorySnapshotStorage()
        let rig = Rig(tmp: t, storage: storage)
        t.file("appeared-without-an-event.txt")
        rig.source.eventID += 1
        let stream = try XCTUnwrap(rig.source.liveStream(for: t.path))
        let event = FileEvent(path: t.path, flags: .rootChanged, id: rig.source.eventID)
        stream.queue.sync { stream.handler([event]) }
        XCTAssertEqual(rig.paths, ["a.txt", "appeared-without-an-event.txt"])
        XCTAssertEqual(rig.status.state, .idle)
        XCTAssertEqual(rig.status.lastEventID, rig.source.eventID)
        rig.finish()
        let (_, meta) = try SnapshotCodec.decode(try XCTUnwrap(storage.load()))
        XCTAssertTrue(meta.roots[0].scanComplete)
    }

    /// Status rows follow the configuration, unusable roots included, and scan progress lands
    /// on the row of the root being scanned.
    func testStatusRowsWithUnusableRootsBetweenUsableOnes() {
        let t = TempDir("fix-rows")
        for i in 0..<40 { t.file("big/d\(i)/f.txt") }
        t.file("small/x.txt")
        let roots = [
            RootConfiguration(path: "relative/path"),
            RootConfiguration(path: t.p("small")),
            RootConfiguration(path: t.p("small") + "/"),
            RootConfiguration(path: "~/Documents"),
            RootConfiguration(path: t.p("big")),
        ]
        let rig = Rig(tmp: t, roots: roots, start: false)
        let scanningRows = Locked<Set<Int>>([])
        rig.recorder.onStatus = { statuses in
            for (row, status) in statuses.enumerated() {
                if case .scanning = status.state { scanningRows.withLock { _ = $0.insert(row) } }
            }
        }
        rig.index.start(); rig.index.waitUntilIdle()
        let statuses = rig.index.statuses
        XCTAssertEqual(statuses.map(\.path), roots.map(\.path))
        XCTAssertEqual(statuses.map(\.state), [.invalidPath, .idle, .duplicate(of: t.p("small")), .invalidPath, .idle])
        XCTAssertEqual(statuses.map(\.entryCount), [0, 1, 0, 0, 80])
        XCTAssertEqual(statuses.map(\.isWatching), [false, true, false, false, true])
        XCTAssertEqual(scanningRows.withLock { $0 }, [1, 4], "only usable roots ever show as scanning")
        rig.finish()
    }

    // MARK: Missing roots and symlinked spellings

    func testCanonicalPathOfAMissingPathUsesTheLongestExistingAncestor() throws {
        let t = TempDir("fix-canon")
        try XCTSkipUnless(t.path.hasPrefix("/private/var/"), "needs the /var -> /private/var symlink")
        let spelled = String(t.path.dropFirst("/private".count))
        XCTAssertEqual(FileIndex.canonicalPathAllowingMissing(spelled), t.path)
        XCTAssertEqual(FileIndex.canonicalPathAllowingMissing(spelled + "/not/there/yet"), t.path + "/not/there/yet")
        XCTAssertEqual(FileIndex.canonicalPathAllowingMissing("/FileIndexKit-no-such-top-level/x"), "/FileIndexKit-no-such-top-level/x")
        XCTAssertEqual(FileIndex.canonicalPathAllowingMissing("/"), "/")
    }

    /// Two spellings of a folder that does not exist yet are one root, not two.
    func testTwoSpellingsOfAMissingRootAreOneRoot() throws {
        let t = TempDir("fix-dup-missing")
        try XCTSkipUnless(t.path.hasPrefix("/private/var/"), "needs the /var -> /private/var symlink")
        let canonical = t.p("later")
        let spelled = String(canonical.dropFirst("/private".count))
        let rig = Rig(tmp: t, roots: [RootConfiguration(path: spelled), RootConfiguration(path: canonical)])
        XCTAssertEqual(rig.index.statuses.map(\.state), [.missing, .duplicate(of: canonical)])
        t.file("later/doc.txt")
        rig.index.rescan(); rig.index.waitUntilIdle()
        XCTAssertEqual(rig.index.statuses.map(\.state), [.idle, .duplicate(of: canonical)])
        XCTAssertEqual(rig.index.statuses[0].canonicalPath, canonical)
        XCTAssertEqual(rig.index.relativePaths(under: canonical), ["doc.txt"])
        rig.finish()
    }

    /// A root that is missing at start and later appears as a symlink into another root: the
    /// scan re-resolves it, nesting is recomputed, and the target is indexed once.
    func testRootAppearingAsASymlinkIntoAnotherRootIsIndexedOnce() throws {
        let t = TempDir("fix-symlink-root")
        t.file("outer/inner/doc.txt")
        t.file("outer/top.txt")
        let rig = Rig(tmp: t, roots: [RootConfiguration(path: t.p("outer")), RootConfiguration(path: t.p("alias"))])
        XCTAssertEqual(rig.index.statuses.map(\.state), [.idle, .missing])
        XCTAssertEqual(rig.index.statuses.map(\.entryCount), [3, 0])
        XCTAssertEqual(symlink(t.p("outer/inner"), t.p("alias")), 0)
        rig.index.rescan(root: t.p("alias")); rig.index.waitUntilIdle()
        XCTAssertEqual(rig.index.statuses.map(\.state), [.idle, .idle])
        XCTAssertEqual(rig.index.statuses[1].canonicalPath, t.p("outer/inner"))
        XCTAssertEqual(rig.index.statuses.map(\.entryCount), [1, 1], "outer no longer holds the inner root's contents")
        let hits = rig.index.withView { view -> Int in
            var n = 0
            view.forEachEntry { if view.name(of: $0) == "doc.txt" { n += 1 } }
            return n
        }
        XCTAssertEqual(hits, 1)
        rig.finish()
    }

    // MARK: waitUntilIdle from a callback

    func testWaitUntilIdleFromAConsumerCallbackReturns() {
        let t = TempDir("fix-wait")
        t.file("a.txt")
        let rig = Rig(tmp: t, start: false)
        let returned = expectation(description: "waitUntilIdle returned inside the callback")
        returned.assertForOverFulfill = false
        let index = rig.index
        rig.recorder.onBatch = { _ in
            index.waitUntilIdle()
            returned.fulfill()
        }
        index.start()
        wait(for: [returned], timeout: 30)
        index.waitUntilIdle()
        XCTAssertEqual(rig.paths, ["a.txt"])
        rig.finish()
    }
}
