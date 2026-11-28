import XCTest
@testable import ClipboardKit

final class HistoryTests: KitTestCase {
    func add(_ h: ClipboardHistory, _ text: String, app: String? = nil) -> ClipboardItem {
        let outcome = h.add(.text(text), sourceApp: app.map { SourceApp(bundleID: $0, name: "App") })
        guard let item = outcome.item else {
            XCTFail("not recorded: \(outcome)")
            return h.items.first!
        }
        clock.advance(1)
        return item
    }

    // MARK: projection

    func testProjectionFields() {
        let h = makeHistory()
        let start = clock.now()
        let item = add(h, "  First line\n\tsecond   line  ", app: "com.example.editor")
        XCTAssertEqual(item.title, "First line second line")
        XCTAssertEqual(item.kind, .text)
        XCTAssertEqual(item.date, start)
        XCTAssertEqual(item.firstCopied, start)
        XCTAssertEqual(item.sourceApp, SourceApp(bundleID: "com.example.editor", name: "App"))
        XCTAssertEqual(item.searchText, "  First line\n\tsecond   line  ")
        XCTAssertFalse(item.isTextTruncated)
        XCTAssertEqual(item.copyCount, 1)
        XCTAssertFalse(item.isPinned)
        XCTAssertTrue(item.isRestorable)
        XCTAssertNotNil(UUID(uuidString: item.id))
        XCTAssertEqual(h.items, [item])
        XCTAssertEqual(h.item(id: item.id), item)
        XCTAssertNil(h.item(id: "nope"))
    }

    func testTitleLengthIsConfigurable() {
        let h = makeHistory(ClipboardConfiguration(titleLength: 8))
        XCTAssertEqual(add(h, "abcdefghijkl").title, "abcdefg…")
    }

    func testFileAndImageTitles() {
        let h = makeHistory()
        XCTAssertEqual(h.add(.files(["/tmp/report final.pdf"]), sourceApp: nil).item?.title, "report final.pdf")
        let many = h.add(.files(["/tmp/a.txt", "/tmp/b.txt", "/tmp/c.txt"]), sourceApp: nil).item
        XCTAssertEqual(many?.title, "a.txt and 2 more")
        XCTAssertEqual(many?.searchText, "/tmp/a.txt\n/tmp/b.txt\n/tmp/c.txt")
        XCTAssertEqual(many?.kind, .files)
        XCTAssertEqual(h.add(.files(["/"]), sourceApp: nil).item?.title, "/")
        let img = h.add(.image(TestImages.png(640, 480), type: PasteboardType.png), sourceApp: nil).item
        XCTAssertEqual(img?.title, "PNG image 640×480")
        XCTAssertEqual(img?.searchText, "")
        let odd = h.add(.image(Data([1, 2, 3]), type: PasteboardType.heic), sourceApp: nil).item
        XCTAssertEqual(odd?.title, "HEIC image")
    }

    func testOrderIsMostRecentFirstAndGenerationAdvances() {
        let h = makeHistory()
        let g0 = h.generation
        let a = add(h, "a"), b = add(h, "b"), c = add(h, "c")
        XCTAssertEqual(h.items.map(\.id), [c.id, b.id, a.id])
        XCTAssertEqual(h.count, 3)
        XCTAssertEqual(h.generation, g0 + 3)
        _ = h.item(id: a.id)
        XCTAssertEqual(h.generation, g0 + 3, "reads do not bump the generation")
    }

    // MARK: de-duplication

    func testRecopyMovesToTopKeepingIdAndPin() {
        let h = makeHistory()
        let a = add(h, "alpha", app: "com.one"), b = add(h, "beta")
        XCTAssertTrue(h.setPinned(true, id: a.id))
        clock.advance(100)
        let outcome = h.add(.text("alpha"), sourceApp: SourceApp(bundleID: "com.two"))
        guard case .movedToTop(let again) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(again.id, a.id)
        XCTAssertTrue(again.isPinned)
        XCTAssertEqual(again.copyCount, 2)
        XCTAssertEqual(again.firstCopied, a.firstCopied)
        XCTAssertEqual(again.date, clock.now())
        XCTAssertEqual(again.sourceApp?.bundleID, "com.two")
        XCTAssertEqual(h.items.map(\.id), [a.id, b.id])
        XCTAssertEqual(h.count, 2)
    }

