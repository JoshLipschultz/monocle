import Darwin
import Foundation
import Synchronization
import Testing
@testable import LearningKit

// Adversarial review of LearningKit. Every test in this file is expected to
// FAIL against the reviewed implementation; each one documents a defect
// (see the comment above each test for the scenario and the root cause).
//
// Run: swift test --filter AdversarialReview
// The latency test is most meaningful in release:
//      swift test -c release -Xswiftc -enable-testing --filter AdversarialReview

private let safari = "/Applications/Safari.app"

private func medianMicroseconds(_ store: LearningStore, query: String, template: [Candidate],
                                iterations: Int = 3_000) -> Double {
    var c = template
    var samples = [UInt64](repeating: 0, count: iterations)
    for k in 0..<iterations {
        for i in 0..<template.count { c[i] = template[i] }  // reset outside the timed region
        let t0 = DispatchTime.now().uptimeNanoseconds
        store.adjust(query: query, candidates: &c)
        samples[k] = DispatchTime.now().uptimeNanoseconds - t0
    }
    samples.sort()
    return Double(samples[iterations / 2]) / 1_000
}

// MARK: - 1. Neighbour carry

@Suite struct AdversarialReviewNeighbourCarry {

    /// Brief (3): learning a query helps its prefixes, "proportionally weaker
    /// with distance". The 16-neighbour cap is filled in trie sibling order
    /// (newest trie node first), not by strength, recency or distance alone, so
    /// in a store with more than 16 learned queries under one first letter the
    /// user's strongest habit can get no carry at all on the one-letter query
    /// while one-off picks do.
    @Test func strongestHabitStillCarriesToOneLetterQueryInAMatureStore() {
        let env = Env()
        let s = env.store
        // The habit: "chr" -> Chrome, 30 times (override for "chr").
        for _ in 0..<30 {
            env.clock.advance(days: 1)
            s.recordPick(query: "chr", itemID: chrome)
        }
        // Later, 17 other "c.." abbreviations, each picked once.
        let others = ["ca", "co", "cl", "cu", "ci",
                      "cal", "cam", "cod", "con", "cop", "clo", "cli", "cur", "cut", "cit", "cin", "cab"]
        for q in others {
            env.clock.advance(days: 1)
            s.recordPick(query: q, itemID: "/Applications/\(q).app")
        }
        // The user keeps using the habit: it is also the most recent pick.
        env.clock.advance(days: 1)
        s.recordPick(query: "chr", itemID: chrome)

        // Typing "c": "chr" is two characters away, so Chrome should carry
        // 3 units x (1 - 0.5^31) x 0.25 = 0.75 units = 6 points.
        let boost = s.adjusted("c", [cand(chrome, 0)])[0].learnedBoost
        #expect(boost > 0, "Chrome picked 31 times for \"chr\" gets no carry on \"c\"")
        #expect(s.learnedItems(for: "c").boostedIDs.contains(chrome))
        // A single one-off pick at the same distance does carry, so this is
        // not a distance cut-off:
        #expect(s.adjusted("c", [cand("/Applications/cab.app", 0)])[0].learnedBoost > 0)
    }

    /// README: neighbours are consulted "nearest first". With the cap below
    /// the number of prefixes, the farthest prefix wins the slot.
    @Test func prefixesAreConsultedNearestFirst() {
        var t = LearningTuning()
        t.maxNeighbourQueries = 1
        let s = Env(tuning: t).store
        s.recordPick(query: "c", itemID: "far")
        s.recordPick(query: "ch", itemID: "near")
        #expect(s.learnedItems(for: "chr").boostedIDs == ["near"])
    }
}

// MARK: - 2. Clock skew at launch

@Suite struct AdversarialReviewClockSkew {

