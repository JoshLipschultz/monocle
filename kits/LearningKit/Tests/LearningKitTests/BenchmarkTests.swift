import Foundation
import Testing
import LearningKit

/// Measured, not asserted tightly: prints the per-call cost of the keystroke
/// path so the README figures can be checked. Run in release too:
/// `swift test -c release --filter Benchmark`.
@Suite(.serialized) struct BenchmarkTests {
    /// A store shaped like a year of real use: thousands of learned queries
    /// and usage entries, path-like ids of 40-80 bytes, and a query that has
    /// an override plus prefix and extension neighbours.
    private func populatedHarness() -> Harness {
        let h = Harness()
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        var rng = SplitMix(seed: 42)
        for i in 0..<1_800 {
            let length = 1 + Int(rng.next() % 6)
            let q = String((0..<length).map { _ in letters[Int(rng.next() % 26)] })
            h.store.recordPick(query: q, item: pathID(Int(rng.next() % 4_000)))
            if i % 97 == 0 { h.clock.advance(days: 1) }
        }
        for i in 0..<3_000 { h.store.recordPick(query: "", item: pathID(i)) }
        // The query under test: override for "ch", neighbours "c", "chr", "chro".
        h.store.recordPick(query: "ch", item: pathID(7))
        h.store.recordPick(query: "ch", item: pathID(7))
        h.store.recordPick(query: "ch", item: pathID(11))
        h.store.recordPick(query: "c", item: pathID(13))
        h.store.recordPick(query: "chr", item: pathID(17))
        h.store.recordPick(query: "chro", item: pathID(19))
        return h
    }

    private func pathID(_ i: Int) -> String {
        "/Users/someone/Documents/Projects/folder-\(i % 37)/file-number-\(i).txt"
    }

    private func candidates() -> [Candidate] {
        (0..<50).map { i in
            Candidate(id: pathID(i), textScore: Double(1_000 - i * 7), kind: i % 5 == 0 ? .app : .file)
        }
    }

    private func measure(_ label: String, iterations: Int, _ body: () -> Void) -> Double {
        for _ in 0..<200 { body() }  // warm up
        let clock = ContinuousClock()
        let elapsed = clock.measure { for _ in 0..<iterations { body() } }
        let micros = Double(elapsed.components.attoseconds) / 1e12 + Double(elapsed.components.seconds) * 1e6
        let per = micros / Double(iterations)
        print("LearningKit benchmark \(label): \(String(format: "%.2f", per)) µs per call over \(iterations) calls")
        return per
    }

    @Test func adjustTop50() {
        let h = populatedHarness()
        let input = candidates()
        let ids = Array(Set(h.store.learnedPicks().map(\.query))).count
        print("LearningKit benchmark store: \(ids) learned queries, \(h.store.usageEntries().count) usage items")

        var work = input
        let perCall = measure("adjust K=50 query \"ch\" (override + neighbours)", iterations: 20_000) {
            work = input
            h.store.adjust(query: "ch", candidates: &work)
        }
        #expect(work[0].id == pathID(7) && work[0].isOverride)

        // The harness's own cost: a fresh copy of the input each call (the
        // swap forces the copy-on-write that `adjust` would otherwise pay).
        let copyOnly = measure("baseline: fresh copy of the K=50 input", iterations: 20_000) {
            work = input
            work.swapAt(0, 1)
        }
        _ = measure("adjust K=50 query \"c\" (many extensions)", iterations: 20_000) {
            work = input
            h.store.adjust(query: "c", candidates: &work)
        }
        _ = measure("adjust K=50 query \"Chrome Canary\" (mixed case, no learning)", iterations: 20_000) {
            work = input
            h.store.adjust(query: "Chrome Canary", candidates: &work)
        }
        _ = measure("adjust K=50 non-ASCII query \"café\"", iterations: 5_000) {
            work = input
            h.store.adjust(query: "café", candidates: &work)
        }
        // A loose sanity bound only (debug builds are much slower than release).
        #expect(perCall - copyOnly < 2_000)
    }

    @Test func recordPickAndFlushCost() throws {
        let h = populatedHarness()
        var i = 0
        _ = measure("recordPick", iterations: 5_000) {
            h.store.recordPick(query: "bench", item: pathID(i % 100))
            i += 1
        }
        _ = measure("flush (encode + write to memory) of the populated store", iterations: 20) {
            h.store.recordPick(query: "bench", item: pathID(1))
            try? h.store.flush()
        }
        let bytes = (h.storage as! InMemoryLearningStorage).data?.count ?? 0
        print("LearningKit benchmark file size: \(bytes) bytes")
        #expect(bytes > 0)
    }
}

/// Deterministic generator so the benchmark store is the same every run.
struct SplitMix {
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
