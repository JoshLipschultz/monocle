import Foundation
import XCTest
@testable import FileIndexKit

/// Deterministic tests of the index: real files in a temp directory, events injected by hand.
final class FileIndexTests: XCTestCase {
    final class Rig {
        let tmp: TempDir
        let source: FakeEventSource
        let clock = FakeClock()
        let storage: SnapshotStorage
        let recorder = Recorder()
        let index: FileIndex
        var root: String { tmp.path }

        init(tmp: TempDir = TempDir("index"), roots: [RootConfiguration]? = nil, rules: ExclusionRules = .standard,
             storage: SnapshotStorage = InMemorySnapshotStorage(), source: FakeEventSource? = FakeEventSource(),
             useSource: Bool = true, start: Bool = true) {
            self.tmp = tmp
            self.source = source ?? FakeEventSource()
            self.storage = storage
            var options = FileIndex.Options()
            options.snapshotSaveDelay = nil
            index = FileIndex(
                configuration: IndexConfiguration(roots: roots ?? [RootConfiguration(path: tmp.path)], rules: rules),
                storage: storage, eventSource: useSource ? self.source : nil, clock: clock, options: options)
            index.consumer = recorder
            if start { index.start(); index.waitUntilIdle() }
        }

        func send(_ events: [(String, FileEventFlags, UInt64)], root: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
            source.send(root ?? self.root, events.map { (tmp.p($0.0), $0.1, $0.2) }, file: file, line: line)
        }
        var paths: Set<String> { index.relativePaths(under: root) }
        func id(_ rel: String) -> EntryID? { index.id(tmp.p(rel)) }
        var status: RootStatus { index.statuses[0] }

        func finish(file: StaticString = #filePath, line: UInt = #line) {
            index.stop()
            XCTAssertEqual(recorder.problems, [], file: file, line: line)
        }
    }

    // MARK: Crawl, status

    func testInitialCrawlFeedAndStatus() {
        let t = TempDir("index")
        t.file("a.txt", "12345")
        t.file("docs/b.md")
        t.file("docs/sub/c.md")
        t.file(".hidden/x")
        t.file("proj/node_modules/m/index.js")
        t.file("App.app/Contents/MacOS/bin")
        let rig = Rig(tmp: t)
        XCTAssertEqual(rig.paths, ["a.txt", "docs", "docs/b.md", "docs/sub", "docs/sub/c.md", "proj", "App.app"])
        XCTAssertEqual(rig.status.state, .idle)
        XCTAssertEqual(rig.status.entryCount, 7)
        XCTAssertEqual(rig.status.lastScan, rig.clock.now())
        XCTAssertEqual(rig.status.canonicalPath, t.path)
        XCTAssertTrue(rig.status.isWatching)
        XCTAssertEqual(rig.status.lastEventID, 1_000)
        XCTAssertEqual(rig.status.unreadableDirectoryCount, 0)
        XCTAssertEqual(rig.source.streams.count, 1)
        XCTAssertEqual(rig.source.streams[0].since, 1_000, "stream starts from the id captured before the crawl")
        let batches = rig.recorder.batches
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(batches[0].cause, .scan)
        XCTAssertEqual(batches[0].root, t.path)
        XCTAssertEqual(batches[0].changes.count, 8, "seven entries plus the root folder entry")
        let record = rig.index.record(t.p("a.txt"))!
        XCTAssertEqual(record.kind, .file)
        XCTAssertEqual(record.size, 5)
        XCTAssertEqual(record.name, "a.txt")
        XCTAssertEqual(record.parent, rig.index.id(t.path))
        XCTAssertEqual(rig.index.record(t.p("App.app"))?.kind, .package)
        XCTAssertEqual(rig.index.record(t.path)?.parent, nil)
        XCTAssertLessThan(abs(record.modificationDate.timeIntervalSinceNow), 120)
        rig.index.withView { v in
            XCTAssertEqual(v.count, 8)
            XCTAssertEqual(v.roots.count, 1)
            XCTAssertTrue(v.isRoot(v.roots[0]))
            XCTAssertEqual(v.root(of: v.entryID(forPath: t.p("docs/sub/c.md"))!), v.roots[0])
            XCTAssertNil(v.name(of: EntryID(99_999)))
            XCTAssertNil(v.path(of: EntryID(99_999)))
            XCTAssertNil(v.record(of: EntryID(99_999)))
            XCTAssertEqual(v.children(of: EntryID(99_999)), [])
        }
        // Scanning was visible as a status on the way.
        let states = rig.recorder.statusUpdates.map { $0[0].state }
        XCTAssertTrue(states.contains { if case .scanning = $0 { return true } else { return false } })
        XCTAssertEqual(states.last, .idle)
        rig.finish()
    }

    // MARK: Events

    func testCreateModifyDeleteEvents() {
        let rig = Rig()
        rig.tmp.file("one.txt", "1")
        rig.recorder.clear()
        rig.send([("one.txt", .fileCreated, 0)])
        let id = rig.id("one.txt")!
        XCTAssertEqual(rig.recorder.changes, [.added(id)])
        XCTAssertEqual(rig.recorder.batches[0].cause, .events)
        XCTAssertEqual(rig.status.entryCount, 1)

        rig.tmp.file("one.txt", "longer contents")
        rig.recorder.clear()
        rig.send([("one.txt", .fileModified, 0)])
        XCTAssertEqual(rig.recorder.changes, [.modified(id)])
        XCTAssertEqual(rig.index.record(rig.tmp.p("one.txt"))?.size, 15)

        rig.recorder.clear()
        rig.send([("one.txt", .fileModified, 0)])
        XCTAssertEqual(rig.recorder.changes, [], "nothing changed on disk, nothing reported")

        rig.tmp.remove("one.txt")
        rig.recorder.clear()
        rig.send([("one.txt", .fileRemoved, 0)])
        XCTAssertEqual(rig.recorder.changes, [.removed(id)])
        XCTAssertEqual(rig.paths, [])
        XCTAssertEqual(rig.status.entryCount, 0)
        XCTAssertEqual(rig.status.lastEventID, rig.source.eventID)
        rig.finish()
    }

    func testEventsAreCoalescedWithinABatch() {
        let rig = Rig()
        rig.tmp.file("busy.txt", "1")
        rig.send([("busy.txt", .fileCreated, 0)])
        let id = rig.id("busy.txt")!
        rig.tmp.file("busy.txt", "22")
        rig.tmp.file("new-a.txt"); rig.tmp.file("new-b.txt")
        rig.recorder.clear()
        var events: [(String, FileEventFlags, UInt64)] = (0..<200).map { _ in ("busy.txt", .fileModified, 0) }
        events += (0..<50).map { _ in ("new-a.txt", .fileCreated, 0) }
        events += (0..<50).map { _ in ("new-b.txt", [.itemCreated, .itemModified, .itemIsFile], 0) }
        rig.send(events)
        XCTAssertEqual(rig.recorder.batches.count, 1)
        XCTAssertEqual(Set(rig.recorder.changes), [.modified(id), .added(rig.id("new-a.txt")!), .added(rig.id("new-b.txt")!)])
        XCTAssertEqual(rig.recorder.changes.count, 3)
        rig.finish()
    }

