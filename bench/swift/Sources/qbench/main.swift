import Darwin
import Foundation

let TOPK = 50
let ROWLEN = 258
let WARMUP = 3
let NEG: Int32 = -(1 << 28)
let NOMATCH: Int32 = Int32.min
let VARIANTS = ["best+mask", "best", "greedy+mask", "greedy"]

#if BUILD_OUNCHECKED
let BUILD_FLAGS = "swift build -c release (-O, WMO) + unsafeFlags -Ounchecked"
#elseif BUILD_NATIVE
let BUILD_FLAGS = "swift build -c release (-O, WMO) + unsafeFlags -Xcc -mcpu=native -Xllvm -mcpu=native"
#else
let BUILD_FLAGS = "swift build -c release (-O, WMO, no extra flags)"
#endif

/// Bigger key = better: score desc, length asc, id asc.
@inline(__always)
func packKey(_ score: Int32, _ len: Int, _ id: Int) -> UInt64 {
    (UInt64(truncatingIfNeeded: Int(score) &+ (1 << 20)) << 40)
        | (UInt64(truncatingIfNeeded: 255 &- len) << 32)
        | UInt64(truncatingIfNeeded: 0xFFFF_FFFF &- id)
}
@inline(__always)
func unpackKey(_ k: UInt64) -> (UInt32, Int32) {
    (0xFFFF_FFFF &- UInt32(truncatingIfNeeded: k), Int32(truncatingIfNeeded: Int(k >> 40) &- (1 << 20)))
}

func emit(impl: String, corpus: String, variant: String, query: String, matches: Int,
          checksum: UInt64, stable: Bool, times: [UInt64]) {
    let t = times.sorted()
    let n = t.count
    let med = n % 2 == 1 ? Double(t[n / 2]) : Double(t[n / 2 - 1] + t[n / 2]) / 2
    let p99 = t[max(0, Int((0.99 * Double(n)).rounded(.up)) - 1)]  // nearest-rank
    let cs = stable ? String(format: "%016llx", checksum) : "UNSTABLE"
    print(String(format: "{\"impl\":\"%@\",\"corpus\":\"%@\",\"variant\":\"%@\",\"query\":\"%@\",\"matches\":%d,\"checksum\":\"%@\",\"min_us\":%.3f,\"med_us\":%.3f,\"p99_us\":%.3f}",
                 impl, corpus, variant, query, matches, cs,
                 Double(t[0]) / 1000, med / 1000, Double(p99) / 1000))
}

func charMask(_ c: UInt8) -> UInt64 {
    if c >= 97 && c <= 122 { return 1 << UInt64(c - 97) }
    if c >= 48 && c <= 57 { return 1 << UInt64(26 + c - 48) }
    return 1 << 36
}
func cls(_ c: UInt8) -> Int {
    if c >= 65 && c <= 90 { return 0 }
    if (c >= 97 && c <= 122) || c >= 128 { return 1 }
    if c >= 48 && c <= 57 { return 2 }
    return 3
}