    /// One launch with the clock behind (drained battery before the first
    /// time sync, or a manually changed date) must not cost the user their
    /// learned picks. Decode clamps every stored timestamp down to "now", the
    /// next save persists those clamped timestamps, and on the launch after
    /// that every query looks older than `maxQueryAge` and is dropped.
    @Test func oneLaunchWithTheClockBehindDoesNotEraseLearning() throws {
        let env = Env()
        env.store.recordPick(query: "ch", itemID: chrome)
        env.store.recordPick(query: "ch", itemID: chrome)
        try env.store.flush()
        let realNow = env.clock.now().timeIntervalSince1970

        // Launch 2: the clock reads 2 years ago.
        env.clock.set(realNow - 2 * 365 * 86_400)
        let glitched = env.reopened()
        #expect(glitched.learnedItems(for: "ch").overrideID == chrome)
        // The clock is corrected while the launcher runs; the user picks
        // something unrelated, which is saved.
        env.clock.set(realNow + 3_600)
        glitched.recordPick(query: "sa", itemID: safari)
        try glitched.flush()
        // The settings screen now shows a date two years in the past.
        let listed = try #require(glitched.learnedPicks().first { $0.query == "ch" })
        #expect(abs(listed.lastUsed.timeIntervalSince1970 - realNow) < 5,
                "lastUsed rewritten to \(listed.lastUsed)")

        // Launch 3, an hour later, clock correct.
        env.clock.set(realNow + 7_200)
        let next = env.reopened()
        #expect(next.learnedItems(for: "ch").overrideID == chrome, "the taught override is gone")
        let usage = next.usage().first { $0.itemID == chrome }?.score ?? 0
        #expect(usage > 1.9, "Chrome's usage score was \(usage), expected about 2")
    }

    /// The mirror image: one launch with the clock more than `maxQueryAge`
    /// ahead drops every learned query at load, and the next save makes that
    /// permanent.
    @Test func oneLaunchWithTheClockAheadDoesNotEraseLearning() throws {
        let env = Env()
        env.store.recordPick(query: "ch", itemID: chrome)
        env.store.recordPick(query: "ch", itemID: chrome)
        try env.store.flush()
        let realNow = env.clock.now().timeIntervalSince1970

        env.clock.set(realNow + 400 * 86_400)
        let glitched = env.reopened()
        env.clock.set(realNow + 3_600)
        glitched.recordPick(query: "sa", itemID: safari)
        try glitched.flush()

        env.clock.set(realNow + 7_200)
        #expect(env.reopened().learnedItems(for: "ch").overrideID == chrome)
    }
}

// MARK: - 3. Hot path cost for realistic ids

@Suite struct AdversarialReviewHotPath {

    /// Brief (8): adjust in "well under 50 microseconds for K = 50". The
    /// benchmark only uses ASCII ids. macOS hands out decomposed (NFD) names
    /// for files with accents, dakuten or Hangul, and `adjust` hashes every
    /// candidate id with String's hasher, which normalises non-NFC text
    /// scalar by scalar.
    @Test func adjustStaysWithinBudgetForDecomposedFileNames() {
        let env = Env()
        let s = env.store
        func ascii(_ i: Int) -> String {
            "/Users/someone/Documents/Projets/Societe Generale 2026/reunion-\(i)/compte-rendu-\(i) (revise).txt"
        }
        func nfd(_ i: Int) -> String {
            "/Users/someone/Documents/Projets/Société Générale 2026/réunion-\(i)/compte-rendu-\(i) (révisé).txt"
                .decomposedStringWithCanonicalMapping
        }
        for i in 0..<200 {
            s.recordPick(query: "", itemID: ascii(i))
            s.recordPick(query: "", itemID: nfd(i))
        }
        for _ in 0..<2 { s.recordPick(query: "ch", itemID: ascii(3)); s.recordPick(query: "ch", itemID: nfd(3)) }
        func cands(_ f: (Int) -> String) -> [Candidate] {
            (0..<50).map { Candidate(id: f($0), textScore: Double(($0 * 37) % 101), kind: .file) }
        }
        let asciiMedian = medianMicroseconds(s, query: "ch", template: cands(ascii))
        let nfdMedian = medianMicroseconds(s, query: "ch", template: cands(nfd))
        print(String(format: "[AdversarialReview] adjust K=50: ASCII ids %.1f us, NFD ids %.1f us", asciiMedian, nfdMedian))
        // Holds in debug and release: the id form alone must not cost more
        // than the whole 50 us budget.
        #expect(nfdMedian - asciiMedian < 50, "NFD ids add \(nfdMedian - asciiMedian) us per adjust")
        #if !DEBUG
        #expect(nfdMedian < 50, "adjust K=50 with NFD ids: median \(nfdMedian) us")
        #endif
    }
}

