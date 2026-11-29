import Foundation

/// Contents of one directory after exclusion rules, in struct-of-arrays form. Reused across
/// directories so that listing allocates only while the buffers grow.
struct DirectoryListing {
    var names: [UInt8] = []
    var nameOffsets: [UInt32] = []
    var nameLengths: [UInt16] = []
    var kinds: [UInt8] = []
    var mtimes: [Int64] = []
    var sizes: [UInt64] = []
    var fileIDs: [UInt64] = []
    /// The directory holds an entry named ".git" (a repository's folder, or the file a worktree or
    /// submodule has in its place). Seen before the rules run, since they skip ".git" itself.
    var holdsGitMarker = false

    var count: Int { kinds.count }

    mutating func removeAll() {
        holdsGitMarker = false
        names.removeAll(keepingCapacity: true)
        nameOffsets.removeAll(keepingCapacity: true)
        nameLengths.removeAll(keepingCapacity: true)
        kinds.removeAll(keepingCapacity: true)
        mtimes.removeAll(keepingCapacity: true)
        sizes.removeAll(keepingCapacity: true)
        fileIDs.removeAll(keepingCapacity: true)
    }

    @inline(__always)
    func withName<R>(_ i: Int, _ body: (UnsafeBufferPointer<UInt8>) -> R) -> R {
        names.withUnsafeBufferPointer { all in
            body(UnsafeBufferPointer(rebasing: all[Int(nameOffsets[i])..<Int(nameOffsets[i]) + Int(nameLengths[i])]))
        }
    }

    @inline(__always)
    mutating func append(name: UnsafeBufferPointer<UInt8>, kind: UInt8, mtime: Int64, size: UInt64, fileID: UInt64) {
        nameOffsets.append(UInt32(names.count))
        nameLengths.append(UInt16(truncatingIfNeeded: name.count))
        names.append(contentsOf: name)
        kinds.append(kind)
        mtimes.append(mtime)
        sizes.append(size)
        fileIDs.append(fileID)
    }
}

// Attribute bits (spelled out so the UInt32 types are unambiguous; values from <sys/attr.h>).
private let attrCmnName: UInt32 = 0x0000_0001
private let attrCmnObjType: UInt32 = 0x0000_0008
private let attrCmnModTime: UInt32 = 0x0000_0400
private let attrCmnFndrInfo: UInt32 = 0x0000_4000
private let attrCmnFlags: UInt32 = 0x0004_0000
private let attrCmnFileID: UInt32 = 0x0200_0000
private let attrCmnError: UInt32 = 0x2000_0000
private let attrCmnReturnedAttrs: UInt32 = 0x8000_0000
private let attrFileDataLength: UInt32 = 0x0000_0200
private let vnodeRegular: UInt32 = 1
private let vnodeDirectory: UInt32 = 2

/// Lists single directories with `getattrlistbulk(2)`: one open, a handful of syscalls per
/// directory (about one per ~600 entries with the 128 KiB buffer) and no per-entry `lstat`.
/// Not thread-safe; use one instance per scan.
final class DirectoryLister {
    private let bufferSize = 128 * 1024
    private let buffer: UnsafeMutableRawPointer
    private var scratch: [UInt8] = []
    private var childPath: [UInt8] = []

    init() {
        buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
    }

    deinit { buffer.deallocate() }

