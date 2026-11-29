import Foundation

// The in-memory store. All access happens under the LearningStore's mutex.
//
// Layout, chosen for the hot path:
// - Item ids are interned once to Int32 (`itemIndex`), so ranking compares
//   integers, never strings, after one hash lookup per candidate.
// - Learned queries sit in a byte trie over their normalised UTF-8 keys, in
//   one flat array (first-child / next-sibling links). Walking the typed query
//   yields the exact entry and its prefixes in one pass; a bounded
//   breadth-first walk below it yields the extensions. No Strings are built.
// - Scratch buffers for that walk live here and keep their capacity between
//   calls, so a steady-state `adjust` performs no heap allocation.

struct ItemRecord: Equatable {
    var id: String
    /// Decayed use count as of `usageAt` (seconds since 1970).
    var usage: Double
    var usageAt: Double
}

struct PickStat: Equatable {
    var item: Int32
    var count: Int32
    var lastUsed: Double
}

struct QueryRecord: Equatable {
    var key: String
    var picks: [PickStat]
    /// Item that is the hard override for this query, or -1.
    var owner: Int32 = -1
    /// Item picked most recently for this query, or -1, and how many times in a row.
    var lastPicked: Int32 = -1
    var run: Int32 = 0
    var lastUsed: Double
}

struct TrieNode {
    var firstChild: Int32 = -1
    var next: Int32 = -1
    var byte: UInt8
    var query: Int32 = -1
}

struct Contribution {
    var query: Int32
    var factor: Double
    /// Selection keys when there are more neighbours than the cap: nearer
    /// first (higher factor), then the stronger habit (highest pick count in
    /// that query), then the more recently used query.
    var strength: Int32
    var lastUsed: Double
}

/// True if neighbour `a` should be kept before `b`.
@inline(__always)
func ranksBefore(_ a: Contribution, _ b: Contribution) -> Bool {
    if a.factor != b.factor { return a.factor > b.factor }
    if a.strength != b.strength { return a.strength > b.strength }
    return a.lastUsed > b.lastUsed
}

struct BFSEntry {
    var node: Int32
    var depth: Int32
}

/// Counter ceilings: far beyond real use, small enough to never overflow.
let maxCount: Int32 = 1_000_000
let maxUsage: Double = 1_000_000

struct Model {
    var tuning: LearningTuning
    var items: [ItemRecord] = []
    var itemIndex: [ItemKey: Int32] = [:]
    var queries: [QueryRecord] = []
    var trie: [TrieNode] = [TrieNode(byte: 0)]

    // Persistence bookkeeping.
    var dirty = false
    var saveScheduled = false
    var persistenceDisabled = false
    var lastSaveError: String?

    // Hot-path scratch (capacity kept between calls).
    var contrib: [Contribution] = []
    var bfs: [BFSEntry] = []

    init(tuning: LearningTuning) {
        self.tuning = tuning
        // Every neighbour the walk can reach fits, so a warm `adjust` never grows them.
        contrib.reserveCapacity(maxBFSNodes + tuning.distance + 2)
        bfs.reserveCapacity(maxBFSNodes)
    }

    /// Bound on trie nodes visited when looking for extensions of a query
    /// (`neighbourCap` is clamped to 1,024, so this is at most 16,384).
    var maxBFSNodes: Int { max(32, tuning.neighbourCap * 16) }

    // MARK: Decay

    func decayedUsage(_ item: ItemRecord, now: Double) -> Double {
        let elapsed = max(0, now - item.usageAt)  // a backwards clock never inflates
        return item.usage * exp2(-elapsed / tuning.halfLife)
    }

    // MARK: Trie

    func child(of node: Int32, byte: UInt8) -> Int32 {
        var c = trie[Int(node)].firstChild
        while c >= 0 {
            if trie[Int(c)].byte == byte { return c }
            c = trie[Int(c)].next
        }
        return -1
    }

    func lookup(_ key: UnsafeBufferPointer<UInt8>) -> Int32 {
        guard !key.isEmpty else { return -1 }
        var node: Int32 = 0
        for b in key {
            node = child(of: node, byte: b)
            if node < 0 { return -1 }
        }
        return trie[Int(node)].query
    }

    mutating func insert(_ key: UnsafeBufferPointer<UInt8>, query: Int32) {
        var node: Int32 = 0
        for b in key {
            var c = child(of: node, byte: b)
            if c < 0 {
                c = Int32(trie.count)
                trie.append(TrieNode(next: trie[Int(node)].firstChild, byte: b))
                trie[Int(node)].firstChild = c
            }
            node = c
        }
        trie[Int(node)].query = query
    }