    func testCreatedThenDeletedBeforeDeliveryIsInvisible() {
        let rig = Rig()
        rig.recorder.clear()
        // Flags are ORed by FSEvents: created|removed for a file that no longer exists.
        rig.send([("ghost.txt", [.itemCreated, .itemRemoved, .itemIsFile], 0)])
        XCTAssertEqual(rig.recorder.changes, [])
        rig.finish()
    }

    func testNewFolderTreeFromOneDeepEvent() {
        let rig = Rig()
        rig.tmp.file("new/deep/er/file.txt")
        rig.tmp.file("new/other.txt")
        rig.tmp.file("new/node_modules/x.js")
        rig.recorder.clear()
        rig.send([("new/deep/er/file.txt", .fileCreated, 0)])
        XCTAssertEqual(rig.paths, ["new", "new/deep", "new/deep/er", "new/deep/er/file.txt", "new/other.txt"])
        XCTAssertEqual(rig.recorder.changes.count, 5)
        rig.finish()
    }

    func testRemovingAFolderRemovesItsSubtree() {
        let t = TempDir("index")
        t.file("d/a.txt"); t.file("d/e/b.txt"); t.file("keep.txt")
        let rig = Rig(tmp: t)
        let ids = Set(["d", "d/a.txt", "d/e", "d/e/b.txt"].map { rig.id($0)! })
        t.remove("d")
        rig.recorder.clear()
        rig.send([("d/e/b.txt", .fileRemoved, 0), ("d/e", .dirRemoved, 0), ("d/a.txt", .fileRemoved, 0), ("d", .dirRemoved, 0)])
        XCTAssertEqual(Set(rig.recorder.changes), Set(ids.map { EntryChange.removed($0) }))
        XCTAssertEqual(rig.paths, ["keep.txt"])
        XCTAssertEqual(rig.status.entryCount, 1)
        rig.finish()
    }

    func testRenamePairedByInode() {
        let t = TempDir("index")
        t.file("old.txt", "abc"); t.dir("sub")
        let rig = Rig(tmp: t)
        let id = rig.id("old.txt")!
        let ino = inode(t.p("old.txt"))
        t.move("old.txt", "sub/new.txt")
        rig.recorder.clear()
        // Deliberately not adjacent and in "wrong" order: pairing is by inode.
        rig.send([("sub/new.txt", .fileRenamed, ino), ("unrelated", .fileRemoved, 0), ("old.txt", .fileRenamed, ino)])
        XCTAssertEqual(rig.recorder.structuralChanges, [.renamed(id, oldName: "old.txt", oldParent: rig.index.id(t.path))])
        XCTAssertEqual(rig.id("sub/new.txt"), id, "the id survives the move")
        XCTAssertNil(rig.id("old.txt"))
        XCTAssertEqual(rig.index.record(t.p("sub/new.txt"))?.parent, rig.id("sub"))
        rig.finish()
    }

    func testRenamePairedByAdjacencyWithoutInodes() {
        let t = TempDir("index")
        t.file("a.txt")
        let rig = Rig(tmp: t)
        let id = rig.id("a.txt")!
        t.move("a.txt", "b.txt")
        rig.recorder.clear()
        rig.send([("a.txt", .fileRenamed, 0), ("b.txt", .fileRenamed, 0)])
        XCTAssertEqual(rig.recorder.changes, [.renamed(id, oldName: "a.txt", oldParent: rig.index.id(t.path))])
        XCTAssertEqual(rig.id("b.txt"), id)
        rig.finish()
    }

    func testUnpairedRenameHalvesBecomeRemoveAndAdd() {
        let t = TempDir("index")
        t.file("a.txt"); t.file("stay.txt")
        let rig = Rig(tmp: t)
        let id = rig.id("a.txt")!
        t.move("a.txt", "b.txt")
        rig.recorder.clear()
        rig.send([("a.txt", .fileRenamed, inode(t.p("b.txt")))]) // only the old half arrives... but the parent listing shows both effects
        // Same directory, so the single listing sees the new name too and the inode pairs them.
        XCTAssertEqual(rig.recorder.changes, [.renamed(id, oldName: "a.txt", oldParent: rig.index.id(t.path))])

        // Moved out of the index entirely (like a move to the Trash): a removal.
        let outside = TempDir("outside")
        XCTAssertEqual(rename(t.p("stay.txt"), outside.p("stay.txt")), 0)
        let stay = rig.id("stay.txt")!
        rig.recorder.clear()
        rig.send([("stay.txt", .fileRenamed, inode(outside.p("stay.txt")))])
        XCTAssertEqual(rig.recorder.changes, [.removed(stay)])

        // Moved in from outside: an addition.
        XCTAssertEqual(rename(outside.p("stay.txt"), t.p("back.txt")), 0)
        rig.recorder.clear()
        rig.send([("back.txt", .fileRenamed, inode(t.p("back.txt")))])
        XCTAssertEqual(rig.recorder.changes, [.added(rig.id("back.txt")!)])
        rig.finish()
    }

    func testFolderRenameKeepsDescendantIDs() {
        let t = TempDir("index")
        t.file("proj/src/main.swift"); t.file("proj/readme.md")
        let rig = Rig(tmp: t)
        let before = ["proj", "proj/src", "proj/src/main.swift", "proj/readme.md"].map { rig.id($0)! }
        let ino = inode(t.p("proj"))
        t.move("proj", "project-renamed")
        rig.recorder.clear()
        rig.send([("proj", .dirRenamed, ino), ("project-renamed", .dirRenamed, ino)])
        XCTAssertEqual(rig.recorder.changes, [.renamed(before[0], oldName: "proj", oldParent: rig.index.id(t.path))])
        let after = ["project-renamed", "project-renamed/src", "project-renamed/src/main.swift", "project-renamed/readme.md"].map { rig.id($0) }
        XCTAssertEqual(after, before)
        XCTAssertEqual(rig.status.entryCount, 4)
        rig.finish()
    }

    func testFolderRenamedWhileItsContentsChangeInTheSameBatch() {
        // A: an event for the old path precedes the rename pair.
        let t = TempDir("index")
        t.file("F/a.txt"); t.file("F/sub/deep.txt")
        let rig = Rig(tmp: t)
        let a = rig.id("F/a.txt")!, deep = rig.id("F/sub/deep.txt")!, folder = rig.id("F")!
        t.file("F/x.txt"); t.file("F/sub/more.txt")
        let ino = inode(t.p("F"))
        t.move("F", "G")
        rig.recorder.clear()
        rig.send([
            ("F/x.txt", .fileCreated, 0), ("F/sub/more.txt", .fileCreated, 0),
            ("F", .dirRenamed, ino), ("G", .dirRenamed, ino),
        ])
        XCTAssertEqual(rig.paths, ["G", "G/a.txt", "G/x.txt", "G/sub", "G/sub/deep.txt", "G/sub/more.txt"])
        XCTAssertEqual(rig.id("G"), folder)
        XCTAssertEqual(rig.id("G/a.txt"), a, "contents of a renamed folder keep their ids")
        XCTAssertEqual(rig.id("G/sub/deep.txt"), deep)
        XCTAssertFalse(rig.recorder.changes.contains(.removed(a)))
        XCTAssertEqual(rig.status.entryCount, 6)

        // B: an event for the new path follows the rename pair.
        t.move("G", "H")
        t.file("H/y.txt"); t.remove("H/a.txt")
        rig.recorder.clear()
        rig.send([("G", .dirRenamed, ino), ("H", .dirRenamed, ino), ("H/y.txt", .fileCreated, 0), ("H/a.txt", .fileRemoved, 0)])
        XCTAssertEqual(rig.paths, ["H", "H/x.txt", "H/y.txt", "H/sub", "H/sub/deep.txt", "H/sub/more.txt"])
        XCTAssertEqual(rig.id("H/sub/deep.txt"), deep)
        XCTAssertTrue(rig.recorder.changes.contains(.removed(a)))

        // C: the folder really is gone (not renamed): its contents go with it.
        t.remove("H")
        rig.send([("H/sub/deep.txt", .fileRemoved, 0), ("H/x.txt", .fileRemoved, 0)])
        XCTAssertEqual(rig.paths, ["H"], "only the reported files' parents were relisted; H itself was not reported")
        rig.send([("H", .dirRemoved, 0)])
        XCTAssertEqual(rig.paths, [])
        rig.finish()
    }

