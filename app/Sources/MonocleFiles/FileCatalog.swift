import Foundation
import MonocleCore

/// One change to the in-memory catalogue, made off the main thread from the kit's change feed
/// and applied on the main actor. Plain values, so a batch crosses threads freely.
enum FileOp: Sendable, Equatable {
    /// `parent == FileCatalog.none` marks a root folder, whose `name` is its whole canonical
    /// path. `matchName` is what the engine matches when it differs from `name` (a root's last
    /// path component; a non-ASCII name in composed form).
    /// `repository`: the folder holds a ".git" (dev-projects).
    case add(entry: UInt32, parent: UInt32, name: String, matchName: String?, kind: UInt8, days: UInt16, repository: Bool = false)
    case remove(entry: UInt32)
    case rename(entry: UInt32, parent: UInt32, name: String, matchName: String?)
    case modify(entry: UInt32, days: UInt16)
    /// A folder's repository flag, as it is now.
    case setRepository(entry: UInt32, isRepository: Bool)
}

/// What the files provider holds in memory: the match engine plus, per entry of the kit's
/// table, its name, its parent and its place among its siblings.
///
/// Paths are never stored. They are rebuilt by walking the parents when a row is made, so a
/// renamed or moved folder costs one operation however much it contains. Every operation is
/// O(1) apart from the engine's own occasional arena compaction.
struct FileCatalog: Sendable {
    static let none: UInt32 = .max
    static let dead: UInt8 = 0xFF
    static let fileKind: UInt8 = 0
    static let folderKind: UInt8 = 1
    static let packageKind: UInt8 = 2

    private(set) var engine = MatchEngine(config: .files)
    // Indexed by the kit's entry id.
    private var names: [String] = []
    private var parents: [UInt32] = []
    private var kinds: [UInt8] = []
    private var slots: [Int32] = []
    private var firstChild: [UInt32] = []
    private var nextSibling: [UInt32] = []
    private var prevSibling: [UInt32] = []
    // Indexed by engine slot.
    private var entryOfSlot: [UInt32] = []
    /// Root folder entries, in the order they were added.
    private(set) var roots: [UInt32] = []
    /// Live entries, roots included.
    private(set) var count = 0
    /// Folders that hold a repository (dev-projects): a few hundred at most.
    private(set) var repositories = Set<UInt32>()
    /// Goes up whenever the paths of `repositories` may have changed: one found or gone, or a
    /// folder renamed or moved (which may be one of them, or hold some).
    private(set) var repositoriesVersion = 0

    // MARK: Changes

    /// Makes room for entry ids below `upperBound`, so the adds that follow do not grow the
    /// arrays one reallocation at a time.
    mutating func reserve(_ upperBound: Int) {
        guard upperBound > names.count else { return }
        let extra = upperBound - names.count
        names.append(contentsOf: repeatElement("", count: extra))
        parents.append(contentsOf: repeatElement(FileCatalog.none, count: extra))
        kinds.append(contentsOf: repeatElement(FileCatalog.dead, count: extra))
        slots.append(contentsOf: repeatElement(-1, count: extra))
        firstChild.append(contentsOf: repeatElement(FileCatalog.none, count: extra))
        nextSibling.append(contentsOf: repeatElement(FileCatalog.none, count: extra))
        prevSibling.append(contentsOf: repeatElement(FileCatalog.none, count: extra))
    }

    func isLive(_ entry: UInt32) -> Bool { Int(entry) < kinds.count && kinds[Int(entry)] != FileCatalog.dead }

    /// Applies one change. Returns whether anything a row could show changed.
    @discardableResult
    mutating func apply(_ op: FileOp) -> Bool {
        switch op {
        case .add(let entry, let parent, let name, let matchName, let kind, let days, let repository):
            if isLive(entry) { remove(entry) }
            reserve(Int(entry) + 1)
            let e = Int(entry)
            names[e] = name
            parents[e] = parent
            kinds[e] = kind == FileCatalog.dead ? FileCatalog.fileKind : kind
            link(entry, under: parent)
            let slot = engine.add(matchName ?? name, priority: days)
            slots[e] = Int32(slot)
            if slot >= entryOfSlot.count {
                entryOfSlot.append(contentsOf: repeatElement(FileCatalog.none, count: slot + 1 - entryOfSlot.count))
            }
            entryOfSlot[slot] = entry
            if parent == FileCatalog.none { roots.append(entry) }
            count += 1
            if repository, kinds[e] == FileCatalog.folderKind {
                repositories.insert(entry)
                repositoriesVersion += 1
            }
            return true
        case .remove(let entry):
            guard isLive(entry) else { return false }
            remove(entry)
            return true
        case .rename(let entry, let parent, let name, let matchName):
            guard isLive(entry) else { return false }
            let e = Int(entry)
            if parents[e] != parent {
                unlink(entry)
                parents[e] = parent
                link(entry, under: parent)
            }
            names[e] = name
            engine.rename(Int(slots[e]), to: matchName ?? name)
            if kinds[e] == FileCatalog.folderKind, !repositories.isEmpty { repositoriesVersion += 1 }
            return true
        case .modify(let entry, let days):
            guard isLive(entry) else { return false }
            let slot = Int(slots[Int(entry)])
            guard engine.priority(of: slot) != days else { return false }
            engine.setPriority(slot, to: days)
            return true
        case .setRepository(let entry, let isRepository):
            guard isLive(entry), kinds[Int(entry)] == FileCatalog.folderKind else { return false }
            let changed = isRepository ? repositories.insert(entry).inserted : repositories.remove(entry) != nil
            if changed { repositoriesVersion += 1 }
            return changed
        }
    }