    mutating func rebuildIndexes() {
        itemIndex.removeAll(keepingCapacity: true)
        for (i, item) in items.enumerated() { itemIndex[ItemKey(item.id)] = Int32(i) }
        trie.removeAll(keepingCapacity: true)
        trie.append(TrieNode(byte: 0))
        for i in queries.indices {
            var key = queries[i].key
            key.withUTF8 { insert($0, query: Int32(i)) }
        }
    }

    // MARK: Recording

    mutating func internItem(_ id: String) -> Int32 {
        if let i = itemIndex[ItemKey(id)] { return i }
        // Stored contiguous (a bridged NSString id is copied once here, off the
        // hot path), so later comparisons against it take the memcmp path.
        var stored = id
        stored.makeContiguousUTF8()
        let i = Int32(items.count)
        items.append(ItemRecord(id: stored, usage: 0, usageAt: 0))
        itemIndex[ItemKey(stored)] = i
        return i
    }

    /// Records that `id` was picked after typing `key`. Returns false if nothing was stored.
    @discardableResult
    mutating func recordPick(key: UnsafeBufferPointer<UInt8>, id: String, now: Double) -> Bool {
        guard now.isFinite, !id.isEmpty, id.utf8.count <= tuning.maxItemIDBytes else { return false }
        let item = internItem(id)
        let rec = items[Int(item)]
        items[Int(item)].usage = min(decayedUsage(rec, now: now) + 1, maxUsage)
        items[Int(item)].usageAt = max(rec.usageAt, now)

        if !key.isEmpty, key.count <= tuning.maxQueryBytes {
            var q = lookup(key)
            if q < 0 {
                q = Int32(queries.count)
                queries.append(QueryRecord(key: String(decoding: key, as: UTF8.self), picks: [], lastUsed: now))
                insert(key, query: q)
            }
            applyPick(query: Int(q), item: item, now: now)
        }
        if items.count > tuning.maxItems || queries.count > tuning.maxQueries {
            compact(now: now)
        }
        return true
    }

    mutating func applyPick(query qi: Int, item: Int32, now: Double) {
        var rec = queries[qi]
        if let p = rec.picks.firstIndex(where: { $0.item == item }) {
            rec.picks[p].count = min(rec.picks[p].count + 1, maxCount)
            rec.picks[p].lastUsed = max(rec.picks[p].lastUsed, now)
        } else {
            let cap = max(1, tuning.maxPicksPerQuery)
            while rec.picks.count >= cap {
                // Evict the weakest pick, never the override owner unless nothing else is left.
                var victim = -1
                for (i, p) in rec.picks.enumerated() where p.item != rec.owner {
                    if victim < 0 { victim = i; continue }
                    let v = rec.picks[victim]
                    if p.count < v.count || (p.count == v.count && p.lastUsed < v.lastUsed) { victim = i }
                }
                if victim < 0 { victim = 0 }
                let gone = rec.picks.remove(at: victim).item
                if rec.owner == gone { rec.owner = -1 }
                if rec.lastPicked == gone { rec.lastPicked = -1; rec.run = 0 }
            }
            rec.picks.append(PickStat(item: item, count: 1, lastUsed: now))
        }
        if rec.lastPicked == item {
            rec.run = min(rec.run + 1, maxCount)
        } else {
            rec.lastPicked = item
            rec.run = 1
        }
        if rec.run >= Int32(clamping: tuning.run) { rec.owner = item }
        rec.lastUsed = max(rec.lastUsed, now)
        queries[qi] = rec
    }

    // MARK: Forgetting and compaction

    mutating func forget(key: UnsafeBufferPointer<UInt8>, id: String, now: Double) -> Bool {
        let q = lookup(key)
        guard q >= 0, let item = itemIndex[ItemKey(id)] else { return false }
        var rec = queries[Int(q)]
        guard let p = rec.picks.firstIndex(where: { $0.item == item }) else { return false }
        rec.picks.remove(at: p)
        if rec.owner == item { rec.owner = -1 }
        if rec.lastPicked == item { rec.lastPicked = -1; rec.run = 0 }
        queries[Int(q)] = rec
        if rec.picks.isEmpty { compact(now: now) }
        return true
    }