    func testDedupeIsExactAndPerKind() {
        let h = makeHistory()
        _ = add(h, "alpha")
        _ = add(h, "alpha ")
        _ = add(h, "Alpha")
        XCTAssertEqual(h.count, 3, "different text is not merged")
        // A file whose path equals a text item is a different thing.
        _ = add(h, "/tmp/a")
        XCTAssertNotNil(h.add(.files(["/tmp/a"]), sourceApp: nil).item)
        XCTAssertEqual(h.count, 5)
        guard case .movedToTop = h.add(.files(["/tmp/a"]), sourceApp: nil) else { return XCTFail() }
        // Same two files in a different order are a different copy.
        guard case .added = h.add(.files(["/tmp/a", "/tmp/b"]), sourceApp: nil) else { return XCTFail() }
        guard case .added = h.add(.files(["/tmp/b", "/tmp/a"]), sourceApp: nil) else { return XCTFail() }
        guard case .added = h.add(.files(["/tmp/a\n/tmp/b"]), sourceApp: nil) else { return XCTFail() }
    }

    func testRecopyAsRichTextUpgradesAndPlainDowngrades() {
        let h = makeHistory()
        let plain = add(h, "styled")
        let rtf = Data("{\\rtf1 styled}".utf8)
        guard case .movedToTop(let rich) = h.add(.text("styled", rtf: rtf), sourceApp: nil) else { return XCTFail() }
        XCTAssertEqual(rich.id, plain.id)
        XCTAssertEqual(rich.kind, .richText)
        XCTAssertEqual(files(in: blobDir), ["\(plain.id).rtf"])
        guard case .movedToTop(let back) = h.add(.text("styled"), sourceApp: nil) else { return XCTFail() }
        XCTAssertEqual(back.kind, .text)
        XCTAssertEqual(files(in: blobDir), [], "stale rich blob removed")
    }

    func testImageDedupeAndBlobKeptWhenRecopiedWithoutData() {
        let h = makeHistory()
        let png = TestImages.png(8, 8)
        let first = h.add(.image(png, type: PasteboardType.png), sourceApp: nil).item!
        guard case .movedToTop(let again) = h.add(.image(png, type: PasteboardType.png, keepData: false), sourceApp: nil)
        else { return XCTFail() }
        XCTAssertEqual(again.id, first.id)
        XCTAssertTrue(again.isRestorable, "an already stored blob is not discarded")
        guard case .added = h.add(.image(TestImages.png(8, 9), type: PasteboardType.png), sourceApp: nil) else { return XCTFail() }
    }

    func testLongTextDedupes() {
        let h = makeHistory(ClipboardConfiguration(inlineTextBytes: 16))
        let long = String(repeating: "x", count: 500)
        let a = add(h, long)
        guard case .movedToTop(let again) = h.add(.text(long), sourceApp: nil) else { return XCTFail() }
        XCTAssertEqual(again.id, a.id)
        guard case .added = h.add(.text(long + "y"), sourceApp: nil) else { return XCTFail() }
    }

    // MARK: pinning, delete, clear

    func testPinning() {
        let h = makeHistory()
        let a = add(h, "a"), b = add(h, "b"), c = add(h, "c")
        XCTAssertTrue(h.setPinned(true, id: a.id))
        XCTAssertTrue(h.setPinned(true, id: a.id), "idempotent")
        XCTAssertFalse(h.setPinned(true, id: "missing"))
        XCTAssertEqual(h.items.map(\.id), [c.id, b.id, a.id], "pinning does not reorder")
        XCTAssertEqual(h.itemsPinnedFirst().map(\.id), [a.id, c.id, b.id])
        XCTAssertTrue(h.setPinned(false, id: a.id))
        XCTAssertFalse(h.item(id: a.id)!.isPinned)
    }

    func testDeleteRemovesItemAndBlobs() {
        let h = makeHistory()
        let rich = h.add(.text("rich", rtf: Data("r".utf8), html: Data("h".utf8)), sourceApp: nil).item!
        let img = h.add(.image(TestImages.png(2, 2), type: PasteboardType.png), sourceApp: nil).item!
        let keep = add(h, "keep")
        XCTAssertEqual(files(in: blobDir).count, 3)
        XCTAssertTrue(h.delete(id: rich.id))
        XCTAssertEqual(files(in: blobDir), ["\(img.id).img"])
        XCTAssertTrue(h.delete(id: img.id))
        XCTAssertEqual(files(in: blobDir), [])
        XCTAssertFalse(h.delete(id: rich.id), "already gone")
        XCTAssertFalse(h.delete(id: "../../etc/passwd"))
        XCTAssertEqual(h.items.map(\.id), [keep.id])
        XCTAssertEqual(makeHistory().items.map(\.id), [keep.id], "deletion is persisted")
    }

