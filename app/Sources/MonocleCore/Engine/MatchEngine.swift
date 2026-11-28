// Matching engine: flat contiguous name arena + 64-bit character-presence
// prefilter + best-alignment scorer + bounded top-K heap. Ported from
// bench/swift/Sources/qbench/CoreSafe.swift (the bounds-checked Span flavour);
// the definition is bench/BENCH.md. Differences from the benchmark:
//   - K is 50 and the greedy variant is gone;
//   - the scoring constants come from a ScoringConfig (bench constants reproduce
//     the benchmark exactly; see ReferenceScorer and the tests);
//   - entries have their own start/length instead of cumulative offsets, so a
//     slot can be removed, renamed or reused without moving the others.

public struct Hit: Equatable, Sendable {
    /// The slot id `build`/`add` handed out. Stable until the slot is removed.
    public var id: Int
    public var score: Int32
    public init(id: Int, score: Int32) { self.id = id; self.score = score }
}

/// The narrow engine interface of SPEC section 8.3: build, update, query into
/// a caller buffer. Providers talk to this, so the index or its language can
/// change behind it.
public protocol NameIndex {
    /// Replaces everything. Entry ids are 0..<names.count.
    mutating func build(names: [String])
    /// Adds one name and returns its id (a previously removed id may be reused).
    mutating func add(_ name: String) -> Int
    mutating func remove(_ id: Int)
    /// Changes the name of a live entry; the id stays.
    mutating func rename(_ id: Int, to name: String)
    /// Fills `out` with at most `MatchEngine.topK` hits, best first, and returns
    /// how many entries matched. An empty query matches nothing.
    mutating func query(_ text: String, into out: inout [Hit]) -> Int
    /// Live entries.
    var count: Int { get }
}

private let ROWLEN = 258
private let NEG: Int32 = -(1 << 28)
private let NOMATCH = Int32.min
private let TOPK = 50

/// Bigger key = better: score descending, name length ascending, id ascending.
@inline(__always)
private func packKey(_ score: Int32, _ len: Int, _ id: Int) -> UInt64 {
    (UInt64(truncatingIfNeeded: Int(score) &+ (1 << 20)) << 40)
        | (UInt64(truncatingIfNeeded: 255 &- len) << 32)
        | UInt64(truncatingIfNeeded: 0xFFFF_FFFF &- id)
}

@inline(__always)
private func unpackKey(_ k: UInt64) -> Hit {
    Hit(id: Int(0xFFFF_FFFF &- UInt32(truncatingIfNeeded: k)),
        score: Int32(truncatingIfNeeded: Int(k >> 40) &- (1 << 20)))
}

@inline(__always)
private func charMask(_ c: UInt8) -> UInt64 {
    if c >= 97 && c <= 122 { return 1 << UInt64(c - 97) }
    if c >= 48 && c <= 57 { return 1 << UInt64(26 + c - 48) }
    return 1 << 36
}

@inline(__always)
private func siftDown(_ h: inout MutableSpan<UInt64>, _ n: Int, _ key: UInt64) {
    var i = 0
    while true {
        var c = 2 &* i &+ 1
        if c >= n { break }
        if c &+ 1 < n && h[c &+ 1] < h[c] { c &+= 1 }
        let cv = h[c]
        if cv >= key { break }
        h[i] = cv
        i = c
    }
    h[i] = key
}

/// Bounded min-heap of packed keys (bigger key = better match).
@inline(__always)
private func heapPush(_ h: inout MutableSpan<UInt64>, _ n: inout Int, _ key: UInt64) {
    if n < TOPK {
        var i = n
        n &+= 1
        while i > 0 {
            let par = (i &- 1) >> 1
            let pv = h[par]
            if pv <= key { break }
            h[i] = pv
            i = par
        }
        h[i] = key
    } else if key > h[0] {
        siftDown(&h, TOPK, key)
    }
}

/// The scoring constants as the hot loop wants them.
private struct Consts {
    var base: Int32
    var mult: Int32
    var cons: Int32
    var gapOpen: Int32
    var gapExtend: Int32
    var maxInner: UInt8
}

