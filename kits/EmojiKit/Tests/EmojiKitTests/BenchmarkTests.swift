import Foundation
import Testing
@testable import EmojiKit

/// Measurements, printed for the README. Nothing here asserts a tight bound:
/// the only checks are generous sanity limits so a pathological regression
/// (seconds instead of microseconds) still fails.
@Suite(.serialized) struct BenchmarkTests {
    static func measure(_ iterations: Int, _ body: () -> Void) -> (median: Double, worst: Double) {
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        let clock = ContinuousClock()
        for _ in 0..<iterations {
            let d = clock.measure(body)
            samples.append(Double(d.components.seconds) * 1e6 + Double(d.components.attoseconds) / 1e12)
        }
        samples.sort()
        return (samples[samples.count / 2], samples[samples.count - 1])
    }

    static var configuration: String {
        #if DEBUG
        "debug"
        #else
        "release"
        #endif
    }

    @Test func indexBuild() {
        let text = EmojiTable.bundledText
        var count = 0
        let t = Self.measure(20) { count = EmojiIndex(tableText: text).entries.count }
        print(String(format: "[EmojiKit bench %@] build index: %d entries, %d KB table, median %.2f ms, worst %.2f ms",
                     Self.configuration, count, text.utf8.count / 1024, t.median / 1000, t.worst / 1000))
        print("[EmojiKit bench \(Self.configuration)] search buffer: \(EmojiIndex.bundled.searchBufferSize) bytes")
        #expect(t.median < 2_000_000)
    }

    @Test func queries() {
        let index = EmojiIndex.bundled
        var buffer: [EmojiIndex.Match] = []
        let cases = ["", "h", "e", "a", "he", "heart", "thumbs up", "flag france", "trinidad and tobago", "smiling face with", "zzzzqq",
                     "a b c d e f g h", "e e e e e e e e", "côte d’ivoire", "👍🏽", "👍👍 🚀", "\u{00A0}",
                     String(repeating: "é", count: 1_000_000), String(repeating: "a", count: 1_000_000)]
        for q in cases {
            var found = 0
            let t = Self.measure(300) {
                index.search(q, limit: 50, usageBonus: nil, into: &buffer)
                found = buffer.count
            }
            print(String(format: "[EmojiKit bench %@] query %@ -> %d results, median %.1f µs, worst %.1f µs",
                         Self.configuration, "\"\(q.count > 30 ? "\(q.prefix(1)) x \(q.count)" : q)\"".padding(toLength: 22, withPad: " ", startingAt: 0), found, t.median, t.worst))
            #expect(t.median < 200_000)
        }
    }

    @Test func searcherQueryAndPick() {
        let searcher = EmojiSearcher(storage: InMemoryEmojiStorage(), clock: FakeClock())
        for e in ["🚀", "🍕", "👍🏽", "❤️", "⌘"] { searcher.recordUse(of: e) }
        searcher.setDefaultSkinTone(.medium, keepingPerEmojiChoices: true)
        let q = Self.measure(300) { _ = searcher.search("hand", limit: 50) }
        let e = Self.measure(300) { _ = searcher.search("", limit: 50) }
        let p = Self.measure(100) { searcher.recordUse(of: "🚀") }
        print(String(format: "[EmojiKit bench %@] searcher \"hand\" (tones applied): median %.1f µs; empty query: median %.1f µs; recordUse with in-memory save: median %.1f µs",
                     Self.configuration, q.median, e.median, p.median))
        #expect(q.median < 200_000)
    }

    /// The same with the history full (300 entries, the cap): the worst case
    /// for the blank query and for a pick.
    @Test func searcherWithFullHistory() throws {
        let index = EmojiIndex.bundled
        let clock = FakeClock()
        let storage = InMemoryEmojiStorage()
        let memory = EmojiSearcher(storage: storage, clock: clock)
        for e in index.entries.prefix(EmojiSearcher.maxRememberedEntries) { memory.recordUse(of: e.string); clock.advance(1) }
        let blank = Self.measure(300) { _ = memory.search("", limit: 50) }
        let typed = Self.measure(300) { _ = memory.search("heart", limit: 50) }
        let pick = Self.measure(100) { memory.recordUse(of: "🚀") }
        let fresh = Self.measure(20) { _ = EmojiSearcher(storage: storage, clock: clock) }
        print(String(format: "[EmojiKit bench %@] 300 entries of history: blank query median %.1f µs; \"heart\" median %.1f µs; recordUse (in memory) median %.1f µs; load at init median %.1f µs",
                     Self.configuration, blank.median, typed.median, pick.median, fresh.median))
        try withTemporaryDirectory { dir in
            let file = EmojiSearcher(storage: FileEmojiStorage(directory: dir), clock: clock)
            for e in index.entries.prefix(EmojiSearcher.maxRememberedEntries) { file.recordUse(of: e.string); clock.advance(1) }
            let t = Self.measure(100) { file.recordUse(of: "🚀") }
            print(String(format: "[EmojiKit bench %@] 300 entries of history: recordUse (FileEmojiStorage, temp dir) median %.1f µs, worst %.1f µs",
                         Self.configuration, t.median, t.worst))
        }
        #expect(blank.median < 200_000)
    }
}