    /// Forgets that `id` was used (its usage drops to nothing, as if never used), keeping every
    /// pick of it under any query. An item nothing references then goes at the compaction.
    mutating func forgetUsage(id: String, now: Double) -> Bool {
        guard let item = itemIndex[ItemKey(id)] else { return false }
        items[Int(item)].usage = 0
        items[Int(item)].usageAt = 0
        compact(now: now)
        return true
    }

    mutating func forget(ids: Set<String>, now: Double) -> Bool {
        let doomed = Set(ids.compactMap { itemIndex[ItemKey($0)] })
        guard !doomed.isEmpty else { return false }
        compact(now: now, removingItems: doomed)
        return true
    }

    mutating func reset() {
        items.removeAll()
        itemIndex.removeAll()
        queries.removeAll()
        trie = [TrieNode(byte: 0)]
    }

    /// The time staleness is measured at: the earlier of `now` and the newest
    /// timestamp in the store (latest pick or use). Measuring against the
    /// user's latest activity means one launch with a wrong clock (ahead or
    /// behind) or a long absence never wipes learning; a query is dropped once
    /// it is `maxQueryAge` older than what the user has done since. A corrupt
    /// far-future timestamp cannot push the reference past the real clock.
    func stalenessReference(now: Double) -> Double {
        var newest = -Double.infinity
        for rec in queries where rec.lastUsed > newest { newest = rec.lastUsed }
        for item in items where item.usageAt > newest { newest = item.usageAt }
        guard newest.isFinite else { return now }
        return now.isFinite ? min(now, newest) : newest
    }

    /// Drops stale and over-cap entries and renumbers everything.
    /// Cost: O(items + queries x picks), plus a sort when over a cap. Runs on
    /// load, on forget, and when a pick pushes the store over a cap (then it
    /// evicts down to `evictionTarget` of the cap, so it is rare).
    mutating func compact(now: Double, removingItems removed: Set<Int32> = []) {
        let t = tuning
        let target = min(max(t.evictionTarget.isFinite ? t.evictionTarget : 0.9, 0), 1)
        let ref = stalenessReference(now: now)

        // 1. Queries: drop removed items' picks, stale picks (never the owner or
        //    the run holder), then empty and stale queries.
        var kept: [QueryRecord] = []
        kept.reserveCapacity(queries.count)
        let oldest = ref - (t.maxQueryAge.isFinite ? max(t.maxQueryAge, 0) : .infinity)
        for var rec in queries {
            if !removed.isEmpty {
                rec.picks.removeAll { removed.contains($0.item) }
                if removed.contains(rec.owner) { rec.owner = -1 }
                if removed.contains(rec.lastPicked) { rec.lastPicked = -1; rec.run = 0 }
            }
            if rec.lastUsed < oldest || rec.picks.isEmpty { continue }
            let owner = rec.owner, last = rec.lastPicked
            rec.picks.removeAll { $0.lastUsed < oldest && $0.item != owner && $0.item != last }
            if rec.picks.isEmpty { continue }
            kept.append(rec)
        }
        let queryCap = max(0, t.maxQueries)
        if kept.count > queryCap {
            let keep = Int(Double(queryCap) * target)
            kept.sort { $0.lastUsed > $1.lastUsed }  // least recently used go first
            kept.removeSubrange(min(keep, kept.count)...)
        }

        // 2. Items: keep referenced ones, and unreferenced ones still in use.
        //    Priority when over the cap: override owners, then other
        //    referenced items, then unreferenced ones; most used first within each.
        var priority = [UInt8](repeating: 0, count: items.count)
        for rec in kept {
            for p in rec.picks where priority[Int(p.item)] < 1 { priority[Int(p.item)] = 1 }
            if rec.owner >= 0 { priority[Int(rec.owner)] = 2 }
        }
        var survivors: [Int32] = []
        survivors.reserveCapacity(items.count)
        for i in items.indices where !removed.contains(Int32(i)) {
            if priority[i] > 0 || decayedUsage(items[i], now: ref) >= t.frecencyFloor { survivors.append(Int32(i)) }
        }
        let itemCap = max(0, t.maxItems)
        if survivors.count > itemCap {
            let keep = Int(Double(itemCap) * target)
            survivors.sort {
                let a = priority[Int($0)], b = priority[Int($1)]
                if a != b { return a > b }
                return decayedUsage(items[Int($0)], now: ref) > decayedUsage(items[Int($1)], now: ref)
            }
            survivors.removeSubrange(min(keep, survivors.count)...)
            survivors.sort()
        }

        // 3. Renumber.
        var map = [Int32](repeating: -1, count: items.count)
        var newItems: [ItemRecord] = []
        newItems.reserveCapacity(survivors.count)
        for old in survivors {
            map[Int(old)] = Int32(newItems.count)
            newItems.append(items[Int(old)])
        }
        var newQueries: [QueryRecord] = []
        newQueries.reserveCapacity(kept.count)
        for var rec in kept {
            rec.picks = rec.picks.compactMap { p in
                let m = map[Int(p.item)]
                return m < 0 ? nil : PickStat(item: m, count: p.count, lastUsed: p.lastUsed)
            }
            rec.owner = rec.owner < 0 ? -1 : map[Int(rec.owner)]
            let last = rec.lastPicked < 0 ? -1 : map[Int(rec.lastPicked)]
            if last < 0 { rec.run = 0 }
            rec.lastPicked = last
            if rec.picks.isEmpty { continue }
            newQueries.append(rec)
        }
        items = newItems
        queries = newQueries
        rebuildIndexes()
    }