/// Scores one name (arena range s..<e). Returns NOMATCH if the query is not a subsequence.
@inline(__always)
private func scoreOne(
    k: Consts,
    lower: Span<UInt8>, bonus: Span<UInt8>, s: Int, e: Int,
    q: Span<UInt8>, m: Int, q0: UInt8, qLast: UInt8,
    rows: inout MutableSpan<Int32>, firsts: inout MutableSpan<Int>
) -> Int32 {
    // Leftmost alignment: subsequence test and per-row left bounds.
    var p = s
    while p < e && lower[p] != q0 { p &+= 1 }
    if p >= e { return NOMATCH }
    let firstBonus = bonus[p]
    var lastP = p
    firsts[0] = p
    p &+= 1
    var j = 1
    while j < m {
        let qc = q[j]
        while p < e && lower[p] != qc { p &+= 1 }
        if p >= e { return NOMATCH }
        firsts[j] = p
        lastP = p
        p &+= 1
        j &+= 1
    }

    if m == 1 {
        // score = max over matching positions of base + bonus * mult. A later
        // position is never the name start, so its bonus is at most `maxInner`:
        // once the best bonus seen reaches that, nothing further can beat it.
        var best = firstBonus
        var x = lastP &+ 1
        while best < k.maxInner && x < e {
            if lower[x] == q0 && bonus[x] > best { best = bonus[x] }
            x &+= 1
        }
        return k.base &+ Int32(best) &* k.mult
    }
    // The rightmost occurrence of the last query char bounds every row on the right;
    // the leftmost alignment (firsts) bounds each row on the left.
    var hiEnd = e &- 1
    while lower[hiEnd] != qLast { hiEnd &-= 1 }
    // rows: two rows of ROWLEN; the cell for arena position x is base + x.
    var prevB = 1 &- s
    var curB = ROWLEN &+ 1 &- s
    var lo = firsts[0]
    var hi = hiEnd &- (m &- 1)
    rows[prevB &+ lo &- 1] = NEG
    var x = lo
    while x <= hi {
        rows[prevB &+ x] = lower[x] == q0 ? k.base &+ Int32(bonus[x]) &* k.mult : NEG
        x &+= 1
    }
    var bs = NEG
    j = 1
    while j < m {
        let qc = q[j]
        let plo = lo
        lo = firsts[j]
        hi &+= 1
        var E = NEG
        x = plo &+ 2
        while x < lo {
            E = max(E &- k.gapExtend, rows[prevB &+ x &- 2] &- k.gapOpen)
            x &+= 1
        }
        rows[curB &+ lo &- 1] = NEG
        x = lo
        if j == m &- 1 {
            while x <= hi {
                E = max(E &- k.gapExtend, rows[prevB &+ x &- 2] &- k.gapOpen)
                let t = max(rows[prevB &+ x &- 1] &+ k.cons, E)
                let v = lower[x] == qc ? k.base &+ Int32(bonus[x]) &+ t : NEG
                if v > bs { bs = v }
                x &+= 1
            }
        } else {
            while x <= hi {
                E = max(E &- k.gapExtend, rows[prevB &+ x &- 2] &- k.gapOpen)
                let t = max(rows[prevB &+ x &- 1] &+ k.cons, E)
                rows[curB &+ x] = lower[x] == qc ? k.base &+ Int32(bonus[x]) &+ t : NEG
                x &+= 1
            }
        }
        let tb = prevB; prevB = curB; curB = tb
        j &+= 1
    }
    return bs
}

