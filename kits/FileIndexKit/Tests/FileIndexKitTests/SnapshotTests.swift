import Foundation
import XCTest
@testable import FileIndexKit

final class EntryTableTests: XCTestCase {
    private func insert(_ t: inout EntryTable, _ name: String, _ parent: UInt32, kind: EntryKind = .file) -> UInt32 {
        var n = name
        return n.withUTF8 { t.insert(name: $0, parent: parent, kind: kind.rawValue, mtime: 1, size: 2) }
    }

    func testInsertLookupPathRemove() {
        var t = EntryTable()
        let root = insert(&t, "/tmp/root", noEntry, kind: .folder)
        let a = insert(&t, "a", root, kind: .folder)
        let b = insert(&t, "b.txt", a)
        let c = insert(&t, "c.txt", a)
        let d = insert(&t, "d", a, kind: .folder)
        let e = insert(&t, "e.txt", d)
        XCTAssertEqual(t.liveCount, 6)
        XCTAssertEqual(t.lookup(parent: a, name: Array("b.txt".utf8)), b)
        XCTAssertNil(t.lookup(parent: a, name: Array("B.txt".utf8)), "lookup is exact bytes")
        XCTAssertNil(t.lookup(parent: root, name: Array("b.txt".utf8)))
        XCTAssertEqual(Set(t.children(of: a)), [b, c, d])
        var path: [UInt8] = []
        t.appendPath(of: e, to: &path)
        XCTAssertEqual(String(decoding: path, as: UTF8.self), "/tmp/root/a/d/e.txt")
        XCTAssertEqual(t.descendantCount(of: root), 5)
        XCTAssertEqual(t.rootID(of: e), root)

        var removed: [UInt32] = []
        t.removeSubtree(a, removed: &removed)
        XCTAssertEqual(Set(removed), [a, b, c, d, e])
        XCTAssertLessThan(removed.firstIndex(of: e)!, removed.firstIndex(of: d)!, "children before parents")
        XCTAssertEqual(t.liveCount, 1)
        XCTAssertNil(t.lookup(parent: a, name: Array("b.txt".utf8)))
        XCTAssertEqual(t.children(of: root), [])
        removed = []
        t.removeSubtree(a, removed: &removed)
        XCTAssertEqual(removed, [], "removing twice is a no-op")

        // Freed ids are parked until the pass ends, then reused; the reused slot is clean.
        let fresh = insert(&t, "fresh", root)
        XCTAssertFalse([a, b, c, d, e].contains(fresh), "no reuse inside the pass that freed the ids")
        t.removeSubtree(fresh, removed: &removed)
        removed = []
        t.releaseParkedIDs()
        let f = insert(&t, "f", root, kind: .folder)
        XCTAssertTrue([a, b, c, d, e, fresh].contains(f))
        XCTAssertEqual(t.children(of: f), [])
        XCTAssertEqual(t.slotCount, 7)
    }

    func testMoveKeepsIDAndSubtree() {
        var t = EntryTable()
        let root = insert(&t, "/r", noEntry, kind: .folder)
        let a = insert(&t, "a", root, kind: .folder)
        let b = insert(&t, "b", root, kind: .folder)
        let f = insert(&t, "f.txt", a)
        Array("renamed".utf8).withUnsafeBufferPointer { t.move(a, toParent: b, name: $0) }
        var path: [UInt8] = []
        t.appendPath(of: f, to: &path)
        XCTAssertEqual(String(decoding: path, as: UTF8.self), "/r/b/renamed/f.txt")
        XCTAssertNil(t.lookup(parent: root, name: Array("a".utf8)))
        XCTAssertEqual(t.lookup(parent: b, name: Array("renamed".utf8)), a)
        XCTAssertEqual(t.children(of: root), [b])
    }

    func testHashCollisionChainsSurviveRemoval() {
        var t = EntryTable()
        let root = insert(&t, "/r", noEntry, kind: .folder)
        var ids: [UInt32] = []
        for i in 0..<5_000 { ids.append(insert(&t, "name-\(i)", root)) }
        var removed: [UInt32] = []
        for i in stride(from: 0, to: 5_000, by: 2) { t.removeSubtree(ids[i], removed: &removed) }
        for i in 0..<5_000 {
            let found = t.lookup(parent: root, name: Array("name-\(i)".utf8))
            XCTAssertEqual(found, i % 2 == 0 ? nil : ids[i])
        }
        XCTAssertEqual(t.children(of: root).count, 2_500)
    }

    func testCompactNamesKeepsIDs() {
        var t = EntryTable()
        let root = insert(&t, "/r", noEntry, kind: .folder)
        let keep = insert(&t, "keep.txt", root)
        let gone = insert(&t, "a-very-long-name-that-will-be-garbage.txt", root)
        var removed: [UInt32] = []
        t.removeSubtree(gone, removed: &removed)
        XCTAssertGreaterThan(t.wastedNameBytes, 0)
        let before = t.names.count
        t.compactNames()
        XCTAssertLessThan(t.names.count, before)
        XCTAssertEqual(t.wastedNameBytes, 0)
        XCTAssertEqual(t.lookup(parent: root, name: Array("keep.txt".utf8)), keep)
        XCTAssertEqual(IndexView(t).path(of: EntryID(keep)), "/r/keep.txt")
    }
}