    func testClearAll() {
        let h = makeHistory()
        _ = add(h, "a")
        _ = h.add(.image(TestImages.png(2, 2), type: PasteboardType.png), sourceApp: nil)
        let g = h.generation
        h.clearAll()
        XCTAssertEqual(h.items, [])
        XCTAssertGreaterThan(h.generation, g)
        XCTAssertEqual(files(in: blobDir), [])
        XCTAssertEqual(files(in: dir), ["blobs"], "no index is left behind when empty")
        let reopened = makeHistory()
        XCTAssertEqual(reopened.items, [])
        XCTAssertEqual(reopened.loadReport.status, .fresh)
        h.clearAll()   // clearing an empty history is fine
        XCTAssertNotNil(h.add(.text("after"), sourceApp: nil).item)
    }

    func testClearAllKeepingPinned() {
        let h = makeHistory()
        let pinned = h.add(.image(TestImages.png(2, 2), type: PasteboardType.png), sourceApp: nil).item!
        _ = h.add(.text("rich", rtf: Data("r".utf8)), sourceApp: nil)
        _ = add(h, "plain")
        h.setPinned(true, id: pinned.id)
        h.clearAll(keepPinned: true)
        XCTAssertEqual(h.items.map(\.id), [pinned.id])
        XCTAssertEqual(files(in: blobDir), ["\(pinned.id).img"])
        XCTAssertEqual(makeHistory().items.map(\.id), [pinned.id])
    }

    // MARK: retention

    func testRetentionByCount() {
        let h = makeHistory(ClipboardConfiguration(maxItems: 3))
        let all = (0..<5).map { add(h, "item \($0)") }
        XCTAssertEqual(h.items.map(\.id), [all[4].id, all[3].id, all[2].id])
    }

    func testRetentionByCountRemovesBlobs() {
        let h = makeHistory(ClipboardConfiguration(maxItems: 1))
        _ = h.add(.image(TestImages.png(2, 2), type: PasteboardType.png), sourceApp: nil)
        XCTAssertEqual(files(in: blobDir).count, 1)
        _ = add(h, "newer")
        XCTAssertEqual(files(in: blobDir), [])
    }

    func testPinnedItemsAreExemptFromCountAndDoNotUseQuota() {
        let h = makeHistory(ClipboardConfiguration(maxItems: 2))
        let p = add(h, "pinned")
        h.setPinned(true, id: p.id)
        let rest = (0..<4).map { add(h, "item \($0)") }
        XCTAssertEqual(h.items.map(\.id), [rest[3].id, rest[2].id, p.id])
        // Unpinning puts it back under the limits: it is the oldest, so it goes.
        h.setPinned(false, id: p.id)
        XCTAssertEqual(h.items.map(\.id), [rest[3].id, rest[2].id])
    }

    func testRecopyRescuesFromCountEviction() {
        let h = makeHistory(ClipboardConfiguration(maxItems: 2))
        let a = add(h, "a"), b = add(h, "b")
        _ = add(h, "a")
        let c = add(h, "c")
        XCTAssertEqual(h.items.map(\.id), [c.id, a.id])
        XCTAssertNil(h.item(id: b.id))
    }

    func testZeroMaxItemsKeepsOnlyPinned() {
        let h = makeHistory(ClipboardConfiguration(maxItems: 0))
        XCTAssertNotNil(h.add(.text("x"), sourceApp: nil).item)
        XCTAssertEqual(h.items, [])
        let neg = ClipboardHistory(directory: root.appendingPathComponent("neg"),
                                   configuration: ClipboardConfiguration(maxItems: -5), clock: clock)
        _ = neg.add(.text("x"), sourceApp: nil)
        XCTAssertEqual(neg.items, [])
    }

    func testRetentionByAgeWithoutNewCaptures() {
        let h = makeHistory(ClipboardConfiguration(maxAge: 100))
        let old = add(h, "old")
        clock.advance(60)
        let newer = add(h, "newer")
        let pinned = add(h, "pinned")
        h.setPinned(true, id: pinned.id)
        XCTAssertEqual(h.prune(), 0)
        clock.advance(37)      // old is now exactly 100 s old (the helper ticks 1 s per add): kept
        XCTAssertEqual(clock.now().timeIntervalSince(old.date), 100)
        XCTAssertEqual(h.prune(), 0)
        clock.advance(1.5)
        let g = h.generation
        XCTAssertEqual(h.prune(), 1)
        XCTAssertGreaterThan(h.generation, g)
        XCTAssertNil(h.item(id: old.id))
        clock.advance(10_000)
        XCTAssertEqual(h.prune(), 1)
        XCTAssertEqual(h.items.map(\.id), [pinned.id], "pinned items never age out")
        XCTAssertNil(h.item(id: newer.id))
        XCTAssertEqual(makeHistory(ClipboardConfiguration(maxAge: 100)).items.map(\.id), [pinned.id])
    }

