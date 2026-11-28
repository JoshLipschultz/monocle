import XCTest
@testable import ClipboardKit

final class PersistenceTests: KitTestCase {
    @discardableResult
    func seed(_ h: ClipboardHistory) -> [ClipboardItem] {
        var out: [ClipboardItem] = []
        out.append(h.add(.text("plain"), sourceApp: SourceApp(bundleID: "com.a", name: "A")).item!)
        clock.advance(1)
        out.append(h.add(.text("rich", rtf: Data("rtf".utf8), html: Data("html".utf8)), sourceApp: nil).item!)
        clock.advance(1)
        out.append(h.add(.files(["/tmp/x", "/tmp/y"]), sourceApp: nil).item!)
        clock.advance(1)
        out.append(h.add(.image(TestImages.png(9, 9), type: PasteboardType.png), sourceApp: nil).item!)
        clock.advance(1)
        return out
    }

    func testRoundTrip() {
        let h = makeHistory()
        let seeded = seed(h)
        h.setPinned(true, id: seeded[0].id)
        let reopened = makeHistory()
        XCTAssertEqual(reopened.items, h.items)
        XCTAssertEqual(reopened.loadReport, ClipboardLoadReport(status: .loaded, itemCount: 4, droppedItems: 0, removedStrayFiles: 0))
        XCTAssertTrue(reopened.item(id: seeded[0].id)!.isPinned)
        for item in seeded {
            XCTAssertEqual(reopened.pasteboardRepresentations(for: item.id), h.pasteboardRepresentations(for: item.id))
            XCTAssertFalse(reopened.pasteboardRepresentations(for: item.id).isEmpty)
        }
        // De-duplication still works after a reload (the hash is persisted).
        guard case .movedToTop(let again) = reopened.add(.text("plain"), sourceApp: nil) else { return XCTFail() }
        XCTAssertEqual(again.id, seeded[0].id)
    }

    func testFreshDirectoryReport() {
        let h = makeHistory()
        XCTAssertEqual(h.loadReport, ClipboardLoadReport(status: .fresh, itemCount: 0, droppedItems: 0, removedStrayFiles: 0))
        XCTAssertEqual(files(in: dir), ["blobs"], "nothing is written until something is recorded")
    }

    func testPermissions() throws {
        let h = makeHistory(ClipboardConfiguration(inlineTextBytes: 4))
        seed(h)
        _ = h.add(.text("long enough for a text blob"), sourceApp: nil)
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertEqual(try mode(blobDir), 0o700)
        XCTAssertEqual(try mode(indexURL), 0o600)
        let blobs = files(in: blobDir)
        XCTAssertEqual(Set(blobs.map { ($0 as NSString).pathExtension }), ["txt", "rtf", "html", "img"])
        for name in blobs {
            XCTAssertEqual(try mode(blobDir.appendingPathComponent(name)), 0o600, name)
        }
    }

    func testPermissionsAreExactEvenUnderAPermissiveOrStrictUmask() throws {
        for mask: mode_t in [0, 0o077, 0o277] {
            let old = umask(mask)
            defer { umask(old) }
            let d = root.appendingPathComponent("umask-\(mask)")
            let h = ClipboardHistory(directory: d, clock: clock)
            _ = h.add(.image(TestImages.png(2, 2), type: PasteboardType.png), sourceApp: nil)
            XCTAssertNil(h.lastPersistenceError)
            XCTAssertEqual(try mode(d), 0o700)
            XCTAssertEqual(try mode(d.appendingPathComponent("index.json")), 0o600)
            let blob = d.appendingPathComponent("blobs").appendingPathComponent(files(in: d.appendingPathComponent("blobs"))[0])
            XCTAssertEqual(try mode(blob), 0o600)
        }
    }