    func testIDsAreNotReusedInsideThePassThatFreedThem() throws {
        let t = TempDir("index")
        t.dir("D"); t.file("other.txt")
        let storage = InMemorySnapshotStorage()
        let rig = Rig(tmp: t, storage: storage)
        // D becomes a package (old entry removed, package entry added) in the same batch in
        // which a file appears inside it. The file must not be attached to whatever entry
        // inherits D's old id.
        var info = [UInt8](repeating: 0, count: 32); info[8] = 0x20
        XCTAssertEqual(setxattr(t.p("D"), "com.apple.FinderInfo", &info, 32, 0, 0), 0)
        t.file("D/new.txt")
        rig.send([("D", [.itemFinderInfoMod, .itemIsDir], 0), ("D/new.txt", .fileCreated, 0)])
        XCTAssertEqual(rig.paths, ["D", "other.txt"])
        XCTAssertEqual(rig.index.record(t.p("D"))?.kind, .package)
        rig.index.withView { v in
            v.forEachEntry { id in
                if let parent = v.parent(of: id) { XCTAssertEqual(v.kind(of: parent), .folder) }
            }
        }
        rig.finish()
        XCTAssertNoThrow(try SnapshotCodec.decode(storage.load()!), "the saved snapshot passes its own validation")
    }

    func testCaseOnlyRename() {
        let t = TempDir("index")
        t.file("readme.txt")
        let rig = Rig(tmp: t)
        let id = rig.id("readme.txt")!
        let ino = inode(t.p("readme.txt"))
        t.move("readme.txt", "README.txt")
        rig.recorder.clear()
        rig.send([("readme.txt", .fileRenamed, ino), ("README.txt", .fileRenamed, ino)])
        XCTAssertEqual(rig.recorder.changes, [.renamed(id, oldName: "readme.txt", oldParent: rig.index.id(t.path))])
        XCTAssertEqual(rig.index.withView { $0.name(of: id) }, "README.txt")
        XCTAssertEqual(rig.paths, ["README.txt"])
        rig.finish()
    }

    func testAtomicSaveKeepsTheDocumentID() {
        let t = TempDir("index")
        t.file("doc.txt", "v1")
        let rig = Rig(tmp: t)
        let id = rig.id("doc.txt")!
        t.file(".doc.txt.tmp", "version two")
        let ino = inode(t.p(".doc.txt.tmp"))
        t.move(".doc.txt.tmp", "doc.txt")
        rig.recorder.clear()
        rig.send([(".doc.txt.tmp", [.itemCreated, .itemRenamed, .itemIsFile], ino), ("doc.txt", .fileRenamed, ino)])
        XCTAssertEqual(rig.recorder.changes, [.modified(id)])
        XCTAssertEqual(rig.index.record(t.p("doc.txt"))?.size, 11)
        rig.finish()
    }

    func testKindChangeIsRemovePlusAdd() {
        let t = TempDir("index")
        t.file("thing")
        let rig = Rig(tmp: t)
        let old = rig.id("thing")!
        t.remove("thing"); t.file("thing/inside.txt")
        rig.recorder.clear()
        rig.send([("thing", [.itemRemoved, .itemCreated, .itemIsFile, .itemIsDir], 0)])
        XCTAssertEqual(rig.recorder.changes.first, .removed(old))
        XCTAssertEqual(rig.recorder.changes.count, 3)
        XCTAssertEqual(rig.index.record(t.p("thing"))?.kind, .folder)
        XCTAssertEqual(rig.paths, ["thing", "thing/inside.txt"])

        // A folder that gains the bundle bit becomes a package leaf.
        var info = [UInt8](repeating: 0, count: 32); info[8] = 0x20
        XCTAssertEqual(setxattr(t.p("thing"), "com.apple.FinderInfo", &info, 32, 0, 0), 0)
        rig.send([("thing", [.itemFinderInfoMod, .itemIsDir], 0)])
        XCTAssertEqual(rig.index.record(t.p("thing"))?.kind, .package)
        XCTAssertEqual(rig.paths, ["thing"])
        rig.finish()
    }

    func testPackageInteriorAndExcludedEventsAreIgnored() {
        let t = TempDir("index")
        t.file("App.app/Contents/Info.plist")
        t.file("proj/.git/HEAD")
        t.file("proj/node_modules/a/index.js")
        t.file("proj/main.c")
        let rig = Rig(tmp: t)
        XCTAssertEqual(rig.paths, ["App.app", "proj", "proj/main.c"])
        t.file("App.app/Contents/Resources/new.png")
        t.file("proj/.git/objects/ab/cdef")
        t.file("proj/node_modules/b/index.js")
        t.file("proj/.DS_Store")
        t.file("proj/build/out.o")
        rig.recorder.clear()
        let statusUpdatesBefore = rig.recorder.statusUpdates.count
        rig.send([
            ("App.app/Contents/Resources/new.png", .fileCreated, 0),
            ("App.app/Contents/Resources", .dirCreated, 0),
            ("proj/.git/objects/ab/cdef", .fileCreated, 0),
            ("proj/.git", [.itemModified, .itemIsDir], 0),
            ("proj/node_modules/b/index.js", .fileCreated, 0),
            ("proj/node_modules/b", .dirCreated, 0),
            ("proj/.DS_Store", .fileCreated, 0),
            ("proj/build", .dirCreated, 0),
            ("proj/build/out.o", .fileCreated, 0),
        ])
        rig.source.send(t.path, [("/somewhere/else/entirely", .fileCreated, 0), (t.path + "-sibling/x", .fileCreated, 0)])
        XCTAssertEqual(rig.recorder.changes, [])
        XCTAssertEqual(rig.recorder.statusUpdates.count, statusUpdatesBefore)
        XCTAssertEqual(rig.paths, ["App.app", "proj", "proj/main.c"])
        XCTAssertEqual(rig.status.lastEventID, rig.source.eventID, "ignored events still advance the stored id")

        // A new package is indexed as a leaf.
        t.file("proj/New.app/Contents/x")
        rig.send([("proj/New.app", .dirCreated, 0), ("proj/New.app/Contents/x", .fileCreated, 0)])
        XCTAssertEqual(rig.index.record(t.p("proj/New.app"))?.kind, .package)
        XCTAssertNil(rig.id("proj/New.app/Contents"))
        rig.finish()
    }