final class SnapshotTests: XCTestCase {
    private func sample() -> (EntryTable, SnapshotMeta) {
        var t = EntryTable()
        func ins(_ name: String, _ parent: UInt32, _ kind: EntryKind, _ mtime: Int64 = 123_456_789_000, _ size: UInt64 = 0) -> UInt32 {
            var n = name
            return n.withUTF8 { t.insert(name: $0, parent: parent, kind: kind.rawValue, mtime: mtime, size: size) }
        }
        let root = ins("/tmp/snap-root", noEntry, .folder)
        let docs = ins("docs", root, .folder)
        _ = ins("readme.md", docs, .file, 1_700_000_000_123_456_789, 42)
        _ = ins("Cafe\u{301}.txt", docs, .file, -5, UInt64.max)
        let app = ins("My.app", root, .package)
        let doomed = ins("doomed", root, .folder)
        _ = ins("x", doomed, .file)
        var removed: [UInt32] = []
        t.removeSubtree(doomed, removed: &removed) // leaves tombstones
        t.releaseParkedIDs()
        _ = app
        let meta = SnapshotMeta(savedAt: 1_800_000_000, roots: [RootMeta(
            configuredPath: "/tmp/snap-root", canonicalPath: "/tmp/snap-root", entryID: root, rulesFingerprint: 77,
            scanComplete: true, lastScan: 1_799_999_999, lastEventID: UInt64.max - 3, volumeUUID: "U", unreadableDirectoryCount: 2)])
        return (t, meta)
    }

    func testRoundTrip() throws {
        let (t, meta) = sample()
        let data = try SnapshotCodec.encode(table: t, meta: meta)
        let (t2, meta2) = try SnapshotCodec.decode(data)
        XCTAssertEqual(meta2, meta)
        XCTAssertEqual(t2.liveCount, t.liveCount)
        XCTAssertEqual(t2.slotCount, t.slotCount)
        XCTAssertEqual(t2.freeList.sorted(), t.freeList.sorted())
        let v1 = IndexView(t), v2 = IndexView(t2)
        v1.forEachEntry { id in XCTAssertEqual(v1.record(of: id), v2.record(of: id)) }
        v1.forEachEntry { id in XCTAssertEqual(v1.path(of: id), v2.path(of: id)) }
        XCTAssertEqual(v2.entryID(forPath: "/tmp/snap-root/docs/readme.md").flatMap { v2.size(of: $0) }, 42)
        XCTAssertEqual(v2.entryID(forPath: "/tmp/snap-root/docs/Cafe\u{301}.txt").flatMap { v2.size(of: $0) }, UInt64.max)
        XCTAssertNil(v2.entryID(forPath: "/tmp/snap-root/doomed/x"))
        XCTAssertNil(v2.entryID(forPath: "/tmp/snap-root-other"))
        // Encoding is deterministic.
        XCTAssertEqual(try SnapshotCodec.encode(table: t2, meta: meta2), data)
    }

    func testEmptyTableRoundTrips() throws {
        let data = try SnapshotCodec.encode(table: EntryTable(), meta: SnapshotMeta(savedAt: 0, roots: []))
        let (t, meta) = try SnapshotCodec.decode(data)
        XCTAssertEqual(t.liveCount, 0)
        XCTAssertEqual(meta.roots, [])
    }

    func testTruncationIsRejectedAtEveryLength() throws {
        let (t, meta) = sample()
        let data = try SnapshotCodec.encode(table: t, meta: meta)
        XCTAssertThrowsError(try SnapshotCodec.decode(Data())) { XCTAssertEqual($0 as? SnapshotError, .tooShort) }
        for length in 0..<data.count {
            XCTAssertThrowsError(try SnapshotCodec.decode(data.prefix(length)), "length \(length)")
        }
        XCTAssertThrowsError(try SnapshotCodec.decode(data + Data([0])), "trailing garbage")
    }

    func testEveryFlippedByteIsRejectedOrHarmless() throws {
        let (t, meta) = sample()
        let data = try SnapshotCodec.encode(table: t, meta: meta)
        for offset in 0..<data.count {
            var copy = data
            copy[offset] ^= 0x5A
            let reserved = (28..<32).contains(offset) || (40..<64).contains(offset)
            if reserved {
                _ = try? SnapshotCodec.decode(copy) // must simply not crash
            } else {
                XCTAssertThrowsError(try SnapshotCodec.decode(copy), "offset \(offset)")
            }
        }
    }

