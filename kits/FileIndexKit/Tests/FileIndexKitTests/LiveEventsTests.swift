import Foundation
import XCTest
@testable import FileIndexKit

/// End-to-end tests with the real FSEvents service, in temp directories only. Delivery is
/// asynchronous, so every assertion polls for the final state with a generous timeout.
final class LiveEventsTests: XCTestCase {
    private func makeIndex(_ t: TempDir, storage: SnapshotStorage? = nil, rules: ExclusionRules = .standard, root: String? = nil) -> (FileIndex, Recorder) {
        var options = FileIndex.Options()
        options.eventLatency = 0.05
        options.snapshotSaveDelay = nil
        let index = FileIndex(
            configuration: IndexConfiguration(roots: [RootConfiguration(path: root ?? t.path)], rules: rules),
            storage: storage, eventSource: FSEventsSource(), options: options)
        let recorder = Recorder()
        index.consumer = recorder
        index.start()
        index.waitUntilIdle()
        return (index, recorder)
    }

    func testSourceBasics() {
        let source = FSEventsSource()
        XCTAssertGreaterThan(source.currentEventID(), 0)
        let t = TempDir("live")
        XCTAssertNotNil(source.historyUUID(forPath: t.path), "the temp volume keeps an event history")
        XCTAssertNil(source.historyUUID(forPath: t.p("does-not-exist")))

        // Raw stream: file-level events with inodes.
        let received = Locked<[FileEvent]>([])
        let queue = DispatchQueue(label: "test.fsevents")
        let stream = source.makeStream(path: t.path, sinceEventID: nil, latency: 0.05, queue: queue) { events in
            received.withLock { $0.append(contentsOf: events) }
        }
        XCTAssertNotNil(stream)
        usleep(200_000) // let the stream attach before making changes
        t.file("raw.txt")
        let ino = inode(t.p("raw.txt"))
        waitFor("raw event") { received.withLock { $0.contains { $0.path == t.p("raw.txt") } } }
        let event = received.withLock { $0.first { $0.path == t.p("raw.txt") }! }
        XCTAssertTrue(event.flags.contains(.itemIsFile))
        XCTAssertTrue(event.flags.contains(.itemCreated))
        XCTAssertEqual(event.fileID, ino, "extended data carries the inode")
        XCTAssertGreaterThan(event.id, 0)
        stream?.flush()
        stream?.stop()
        stream?.stop() // idempotent
        queue.sync {}
        let countAfterStop = received.withLock { $0.count }
        t.file("after-stop.txt")
        usleep(300_000)
        queue.sync {}
        XCTAssertEqual(received.withLock { $0.count }, countAfterStop, "no events after stop")
    }

    func testLiveFileLifecycle() {
        let t = TempDir("live")
        t.file("existing.txt", "1")
        let (index, recorder) = makeIndex(t)
        XCTAssertTrue(index.statuses[0].isWatching)
        usleep(200_000)

        t.file("created.txt", "hello")
        waitFor("create") { index.id(t.p("created.txt")) != nil }
        let id = index.id(t.p("created.txt"))!

        t.file("created.txt", "hello, longer")
        waitFor("modify") { index.record(t.p("created.txt"))?.size == 13 }
        XCTAssertEqual(index.id(t.p("created.txt")), id)

        usleep(300_000) // let the create/modify events drain so the rename stands alone
        t.move("created.txt", "renamed.txt")
        waitFor("rename") { index.id(t.p("renamed.txt")) != nil && index.id(t.p("created.txt")) == nil }
        XCTAssertEqual(index.id(t.p("renamed.txt")), id, "a live rename keeps the entry id")
        XCTAssertTrue(recorder.changes.contains { if case .renamed(id, "created.txt", _) = $0 { return true } else { return false } })

        t.remove("renamed.txt")
        waitFor("delete") { index.id(t.p("renamed.txt")) == nil }
        XCTAssertEqual(index.relativePaths(under: t.path), ["existing.txt"])
        waitFor("status settles") { index.statuses[0].entryCount == 1 }
        XCTAssertGreaterThan(index.statuses[0].lastEventID ?? 0, 0)
        index.stop()
        XCTAssertEqual(recorder.problems, [])
    }

    func testLiveFoldersPackagesAndExclusions() {
        let t = TempDir("live")
        t.file("proj/main.c")
        t.file("App.app/Contents/Info.plist")
        let (index, recorder) = makeIndex(t)
        usleep(200_000)

        // Excluded and package-interior activity, then a marker file to know events flowed.
        t.file("proj/.git/HEAD")
        t.file("proj/node_modules/x/index.js")
        t.file("App.app/Contents/Resources/icon.png")
        t.file(".hidden-file")
        t.file("marker-1.txt")
        waitFor("marker 1") { index.id(t.p("marker-1.txt")) != nil }
        XCTAssertEqual(index.relativePaths(under: t.path), ["proj", "proj/main.c", "App.app", "marker-1.txt"])
        XCTAssertFalse(recorder.changes.contains { change in
            if case .added(let id) = change, let p = index.withView({ $0.path(of: id) }) {
                return p.contains(".git") || p.contains("node_modules") || p.contains("Contents")
            }
            return false
        })

        // A whole tree created at once.
        t.file("tree/a/b/c/deep.txt"); t.file("tree/a/sibling.txt"); t.file("tree/New.app/Contents/x")
        waitFor("tree") {
            index.relativePaths(under: t.path).isSuperset(of: ["tree", "tree/a", "tree/a/b", "tree/a/b/c", "tree/a/b/c/deep.txt", "tree/a/sibling.txt", "tree/New.app"])
        }
        XCTAssertNil(index.id(t.p("tree/New.app/Contents")))
        XCTAssertEqual(index.record(t.p("tree/New.app"))?.kind, .package)

        // Folder rename: descendants keep their ids.
        usleep(300_000)
        let deep = index.id(t.p("tree/a/b/c/deep.txt"))!
        let folder = index.id(t.p("tree/a"))!
        t.move("tree/a", "tree/z")
        waitFor("folder rename") { index.id(t.p("tree/z/b/c/deep.txt")) != nil && index.id(t.p("tree/a")) == nil }
        XCTAssertEqual(index.id(t.p("tree/z")), folder)
        XCTAssertEqual(index.id(t.p("tree/z/b/c/deep.txt")), deep)

        // Folder delete.
        t.remove("tree")
        waitFor("folder delete") { index.id(t.p("tree")) == nil }
        XCTAssertEqual(index.relativePaths(under: t.path), ["proj", "proj/main.c", "App.app", "marker-1.txt"])
        index.stop()
        XCTAssertEqual(recorder.problems, [])
    }

