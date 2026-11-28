import Foundation
import XCTest
@testable import ClipboardKit

// Adversarial review tests. Each test asserts the behaviour the brief (or the
// kit's own README) promises and FAILS against the kit as reviewed. Nothing in
// here touches anything but fakes and the per-test temporary directory.
//
// The two tests in `AdversarialReviewTrapTests` crash the whole xctest process
// (Swift runtime traps), so they are skipped unless the environment variable
// CLIPBOARDKIT_REVIEW_RUN_TRAPS=1 is set:
//
//   CLIPBOARDKIT_REVIEW_RUN_TRAPS=1 swift test --filter AdversarialReviewTrapTests/testTitleLimitIntMaxDoesNotTrap
//   CLIPBOARDKIT_REVIEW_RUN_TRAPS=1 swift test --filter AdversarialReviewTrapTests/testRecopyOfRecordWithHugeCopyCountDoesNotTrap

// MARK: - Local helpers and fakes

private final class ReviewBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T?
    var value: T? {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

/// Runs `body` on its own thread and reports whether it finished in time, so a
/// deadlock or endless loop fails the test instead of hanging the suite.
private func finishes(within seconds: TimeInterval, _ body: @escaping @Sendable () -> Void) -> Bool {
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        body()
        done.signal()
    }
    thread.start()
    return done.wait(timeout: .now() + seconds) == .success
}

/// A pasteboard whose contents can change between the kit's `types()` call and
/// its data read, as the real one can (another process owns it).
private final class RacingPasteboard: ClipboardPasteboard, @unchecked Sendable {
    private let lock = NSLock()
    private var _changeCount = 0
    private var contents: [(String, Data)] = []
    private var _afterTypes: (@Sendable () -> Void)?

    var changeCount: Int { lock.withLock { _changeCount } }

    func set(_ items: [(String, Data)]) {
        lock.withLock {
            contents = items
            _changeCount += 1
        }
    }

    /// Runs once, right after the next `types()` call returns its snapshot.
    func afterNextTypes(_ hook: @escaping @Sendable () -> Void) {
        lock.withLock { _afterTypes = hook }
    }

    func types() -> [String] {
        let (snapshot, hook): ([String], (@Sendable () -> Void)?) = lock.withLock {
            let h = _afterTypes
            _afterTypes = nil
            return (contents.map(\.0), h)
        }
        hook?()
        return snapshot
    }

    func data(forType type: String) -> Data? {
        lock.withLock { contents.first { $0.0 == type }?.1 }
    }

    func string(forType type: String) -> String? {
        data(forType: type).flatMap { String(data: $0, encoding: .utf8) }
    }
}

// MARK: - Findings

final class AdversarialReviewTests: KitTestCase {

    // MARK: 1. Poller callbacks run while the poller holds its own lock