    /// Lists `absolutePath` (no trailing NUL needed) applying `rules`.
    /// - Parameter rootPathLength: byte length of the root path that `absolutePath` starts with;
    ///   the remainder is the root-relative path used by path globs.
    /// - Returns: 0 on success, otherwise the `errno` of the failing open/read. On failure the
    ///   listing may be partial and must not be used.
    func list(
        absolutePath: inout [UInt8],
        rootPathLength: Int,
        rules: CompiledRules,
        into listing: inout DirectoryListing
    ) -> Int32 {
        listing.removeAll()
        absolutePath.append(0)
        let fd = absolutePath.withUnsafeBufferPointer { p in
            p.baseAddress!.withMemoryRebound(to: CChar.self, capacity: p.count) {
                open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            }
        }
        let openErrno = errno
        absolutePath.removeLast()
        if fd < 0 { return openErrno == 0 ? EIO : openErrno }
        defer { close(fd) }

        var attrs = attrlist()
        attrs.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrs.commonattr = attrCmnReturnedAttrs | attrCmnName | attrCmnObjType | attrCmnModTime
            | attrCmnFndrInfo | attrCmnFlags | attrCmnFileID | attrCmnError
        attrs.fileattr = attrFileDataLength

        let relativeStart = min(absolutePath.count, relativePathStart(rootPathLength: rootPathLength, path: absolutePath))
        let checkNestedRoots = !rules.excludedAbsolutePaths.isEmpty

        while true {
            let n = getattrlistbulk(fd, &attrs, buffer, bufferSize, 0)
            if n == 0 { break }
            if n < 0 {
                if errno == EINTR { continue }
                return errno == 0 ? EIO : errno
            }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<Int(n) {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                defer { entry += length }
                var field = entry + 4
                let returned = field.loadUnaligned(as: attribute_set_t.self)
                field += MemoryLayout<attribute_set_t>.size
                var entryError: UInt32 = 0
                if returned.commonattr & attrCmnError != 0 {
                    entryError = field.loadUnaligned(as: UInt32.self); field += 4
                }
                guard returned.commonattr & attrCmnName != 0 else { continue }
                let ref = field.loadUnaligned(as: attrreference_t.self)
                let namePointer = (field + Int(ref.attr_dataoffset)).assumingMemoryBound(to: UInt8.self)
                let nameLength = max(0, Int(ref.attr_length) - 1) // attr_length counts the NUL
                field += MemoryLayout<attrreference_t>.size
                if entryError != 0 || nameLength == 0 || nameLength > Int(UInt16.max) { continue }
                var objectType: UInt32 = 0
                if returned.commonattr & attrCmnObjType != 0 {
                    objectType = field.loadUnaligned(as: UInt32.self); field += 4
                }
                var mtime: Int64 = 0
                if returned.commonattr & attrCmnModTime != 0 {
                    mtime = nanoseconds(field.loadUnaligned(as: timespec.self))
                    field += MemoryLayout<timespec>.size
                }
                var bundleBit = false
                if returned.commonattr & attrCmnFndrInfo != 0 {
                    // FolderInfo: 8 bytes of window bounds, then big-endian Finder flags.
                    let flags = UInt16(field.load(fromByteOffset: 8, as: UInt8.self)) << 8
                        | UInt16(field.load(fromByteOffset: 9, as: UInt8.self))
                    bundleBit = flags & 0x2000 != 0
                    field += 32
                }
                var bsdFlags: UInt32 = 0
                if returned.commonattr & attrCmnFlags != 0 {
                    bsdFlags = field.loadUnaligned(as: UInt32.self); field += 4
                }
                var fileID: UInt64 = 0
                if returned.commonattr & attrCmnFileID != 0 {
                    fileID = field.loadUnaligned(as: UInt64.self); field += 8
                }
                var size: UInt64 = 0
                if returned.fileattr & attrFileDataLength != 0 {
                    size = UInt64(max(0, field.loadUnaligned(as: off_t.self))); field += 8
                }

                let name = UnsafeBufferPointer(start: namePointer, count: nameLength)
                if isGitMarker(name) { listing.holdsGitMarker = true }
                let isDirectory = objectType == vnodeDirectory
                let verdict = absolutePath.withUnsafeBufferPointer { path -> Classification in
                    let relative = UnsafeBufferPointer(rebasing: path[relativeStart...])
                    return rules.classify(
                        name: name, isDirectory: isDirectory, bsdFlags: bsdFlags, hasBundleBit: bundleBit,
                        directoryRelativePath: relative, scratch: &scratch)
                }
                if verdict == .skip { continue }
                if isDirectory, checkNestedRoots {
                    childPath.removeAll(keepingCapacity: true)
                    childPath.append(contentsOf: absolutePath)
                    if childPath.last != UInt8(ascii: "/") { childPath.append(UInt8(ascii: "/")) }
                    childPath.append(contentsOf: name)
                    if childPath.withUnsafeBufferPointer({ rules.isExcludedAbsolutePath($0) }) { continue }
                }
                listing.append(
                    name: name, kind: verdict.rawValue, mtime: mtime,
                    size: objectType == vnodeRegular ? size : 0, fileID: fileID)
            }
        }
        return 0
    }
}

/// Whether a name is exactly ".git": what marks the folder it is in as a repository. One length
/// test for nearly every name.
@inline(__always)
func isGitMarker(_ name: UnsafeBufferPointer<UInt8>) -> Bool {
    name.count == 4 && name[0] == UInt8(ascii: ".") && name[1] == UInt8(ascii: "g")
        && name[2] == UInt8(ascii: "i") && name[3] == UInt8(ascii: "t")
}

/// Index in `path` where the root-relative part starts (skipping the joining "/").
@inline(__always)
func relativePathStart(rootPathLength: Int, path: [UInt8]) -> Int {
    if path.count <= rootPathLength { return path.count }
    return path[rootPathLength] == UInt8(ascii: "/") ? rootPathLength + 1 : rootPathLength
}

/// `lstat`-based attributes of a single path (used for modify-only events and root entries).
struct StatResult {
    var kindIsDirectory: Bool
    var mtime: Int64
    var size: UInt64
    var bsdFlags: UInt32
    var fileID: UInt64
}

func statPath(_ path: inout [UInt8]) -> (StatResult?, Int32) {
    path.append(0)
    defer { path.removeLast() }
    var st = stat()
    let rc = path.withUnsafeBufferPointer { p in
        p.baseAddress!.withMemoryRebound(to: CChar.self, capacity: p.count) { lstat($0, &st) }
    }
    if rc != 0 { return (nil, errno) }
    let isDir = (st.st_mode & S_IFMT) == S_IFDIR
    return (StatResult(
        kindIsDirectory: isDir, mtime: nanoseconds(st.st_mtimespec),
        size: (st.st_mode & S_IFMT) == S_IFREG ? UInt64(max(0, st.st_size)) : 0, bsdFlags: st.st_flags, fileID: UInt64(st.st_ino)), 0)
}
