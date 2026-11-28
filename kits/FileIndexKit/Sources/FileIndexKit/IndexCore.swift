import Foundation

/// Net effect of one reconcile pass, in the order it must be delivered.
struct ChangeSet {
    var removed: [UInt32] = []
    var renamed: [(id: UInt32, oldParent: UInt32, oldName: String)] = []
    var added: [UInt32] = []
    var modified: [UInt32] = []

    var isEmpty: Bool { removed.isEmpty && renamed.isEmpty && added.isEmpty && modified.isEmpty }
}

/// Core-side state of one root.
struct CoreRoot {
    var configuredPath: String
    var canonicalPath: String
    var pathBytes: [UInt8]
    var entryID: UInt32 = noEntry
    var rules: CompiledRules
    var fingerprint: UInt64
    var unreadableDirectoryCount = 0
}

enum ScanOutcome: Equatable {
    case complete
    case cancelled
    case accessDenied
    case missing
    case failed(Int32)
}

/// The reconcile engine: owns the entry table and brings it in line with the disk, either by
/// walking (scan) or from events. Not thread-safe; `FileIndex` confines it to one queue.
///
/// Guiding rule: event flags are hints, never truth. FSEvents ORs flags of coalesced events
/// together, and on case-insensitive volumes `lstat` of an old name succeeds after a
/// case-only rename. So every structural change is decided by listing the affected parent
/// directory and diffing the listing against the table; flags only select *which* directories
/// to list, and the inode on rename events only pairs a vanished entry with an appeared one.
final class IndexCore {
    var table = EntryTable()
    private let lister = DirectoryLister()
    private var listing = DirectoryListing()
    private var pathBuffer: [UInt8] = []
    private var scratch: [UInt8] = []

    struct PendingAdd {
        var parent: UInt32
        var name: [UInt8]
        var kind: UInt8
        var mtime: Int64
        var size: UInt64
        var fileID: UInt64
    }

    private struct PendingKey: Hashable {
        var parent: UInt32
        var name: [UInt8]
    }

    // MARK: Scanning

    /// Full reconcile of one root against the disk. Handles the first crawl (empty table) and
    /// rescans alike; unchanged entries keep their ids.
    func scanRoot(
        _ root: inout CoreRoot,
        cancellation: CancellationFlag?,
        progress: ((Int) -> Void)?
    ) -> (ChangeSet, ScanOutcome) {
        var changes = ChangeSet()
        pathBuffer = root.pathBytes
        let (st, err) = statPath(&pathBuffer)
        guard let st, st.kindIsDirectory else {
            removeRootEntry(&root, &changes)
            if st != nil { return (changes, .failed(ENOTDIR)) }
            if err == EACCES || err == EPERM { return (changes, .accessDenied) }
            if err == ENOENT || err == ENOTDIR { return (changes, .missing) }
            return (changes, .failed(err))
        }
        if !table.isLive(root.entryID) {
            root.entryID = root.pathBytes.withUnsafeBufferPointer {
                table.insert(name: $0, parent: noEntry, kind: EntryKind.folder.rawValue, mtime: st.mtime, size: 0)
            }
            changes.added.append(root.entryID)
        } else if table.mtimes[Int(root.entryID)] != st.mtime {
            table.mtimes[Int(root.entryID)] = st.mtime
            changes.modified.append(root.entryID)
        }
        root.unreadableDirectoryCount = 0
        var seen = 0
        let outcome = syncRecursive(
            from: root.entryID, root: &root, changes: &changes, seen: &seen,
            cancellation: cancellation, progress: progress)
        return (changes, outcome)
    }

    private func removeRootEntry(_ root: inout CoreRoot, _ changes: inout ChangeSet) {
        if table.isLive(root.entryID) { table.removeSubtree(root.entryID, removed: &changes.removed) }
        root.entryID = noEntry
    }

    /// Removes a root and everything in it (root removed from the configuration).
    func dropRoot(_ root: inout CoreRoot) -> ChangeSet {
        var changes = ChangeSet()
        removeRootEntry(&root, &changes)
        return changes
    }