    private mutating func remove(_ entry: UInt32) {
        let e = Int(entry)
        unlink(entry)
        if parents[e] == FileCatalog.none { roots.removeAll { $0 == entry } }
        let slot = Int(slots[e])
        engine.remove(slot)
        if slot < entryOfSlot.count { entryOfSlot[slot] = FileCatalog.none }
        slots[e] = -1
        if repositories.remove(entry) != nil { repositoriesVersion += 1 }
        kinds[e] = FileCatalog.dead
        names[e] = ""
        parents[e] = FileCatalog.none
        // Whatever was inside is removed by its own change; nothing may be found through a
        // folder that is gone, and a later entry reusing this id starts with no children.
        firstChild[e] = FileCatalog.none
        count -= 1
    }

    /// Puts `entry` at the head of its parent's children. The parent may not have been added
    /// yet: the kit can report a move into a folder before the folder itself, in one batch.
    private mutating func link(_ entry: UInt32, under parent: UInt32) {
        let e = Int(entry)
        prevSibling[e] = FileCatalog.none
        nextSibling[e] = FileCatalog.none
        guard parent != FileCatalog.none else { return }
        reserve(Int(parent) + 1)
        let head = firstChild[Int(parent)]
        nextSibling[e] = head
        if head != FileCatalog.none { prevSibling[Int(head)] = entry }
        firstChild[Int(parent)] = entry
    }

    private mutating func unlink(_ entry: UInt32) {
        let e = Int(entry)
        let prev = prevSibling[e], next = nextSibling[e], parent = parents[e]
        if prev != FileCatalog.none {
            nextSibling[Int(prev)] = next
        } else if parent != FileCatalog.none, firstChild[Int(parent)] == entry {
            firstChild[Int(parent)] = next
        }
        if next != FileCatalog.none { prevSibling[Int(next)] = prev }
        prevSibling[e] = FileCatalog.none
        nextSibling[e] = FileCatalog.none
    }

    // MARK: Reading

    func kind(of entry: UInt32) -> UInt8? { isLive(entry) ? kinds[Int(entry)] : nil }
    func parent(of entry: UInt32) -> UInt32? { isLive(entry) ? parents[Int(entry)] : nil }
    func isRoot(_ entry: UInt32) -> Bool { isLive(entry) && parents[Int(entry)] == FileCatalog.none }
    func slot(of entry: UInt32) -> Int? { isLive(entry) ? Int(slots[Int(entry)]) : nil }
    func isRepository(_ entry: UInt32) -> Bool { repositories.contains(entry) }
    func days(of entry: UInt32) -> UInt16 { slot(of: entry).flatMap { engine.priority(of: $0) } ?? 0 }

    func entry(ofSlot slot: Int) -> UInt32? {
        guard slot >= 0, slot < entryOfSlot.count else { return nil }
        let entry = entryOfSlot[slot]
        return entry != FileCatalog.none && isLive(entry) ? entry : nil
    }

    /// The name a row shows: the stored name, or for a root folder the last component of its path.
    func displayName(of entry: UInt32) -> String? {
        guard isLive(entry) else { return nil }
        let name = names[Int(entry)]
        guard parents[Int(entry)] == FileCatalog.none else { return name }
        return FileCatalog.lastComponent(name)
    }

    static func lastComponent(_ path: String) -> String {
        var p = Substring(path)
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        guard let slash = p.lastIndex(of: "/"), p.count > 1 else { return String(p) }
        return String(p[p.index(after: slash)...])
    }

    static func parentPath(_ path: String) -> String {
        var p = Substring(path)
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        guard let slash = p.lastIndex(of: "/") else { return "/" }
        return slash == p.startIndex ? "/" : String(p[..<slash])
    }

    /// The absolute path, or nil when the entry or one of its ancestors is not there (a batch
    /// half applied: a move into a folder whose own change has not been applied yet).
    func path(of entry: UInt32) -> String? {
        guard isLive(entry) else { return nil }
        let parent = parents[Int(entry)]
        if parent == FileCatalog.none { return names[Int(entry)] }
        guard let folder = path(ofFolder: parent) else { return nil }
        return FileCatalog.join(folder, names[Int(entry)])
    }

    /// The path of the folder that holds `entry`.
    func folderPath(of entry: UInt32) -> String? {
        guard isLive(entry) else { return nil }
        let parent = parents[Int(entry)]
        if parent == FileCatalog.none { return FileCatalog.parentPath(names[Int(entry)]) }
        return path(ofFolder: parent)
    }