    func testMustScanSubDirsRescansOnlyThatSubtree() {
        let t = TempDir("index")
        t.file("a/one.txt"); t.file("a/deep/two.txt"); t.file("b/three.txt")
        let rig = Rig(tmp: t)
        let stable = rig.id("a/one.txt")!
        // Changes nobody reported (events were dropped):
        t.file("a/deep/new.txt"); t.remove("a/deep/two.txt"); t.file("a/fresh/x.txt"); t.file("a/one.txt", "bigger now")
        t.file("b/unreported.txt")
        rig.recorder.clear()
        rig.send([("a", [.mustScanSubDirs, .userDropped], 0)])
        XCTAssertEqual(rig.paths, ["a", "a/one.txt", "a/deep", "a/deep/new.txt", "a/fresh", "a/fresh/x.txt", "b", "b/three.txt"])
        XCTAssertEqual(rig.id("a/one.txt"), stable)
        XCTAssertTrue(rig.recorder.changes.contains(.modified(stable)))
        XCTAssertNil(rig.id("b/unreported.txt"), "outside the flagged subtree nothing is rescanned")
        XCTAssertEqual(rig.status.entryCount, 8)

        // Kernel-dropped at the root path: the whole root.
        rig.send([("", [.mustScanSubDirs, .kernelDropped], 0)])
        XCTAssertNotNil(rig.id("b/unreported.txt"))
        // Flag on a path that is not indexed yet: nearest known ancestor is rescanned.
        t.file("b/n1/n2/f.txt")
        rig.send([("b/n1/n2", [.mustScanSubDirs], 0)])
        XCTAssertNotNil(rig.id("b/n1/n2/f.txt"))
        rig.finish()
    }

    func testRootChangedMissingAndBack() {
        let outer = TempDir("index")
        outer.file("root/a.txt"); outer.file("root/d/b.txt")
        let rootPath = outer.p("root")
        let rig = Rig(tmp: outer, roots: [RootConfiguration(path: rootPath)])
        XCTAssertEqual(rig.status.entryCount, 3)
        outer.move("root", "elsewhere")
        rig.recorder.clear()
        rig.source.send(rootPath, [(rootPath, .rootChanged, 0)])
        XCTAssertEqual(rig.status.state, .missing)
        XCTAssertEqual(rig.status.entryCount, 0)
        XCTAssertEqual(rig.index.withView { $0.count }, 0)
        XCTAssertEqual(rig.recorder.changes.count, 4)
        XCTAssertTrue(rig.status.isWatching, "still watching so the folder's return is noticed")

        outer.move("elsewhere", "root")
        rig.source.send(rootPath, [(rootPath, .rootChanged, 0)])
        XCTAssertEqual(rig.status.state, .idle)
        XCTAssertEqual(rig.index.relativePaths(under: rootPath), ["a.txt", "d", "d/b.txt"])
        rig.finish()
    }

    func testEventIDWrapForcesRescanAndResetsStoredID() {
        let t = TempDir("index")
        t.file("a.txt")
        let rig = Rig(tmp: t)
        rig.source.eventID = UInt64.max - 10
        rig.send([("a.txt", .fileModified, 0)])
        XCTAssertEqual(rig.status.lastEventID, UInt64.max - 9)
        t.file("unreported.txt")
        rig.source.eventID = 5 // the counter wrapped
        let scanTime = rig.clock.now().addingTimeInterval(60)
        rig.clock.advance(60)
        rig.send([("", .eventIDsWrapped, 0)])
        XCTAssertNotNil(rig.id("unreported.txt"))
        XCTAssertEqual(rig.status.lastEventID, 6, "stored id restarts from the post-wrap counter")
        XCTAssertEqual(rig.status.lastScan, scanTime)
        rig.finish()
    }

    func testReplayedEventsAreIdempotent() {
        let t = TempDir("index")
        t.file("a.txt"); t.file("old.txt")
        let rig = Rig(tmp: t)
        t.file("b.txt"); t.remove("a.txt"); t.move("old.txt", "new.txt")
        let ino = inode(t.p("new.txt"))
        let events: [(String, FileEventFlags, UInt64)] = [
            ("b.txt", .fileCreated, 0), ("a.txt", .fileRemoved, 0), ("old.txt", .fileRenamed, ino), ("new.txt", .fileRenamed, ino),
        ]
        rig.send(events)
        let after = rig.paths
        XCTAssertEqual(after, ["b.txt", "new.txt"])
        rig.recorder.clear()
        rig.send(events)
        rig.send(events + events)
        XCTAssertEqual(rig.recorder.changes, [])
        XCTAssertEqual(rig.paths, after)
        rig.finish()
    }

    func testHiddenFlagAndModifyOnlyEdgeCases() {
        let t = TempDir("index")
        t.file("a.txt"); t.file("gone.txt")
        let rig = Rig(tmp: t)
        // chflags hidden arrives as a metadata change; the entry must leave the index.
        XCTAssertEqual(chflags(t.p("a.txt"), UInt32(UF_HIDDEN)), 0)
        rig.send([("a.txt", [.itemInodeMetaMod, .itemIsFile], 0)])
        XCTAssertNil(rig.id("a.txt"))
        XCTAssertEqual(chflags(t.p("a.txt"), 0), 0)
        rig.send([("a.txt", [.itemInodeMetaMod, .itemIsFile], 0)])
        XCTAssertNotNil(rig.id("a.txt"), "unknown name with a modify flag falls back to listing the parent")
        // A "modified" event for a file that has meanwhile vanished.
        t.remove("gone.txt")
        rig.send([("gone.txt", .fileModified, 0)])
        XCTAssertNil(rig.id("gone.txt"))
        // Events with trailing slashes, doubled slashes and flag word 0.
        t.file("d/x.txt")
        rig.source.send(t.path, [(t.path + "//d/", FileEventFlags(rawValue: 0), 0)])
        XCTAssertNotNil(rig.id("d"))
        rig.source.send(t.path, [(t.path + "/d", FileEventFlags(rawValue: 0), 0)])
        XCTAssertNotNil(rig.id("d/x.txt"))
        // Garbage paths and an empty batch do nothing.
        rig.recorder.clear()
        rig.source.send(t.path, [("", .fileCreated, 0), ("relative/path", .fileCreated, 0), (t.path + "x/y", .fileCreated, 0), ("/", .fileCreated, 0)])
        rig.source.send(t.path, [])
        rig.source.send(t.path, [(t.path, .historyDone, 0)])
        XCTAssertEqual(rig.recorder.changes, [])
        rig.finish()
    }

    // MARK: Rules in the index

    func testGlobRulesAndFolderMoveRecheck() {
        let t = TempDir("index")
        t.file("notes/a.md"); t.file("notes/a.log"); t.file("drafts/keep.md"); t.file("archive/secret/x.md")
        var rules = ExclusionRules.standard
        rules.globPatterns = ["*.log", "archive/secret", "published/**/keep.md"]
        let rig = Rig(tmp: t, rules: rules)
        XCTAssertEqual(rig.paths, ["notes", "notes/a.md", "drafts", "drafts/keep.md", "archive"])
        // Events under a path-glob-excluded folder are ignored.
        t.file("archive/secret/y.md")
        rig.recorder.clear()
        rig.send([("archive/secret/y.md", .fileCreated, 0)])
        XCTAssertEqual(rig.recorder.changes, [])
        // Moving a folder to where a path glob applies re-evaluates its contents.
        let keep = rig.id("drafts/keep.md")!
        let ino = inode(t.p("drafts"))
        t.move("drafts", "published")
        rig.send([("drafts", .dirRenamed, ino), ("published", .dirRenamed, ino)])
        XCTAssertEqual(rig.paths, ["notes", "notes/a.md", "published", "archive"])
        XCTAssertTrue(rig.recorder.changes.contains(.removed(keep)))
        rig.finish()
    }