    private func syncRecursive(
        from start: UInt32,
        root: inout CoreRoot,
        changes: inout ChangeSet,
        seen: inout Int,
        cancellation: CancellationFlag?,
        progress: ((Int) -> Void)?
    ) -> ScanOutcome {
        var stack: [UInt32] = [start]
        var adds: [PendingAdd] = []
        var removes: [UInt32] = []
        var folders: [UInt32] = []
        while let dir = stack.popLast() {
            if let cancellation, cancellation.isCancelled { return .cancelled }
            guard table.isLive(dir), table.kinds[Int(dir)] == EntryKind.folder.rawValue else { continue }
            adds.removeAll(keepingCapacity: true)
            removes.removeAll(keepingCapacity: true)
            folders.removeAll(keepingCapacity: true)
            let err = diffDirectory(dir, root: root, adds: &adds, removes: &removes, existingFolders: &folders, changes: &changes)
            if err != 0 {
                applyRemoves(removes, &changes)
                let denied = err == EACCES || err == EPERM
                if dir == root.entryID {
                    if denied { return .accessDenied }
                    if err == ENOENT || err == ENOTDIR { removeRootEntry(&root, &changes); return .missing }
                    return .failed(err)
                }
                if denied { root.unreadableDirectoryCount += 1 }
                continue
            }
            seen += listing.count
            progress?(seen)
            applyRemoves(removes, &changes)
            if applyAdds(adds, skipping: [], root: &root, changes: &changes, seen: &seen, cancellation: cancellation, progress: progress) {
                return .cancelled
            }
            stack.append(contentsOf: folders)
        }
        return .complete
    }

    /// Lists one directory and compares it with the table. Metadata changes are applied
    /// immediately; structural differences are returned for the caller to pair and apply.
    /// - Returns: 0 or the errno of the failed listing. For errors that mean the contents are
    ///   gone or unreachable, the current children are returned in `removes`.
    private func diffDirectory(
        _ dir: UInt32,
        root: CoreRoot,
        adds: inout [PendingAdd],
        removes: inout [UInt32],
        existingFolders: inout [UInt32],
        changes: inout ChangeSet
    ) -> Int32 {
        pathBuffer.removeAll(keepingCapacity: true)
        table.appendPath(of: dir, to: &pathBuffer)
        let err = lister.list(absolutePath: &pathBuffer, rootPathLength: root.pathBytes.count, rules: root.rules, into: &listing)
        if err != 0 {
            if err == ENOENT || err == ENOTDIR || err == EACCES || err == EPERM {
                removes.append(contentsOf: table.children(of: dir))
            }
            return err
        }
        let hadChildren = table.firstChild[Int(dir)] != noEntry
        var seenIDs = Set<UInt32>()
        for i in 0..<listing.count {
            let existing: UInt32? = hadChildren ? listing.withName(i) { table.lookup(parent: dir, name: $0) } : nil
            if let id = existing, table.kinds[Int(id)] == listing.kinds[i] {
                seenIDs.insert(id)
                let index = Int(id)
                if table.mtimes[index] != listing.mtimes[i] || table.sizes[index] != listing.sizes[i] {
                    table.mtimes[index] = listing.mtimes[i]
                    table.sizes[index] = listing.sizes[i]
                    changes.modified.append(id)
                }
                if listing.kinds[i] == EntryKind.folder.rawValue { existingFolders.append(id) }
            } else {
                // New name, or same name with a different kind (the old entry stays unseen and is removed).
                adds.append(PendingAdd(
                    parent: dir, name: listing.withName(i) { Array($0) }, kind: listing.kinds[i],
                    mtime: listing.mtimes[i], size: listing.sizes[i], fileID: listing.fileIDs[i]))
            }
        }
        if hadChildren {
            var c = table.firstChild[Int(dir)]
            while c != noEntry {
                if !seenIDs.contains(c) { removes.append(c) }
                c = table.nextSibling[Int(c)]
            }
        }
        return 0
    }

    private func applyRemoves(_ removes: [UInt32], _ changes: inout ChangeSet) {
        for id in removes { table.removeSubtree(id, removed: &changes.removed) }
    }

