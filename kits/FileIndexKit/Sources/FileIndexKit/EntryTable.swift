import Foundation

let tombstoneKind: UInt8 = 0xFF

/// The in-memory index: struct-of-arrays keyed by entry id, names in one arena, full paths
/// only through the parent column.
///
/// Memory per entry: 28 bytes of persisted columns (offset 4, length 2, parent 4, kind 1,
/// flags 1, mtime 8, size 8) + the name bytes, plus 24 bytes of derived columns (sibling/hash links and
/// the inode) and one dictionary slot for the (parent, name) lookup. About 5.5 MB for 60k entries.
struct EntryTable: Sendable {
    // Persisted columns.
    var names: [UInt8] = []
    var nameOffsets: [UInt32] = []
    var nameLengths: [UInt16] = []
    var parents: [UInt32] = []
    var kinds: [UInt8] = []
    var mtimes: [Int64] = []
    var sizes: [UInt64] = []
    /// `EntryFlags` bits (a folder that holds a repository). 0 for free slots.
    var flags: [UInt8] = []

    // Derived (rebuilt on load).
    private(set) var firstChild: [UInt32] = []
    private(set) var nextSibling: [UInt32] = []
    private(set) var prevSibling: [UInt32] = []
    private var hashNext: [UInt32] = []
    /// Inode of the item the entry stands for, when a listing has told us; 0 = unknown.
    /// Not persisted (unknown for every entry after a snapshot load, learned again from the
    /// first listing of the parent). It is what tells "the same folder" from "another folder
    /// that took its name", and what pairs the two halves of a move.
    var fileIDs: [UInt64] = []
    private var buckets: [UInt64: UInt32] = [:]
    private(set) var freeList: [UInt32] = []
    /// Ids freed during the current reconcile pass. They are not reused until the pass ends,
    /// so an id remembered earlier in the pass can never silently refer to a different entry.
    private(set) var parkedIDs: [UInt32] = []
    private(set) var liveCount = 0
    private(set) var wastedNameBytes = 0
    private(set) var rootIDs: [UInt32] = []

    var slotCount: Int { kinds.count }

    @inline(__always) func isLive(_ id: UInt32) -> Bool { Int(id) < kinds.count && kinds[Int(id)] != tombstoneKind }

    @inline(__always)
    func withName<R>(_ id: UInt32, _ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        try names.withUnsafeBufferPointer { all in
            let start = Int(nameOffsets[Int(id)])
            return try body(UnsafeBufferPointer(rebasing: all[start..<start + Int(nameLengths[Int(id)])]))
        }
    }

    @inline(__always)
    private func key(parent: UInt32, name: UnsafeBufferPointer<UInt8>) -> UInt64 {
        fnv1a(name, seed: 0xcbf2_9ce4_8422_2325 ^ (UInt64(parent) &* 0x9E37_79B9_7F4A_7C15))
    }

    /// Exact-bytes lookup of a child. O(1) expected.
    func lookup(parent: UInt32, name: UnsafeBufferPointer<UInt8>) -> UInt32? {
        guard var id = buckets[key(parent: parent, name: name)] else { return nil }
        while id != noEntry {
            let i = Int(id)
            if parents[i] == parent, Int(nameLengths[i]) == name.count {
                let same = names.withUnsafeBufferPointer { all in
                    name.count == 0 || memcmp(all.baseAddress! + Int(nameOffsets[i]), name.baseAddress!, name.count) == 0
                }
                if same { return id }
            }
            id = hashNext[i]
        }
        return nil
    }

    func lookup(parent: UInt32, name: [UInt8]) -> UInt32? {
        name.withUnsafeBufferPointer { lookup(parent: parent, name: $0) }
    }

    mutating func reserve(additional: Int, nameBytes: Int) {
        let n = slotCount + additional
        names.reserveCapacity(names.count + nameBytes)
        nameOffsets.reserveCapacity(n); nameLengths.reserveCapacity(n); parents.reserveCapacity(n)
        kinds.reserveCapacity(n); mtimes.reserveCapacity(n); sizes.reserveCapacity(n); flags.reserveCapacity(n)
        firstChild.reserveCapacity(n); nextSibling.reserveCapacity(n); prevSibling.reserveCapacity(n)
        hashNext.reserveCapacity(n); fileIDs.reserveCapacity(n)
        buckets.reserveCapacity(liveCount + additional)
    }

