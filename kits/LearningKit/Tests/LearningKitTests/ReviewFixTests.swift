import Foundation
import Testing
@testable import LearningKit

// Tests added with the fixes for the adversarial review (beyond the
// reviewer's own tests in AdversarialReviewTests.swift).

@Suite struct NeighbourSelection {

    /// With more neighbours than the cap, the nearest are kept first, then
    /// the strongest, then the most recent; never trie insertion order.
    @Test func capKeepsNearestThenStrongest() {
        var t = LearningTuning()
        t.maxNeighbourQueries = 2
        func build(_ order: [(String, String, Int)]) -> LearningStore {
            let env = Env(tuning: t)
            for (q, id, n) in order {
                env.clock.advance(seconds: 60)
                for _ in 0..<n { env.store.recordPick(query: q, itemID: id) }
            }
            return env.store
        }
        let picks = [("ca", "near-weak", 1), ("cab", "far-strong", 9), ("co", "near-strong", 5), ("cod", "far-weak", 1)]
        let a = build(picks), b = build(picks.reversed())
        for s in [a, b] {
            #expect(Set(s.learnedItems(for: "c").boostedIDs) == ["near-strong", "near-weak"])
            let r = s.adjusted("c", ["near-weak", "far-strong", "near-strong", "far-weak"].map { cand($0, 0) })
            #expect(Set(r.filter { $0.learnedBoost > 0 }.map(\.id)) == ["near-strong", "near-weak"])
        }
        t.maxNeighbourQueries = 3
        let c = Env(tuning: t)
        for (q, id, n) in picks { for _ in 0..<n { c.store.recordPick(query: q, itemID: id) } }
        #expect(Set(c.store.learnedItems(for: "c").boostedIDs) == ["near-strong", "near-weak", "far-strong"])
    }

    /// Among equally near, equally strong neighbours, the most recently used wins.
    @Test func recencyBreaksTies() {
        var t = LearningTuning()
        t.maxNeighbourQueries = 1
        let env = Env(tuning: t)
        env.store.recordPick(query: "cb", itemID: "older")
        env.clock.advance(days: 1)
        env.store.recordPick(query: "ca", itemID: "newer")
        #expect(env.store.learnedItems(for: "c").boostedIDs == ["newer"])
    }

    /// The exact query is never displaced by the neighbour cap.
    @Test func exactQueryIsNotCountedAgainstTheCap() {
        var t = LearningTuning()
        t.maxNeighbourQueries = 0
        let env = Env(tuning: t)
        env.store.recordPick(query: "c", itemID: "exact")
        env.store.recordPick(query: "ch", itemID: "neighbour")
        #expect(env.store.learnedItems(for: "c").boostedIDs == ["exact"])
    }
}

@Suite struct TuningExtremes {
    @Test func integerFieldsAtTheirLimitsAreSafe() {
        for v in [Int.max, Int.min, 0, -1] {
            var t = LearningTuning()
            t.maxNeighbourQueries = v
            t.maxNeighbourDistance = v
            t.overrideRun = v
            t.maxPicksPerQuery = v
            t.maxQueryBytes = v == Int.min ? v : 64
            t.maxItemIDBytes = v == Int.min ? v : 1_024
            let env = Env(tuning: t)
            env.store.recordPick(query: "ch", itemID: "a")
            env.store.recordPick(query: "chr", itemID: "b")
            let r = env.store.adjusted("c", [cand("a", 1), cand("b", 1)])
            #expect(r.allSatisfy { $0.score.isFinite })
            _ = env.store.learnedItems(for: "c")
            try? env.store.flush()
            _ = env.reopened(tuning: t)
        }
        #expect(LearningTuning().neighbourCap == 16)
        var t = LearningTuning()
        t.maxNeighbourQueries = .max
        #expect(t.neighbourCap == 1_024)
    }
}

@Suite struct ItemIdentity {
    /// Ids are compared byte for byte: a bridged NSString with the same bytes
    /// is the same item (and takes the non-contiguous hashing path).
    @Test func bridgedAndNativeStringsWithTheSameBytesMatch() {
        let env = Env()
        let native = "/Users/me/Société/r\u{E9}sum\u{E9}.pdf".decomposedStringWithCanonicalMapping
        env.store.recordPick(query: "re", itemID: native)
        let bridged = NSString(string: native) as String
        #expect(bridged.utf8.withContiguousStorageIfAvailable { _ in true } == nil)  // really non-contiguous
        #expect(ItemKey(bridged) == ItemKey(native))
        #expect(ItemKey(bridged).hashValue == ItemKey(native).hashValue)
        #expect(env.store.adjusted("re", [cand(bridged, 0, .file)])[0].learnedBoost > 0)
    }

    /// A bridged id given to recordPick is stored contiguous.
    @Test func bridgedIdIsStoredContiguous() {
        let env = Env()
        let bridged = NSString(string: "/Users/me/r\u{E9}sum\u{E9}.pdf".decomposedStringWithCanonicalMapping) as String
        env.store.recordPick(query: "re", itemID: bridged)
        let stored = env.store.usage()[0].itemID
        #expect(stored.utf8.withContiguousStorageIfAvailable { _ in true } == true)
        #expect(Array(stored.utf8) == Array(bridged.utf8))
        #expect(env.store.adjusted("re", [cand(bridged, 0, .file)])[0].learnedBoost > 0)
    }

