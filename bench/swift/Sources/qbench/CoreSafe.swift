// Hot path, "swift-safe" flavour: Span / MutableSpan with normal bounds checks.
// CoreUnsafe.swift is GENERATED from this file by gen_unsafe.sh (only the two
// typealiases and the _SAFE suffix change), so both impls run the same algorithm.
import Darwin

typealias RO_SAFE<T> = Span<T>
typealias RW_SAFE<T> = MutableSpan<T>

@inline(__always)
fileprivate func siftDown(_ h: inout RW_SAFE<UInt64>, _ n: Int, _ key: UInt64) {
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
fileprivate func heapPush(_ h: inout RW_SAFE<UInt64>, _ n: inout Int, _ key: UInt64) {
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
fileprivate func scoreOne(
    best: Bool,
    lower: RO_SAFE<UInt8>, bonus: RO_SAFE<UInt8>, s: Int, e: Int,
    q: RO_SAFE<UInt8>, qs: Int, m: Int, q0: UInt8, qLast: UInt8,
    rows: inout RW_SAFE<Int32>, firsts: inout RW_SAFE<Int>
) -> Int32 {
    // Leftmost (greedy) alignment: subsequence test, greedy score, row starts.
    var p = s
    while p < e && lower[p] != q0 { p &+= 1 }
    if p >= e { return NOMATCH }
    var score = 16 &+ Int32(bonus[p])
    var lastP = p
    if best { firsts[0] = p }
    p &+= 1
    var j = 1
    while j < m {
        let qc = q[qs &+ j]
        while p < e && lower[p] != qc { p &+= 1 }
        if p >= e { return NOMATCH }
        if best {
            firsts[j] = p
        } else {
            let gap = Int32(truncatingIfNeeded: p &- lastP &- 1)
            score &+= 16 &+ Int32(bonus[p]) &+ (gap == 0 ? 6 : -(2 &+ gap))
        }
        lastP = p
        p &+= 1
        j &+= 1
    }
    if !best { return score }

    if m == 1 {
        // score = max over matching positions of 16 + bonus
        // Only position 0 has bonus 10; later positions top out at 8, so stop at 16+8.
        var k = lastP &+ 1
        if score >= 24 { return score }
        while k < e {
            let v = 16 &+ Int32(bonus[k])
            if lower[k] == q0 && v > score { score = v }
            k &+= 1
        }
        return score
    }
    // Rightmost occurrence of the last query char bounds every row on the right;
    // the leftmost alignment (firsts) bounds each row on the left.
    var hiEnd = e &- 1
    while lower[hiEnd] != qLast { hiEnd &-= 1 }
    // rows: two rows of ROWLEN; the cell for blob position x is base + x, base = rowStart + 1 - s
    var prevB = 1 &- s
    var curB = ROWLEN &+ 1 &- s
    // Row 0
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
        let qc = q[qs &+ j]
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

/// One full query: scan + score + top-K selection + final ordering.
/// Returns (match count, number of kept entries); h[0..<kept] is in final order.
@inline(__always)
fileprivate func scanCore(
    useMask: Bool, best: Bool,
    count: Int,
    lower: RO_SAFE<UInt8>, bonus: RO_SAFE<UInt8>, offsets: RO_SAFE<UInt32>, masks: RO_SAFE<UInt64>,
    q: RO_SAFE<UInt8>, qs: Int, m: Int, qmask: UInt64,
    h: inout RW_SAFE<UInt64>, rows: inout RW_SAFE<Int32>, firsts: inout RW_SAFE<Int>
) -> (Int, Int) {
    var matches = 0
    var hn = 0
    if m == 0 { return (0, 0) }
    let q0 = q[qs]
    let qLast = q[qs &+ m &- 1]
    var e = Int(offsets[0])
    var id = 0
    while id < count {
        let s = e
        e = Int(offsets[id &+ 1])
        let cur = id
        id &+= 1
        if useMask && (masks[cur] & qmask) != qmask { continue }
        let score = scoreOne(best: best, lower: lower, bonus: bonus, s: s, e: e,
                             q: q, qs: qs, m: m, q0: q0, qLast: qLast, rows: &rows, firsts: &firsts)
        if score == NOMATCH { continue }
        matches &+= 1
        heapPush(&h, &hn, packKey(score, e &- s, cur))
    }
    // Final ordering (inside the timed region): pop mins to the back -> descending keys.
    var end = hn &- 1
    while end > 0 {
        let lastV = h[end]
        h[end] = h[0]
        siftDown(&h, end, lastV)
        end &-= 1
    }
    return (matches, hn)
}

/// Plain full-row DP, literal port of reference.py. Untimed oracle only.
fileprivate func plainBest(lower: RO_SAFE<UInt8>, bonus: RO_SAFE<UInt8>, s: Int, e: Int,
                           q: RO_SAFE<UInt8>, qs: Int, m: Int) -> Int32 {
    let n = e - s
    var prev = [Int32](repeating: NEG, count: n)
    for j in 0..<m {
        let qc = q[qs + j]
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
    return prev.max() ?? NEG
}

@inline(never)
fileprivate func run(
    variant: Int, count: Int,
    lower: RO_SAFE<UInt8>, bonus: RO_SAFE<UInt8>, offsets: RO_SAFE<UInt32>, masks: RO_SAFE<UInt64>,
    q: RO_SAFE<UInt8>, qs: Int, m: Int, qmask: UInt64,
    h: inout RW_SAFE<UInt64>, rows: inout RW_SAFE<Int32>, firsts: inout RW_SAFE<Int>
) -> (Int, Int) {
    switch variant {
    case 0: return scanCore(useMask: true, best: true, count: count, lower: lower, bonus: bonus, offsets: offsets, masks: masks, q: q, qs: qs, m: m, qmask: qmask, h: &h, rows: &rows, firsts: &firsts)
    case 1: return scanCore(useMask: false, best: true, count: count, lower: lower, bonus: bonus, offsets: offsets, masks: masks, q: q, qs: qs, m: m, qmask: qmask, h: &h, rows: &rows, firsts: &firsts)
    case 2: return scanCore(useMask: true, best: false, count: count, lower: lower, bonus: bonus, offsets: offsets, masks: masks, q: q, qs: qs, m: m, qmask: qmask, h: &h, rows: &rows, firsts: &firsts)
    default: return scanCore(useMask: false, best: false, count: count, lower: lower, bonus: bonus, offsets: offsets, masks: masks, q: q, qs: qs, m: m, qmask: qmask, h: &h, rows: &rows, firsts: &firsts)
    }
}

fileprivate func checksum(_ h: inout RW_SAFE<UInt64>, _ n: Int, _ matches: Int) -> UInt64 {
    var x: UInt64 = 0xcbf2_9ce4_8422_2325
    func u32(_ v: UInt32, _ x: inout UInt64) {
        var v = v
        for _ in 0..<4 { x = (x ^ UInt64(v & 0xff)) &* 0x100_0000_01b3; v >>= 8 }
    }
    u32(UInt32(matches), &x)
    for i in 0..<n {
        let (id, score) = unpackKey(h[i])
        u32(id, &x)
        u32(UInt32(bitPattern: score), &x)
    }
    return x
}

/// Untimed oracle: compares the trimmed scorer with the plain DP for EVERY name
/// (not just the top-K) and the greedy scorer's match set. Prints counts only.
func verify_SAFE(
    count: Int,
    lower: RO_SAFE<UInt8>, bonus: RO_SAFE<UInt8>, offsets: RO_SAFE<UInt32>,
    q: RO_SAFE<UInt8>, qoffs: [Int],
    rows: inout RW_SAFE<Int32>, firsts: inout RW_SAFE<Int>
) -> (checked: Int, mismatches: Int) {
    var checked = 0, bad = 0
    for qi in 0..<(qoffs.count - 1) {
        let qs = qoffs[qi], m = qoffs[qi + 1] - qoffs[qi]
        for id in 0..<count {
            let s = Int(offsets[id]), e = Int(offsets[id + 1])
            let a = scoreOne(best: true, lower: lower, bonus: bonus, s: s, e: e, q: q, qs: qs, m: m,
                             q0: q[qs], qLast: q[qs + m - 1], rows: &rows, firsts: &firsts)
            let g = scoreOne(best: false, lower: lower, bonus: bonus, s: s, e: e, q: q, qs: qs, m: m,
                             q0: q[qs], qLast: q[qs + m - 1], rows: &rows, firsts: &firsts)
            let p = plainBest(lower: lower, bonus: bonus, s: s, e: e, q: q, qs: qs, m: m)
            let want = p > NEG ? p : NOMATCH
            checked += 1
            if a != want || (g == NOMATCH) != (want == NOMATCH) || (g != NOMATCH && g > a) { bad += 1 }
        }
    }
    return (checked, bad)
}

/// Times every query x variant; appends one JSON line each to `out`.
func bench_SAFE(
    impl: String, corpus: String, count: Int, runs: Int,
    lower: RO_SAFE<UInt8>, bonus: RO_SAFE<UInt8>, offsets: RO_SAFE<UInt32>, masks: RO_SAFE<UInt64>,
    q: RO_SAFE<UInt8>, qoffs: [Int], qmasks: [UInt64], qstrs: [String],
    h: inout RW_SAFE<UInt64>, rows: inout RW_SAFE<Int32>, firsts: inout RW_SAFE<Int>
) {
    var times = [UInt64](repeating: 0, count: runs)
    for qi in 0..<qstrs.count {
        let qs = qoffs[qi], m = qoffs[qi + 1] - qoffs[qi]
        for variant in 0..<4 {
            var matches0 = 0
            var sum0: UInt64 = 0
            var stable = true
            for r in 0..<(WARMUP + runs) {
                let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                let (mc, n) = run(variant: variant, count: count, lower: lower, bonus: bonus,
                                  offsets: offsets, masks: masks, q: q, qs: qs, m: m,
                                  qmask: qmasks[qi], h: &h, rows: &rows, firsts: &firsts)
                let t1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                let cs = checksum(&h, n, mc)
                if r == 0 { matches0 = mc; sum0 = cs } else if cs != sum0 || mc != matches0 { stable = false }
                if r >= WARMUP { times[r - WARMUP] = t1 &- t0 }
            }
            emit(impl: impl, corpus: corpus, variant: VARIANTS[variant], query: qstrs[qi],
                 matches: matches0, checksum: sum0, stable: stable, times: times)
        }
    }
}