    /// Poller.swift documents `onOutcome` as "called ... outside all locks".
    /// It is actually called inside `poll()` while `pollLock` (a non-recursive
    /// NSLock) is held, so the two poller methods that take `pollLock`
    /// deadlock when called from the callback. With the default main-queue
    /// scheduler that is a permanent hang of the app's main thread.
    func testOnOutcomeMayCallIgnoreCurrentContents() {
        let pb = FakePasteboard()
        let history = makeHistory()
        let scheduler = ManualScheduler()
        let box = ReviewBox<ClipboardPoller>()
        let poller = ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler, onOutcome: { _ in
            // The README's own restore recipe, done in reaction to a capture
            // (for example a host that rewrites the clipboard as plain text).
            box.value?.ignoreCurrentContents()
        })
        box.value = poller
        poller.start()
        pb.copy(text: "hello")
        XCTAssertTrue(finishes(within: 3) { scheduler.fire() },
                      "calling ignoreCurrentContents() from onOutcome deadlocked the poller")
    }

    func testOnOutcomeMayCallPollNow() {
        let pb = FakePasteboard()
        let history = makeHistory()
        let scheduler = ManualScheduler()
        let box = ReviewBox<ClipboardPoller>()
        let poller = ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler, onOutcome: { _ in
            _ = box.value?.pollNow()
        })
        box.value = poller
        poller.start()
        pb.copy(text: "hello")
        XCTAssertTrue(finishes(within: 3) { scheduler.fire() },
                      "calling pollNow() from onOutcome deadlocked the poller")
    }

    /// Same lock, other callback: `sourceApp` is also invoked under `pollLock`.
    func testSourceAppClosureMayCallIgnoreCurrentContents() {
        let pb = FakePasteboard()
        let history = makeHistory()
        let scheduler = ManualScheduler()
        let box = ReviewBox<ClipboardPoller>()
        let poller = ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler, sourceApp: {
            box.value?.ignoreCurrentContents()
            return nil
        })
        box.value = poller
        poller.start()
        pb.copy(text: "hello")
        XCTAssertTrue(finishes(within: 3) { scheduler.fire() },
                      "calling ignoreCurrentContents() from the sourceApp closure deadlocked the poller")
    }

    // MARK: 2. A captured text item silently disappears on relaunch

    /// When the first character of a long text is wider than `inlineTextBytes`,
    /// `prefix(of:maxBytes:)` returns "" so the record is written with an empty
    /// `searchText`. `ClipboardItem.isValid` rejects exactly that on load, so
    /// the item (and its blob, as an "orphan") is deleted at the next launch.
    func testTextStartingWithAWideCharacterSurvivesReopen() {
        let config = ClipboardConfiguration(inlineTextBytes: 2)
        let text = "🙂 remember the milk"
        var h: ClipboardHistory? = makeHistory(config)
        let outcome = h!.add(.text(text), sourceApp: nil)
        guard let id = outcome.item?.id else { return XCTFail("not added: \(outcome)") }
        XCTAssertEqual(h!.fullText(for: id), text, "sanity: present before relaunch")
        h = nil

        let reopened = makeHistory(config)
        XCTAssertEqual(reopened.count, 1, "item was dropped on reopen: \(reopened.loadReport)")
        XCTAssertEqual(reopened.fullText(for: id), text)
        XCTAssertEqual(reopened.loadReport.status, .loaded)
    }

    /// The same defect with the DEFAULT configuration: one grapheme cluster
    /// larger than 4096 bytes ("zalgo" text: a letter plus a few thousand
    /// combining marks).
    func testZalgoTextSurvivesReopenWithDefaultConfiguration() {
        let text = "Z" + String(repeating: "\u{0301}", count: 3000) + " and then some ordinary words"
        var h: ClipboardHistory? = makeHistory()
        let outcome = h!.add(.text(text), sourceApp: nil)
        guard let item = outcome.item else { return XCTFail("not added: \(outcome)") }
        h = nil

        let reopened = makeHistory()
        XCTAssertEqual(reopened.count, 1, "item was dropped on reopen: \(reopened.loadReport)")
        XCTAssertTrue(reopened.fullText(for: item.id) == text, "full text not restorable after reopen")
    }

    // MARK: 3. A hiccup reading the index destroys every stored payload

    /// "Corruption recovery": if `Data(contentsOf: index.json)` fails for any
    /// reason while the file exists, the index is moved aside and EVERY blob
    /// is deleted, pinned items included. The quarantined index is complete
    /// and valid, but can no longer be recovered from because the long text,
    /// rich text and image payloads it refers to are gone.
    func testUnreadableIndexDoesNotDestroyPinnedPayloads() throws {
        var h: ClipboardHistory? = makeHistory()
        let long = String(repeating: "important snippet ", count: 600)
        let png = TestImages.png(10, 10, padding: 2000)
        let a = try XCTUnwrap(h!.add(.text(long), sourceApp: nil).item)
        let b = try XCTUnwrap(h!.add(.image(png, type: PasteboardType.png), sourceApp: nil).item)
        XCTAssertTrue(h!.setPinned(true, id: a.id))
        XCTAssertTrue(h!.setPinned(true, id: b.id))
        XCTAssertEqual(files(in: blobDir).count, 2)
        h = nil

        // The index is intact; it just cannot be read at this moment.
        XCTAssertEqual(chmod(indexURL.path, 0), 0)
        let reopened = makeHistory()
        chmod(indexURL.path, 0o600)

        _ = reopened
        XCTAssertEqual(files(in: blobDir).count, 2,
                       "pinned payloads were deleted although the index was only unreadable, not corrupt")
    }

    /// The reverse side of the same recovery path, against the README's
    /// "unreachable clipboard data does not linger": the quarantined index
    /// keeps every inline text (which is where short secrets live). It is not
    /// subject to `maxAge`, to `prune()` or to per-item delete, and stays
    /// until the user happens to press "clear all".
    func testQuarantinedIndexDoesNotKeepClipboardTextPastRetention() throws {
        let config = ClipboardConfiguration(maxAge: 3600)
        var h: ClipboardHistory? = makeHistory(config)
        _ = h!.add(.text("correct horse battery staple"), sourceApp: nil)
        h = nil
        var bytes = try Data(contentsOf: indexURL)
        bytes.removeLast()                                   // one byte lost
        try bytes.write(to: indexURL)

        let reopened = makeHistory(config)
        XCTAssertEqual(reopened.loadReport.status, .recovered)
        XCTAssertEqual(reopened.count, 0)
        clock.advance(2 * 3600)                              // twice the retention period
        reopened.prune()

        let quarantine = dir.appendingPathComponent("index.corrupt.json")
        let leftover = (try? Data(contentsOf: quarantine)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        XCTAssertFalse(leftover.contains("correct horse battery staple"),
                       "expired clipboard text is still on disk in index.corrupt.json")
    }

    // MARK: 4. "Clear all" can fail without telling anyone

    /// `clearAll()` ignores the result of `unlink` and then sets
    /// `lastPersistenceError = nil`. When the index cannot be removed, the
    /// history looks empty, reports no error, and everything is back after
    /// the next launch.
    func testClearAllThatCannotDeleteTheIndexReportsIt() throws {
        var h: ClipboardHistory? = makeHistory()
        _ = h!.add(.text("something private"), sourceApp: nil)
        XCTAssertEqual(chmod(dir.path, 0o500), 0)            // directory no longer writable
        h!.clearAll()
        let reportedError = h!.lastPersistenceError
        let indexStillThere = FileManager.default.fileExists(atPath: indexURL.path)
        XCTAssertEqual(h!.count, 0)
        chmod(dir.path, 0o700)
        h = nil

        XCTAssertTrue(indexStillThere, "sanity: the index could not be deleted")
        XCTAssertNotNil(reportedError, "clearAll failed to delete the index but reported no error")
        // Observation, not asserted (no fix can delete from an unwritable
        // directory): the "cleared" items are all back after a relaunch.
        print("REVIEW-NOTE items after clearAll + relaunch: \(makeHistory().items.map(\.searchText))")
    }

    // MARK: 5. Rules are checked once, then data is read without re-checking

    /// The marker check uses one `types()` snapshot; the data is read later and
    /// `changeCount` is never compared again. If the clipboard changes in
    /// between (a password manager writing a concealed item), the concealed
    /// content is recorded under the old, harmless type list.
    func testConcealedContentThatArrivesAfterTheTypeCheckIsNotRecorded() {
        let pb = RacingPasteboard()
        let history = makeHistory()
        let scheduler = ManualScheduler()
        let poller = ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler)
        poller.start()

        pb.set([(PasteboardType.plainText, Data("harmless".utf8))])
        pb.afterNextTypes {
            pb.set([(PasteboardType.concealed, Data()),
                    (PasteboardType.plainText, Data("hunter2".utf8))])
        }
        scheduler.fire()
        scheduler.fire()

        XCTAssertFalse(history.items.contains { $0.searchText.contains("hunter2") },
                       "a concealed item was recorded: \(history.items.map(\.searchText))")
    }

    /// Same root cause against the pause promise ("copies made while paused are
    /// never recorded"): a capture already in flight when `pause()` returns
    /// still reads and stores whatever is copied afterwards.
    func testCopyMadeAfterPauseReturnedIsNotRecorded() {
        let pb = RacingPasteboard()
        let history = makeHistory()
        let scheduler = ManualScheduler()
        let poller = ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler)
        poller.start()

        pb.set([(PasteboardType.plainText, Data("before pause".utf8))])
        let box = ReviewBox<ClipboardPoller>()
        box.value = poller
        pb.afterNextTypes {
            box.value?.pause()                               // the user pauses...
            pb.set([(PasteboardType.plainText, Data("copied while paused".utf8))])   // ...then copies
        }
        scheduler.fire()

        XCTAssertTrue(poller.isPaused)
        XCTAssertFalse(history.items.contains { $0.searchText == "copied while paused" },
                       "content copied after pause() returned was recorded")
    }

    // MARK: 6. File copies have no configurable size cap

    /// Brief: "skip empty and oversize items (configurable cap)". Text, rich
    /// text and images have caps; a file list has only a hard-coded 10,000-path
    /// limit, and every path is stored twice in the index (`filePaths` and
    /// `searchText`), all of it in memory and rewritten on every later copy.
    ///
    /// This test sets every existing cap to 64 bytes. If the fix adds a
    /// dedicated cap for file lists instead of reusing `maxTextBytes`, set that
    /// new field here too.
    func testOversizeFileListIsSkippedUnderTheConfiguredCaps() throws {
        let config = ClipboardConfiguration(maxTextBytes: 64, maxRichTextBytes: 64,
                                            maxImageBlobBytes: 64, maxImageBytes: 64)
        let paths = (0..<2000).map { "/Volumes/Photos/2026/holiday/IMG_\($0)_" + String(repeating: "x", count: 60) + ".jpeg" }
        let plist = try PropertyListSerialization.data(fromPropertyList: paths, format: .binary, options: 0)
        let pb = FakePasteboard()
        pb.set([(PasteboardType.legacyFilenames, plist)])
        let decision = ClipboardCapture.evaluate(pb, sourceApp: nil, configuration: config)
        var skipped = false
        if case .skipped = decision { skipped = true }
        XCTAssertTrue(skipped,
                      "a \(paths.joined().utf8.count)-byte file list was captured with every cap set to 64 bytes")
    }

    /// Measurement only (never fails): what one "select all, copy" in a big
    /// folder costs every later copy.
    func testMeasureCostOfALargeFileListItem() throws {
        let h = makeHistory()
        func timeSmallAdd(_ label: String) -> Double {
            var best = Double.infinity
            for i in 0..<5 {
                let t0 = DispatchTime.now().uptimeNanoseconds
                _ = h.add(.text("small \(label) \(i)"), sourceApp: nil)
                best = min(best, Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
            }
            return best
        }
        let before = timeSmallAdd("before")
        let paths = (0..<10_000).map { "/Volumes/Photos/2026/holiday/IMG_\($0)_" + String(repeating: "x", count: 60) + ".jpeg" }
        _ = h.add(.files(paths), sourceApp: nil)
        let after = timeSmallAdd("after")
        let size = (try FileManager.default.attributesOfItem(atPath: indexURL.path)[.size] as? Int) ?? -1
        // Per keystroke: the same stand-in the kit's own benchmark uses (scan
        // every item's searchText for a byte that is not there).
        var scan = Double.infinity
        var hits = 0
        for _ in 0..<5 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            for item in h.items where item.searchText.utf8.contains(0x07) { hits += 1 }
            scan = min(scan, Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
        }
        print("REVIEW-BENCH scanning searchText of \(h.count) items incl. the 10,000-file item: \(scan) ms (hits \(hits))")
        print("REVIEW-BENCH index size with one 10,000-file item: \(size) bytes; "
              + "small add before: \(before) ms, after: \(after) ms")
    }

    // MARK: 7. Smaller defects

    /// Items are re-sorted by date on load, so after the wall clock steps back
    /// (NTP, manual change, time zone database) the order after a relaunch is
    /// not the order the user saw: the latest copy is no longer first.
    func testOrderSurvivesReopenWhenTheClockSteppedBack() {
        var h: ClipboardHistory? = makeHistory()
        _ = h!.add(.text("copied first"), sourceApp: nil)
        clock.advance(-120)
        _ = h!.add(.text("copied last"), sourceApp: nil)
        XCTAssertEqual(h!.items.map(\.searchText), ["copied last", "copied first"])
        h = nil
        XCTAssertEqual(makeHistory().items.map(\.searchText), ["copied last", "copied first"])
    }

    /// The title limit counts grapheme clusters only, so a "truncated" title has
    /// no bound in bytes or scalars: one cluster of stacked combining marks
    /// passes through whole (here 20 KB; the same holds up to `maxTextBytes`).
    /// The bound asserted is generous: 64 bytes per allowed character.
    func testTitleIsBoundedInBytes() {
        let text = "Z" + String(repeating: "\u{0301}", count: 10_000) + " tail"
        let title = ClipboardTitle.make(from: text, limit: 100)
        XCTAssertLessThanOrEqual(title.utf8.count, 100 * 64,
                                 "a title limited to 100 characters is \(title.utf8.count) bytes long")
    }

    /// Text consisting only of invisible format characters is not "blank" for
    /// the capture rule but is entirely separators for the title, so the
    /// launcher gets a row with an empty title.
    func testInvisibleOnlyTextIsSkippedOrGetsATitle() {
        let pb = FakePasteboard()
        pb.copy(text: "\u{200B}\u{FEFF}\u{200B}")
        let h = makeHistory()
        switch h.capture(from: pb, sourceApp: nil) {
        case .skipped(let reason):
            XCTAssertEqual(reason, .empty)
        case .added(let item), .movedToTop(let item):
            XCTAssertFalse(item.title.isEmpty, "captured an item whose title is empty")
        }
    }

    /// The initialiser clamps the cadence, but the fields are public `var`s
    /// and the poller uses them unchecked: a zero interval makes the real
    /// scheduler re-arm with no delay (a busy loop on the main queue).
    func testPollerClampsConfigurationSetAfterInit() {
        var config = ClipboardPollerConfiguration()
        config.baseInterval = 0
        config.maxInterval = 0
        let scheduler = ManualScheduler()
        let poller = ClipboardPoller(pasteboard: FakePasteboard(), history: makeHistory(),
                                     scheduler: scheduler, configuration: config)
        poller.start()
        scheduler.fire()
        XCTAssertGreaterThan(scheduler.scheduledDelays.min() ?? 0, 0,
                             "poller scheduled itself with delays \(scheduler.scheduledDelays)")
    }

    /// `add` accepts content that the loader then rejects, so the item exists
    /// until the next launch and no longer.
    func testWhateverAddAcceptsSurvivesReopen() {
        var h: ClipboardHistory? = makeHistory()
        let outcome = h!.add(.files(["notes/todo.txt"]), sourceApp: nil)
        h = nil
        let reopened = makeHistory()
        if outcome.item != nil {
            XCTAssertEqual(reopened.count, 1,
                           "add() returned \(outcome) but the item is gone after reopening: \(reopened.loadReport)")
        }
    }

    // MARK: Probes that must not hang (pass today; kept as regression guards)

    func testIndexWithNullAndScalarEntriesLoadsWithoutHanging() throws {
        var h: ClipboardHistory? = makeHistory()
        _ = h!.add(.text("survivor"), sourceApp: nil)
        h = nil
        let json = try String(contentsOf: indexURL, encoding: .utf8)
        XCTAssertTrue(json.contains("\"items\":["))
        let spliced = json.replacingOccurrences(of: "\"items\":[", with: "\"items\":[null,5,\"x\",[],true,")
        try Data(spliced.utf8).write(to: indexURL)

        let result = ReviewBox<[String]>()
        let directory = dir!
        let testClock = clock!
        XCTAssertTrue(finishes(within: 5) {
            let reopened = ClipboardHistory(directory: directory, clock: testClock)
            result.value = reopened.items.map(\.searchText)
        }, "loading an index with null/scalar entries never returned")
        XCTAssertEqual(result.value, ["survivor"])
    }
}