    func testAgeIsMeasuredFromLastCopy() {
        let h = makeHistory(ClipboardConfiguration(maxAge: 100))
        let a = add(h, "a")
        clock.advance(90)
        _ = add(h, "a")
        clock.advance(90)
        XCTAssertEqual(h.prune(), 0)
        XCTAssertNotNil(h.item(id: a.id))
    }

    func testNoAgeLimit() {
        let h = makeHistory(ClipboardConfiguration(maxAge: nil))
        _ = add(h, "a")
        clock.advance(10 * 365 * 86400)
        XCTAssertEqual(h.prune(), 0)
        XCTAssertEqual(h.count, 1)
    }

    func testAgeAppliedOnLoad() {
        let config = ClipboardConfiguration(maxAge: 100)
        _ = add(makeHistory(config), "old")
        clock.advance(500)
        let h = makeHistory(config)
        XCTAssertEqual(h.items, [])
        XCTAssertEqual(h.loadReport.itemCount, 0)
    }

    func testClockGoingBackwardsDoesNotEvict() {
        let h = makeHistory(ClipboardConfiguration(maxAge: 100))
        _ = add(h, "a")
        clock.advance(-5000)
        XCTAssertEqual(h.prune(), 0)
        _ = add(h, "b")
        XCTAssertEqual(h.count, 2)
    }

    func testUpdateConfigurationAppliesRetentionImmediately() {
        let h = makeHistory()
        let all = (0..<5).map { add(h, "item \($0)") }
        var config = h.configuration
        config.maxItems = 2
        h.updateConfiguration(config)
        XCTAssertEqual(h.items.map(\.id), [all[4].id, all[3].id])
        XCTAssertEqual(h.configuration.maxItems, 2)
        XCTAssertEqual(makeHistory().count, 2, "persisted")
    }

    // MARK: exclusion at the store boundary

    func testAddHonoursExclusionList() {
        let h = makeHistory(ClipboardConfiguration(excludedBundleIDs: ["com.secret"]))
        XCTAssertEqual(h.add(.text("x"), sourceApp: SourceApp(bundleID: "com.secret")), .skipped(.excludedApp))
        XCTAssertEqual(h.items, [])
    }

    func testCaptureFromPasteboardAppliesRulesThenStores() {
        let h = makeHistory()
        let pb = FakePasteboard()
        pb.copy(text: "secret", extra: [pb.marker(PasteboardType.concealed)])
        XCTAssertEqual(h.capture(from: pb, sourceApp: nil), .skipped(.concealed))
        pb.copy(text: "public")
        XCTAssertEqual(h.capture(from: pb, sourceApp: nil).item?.searchText, "public")
        XCTAssertEqual(h.count, 1)
    }

    // MARK: restoring

    func testRestorePlainAndRichText() {
        let h = makeHistory()
        let plain = add(h, "héllo\nworld")
        XCTAssertEqual(h.pasteboardRepresentations(for: plain.id),
                       [PasteboardRepresentation(type: PasteboardType.plainText, data: Data("héllo\nworld".utf8))])
        let rtf = Data("{\\rtf1 x}".utf8), html = Data("<i>x</i>".utf8)
        let rich = h.add(.text("x", rtf: rtf, html: html), sourceApp: nil).item!
        XCTAssertEqual(h.pasteboardRepresentations(for: rich.id), [
            .init(type: PasteboardType.plainText, data: Data("x".utf8)),
            .init(type: PasteboardType.rtf, data: rtf),
            .init(type: PasteboardType.html, data: html),
        ])
        XCTAssertEqual(h.pasteboardRepresentations(for: "missing"), [])
    }

    func testRestoreLongTextFromBlob() {
        let h = makeHistory(ClipboardConfiguration(inlineTextBytes: 10))
        let text = "éé" + String(repeating: "long text ", count: 200)
        let item = add(h, text)
        XCTAssertTrue(item.isTextTruncated)
        XCTAssertEqual(item.searchText, "éélong t", "10 bytes: é is two bytes")
        XCTAssertEqual(item.byteCount, text.utf8.count)
        XCTAssertEqual(h.fullText(for: item.id), text)
        XCTAssertEqual(h.pasteboardRepresentations(for: item.id).first?.data, Data(text.utf8))
        let reopened = makeHistory(ClipboardConfiguration(inlineTextBytes: 10))
        XCTAssertEqual(reopened.fullText(for: item.id), text)
    }