    // MARK: Hot path

    /// Gathers the queries whose picks apply to `key` into `contrib`: the
    /// exact query (factor 1, always kept) and up to `neighbourCap` of its
    /// prefixes and extensions within `distance` characters (factor carry^d).
    /// Every neighbour the bounded walk reaches is considered; when there are
    /// more than the cap, the nearest are kept, then the strongest habits,
    /// then the most recently used, so the cap never depends on trie order.
    /// Returns the exact query's override owner, or -1.
    ///
    /// Cost: one pass over the key bytes, at most `maxBFSNodes` trie nodes
    /// (256 by default), one look at each reached neighbour's picks (<= 8),
    /// and, only when over the cap, a bounded insertion of O(n x cap)
    /// compares. No allocation (scratch capacity is reserved for the budget).
    mutating func collectContributions(_ key: UnsafeBufferPointer<UInt8>) -> Int32 {
        contrib.removeAll(keepingCapacity: true)
        guard !key.isEmpty, key.count <= tuning.maxQueryBytes, !queries.isEmpty else { return -1 }
        let maxD = Int32(tuning.distance)
        let carry = tuning.carry
        let cap = tuning.neighbourCap

        var length: Int32 = 0  // in Unicode scalars
        for b in key where (b & 0xC0) != 0x80 { length += 1 }

        // Exact match and prefixes, in one walk. Slot 0 is reserved for the
        // exact query; neighbours follow.
        contrib.append(Contribution(query: -1, factor: 1, strength: 0, lastUsed: 0))
        var node: Int32 = 0
        var scalars: Int32 = 0
        var matched = true
        for b in key {
            if (b & 0xC0) != 0x80 {
                if node != 0 {
                    let q = trie[Int(node)].query
                    let d = length - scalars
                    if q >= 0, d <= maxD { appendNeighbour(q, factor: pow(carry, Double(d))) }
                }
                scalars += 1
            }
            node = child(of: node, byte: b)
            if node < 0 { matched = false; break }
        }
        var owner: Int32 = -1
        if matched {
            let exact = trie[Int(node)].query
            if exact >= 0 {
                contrib[0].query = exact
                owner = queries[Int(exact)].owner
            }
            // Extensions, breadth first.
            if maxD > 0, cap > 0 {
                bfs.removeAll(keepingCapacity: true)
                bfs.append(BFSEntry(node: node, depth: 0))
                var head = 0
                let nodeBudget = maxBFSNodes
                outer: while head < bfs.count {
                    let entry = bfs[head]
                    head += 1
                    var c = trie[Int(entry.node)].firstChild
                    while c >= 0 {
                        let n = trie[Int(c)]
                        let d = (n.byte & 0xC0) != 0x80 ? entry.depth + 1 : entry.depth
                        if d <= maxD {
                            if n.query >= 0 { appendNeighbour(n.query, factor: pow(carry, Double(d))) }
                            if bfs.count >= nodeBudget { break outer }
                            bfs.append(BFSEntry(node: c, depth: d))
                        }
                        c = n.next
                    }
                }
            }
        }
        let hasExact = contrib[0].query >= 0
        if !hasExact { contrib.removeFirst() }  // shifts at most the budget, no allocation
        selectNeighbours(from: hasExact ? 1 : 0, cap: cap)
        return owner
    }

