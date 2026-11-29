import Foundation

/// How the crawler reads the tree.
public enum CrawlStrategy: String, Sendable, CaseIterable {
    /// `getattrlistbulk(2)`: all attributes of a directory's entries in a few syscalls. The default;
    /// see the README for the measurements behind the choice.
    case bulk
    /// `fts(3)`: one `lstat` per entry plus an xattr read per directory for the bundle bit.
    case fts
}

/// Result of crawling one folder: a compact table, not a list of paths.
///
/// Entries are addressed by index `0..<count`. Each entry stores its name and the index of its
/// parent directory; the full path is rebuilt on demand by walking parents (`path(of:)`).
/// The crawled folder itself is not an entry: its direct children have `parent == nil`.
public struct CrawlResult: Sendable {
    /// Canonical path of the crawled folder.
    public internal(set) var rootPath: String
    /// 0, or the `errno` that stopped the crawl at the root (ENOENT, EACCES, EPERM, ...).
    public internal(set) var rootError: Int32 = 0
    /// Subdirectories that could not be read (they are listed, their contents are not).
    public internal(set) var unreadableDirectoryCount = 0
    /// True when the crawl stopped early because its `CancellationFlag` was set.
    public internal(set) var wasCancelled = false

    var names: [UInt8] = []
    var nameOffsets: [UInt32] = []
    var nameLengths: [UInt16] = []
    var parents: [Int32] = []
    var kinds: [UInt8] = []
    var mtimes: [Int64] = []
    var sizes: [UInt64] = []
    /// Inode numbers (0 when the file system did not report one).
    var fileIDs: [UInt64] = []
    /// Entry flags (`EntryFlags`): which folders hold a repository.
    var flags: [UInt8] = []
    /// The crawled folder itself holds a repository (it is not an entry, so it has no flags slot).
    public internal(set) var topIsRepository = false

    /// True when macOS refused access to the root (privacy protection or permissions).
    public var accessDenied: Bool { rootError == EPERM || rootError == EACCES }
    public var count: Int { kinds.count }

    public func name(of index: Int) -> String {
        withNameBytes(of: index) { String(decoding: $0, as: UTF8.self) }
    }

    /// The name's UTF-8 bytes, without allocating.
    public func withNameBytes<R>(of index: Int, _ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        try names.withUnsafeBufferPointer { all in
            let start = Int(nameOffsets[index])
            return try body(UnsafeBufferPointer(rebasing: all[start..<start + Int(nameLengths[index])]))
        }
    }

    /// Index of the parent directory entry, or `nil` for children of the crawled folder.
    public func parent(of index: Int) -> Int? {
        let p = parents[index]
        return p < 0 ? nil : Int(p)
    }

    public func kind(of index: Int) -> EntryKind { EntryKind(rawValue: kinds[index]) ?? .file }
    public func modificationDate(of index: Int) -> Date { date(fromNanoseconds: mtimes[index]) }
    public func size(of index: Int) -> UInt64 { sizes[index] }
    /// The folder holds a ".git" folder or file: it is a repository's working tree.
    public func isRepository(_ index: Int) -> Bool { flags[index] & EntryFlags.repository != 0 }

    /// Full path, rebuilt from the parent table.
    public func path(of index: Int) -> String {
        var bytes = Array(rootPath.utf8)
        appendRelativePath(of: index, to: &bytes)
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Appends "/a/b/name" for entry `index` to `buffer` (which holds the path of the crawled folder).
    func appendRelativePath(of index: Int, to buffer: inout [UInt8]) {
        var chain: [Int32] = []
        var i = Int32(index)
        while i >= 0 { chain.append(i); i = parents[Int(i)] }
        for c in chain.reversed() {
            if buffer.last != UInt8(ascii: "/") { buffer.append(UInt8(ascii: "/")) }
            let start = Int(nameOffsets[Int(c)])
            buffer.append(contentsOf: names[start..<start + Int(nameLengths[Int(c)])])
        }
    }

    @inline(__always)
    mutating func append(name: UnsafeBufferPointer<UInt8>, parent: Int32, kind: UInt8, mtime: Int64, size: UInt64, fileID: UInt64) {
        nameOffsets.append(UInt32(names.count))
        nameLengths.append(UInt16(truncatingIfNeeded: name.count))
        names.append(contentsOf: name)
        parents.append(parent)
        kinds.append(kind)
        mtimes.append(mtime)
        sizes.append(size)
        fileIDs.append(fileID)
        flags.append(0)
    }

    /// Records that the folder just listed holds a ".git" (`parent` < 0: the crawled folder).
    mutating func markRepository(_ parent: Int32) {
        if parent < 0 { topIsRepository = true } else { flags[Int(parent)] |= EntryFlags.repository }
    }
}

/// The file-system crawler. Stateless; safe to call from any thread.
public enum Crawler {
    /// Crawls one folder.
    /// - Parameters:
    ///   - root: absolute path; symlinks in it are resolved first.
    ///   - cancellation: checked once per directory.
    ///   - progress: called once per directory read with the number of entries found so far.
    public static func crawl(
        root: String,
        rules: ExclusionRules = .standard,
        strategy: CrawlStrategy = .bulk,
        cancellation: CancellationFlag? = nil,
        progress: ((Int) -> Void)? = nil
    ) -> CrawlResult {
        let canonical = canonicalPath(root) ?? root
        let top = Array(canonical.utf8)
        return crawl(
            top: top, rootPathLength: top.count, rules: CompiledRules(rules), strategy: strategy,
            cancellation: cancellation, progress: progress)
    }