    /// Inserts new entries; new folders are crawled to the bottom. Returns true when cancelled.
    private func applyAdds(
        _ adds: [PendingAdd],
        skipping skipped: Set<Int>,
        root: inout CoreRoot,
        changes: inout ChangeSet,
        seen: inout Int,
        cancellation: CancellationFlag?,
        progress: ((Int) -> Void)?
    ) -> Bool {
        for (index, add) in adds.enumerated() where !skipped.contains(index) {
            guard table.isLive(add.parent) else { continue }
            if table.lookup(parent: add.parent, name: add.name) != nil { continue }
            let id = add.name.withUnsafeBufferPointer {
                table.insert(name: $0, parent: add.parent, kind: add.kind, mtime: add.mtime, size: add.size)
            }
            changes.added.append(id)
            guard add.kind == EntryKind.folder.rawValue else { continue }
            if crawlNewFolder(id, root: &root, changes: &changes, seen: &seen, cancellation: cancellation, progress: progress) {
                return true
            }
        }
        return false
    }

    private func crawlNewFolder(
        _ id: UInt32,
        root: inout CoreRoot,
        changes: inout ChangeSet,
        seen: inout Int,
        cancellation: CancellationFlag?,
        progress: ((Int) -> Void)?
    ) -> Bool {
        var top: [UInt8] = []
        table.appendPath(of: id, to: &top)
        let base = seen
        let result = Crawler.crawl(
            top: top, rootPathLength: root.pathBytes.count, rules: root.rules, strategy: .bulk,
            cancellation: cancellation, progress: progress.map { report in { report(base + $0) } })
        if result.rootError == EACCES || result.rootError == EPERM { root.unreadableDirectoryCount += 1 }
        root.unreadableDirectoryCount += result.unreadableDirectoryCount
        let n = result.count
        if n > 0 {
            table.reserve(additional: n, nameBytes: result.names.count)
            changes.added.reserveCapacity(changes.added.count + n)
            var ids = [UInt32](repeating: noEntry, count: n)
            result.names.withUnsafeBufferPointer { arena in
                for i in 0..<n {
                    let parent = result.parents[i] < 0 ? id : ids[Int(result.parents[i])]
                    let start = Int(result.nameOffsets[i])
                    let name = UnsafeBufferPointer(rebasing: arena[start..<start + Int(result.nameLengths[i])])
                    let new = table.insert(name: name, parent: parent, kind: result.kinds[i], mtime: result.mtimes[i], size: result.sizes[i])
                    ids[i] = new
                    changes.added.append(new)
                }
            }
        }
        seen += n
        return result.wasCancelled
    }

    // MARK: Events

