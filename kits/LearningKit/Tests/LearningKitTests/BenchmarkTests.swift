import Darwin
import Foundation
import Synchronization
import Testing
@testable import LearningKit

// MARK: Allocation counter (test-only)
//
// libmalloc calls the process-global `malloc_logger` hook on every allocation
// when it is set (this is what stack logging uses). The hook below counts
// allocation events made by one chosen thread, so tests running in parallel on
// other threads do not disturb the count.

private typealias MallocLoggerFn = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

private let countedThread = Atomic<UInt32>(0)
private let allocationEvents = Atomic<Int>(0)

private let allocationHook: MallocLoggerFn = { type, _, _, _, _, _ in
    // MALLOC_LOG_TYPE_ALLOCATE = 2 (also set for realloc's new block).
    guard type & 2 != 0 else { return }
    if pthread_mach_thread_np(pthread_self()) == countedThread.load(ordering: .relaxed) {
        allocationEvents.add(1, ordering: .relaxed)
    }
}

/// Runs `body` and returns how many heap allocations this thread made in it,
/// or nil if the hook is unavailable.
private func countAllocations(_ body: () -> Void) -> Int? {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
    let slot = sym.assumingMemoryBound(to: Optional<MallocLoggerFn>.self)
    guard slot.pointee == nil else { return nil }  // someone else is logging
    countedThread.store(pthread_mach_thread_np(pthread_self()), ordering: .relaxed)
    allocationEvents.store(0, ordering: .relaxed)
    slot.pointee = allocationHook
    body()
    slot.pointee = nil
    countedThread.store(0, ordering: .relaxed)
    return allocationEvents.load(ordering: .relaxed)
}

// Only one test at a time may own the global hook.
private let hookLock = Mutex(())

// MARK: Fixture

/// A store near its caps: ~2,000 queries, ~5,000 path-length item ids, and a
/// query ("ch") with an exact entry + override, prefix ("c") and extensions
/// ("chr", "chro", "che").
private func benchmarkFixture() -> (LearningStore, [Candidate]) {
    let env = Env()
    let s = env.store
    func path(_ i: Int) -> String { "/Users/someone/Documents/Projects/client-work-2026/folder-\(i)/document-\(i).txt" }
    var rng = SeededRNG(seed: 42)
    let letters = Array("abcdefghijklmnopqrstuvwxyz")
    for i in 0..<12_000 {
        let len = Int.random(in: 1...4, using: &rng)
        let q = String((0..<len).map { _ in letters.randomElement(using: &rng)! })
        s.recordPick(query: q, itemID: path(Int.random(in: 0..<5_000, using: &rng)))
        if i % 3 == 0 { env.clock.advance(seconds: 3_600) }
    }
    // The candidates for "ch": 50 ids, half of them known to the store.
    var cands: [Candidate] = []
    for i in 0..<50 {
        let id = i % 2 == 0 ? path(i * 97 % 5_000) : "/Users/someone/Desktop/unknown-file-number-\(i).pdf"
        cands.append(Candidate(id: id, textScore: Double((i * 37) % 101), kind: i % 3 == 0 ? .app : .file))
    }
    for q in ["c", "chr", "chro", "che"] { s.recordPick(query: q, itemID: cands[10].id) }
    s.recordPick(query: "ch", itemID: cands[40].id)
    s.recordPick(query: "ch", itemID: cands[40].id)
    return (s, cands)
}