    /// Crawls several folders, each with the same rules. A folder nested inside another one in
    /// the list is crawled only once, under the innermost root.
    public static func crawl(
        roots: [String],
        rules: ExclusionRules = .standard,
        strategy: CrawlStrategy = .bulk,
        cancellation: CancellationFlag? = nil
    ) -> [CrawlResult] {
        let canonical = roots.map { canonicalPath($0) ?? $0 }
        return canonical.map { root in
            let nested = canonical.filter { $0 != root && $0.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
            let top = Array(root.utf8)
            return crawl(
                top: top, rootPathLength: top.count,
                rules: CompiledRules(rules, excludedAbsolutePaths: nested), strategy: strategy,
                cancellation: cancellation, progress: nil)
        }
    }

    /// Resolves symlinks (`realpath`). FSEvents reports canonical paths, so roots must be canonical.
    public static func canonicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Internal entry point: `top` is the directory to crawl, which lies inside the root whose
    /// path occupies the first `rootPathLength` bytes of `top` (path globs are root-relative).
    static func crawl(
        top: [UInt8],
        rootPathLength: Int,
        rules: CompiledRules,
        strategy: CrawlStrategy,
        cancellation: CancellationFlag?,
        progress: ((Int) -> Void)?
    ) -> CrawlResult {
        switch strategy {
        case .bulk:
            return crawlBulk(top: top, rootPathLength: rootPathLength, rules: rules, cancellation: cancellation, progress: progress)
        case .fts:
            return crawlFTS(top: top, rootPathLength: rootPathLength, rules: rules, cancellation: cancellation, progress: progress)
        }
    }

    // MARK: getattrlistbulk

    private static func crawlBulk(
        top: [UInt8], rootPathLength: Int, rules: CompiledRules,
        cancellation: CancellationFlag?, progress: ((Int) -> Void)?
    ) -> CrawlResult {
        var result = CrawlResult(rootPath: String(decoding: top, as: UTF8.self))
        let lister = DirectoryLister()
        var listing = DirectoryListing()
        var path = top
        path.reserveCapacity(1024)

        // Breadth-first: `cursor` walks the result; every folder entry met is listed in turn.
        var cursor = -1
        while cursor < result.count {
            if cursor >= 0, result.kinds[cursor] != EntryKind.folder.rawValue { cursor += 1; continue }
            if let cancellation, cancellation.isCancelled { result.wasCancelled = true; break }
            path.removeSubrange(top.count...)
            if cursor >= 0 { result.appendRelativePath(of: cursor, to: &path) }
            let err = lister.list(absolutePath: &path, rootPathLength: rootPathLength, rules: rules, into: &listing)
            if err != 0 {
                if cursor < 0 { result.rootError = err; break }
                result.unreadableDirectoryCount += 1
            } else {
                let parent = Int32(cursor)
                if listing.holdsGitMarker { result.markRepository(parent) }
                for i in 0..<listing.count {
                    listing.withName(i) { name in
                        result.append(name: name, parent: parent, kind: listing.kinds[i], mtime: listing.mtimes[i], size: listing.sizes[i], fileID: listing.fileIDs[i])
                    }
                }
            }
            progress?(result.count)
            cursor += 1
        }
        return result
    }

    // MARK: fts

    private static func crawlFTS(
        top: [UInt8], rootPathLength: Int, rules: CompiledRules,
        cancellation: CancellationFlag?, progress: ((Int) -> Void)?
    ) -> CrawlResult {
        var result = CrawlResult(rootPath: String(decoding: top, as: UTF8.self))
        var cPath = top.map { CChar(bitPattern: $0) }
        cPath.append(0)
        let stream: UnsafeMutablePointer<FTS>? = cPath.withUnsafeMutableBufferPointer { buf in
            var argv: [UnsafeMutablePointer<CChar>?] = [buf.baseAddress, nil]
            return fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil)
        }
        guard let stream else { result.rootError = errno == 0 ? EIO : errno; return result }
        defer { fts_close(stream) }

        let nameOffset = MemoryLayout<FTSENT>.offset(of: \FTSENT.fts_name)!
        var scratch: [UInt8] = []
        var finderInfo = [UInt8](repeating: 0, count: 32)
        let relativeStartOfChildren = top.count
        let checkNestedRoots = !rules.excludedAbsolutePaths.isEmpty

        while let ent = fts_read(stream) {
            let info = Int32(ent.pointee.fts_info)
            let level = Int(ent.pointee.fts_level)
            if level == 0 {
                switch info {
                case FTS_DNR, FTS_ERR, FTS_NS:
                    result.rootError = ent.pointee.fts_errno == 0 ? EIO : ent.pointee.fts_errno
                case FTS_D:
                    if let cancellation, cancellation.isCancelled { result.wasCancelled = true }
                case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                    result.rootError = ENOTDIR
                default: break
                }
                if result.rootError != 0 || result.wasCancelled { break }
                continue
            }
            if info == FTS_DP { continue }
            if info == FTS_DNR || info == FTS_ERR {
                if ent.pointee.fts_number != 0 { result.unreadableDirectoryCount += 1 }
                continue
            }
            if info == FTS_NS || info == FTS_DC { continue }
            guard let st = ent.pointee.fts_statp else { continue }
            let isDirectory = info == FTS_D
            let name = UnsafeBufferPointer(
                start: (UnsafeRawPointer(ent) + nameOffset).assumingMemoryBound(to: UInt8.self),
                count: Int(ent.pointee.fts_namelen))
            let pathLength = Int(ent.pointee.fts_pathlen)
            let fullPath = UnsafeBufferPointer(
                start: UnsafeRawPointer(ent.pointee.fts_path!).assumingMemoryBound(to: UInt8.self), count: pathLength)
            // Directory part of the root-relative path: fts_path minus "/name", minus the root prefix.
            let directoryEnd = max(relativeStartOfChildren, pathLength - name.count - 1)
            var relStart = min(directoryEnd, rootPathLength)
            if relStart < directoryEnd, fullPath[relStart] == UInt8(ascii: "/") { relStart += 1 }
            let directoryRelative = UnsafeBufferPointer(rebasing: fullPath[relStart..<directoryEnd])
            // Before the rules, which skip it: a ".git" marks the folder it is in.
            if isGitMarker(name) {
                result.markRepository(level == 1 ? -1 : Int32(truncatingIfNeeded: ent.pointee.fts_parent.pointee.fts_number - 1))
            }

            var bundleBit = false
            if isDirectory, rules.packagesAsLeaves, rules.honorBundleBit, !rules.hasPackageExtension(name) {
                let n = getxattr(ent.pointee.fts_accpath, "com.apple.FinderInfo", &finderInfo, 32, 0, XATTR_NOFOLLOW)
                if n >= 10 { bundleBit = (UInt16(finderInfo[8]) << 8 | UInt16(finderInfo[9])) & 0x2000 != 0 }
            }
            var verdict = rules.classify(
                name: name, isDirectory: isDirectory, bsdFlags: st.pointee.st_flags, hasBundleBit: bundleBit,
                directoryRelativePath: directoryRelative, scratch: &scratch)
            if verdict != .skip, isDirectory, checkNestedRoots, rules.isExcludedAbsolutePath(fullPath) { verdict = .skip }
            if verdict == .skip {
                if isDirectory { fts_set(stream, ent, FTS_SKIP) }
                continue
            }
            let parentIndex = Int32(truncatingIfNeeded: ent.pointee.fts_parent.pointee.fts_number - 1)
            result.append(
                name: name, parent: parentIndex, kind: verdict.rawValue,
                mtime: nanoseconds(st.pointee.st_mtimespec),
                size: info == FTS_F ? UInt64(max(0, st.pointee.st_size)) : 0, fileID: UInt64(st.pointee.st_ino))
            if isDirectory {
                ent.pointee.fts_number = result.count // index + 1
                if verdict == .package {
                    fts_set(stream, ent, FTS_SKIP)
                } else {
                    if let cancellation, cancellation.isCancelled { result.wasCancelled = true; break }
                    progress?(result.count)
                }
            }
        }
        return result
    }
}