func mainBody() {
    let args = CommandLine.arguments
    guard args.count >= 4 else {
        FileHandle.standardError.write("usage: qbench <corpus.bin> <queries.txt> <corpus-name> [--verify]\n".data(using: .utf8)!)
        exit(2)
    }
    let verify = args.count > 4 && args[4] == "--verify"
    guard let data = FileManager.default.contents(atPath: args[1]),
          let qdata = FileManager.default.contents(atPath: args[2]) else { fatalError("cannot read inputs") }
    let raw = [UInt8](data)
    func u32(_ at: Int) -> UInt32 {
        UInt32(raw[at]) | UInt32(raw[at + 1]) << 8 | UInt32(raw[at + 2]) << 16 | UInt32(raw[at + 3]) << 24
    }
    let count = Int(u32(0))
    var offsets = [UInt32](repeating: 0, count: count + 1)
    for i in 0...count { offsets[i] = u32(4 + 4 * i) }
    let base = 4 + 4 * (count + 1)
    let blobLen = Int(offsets[count])
    precondition(base + blobLen <= raw.count)
    var lower = [UInt8](repeating: 0, count: blobLen)
    var bonus = [UInt8](repeating: 0, count: blobLen)
    var masks = [UInt64](repeating: 0, count: count)
    for id in 0..<count {
        let s = Int(offsets[id]), e = Int(offsets[id + 1])
        precondition(e >= s && e - s <= 255)
        var mk: UInt64 = 0
        for p in s..<e {
            let c = raw[base + p]
            let lc = (c >= 65 && c <= 90) ? c + 32 : c
            lower[p] = lc
            mk |= charMask(lc)
            if p == s { bonus[p] = 10 } else {
                let a = cls(raw[base + p - 1]), b = cls(c)
                bonus[p] = (a == 3 && b != 3) ? 8 : (a == 1 && b == 0) ? 7 : (a != 2 && b == 2) ? 6 : 0
            }
        }
        masks[id] = mk
    }
    // Queries: stripped non-empty lines, flattened.
    var qblob = [UInt8](), qoffs = [0], qmasks = [UInt64](), qstrs = [String]()
    for line in String(decoding: qdata, as: UTF8.self).split(separator: "\n") {
        let s = line.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { continue }
        let b = Array(s.utf8)
        precondition(b.count <= 255)
        qblob += b
        qoffs.append(qblob.count)
        qmasks.append(b.reduce(0) { $0 | charMask($1) })
        qstrs.append(s)
    }
    let runs = count < 100_000 ? 200 : 30
    let corpus = args[3]

    var hArr = [UInt64](repeating: 0, count: TOPK)
    var rowsArr = [Int32](repeating: 0, count: 2 * ROWLEN)
    var firstsArr = [Int](repeating: 0, count: 256)

    if verify {
        var rows = rowsArr.mutableSpan
        var firsts = firstsArr.mutableSpan
        let r = verify_SAFE(count: count, lower: lower.span, bonus: bonus.span, offsets: offsets.span,
                            q: qblob.span, qoffs: qoffs, rows: &rows, firsts: &firsts)
        let r2 = lower.withUnsafeBufferPointer { lo in bonus.withUnsafeBufferPointer { bo in
            offsets.withUnsafeBufferPointer { of in qblob.withUnsafeBufferPointer { qb in
            rowsArr.withUnsafeMutableBufferPointer { rw in firstsArr.withUnsafeMutableBufferPointer { fi in
                var rp = rw.baseAddress!, fp = fi.baseAddress!
                return verify_UNSAFE(count: count, lower: lo.baseAddress!, bonus: bo.baseAddress!,
                                     offsets: of.baseAddress!, q: qb.baseAddress!, qoffs: qoffs,
                                     rows: &rp, firsts: &fp)
            } } } } } }
        print("verify corpus=\(corpus) safe: checked=\(r.checked) mismatches=\(r.mismatches); unsafe: checked=\(r2.checked) mismatches=\(r2.mismatches)")
        exit(r.mismatches == 0 && r2.mismatches == 0 ? 0 : 1)
    }

    print("{\"header\":true,\"arm\":\"swift\",\"impls\":[\"swift-safe\",\"swift-unsafe\"],\"corpus\":\"\(corpus)\",\"entries\":\(count),\"timed_runs\":\(runs),\"warmup\":\(WARMUP),\"flags\":\"\(BUILD_FLAGS)\",\"clock\":\"clock_gettime_nsec_np(CLOCK_UPTIME_RAW)\",\"p99\":\"nearest-rank\"}")

    do {
        var h = hArr.mutableSpan
        var rows = rowsArr.mutableSpan
        var firsts = firstsArr.mutableSpan
        bench_SAFE(impl: "swift-safe", corpus: corpus, count: count, runs: runs,
                   lower: lower.span, bonus: bonus.span, offsets: offsets.span, masks: masks.span,
                   q: qblob.span, qoffs: qoffs, qmasks: qmasks, qstrs: qstrs,
                   h: &h, rows: &rows, firsts: &firsts)
    }
    lower.withUnsafeBufferPointer { lo in bonus.withUnsafeBufferPointer { bo in
        offsets.withUnsafeBufferPointer { of in masks.withUnsafeBufferPointer { mk in
        qblob.withUnsafeBufferPointer { qb in hArr.withUnsafeMutableBufferPointer { hp in
        rowsArr.withUnsafeMutableBufferPointer { rw in firstsArr.withUnsafeMutableBufferPointer { fi in
            var h = hp.baseAddress!, rp = rw.baseAddress!, fp = fi.baseAddress!
            bench_UNSAFE(impl: "swift-unsafe", corpus: corpus, count: count, runs: runs,
                         lower: lo.baseAddress!, bonus: bo.baseAddress!, offsets: of.baseAddress!,
                         masks: mk.baseAddress!, q: qb.baseAddress!, qoffs: qoffs, qmasks: qmasks,
                         qstrs: qstrs, h: &h, rows: &rp, firsts: &fp)
        } } } } } } } }
}

mainBody()