    func testLiveFolderRenameInterleavedWithChangesInside() {
        let t = TempDir("live")
        t.file("F/a.txt"); t.file("F/sub/deep.txt")
        let (index, recorder) = makeIndex(t)
        usleep(300_000)
        let a = index.id(t.p("F/a.txt"))!, deep = index.id(t.p("F/sub/deep.txt"))!
        // No pauses: a change inside, the rename, and a change under the new name.
        t.file("F/x.txt")
        t.move("F", "G")
        t.file("G/y.txt")
        let expected: Set<String> = ["G", "G/a.txt", "G/x.txt", "G/y.txt", "G/sub", "G/sub/deep.txt"]
        waitFor("interleaved rename converges") { index.relativePaths(under: t.path) == expected }
        XCTAssertEqual(index.id(t.p("G/a.txt")), a, "contents keep their ids across the folder rename")
        XCTAssertEqual(index.id(t.p("G/sub/deep.txt")), deep)
        index.stop()
        XCTAssertEqual(recorder.problems, [])
    }

    func testLiveBurstConverges() {
        let t = TempDir("live")
        let (index, recorder) = makeIndex(t)
        usleep(200_000)
        for i in 0..<300 { t.file("burst/f-\(i).txt") }
        for i in 0..<300 where i % 3 == 0 { t.remove("burst/f-\(i).txt") }
        for i in 0..<300 where i % 3 == 1 { t.move("burst/f-\(i).txt", "burst/g-\(i).txt") }
        var expected: Set<String> = ["burst"]
        for i in 0..<300 {
            if i % 3 == 1 { expected.insert("burst/g-\(i).txt") } else if i % 3 == 2 { expected.insert("burst/f-\(i).txt") }
        }
        waitFor("burst converges") { index.relativePaths(under: t.path) == expected }
        waitFor("count settles") { index.statuses[0].entryCount == expected.count }
        index.stop()
        XCTAssertEqual(recorder.problems, [])
        XCTAssertLessThan(recorder.batches.count, 300, "events arrive batched, not one batch per file")
    }

    func testRelaunchReplaysEventsMissedWhileStopped() throws {
        let t = TempDir("live")
        t.file("a.txt"); t.file("d/b.txt"); t.file("gone.txt")
        let snapshotDirectory = TempDir("live-snap")
        let storage = DirectorySnapshotStorage(directory: snapshotDirectory.url)
        let (first, _) = makeIndex(t, storage: storage)
        usleep(300_000)
        t.file("seen-live.txt")
        waitFor("live event") { first.id(t.p("seen-live.txt")) != nil }
        let stableID = first.id(t.p("d/b.txt"))!
        let firstScan = first.statuses[0].lastScan
        first.stop()
        let (_, meta) = try SnapshotCodec.decode(try XCTUnwrap(try storage.load()))
        XCTAssertEqual(meta.roots[0].scanComplete, true)
        XCTAssertNotNil(meta.roots[0].lastEventID)
        XCTAssertNotNil(meta.roots[0].volumeUUID)

        // Changes while nothing is watching.
        t.file("while-stopped.txt"); t.remove("gone.txt"); t.file("d/new/deep.txt"); t.move("a.txt", "a-renamed.txt")
        usleep(500_000)

        let (second, recorder) = makeIndex(t, storage: storage)
        XCTAssertEqual(recorder.batches.first?.cause, .snapshot)
        let expected: Set<String> = ["a-renamed.txt", "d", "d/b.txt", "d/new", "d/new/deep.txt", "seen-live.txt", "while-stopped.txt"]
        waitFor("replay of missed events") { second.relativePaths(under: t.path) == expected }
        XCTAssertEqual(second.id(t.p("d/b.txt")), stableID, "ids survive the relaunch")
        XCTAssertEqual(second.statuses[0].lastScan, firstScan, "caught up by replay, without a rescan")
        XCTAssertFalse(recorder.batches.contains { $0.cause == .scan })
        second.stop()
        XCTAssertEqual(recorder.problems, [])
    }

    func testRootCreatedAndRemovedWhileWatching() {
        let t = TempDir("live")
        let rootPath = t.p("later")
        let (index, recorder) = makeIndex(t, root: rootPath)
        XCTAssertEqual(index.statuses[0].state, .missing)
        usleep(200_000)
        t.file("later/inside.txt")
        waitFor("root appears") { index.statuses[0].state == .idle && index.id(rootPath + "/inside.txt") != nil }
        usleep(300_000)
        t.remove("later")
        waitFor("root disappears") { index.statuses[0].state == .missing }
        XCTAssertEqual(index.withView { $0.count }, 0)
        index.stop()
        XCTAssertEqual(recorder.problems, [])
    }
}