    func testPerRootOverridesAndNestedRoots() {
        let t = TempDir("index")
        t.file("A/build/out.o"); t.file("A/x.txt"); t.file("A/inner/y.txt"); t.file("A/inner/build/z.o")
        t.file("B/build/out.o"); t.file("B/.dot")
        let rig = Rig(tmp: t, roots: [
            RootConfiguration(path: t.p("A")),
            RootConfiguration(path: t.p("A/inner"), overrides: RuleOverrides(removedSkippedDirectoryNames: ["build"])),
            RootConfiguration(path: t.p("B"), overrides: RuleOverrides(skipHidden: false)),
            RootConfiguration(path: t.p("A") + "/"), // duplicate of the first: a status row, nothing indexed
        ])
        XCTAssertEqual(rig.index.statuses.count, 4, "one row per configured root")
        XCTAssertEqual(rig.index.statuses[3].state, .duplicate(of: t.p("A")))
        XCTAssertEqual(rig.index.statuses[3].path, t.p("A") + "/")
        XCTAssertEqual(rig.index.relativePaths(under: t.path), [
            "A/x.txt", "A/inner/y.txt", "A/inner/build", "A/inner/build/z.o", "B/.dot",
        ])
        XCTAssertEqual(rig.index.statuses.map(\.entryCount), [1, 3, 1, 0])
        // Each path exists exactly once even though A contains A/inner.
        rig.index.withView { v in
            var seen = Set<String>()
            v.forEachEntry { XCTAssertTrue(seen.insert(v.path(of: $0)!).inserted) }
        }
        // An event inside the nested root reaches both streams; only the inner root reacts.
        t.file("A/inner/new.txt")
        rig.recorder.clear()
        rig.source.send(t.p("A"), [(t.p("A/inner/new.txt"), .fileCreated, 0)])
        XCTAssertEqual(rig.recorder.changes, [])
        rig.source.send(t.p("A/inner"), [(t.p("A/inner/new.txt"), .fileCreated, 0)])
        XCTAssertEqual(rig.recorder.changes.count, 1)
        rig.finish()
    }

    func testConfigurationChanges() {
        let t = TempDir("index")
        t.file("A/a.txt"); t.file("A/a.log"); t.file("A/build/o.o"); t.file("B/b.txt")
        let rig = Rig(tmp: t, roots: [RootConfiguration(path: t.p("A"))])
        let stable = rig.index.id(t.p("A/a.txt"))!
        XCTAssertEqual(rig.index.relativePaths(under: t.path), ["A/a.txt", "A/a.log"])

        // Add a root and change the rules.
        var rules = ExclusionRules.standard
        rules.globPatterns = ["*.log"]
        rules.skippedDirectoryNames.remove("build")
        rig.recorder.clear()
        rig.index.setConfiguration(IndexConfiguration(roots: [RootConfiguration(path: t.p("B")), RootConfiguration(path: t.p("A"))], rules: rules))
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.index.relativePaths(under: t.path), ["A/a.txt", "A/build", "A/build/o.o", "B/b.txt"])
        XCTAssertEqual(rig.index.id(t.p("A/a.txt")), stable, "a rules change keeps the ids of surviving entries")
        XCTAssertEqual(rig.index.statuses.map(\.path), [t.p("B"), t.p("A")])
        XCTAssertEqual(rig.index.statuses.map(\.state), [.idle, .idle])

