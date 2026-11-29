import Foundation

/// Where the snapshot lives. Injected so tests use temporary directories (or memory).
public protocol SnapshotStorage: Sendable {
    /// The stored snapshot, or nil when there is none.
    func load() throws -> Data?
    /// Replaces the stored snapshot atomically.
    func save(_ data: Data) throws
    /// Deletes the stored snapshot, if any.
    func remove() throws
}

/// Stores the snapshot as one file in a directory you choose. Writes are atomic (temporary
/// file + rename); loads map the file when that is safe, so loading is a single read.
public struct DirectorySnapshotStorage: SnapshotStorage {
    public let fileURL: URL

    public init(directory: URL, fileName: String = "file-index.snapshot") {
        fileURL = directory.appendingPathComponent(fileName, isDirectory: false)
    }

    public func load() throws -> Data? {
        do {
            return try Data(contentsOf: fileURL, options: .mappedIfSafe)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    public func save(_ data: Data) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    public func remove() throws {
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Nothing to remove.
        }
    }
}

/// Keeps the snapshot in memory; for tests and previews.
public final class InMemorySnapshotStorage: SnapshotStorage, @unchecked Sendable {
    private let box = Locked<Data?>(nil)
    public init(_ data: Data? = nil) { box.withLock { $0 = data } }
    public func load() -> Data? { box.withLock { $0 } }
    public func save(_ data: Data) { box.withLock { $0 = data } }
    public func remove() { box.withLock { $0 = nil } }
}

/// Why a snapshot was rejected. A rejected snapshot is never fatal: the index starts empty
/// and crawls.
public enum SnapshotError: Error, Equatable {
    case tooShort
    case badMagic
    case unsupportedVersion(UInt32)
    case sizeMismatch
    case checksumMismatch
    case corruptMetadata
    case corruptEntries(String)
}

/// Per-root state persisted next to the entries.
struct RootMeta: Codable, Equatable {
    var configuredPath: String
    var canonicalPath: String
    var entryID: UInt32
    var rulesFingerprint: UInt64
    var scanComplete: Bool
    /// Seconds since the reference date (the representation `Date` stores, so it round-trips exactly).
    var lastScan: Double?
    var lastEventID: UInt64?
    var volumeUUID: String?
    var unreadableDirectoryCount: Int
}

struct SnapshotMeta: Codable, Equatable {
    var savedAt: Double
    var roots: [RootMeta]
}

/// Snapshot file format, version 2. All integers little-endian.
///
/// Version 2 added the flags column (which folders hold a repository). A version 1 file is
/// rejected like any unsupported one, so the index crawls once and every flag is right; loading it
/// with no flags would leave every repository unflagged until its folder changed.
///
///     0   8  magic "MNCLFIDX"
///     8   4  version (2)
///     12  4  header size (64)
///     16  4  slot count N (live entries + tombstones; an entry's id is its slot)
///     20  4  name arena length A
///     24  4  metadata length M
///     28  4  reserved
///     32  8  checksum of everything after the header
///     40 24  reserved
///     64     mtimes  N x i64 (ns since 1970)   sizes N x u64
///            nameOffsets N x u32               parents N x u32 (0xFFFFFFFF = root/none)
///            nameLengths N x u16               kinds N x u8 (0 file, 1 folder, 2 package, 255 free slot)
///            flags N x u8 (`EntryFlags`; only on folders)
///            name arena A bytes                metadata M bytes (JSON: roots, event ids, volume UUIDs)
///
/// Decoding copies each column with one `memcpy` and validates every offset, parent and kind,
/// so a truncated or corrupted file is rejected instead of trapping later.
enum SnapshotCodec {
    static let magic: [UInt8] = Array("MNCLFIDX".utf8)
    static let version: UInt32 = 2
    static let headerSize = 64
    /// mtime 8, size 8, name offset 4, parent 4, name length 2, kind 1, flags 1.
    static let bytesPerEntry = 8 + 8 + 4 + 4 + 2 + 1 + 1

    static func checksum(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
        var h: UInt64 = 0x9E37_79B9_7F4A_7C15
        let words = bytes.count / 8
        var i = 0
        while i < words {
            let w = bytes.loadUnaligned(fromByteOffset: i &* 8, as: UInt64.self)
            h = (h ^ UInt64(littleEndian: w)) &* 0x0000_0100_0000_01b3
            h = (h << 29) | (h >> 35)
            i &+= 1
        }
        for k in (words * 8)..<bytes.count { h = (h ^ UInt64(bytes[k])) &* 0x0000_0100_0000_01b3 }
        return h ^ UInt64(bytes.count)
    }

    static func encode(table: EntryTable, meta: SnapshotMeta) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let metaData = try encoder.encode(meta)
        let n = table.slotCount
        let bodySize = n * bytesPerEntry + table.names.count + metaData.count
        var data = Data(count: headerSize + bodySize)
        data.withUnsafeMutableBytes { raw in
            var offset = headerSize
            func put<T>(_ array: [T]) {
                array.withUnsafeBytes { src in
                    if src.count > 0 { memcpy(raw.baseAddress! + offset, src.baseAddress!, src.count) }
                    offset += src.count
                }
            }
            put(table.mtimes); put(table.sizes); put(table.nameOffsets); put(table.parents)
            put(table.nameLengths); put(table.kinds); put(table.flags); put(table.names)
            metaData.withUnsafeBytes { src in
                if src.count > 0 { memcpy(raw.baseAddress! + offset, src.baseAddress!, src.count) }
                offset += src.count
            }
            precondition(offset == raw.count)
            let sum = checksum(UnsafeRawBufferPointer(rebasing: raw[headerSize...]))
            _ = magic.withUnsafeBytes { memcpy(raw.baseAddress!, $0.baseAddress!, 8) }
            raw.storeBytes(of: version.littleEndian, toByteOffset: 8, as: UInt32.self)
            raw.storeBytes(of: UInt32(headerSize).littleEndian, toByteOffset: 12, as: UInt32.self)
            raw.storeBytes(of: UInt32(n).littleEndian, toByteOffset: 16, as: UInt32.self)
            raw.storeBytes(of: UInt32(table.names.count).littleEndian, toByteOffset: 20, as: UInt32.self)
            raw.storeBytes(of: UInt32(metaData.count).littleEndian, toByteOffset: 24, as: UInt32.self)
            raw.storeBytes(of: sum.littleEndian, toByteOffset: 32, as: UInt64.self)
        }
        return data
    }

