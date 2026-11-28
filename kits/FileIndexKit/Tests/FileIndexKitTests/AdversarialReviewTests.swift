import Foundation
import XCTest
@testable import FileIndexKit

// Tests written by an adversarial review: each one pinned a real defect of the kit as it was
// reviewed, and all of them pass now. They are kept unchanged as regression tests; the tests
// added while fixing those defects are in ReviewFixTests.swift. Temp directories only.

/// What is really on disk under `root` according to a fresh crawl with the standard rules.
private func diskPaths(_ root: String, rules: ExclusionRules = .standard) -> Set<String> {
    Crawler.crawl(root: root, rules: rules).relativePaths
}

private typealias Rig = FileIndexTests.Rig

final class AdversarialReviewTests: XCTestCase {

    // MARK: 1. A folder replaced by another folder of the same name within one batch

    /// The classic atomic directory swap (`mv current previous && mv next current`). Both
    /// renames land in one FSEvents batch (the kit deliberately leaves NoDefer off for that).
    /// The index keeps the OLD children under `current` and never learns the new ones:
    /// `current` exists before and after with the same kind, so the single-level diff of the
    /// parent sees nothing to do for it, and the rename hints are only used for pairing.
    func testFolderSwapInOneBatch_injectedEvents() {
        let t = TempDir("adv-swap")
        t.file("current/old-release.txt")
        t.file("current/shared.txt", "old")
        t.file("next/new-release.txt")
        t.file("next/shared.txt", "new, longer")
        let rig = Rig(tmp: t)
        XCTAssertEqual(rig.paths, diskPaths(t.path))

        let inoCurrent = inode(t.p("current")), inoNext = inode(t.p("next"))
        t.move("current", "previous")
        t.move("next", "current")
        rig.send([
            ("current", .dirRenamed, inoCurrent), ("previous", .dirRenamed, inoCurrent),
            ("next", .dirRenamed, inoNext), ("current", .dirRenamed, inoNext),
        ])
        XCTAssertEqual(rig.paths, diskPaths(t.path), "index must match the disk after a folder swap")
        XCTAssertNil(rig.id("current/old-release.txt"), "ghost entry: this file now lives in previous/")
        XCTAssertNotNil(rig.id("current/new-release.txt"), "the new contents of current/ are missing")
        XCTAssertEqual(rig.index.record(t.p("current/shared.txt"))?.size, 11, "stale metadata under the swapped folder")
        rig.finish()
    }

    /// Same defect, simpler shape: `mv proj proj-old && mkdir proj`. The fresh, empty `proj`
    /// keeps every entry of the old one in the index.
    func testFolderMovedAwayAndRecreatedEmptyInOneBatch_injectedEvents() {
        let t = TempDir("adv-recreate")
        t.file("proj/src/main.swift")
        t.file("proj/README.md")
        let rig = Rig(tmp: t)
        let inoProj = inode(t.p("proj"))
        t.move("proj", "proj-old")
        t.dir("proj")
        rig.send([
            ("proj", .dirRenamed, inoProj), ("proj-old", .dirRenamed, inoProj),
            ("proj", .dirCreated, inode(t.p("proj"))),
        ])
        XCTAssertEqual(rig.paths, diskPaths(t.path), "the recreated, empty proj/ still lists the old contents")
        rig.finish()
    }

    /// The same swap against the real FSEvents service: no injected events, no fake.
    func testFolderSwapInOneBatch_realFSEvents() {
        let t = TempDir("adv-live-swap")
        t.file("current/old-release.txt")
        t.file("next/new-release.txt")
        var options = FileIndex.Options()
        options.eventLatency = 0.05
        options.snapshotSaveDelay = nil
        let index = FileIndex(
            configuration: IndexConfiguration(roots: [RootConfiguration(path: t.path)]),
            storage: nil, eventSource: FSEventsSource(), options: options)
        index.start(); index.waitUntilIdle()
        usleep(300_000)

        t.move("current", "previous")
        t.move("next", "current")
        // `previous` appearing proves the batch with the renames was processed.
        waitFor("swap events processed") { index.id(t.p("previous")) != nil && index.id(t.p("next")) == nil }
        usleep(1_000_000) // generous settle time: nothing further is coming
        index.flushEvents()
        usleep(500_000)
        XCTAssertEqual(index.relativePaths(under: t.path), diskPaths(t.path),
                       "after a live folder swap the index shows the old contents under the new folder")
        index.stop()
    }