    func testSpecificHeaderErrors() throws {
        let (t, meta) = sample()
        let data = try SnapshotCodec.encode(table: t, meta: meta)
        var bad = data; bad[0] = 0
        XCTAssertThrowsError(try SnapshotCodec.decode(bad)) { XCTAssertEqual($0 as? SnapshotError, .badMagic) }
        bad = data; bad[8] = 9
        XCTAssertThrowsError(try SnapshotCodec.decode(bad)) { XCTAssertEqual($0 as? SnapshotError, .unsupportedVersion(9)) }
        bad = data; bad[16] = 0xFF; bad[17] = 0xFF; bad[18] = 0xFF; bad[19] = 0xFF
        XCTAssertThrowsError(try SnapshotCodec.decode(bad)) { XCTAssertEqual($0 as? SnapshotError, .sizeMismatch) }
        bad = data; bad[data.count - 1] ^= 1
        XCTAssertThrowsError(try SnapshotCodec.decode(bad)) { XCTAssertEqual($0 as? SnapshotError, .checksumMismatch) }
        XCTAssertThrowsError(try SnapshotCodec.decode(Data(repeating: 0x41, count: 4_096)))
        XCTAssertThrowsError(try SnapshotCodec.decode(Data("not a snapshot at all, just some text that is long enough to pass the header size check".utf8)))
    }

    /// Structurally invalid content with a *valid* checksum must be caught by validation.
    func testCorruptButChecksummedContentIsRejected() throws {
        func expectCorrupt(_ label: String, _ mutate: (inout EntryTable, inout SnapshotMeta) -> Void) throws {
            var (t, meta) = sample()
            mutate(&t, &meta)
            let data = try SnapshotCodec.encode(table: t, meta: meta)
            XCTAssertThrowsError(try SnapshotCodec.decode(data), label) { error in
                guard case SnapshotError.corruptEntries = error else { return XCTFail("\(label): \(error)") }
            }
        }
        try expectCorrupt("parent cycle") { t, _ in t.parents[1] = 5; t.kinds[5] = 1; t.parents[5] = 1; t.nameLengths[5] = 1 }
        try expectCorrupt("self parent") { t, _ in t.parents[1] = 1 }
        try expectCorrupt("parent out of range") { t, _ in t.parents[2] = 9_999 }
        try expectCorrupt("parent is a file") { t, _ in t.parents[3] = 2 }
        try expectCorrupt("parent is a tombstone") { t, _ in t.parents[2] = 5 }
        try expectCorrupt("name offset out of range") { t, _ in t.nameOffsets[2] = 1_000_000 }
        try expectCorrupt("name length out of range") { t, _ in t.nameLengths[2] = 60_000 }
        try expectCorrupt("empty name") { t, _ in t.nameLengths[2] = 0 }
        try expectCorrupt("bad kind") { t, _ in t.kinds[2] = 7 }
        try expectCorrupt("orphan root") { t, _ in t.parents[1] = noEntry }
        try expectCorrupt("root id out of range") { _, m in m.roots[0].entryID = 500 }
        try expectCorrupt("root is not the root") { _, m in m.roots[0].entryID = 1 }
        try expectCorrupt("duplicate roots") { _, m in m.roots.append(m.roots[0]) }
        try expectCorrupt("duplicate names") { t, _ in t.nameOffsets[3] = t.nameOffsets[2]; t.nameLengths[3] = t.nameLengths[2] }
    }

    func testCorruptMetadata() throws {
        let (t, _) = sample()
        // Hand-build a file whose metadata is not JSON but whose checksum is right.
        var data = try SnapshotCodec.encode(table: t, meta: SnapshotMeta(savedAt: 0, roots: []))
        let metaLength = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: UInt32.self) })
        for i in (data.count - metaLength)..<data.count { data[i] = UInt8(ascii: "!") }
        let sum = data.withUnsafeBytes { SnapshotCodec.checksum(UnsafeRawBufferPointer(rebasing: $0[64...])) }
        withUnsafeBytes(of: sum.littleEndian) { data.replaceSubrange(32..<40, with: $0) }
        XCTAssertThrowsError(try SnapshotCodec.decode(data)) { XCTAssertEqual($0 as? SnapshotError, .corruptMetadata) }
    }

    func testDirectoryStorageIsAtomicAndTolerant() throws {
        let t = TempDir("storage")
        let storage = DirectorySnapshotStorage(directory: t.url.appendingPathComponent("nested/dir"))
        XCTAssertNil(try storage.load(), "no file yet")
        try storage.remove() // nothing to remove: fine
        try storage.save(Data("one".utf8))
        XCTAssertEqual(try storage.load(), Data("one".utf8))
        try storage.save(Data("two".utf8))
        XCTAssertEqual(try storage.load(), Data("two".utf8))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: t.p("nested/dir"))
        XCTAssertEqual(leftovers, ["file-index.snapshot"], "no temporary files left behind")
        try storage.remove()
        XCTAssertNil(try storage.load())
        // A directory where the file should be is an error, not a crash.
        t.dir("blocked/file-index.snapshot")
        let blocked = DirectorySnapshotStorage(directory: t.url.appendingPathComponent("blocked"))
        XCTAssertThrowsError(try blocked.save(Data("x".utf8)))
    }
}