/// True in optimised builds (`swift test -c release -Xswiftc -enable-testing`),
/// where the latency and allocation claims are asserted.
#if DEBUG
let isReleaseBuild = false
#else
let isReleaseBuild = true
#endif

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite struct Benchmark {

    @Test func adjustMicroBenchmarkK50() {
        let (s, template) = benchmarkFixture()
        #expect(s.learnedPicks().count > 1_000)
        var c = template
        s.adjust(query: "ch", candidates: &c)
        #expect(c[0].id == template[40].id && c[0].isOverride)
        #expect(c.contains { $0.id == template[10].id && $0.learnedBoost > 0 })

        // "ch": exact + override + prefix + extensions; "c": widest fan-out;
        // "zzzzq": no learned entry at all.
        for query in ["ch", "c", "zzzzq"] {
            let iterations = 20_000
            var samples = [UInt64](repeating: 0, count: iterations)
            for k in 0..<iterations {
                // Reset to the engine's (unsorted) order outside the timed region.
                for i in 0..<template.count { c[i] = template[i] }
                let t0 = DispatchTime.now().uptimeNanoseconds
                s.adjust(query: query, candidates: &c)
                samples[k] = DispatchTime.now().uptimeNanoseconds - t0
            }
            samples.sort()
            let median = Double(samples[iterations / 2]) / 1_000
            let p99 = Double(samples[iterations * 99 / 100]) / 1_000
            let worst = Double(samples[iterations - 1]) / 1_000
            print(String(format: "[LearningKit] adjust K=50 near caps, query %@: median %.2f us, p99 %.2f us, max %.2f us",
                         "\"\(query)\"", median, p99, worst))
            // Debug builds are unoptimised (about 10x slower): only a sanity
            // bound there. Release asserts the brief's budget (measured ~9 us).
            #expect(median < (isReleaseBuild ? 50 : 5_000), "median \(median) us")
        }
    }

    @Test func learnedItemsMicroBenchmark() {
        let (s, _) = benchmarkFixture()
        for query in ["ch", "c"] {
            let n = 5_000
            var total = 0
            let t0 = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<n { total &+= s.learnedItems(for: query).boostedIDs.count }
            let per = Double(DispatchTime.now().uptimeNanoseconds - t0) / Double(n) / 1_000
            print(String(format: "[LearningKit] learnedItems(for: \"%@\"): %.2f us per call (%d ids)", query, per, total / n))
            #expect(total > 0)
        }
    }

    @Test func recordPickMicroBenchmark() {
        let (s, template) = benchmarkFixture()
        let n = 2_000
        let t0 = DispatchTime.now().uptimeNanoseconds
        for i in 0..<n { s.recordPick(query: "ch", itemID: template[i % 50].id) }
        let per = Double(DispatchTime.now().uptimeNanoseconds - t0) / Double(n) / 1_000
        print(String(format: "[LearningKit] recordPick near caps: %.2f us per pick", per))
    }

    /// Release only: unoptimised builds box closure contexts and call generic
    /// code unspecialised, so they allocate on every call (~950 per adjust);
    /// the claim is about the shipped, optimised build. Shown as skipped in a
    /// plain `swift test`.
    @Test(.enabled(if: isReleaseBuild, "allocation claim is checked in release builds only"))
    func adjustDoesNotAllocateWhenWarm() {
        hookLock.withLock { _ in
            let (s, template) = benchmarkFixture()
            var c = template
            s.adjust(query: "ch", candidates: &c)  // warm scratch buffers
            s.adjust(query: "chess", candidates: &c)
            // Control: the counter sees allocations.
            let control = countAllocations {
                for _ in 0..<100 { _ = [Int](repeating: 1, count: 64 + Int.random(in: 0...1)) }
            }
            guard let control, control >= 100 else {
                Issue.record("malloc_logger hook unavailable (control = \(String(describing: control))); allocation claim not measured")
                return
            }
            var queries = ["ch", "c", "chr", "zzzz", "", "CH ", "chess game"]
            let count = countAllocations {
                for round in 0..<1_000 {
                    for i in 0..<template.count { c[i] = template[i] }
                    s.adjust(query: queries[round % queries.count], candidates: &c)
                }
            }
            queries.removeAll()
            print("[LearningKit] heap allocations in 1,000 warm adjust calls (ASCII queries): \(count ?? -1); control \(control)")
            #expect(count == 0)
        }
    }

    @Test func nonASCIIQueryCost() {
        let (s, template) = benchmarkFixture()
        var c = template
        let n = 5_000
        let t0 = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<n {
            for i in 0..<template.count { c[i] = template[i] }
            s.adjust(query: "café", candidates: &c)
        }
        let per = Double(DispatchTime.now().uptimeNanoseconds - t0) / Double(n) / 1_000
        print(String(format: "[LearningKit] adjust K=50 non-ASCII query: %.2f us per call (incl. reset)", per))
    }
}