    /// Inserts an entry and returns its id. `parent == noEntry` makes it a root.
    @discardableResult
    mutating func insert(name: UnsafeBufferPointer<UInt8>, parent: UInt32, kind: UInt8, mtime: Int64, size: UInt64, fileID: UInt64 = 0,
                         flags entryFlags: UInt8 = 0) -> UInt32 {
        let offset = UInt32(names.count)
        names.append(contentsOf: name)
        let length = UInt16(truncatingIfNeeded: name.count)
        let id: UInt32
        if let reused = freeList.popLast() {
            id = reused
            let i = Int(id)
            nameOffsets[i] = offset; nameLengths[i] = length; parents[i] = parent
            kinds[i] = kind; mtimes[i] = mtime; sizes[i] = size; flags[i] = entryFlags
            firstChild[i] = noEntry
            fileIDs[i] = fileID
        } else {
            id = UInt32(slotCount)
            nameOffsets.append(offset); nameLengths.append(length); parents.append(parent)
            kinds.append(kind); mtimes.append(mtime); sizes.append(size); flags.append(entryFlags)
            firstChild.append(noEntry); nextSibling.append(noEntry); prevSibling.append(noEntry)
            hashNext.append(noEntry)
            fileIDs.append(fileID)
        }
        link(id)
        liveCount += 1
        return id
    }

    private mutating func link(_ id: UInt32) {
        let i = Int(id)
        let parent = parents[i]
        let k = withName(id) { key(parent: parent, name: $0) }
        hashNext[i] = buckets[k] ?? noEntry
        buckets[k] = id
        prevSibling[i] = noEntry
        if parent == noEntry {
            nextSibling[i] = noEntry
            rootIDs.append(id)
        } else {
            let head = firstChild[Int(parent)]
            nextSibling[i] = head
            if head != noEntry { prevSibling[Int(head)] = id }
            firstChild[Int(parent)] = id
        }
    }

    private mutating func unlink(_ id: UInt32) {
        let i = Int(id)
        let parent = parents[i]
        let k = withName(id) { key(parent: parent, name: $0) }
        if let head = buckets[k] {
            if head == id {
                if hashNext[i] == noEntry { buckets[k] = nil } else { buckets[k] = hashNext[i] }
            } else {
                var cur = head
                while cur != noEntry, hashNext[Int(cur)] != id { cur = hashNext[Int(cur)] }
                if cur != noEntry { hashNext[Int(cur)] = hashNext[i] }
            }
        }
        hashNext[i] = noEntry
        if parent == noEntry {
            rootIDs.removeAll { $0 == id }
        } else {
            let prev = prevSibling[i], next = nextSibling[i]
            if prev != noEntry { nextSibling[Int(prev)] = next } else { firstChild[Int(parent)] = next }
            if next != noEntry { prevSibling[Int(next)] = prev }
        }
        prevSibling[i] = noEntry; nextSibling[i] = noEntry
    }

    /// Removes `id` and everything below it, appending the removed ids (children before parents).
    mutating func removeSubtree(_ id: UInt32, removed: inout [UInt32]) {
        guard isLive(id) else { return }
        // Iterative post-order over the sibling links.
        var stack: [UInt32] = [id]
        var order: [UInt32] = []
        while let cur = stack.popLast() {
            order.append(cur)
            var c = firstChild[Int(cur)]
            while c != noEntry { stack.append(c); c = nextSibling[Int(c)] }
        }
        unlink(id)
        for cur in order.reversed() {
            let i = Int(cur)
            if cur != id {
                // Children leave the hash individually; sibling links die with the parent.
                let parent = parents[i]
                let k = withName(cur) { key(parent: parent, name: $0) }
                removeFromBucket(cur, key: k)
            }
            wastedNameBytes += Int(nameLengths[i])
            kinds[i] = tombstoneKind
            flags[i] = 0
            parents[i] = noEntry
            firstChild[i] = noEntry; nextSibling[i] = noEntry; prevSibling[i] = noEntry
            nameLengths[i] = 0
            nameOffsets[i] = 0
            fileIDs[i] = 0
            liveCount -= 1
            removed.append(cur)
        }
        parkedIDs.append(contentsOf: order)
    }

    /// Makes the ids freed since the last call available for reuse. Called between passes.
    mutating func releaseParkedIDs() {
        guard !parkedIDs.isEmpty else { return }
        freeList.append(contentsOf: parkedIDs)
        parkedIDs.removeAll(keepingCapacity: true)
    }

    private mutating func removeFromBucket(_ id: UInt32, key k: UInt64) {
        guard let head = buckets[k] else { return }
        let i = Int(id)
        if head == id {
            if hashNext[i] == noEntry { buckets[k] = nil } else { buckets[k] = hashNext[i] }
        } else {
            var cur = head
            while cur != noEntry, hashNext[Int(cur)] != id { cur = hashNext[Int(cur)] }
            if cur != noEntry { hashNext[Int(cur)] = hashNext[i] }
        }
        hashNext[i] = noEntry
    }