    /// Canonically equivalent but differently encoded ids are different items
    /// (documented: the launcher passes the spelling its index holds).
    @Test func normalisationFormsAreDistinctIds() {
        let env = Env()
        let nfc = "/Users/me/caf\u{E9}.txt"
        let nfd = "/Users/me/cafe\u{301}.txt"
        #expect(nfc == nfd)  // Swift's String equality says equal...
        env.store.recordPick(query: "ca", itemID: nfd)
        let r = env.store.adjusted("ca", [cand(nfc, 0, .file), cand(nfd, 0, .file)])
        #expect(r.first { $0.id.utf8.count == nfd.utf8.count }!.learnedBoost > 0)
        #expect(r.first { $0.id.utf8.count == nfc.utf8.count }!.learnedBoost == 0)  // ...the store does not
        try? env.store.flush()
        #expect(env.reopened().usage().map(\.itemID.utf8.count) == [nfd.utf8.count])
    }
}

@Suite struct StalenessAndCaps {
    /// Old picks inside an active query expire, but never the override owner.
    @Test func stalePickExpiryKeepsTheOwner() throws {
        let env = Env()
        let s = env.store
        s.recordPick(query: "ch", itemID: chrome)
        s.recordPick(query: "ch", itemID: chrome)  // owner
        s.recordPick(query: "ch", itemID: cheatsheet)
        env.clock.advance(days: 400)
        s.recordPick(query: "ch", itemID: "/Applications/Chess.app")  // query stays active; run holder now Chess
        try s.flush()
        let r = env.reopened()
        let ids = Set(r.learnedPicks().filter { $0.query == "ch" }.map(\.itemID))
        #expect(ids == [chrome, "/Applications/Chess.app"])
        #expect(r.learnedItems(for: "ch").overrideID == chrome)
    }

    /// The write is trimmed to the read limit, keeping override owners first.
    @Test func writesAreTrimmedToTheReadLimit() throws {
        var t = LearningTuning()
        t.maxFileBytes = 20_000
        let env = Env(tuning: t)
        env.store.recordPick(query: "ch", itemID: chrome)
        env.store.recordPick(query: "ch", itemID: chrome)
        let pad = String(repeating: "p", count: 300)
        for i in 0..<300 { env.store.recordPick(query: "q\(i)", itemID: "/\(i)/\(pad)") }
        try env.store.flush()
        let size = try #require(env.storage.data?.count)
        #expect(size <= t.maxFileBytes)
        #expect(size > t.maxFileBytes / 4)  // trimmed, not emptied
        let next = env.reopened(tuning: t)
        #expect(next.loadStatus == .loaded)
        #expect(next.learnedItems(for: "ch").overrideID == chrome)
        // The live store is untouched by the trim.
        #expect(env.store.usage().count == 301)
    }

    /// Even an absurdly small limit ends in a readable (empty) file.
    @Test func tinyReadLimitStillWritesAReadableFile() throws {
        var t = LearningTuning()
        t.maxFileBytes = 40
        let env = Env(tuning: t)
        for i in 0..<20 { env.store.recordPick(query: "q\(i)", itemID: "item-\(i)") }
        try env.store.flush()
        #expect(try #require(env.storage.data?.count) <= 40)
        #expect(env.reopened(tuning: t).loadStatus == .loaded)
    }
}

@Suite struct QuarantineAndReset {
    @Test func resetAllRemovesQuarantinedCopiesOnly() throws {
        let dir = TempDir()
        defer { dir.cleanup() }
        try FileManager.default.createDirectory(at: dir.url, withIntermediateDirectories: true)
        let storage = DirectoryStorage(directory: dir.url)
        try Data("bad".utf8).write(to: storage.fileURL)
        _ = LearningStore(storage: storage, clock: FakeClock(), scheduler: ManualScheduler())
        try Data("{\"version\":99}".utf8).write(to: storage.fileURL)
        _ = LearningStore(storage: storage, clock: FakeClock(), scheduler: ManualScheduler())
        try Data("bad 2".utf8).write(to: storage.fileURL)
        // Files that are not ours stay.
        for name in ["notes.txt", "learning.backup copy.json", "learning.x.y.json", "other.corrupt.json"] {
            try Data("keep".utf8).write(to: dir.url.appendingPathComponent(name))
        }
        let s = LearningStore(storage: storage, clock: FakeClock(), scheduler: ManualScheduler())
        s.recordPick(query: "ch", itemID: chrome)
        try s.flush()
        let before = try FileManager.default.contentsOfDirectory(atPath: dir.url.path)
        #expect(before.contains("learning.corrupt.1.json") && before.contains("learning.v99.json"))
        #expect(s.resetAll() == nil)
        try s.flush()
        let after = Set(try FileManager.default.contentsOfDirectory(atPath: dir.url.path))
        #expect(after == ["learning.json", "notes.txt", "learning.backup copy.json", "learning.x.y.json", "other.corrupt.json"])
        #expect(LearningStore(storage: storage, clock: FakeClock(), scheduler: ManualScheduler()).learnedPicks().isEmpty)
    }

    @Test func resetAllClearsFakeQuarantine() {
        let env = Env(data: Data("junk".utf8))
        #expect(env.storage.quarantined["corrupt"] != nil)
        env.store.resetAll()
        #expect(env.storage.quarantined.isEmpty)
    }
}