/// One full query: prefilter + score + top-K selection + final ordering.
/// Returns (match count, kept entries); h[0..<kept] is in final order.
/// A removed slot has mask 0, so the prefilter skips it for any non-empty query.
private func scan(
    k: Consts, slots: Int,
    lower: Span<UInt8>, bonus: Span<UInt8>, starts: Span<UInt32>, lens: Span<UInt8>, masks: Span<UInt64>,
    q: Span<UInt8>, m: Int, qmask: UInt64,
    h: inout MutableSpan<UInt64>, rows: inout MutableSpan<Int32>, firsts: inout MutableSpan<Int>
) -> (Int, Int) {
    var matches = 0
    var hn = 0
    let q0 = q[0]
    let qLast = q[m &- 1]
    var id = 0
    while id < slots {
        let cur = id
        id &+= 1
        if (masks[cur] & qmask) != qmask { continue }
        let s = Int(starts[cur])
        let e = s &+ Int(lens[cur])
        let score = scoreOne(k: k, lower: lower, bonus: bonus, s: s, e: e, q: q, m: m,
                             q0: q0, qLast: qLast, rows: &rows, firsts: &firsts)
        if score == NOMATCH { continue }
        matches &+= 1
        heapPush(&h, &hn, packKey(score, e &- s, cur))
    }
    // Final ordering: pop mins to the back -> descending keys.
    var end = hn &- 1
    while end > 0 {
        let lastV = h[end]
        h[end] = h[0]
        siftDown(&h, end, lastV)
        end &-= 1
    }
    return (matches, hn)
}

/// Array-to-span adapter: the stored arrays are borrowed as spans for one scan.
private func scanArrays(
    k: Consts, slots: Int, lower: [UInt8], bonus: [UInt8], starts: [UInt32], lens: [UInt8], masks: [UInt64],
    q: [UInt8], m: Int, qmask: UInt64,
    heap: inout [UInt64], rows: inout [Int32], firsts: inout [Int]
) -> (Int, Int) {
    var h = heap.mutableSpan
    var r = rows.mutableSpan
    var f = firsts.mutableSpan
    return scan(k: k, slots: slots, lower: lower.span, bonus: bonus.span, starts: starts.span, lens: lens.span,
                masks: masks.span, q: q.span, m: m, qmask: qmask, h: &h, rows: &r, firsts: &f)
}

public struct MatchEngine: NameIndex, Sendable {
    public static let topK = TOPK
    /// Longer names are clamped to this many bytes for matching.
    public static let maxNameBytes = 255
    /// Longer queries are clamped.
    public static let maxQueryBytes = 64

    public let config: ScoringConfig
    public private(set) var count = 0
    /// Slots handed out so far, live or removed.
    public var slotCount: Int { masks.count }
    /// Arena bytes that belong to removed or renamed entries.
    public private(set) var wastedBytes = 0

    private let consts: Consts
    private var lower: [UInt8] = []
    private var bonus: [UInt8] = []
    private var starts: [UInt32] = []
    private var lens: [UInt8] = []
    private var masks: [UInt64] = []
    private var live: [Bool] = []
    private var freeSlots: [Int] = []
    // Scratch, reused across queries so the keystroke path does not allocate.
    private var heap = [UInt64](repeating: 0, count: TOPK)
    private var rows = [Int32](repeating: 0, count: 2 * ROWLEN)
    private var firsts = [Int](repeating: 0, count: MatchEngine.maxQueryBytes)
    private var qbuf: [UInt8] = []

    public init(config: ScoringConfig) {
        self.config = config
        consts = Consts(base: config.matchBase, mult: config.firstCharMultiplier, cons: config.consecutive,
                        gapOpen: config.gapOpen, gapExtend: config.gapExtend, maxInner: config.maxInnerBonus)
        qbuf.reserveCapacity(Self.maxQueryBytes)
    }

    public init(config: ScoringConfig, names: [String]) {
        self.init(config: config)
        build(names: names)
    }

    // MARK: Build and incremental updates

    public mutating func build(names: [String]) {
        lower.removeAll(keepingCapacity: true)
        bonus.removeAll(keepingCapacity: true)
        starts.removeAll(keepingCapacity: true)
        lens.removeAll(keepingCapacity: true)
        masks.removeAll(keepingCapacity: true)
        live.removeAll(keepingCapacity: true)
        freeSlots.removeAll()
        wastedBytes = 0
        count = 0
        starts.reserveCapacity(names.count)
        lens.reserveCapacity(names.count)
        masks.reserveCapacity(names.count)
        live.reserveCapacity(names.count)
        for name in names { _ = appendSlot(name) }
    }