// MARK: - 4. Bounds and staleness

@Suite struct AdversarialReviewBounds {

    /// The report says the override owner is never evicted. Item-cap
    /// compaction orders referenced items by decayed usage only, so a taught
    /// override that was last used a few months ago is thrown away before
    /// one-off picks made today.
    @Test func itemCapCompactionKeepsOverrideOwners() {
        var t = LearningTuning()
        t.maxItems = 50
        let env = Env(tuning: t)
        let s = env.store
        s.recordPick(query: "ch", itemID: chrome)
        s.recordPick(query: "ch", itemID: chrome)
        env.clock.advance(days: 120)  // well inside maxQueryAge (365 days)
        for i in 0..<50 { s.recordPick(query: "q\(i)", itemID: "/Users/me/file-\(i).txt") }
        #expect(s.learnedItems(for: "ch").overrideID == chrome)
        #expect(s.learnedPicks().contains { $0.query == "ch" && $0.itemID == chrome })
    }

    /// Brief (7): "evict stale entries"; README: entries unused for
    /// `maxQueryAge` are dropped. Staleness is tracked per query only, so a
    /// single stray pick inside a query the user keeps using for another item
    /// keeps its full boost for ever.
    @Test func aStrayPickInsideAnActiveQueryEventuallyExpires() throws {
        let env = Env()
        let s = env.store
        s.recordPick(query: "ch", itemID: cheatsheet)  // one accidental Return
        for _ in 0..<36 {  // three years of picking Chrome for "ch"
            env.clock.advance(days: 30)
            s.recordPick(query: "ch", itemID: chrome)
        }
        try s.flush()
        let reopened = env.reopened()  // load compacts stale data
        let stray = reopened.adjusted("ch", [cand(cheatsheet, 0, .file)])[0]
        #expect(stray.learnedBoost < 1.5 * 8, "a 3-year-old single pick still has its full 1.5-unit boost")
        #expect(!reopened.learnedPicks().contains { $0.itemID == cheatsheet })
    }
}

// MARK: - 5. Tuning values that trap

@Suite struct AdversarialReviewTuning {

    /// README: "Out-of-range values ... are sanitised to safe ones."
    /// `maxNeighbourQueries = .max` ("no cap") overflows `neighbourCap * 16`
    /// in `Model.maxBFSNodes` and traps on the keystroke path.
    @Test func unlimitedNeighbourCapDoesNotTrapOnAKeystroke() async {
        await #expect(processExitsWith: .success) {
            var t = LearningTuning()
            t.maxNeighbourQueries = .max
            let store = LearningStore(storage: MemoryStorage(), clock: FakeClock(),
                                      scheduler: ManualScheduler(), tuning: t)
            store.recordPick(query: "ch", itemID: "/Applications/Google Chrome.app")
            var c = [Candidate(id: "/Applications/Google Chrome.app", textScore: 1)]
            store.adjust(query: "ch", candidates: &c)
        }
    }

    /// `saveDebounce = .infinity` ("only save on flush") with the real scheduler.
    @Test func infiniteDebounceDoesNotTrap() async {
        await #expect(processExitsWith: .success) {
            var t = LearningTuning()
            t.saveDebounce = .infinity
            let store = LearningStore(storage: MemoryStorage(), clock: FakeClock(),
                                      scheduler: DispatchScheduler(), tuning: t)
            store.recordPick(query: "ch", itemID: "/Applications/Google Chrome.app")
        }
    }
}