// MARK: - Runtime traps (gated; see the header comment)

final class AdversarialReviewTrapTests: KitTestCase {
    private func requireTrapRun() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CLIPBOARDKIT_REVIEW_RUN_TRAPS"] == "1",
                          "crashes the test process; set CLIPBOARDKIT_REVIEW_RUN_TRAPS=1 to run")
    }

    /// `ClipboardTitle.make` computes `limit * 2` with checked arithmetic, so
    /// "no limit" expressed as `Int.max` (a public parameter, and reachable
    /// through `ClipboardConfiguration.titleLength`) traps on every capture.
    func testTitleLimitIntMaxDoesNotTrap() throws {
        try requireTrapRun()
        XCTAssertEqual(ClipboardTitle.make(from: "hello  world", limit: .max), "hello world")
        let h = makeHistory(ClipboardConfiguration(titleLength: .max))
        XCTAssertNotNil(h.add(.text("hello"), sourceApp: nil).item)
    }

    /// A record whose `copyCount` is `Int.max` passes validation on load; the
    /// next re-copy of that content does `copyCount += 1` and traps. A damaged
    /// index must not be able to crash the launcher.
    func testRecopyOfRecordWithHugeCopyCountDoesNotTrap() throws {
        try requireTrapRun()
        var h: ClipboardHistory? = makeHistory()
        _ = h!.add(.text("hello"), sourceApp: nil)
        h = nil
        let json = try String(contentsOf: indexURL, encoding: .utf8)
        XCTAssertTrue(json.contains("\"copyCount\":1"))
        try Data(json.replacingOccurrences(of: "\"copyCount\":1", with: "\"copyCount\":\(Int.max)").utf8)
            .write(to: indexURL)

        let reopened = makeHistory()
        XCTAssertEqual(reopened.count, 1, "sanity: the record was accepted")
        let outcome = reopened.add(.text("hello"), sourceApp: nil)
        XCTAssertNotNil(outcome.item)
    }
}