    /// Renames and/or reparents an entry, keeping its id and its subtree.
    mutating func move(_ id: UInt32, toParent newParent: UInt32, name: UnsafeBufferPointer<UInt8>) {
        unlink(id)
        let i = Int(id)
        wastedNameBytes += Int(nameLengths[i])
        nameOffsets[i] = UInt32(names.count)
        nameLengths[i] = UInt16(truncatingIfNeeded: name.count)
        names.append(contentsOf: name)
        parents[i] = newParent
        link(id)
    }

    func children(of id: UInt32) -> [UInt32] {
        var out: [UInt32] = []
        var c = firstChild[Int(id)]
        while c != noEntry { out.append(c); c = nextSibling[Int(c)] }
        return out
    }

    /// Number of live entries strictly below `id`.
    func descendantCount(of id: UInt32) -> Int {
        var n = 0
        var stack = [id]
        while let cur = stack.popLast() {
            var c = firstChild[Int(cur)]
            while c != noEntry { n += 1; if firstChild[Int(c)] != noEntry { stack.append(c) }; c = nextSibling[Int(c)] }
        }
        return n
    }

    /// Appends the absolute path of `id` to `buffer`. Depth is capped so that even a corrupt
    /// parent column cannot loop.
    func appendPath(of id: UInt32, to buffer: inout [UInt8]) {
        var chain: [UInt32] = []
        var cur = id
        while cur != noEntry, chain.count < 4096 { chain.append(cur); cur = parents[Int(cur)] }
        for c in chain.reversed() {
            if !buffer.isEmpty, buffer.last != UInt8(ascii: "/") { buffer.append(UInt8(ascii: "/")) }
            let start = Int(nameOffsets[Int(c)])
            buffer.append(contentsOf: names[start..<start + Int(nameLengths[Int(c)])])
        }
    }

    func rootID(of id: UInt32) -> UInt32 {
        var cur = id
        var steps = 0
        while parents[Int(cur)] != noEntry, steps < 4096 { cur = parents[Int(cur)]; steps += 1 }
        return cur
    }

    /// Rewrites the name arena without the bytes of removed/renamed entries. Ids are unchanged.
    mutating func compactNames() {
        var fresh: [UInt8] = []
        fresh.reserveCapacity(max(0, names.count - wastedNameBytes))
        for i in 0..<slotCount {
            if kinds[i] == tombstoneKind { nameOffsets[i] = 0; nameLengths[i] = 0; continue }
            let start = Int(nameOffsets[i])
            nameOffsets[i] = UInt32(fresh.count)
            fresh.append(contentsOf: names[start..<start + Int(nameLengths[i])])
        }
        names = fresh
        wastedNameBytes = 0
    }

    /// Rebuilds the derived structures from the persisted columns. Returns false when the
    /// columns contain two live entries with the same parent and name.
    mutating func rebuildDerived() -> Bool {
        let n = slotCount
        firstChild = [UInt32](repeating: noEntry, count: n)
        nextSibling = [UInt32](repeating: noEntry, count: n)
        prevSibling = [UInt32](repeating: noEntry, count: n)
        hashNext = [UInt32](repeating: noEntry, count: n)
        fileIDs = [UInt64](repeating: 0, count: n)
        buckets = [:]
        buckets.reserveCapacity(n)
        freeList = []
        parkedIDs = []
        rootIDs = []
        liveCount = 0
        wastedNameBytes = 0
        var used = 0
        for i in 0..<n {
            if kinds[i] == tombstoneKind { freeList.append(UInt32(i)); continue }
            let id = UInt32(i)
            if withName(id, { lookup(parent: parents[i], name: $0) }) != nil { return false }
            link(id)
            liveCount += 1
            used += Int(nameLengths[i])
        }
        wastedNameBytes = max(0, names.count - used)
        return true
    }
}

/// A read-only, self-consistent view of the index.
///
/// The view is a value: it shares storage with the live index (copy-on-write) and stays valid
/// and unchanged for as long as you keep it. Keeping one alive across later index mutations
/// costs a one-time copy of the columns, so consumers normally read what they need inside the
/// callback and let it go; retaining it is the supported way to hand an immutable snapshot to
/// a background build.
public struct IndexView: Sendable {
    let table: EntryTable

    init(_ table: EntryTable) { self.table = table }