// MARK: - 6. Quarantine

@Suite struct AdversarialReviewQuarantine {

    /// `LearningStorage.quarantine` and the README promise the moved-aside
    /// file is "never deleted". A second quarantine deletes the first copy,
    /// which may be the one holding the user's real history.
    @Test func quarantinedFilesAreNeverDeleted() throws {
        let dir = TempDir()
        defer { dir.cleanup() }
        try FileManager.default.createDirectory(at: dir.url, withIntermediateDirectories: true)
        let storage = DirectoryStorage(directory: dir.url)
        // Years of history, truncated by one byte.
        let history = Data("{\"version\":1,\"items\":[{\"id\":\"/Applications/Google Chrome.app\",\"u\":40,\"t\":1764300000}],\"queries\":[{\"q\":\"ch\",\"o\":0,\"l\":0,\"r\":2,\"p\":[{\"i\":0,\"n\":300,\"t\":1764300000}]}]".utf8)
        try history.write(to: storage.fileURL)
        #expect(LearningStore(storage: storage, clock: FakeClock(), scheduler: ManualScheduler()).loadStatus == .corruptMovedAside)
        // Some time later the fresh file is damaged too.
        try Data("x".utf8).write(to: storage.fileURL)
        #expect(LearningStore(storage: storage, clock: FakeClock(), scheduler: ManualScheduler()).loadStatus == .corruptMovedAside)
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.url.path)
            .compactMap { try? Data(contentsOf: dir.url.appendingPathComponent($0)) }
        #expect(kept.contains(history), "the first quarantined file (the recoverable history) was deleted")
    }
}

// MARK: - Probe (temporary)

private typealias MallocLoggerFn = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
private let probeThread = Atomic<UInt32>(0)
private let probeEvents = Atomic<Int>(0)
private let probeHook: MallocLoggerFn = { type, _, _, _, _, _ in
    guard type & 2 != 0 else { return }
    if pthread_mach_thread_np(pthread_self()) == probeThread.load(ordering: .relaxed) {
        probeEvents.add(1, ordering: .relaxed)
    }
}

@Suite struct AdversarialProbe {
    @Test func allocationsForNonASCIIIds() {
        let env = Env()
        let s = env.store
        func nfc(_ i: Int) -> String { "/Users/someone/Documents/Projets/Société Générale 2026/réunion-\(i)/compte-rendu-\(i) (révisé).txt" }
        func nfd(_ i: Int) -> String { nfc(i).decomposedStringWithCanonicalMapping }
        for i in 0..<200 { s.recordPick(query: "", itemID: nfc(i)); s.recordPick(query: "", itemID: nfd(i + 1000)) }
        for (label, f) in [("NFC", nfc), ("NFD", { nfd($0 + 1000) })] as [(String, (Int) -> String)] {
            let template = (0..<50).map { Candidate(id: f($0), textScore: Double(($0 * 37) % 101), kind: .file) }
            var c = template
            s.adjust(query: "ch", candidates: &c)
            guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return }
            let slot = sym.assumingMemoryBound(to: Optional<MallocLoggerFn>.self)
            guard slot.pointee == nil else { print("[probe] hook busy"); return }
            probeThread.store(pthread_mach_thread_np(pthread_self()), ordering: .relaxed)
            probeEvents.store(0, ordering: .relaxed)
            slot.pointee = probeHook
            for _ in 0..<100 {
                for i in 0..<template.count { c[i] = template[i] }
                s.adjust(query: "ch", candidates: &c)
            }
            slot.pointee = nil
            print("[probe] \(label) ids: \(probeEvents.load(ordering: .relaxed)) allocations in 100 adjust calls")
        }
    }
}