    /// Appends the bytes of `name` to the arena and returns (start, length, mask).
    private mutating func appendBytes(_ name: String) -> (UInt32, UInt8, UInt64) {
        let start = lower.count
        var prev: UInt8 = 0
        var mask: UInt64 = 0
        var n = 0
        for c in name.utf8 {
            if n == Self.maxNameBytes { break }
            let lc = (c >= 65 && c <= 90) ? c + 32 : c
            lower.append(lc)
            mask |= charMask(lc)
            bonus.append(config.bonus(index: n, previous: prev, current: c))
            prev = c
            n += 1
        }
        precondition(lower.count <= Int(UInt32.max), "name arena exceeds 4 GB")
        return (UInt32(start), UInt8(n), mask)
    }

    private mutating func appendSlot(_ name: String) -> Int {
        let (s, l, m) = appendBytes(name)
        starts.append(s)
        lens.append(l)
        masks.append(m)
        live.append(true)
        count += 1
        return masks.count - 1
    }

    public mutating func add(_ name: String) -> Int {
        guard let slot = freeSlots.popLast() else { return appendSlot(name) }
        let (s, l, m) = appendBytes(name)
        starts[slot] = s
        lens[slot] = l
        masks[slot] = m
        live[slot] = true
        count += 1
        return slot
    }

    public mutating func remove(_ id: Int) {
        guard live.indices.contains(id), live[id] else { return }
        wastedBytes += Int(lens[id])
        live[id] = false
        masks[id] = 0  // the prefilter now rejects it for every query
        lens[id] = 0
        freeSlots.append(id)
        count -= 1
        compactIfWorthIt()
    }

    public mutating func rename(_ id: Int, to name: String) {
        guard live.indices.contains(id), live[id] else { return }
        wastedBytes += Int(lens[id])
        let (s, l, m) = appendBytes(name)
        starts[id] = s
        lens[id] = l
        masks[id] = m
        compactIfWorthIt()
    }

    public func isLive(_ id: Int) -> Bool { live.indices.contains(id) && live[id] }

    private mutating func compactIfWorthIt() {
        if wastedBytes > 4096 && wastedBytes > lower.count / 2 { compact() }
    }

    /// Rewrites the arena without the bytes of removed and renamed entries. Ids do not change.
    public mutating func compact() {
        var newLower: [UInt8] = []
        var newBonus: [UInt8] = []
        newLower.reserveCapacity(lower.count - wastedBytes)
        newBonus.reserveCapacity(lower.count - wastedBytes)
        for id in masks.indices where live[id] {
            let s = Int(starts[id]), e = s + Int(lens[id])
            starts[id] = UInt32(newLower.count)
            newLower.append(contentsOf: lower[s..<e])
            newBonus.append(contentsOf: bonus[s..<e])
        }
        lower = newLower
        bonus = newBonus
        wastedBytes = 0
    }

    // MARK: Query

    /// Lowercases ASCII and clamps; returns the query length in bytes and its mask.
    private mutating func loadQuery(_ text: String) -> (m: Int, mask: UInt64) {
        qbuf.removeAll(keepingCapacity: true)
        var mask: UInt64 = 0
        for b in text.utf8 {
            if qbuf.count == Self.maxQueryBytes { break }
            let c = (b >= 65 && b <= 90) ? b + 32 : b
            qbuf.append(c)
            mask |= charMask(c)
        }
        return (qbuf.count, mask)
    }

    public mutating func query(_ text: String, into out: inout [Hit]) -> Int {
        out.removeAll(keepingCapacity: true)
        let (m, qmask) = loadQuery(text)
        if m == 0 || masks.isEmpty { return 0 }
        let (matches, kept) = scanArrays(k: consts, slots: masks.count, lower: lower, bonus: bonus, starts: starts,
                                         lens: lens, masks: masks, q: qbuf, m: m, qmask: qmask,
                                         heap: &heap, rows: &rows, firsts: &firsts)
        for i in 0..<kept { out.append(unpackKey(heap[i])) }
        return matches
    }
}