    /// The same swap done while the app is not running, the two renames a full second apart.
    /// On relaunch the history replay delivers both in one batch, so the defect does not need
    /// a 150 ms coincidence: any "moved away, then something else took the name" sequence that
    /// happened between two launches is replayed this way.
    func testFolderSwapWhileStopped_replayedOnRelaunch_realFSEvents() throws {
        let t = TempDir("adv-live-relaunch")
        t.file("current/old-release.txt")
        t.file("next/new-release.txt")
        let snapshots = TempDir("adv-live-relaunch-snap")
        let storage = DirectorySnapshotStorage(directory: snapshots.url)
        func launch() -> (FileIndex, Recorder) {
            var options = FileIndex.Options()
            options.eventLatency = 0.05
            options.snapshotSaveDelay = nil
            let index = FileIndex(
                configuration: IndexConfiguration(roots: [RootConfiguration(path: t.path)]),
                storage: storage, eventSource: FSEventsSource(), options: options)
            let recorder = Recorder()
            index.consumer = recorder
            index.start(); index.waitUntilIdle()
            return (index, recorder)
        }
        let (first, _) = launch()
        usleep(300_000)
        first.stop()

        t.move("current", "previous")
        sleep(1)
        t.move("next", "current")
        usleep(700_000)

        let (second, recorder) = launch()
        waitFor("replay of the renames") { second.id(t.p("previous")) != nil && second.id(t.p("next")) == nil }
        usleep(1_000_000)
        try XCTSkipIf(recorder.batches.contains { $0.cause == .scan }, "the relaunch rescanned instead of replaying")
        XCTAssertEqual(second.relativePaths(under: t.path), diskPaths(t.path),
                       "after replaying a folder swap that happened while stopped, current/ lists the old contents")
        second.stop()
    }

    // MARK: 2. A demanded full rescan is lost when stop()/cancelScans() lands during the batch

    /// A long batch (churn under an excluded folder) that ends with a demand for a full rescan.
    private func rescanDemandingBatch(_ t: TempDir, _ source: FakeEventSource) -> [FileEvent] {
        var events: [FileEvent] = []
        events.reserveCapacity(60_001)
        var id = source.eventID
        for i in 0..<60_000 {
            id += 1
            events.append(FileEvent(path: t.p("proj/node_modules/pkg/file-\(i % 97).js"), flags: .fileModified, id: id))
        }
        id += 1
        events.append(FileEvent(path: t.path, flags: .rootChanged, id: id))
        source.eventID = id
        return events
    }

    /// Delivers `events` on the index queue like the fake source does, and runs `interference`
    /// on another thread 2 ms after the handler has started. Returns how long the handler ran.
    private func deliver(_ events: [FileEvent], to stream: FakeEventSource.Stream,
                         interference: @escaping @Sendable () -> Void) -> Double {
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue(label: "adv.interference").async {
            started.wait()
            usleep(2_000)
            interference()
            finished.signal()
        }
        var milliseconds = 0.0
        stream.queue.sync {
            started.signal()
            let t0 = DispatchTime.now().uptimeNanoseconds
            stream.handler(events)
            milliseconds = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
        }
        finished.wait()
        return milliseconds
    }