    func testExistingLooseDirectoryIsTightened() throws {
        try FileManager.default.createDirectory(at: blobDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        chmod(dir.path, 0o755)
        XCTAssertEqual(try mode(dir), 0o755)
        _ = makeHistory()
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertEqual(try mode(blobDir), 0o700)
    }

    func testRewritingKeepsModeAndLeavesNoTempFiles() throws {
        let h = makeHistory()
        for i in 0..<20 {
            _ = h.add(.text("item \(i)", rtf: Data("r\(i)".utf8)), sourceApp: nil)
        }
        XCTAssertEqual(try mode(indexURL), 0o600)
        XCTAssertEqual(files(in: dir), ["blobs", "index.json"])
        XCTAssertEqual(files(in: blobDir).count, 20)
        XCTAssertFalse(files(in: blobDir).contains { $0.hasPrefix(".tmp-") })
    }

    func testIndexIsVersionedJSON() throws {
        seed(makeHistory())
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: indexURL)) as? [String: Any]
        XCTAssertEqual(obj?["schemaVersion"] as? Int, 1)
        XCTAssertEqual((obj?["items"] as? [Any])?.count, 4)
    }

    func testAtomicWriteReplacesAndFailsCleanly() throws {
        let storage = ClipboardStorage(directory: dir)
        try storage.prepare()
        let target = dir.appendingPathComponent("file.bin")
        try storage.writeAtomically(Data("one".utf8), to: target)
        try storage.writeAtomically(Data(), to: target)
        XCTAssertEqual(try Data(contentsOf: target), Data())
        let big = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0) })
        try storage.writeAtomically(big, to: target)
        XCTAssertEqual(try Data(contentsOf: target), big)
        XCTAssertEqual(try mode(target), 0o600)
        // Destination directory missing: throws and leaves nothing behind.
        XCTAssertThrowsError(try storage.writeAtomically(big, to: dir.appendingPathComponent("nope/file.bin")))
        // Destination is a directory: rename fails, temp is cleaned up.
        XCTAssertThrowsError(try storage.writeAtomically(big, to: blobDir))
        XCTAssertEqual(files(in: dir), ["blobs", "file.bin"])
    }

    // MARK: corruption

    // Formerly testGarbageIndexIsQuarantinedAndBlobsRemoved. The review showed
    // that the quarantine copy kept clipboard text outside retention, so an
    // unparseable index is now deleted outright, together with its blobs.
    func testGarbageIndexIsDeletedWithItsBlobsAndNoCopyIsKept() throws {
        let h = makeHistory()
        seed(h)
        XCTAssertFalse(files(in: blobDir).isEmpty)
        for junk in [Data("{ not json".utf8), Data(), Data([0xFF, 0x00, 0x12]), Data("[]".utf8), Data("null".utf8),
                     Data(#"{"items": []}"#.utf8), Data(#"{"schemaVersion": "1", "items": []}"#.utf8),
                     Data(#"{"schemaVersion": 1}"#.utf8), Data(#"{"schemaVersion": 1, "items": {}}"#.utf8)] {
            try junk.write(to: indexURL)
            let r = makeHistory()
            XCTAssertEqual(r.loadReport.status, .recovered, String(decoding: junk, as: UTF8.self))
            XCTAssertEqual(r.items, [])
            XCTAssertEqual(files(in: blobDir), [], "unreachable clipboard data is not left on disk")
            XCTAssertEqual(files(in: dir), ["blobs"], "no copy of the unusable index is kept")
            // The history works normally afterwards.
            XCTAssertNotNil(r.add(.text("after recovery"), sourceApp: nil).item)
            XCTAssertEqual(makeHistory().items.map(\.searchText), ["after recovery"])
            XCTAssertTrue(r.clearAll())
            XCTAssertEqual(files(in: dir), ["blobs"])
            seed(r)
        }
    }

    func testTruncatedIndexIsRecovered() throws {
        seed(makeHistory())
        let data = try Data(contentsOf: indexURL)
        for cut in stride(from: 0, to: data.count, by: max(1, data.count / 40)) {
            try data.prefix(cut).write(to: indexURL)
            let r = makeHistory()
            XCTAssertEqual(r.loadReport.status, .recovered)
            XCTAssertEqual(r.items, [])
            XCTAssertEqual(files(in: dir), ["blobs"])
        }
    }

    func testInvalidRecordsAreDroppedIndividually() throws {
        let h = makeHistory()
        let seeded = seed(h)
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: indexURL)) as! [String: Any]
        var items = obj["items"] as! [[String: Any]]
        XCTAssertEqual(items.count, 4)
        // items are stored most recent first: image, files, rich, plain.
        var badKind = items[0]; badKind["kind"] = "hologram"
        var noID = items[1]; noID.removeValue(forKey: "id")
        var traversal = items[3]; traversal["id"] = "../../../evil"
        var duplicate = items[2]
        duplicate["title"] = "duplicate id"
        var negative = items[3]; negative["id"] = "AAAA"; negative["copyCount"] = 0
        var emptyFiles = items[1]; emptyFiles["id"] = "BBBB"; emptyFiles["filePaths"] = [String]()
        var relFiles = items[1]; relFiles["id"] = "CCCC"; relFiles["filePaths"] = ["relative/path"]
        let good = items[2]
        items = [badKind, noID, traversal, good, duplicate, negative, emptyFiles, relFiles]
        obj["items"] = items + [42, "string", NSNull(), [1, 2]] as [Any]
        try JSONSerialization.data(withJSONObject: obj).write(to: indexURL)

        let r = makeHistory()
        XCTAssertEqual(r.loadReport.status, .recovered)
        XCTAssertEqual(r.items.map(\.id), [seeded[1].id])
        XCTAssertEqual(r.items.first?.title, "rich", "first occurrence of a duplicated id wins")
        XCTAssertEqual(r.loadReport.droppedItems, 11)
        XCTAssertEqual(Set(files(in: blobDir)), ["\(seeded[1].id).rtf", "\(seeded[1].id).html"],
                       "blobs of dropped records are removed")
        XCTAssertFalse(files(in: dir).contains("index.corrupt.json"), "a readable index is repaired in place")
        // The repaired index was saved: a second load is clean.
        XCTAssertEqual(makeHistory().loadReport.status, .loaded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
    }

    func testTamperedIdCannotEscapeTheDirectory() throws {
        let victim = root.appendingPathComponent("victim.img")
        try Data("precious".utf8).write(to: victim)
        let h = makeHistory()
        _ = h.add(.image(TestImages.png(2, 2), type: PasteboardType.png), sourceApp: nil)
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: indexURL)) as! [String: Any]
        var items = obj["items"] as! [[String: Any]]
        items[0]["id"] = "../../victim"
        obj["items"] = items
        try JSONSerialization.data(withJSONObject: obj).write(to: indexURL)
        let r = makeHistory()
        XCTAssertEqual(r.items, [])
        XCTAssertFalse(r.delete(id: "../../victim"))
        XCTAssertEqual(try Data(contentsOf: victim), Data("precious".utf8))
        XCTAssertFalse(ClipboardItem.isSafeID(""))
        XCTAssertFalse(ClipboardItem.isSafeID("a/b"))
        XCTAssertFalse(ClipboardItem.isSafeID("a.b"))
        XCTAssertFalse(ClipboardItem.isSafeID(String(repeating: "a", count: 65)))
        XCTAssertTrue(ClipboardItem.isSafeID(UUID().uuidString))
    }

    func testMissingBlobsDegradeOrDrop() throws {
        let h = makeHistory(ClipboardConfiguration(inlineTextBytes: 8))
        let rich = h.add(.text("rich", rtf: Data("rtf".utf8), html: Data("html".utf8)), sourceApp: nil).item!
        clock.advance(1)
        let image = h.add(.image(TestImages.png(9, 9), type: PasteboardType.png), sourceApp: nil).item!
        clock.advance(1)
        let long = h.add(.text("a text long enough to need a blob"), sourceApp: nil).item!
        clock.advance(1)
        let half = h.add(.text("half", rtf: Data("rtf".utf8), html: Data("html".utf8)), sourceApp: nil).item!
        for name in files(in: blobDir) where !name.hasPrefix(half.id) || name.hasSuffix(".rtf") {
            try FileManager.default.removeItem(at: blobDir.appendingPathComponent(name))
        }
        let r = makeHistory(ClipboardConfiguration(inlineTextBytes: 8))
        XCTAssertEqual(r.loadReport.status, .recovered)
        XCTAssertNil(r.item(id: long.id), "text whose body is gone is dropped")
        XCTAssertEqual(r.item(id: rich.id)?.kind, .text, "rich text degrades to plain")
        XCTAssertEqual(r.pasteboardRepresentations(for: rich.id).map(\.type), [PasteboardType.plainText])
        XCTAssertEqual(r.item(id: image.id)?.isRestorable, false, "image degrades to metadata only")
        XCTAssertEqual(r.pasteboardRepresentations(for: image.id), [])
        XCTAssertEqual(r.item(id: half.id)?.kind, .richText)
        XCTAssertEqual(r.pasteboardRepresentations(for: half.id).map(\.type), [PasteboardType.plainText, PasteboardType.html])
        XCTAssertEqual(makeHistory(ClipboardConfiguration(inlineTextBytes: 8)).loadReport.status, .loaded, "repair was saved")
    }

    func testBlobVanishingWhileRunningDoesNotCrash() throws {
        let h = makeHistory(ClipboardConfiguration(inlineTextBytes: 8))
        let long = h.add(.text("a text long enough to need a blob"), sourceApp: nil).item!
        let image = h.add(.image(TestImages.png(9, 9), type: PasteboardType.png), sourceApp: nil).item!
        for name in files(in: blobDir) { try FileManager.default.removeItem(at: blobDir.appendingPathComponent(name)) }
        XCTAssertNil(h.fullText(for: long.id))
        XCTAssertEqual(h.pasteboardRepresentations(for: long.id), [])
        XCTAssertEqual(h.pasteboardRepresentations(for: image.id), [])
    }

    func testOrphanBlobsAndTempFilesAreRemovedOnLoad() throws {
        let h = makeHistory()
        let seeded = seed(h)
        try Data("orphan".utf8).write(to: blobDir.appendingPathComponent("\(UUID().uuidString).img"))
        try Data("orphan".utf8).write(to: blobDir.appendingPathComponent("\(seeded[0].id).rtf"))
        try Data("partial".utf8).write(to: blobDir.appendingPathComponent(".tmp-\(UUID().uuidString)"))
        try Data("partial".utf8).write(to: dir.appendingPathComponent(".tmp-\(UUID().uuidString)"))
        try Data("mine".utf8).write(to: dir.appendingPathComponent("unrelated.txt"))
        let before = h.items
        let r = makeHistory()
        XCTAssertEqual(r.loadReport.removedStrayFiles, 4)
        XCTAssertEqual(r.loadReport.status, .loaded)
        XCTAssertEqual(r.items, before)
        XCTAssertEqual(files(in: blobDir).count, 3)
        XCTAssertEqual(files(in: dir), ["blobs", "index.json", "unrelated.txt"], "files the kit does not own are left alone")
    }

    // MARK: schema versions

    func testNewerSchemaIsLeftUntouchedAndReadOnly() throws {
        let h = makeHistory()
        seed(h)
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: indexURL)) as! [String: Any]
        obj["schemaVersion"] = 99
        obj["futureField"] = ["x": 1]
        let future = try JSONSerialization.data(withJSONObject: obj)
        try future.write(to: indexURL)
        let blobsBefore = files(in: blobDir)

        let r = makeHistory()
        XCTAssertEqual(r.loadReport.status, .unsupportedSchema(version: 99))
        XCTAssertEqual(r.items, [])
        XCTAssertEqual(r.add(.text("x"), sourceApp: nil), .skipped(.storageUnavailable))
        XCTAssertFalse(r.setPinned(true, id: "x"))
        XCTAssertFalse(r.delete(id: "x"))
        XCTAssertEqual(r.prune(), 0)
        r.updateConfiguration(ClipboardConfiguration(maxItems: 0))
        XCTAssertEqual(try Data(contentsOf: indexURL), future, "the newer index is not overwritten")
        XCTAssertEqual(files(in: blobDir), blobsBefore, "its blobs are not deleted")

        // Only an explicit clear-all discards it and makes the history usable.
        r.clearAll()
        XCTAssertEqual(files(in: dir), ["blobs"])
        XCTAssertEqual(files(in: blobDir), [])
        r.updateConfiguration(ClipboardConfiguration())
        XCTAssertNotNil(r.add(.text("x"), sourceApp: nil).item)
        XCTAssertEqual(makeHistory().loadReport.status, .loaded)
    }

    func testSchemaVersionZeroOrNegativeIsTreatedAsCorrupt() throws {
        for v in [0, -3] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(#"{"schemaVersion": \#(v), "items": []}"#.utf8).write(to: indexURL)
            let r = makeHistory()
            XCTAssertEqual(r.loadReport.status, .recovered)
            XCTAssertNotNil(r.add(.text("x"), sourceApp: nil).item)
            r.clearAll()
        }
    }

    // MARK: unusable storage

    func testIndexPathIsADirectory() throws {
        try FileManager.default.createDirectory(at: indexURL, withIntermediateDirectories: true)
        let h = makeHistory()
        // An empty directory holds nothing: it is removed and the history starts fresh.
        XCTAssertEqual(h.loadReport.status, .fresh)
        XCTAssertNotNil(h.add(.text("x"), sourceApp: nil).item)
        XCTAssertNil(h.lastPersistenceError)
        XCTAssertEqual(makeHistory().items.map(\.searchText), ["x"])
    }

    func testIndexPathIsANonEmptyDirectoryIsLeftAloneAndReadOnly() throws {
        try FileManager.default.createDirectory(at: indexURL, withIntermediateDirectories: true)
        let inner = indexURL.appendingPathComponent("someone-elses-file")
        try Data("keep".utf8).write(to: inner)
        let h = makeHistory()
        XCTAssertEqual(h.loadReport.status, .indexUnreadable)
        XCTAssertNotNil(h.lastPersistenceError)
        XCTAssertEqual(h.add(.text("x"), sourceApp: nil), .skipped(.storageUnavailable))
        XCTAssertEqual(h.prune(), 0)
        XCTAssertFalse(h.clearAll(), "the directory cannot be cleared away, and that is reported")
        XCTAssertNotNil(h.lastPersistenceError)
        XCTAssertEqual(h.add(.text("x"), sourceApp: nil), .skipped(.storageUnavailable), "still read-only")
        XCTAssertEqual(try Data(contentsOf: inner), Data("keep".utf8))
    }

    func testStorageDirectoryCannotBeCreated() throws {
        let file = root.appendingPathComponent("a-file")
        try Data("x".utf8).write(to: file)
        let h = ClipboardHistory(directory: file.appendingPathComponent("sub"), clock: clock)
        XCTAssertEqual(h.loadReport.status, .storageUnavailable)
        XCTAssertNotNil(h.lastPersistenceError)
        XCTAssertEqual(h.add(.text("x"), sourceApp: nil), .skipped(.storageUnavailable))
        XCTAssertEqual(h.items, [])
        h.clearAll()   // must not crash
        XCTAssertEqual(try Data(contentsOf: file), Data("x".utf8))
    }

    func testIndexWriteFailureKeepsMemoryStateAndRecovers() throws {
        let h = makeHistory()
        _ = h.add(.text("one"), sourceApp: nil)
        chmod(dir.path, 0o500)   // directory not writable: the temp file cannot be created
        defer { chmod(dir.path, 0o700) }
        XCTAssertNotNil(h.add(.text("two"), sourceApp: nil).item)
        XCTAssertNotNil(h.lastPersistenceError)
        XCTAssertEqual(h.count, 2)
        chmod(dir.path, 0o700)
        XCTAssertNotNil(h.add(.text("three"), sourceApp: nil).item)
        XCTAssertNil(h.lastPersistenceError)
        XCTAssertEqual(makeHistory().count, 3, "the next successful save includes everything")
    }

    func testBlobWriteFailureRefusesTheItem() throws {
        let h = makeHistory()
        chmod(blobDir.path, 0o500)
        defer { chmod(blobDir.path, 0o700) }
        XCTAssertEqual(h.add(.image(TestImages.png(2, 2), type: PasteboardType.png), sourceApp: nil),
                       .skipped(.storageUnavailable))
        XCTAssertEqual(h.items, [])
        XCTAssertNotNil(h.lastPersistenceError)
        XCTAssertNotNil(h.add(.text("no blob needed"), sourceApp: nil).item)
    }
}
