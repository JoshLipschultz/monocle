import Foundation
import XCTest
@testable import ClipboardKit

/// Tests added while fixing the adversarial review findings: they pin down the
/// chosen behaviour beyond what the reviewer's own tests assert.
final class ReviewRegressionTests: KitTestCase {

    /// A pasteboard that changes on every `types()` call.
    private final class RestlessPasteboard: ClipboardPasteboard, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var changeCount: Int { lock.withLock { count } }
        func types() -> [String] {
            lock.withLock { count += 1 }
            return [PasteboardType.plainText]
        }
        func data(forType type: String) -> Data? { Data("never stable".utf8) }
        func string(forType type: String) -> String? { "never stable" }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        private var log: [CaptureOutcome] = []
        func bump() { lock.withLock { n += 1 } }
        func note(_ o: CaptureOutcome) { lock.withLock { log.append(o) } }
        var value: Int { lock.withLock { n } }
        var outcomes: [CaptureOutcome] { lock.withLock { log } }
    }

    private final class PollerBox: @unchecked Sendable {
        private let lock = NSLock()
        private var p: ClipboardPoller?
        var poller: ClipboardPoller? {
            get { lock.withLock { p } }
            set { lock.withLock { p = newValue } }
        }
    }

    // MARK: writer and loader agree

    /// Every record shape `add` can produce is loaded back unchanged.
    func testEveryRecordShapeRoundTrips() throws {
        let config = ClipboardConfiguration(maxAge: nil, inlineTextBytes: 16)
        var h: ClipboardHistory? = makeHistory(config)
        let png = TestImages.png(4, 4)
        let contents: [CapturedContent] = [
            .text("short"),
            .text("longer than sixteen bytes of inline text"),
            .text("🙂🙂🙂🙂🙂 wide first characters"),
            .text("Z" + String(repeating: "\u{0301}", count: 40) + " one huge cluster first"),
            .text("rich", rtf: Data("{\\rtf1}".utf8), html: Data("<b>rich</b>".utf8)),
            .text("rich and long enough to need a text blob", rtf: Data("{\\rtf1 x}".utf8)),
            .files(["/tmp/one.txt"]),
            .files(["/tmp/a-rather-long-name.txt", "/tmp/b.txt", "/tmp/c.txt"]),
            .image(png, type: PasteboardType.png),
            .image(TestImages.gif(3, 3), type: PasteboardType.gif, keepData: false),
        ]
        for content in contents {
            let outcome = h!.add(content, sourceApp: SourceApp(bundleID: "com.example.app", name: "App"))
            guard case .added = outcome else { return XCTFail("not added: \(outcome)") }
            clock.advance(1)
        }
        XCTAssertTrue(h!.setPinned(true, id: h!.items[3].id))
        let before = h!.items
        let restorable = before.map { h!.pasteboardRepresentations(for: $0.id) }
        XCTAssertEqual(before.count, contents.count)
        XCTAssertTrue(before.allSatisfy { !$0.title.isEmpty })
        h = nil

        let reopened = makeHistory(config)
        XCTAssertEqual(reopened.loadReport, ClipboardLoadReport(status: .loaded, itemCount: contents.count,
                                                                droppedItems: 0, removedStrayFiles: 0))
        XCTAssertEqual(reopened.items, before)
        XCTAssertEqual(reopened.items.map { reopened.pasteboardRepresentations(for: $0.id) }, restorable)
    }

    func testInlinePrefixFallsBackToScalarsAndMayBeEmpty() {
        XCTAssertEqual(ClipboardHistory.prefix(of: "éélong text", maxBytes: 10), "éélong t")
        XCTAssertEqual(ClipboardHistory.prefix(of: "e\u{0301}\u{0302}\u{0303}x", maxBytes: 3), "e\u{0301}")
        XCTAssertEqual(ClipboardHistory.prefix(of: "🙂x", maxBytes: 2), "")
        XCTAssertEqual(ClipboardHistory.prefix(of: "", maxBytes: 8), "")
        XCTAssertEqual(ClipboardHistory.prefix(of: "abc", maxBytes: 0), "")
    }

    func testAddRefusesWhatTheLoaderWouldDrop() {
        let h = makeHistory()
        XCTAssertEqual(h.add(.files(["relative/path"]), sourceApp: nil), .skipped(.unsupported))
        XCTAssertEqual(h.add(.files(["/ok", "also/relative"]), sourceApp: nil), .skipped(.unsupported))
        XCTAssertEqual(h.add(.files(["/.file/id=6571367.2773272"]), sourceApp: nil), .skipped(.unsupported))
        XCTAssertEqual(h.add(.files(["/nul\u{0}byte"]), sourceApp: nil), .skipped(.unsupported))
        XCTAssertEqual(h.add(.text("\u{200B}\u{FEFF} \n"), sourceApp: nil), .skipped(.empty))
        var mixed = CapturedContent.text("text with stray file paths")
        mixed.filePaths = ["/tmp/x"]
        XCTAssertEqual(h.add(mixed, sourceApp: nil), .skipped(.unsupported))
        XCTAssertEqual(h.count, 0)
        XCTAssertEqual(files(in: blobDir), [])
        // A rich kind without rich data is stored as plain text, as the loader would make it.
        var plain = CapturedContent.text("was rich", rtf: Data("x".utf8))
        plain.rtf = nil
        XCTAssertEqual(h.add(plain, sourceApp: nil).item?.kind, .text)
    }

    // MARK: titles and blank text

    func testTitleCutsAnOversizedClusterButKeepsOrdinaryOnes() {
        let family = "👨‍👩‍👧‍👦"
        XCTAssertEqual(ClipboardTitle.make(from: family + " 🏴󠁧󠁢󠁥󠁮󠁧󠁿 flag", limit: 100), family + " 🏴󠁧󠁢󠁥󠁮󠁧󠁿 flag")
        let zalgo = "Z" + String(repeating: "\u{0301}", count: 5000)
        let title = ClipboardTitle.make(from: zalgo + " tail", limit: 100)
        XCTAssertEqual(Array(title.unicodeScalars.prefix(2)), ["Z", "\u{0301}"])
        XCTAssertTrue(title.hasSuffix(" tail"))
        XCTAssertLessThanOrEqual(title.utf8.count, ClipboardTitle.maxClusterBytes + 5)
        XCTAssertEqual(title.count, 6)
        // Truncation still ends in an ellipsis and respects the limit.
        let cut = ClipboardTitle.make(from: zalgo + zalgo + zalgo, limit: 2)
        XCTAssertEqual(cut.count, 2)
        XCTAssertEqual(cut.last, "…")
        for limit in [Int.min, -1, 0, 1, Int.max - 1, Int.max] {
            XCTAssertFalse(ClipboardTitle.make(from: "a  b", limit: limit).isEmpty)
        }
    }

    func testBlankness() {
        for blank in ["", " ", "\n\t ", "\u{200B}", "\u{FEFF}\u{200B}\u{2060}", "\u{0}\u{1B}", "\u{2028}\u{00A0}"] {
            XCTAssertTrue(ClipboardTitle.isBlank(blank), blank.debugDescription)
        }
        for visible in ["a", " \u{200B}a", "🙂", "\u{0301}", "-"] {
            XCTAssertFalse(ClipboardTitle.isBlank(visible), visible.debugDescription)
        }
    }

    func testInvisibleTextFallsThroughToAnImageOnThePasteboard() {
        let pb = FakePasteboard()
        pb.set([(PasteboardType.plainText, Data("\u{200B}".utf8)), (PasteboardType.png, TestImages.png(2, 2))])
        XCTAssertEqual(makeHistory().capture(from: pb, sourceApp: nil).item?.kind, .image)
    }

    // MARK: file lists

    func testFileListCapBoundaryAndNoSilentShortening() throws {
        let paths = ["/tmp/aaaa", "/tmp/bbbb", "/tmp/cccc"]          // 27 bytes
        let plist = try PropertyListSerialization.data(fromPropertyList: paths, format: .xml, options: 0)
        let pb = FakePasteboard()
        pb.set([(PasteboardType.legacyFilenames, plist)])
        var config = ClipboardConfiguration(maxFileListBytes: 27)
        XCTAssertEqual(ClipboardCapture.evaluate(pb, sourceApp: nil, configuration: config), .capture(.files(paths)))
        config.maxFileListBytes = 26
        XCTAssertEqual(ClipboardCapture.evaluate(pb, sourceApp: nil, configuration: config), .skipped(.oversize))
        config.maxFileListBytes = 0
        XCTAssertEqual(ClipboardCapture.evaluate(pb, sourceApp: nil, configuration: config), .skipped(.oversize))
        config.maxFileListBytes = -5
        XCTAssertEqual(ClipboardCapture.evaluate(pb, sourceApp: nil, configuration: config), .skipped(.oversize))
        // More than the old fixed 10,000 paths is fine when the cap allows it, and nothing is dropped.
        let many = (0..<12_000).map { "/f/\($0)" }
        pb.set([(PasteboardType.legacyFilenames,
                 try PropertyListSerialization.data(fromPropertyList: many, format: .binary, options: 0))])
        config.maxFileListBytes = 1_000_000
        XCTAssertEqual(ClipboardCapture.evaluate(pb, sourceApp: nil, configuration: config), .capture(.files(many)))
        XCTAssertEqual(ClipboardConfiguration().maxFileListBytes, 65_536)
    }

    func testFileSearchTextIsABoundedPrefixAndRestoreIsComplete() throws {
        let h = makeHistory(ClipboardConfiguration(inlineTextBytes: 24))
        let paths = ["/tmp/alpha.txt", "/tmp/beta.txt", "/tmp/gamma.txt"]
        let item = try XCTUnwrap(h.add(.files(paths), sourceApp: nil).item)
        XCTAssertEqual(item.searchText, "/tmp/alpha.txt\n/tmp/beta")
        XCTAssertLessThanOrEqual(item.searchText.utf8.count, 24)
        XCTAssertTrue(item.isTextTruncated)
        XCTAssertEqual(item.filePaths, paths)
        let reps = h.pasteboardRepresentations(for: item.id)
        XCTAssertEqual(reps.first.map { String(decoding: $0.data, as: UTF8.self) }, paths.joined(separator: "\n"))
        // Re-copying the same list is still recognised.
        guard case .movedToTop = h.add(.files(paths), sourceApp: nil) else { return XCTFail("not de-duplicated") }
        // A short list is held in full.
        let short = try XCTUnwrap(h.add(.files(["/a", "/b"]), sourceApp: nil).item)
        XCTAssertEqual(short.searchText, "/a\n/b")
        XCTAssertFalse(short.isTextTruncated)
    }

    // MARK: index recovery

    func testUnreadableIndexIsReadOnlyUntouchedAndLoadsAgainLater() throws {
        var h: ClipboardHistory? = makeHistory()
        let long = String(repeating: "important snippet ", count: 600)
        let a = try XCTUnwrap(h!.add(.text(long), sourceApp: nil).item)
        let b = try XCTUnwrap(h!.add(.image(TestImages.png(10, 10), type: PasteboardType.png), sourceApp: nil).item)
        XCTAssertTrue(h!.setPinned(true, id: a.id))
        h = nil
        let indexBytes = try Data(contentsOf: indexURL)
        let blobsBefore = files(in: blobDir)

        XCTAssertEqual(chmod(indexURL.path, 0), 0)
        let blocked = makeHistory()
        XCTAssertEqual(blocked.loadReport.status, .indexUnreadable)
        XCTAssertNotNil(blocked.lastPersistenceError)
        XCTAssertEqual(blocked.items, [])
        XCTAssertEqual(blocked.add(.text("x"), sourceApp: nil), .skipped(.storageUnavailable))
        XCTAssertFalse(blocked.setPinned(true, id: a.id))
        XCTAssertFalse(blocked.delete(id: a.id))
        XCTAssertEqual(blocked.prune(), 0)
        blocked.updateConfiguration(ClipboardConfiguration(maxItems: 0))
        XCTAssertEqual(files(in: blobDir), blobsBefore)
        XCTAssertEqual(files(in: dir), ["blobs", "index.json"])
        chmod(indexURL.path, 0o600)
        XCTAssertEqual(try Data(contentsOf: indexURL), indexBytes, "the index was not rewritten")

        let later = makeHistory()
        XCTAssertEqual(later.loadReport.status, .loaded)
        XCTAssertEqual(later.items.map(\.id), [b.id, a.id])
        XCTAssertEqual(later.fullText(for: a.id), long)
        XCTAssertEqual(later.pasteboardRepresentations(for: b.id).count, 1)
    }

    func testClearAllOnAnUnreadableIndexDeletesEverythingAndUnlocks() throws {
        var h: ClipboardHistory? = makeHistory()
        _ = h!.add(.image(TestImages.png(10, 10), type: PasteboardType.png), sourceApp: nil)
        h = nil
        XCTAssertEqual(chmod(indexURL.path, 0), 0)
        let blocked = makeHistory()
        XCTAssertEqual(blocked.loadReport.status, .indexUnreadable)
        XCTAssertTrue(blocked.clearAll())
        XCTAssertNil(blocked.lastPersistenceError)
        XCTAssertEqual(files(in: dir), ["blobs"])
        XCTAssertEqual(files(in: blobDir), [])
        XCTAssertNotNil(blocked.add(.text("writable again"), sourceApp: nil).item)
        XCTAssertEqual(makeHistory().items.map(\.searchText), ["writable again"])
    }

    func testLegacyQuarantineFileIsRemovedOnOpen() throws {
        _ = makeHistory().add(.text("kept"), sourceApp: nil)
        let legacy = dir.appendingPathComponent("index.corrupt.json")
        try Data(#"{"items":[{"searchText":"old secret"}]}"#.utf8).write(to: legacy)
        let h = makeHistory()
        XCTAssertEqual(h.loadReport.status, .loaded)
        XCTAssertEqual(h.items.map(\.searchText), ["kept"])
        XCTAssertEqual(files(in: dir), ["blobs", "index.json"])
    }

    // MARK: clear-all reporting

    func testClearAllReportsSuccessAndErasesInPlaceWhenItCannotDelete() throws {
        let h = makeHistory()
        _ = h.add(.text("something private"), sourceApp: nil)
        XCTAssertTrue(h.clearAll())
        XCTAssertNil(h.lastPersistenceError)
        XCTAssertTrue(h.clearAll(), "clearing an already empty history is a success")

        _ = h.add(.text("something private"), sourceApp: nil)
        XCTAssertEqual(chmod(dir.path, 0o500), 0)
        let ok = h.clearAll()
        chmod(dir.path, 0o700)
        XCTAssertFalse(ok)
        XCTAssertNotNil(h.lastPersistenceError)
        let onDisk = String(decoding: try Data(contentsOf: indexURL), as: UTF8.self)
        XCTAssertFalse(onDisk.contains("something private"), "the undeletable index was emptied in place")
        XCTAssertEqual(try mode(indexURL), 0o600)
        let reopened = makeHistory()
        XCTAssertEqual(reopened.loadReport.status, .loaded)
        XCTAssertEqual(reopened.items, [])
    }

    func testClearAllKeepingPinnedReportsAFailedSave() throws {
        let h = makeHistory()
        let pinned = try XCTUnwrap(h.add(.text("pinned"), sourceApp: nil).item)
        _ = h.add(.text("loose"), sourceApp: nil)
        XCTAssertTrue(h.setPinned(true, id: pinned.id))
        XCTAssertEqual(chmod(dir.path, 0o500), 0)
        let ok = h.clearAll(keepPinned: true)
        chmod(dir.path, 0o700)
        XCTAssertFalse(ok)
        XCTAssertNotNil(h.lastPersistenceError)
        XCTAssertEqual(h.items.map(\.searchText), ["pinned"])
        XCTAssertTrue(h.clearAll(keepPinned: true))
        XCTAssertNil(h.lastPersistenceError)
        XCTAssertEqual(makeHistory().items.map(\.searchText), ["pinned"])
    }

    // MARK: capture consistency

    func testCaptureGivesUpOnAPasteboardThatNeverSettles() {
        let h = makeHistory()
        XCTAssertEqual(h.capture(from: RestlessPasteboard(), sourceApp: nil), .skipped(.pasteboardChanged))
        XCTAssertEqual(h.count, 0)
    }

    func testPollerLeavesARestlessPasteboardForTheNextTick() {
        let pb = RestlessPasteboard()
        let history = makeHistory()
        let scheduler = ManualScheduler()
        let seen = Counter()
        let poller = ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler,
                                     onOutcome: { seen.note($0) })
        poller.start()
        _ = pb.types()                      // a change
        scheduler.fire()
        XCTAssertEqual(history.count, 0)
        XCTAssertEqual(seen.outcomes, [], "nothing was decided, so nothing is reported")
        XCTAssertEqual(scheduler.pending.count, 1, "polling continues")
    }

    func testConcealedCopyDuringAReadIsJudgedAfreshWithoutReadingItsData() {
        // Same race as the reviewer's test, checking the reported outcome too.
        let pb = FakePasteboard()
        let history = makeHistory()
        let scheduler = ManualScheduler()
        let seen = Counter()
        let poller = ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler,
                                     onOutcome: { seen.note($0) })
        poller.start()
        pb.copy(text: "secret", extra: [pb.marker(PasteboardType.concealed)])
        scheduler.fire()
        XCTAssertEqual(seen.outcomes, [.skipped(.concealed)])
        XCTAssertEqual(pb.dataReads, [], "concealed data is never read")
    }

    // MARK: poller callbacks

    func testSourceAppThatIgnoresCurrentContentsSuppressesTheCapture() {
        let pb = FakePasteboard()
        let history = makeHistory()
        let scheduler = ManualScheduler()
        let box = PollerBox()
        let asked = Counter()
        let seen = Counter()
        let poller = ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler, sourceApp: {
            asked.bump()
            box.poller?.ignoreCurrentContents()
            return nil
        }, onOutcome: { seen.note($0) })
        box.poller = poller
        poller.start()
        pb.copy(text: "our own write")
        scheduler.fire()
        XCTAssertEqual(asked.value, 1)
        XCTAssertEqual(history.count, 0)
        XCTAssertEqual(seen.outcomes, [])
        scheduler.fire()
        XCTAssertEqual(asked.value, 1, "sourceApp is asked only when the count changed")
        pb.copy(text: "a real copy")
        box.poller = nil
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), ["a real copy"])
    }

    /// The source app is sampled for one particular copy. If another app
    /// copies before the read, that copy must not be stored under the first
    /// app's name (it may come from an excluded app).
    func testACopyMadeAfterTheSourceAppWasSampledIsJudgedWithItsOwnApp() {
        let pb = FakePasteboard()
        let history = makeHistory(ClipboardConfiguration(excludedBundleIDs: ["com.example.vault"]))
        let scheduler = ManualScheduler()
        let asked = Counter()
        let seen = Counter()
        let poller = ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler, sourceApp: {
            asked.bump()
            if asked.value == 1 {
                pb.copy(text: "vault password")          // the excluded app copies right after
                return SourceApp(bundleID: "com.example.editor")
            }
            return SourceApp(bundleID: "com.example.vault")
        }, onOutcome: { seen.note($0) })
        poller.start()
        pb.copy(text: "from the editor")
        scheduler.fire()
        XCTAssertEqual(history.count, 0, "the newer copy is not stored under the earlier app")
        XCTAssertEqual(seen.outcomes, [])
        XCTAssertEqual(pb.dataReads, [])
        scheduler.fire()
        XCTAssertEqual(asked.value, 2)
        XCTAssertEqual(seen.outcomes, [.skipped(.excludedApp)])
        XCTAssertEqual(history.count, 0)
        XCTAssertEqual(pb.dataReads, [])
    }

    func testEmptyTitleOnDiskIsDropped() throws {
        var h: ClipboardHistory? = makeHistory()
        _ = h!.add(.text("visible"), sourceApp: nil)
        h = nil
        let json = try String(contentsOf: indexURL, encoding: .utf8)
        XCTAssertTrue(json.contains("\"title\":\"visible\""))
        try Data(json.replacingOccurrences(of: "\"title\":\"visible\"", with: "\"title\":\"\"").utf8).write(to: indexURL)
        let r = makeHistory()
        XCTAssertEqual(r.loadReport.status, .recovered)
        XCTAssertEqual(r.items, [])
    }

    func testOnOutcomeMayPauseStopAndRestoreWithoutLosingTheSchedule() {
        let pb = FakePasteboard()
        let history = makeHistory()
        let scheduler = ManualScheduler()
        let box = PollerBox()
        let seen = Counter()
        let poller = ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler, onOutcome: { outcome in
            seen.note(outcome)
            // A host that rewrites the clipboard in reaction to a capture.
            pb.copy(text: "rewritten by host")
            box.poller?.ignoreCurrentContents()
            _ = box.poller?.pollNow()
        })
        box.poller = poller
        poller.start()
        pb.copy(text: "original")
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), ["original"])
        XCTAssertEqual(seen.outcomes.count, 1)
        XCTAssertEqual(scheduler.pending.count, 1, "exactly one tick is scheduled afterwards")
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), ["original"], "the host's own write was ignored")
    }

    func testResumeDuringACaptureKeepsTheNewBaseline() {
        // pause + copy + resume while a capture is in flight: the in-flight
        // read is discarded and the paused-time copy is not picked up later.
        let pb = FakePasteboard()
        let history = makeHistory()
        let scheduler = ManualScheduler()
        let box = PollerBox()
        let poller = ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler, sourceApp: {
            guard let poller = box.poller else { return nil }
            poller.pause()
            pb.copy(text: "copied while paused")
            poller.resume()
            return nil
        })
        box.poller = poller
        poller.start()
        pb.copy(text: "first")
        scheduler.fire()
        box.poller = nil
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), [])
        pb.copy(text: "after resume")
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), ["after resume"])
    }

    func testPauseCopyResumeInTheMiddleOfAReadRecordsNothingFromThePause() {
        final class HookedPasteboard: ClipboardPasteboard, @unchecked Sendable {
            let inner = FakePasteboard()
            private let lock = NSLock()
            private var hook: (@Sendable () -> Void)?
            func afterNextTypes(_ h: @escaping @Sendable () -> Void) { lock.withLock { hook = h } }
            var changeCount: Int { inner.changeCount }
            func types() -> [String] {
                let snapshot = inner.types()
                let h: (@Sendable () -> Void)? = lock.withLock { let h = hook; hook = nil; return h }
                h?()
                return snapshot
            }
            func data(forType type: String) -> Data? { inner.data(forType: type) }
            func string(forType type: String) -> String? { inner.string(forType: type) }
        }
        let pb = HookedPasteboard()
        let history = makeHistory()
        let scheduler = ManualScheduler()
        let poller = ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler)
        poller.start()
        pb.inner.copy(text: "before pause")
        pb.afterNextTypes {
            poller.pause()
            pb.inner.copy(text: "copied while paused")
            poller.resume()
        }
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), [])
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), [], "the paused-time copy is the new baseline")
        pb.inner.copy(text: "after resume")
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), ["after resume"])
    }

    // MARK: poller configuration

    func testPollerConfigurationNormalisation() {
        var c = ClipboardPollerConfiguration()
        c.baseInterval = .nan
        c.maxInterval = -.infinity
        c.backoffMultiplier = .nan
        c.idleTicksBeforeBackoff = -3
        let n = c.normalized()
        XCTAssertEqual(n.baseInterval, ClipboardPollerConfiguration.minimumInterval)
        XCTAssertEqual(n.maxInterval, ClipboardPollerConfiguration.minimumInterval)
        XCTAssertEqual(n.backoffMultiplier, 1)
        XCTAssertEqual(n.idleTicksBeforeBackoff, 0)
        XCTAssertEqual(ClipboardPollerConfiguration(baseInterval: .infinity, maxInterval: .nan).baseInterval,
                       ClipboardPollerConfiguration.minimumInterval)
        XCTAssertEqual(ClipboardPollerConfiguration().normalized(), ClipboardPollerConfiguration())

        c.maxInterval = .infinity
        c.backoffMultiplier = .infinity
        c.idleTicksBeforeBackoff = 0
        let scheduler = ManualScheduler()
        let poller = ClipboardPoller(pasteboard: FakePasteboard(), history: makeHistory(),
                                     scheduler: scheduler, configuration: c)
        poller.start()
        for _ in 0..<5 { scheduler.fire() }
        XCTAssertTrue(scheduler.scheduledDelays.allSatisfy { $0.isFinite && $0 >= ClipboardPollerConfiguration.minimumInterval },
                      "\(scheduler.scheduledDelays)")
    }

    // MARK: damaged counters

    func testCopyCountSaturates() throws {
        var h: ClipboardHistory? = makeHistory()
        _ = h!.add(.text("hello"), sourceApp: nil)
        h = nil
        let json = try String(contentsOf: indexURL, encoding: .utf8)
        try Data(json.replacingOccurrences(of: "\"copyCount\":1", with: "\"copyCount\":\(Int.max)").utf8).write(to: indexURL)
        let reopened = makeHistory()
        XCTAssertEqual(reopened.add(.text("hello"), sourceApp: nil).item?.copyCount, Int.max)
        XCTAssertEqual(makeHistory().items.first?.copyCount, Int.max)
    }
}