    /// A batch that demands a full rescan (RootChanged here; the same for an event-id wrap,
    /// mount/unmount, a change to the root itself) first advances the stored event id and only
    /// then runs the rescan with the batch's cancellation flag. If `stop()` (which cancels) is
    /// called from another thread while the batch is being parsed, the rescan returns at once,
    /// `scanComplete` stays true, and the snapshot is saved as "complete up to this event id".
    /// The next launch replays from that id and never does the rescan the event asked for.
    func testRescanDemandedByEventsSurvivesStopDuringTheBatch() throws {
        let t = TempDir("adv-lost-rescan")
        t.file("a.txt")
        let storage = InMemorySnapshotStorage()
        let source = FakeEventSource()
        let rig = Rig(tmp: t, storage: storage, source: source)
        XCTAssertEqual(rig.paths, ["a.txt"])

        // Something changed on disk that no file-level event describes: exactly the situation
        // RootChanged / dropped events stand for.
        t.file("appeared-without-an-event.txt")

        let events = rescanDemandingBatch(t, source)
        let stream = try XCTUnwrap(source.liveStream(for: t.path))
        let index = rig.index
        let milliseconds = deliver(events, to: stream) { index.stop() }
        try XCTSkipIf(milliseconds < 6, "batch took \(milliseconds) ms: stop() may not have landed inside it")

        let (_, meta) = try SnapshotCodec.decode(try XCTUnwrap(storage.load()))
        XCTAssertFalse(meta.roots[0].scanComplete && meta.roots[0].lastEventID == source.eventID,
                       "snapshot claims a complete scan up to the RootChanged event, whose rescan never ran")

        // Relaunch on the same snapshot and event history.
        let second = Rig(tmp: t, storage: storage, source: source)
        XCTAssertEqual(second.paths, diskPaths(t.path),
                       "the rescan demanded by RootChanged was dropped for good: the relaunch replays from after it")
        second.finish()
    }

    /// The in-session half of the same defect: `cancelScans()` during such a batch leaves the
    /// root `.idle` although the rescan the events demanded never happened.
    func testCancelledEventDemandedRescanIsNotReportedIdle() throws {
        let t = TempDir("adv-cancel-rescan")
        t.file("a.txt")
        let source = FakeEventSource()
        let rig = Rig(tmp: t, source: source)
        t.file("appeared-without-an-event.txt")
        let events = rescanDemandingBatch(t, source)
        let stream = try XCTUnwrap(source.liveStream(for: t.path))
        let index = rig.index
        let milliseconds = deliver(events, to: stream) { index.cancelScans() }
        try XCTSkipIf(milliseconds < 6, "batch took \(milliseconds) ms: the cancel may not have landed inside it")
        rig.index.waitUntilIdle()
        let upToDate = rig.paths == diskPaths(t.path)
        XCTAssertTrue(upToDate || rig.status.state == .incomplete,
                      "the rescan was cancelled and the index is stale, yet the root reports \(rig.status.state)")
        rig.finish()
    }

    // MARK: 3. A rule change whose rescan is cancelled is reported as idle

    /// `cancelScans()` documents: "the affected roots are marked `.incomplete`". A rescan that
    /// was queued by a rule change and cancelled before it began leaves the root `.idle` while
    /// the index still reflects the OLD rules.
    func testRuleChangeWithCancelledRescanIsNotReportedIdle() {
        let t = TempDir("adv-rules")
        t.file("build/output.o")
        t.file("keep.txt")
        let rig = Rig(tmp: t)
        XCTAssertEqual(rig.paths, ["keep.txt"])
        var relaxed = ExclusionRules.standard
        relaxed.skippedDirectoryNames.remove("build")
        rig.index.setConfiguration(IndexConfiguration(roots: [RootConfiguration(path: t.path)], rules: relaxed))
        // Runs on the index queue after the configuration was applied and before the queued
        // rescan starts, so the cancellation deterministically hits the queued scan.
        rig.index.withView { _ in rig.index.cancelScans() }
        rig.index.waitUntilIdle()
        let reflectsNewRules = rig.paths == diskPaths(t.path, rules: relaxed)
        XCTAssertTrue(reflectsNewRules || rig.status.state == .incomplete,
                      "index still follows the old rules (\(rig.paths.sorted())) but the root reports \(rig.status.state)")
        rig.finish()
    }

    // MARK: 4. Id stability: a move into a folder created in the same batch