        // Remove a root.
        rig.recorder.clear()
        rig.index.setConfiguration(IndexConfiguration(roots: [RootConfiguration(path: t.p("B"))], rules: rules))
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.index.relativePaths(under: t.path), ["B/b.txt"])
        XCTAssertEqual(rig.recorder.batches.first?.cause, .configuration)
        XCTAssertEqual(rig.recorder.changes.count, 4)
        XCTAssertTrue(rig.source.streams.first { $0.path == t.p("A") }!.stopped)
        // Same configuration again: nothing happens.
        rig.recorder.clear()
        rig.index.setConfiguration(IndexConfiguration(roots: [RootConfiguration(path: t.p("B"))], rules: rules))
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.recorder.batches.count, 0)
        // No roots at all, and relative / empty paths, are tolerated.
        rig.index.setConfiguration(IndexConfiguration(roots: [RootConfiguration(path: ""), RootConfiguration(path: "relative")], rules: rules))
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.index.withView { $0.count }, 0)
        XCTAssertEqual(rig.index.statuses.map(\.path), ["", "relative"], "unusable roots keep a status row")
        XCTAssertEqual(rig.index.statuses.map(\.state), [.invalidPath, .invalidPath])
        rig.index.setConfiguration(IndexConfiguration(roots: [], rules: rules))
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.index.statuses, [])
        rig.finish()
    }

    // MARK: Access denied

    func testAccessDeniedIsAStatusAndOtherRootsKeepWorking() throws {
        try XCTSkipIf(getuid() == 0)
        let t = TempDir("index")
        t.file("locked/a.txt"); t.file("open/b.txt"); t.file("open/private/c.txt")
        chmod(t.p("locked"), 0); chmod(t.p("open/private"), 0)
        defer { chmod(t.p("locked"), 0o755); chmod(t.p("open/private"), 0o755) }
        let rig = Rig(tmp: t, roots: [RootConfiguration(path: t.p("locked")), RootConfiguration(path: t.p("open")), RootConfiguration(path: t.p("absent"))])
        let s = rig.index.statuses
        XCTAssertEqual(s[0].state, .accessDenied)
        XCTAssertEqual(s[0].entryCount, 0)
        XCTAssertNil(s[0].lastScan)
        XCTAssertEqual(s[1].state, .idle)
        XCTAssertEqual(s[1].entryCount, 2)
        XCTAssertEqual(s[1].unreadableDirectoryCount, 1)
        XCTAssertEqual(s[2].state, .missing)
        XCTAssertEqual(rig.index.relativePaths(under: t.path), ["open/b.txt", "open/private"])

        // Access granted later: a rescan picks everything up.
        chmod(t.p("locked"), 0o755); chmod(t.p("open/private"), 0o755)
        rig.index.rescan(root: t.p("locked"))
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.index.statuses[0].state, .idle)
        XCTAssertEqual(rig.index.statuses[0].entryCount, 1)
        XCTAssertEqual(rig.index.statuses[1].unreadableDirectoryCount, 1, "only the requested root was rescanned")
        rig.index.rescan()
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.index.statuses[1].unreadableDirectoryCount, 0)
        XCTAssertNotNil(rig.index.id(t.p("open/private/c.txt")))

        // Access revoked while running: entries go, status says why, nothing throws.
        chmod(t.p("locked"), 0)
        rig.index.rescan(root: t.p("locked"))
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.index.statuses[0].state, .accessDenied)
        XCTAssertEqual(rig.index.statuses[0].entryCount, 0)
        XCTAssertNil(rig.index.id(t.p("locked/a.txt")))
        rig.finish()
    }

    func testRootThatIsAFile() {
        let t = TempDir("index")
        t.file("plain.txt")
        let rig = Rig(tmp: t, roots: [RootConfiguration(path: t.p("plain.txt"))])
        XCTAssertEqual(rig.status.state, .failed(errno: ENOTDIR))
        XCTAssertEqual(rig.index.withView { $0.count }, 0)
        rig.finish()
    }

    // MARK: Rescan, cancellation, stop

    func testRescanOnDemandReconcilesAndKeepsIDs() {
        let t = TempDir("index")
        t.file("keep.txt"); t.file("change.txt", "1"); t.file("d/remove.txt"); t.file("d/stay.txt")
        let rig = Rig(tmp: t)
        let keep = rig.id("keep.txt")!, change = rig.id("change.txt")!, gone = rig.id("d/remove.txt")!
        t.file("change.txt", "22"); t.remove("d/remove.txt"); t.file("d/n/added.txt")
        rig.recorder.clear()
        rig.clock.advance(10)
        rig.index.rescan(root: t.path)
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.id("keep.txt"), keep)
        XCTAssertEqual(rig.id("change.txt"), change)
        let changes = rig.recorder.changes
        XCTAssertTrue(changes.contains(.removed(gone)))
        XCTAssertTrue(changes.contains(.modified(change)))
        XCTAssertTrue(changes.contains(.added(rig.id("d/n/added.txt")!)))
        XCTAssertFalse(changes.contains(.modified(keep)))
        XCTAssertFalse(changes.contains(.added(keep)))
        XCTAssertEqual(rig.status.lastScan, rig.clock.now())
        XCTAssertEqual(rig.recorder.batches.map(\.cause), [.scan])
        // A rescan with nothing changed reports nothing.
        rig.recorder.clear()
        rig.index.rescan()
        rig.index.rescan(root: "/not/a/root")
        rig.index.waitUntilIdle()
        XCTAssertEqual(rig.recorder.changes, [])
        XCTAssertEqual(rig.source.streams.count, 1, "the stream is kept across rescans")
        rig.finish()
    }

    func testCancellationLeavesAConsistentIncompleteIndex() throws {
        let t = TempDir("index")
        let created = generateTree(at: t.path, targetEntries: 20_000)
        let storage = InMemorySnapshotStorage()
        let rig = Rig(tmp: t, rules: .none, storage: storage, start: false)
        let index = rig.index
        // Cancel from inside the first progress notification: deterministic, mid-scan.
        rig.recorder.onStatus = { statuses in
            if case .scanning(let seen, _) = statuses[0].state, seen > 0 { index.cancelScans() }
        }
        index.start()
        index.waitUntilIdle()
        XCTAssertEqual(rig.status.state, .incomplete)
        XCTAssertNil(rig.status.lastScan)
        XCTAssertFalse(rig.status.isWatching)
        let partial = rig.status.entryCount
        XCTAssertGreaterThan(partial, 0)
        XCTAssertLessThan(partial, created)
        XCTAssertEqual(rig.recorder.mirrorCount, partial + 1)
        // Consistent: every entry has a resolvable path that exists.
        index.withView { v in
            XCTAssertEqual(v.count, partial + 1)
            v.forEachEntry { id in XCTAssertTrue(FileManager.default.fileExists(atPath: v.path(of: id)!)) }
        }
        rig.recorder.onStatus = nil
        rig.finish()

        // The snapshot does not claim a finished scan: a relaunch completes the crawl,
        // keeping the ids of what was already there.
        let (_, meta) = try SnapshotCodec.decode(storage.load()!)
        XCTAssertEqual(meta.roots[0].scanComplete, false)
        let rig2 = Rig(tmp: t, rules: .none, storage: storage)
        XCTAssertEqual(rig2.status.state, .idle)
        XCTAssertEqual(rig2.status.entryCount, created)
        XCTAssertEqual(rig2.recorder.batches.first?.cause, .snapshot)
        XCTAssertEqual(rig2.recorder.batches.filter { $0.cause == .snapshot }.map(\.changes.count).reduce(0, +), partial + 1)

        // Rescan-then-cancel-before-it-starts leaves a complete root untouched.
        rig2.index.rescan()
        rig2.index.cancelScans()
        rig2.index.waitUntilIdle()
        XCTAssertEqual(rig2.status.entryCount, created)
        rig2.index.rescan()
        rig2.index.waitUntilIdle()
        XCTAssertEqual(rig2.status.state, .idle)
        rig2.finish()
    }

    func testStopIsFinalAndSafeFromACallback() {
        let t = TempDir("index")
        t.file("a.txt")
        let rig = Rig(tmp: t)
        let stream = rig.source.streams[0]
        rig.index.stop()
        rig.recorder.markStopped()
        XCTAssertTrue(stream.stopped)
        // Late events, rescans and configuration changes after stop do nothing.
        t.file("b.txt")
        stream.queue.sync { stream.handler([FileEvent(path: t.p("b.txt"), flags: .fileCreated, id: 9_999)]) }
        rig.index.rescan()
        rig.index.setConfiguration(IndexConfiguration(roots: []))
        rig.index.start()
        rig.index.waitUntilIdle()
        rig.index.stop()
        XCTAssertEqual(rig.recorder.callbacksAfterStop, 0)
        XCTAssertEqual(rig.paths, ["a.txt"], "the last state stays readable")

        // stop() called from inside the change callback: no deadlock, nothing afterwards.
        let rig2 = Rig(tmp: t, start: false)
        let index2 = rig2.index
        let done = expectation(description: "stopped from callback")
        let recorder2 = rig2.recorder
        rig2.recorder.onBatch = { _ in index2.stop(); recorder2.markStopped(); done.fulfill() }
        index2.start()
        wait(for: [done], timeout: 30)
        index2.waitUntilIdle()
        rig2.recorder.onBatch = nil
        XCTAssertEqual(rig2.recorder.callbacksAfterStop, 0)
        XCTAssertTrue(rig2.source.streams.allSatisfy { $0.stopped }, "no stream is started after stop")
        XCTAssertFalse(index2.statuses[0].isWatching)
        // stop() before start() is harmless, and start() afterwards is a no-op.
        let rig3 = Rig(tmp: t, start: false)
        rig3.index.stop()
        rig3.index.start()
        rig3.index.waitUntilIdle()
        XCTAssertEqual(rig3.recorder.batches.count, 0)
    }

    func testStopFromStatusCallbackMidScan() throws {
        let t = TempDir("index")
        generateTree(at: t.path, targetEntries: 20_000)
        let storage = InMemorySnapshotStorage()
        let rig = Rig(tmp: t, rules: .none, storage: storage, start: false)
        let index = rig.index, recorder = rig.recorder
        let stopped = expectation(description: "stopped mid-scan")
        stopped.assertForOverFulfill = false
        rig.recorder.onStatus = { statuses in
            if case .scanning(let seen, _) = statuses[0].state, seen > 0 {
                index.stop()
                recorder.markStopped()
                stopped.fulfill()
            }
        }
        index.start()
        wait(for: [stopped], timeout: 30)
        index.waitUntilIdle()
        rig.recorder.onStatus = nil
        XCTAssertEqual(recorder.callbacksAfterStop, 0, "the cancelled scan's partial changes are not delivered after stop")
        XCTAssertTrue(rig.source.streams.allSatisfy { $0.stopped })
        XCTAssertEqual(index.statuses[0].state, .incomplete)
        // The snapshot written by that stop is valid and does not claim a finished scan.
        let (table, meta) = try SnapshotCodec.decode(try XCTUnwrap(storage.load()))
        XCTAssertEqual(meta.roots.count, 1)
        XCTAssertEqual(meta.roots[0].scanComplete, false)
        XCTAssertGreaterThan(table.liveCount, 1)
        // And the next launch completes the job.
        let rig2 = Rig(tmp: t, rules: .none, storage: storage)
        XCTAssertNil(rig2.index.lastSnapshotError)
        XCTAssertEqual(rig2.status.state, .idle)
        XCTAssertEqual(rig2.status.entryCount, 20_000)
        rig2.finish()
    }

    func testEventBatchesThatChangeNothingDoNotRewriteTheSnapshot() throws {
        let t = TempDir("index")
        t.file("a.txt")
        let storage = InMemorySnapshotStorage()
        let source = FakeEventSource()
        var options = FileIndex.Options()
        options.snapshotSaveDelay = 0.05
        let index = FileIndex(configuration: IndexConfiguration(roots: [RootConfiguration(path: t.path)]), storage: storage, eventSource: source, options: options)
        index.start(); index.waitUntilIdle()
        waitFor("first save") { storage.load() != nil }
        storage.remove()
        for _ in 0..<5 { source.send(t.path, [(t.p(".git/index.lock"), .fileCreated, 0)]) }
        usleep(400_000)
        XCTAssertNil(storage.load(), "churn in an excluded folder does not trigger snapshot writes")
        t.file("b.txt")
        source.send(t.path, [(t.p("b.txt"), .fileCreated, 0)])
        waitFor("save after a real change") { storage.load() != nil }
        // The advanced event id is still persisted on stop.
        source.send(t.path, [(t.p(".git/index.lock"), .fileRemoved, 0)])
        index.stop()
        let (_, meta) = try SnapshotCodec.decode(storage.load()!)
        XCTAssertEqual(meta.roots[0].lastEventID, source.eventID)
    }

    func testStatusReadsDoNotBlockBehindAScan() {
        let t = TempDir("index")
        generateTree(at: t.path, targetEntries: 20_000)
        let rig = Rig(tmp: t, rules: .none, start: false)
        let index = rig.index
        let sawScanning = expectation(description: "status read mid-scan")
        sawScanning.assertForOverFulfill = false
        let hold = DispatchSemaphore(value: 0)
        // Block the index queue in the middle of the scan and read the status from here.
        rig.recorder.onStatus = { statuses in
            if case .scanning(let seen, _) = statuses[0].state, seen > 0 { sawScanning.fulfill(); hold.wait() }
        }
        index.start()
        wait(for: [sawScanning], timeout: 30)
        let ms = measureMilliseconds {
            if case .scanning(let seen, let fraction) = index.statuses[0].state {
                XCTAssertGreaterThan(seen, 0)
                XCTAssertNil(fraction, "first crawl: total unknown")
            } else { XCTFail("expected scanning, got \(index.statuses[0].state)") }
        }
        XCTAssertLessThan(ms, 1_000)
        rig.recorder.onStatus = nil
        hold.signal()
        index.waitUntilIdle()
        XCTAssertEqual(rig.status.state, .idle)
        // On a rescan the fraction is estimated against the previous count.
        let collected = Locked<[Double]>([])
        rig.recorder.onStatus = { statuses in
            if case .scanning(_, let f?) = statuses[0].state { collected.withLock { $0.append(f) } }
        }
        index.rescan()
        index.waitUntilIdle()
        let fractions = collected.withLock { $0 }
        XCTAssertFalse(fractions.isEmpty)
        XCTAssertTrue(fractions.allSatisfy { $0 >= 0 && $0 <= 0.99 })
        XCTAssertEqual(fractions, fractions.sorted())
        rig.recorder.onStatus = nil
        rig.finish()
    }

    func testLargeChangeSetsAreChunked() {
        let t = TempDir("index")
        let created = generateTree(at: t.path, targetEntries: 3_000)
        var options = FileIndex.Options()
        options.maximumBatchSize = 1_000
        options.snapshotSaveDelay = nil
        let index = FileIndex(configuration: IndexConfiguration(roots: [RootConfiguration(path: t.path)], rules: .none), storage: nil, eventSource: nil, options: options)
        let recorder = Recorder()
        index.consumer = recorder
        index.start(); index.waitUntilIdle()
        XCTAssertEqual(recorder.batches.count, 4)
        XCTAssertTrue(recorder.batches.allSatisfy { $0.changes.count <= 1_000 })
        XCTAssertEqual(recorder.batches.map(\.sequence), [1, 2, 3, 4])
        XCTAssertEqual(recorder.changes.count, created + 1)
        XCTAssertEqual(recorder.mirrorCount, created + 1)
        index.stop()
    }

    // MARK: Snapshot and relaunch

    func testRelaunchFromSnapshotReplaysInsteadOfCrawling() throws {
        let t = TempDir("index")
        t.file("a.txt"); t.file("d/b.txt"); t.file("d/e/c.txt")
        let snapshotDirectory = TempDir("snap")
        let storage = DirectorySnapshotStorage(directory: snapshotDirectory.url)
        let source = FakeEventSource()
        let rig = Rig(tmp: t, storage: storage, source: source)
        rig.tmp.file("live.txt")
        rig.send([("live.txt", .fileCreated, 0)])
        let ids = rig.index.withView { v -> [String: EntryID] in
            var m: [String: EntryID] = [:]
            v.forEachEntry { m[v.path(of: $0)!] = $0 }
            return m
        }
        let lastScan = rig.status.lastScan
        let storedID = source.eventID
        rig.finish()
        XCTAssertNotNil(try storage.load())

        // While "not running": changes happen, the event counter advances.
        t.file("while-away.txt"); t.remove("a.txt")
        source.eventID += 50

        let rig2 = Rig(tmp: t, storage: storage, source: source, start: false)
        rig2.clock.advance(3_600)
        rig2.index.start(); rig2.index.waitUntilIdle()
        XCTAssertNil(rig2.index.lastSnapshotError)
        // Restored, not crawled: one snapshot batch, parents first, the same ids.
        XCTAssertEqual(rig2.recorder.batches.map(\.cause), [.snapshot])
        XCTAssertNil(rig2.recorder.batches[0].root)
        XCTAssertEqual(rig2.recorder.batches[0].changes.count, ids.count)
        let ids2 = rig2.index.withView { v -> [String: EntryID] in
            var m: [String: EntryID] = [:]
            v.forEachEntry { m[v.path(of: $0)!] = $0 }
            return m
        }
        XCTAssertEqual(ids2, ids)
        XCTAssertEqual(rig2.status.state, .idle)
        XCTAssertEqual(rig2.status.entryCount, 6)
        XCTAssertEqual(rig2.status.lastScan, lastScan, "no new scan happened")
        // The stream resumes from the stored id, so the system replays what was missed.
        let stream = source.liveStream(for: t.path)!
        XCTAssertEqual(stream.since, storedID)
        XCTAssertNotNil(rig2.id("a.txt"), "not yet reconciled: that is the replay's job")
        rig2.send([("while-away.txt", .fileCreated, 0), ("a.txt", .fileRemoved, 0), ("", .historyDone, 0)])
        XCTAssertEqual(rig2.paths, ["d", "d/b.txt", "d/e", "d/e/c.txt", "live.txt", "while-away.txt"])
        XCTAssertEqual(rig2.id("d/e/c.txt"), ids[t.p("d/e/c.txt")])
        rig2.finish()
    }

    func testRelaunchRescansWhenEventHistoryIsUnusable() throws {
        func scenario(_ label: String, useSourceOnRelaunch: Bool = true, _ breakHistory: (FakeEventSource) -> Void) throws {
            let t = TempDir("index")
            t.file("a.txt"); t.file("keep.txt")
            let storage = InMemorySnapshotStorage()
            let source = FakeEventSource()
            let rig = Rig(tmp: t, storage: storage, source: source)
            let keep = rig.id("keep.txt")!
            rig.finish()
            t.file("while-away.txt"); t.remove("a.txt")
            breakHistory(source)
            let rig2 = Rig(tmp: t, storage: storage, source: source, useSource: useSourceOnRelaunch)
            XCTAssertEqual(rig2.paths, ["keep.txt", "while-away.txt"], label)
            XCTAssertEqual(rig2.id("keep.txt"), keep, "\(label): ids survive the reconciling rescan")
            XCTAssertEqual(rig2.recorder.batches.map(\.cause), [.snapshot, .scan], label)
            XCTAssertEqual(rig2.status.state, .idle, label)
            if useSourceOnRelaunch {
                XCTAssertEqual(rig2.status.lastEventID, source.eventID, label)
                XCTAssertEqual(source.liveStream(for: t.path)?.since, source.eventID, label)
            } else {
                XCTAssertFalse(rig2.status.isWatching)
            }
            rig2.finish()
        }
        try scenario("history UUID changed") { $0.uuid = "ANOTHER-UUID" }
        try scenario("volume keeps no history") { $0.uuid = nil }
        try scenario("stored id is ahead of the system (counter reset)") { $0.eventID = 3 }
        try scenario("no event source", useSourceOnRelaunch: false) { _ in }
    }

    func testRelaunchWithChangedRulesOrRoots() throws {
        let t = TempDir("index")
        t.file("A/a.txt"); t.file("A/a.log"); t.file("B/b.txt")
        let storage = InMemorySnapshotStorage()
        let source = FakeEventSource()
        let rig = Rig(tmp: t, roots: [RootConfiguration(path: t.p("A")), RootConfiguration(path: t.p("B"))], storage: storage, source: source)
        let a = rig.index.id(t.p("A/a.txt"))!
        rig.finish()
        var rules = ExclusionRules.standard
        rules.globPatterns = ["*.log"]
        // B is no longer configured; A's rules changed.
        let rig2 = Rig(tmp: t, roots: [RootConfiguration(path: t.p("A"))], rules: rules, storage: storage, source: source)
        XCTAssertEqual(rig2.index.relativePaths(under: t.path), ["A/a.txt"])
        XCTAssertEqual(rig2.index.id(t.p("A/a.txt")), a)
        XCTAssertEqual(rig2.recorder.batches.map(\.cause), [.snapshot, .scan])
        XCTAssertEqual(rig2.recorder.batches[0].changes.count, 3, "the dropped root never reaches the consumer")
        rig2.finish()
    }

    func testCorruptSnapshotIsIgnored() throws {
        let t = TempDir("index")
        t.file("a.txt")
        for garbage in [Data(), Data("garbage".utf8), Data(repeating: 0xFF, count: 10_000)] {
            let storage = InMemorySnapshotStorage(garbage)
            let rig = Rig(tmp: t, storage: storage)
            XCTAssertEqual(rig.paths, ["a.txt"])
            XCTAssertEqual(rig.status.state, .idle)
            XCTAssertNotNil(rig.index.lastSnapshotError)
            XCTAssertEqual(rig.recorder.batches.map(\.cause), [.scan])
            rig.finish()
            XCTAssertNoThrow(try SnapshotCodec.decode(storage.load()!), "a good snapshot replaced the bad one")
        }
        // A truncated real snapshot.
        let storage = InMemorySnapshotStorage()
        Rig(tmp: t, storage: storage).finish()
        let good = storage.load()!
        storage.save(good.prefix(good.count - 7))
        let rig = Rig(tmp: t, storage: storage)
        XCTAssertEqual(rig.paths, ["a.txt"])
        XCTAssertNotNil(rig.index.lastSnapshotError)
        rig.finish()
    }

    func testSnapshotSavedAfterDelayAndOnDemand() throws {
        let t = TempDir("index")
        t.file("a.txt")
        let storage = InMemorySnapshotStorage()
        var options = FileIndex.Options()
        options.snapshotSaveDelay = 0.05
        let index = FileIndex(configuration: IndexConfiguration(roots: [RootConfiguration(path: t.path)]), storage: storage, eventSource: FakeEventSource(), options: options)
        index.start(); index.waitUntilIdle()
        waitFor("debounced snapshot save") { storage.load() != nil }
        let (table, meta) = try SnapshotCodec.decode(storage.load()!)
        XCTAssertEqual(table.liveCount, 2)
        XCTAssertEqual(meta.roots[0].scanComplete, true)
        XCTAssertEqual(meta.roots[0].lastEventID, 1_000)
        storage.remove()
        index.saveSnapshot()
        XCTAssertNotNil(storage.load())
        index.stop()
        // An index that was never started writes nothing.
        let untouched = InMemorySnapshotStorage()
        let idle = FileIndex(configuration: IndexConfiguration(roots: [RootConfiguration(path: t.path)]), storage: untouched, eventSource: nil)
        idle.saveSnapshot(); idle.stop()
        XCTAssertNil(untouched.load())
    }

    func testIDReuseOrderingAndNameArenaCompaction() throws {
        let t = TempDir("index")
        let storage = InMemorySnapshotStorage()
        let rig = Rig(tmp: t, storage: storage)
        // Churn: create and delete many files; ids are recycled, the mirror stays exact.
        for round in 0..<20 {
            for i in 0..<50 { t.file("round-\(round)-file-with-a-longish-name-\(i).txt") }
            rig.send([("", FileEventFlags(rawValue: 0), 0)])
            for i in 0..<50 { t.remove("round-\(round)-file-with-a-longish-name-\(i).txt") }
            rig.send([("", FileEventFlags(rawValue: 0), 0)])
        }
        t.file("final.txt")
        rig.send([("final.txt", .fileCreated, 0)])
        rig.index.withView { v in
            XCTAssertEqual(v.count, 2)
            XCTAssertLessThanOrEqual(v.idUpperBound, 52, "freed ids are reused instead of growing without bound")
        }
        let arenaBefore = rig.index.withView { $0.nameArenaByteCount }
        rig.index.saveSnapshot() // compacts the name arena
        let arenaAfter = rig.index.withView { $0.nameArenaByteCount }
        XCTAssertLessThan(arenaAfter, arenaBefore / 10)
        XCTAssertEqual(rig.paths, ["final.txt"])
        rig.finish()
    }
}