    /// Number of live entries, root folders included.
    public var count: Int { table.liveCount }
    /// Upper bound (exclusive) of raw id values in use; handy for sizing id-indexed arrays.
    public var idUpperBound: Int { table.slotCount }
    /// Bytes of name data held (live names plus not-yet-compacted garbage).
    public var nameArenaByteCount: Int { table.names.count }
    /// Entry ids of the root folders.
    public var roots: [EntryID] { table.rootIDs.map(EntryID.init) }

    public func contains(_ id: EntryID) -> Bool { table.isLive(id.rawValue) }

    public func name(of id: EntryID) -> String? {
        guard contains(id) else { return nil }
        return table.withName(id.rawValue) { String(decoding: $0, as: UTF8.self) }
    }

    /// The name's UTF-8 bytes without allocating. Returns nil for an unknown id.
    public func withNameBytes<R>(of id: EntryID, _ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R? {
        guard contains(id) else { return nil }
        return try table.withName(id.rawValue, body)
    }

    public func parent(of id: EntryID) -> EntryID? {
        guard contains(id) else { return nil }
        let p = table.parents[Int(id.rawValue)]
        return p == noEntry ? nil : EntryID(p)
    }

    public func kind(of id: EntryID) -> EntryKind? {
        guard contains(id) else { return nil }
        return EntryKind(rawValue: table.kinds[Int(id.rawValue)])
    }

    public func modificationDate(of id: EntryID) -> Date? {
        guard contains(id) else { return nil }
        return date(fromNanoseconds: table.mtimes[Int(id.rawValue)])
    }

    public func size(of id: EntryID) -> UInt64? {
        guard contains(id) else { return nil }
        return table.sizes[Int(id.rawValue)]
    }

    /// The folder holds a ".git" folder or file: it is the working tree of a repository (or a
    /// worktree or submodule of one). False for files, packages and unknown ids.
    public func isRepository(_ id: EntryID) -> Bool {
        contains(id) && table.flags[Int(id.rawValue)] & EntryFlags.repository != 0
    }

    public func isRoot(_ id: EntryID) -> Bool {
        contains(id) && table.parents[Int(id.rawValue)] == noEntry
    }

    public func record(of id: EntryID) -> EntryRecord? {
        guard contains(id) else { return nil }
        let i = Int(id.rawValue)
        return EntryRecord(
            id: id, parent: parent(of: id), name: name(of: id)!,
            kind: EntryKind(rawValue: table.kinds[i]) ?? .file,
            modificationDate: date(fromNanoseconds: table.mtimes[i]), size: table.sizes[i])
    }

    /// Absolute path, rebuilt from the parent table (cost proportional to depth).
    public func path(of id: EntryID) -> String? {
        guard contains(id) else { return nil }
        var bytes: [UInt8] = []
        table.appendPath(of: id.rawValue, to: &bytes)
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Appends the absolute path's UTF-8 bytes to `buffer`; false for an unknown id.
    @discardableResult
    public func appendPath(of id: EntryID, to buffer: inout [UInt8]) -> Bool {
        guard contains(id) else { return false }
        table.appendPath(of: id.rawValue, to: &buffer)
        return true
    }

    /// The root folder entry that contains `id` (or `id` itself for a root).
    public func root(of id: EntryID) -> EntryID? {
        guard contains(id) else { return nil }
        return EntryID(table.rootID(of: id.rawValue))
    }

    public func children(of id: EntryID) -> [EntryID] {
        guard contains(id) else { return [] }
        return table.children(of: id.rawValue).map(EntryID.init)
    }

    /// Calls `body` for every live entry in ascending id order.
    public func forEachEntry(_ body: (EntryID) throws -> Void) rethrows {
        for i in 0..<table.slotCount where table.kinds[i] != tombstoneKind {
            try body(EntryID(UInt32(i)))
        }
    }

    /// Finds the entry for an absolute (canonical) path, if indexed.
    public func entryID(forPath path: String) -> EntryID? {
        let bytes = Array(path.utf8)
        for root in table.rootIDs {
            let rootLength = Int(table.nameLengths[Int(root)])
            let isPrefix = table.withName(root) { name in
                bytes.count >= rootLength && bytes.withUnsafeBufferPointer { memcmp($0.baseAddress, name.baseAddress, rootLength) == 0 }
            }
            guard isPrefix else { continue }
            if bytes.count == rootLength { return EntryID(root) }
            guard bytes[rootLength] == UInt8(ascii: "/") || bytes[rootLength - 1] == UInt8(ascii: "/") else { continue }
            var cur = root
            var found = true
            for component in bytes[rootLength...].split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true) {
                guard let next = table.lookup(parent: cur, name: Array(component)) else { found = false; break }
                cur = next
            }
            if found { return EntryID(cur) }
        }
        return nil
    }
}