    func testPrefixNeverSplitsCharacters() {
        XCTAssertEqual(ClipboardHistory.prefix(of: "aé👍b", maxBytes: 1), "a")
        XCTAssertEqual(ClipboardHistory.prefix(of: "aé👍b", maxBytes: 2), "a")
        XCTAssertEqual(ClipboardHistory.prefix(of: "aé👍b", maxBytes: 3), "aé")
        XCTAssertEqual(ClipboardHistory.prefix(of: "aé👍b", maxBytes: 6), "aé")
        XCTAssertEqual(ClipboardHistory.prefix(of: "aé👍b", maxBytes: 7), "aé👍")
        XCTAssertEqual(ClipboardHistory.prefix(of: "aé👍b", maxBytes: 100), "aé👍b")
        XCTAssertEqual(ClipboardHistory.prefix(of: "", maxBytes: 4), "")
    }

    func testRestoreFiles() throws {
        let h = makeHistory()
        let paths = ["/tmp/a b.txt", "/tmp/c.txt"]
        let item = h.add(.files(paths), sourceApp: nil).item!
        let reps = h.pasteboardRepresentations(for: item.id)
        XCTAssertEqual(reps.map(\.type), [PasteboardType.plainText, PasteboardType.legacyFilenames, PasteboardType.fileURL])
        XCTAssertEqual(String(decoding: reps[0].data, as: UTF8.self), "/tmp/a b.txt\n/tmp/c.txt")
        XCTAssertEqual(try PropertyListSerialization.propertyList(from: reps[1].data, format: nil) as? [String], paths)
        XCTAssertEqual(String(decoding: reps[2].data, as: UTF8.self), "file:///tmp/a%20b.txt")
        // What we emit is something our own capture rules read back identically.
        let pb = FakePasteboard()
        pb.set(reps.map { ($0.type, $0.data) })
        guard case .movedToTop(let again) = h.capture(from: pb, sourceApp: nil) else { return XCTFail() }
        XCTAssertEqual(again.id, item.id)
    }

    func testRestoreImage() {
        let h = makeHistory()
        let png = TestImages.png(3, 3)
        let stored = h.add(.image(png, type: PasteboardType.png), sourceApp: nil).item!
        XCTAssertEqual(h.pasteboardRepresentations(for: stored.id), [.init(type: PasteboardType.png, data: png)])
        let meta = h.add(.image(TestImages.png(4, 4), type: PasteboardType.png, keepData: false), sourceApp: nil).item!
        XCTAssertFalse(meta.isRestorable)
        XCTAssertEqual(meta.image?.pixelWidth, 4)
        XCTAssertEqual(h.pasteboardRepresentations(for: meta.id), [])
        XCTAssertEqual(files(in: blobDir), ["\(stored.id).img"])
    }

    func testRestoredTextRoundTripsThroughCaptureAsTheSameItem() {
        let h = makeHistory()
        let a = add(h, "alpha")
        _ = add(h, "beta")
        let pb = FakePasteboard()
        pb.set(h.pasteboardRepresentations(for: a.id).map { ($0.type, $0.data) })
        guard case .movedToTop(let again) = h.capture(from: pb, sourceApp: nil) else { return XCTFail() }
        XCTAssertEqual(again.id, a.id)
        XCTAssertEqual(h.items.first?.id, a.id)
    }

    // MARK: concurrency

    func testConcurrentUseIsSafe() {
        let h = makeHistory(ClipboardConfiguration(maxItems: 50))
        DispatchQueue.concurrentPerform(iterations: 8) { t in
            for i in 0..<40 {
                let item = h.add(.text("thread \(t % 4) item \(i % 20)"), sourceApp: nil).item
                _ = h.items.count
                if i % 7 == 0, let id = item?.id { h.setPinned(i % 2 == 0, id: id) }
                if i % 11 == 0, let id = item?.id { h.delete(id: id) }
                _ = h.prune()
            }
        }
        let ids = h.items.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertLessThanOrEqual(h.items.filter { !$0.isPinned }.count, 50)
        XCTAssertNil(h.lastPersistenceError)
        let reopened = makeHistory(ClipboardConfiguration(maxItems: 50))
        XCTAssertEqual(reopened.items, h.items)
        XCTAssertEqual(reopened.loadReport.status, .loaded)
    }
}