    @inline(__always)
    private mutating func appendNeighbour(_ q: Int32, factor: Double) {
        var strength: Int32 = 0
        for p in queries[Int(q)].picks where p.count > strength { strength = p.count }
        contrib.append(Contribution(query: q, factor: factor, strength: strength, lastUsed: queries[Int(q)].lastUsed))
    }

    /// Keeps the best `cap` neighbours in `contrib[from...]` (see `ranksBefore`),
    /// in place: a bounded insertion sort into the first `cap` slots.
    private mutating func selectNeighbours(from start: Int, cap: Int) {
        let n = contrib.count - start
        guard n > cap else { return }
        contrib.withUnsafeMutableBufferPointer { buf in
            var kept = 0  // buf[start ..< start + kept] is sorted best first
            for i in start..<buf.count {
                let x = buf[i]
                if kept == cap {
                    if cap == 0 || !ranksBefore(x, buf[start + cap - 1]) { continue }
                    kept -= 1  // the worst kept one is dropped
                }
                var j = start + kept
                while j > start, ranksBefore(x, buf[j - 1]) {
                    buf[j] = buf[j - 1]
                    j -= 1
                }
                buf[j] = x
                kept += 1
            }
        }
        contrib.removeSubrange((start + cap)...)
    }

    /// Re-scores and re-orders `candidates` in place. See `LearningStore.adjust`.
    mutating func adjust(key: UnsafeBufferPointer<UInt8>, candidates: inout [Candidate], now: Double) {
        guard !candidates.isEmpty else { return }
        let owner = collectContributions(key)
        let unit = tuning.unit
        let pickMax = tuning.pickMax * unit
        let usageMax = tuning.usageMax * unit
        let saturation = tuning.usageSaturation
        let useNow = now.isFinite ? now : 0

        candidates.withUnsafeMutableBufferPointer { buf in
            var overrideAt = -1
            var bestOther = -Double.infinity
            for i in 0..<buf.count {
                let idx = itemIndex[ItemKey(buf[i].id)] ?? -1
                var learned = 0.0
                var usage = 0.0
                if idx >= 0 {
                    let s = decayedUsage(items[Int(idx)], now: useNow)
                    usage = usageMax * s / (s + saturation)
                    for k in 0..<contrib.count {
                        let cq = contrib[k]
                        for p in queries[Int(cq.query)].picks where p.item == idx {
                            learned = max(learned, pickMax * (1 - exp2(-Double(p.count))) * cq.factor)
                            break
                        }
                    }
                }
                let text = buf[i].textScore
                let score = text.isNaN ? -Double.infinity : text + learned + usage
                buf[i].learnedBoost = learned
                buf[i].usageBonus = usage
                buf[i].score = score
                if idx >= 0, idx == owner, overrideAt < 0 {
                    overrideAt = i
                    buf[i].isOverride = true
                } else {
                    buf[i].isOverride = false
                    bestOther = max(bestOther, score)
                }
            }
            if overrideAt >= 0, bestOther.isFinite {
                buf[overrideAt].score = max(buf[overrideAt].score, bestOther + unit)
            }
            sortCandidates(buf)
        }
    }
}

/// Final order: the override first, then score (high first; NaN text scores
/// were mapped to -infinity), then kind (lower rawValue first), then the
/// incoming order (the sort is stable).
@inline(__always)
func precedes(_ a: Candidate, _ b: Candidate) -> Bool {
    if a.isOverride != b.isOverride { return a.isOverride }
    if a.score != b.score { return a.score > b.score }
    return a.kind.rawValue < b.kind.rawValue
}

/// Stable, allocation-free insertion sort for the engine's top-K (K <= 64:
/// at most ~K^2/4 compares on random input, ~600 for K = 50). Larger arrays
/// use the standard library's stable sort, which may allocate a buffer.
func sortCandidates(_ buf: UnsafeMutableBufferPointer<Candidate>) {
    let n = buf.count
    guard n > 1 else { return }
    if n > 64 {
        // Stable via the incoming position as a final key.
        var indexed = buf.enumerated().map { ($0.offset, $0.element) }
        indexed.sort { precedes($0.1, $1.1) || (!precedes($1.1, $0.1) && $0.0 < $1.0) }
        for (i, e) in indexed.enumerated() { buf[i] = e.1 }
        return
    }
    for i in 1..<n {
        if !precedes(buf[i], buf[i - 1]) { continue }
        let x = buf[i]
        var j = i
        while j > 0, precedes(x, buf[j - 1]) {
            buf[j] = buf[j - 1]
            j -= 1
        }
        buf[j] = x
    }
}