    /// Applies one batch of events for `root`.
    /// - Returns: the changes, and whether the batch demands a full rescan of the root (event
    ///   ids wrapped, root changed, volume mounted/unmounted, root listing failed). In that
    ///   case the caller runs `scanRoot`; whatever was applied here stays valid.
    func applyEvents(
        _ events: [FileEvent],
        root: inout CoreRoot,
        cancellation: CancellationFlag?
    ) -> (ChangeSet, needsFullRescan: Bool, cancelled: Bool) {
        var changes = ChangeSet()
        var needsFull = false
        var dirty: [UInt32] = []
        var dirtySet = Set<UInt32>()
        var recursive: [UInt32] = []
        var statIDs: [UInt32] = []
        var statSet = Set<UInt32>()
        var hints: [(parent: UInt32, name: [UInt8], fileID: UInt64)] = []
        let rules = root.rules
        let rootLength = root.pathBytes.count
        let slash = UInt8(ascii: "/")

        func markDirty(_ id: UInt32) { if dirtySet.insert(id).inserted { dirty.append(id) } }
        func markStat(_ id: UInt32) { if statSet.insert(id).inserted { statIDs.append(id) } }

        eventLoop: for event in events {
            let flags = event.flags
            if !flags.isDisjoint(with: [.eventIDsWrapped, .rootChanged, .mount, .unmount]) { needsFull = true; continue }
            if flags.contains(.historyDone) { continue }
            var bytes = Array(event.path.utf8)
            while bytes.count > 1, bytes.last == slash { bytes.removeLast() }
            guard bytes.count >= rootLength, bytes.starts(with: root.pathBytes) else { continue }
            if bytes.count > rootLength, bytes[rootLength] != slash, root.pathBytes.last != slash { continue }
            if !table.isLive(root.entryID) { needsFull = true; continue }
            let mustScan = !flags.isDisjoint(with: [.mustScanSubDirs, .userDropped, .kernelDropped])
            let structural = !flags.isDisjoint(with: FileEventFlags.structural)
            let modifyOnly = !structural && !flags.isDisjoint(with: FileEventFlags.modifyOnly)

            // Split the root-relative part into components.
            var components: [Range<Int>] = []
            var i = rootLength
            while i < bytes.count {
                while i < bytes.count, bytes[i] == slash { i += 1 }
                let start = i
                while i < bytes.count, bytes[i] != slash { i += 1 }
                if i > start { components.append(start..<i) }
            }
            if components.isEmpty {
                // About the root folder itself.
                if mustScan { recursive.append(root.entryID) }
                else if modifyOnly { markStat(root.entryID) }
                else { needsFull = true }
                continue
            }
            let relativeStart = components[0].lowerBound
            var current = root.entryID
            for (k, range) in components.enumerated() {
                let isLast = k == components.count - 1
                let isDirectoryComponent = !isLast || flags.contains(.itemIsDir)
                // Excluded and package-interior paths are dropped before any disk work, so
                // churn inside .git or an app bundle costs a few hash lookups and nothing else.
                let excluded = bytes.withUnsafeBufferPointer { all -> Bool in
                    let name = UnsafeBufferPointer(rebasing: all[range])
                    if rules.isHidden(name: name, bsdFlags: 0) { return true }
                    if isDirectoryComponent, rules.isSkippedDirectoryName(name) { return true }
                    for g in rules.nameGlobs where g.matches(name) { return true }
                    if rules.hasPathGlobs {
                        let relative = UnsafeBufferPointer(rebasing: all[relativeStart..<range.upperBound])
                        for g in rules.pathGlobs where g.matches(relative) { return true }
                    }
                    if isDirectoryComponent, !rules.excludedAbsolutePaths.isEmpty,
                       rules.isExcludedAbsolutePath(UnsafeBufferPointer(rebasing: all[0..<range.upperBound])) { return true }
                    return false
                }
                if excluded { continue eventLoop }
                let existing = bytes.withUnsafeBufferPointer { all in
                    table.lookup(parent: current, name: UnsafeBufferPointer(rebasing: all[range]))
                }
                if isLast {
                    if mustScan {
                        if let e = existing, table.kinds[Int(e)] == EntryKind.folder.rawValue { recursive.append(e) }
                        else if existing == nil { recursive.append(current) }
                        else { markDirty(current) }
                    } else if modifyOnly, let e = existing {
                        markStat(e)
                    } else if !structural, !modifyOnly {
                        // No item flags at all: a directory-level "something changed here".
                        if let e = existing, table.kinds[Int(e)] == EntryKind.folder.rawValue { markDirty(e) } else { markDirty(current) }
                    } else {
                        markDirty(current)
                        if flags.contains(.itemRenamed) {
                            hints.append((current, Array(bytes[range]), event.fileID))
                        }
                    }
                    break
                }
                guard let e = existing else {
                    // Unknown intermediate folder: its nearest known ancestor will discover it.
                    if mustScan { recursive.append(current) } else { markDirty(current) }
                    continue eventLoop
                }
                let kind = table.kinds[Int(e)]
                if kind == EntryKind.package.rawValue { continue eventLoop } // package interior
                if kind == EntryKind.file.rawValue { markDirty(current); continue eventLoop }
                current = e
            }
        }
        if needsFull { return (changes, true, false) }

        // 1. Modify-only events: one lstat each.
        for id in statIDs where table.isLive(id) {
            let index = Int(id)
            pathBuffer.removeAll(keepingCapacity: true)
            table.appendPath(of: id, to: &pathBuffer)
            let (st, _) = statPath(&pathBuffer)
            let parent = table.parents[index]
            let consistent: Bool
            if let st {
                let hiddenNow = table.withName(id) { rules.isHidden(name: $0, bsdFlags: st.bsdFlags) }
                consistent = st.kindIsDirectory == (table.kinds[index] != EntryKind.file.rawValue) && !(hiddenNow && parent != noEntry)
            } else {
                consistent = false
            }
            guard consistent, let st else {
                if parent == noEntry { return (changes, true, false) }
                markDirty(parent)
                continue
            }
            if table.mtimes[index] != st.mtime || table.sizes[index] != st.size {
                table.mtimes[index] = st.mtime
                table.sizes[index] = st.size
                changes.modified.append(id)
            }
        }

        // 2. Subtrees whose events were dropped: recursive reconcile.
        var seen = 0
        var syncedRoots = Set<UInt32>()
        for dir in recursive where syncedRoots.insert(dir).inserted {
            let outcome = syncRecursive(from: dir, root: &root, changes: &changes, seen: &seen, cancellation: cancellation, progress: nil)
            switch outcome {
            case .complete: break
            case .cancelled: return (changes, false, true)
            default: return (changes, true, false)
            }
        }

        // 3. Single-level diffs of directories with structural events.
        var adds: [PendingAdd] = []
        var removes: [UInt32] = []
        var ignoredFolders: [UInt32] = []
        for dir in dirty {
            guard table.isLive(dir), table.kinds[Int(dir)] == EntryKind.folder.rawValue else { continue }
            let err = diffDirectory(dir, root: root, adds: &adds, removes: &removes, existingFolders: &ignoredFolders, changes: &changes)
            if err != 0, dir == root.entryID { needsFull = true }
            ignoredFolders.removeAll(keepingCapacity: true)
        }

        // 4. Rename pairing: a vanished entry and an appeared one are the same item when the
        //    rename event for the old name carries the inode the new name has on disk
        //    (or, without inodes, when the two rename events are adjacent).
        var pairedAdds = Set<Int>()
        var pairedRemoves = Set<UInt32>()
        var foldersToRecheck: [UInt32] = []
        if !hints.isEmpty, !adds.isEmpty, !removes.isEmpty {
            let removedSet = Set(removes)
            var addByFileID: [UInt64: Int] = [:]
            var addByKey: [PendingKey: Int] = [:]
            for (index, add) in adds.enumerated() {
                if add.fileID != 0 { addByFileID[add.fileID] = index }
                addByKey[PendingKey(parent: add.parent, name: add.name)] = index
            }
            for (h, hint) in hints.enumerated() {
                guard let id = table.lookup(parent: hint.parent, name: hint.name),
                      removedSet.contains(id), !pairedRemoves.contains(id) else { continue }
                var candidate: Int?
                if hint.fileID != 0 {
                    candidate = addByFileID[hint.fileID]
                } else if h + 1 < hints.count, hints[h + 1].fileID == 0 {
                    candidate = addByKey[PendingKey(parent: hints[h + 1].parent, name: hints[h + 1].name)]
                }
                guard let a = candidate, !pairedAdds.contains(a), adds[a].kind == table.kinds[Int(id)],
                      table.isLive(adds[a].parent) else { continue }
                let add = adds[a]
                let index = Int(id)
                let oldParent = table.parents[index]
                let oldName = table.withName(id) { String(decoding: $0, as: UTF8.self) }
                add.name.withUnsafeBufferPointer { table.move(id, toParent: add.parent, name: $0) }
                changes.renamed.append((id, oldParent, oldName))
                if add.kind == EntryKind.file.rawValue, table.mtimes[index] != add.mtime || table.sizes[index] != add.size {
                    changes.modified.append(id)
                }
                table.mtimes[index] = add.mtime
                table.sizes[index] = add.size
                pairedAdds.insert(a)
                pairedRemoves.insert(id)
                // The subtree moved with its ids. Path globs depend on the location, so with
                // them the subtree is re-checked against the rules.
                if add.kind == EntryKind.folder.rawValue, rules.hasPathGlobs { foldersToRecheck.append(id) }
            }
        }
        applyRemoves(removes.filter { !pairedRemoves.contains($0) }, &changes)
        if applyAdds(adds, skipping: pairedAdds, root: &root, changes: &changes, seen: &seen, cancellation: cancellation, progress: nil) {
            return (changes, needsFull, true)
        }
        for dir in foldersToRecheck {
            let outcome = syncRecursive(from: dir, root: &root, changes: &changes, seen: &seen, cancellation: cancellation, progress: nil)
            if outcome == .cancelled { return (changes, needsFull, true) }
        }
        return (changes, needsFull, false)
    }
}
