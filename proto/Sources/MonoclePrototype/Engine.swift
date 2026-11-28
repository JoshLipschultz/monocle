// Matching engine: flat arena + 64-bit character-presence prefilter + best-alignment
// scorer + bounded top-K heap. Ported from bench/swift/Sources/qbench/CoreSafe.swift
// (the bounds-checked Span flavour); the definition is bench/BENCH.md. Only the
// greedy variant and the benchmark harness were dropped, and K is 10 instead of 50.

struct Hit: Equatable, Sendable {
    var id: Int
    var score: Int32
}

private let ROWLEN = 258
private let NEG: Int32 = -(1 << 28)
private let NOMATCH = Int32.min
private let TOPK = 10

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

/// 0 upper, 1 lower (and every byte >= 0x80), 2 digit, 3 delimiter.
@inline(__always)
private func charClass(_ c: UInt8) -> Int {
    if c >= 65 && c <= 90 { return 0 }
    if (c >= 97 && c <= 122) || c >= 128 { return 1 }
    if c >= 48 && c <= 57 { return 2 }
    return 3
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

/// Scores one name (blob range s..<e). Returns NOMATCH if the query is not a subsequence.
@inline(__always)
private func scoreOne(
    lower: Span<UInt8>, bonus: Span<UInt8>, s: Int, e: Int,
    q: Span<UInt8>, m: Int, q0: UInt8, qLast: UInt8,
    rows: inout MutableSpan<Int32>, firsts: inout MutableSpan<Int>
) -> Int32 {
    // Leftmost alignment: subsequence test and per-row left bounds.
    var p = s
    while p < e && lower[p] != q0 { p &+= 1 }
    if p >= e { return NOMATCH }
    var score = 16 &+ Int32(bonus[p])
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
        // score = max over matching positions of 16 + bonus. Only position 0 has
        // bonus 10; later positions top out at 8, so stop at 16 + 8.
        var k = lastP &+ 1
        if score >= 24 { return score }
        while k < e {
            let v = 16 &+ Int32(bonus[k])
            if lower[k] == q0 && v > score { score = v }
            k &+= 1
        }
        return score
    }
    // The rightmost occurrence of the last query char bounds every row on the right;
    // the leftmost alignment (firsts) bounds each row on the left.
    var hiEnd = e &- 1
    while lower[hiEnd] != qLast { hiEnd &-= 1 }
    // rows: two rows of ROWLEN; the cell for blob position x is base + x.
    var prevB = 1 &- s
    var curB = ROWLEN &+ 1 &- s
    var lo = firsts[0]
    var hi = hiEnd &- (m &- 1)
    rows[prevB &+ lo &- 1] = NEG
    var x = lo
    while x <= hi {
        rows[prevB &+ x] = lower[x] == q0 ? 16 &+ Int32(bonus[x]) : NEG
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
            E = max(E &- 1, rows[prevB &+ x &- 2] &- 3)
            x &+= 1
        }
        rows[curB &+ lo &- 1] = NEG
        x = lo
        if j == m &- 1 {
            while x <= hi {
                E = max(E &- 1, rows[prevB &+ x &- 2] &- 3)
                let t = max(rows[prevB &+ x &- 1] &+ 6, E)
                let v = lower[x] == qc ? 16 &+ Int32(bonus[x]) &+ t : NEG
                if v > bs { bs = v }
                x &+= 1
            }
        } else {
            while x <= hi {
                E = max(E &- 1, rows[prevB &+ x &- 2] &- 3)
                let t = max(rows[prevB &+ x &- 1] &+ 6, E)
                rows[curB &+ x] = lower[x] == qc ? 16 &+ Int32(bonus[x]) &+ t : NEG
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
private func scan(
    count: Int,
    lower: Span<UInt8>, bonus: Span<UInt8>, offsets: Span<UInt32>, masks: Span<UInt64>,
    q: Span<UInt8>, m: Int, qmask: UInt64,
    h: inout MutableSpan<UInt64>, rows: inout MutableSpan<Int32>, firsts: inout MutableSpan<Int>
) -> (Int, Int) {
    var matches = 0
    var hn = 0
    let q0 = q[0]
    let qLast = q[m &- 1]
    var e = Int(offsets[0])
    var id = 0
    while id < count {
        let s = e
        e = Int(offsets[id &+ 1])
        let cur = id
        id &+= 1
        if (masks[cur] & qmask) != qmask { continue }
        let score = scoreOne(lower: lower, bonus: bonus, s: s, e: e, q: q, m: m,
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
    count: Int, lower: [UInt8], bonus: [UInt8], offsets: [UInt32], masks: [UInt64],
    q: [UInt8], m: Int, qmask: UInt64,
    heap: inout [UInt64], rows: inout [Int32], firsts: inout [Int]
) -> (Int, Int) {
    var h = heap.mutableSpan
    var r = rows.mutableSpan
    var f = firsts.mutableSpan
    return scan(count: count, lower: lower.span, bonus: bonus.span, offsets: offsets.span, masks: masks.span,
                q: q.span, m: m, qmask: qmask, h: &h, rows: &r, firsts: &f)
}

/// The narrow engine interface of SPEC section 8.3: build, query-into-buffer.
struct MatchEngine {
    static let topK = TOPK
    static let maxNameBytes = 255
    static let maxQueryBytes = 64

    private(set) var count = 0
    private var lower: [UInt8] = []
    private var bonus: [UInt8] = []
    private var offsets: [UInt32] = [0]
    private var masks: [UInt64] = []
    // Scratch, reused across queries so the keystroke path does not allocate.
    private var heap = [UInt64](repeating: 0, count: TOPK)
    private var rows = [Int32](repeating: 0, count: 2 * ROWLEN)
    private var firsts = [Int](repeating: 0, count: 256)
    private var qbuf: [UInt8] = []

    /// Entry id = index into `names`. Names longer than 255 bytes are clamped for matching.
    init(names: [String]) {
        count = names.count
        masks.reserveCapacity(count)
        offsets.reserveCapacity(count + 1)
        qbuf.reserveCapacity(Self.maxQueryBytes)
        for name in names {
            var prev: UInt8 = 0
            var mk: UInt64 = 0
            var n = 0
            for c in name.utf8 {
                if n == Self.maxNameBytes { break }
                let lc = (c >= 65 && c <= 90) ? c + 32 : c
                lower.append(lc)
                mk |= charMask(lc)
                if n == 0 {
                    bonus.append(10)
                } else {
                    let a = charClass(prev), b = charClass(c)
                    bonus.append((a == 3 && b != 3) ? 8 : (a == 1 && b == 0) ? 7 : (a != 2 && b == 2) ? 6 : 0)
                }
                prev = c
                n += 1
            }
            masks.append(mk)
            offsets.append(UInt32(lower.count))
        }
    }

    /// Lowercases ASCII and clamps; returns the query length in bytes.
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

    /// Synchronous query. Fills `out` with at most `topK` hits in final order and
    /// returns the number of matching entries. An empty query returns the first
    /// `topK` ids (the caller keeps entries sorted alphabetically).
    mutating func query(_ text: String, into out: inout [Hit]) -> Int {
        out.removeAll(keepingCapacity: true)
        let (m, qmask) = loadQuery(text)
        if m == 0 {
            for i in 0..<min(count, TOPK) { out.append(Hit(id: i, score: 0)) }
            return count
        }
        let (matches, kept) = scanArrays(count: count, lower: lower, bonus: bonus, offsets: offsets, masks: masks,
                                         q: qbuf, m: m, qmask: qmask, heap: &heap, rows: &rows, firsts: &firsts)
        for i in 0..<kept { out.append(unpackKey(heap[i])) }
        return matches
    }

    /// Untimed oracle: plain full-row DP (literal port of bench/reference.py via
    /// CoreSafe.plainBest) over every entry, no prefilter, full sort. Used by the
    /// self-test to cross-check `query`.
    mutating func oracle(_ text: String) -> (matches: Int, hits: [Hit]) {
        let (m, _) = loadQuery(text)
        if m == 0 { return (count, (0..<min(count, TOPK)).map { Hit(id: $0, score: 0) }) }
        var keys: [UInt64] = []
        for id in 0..<count {
            let s = Int(offsets[id]), e = Int(offsets[id + 1])
            let n = e - s
            var prev = [Int32](repeating: NEG, count: n)
            for j in 0..<m {
                let qc = qbuf[j]
                var cur = [Int32](repeating: NEG, count: n)
                if j == 0 {
                    for i in 0..<n where lower[s + i] == qc { cur[i] = 16 + Int32(bonus[s + i]) }
                } else {
                    var E = NEG
                    for i in 0..<n {
                        let e1 = E > NEG ? E - 1 : NEG
                        let e2 = (i >= 2 && prev[i - 2] > NEG) ? prev[i - 2] - 3 : NEG
                        E = max(e1, e2)
                        if lower[s + i] == qc {
                            let c = (i >= 1 && prev[i - 1] > NEG) ? prev[i - 1] + 6 : NEG
                            let t = max(c, E)
                            if t > NEG { cur[i] = 16 + Int32(bonus[s + i]) + t }
                        }
                    }
                }
                prev = cur
            }
            let best = prev.max() ?? NEG
            if best > NEG { keys.append(packKey(best, n, id)) }
        }
        keys.sort(by: >)
        return (keys.count, keys.prefix(TOPK).map(unpackKey))
    }
}