    static func decode(_ data: Data) throws -> (EntryTable, SnapshotMeta) {
        try data.withUnsafeBytes { raw -> (EntryTable, SnapshotMeta) in
            guard raw.count >= headerSize else { throw SnapshotError.tooShort }
            for i in 0..<8 where raw[i] != magic[i] { throw SnapshotError.badMagic }
            func u32(_ at: Int) -> UInt32 { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
            let fileVersion = u32(8)
            guard fileVersion == version else { throw SnapshotError.unsupportedVersion(fileVersion) }
            guard u32(12) == UInt32(headerSize) else { throw SnapshotError.sizeMismatch }
            let n = Int(u32(16)), arena = Int(u32(20)), metaLength = Int(u32(24))
            let (perEntry, overflow) = n.multipliedReportingOverflow(by: bytesPerEntry)
            guard !overflow, raw.count - headerSize == perEntry + arena + metaLength else { throw SnapshotError.sizeMismatch }
            let stored = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 32, as: UInt64.self))
            guard checksum(UnsafeRawBufferPointer(rebasing: raw[headerSize...])) == stored else {
                throw SnapshotError.checksumMismatch
            }

            var offset = headerSize
            func take<T>(_ type: T.Type, _ count: Int) -> [T] {
                let bytes = count * MemoryLayout<T>.stride
                defer { offset += bytes }
                return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
                    if bytes > 0 { memcpy(UnsafeMutableRawPointer(buffer.baseAddress!), raw.baseAddress! + offset, bytes) }
                    initialized = count
                }
            }
            var table = EntryTable()
            table.mtimes = take(Int64.self, n)
            table.sizes = take(UInt64.self, n)
            table.nameOffsets = take(UInt32.self, n)
            table.parents = take(UInt32.self, n)
            table.nameLengths = take(UInt16.self, n)
            table.kinds = take(UInt8.self, n)
            table.flags = take(UInt8.self, n)
            table.names = take(UInt8.self, arena)
            let metaBytes = Data(bytes: raw.baseAddress! + offset, count: metaLength)
            let meta: SnapshotMeta
            do { meta = try JSONDecoder().decode(SnapshotMeta.self, from: metaBytes) }
            catch { throw SnapshotError.corruptMetadata }

            try validate(&table, meta: meta)
            return (table, meta)
        }
    }

    private static func validate(_ table: inout EntryTable, meta: SnapshotMeta) throws {
        let n = table.slotCount
        let rootSet = Set(meta.roots.map(\.entryID))
        guard rootSet.count == meta.roots.count else { throw SnapshotError.corruptEntries("duplicate root ids") }
        for i in 0..<n {
            let kind = table.kinds[i]
            if kind == tombstoneKind {
                // Normalise free slots so nothing can dereference stale columns.
                table.parents[i] = noEntry; table.nameOffsets[i] = 0; table.nameLengths[i] = 0; table.flags[i] = 0
                continue
            }
            guard kind <= 2 else { throw SnapshotError.corruptEntries("kind") }
            // Only a folder can be a repository; any other bit is not one this version writes.
            if table.flags[i] & ~EntryFlags.repository != 0 || (table.flags[i] != 0 && kind != EntryKind.folder.rawValue) {
                throw SnapshotError.corruptEntries("flags")
            }
            guard Int(table.nameOffsets[i]) + Int(table.nameLengths[i]) <= table.names.count, table.nameLengths[i] > 0 else {
                throw SnapshotError.corruptEntries("name range")
            }
            let parent = table.parents[i]
            if parent == noEntry {
                guard rootSet.contains(UInt32(i)), kind == EntryKind.folder.rawValue else {
                    throw SnapshotError.corruptEntries("orphan entry")
                }
            } else {
                guard Int(parent) < n, table.kinds[Int(parent)] == EntryKind.folder.rawValue, parent != UInt32(i) else {
                    throw SnapshotError.corruptEntries("parent")
                }
            }
        }
        for root in meta.roots {
            guard Int(root.entryID) < n, table.kinds[Int(root.entryID)] == EntryKind.folder.rawValue,
                  table.parents[Int(root.entryID)] == noEntry else {
                throw SnapshotError.corruptEntries("root entry")
            }
        }
        // Every live entry must reach a root: rejects parent cycles.
        var reachesRoot = [Bool](repeating: false, count: n)
        var trail: [Int] = []
        for i in 0..<n where table.kinds[i] != tombstoneKind && !reachesRoot[i] {
            trail.removeAll(keepingCapacity: true)
            var cur = i
            while !reachesRoot[cur], table.parents[cur] != noEntry {
                trail.append(cur)
                if trail.count > n { throw SnapshotError.corruptEntries("parent cycle") }
                cur = Int(table.parents[cur])
            }
            reachesRoot[cur] = true
            for t in trail { reachesRoot[t] = true }
        }
        guard table.rebuildDerived() else { throw SnapshotError.corruptEntries("duplicate names") }
    }
}
