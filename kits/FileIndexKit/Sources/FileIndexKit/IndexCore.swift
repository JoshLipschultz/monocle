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
///
/// A name is not an identity either: a folder can be replaced by another folder of the same
/// name between two listings. The table records the inode of every folder whose contents it
/// has reconciled (`EntryTable.fileIDs`); see `diffDirectory` for how that is used.
final class IndexCore {
    var table = EntryTable()
    private let lister = DirectoryLister()
    private var listing = DirectoryListing()
    private var pathBuffer: [UInt8] = []
    private var scratch: [UInt8] = []

    // State of the event pass in progress (all empty during scans).
    /// Folders found replaced by another folder of the same name (known inode differs).
    private var replacedFolders: [UInt32] = []
    /// Folders named by events whose identity a single-level diff confirmed (known inode matches).
    private var verifiedFolders = Set<UInt32>()
    /// Entries about to be removed; their names may be taken by additions in the meantime.
    private var doomed = Set<UInt32>()
    /// Every entry this pass's directory diffs found gone from its name.
    private var vanished = Set<UInt32>()
    /// Inode -> entry that a rename event says has left its name and that was not found among
    /// the direct additions: it may turn up inside a folder created in the same batch.
    private var orphans: [UInt64: UInt32] = [:]
    /// Orphans found again by `crawlNewFolder` and moved there (they keep their ids).
    private var rescued = Set<UInt32>()
    private var rescuedFolders: [UInt32] = []
    /// When non-nil, `syncRecursive` skips directories it has already reconciled in this pass.
    private var syncVisited: Set<UInt32>?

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
            table.releaseParkedIDs()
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
        table.releaseParkedIDs()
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
        table.releaseParkedIDs()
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
            if let cancellation, cancellation.isCancelled {
                forgetIdentity(of: stack + [dir])
                return .cancelled
            }
            guard table.isLive(dir), table.kinds[Int(dir)] == EntryKind.folder.rawValue else { continue }
            if syncVisited != nil, syncVisited?.insert(dir).inserted == false { continue }
            adds.removeAll(keepingCapacity: true)
            removes.removeAll(keepingCapacity: true)
            folders.removeAll(keepingCapacity: true)
            let err = diffDirectory(dir, root: root, recursing: true, adds: &adds, removes: &removes, existingFolders: &folders, changes: &changes)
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
                forgetIdentity(of: stack + folders)
                return .cancelled
            }
            stack.append(contentsOf: folders)
        }
        return .complete
    }

    /// A recorded inode means "the contents below were reconciled against this folder". For
    /// folders a cancelled walk did not reach that is not true, so the record is dropped and a
    /// later event naming them reconciles them in full.
    private func forgetIdentity(of folders: [UInt32]) {
        for id in folders where table.isLive(id) { table.fileIDs[Int(id)] = 0 }
    }

    /// Lists one directory and compares it with the table. Metadata changes are applied
    /// immediately; structural differences are returned for the caller to pair and apply.
    ///
    /// Folder identity: the table remembers the inode of every folder whose *contents* it has
    /// reconciled. With `recursing` (the caller is about to list every subfolder returned in
    /// `existingFolders`) a subfolder's inode is simply recorded. Without it (a single-level
    /// diff after events) a subfolder whose recorded inode differs from the listing is another
    /// folder that took the name: the old entry goes to `removes`, the new one to `adds`, so
    /// rename pairing can keep both ids. A subfolder with no recorded inode is left alone and
    /// not recorded; if events name it, the caller reconciles it recursively.
    /// - Returns: 0 or the errno of the failed listing. For errors that mean the contents are
    ///   gone or unreachable, the current children are returned in `removes`.
    private func diffDirectory(
        _ dir: UInt32,
        root: CoreRoot,
        recursing: Bool,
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
        setRepository(dir, listing.holdsGitMarker, &changes)
        let hadChildren = table.firstChild[Int(dir)] != noEntry
        var seenIDs = Set<UInt32>()
        for i in 0..<listing.count {
            let existing: UInt32? = hadChildren ? listing.withName(i) { table.lookup(parent: dir, name: $0) } : nil
            if let id = existing, table.kinds[Int(id)] == listing.kinds[i] {
                let index = Int(id)
                let fileID = listing.fileIDs[i]
                if listing.kinds[i] == EntryKind.folder.rawValue, !recursing {
                    let known = table.fileIDs[index]
                    if known != 0, fileID != 0 {
                        if known != fileID {
                            replacedFolders.append(id)
                            adds.append(PendingAdd(
                                parent: dir, name: listing.withName(i) { Array($0) }, kind: listing.kinds[i],
                                mtime: listing.mtimes[i], size: listing.sizes[i], fileID: fileID))
                            continue // stays unseen, so it is returned in `removes`
                        }
                        verifiedFolders.insert(id)
                    }
                } else if fileID != 0 {
                    table.fileIDs[index] = fileID
                }
                seenIDs.insert(id)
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

    /// Records whether a folder holds a ".git", from the listing just made of it. A change is
    /// reported as a modification of the folder (the consumer reads the flag from the view).
    private func setRepository(_ dir: UInt32, _ isRepository: Bool, _ changes: inout ChangeSet) {
        let i = Int(dir)
        let old = table.flags[i]
        let new = isRepository ? old | EntryFlags.repository : old & ~EntryFlags.repository
        guard new != old else { return }
        table.flags[i] = new
        changes.modified.append(dir)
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
            // A name still held by an entry that is about to be removed is free.
            if let holder = table.lookup(parent: add.parent, name: add.name), !doomed.contains(holder) { continue }
            let id = add.name.withUnsafeBufferPointer {
                table.insert(name: $0, parent: add.parent, kind: add.kind, mtime: add.mtime, size: add.size, fileID: add.fileID)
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
        // The folder was just added, so nobody has read its flags yet: no change to report.
        if result.topIsRepository { table.flags[Int(id)] |= EntryFlags.repository }
        let n = result.count
        if n > 0 {
            table.reserve(additional: n, nameBytes: result.names.count)
            changes.added.reserveCapacity(changes.added.count + n)
            var ids = [UInt32](repeating: noEntry, count: n)
            result.names.withUnsafeBufferPointer { arena in
                for i in 0..<n {
                    let parent = result.parents[i] < 0 ? id : ids[Int(result.parents[i])]
                    // `noEntry`: inside a folder that was moved here together with its entries.
                    if parent == noEntry { continue }
                    let start = Int(result.nameOffsets[i])
                    let name = UnsafeBufferPointer(rebasing: arena[start..<start + Int(result.nameLengths[i])])
                    let fileID = result.fileIDs[i]
                    if !orphans.isEmpty, fileID != 0, let old = orphans[fileID],
                       rescue(old, toParent: parent, name: name, kind: result.kinds[i], mtime: result.mtimes[i],
                              size: result.sizes[i], fileID: fileID, changes: &changes) {
                        if result.kinds[i] != EntryKind.folder.rawValue { ids[i] = old }
                        continue
                    }
                    // After a cancelled crawl some folders were listed and some were not: none
                    // of them gets an identity on record (see `forgetIdentity`).
                    let new = table.insert(
                        name: name, parent: parent, kind: result.kinds[i], mtime: result.mtimes[i], size: result.sizes[i],
                        fileID: result.wasCancelled && result.kinds[i] == EntryKind.folder.rawValue ? 0 : fileID,
                        flags: result.flags[i])
                    ids[i] = new
                    changes.added.append(new)
                }
            }
        }
        seen += n
        return result.wasCancelled
    }

    /// An entry that a rename event reported as gone from its name has been found, by inode,
    /// inside a folder that is being added: move it there instead of adding a new entry, so it
    /// keeps its id (and, for a folder, everything inside it does).
    private func rescue(
        _ id: UInt32, toParent parent: UInt32, name: UnsafeBufferPointer<UInt8>, kind: UInt8,
        mtime: Int64, size: UInt64, fileID: UInt64, changes: inout ChangeSet
    ) -> Bool {
        guard table.isLive(id), table.kinds[Int(id)] == kind, !rescued.contains(id), table.parents[Int(id)] != noEntry else { return false }
        // Never move a folder into its own subtree.
        var ancestor = parent
        var steps = 0
        while ancestor != noEntry, steps < 4096 {
            if ancestor == id { return false }
            ancestor = table.parents[Int(ancestor)]
            steps += 1
        }
        // Only an entry that is really gone from its name is moved: a directory diff of this
        // pass found it gone, or nothing exists at its path any more. Otherwise the name is
        // still in use (by a hard link to the same inode, or by another item that took the
        // name and that the table cannot tell from the old one), and moving the entry away
        // would leave that name out of the index.
        if !vanished.contains(id) {
            scratch.removeAll(keepingCapacity: true)
            table.appendPath(of: id, to: &scratch)
            if statPath(&scratch).0 != nil { return false }
        }
        let index = Int(id)
        let oldParent = table.parents[index]
        let oldName = table.withName(id) { String(decoding: $0, as: UTF8.self) }
        table.move(id, toParent: parent, name: name)
        changes.renamed.append((id, oldParent, oldName))
        if kind == EntryKind.file.rawValue, table.mtimes[index] != mtime || table.sizes[index] != size {
            changes.modified.append(id)
        }
        table.mtimes[index] = mtime
        table.sizes[index] = size
        table.fileIDs[index] = fileID
        orphans[fileID] = nil
        rescued.insert(id)
        if kind == EntryKind.folder.rawValue { rescuedFolders.append(id) }
        return true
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
        defer {
            table.releaseParkedIDs()
            replacedFolders.removeAll(keepingCapacity: true)
            verifiedFolders.removeAll(keepingCapacity: true)
            doomed.removeAll(keepingCapacity: true)
            vanished.removeAll(keepingCapacity: true)
            orphans.removeAll(keepingCapacity: true)
            rescued.removeAll(keepingCapacity: true)
            rescuedFolders.removeAll(keepingCapacity: true)
            syncVisited = nil
        }
        var result = applyEventsPass(events, root: &root, cancellation: cancellation)
        // An entry that was added and then removed within the pass (a listing that raced with
        // a rename, say) never existed as far as the consumer is concerned.
        if !result.0.removed.isEmpty {
            if !result.0.added.isEmpty {
                let transient = Set(result.0.removed).intersection(result.0.added)
                if !transient.isEmpty {
                    result.0.added.removeAll { transient.contains($0) }
                    result.0.removed.removeAll { transient.contains($0) }
                }
            }
            result.0.renamed.removeAll { !table.isLive($0.id) }
        }
        return result
    }

    private func applyEventsPass(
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
        var suspects: [UInt32] = []
        let nameChanging: FileEventFlags = [.itemCreated, .itemRemoved, .itemRenamed]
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
                if excluded {
                    // A ".git" made, removed or renamed: the folder it is in is listed again, so
                    // its repository flag follows. Anything inside ".git" stays dropped.
                    if isLast, !flags.isDisjoint(with: nameChanging),
                       bytes.withUnsafeBufferPointer({ isGitMarker(UnsafeBufferPointer(rebasing: $0[range])) }) {
                        markDirty(current)
                    }
                    continue eventLoop
                }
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
                        // Something was created, removed or renamed at the name of a folder we
                        // know: it may now be a different folder with the same name.
                        if let e = existing, table.kinds[Int(e)] == EntryKind.folder.rawValue, !flags.isDisjoint(with: nameChanging) {
                            suspects.append(e)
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

        // 3. Single-level diffs of directories with structural events, parents before their
        //    subdirectories. A directory whose listing fails is not emptied yet: it may be
        //    reachable under a new name once the renames of this batch are applied (a folder
        //    renamed while files inside it changed). A directory inside a folder that turned
        //    out to be replaced is skipped: the table's path for it no longer leads to it.
        var adds: [PendingAdd] = []
        var removes: [UInt32] = []
        var ignoredFolders: [UInt32] = []
        var unlistable: [UInt32] = []
        var replacedSet = Set<UInt32>()
        if dirty.count > 1 {
            func depth(_ id: UInt32) -> Int {
                var d = 0
                var cur = id
                while table.isLive(cur), table.parents[Int(cur)] != noEntry, d < 4096 { cur = table.parents[Int(cur)]; d += 1 }
                return d
            }
            let ordered = dirty.enumerated().map { (depth($0.element), $0.offset, $0.element) }
                .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            dirty = ordered.map(\.2)
        }
        for dir in dirty {
            guard table.isLive(dir), table.kinds[Int(dir)] == EntryKind.folder.rawValue else { continue }
            if !replacedSet.isEmpty {
                var cur = dir
                var inside = false
                var steps = 0
                while cur != noEntry, steps < 4096 {
                    if replacedSet.contains(cur) { inside = true; break }
                    cur = table.parents[Int(cur)]
                    steps += 1
                }
                if inside { continue }
            }
            let removesBefore = removes.count
            let replacedBefore = replacedFolders.count
            let err = diffDirectory(dir, root: root, recursing: false, adds: &adds, removes: &removes, existingFolders: &ignoredFolders, changes: &changes)
            if err != 0 {
                removes.removeSubrange(removesBefore...)
                if dir == root.entryID { needsFull = true } else { unlistable.append(dir) }
            }
            for id in replacedFolders[replacedBefore...] { replacedSet.insert(id) }
            ignoredFolders.removeAll(keepingCapacity: true)
        }

        // 4. Rename pairing: a vanished entry and an appeared one are the same item when the
        //    rename event for the old name carries the inode the new name has on disk
        //    (or, without inodes, when the two rename events are adjacent). The entries the
        //    hints refer to are resolved before anything moves, so a swap pairs correctly.
        var pairedAdds = Set<Int>()
        var pairedRemoves = Set<UInt32>()
        var movedFolders: [UInt32] = []
        let removedSet = Set(removes)
        vanished = removedSet
        if !hints.isEmpty, !adds.isEmpty {
            let hintIDs: [UInt32?] = hints.map { hint in
                table.isLive(hint.parent) ? table.lookup(parent: hint.parent, name: hint.name) : nil
            }
            var addByFileID: [UInt64: Int] = [:]
            var addByKey: [PendingKey: Int] = [:]
            var addsFolder = false
            for (index, add) in adds.enumerated() {
                if add.fileID != 0 { addByFileID[add.fileID] = index }
                addByKey[PendingKey(parent: add.parent, name: add.name)] = index
                if add.kind == EntryKind.folder.rawValue { addsFolder = true }
            }
            for (h, hint) in hints.enumerated() where !removes.isEmpty {
                guard let id = hintIDs[h], removedSet.contains(id), !pairedRemoves.contains(id) else { continue }
                let index = Int(id)
                // A hint with another inode is about a different item that held this name.
                let known = table.fileIDs[index]
                if hint.fileID != 0, known != 0, known != hint.fileID { continue }
                var candidate: Int?
                if hint.fileID != 0 {
                    candidate = addByFileID[hint.fileID]
                } else if h + 1 < hints.count, hints[h + 1].fileID == 0 {
                    candidate = addByKey[PendingKey(parent: hints[h + 1].parent, name: hints[h + 1].name)]
                }
                guard let a = candidate, !pairedAdds.contains(a), adds[a].kind == table.kinds[index],
                      table.isLive(adds[a].parent) else { continue }
                let add = adds[a]
                let oldParent = table.parents[index]
                let oldName = table.withName(id) { String(decoding: $0, as: UTF8.self) }
                add.name.withUnsafeBufferPointer { table.move(id, toParent: add.parent, name: $0) }
                changes.renamed.append((id, oldParent, oldName))
                if add.kind == EntryKind.file.rawValue, table.mtimes[index] != add.mtime || table.sizes[index] != add.size {
                    changes.modified.append(id)
                }
                table.mtimes[index] = add.mtime
                table.sizes[index] = add.size
                if add.fileID != 0 { table.fileIDs[index] = add.fileID }
                pairedAdds.insert(a)
                pairedRemoves.insert(id)
                if add.kind == EntryKind.folder.rawValue { movedFolders.append(id) }
            }
            // Renamed-away entries that found no partner among the direct additions may have
            // gone into a folder that is itself new in this batch (`mkdir new && mv a new/`):
            // `crawlNewFolder` looks for them by inode.
            if addsFolder {
                for (h, hint) in hints.enumerated() {
                    guard let id = hintIDs[h], table.isLive(id), !pairedRemoves.contains(id), table.parents[Int(id)] != noEntry else { continue }
                    let known = table.fileIDs[Int(id)]
                    if hint.fileID != 0, known != 0, known != hint.fileID { continue }
                    let fileID = hint.fileID != 0 ? hint.fileID : known
                    if fileID != 0 { orphans[fileID] = id }
                }
            }
        }
        // Additions first (a rescued orphan must still exist when its new folder is crawled),
        // then the removals; names held by entries about to be removed count as free.
        doomed = removedSet.subtracting(pairedRemoves)
        let addsCancelled = applyAdds(adds, skipping: pairedAdds, root: &root, changes: &changes, seen: &seen, cancellation: cancellation, progress: nil)
        doomed.removeAll(keepingCapacity: true)
        applyRemoves(removes.filter { !pairedRemoves.contains($0) && !rescued.contains($0) }, &changes)
        if addsCancelled { return (changes, needsFull, true) }

        // 5. Recursive reconciles, each directory at most once:
        //    - a moved folder took its subtree and ids along; other events of this batch may
        //      refer to it by either name, and path globs depend on where it now lives;
        //    - directories that could not be listed and still exist in the table (their
        //      contents are removed only if they are still unreachable now);
        //    - folders named by a create / remove / rename event whose identity could not be
        //      confirmed (no inode on record, e.g. after a snapshot load): they may be other
        //      folders that took the name, so nothing below them can be trusted.
        syncVisited = []
        var pending = movedFolders + rescuedFolders + unlistable
        pending.append(contentsOf: suspects.filter { !verifiedFolders.contains($0) })
        var next = 0
        while next < pending.count {
            let dir = pending[next]
            next += 1
            guard table.isLive(dir), table.kinds[Int(dir)] == EntryKind.folder.rawValue else { continue }
            let rescuedBefore = rescuedFolders.count
            // The folder's own inode, read before its contents are: once the reconcile is
            // complete it goes on record, so later events naming this folder are checked
            // against it instead of costing another walk of the subtree.
            pathBuffer.removeAll(keepingCapacity: true)
            table.appendPath(of: dir, to: &pathBuffer)
            let identity = statPath(&pathBuffer).0
            let outcome = syncRecursive(from: dir, root: &root, changes: &changes, seen: &seen, cancellation: cancellation, progress: nil)
            if outcome == .cancelled { return (changes, needsFull, true) }
            if outcome == .complete, table.isLive(dir), let identity, identity.kindIsDirectory {
                table.fileIDs[Int(dir)] = identity.fileID
            }
            pending.append(contentsOf: rescuedFolders[rescuedBefore...])
        }
        return (changes, needsFull, false)
    }
}