    private func path(ofFolder folder: UInt32) -> String? {
        // Walk up to the root, then join downwards. Depth is bounded so that a table that is
        // inconsistent for a moment can never loop.
        var chain: [UInt32] = []
        var current = folder
        while true {
            guard isLive(current), chain.count < 512 else { return nil }
            chain.append(current)
            let up = parents[Int(current)]
            if up == FileCatalog.none { break }
            current = up
        }
        var path = names[Int(chain[chain.count - 1])]
        path.reserveCapacity(path.utf8.count + chain.count * 24)
        for e in chain.dropLast().reversed() {
            if !path.hasSuffix("/") { path.append("/") }
            path.append(names[Int(e)])
        }
        return path
    }

    static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    /// The entry at an absolute path (as the index spells it), or nil. With `ignoringCase` a
    /// component that has no exact match may match a name that differs only in case (the default
    /// macOS volume does not tell them apart, and every other match in the launcher ignores case):
    /// that is for a path the user typed, never for one the file system reported, where an exact
    /// miss means the entry is not indexed.
    func entry(forPath path: String, ignoringCase: Bool = false) -> UInt32? {
        var wanted = Substring(path)
        while wanted.count > 1, wanted.hasSuffix("/") { wanted.removeLast() }
        for root in roots {
            let rootPath = names[Int(root)]
            if wanted == rootPath || (ignoringCase && FileCatalog.sameIgnoringCase(wanted, Substring(rootPath))) { return root }
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            let head = wanted.prefix(prefix.count)
            guard head == prefix || (ignoringCase && FileCatalog.sameIgnoringCase(head, Substring(prefix))) else { continue }
            var current = root
            var found = true
            for component in wanted.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: true) {
                guard let next = child(of: current, named: component, ignoringCase: ignoringCase) else { found = false; break }
                current = next
            }
            if found { return current }
        }
        return nil
    }

    /// Equal apart from case (and normal form, which `==` already ignores).
    static func sameIgnoringCase(_ a: Substring, _ b: Substring) -> Bool {
        a.compare(b, options: [.caseInsensitive]) == .orderedSame
    }

    private func child(of folder: UInt32, named name: Substring, ignoringCase: Bool) -> UInt32? {
        var c = firstChild[Int(folder)]
        var steps = 0
        var other: UInt32?
        while c != FileCatalog.none, steps <= kinds.count {
            if kinds[Int(c)] != FileCatalog.dead {
                if names[Int(c)] == name { return c }
                if ignoringCase, other == nil, FileCatalog.sameIgnoringCase(Substring(names[Int(c)]), name) { other = c }
            }
            c = nextSibling[Int(c)]
            steps += 1
        }
        return other
    }

    /// Calls `body` for each entry directly inside `folder`.
    func forEachChild(of folder: UInt32, _ body: (UInt32) -> Void) {
        guard isLive(folder) else { return }
        var c = firstChild[Int(folder)]
        var steps = 0
        while c != FileCatalog.none, steps <= kinds.count {
            if kinds[Int(c)] != FileCatalog.dead { body(c) }
            c = nextSibling[Int(c)]
            steps += 1
        }
    }

    /// Calls `body` for each live folder (not a package), in entry order.
    func forEachFolder(_ body: (UInt32) -> Void) {
        for e in kinds.indices where kinds[e] == FileCatalog.folderKind { body(UInt32(e)) }
    }

    // MARK: Counting off the main thread

    /// The folder links alone, frozen as they are now, for counting a subtree on another
    /// queue. Only these three arrays are shared, not the names or the engine: the next change
    /// on the main thread copies at most these (copy-on-write), never the match index.
    struct Tree: Sendable {
        fileprivate let firstChild: [UInt32]
        fileprivate let nextSibling: [UInt32]
        fileprivate let kinds: [UInt8]

        /// The entries at and under `tops`, each once (a nested indexed folder is not counted twice).
        func subtreeCount(_ tops: [UInt32]) -> Int {
            var seen = Set<UInt32>()
            var stack = tops.filter { Int($0) < kinds.count && kinds[Int($0)] != FileCatalog.dead }
            while let entry = stack.popLast() {
                guard seen.insert(entry).inserted else { continue }
                var c = firstChild[Int(entry)]
                var steps = 0
                while c != FileCatalog.none, steps <= kinds.count {
                    if kinds[Int(c)] != FileCatalog.dead { stack.append(c) }
                    c = nextSibling[Int(c)]
                    steps += 1
                }
            }
            return seen.count
        }
    }

    var tree: Tree { Tree(firstChild: firstChild, nextSibling: nextSibling, kinds: kinds) }

    // MARK: Matching

    mutating func search(_ text: String, into hits: inout [Hit]) -> Int { engine.query(text, into: &hits) }

    mutating func score(_ text: String, entry: UInt32) -> Int32? {
        guard let slot = slot(of: entry) else { return nil }
        return engine.score(text, slot: slot)
    }
}