    /// "New Folder with Selection" in Finder, or `mkdir new && mv a.txt new/`: the destination
    /// event names a folder the index has not seen yet, so its rename hint is thrown away and
    /// the file comes back as remove + add with a new id, although it never left the root.
    /// README: ids are "stable across renames, moves inside a root"; the only exceptions it
    /// lists are a rename split across batches and a move between roots.
    func testMoveIntoFolderCreatedInTheSameBatchKeepsTheID() {
        let t = TempDir("adv-move-new")
        t.file("a.txt", "payload")
        let rig = Rig(tmp: t)
        let id = rig.id("a.txt")!
        let ino = inode(t.p("a.txt"))
        t.dir("new")
        t.move("a.txt", "new/a.txt")
        rig.recorder.clear()
        rig.send([
            ("new", .dirCreated, inode(t.p("new"))),
            ("a.txt", .fileRenamed, ino), ("new/a.txt", .fileRenamed, ino),
        ])
        XCTAssertEqual(rig.paths, ["new", "new/a.txt"])
        XCTAssertEqual(rig.id("new/a.txt"), id, "the file was moved inside the root in one batch; its id must survive")
        XCTAssertFalse(rig.recorder.changes.contains(.removed(id)), "reported as removed + added instead of renamed")
        rig.finish()
    }

    // MARK: 5. Per-root status for roots the kit rejects

    /// The index-management screen shows one row per configured folder. A root the kit cannot
    /// use (a relative path, an unexpanded "~") is in `statuses` before `start()` and silently
    /// disappears afterwards: no state, no error, nothing for the screen to show.
    func testUnusableRootStillHasAStatus() {
        let t = TempDir("adv-status")
        t.file("a.txt")
        var options = FileIndex.Options()
        options.snapshotSaveDelay = nil
        let index = FileIndex(
            configuration: IndexConfiguration(roots: [
                RootConfiguration(path: "~/FileIndexKit-adversarial-does-not-exist"),
                RootConfiguration(path: t.path),
            ]),
            storage: nil, eventSource: nil, options: options)
        XCTAssertEqual(index.statuses.map(\.path), ["~/FileIndexKit-adversarial-does-not-exist", t.path])
        index.start(); index.waitUntilIdle()
        XCTAssertEqual(index.statuses.map(\.path), ["~/FileIndexKit-adversarial-does-not-exist", t.path],
                       "a configured root vanished from the per-root status list")
        index.stop()
    }

    // MARK: 6. A nested root that is missing at start and configured through a symlinked spelling

    /// README: "A root nested inside another root is indexed once, under the inner root."
    /// Nesting is decided once, by string prefix, from paths canonicalised at configuration
    /// time. An inner root that does not exist yet cannot be canonicalised, so if it is spelled
    /// through a symlink (here /var -> /private/var, the spelling Foundation itself hands out
    /// for the temp directory) it is not recognised as nested. When the folder appears, the
    /// scan re-resolves the inner root to its canonical path and indexes it, while the outer
    /// root indexes the same folder too: every file in it is in the index twice.
    func testNestedRootMissingAtStartIsIndexedOnlyOnce() throws {
        let t = TempDir("adv-nested")
        t.file("outer.txt")
        try XCTSkipUnless(t.path.hasPrefix("/private/var/"), "needs the /var -> /private/var symlink spelling")
        let innerCanonical = t.p("inner")
        let innerAsConfigured = String(innerCanonical.dropFirst("/private".count)) // /var/folders/...
        var options = FileIndex.Options()
        options.snapshotSaveDelay = nil
        let index = FileIndex(
            configuration: IndexConfiguration(roots: [
                RootConfiguration(path: t.path), RootConfiguration(path: innerAsConfigured),
            ]),
            storage: nil, eventSource: nil, options: options)
        index.start(); index.waitUntilIdle()
        XCTAssertEqual(index.statuses.map(\.state), [.idle, .missing])

        t.file("inner/doc.txt")
        index.rescan(); index.waitUntilIdle()
        let hits = index.withView { view -> [String] in
            var out: [String] = []
            view.forEachEntry { id in if view.name(of: id) == "doc.txt" { out.append(view.path(of: id)!) } }
            return out
        }
        XCTAssertEqual(hits, [innerCanonical + "/doc.txt"], "the same file is indexed once per root")
        XCTAssertEqual(index.statuses.map(\.entryCount), [1, 1], "outer root must not also count the inner root's contents")
        index.stop()
    }
}
