import Darwin
import Foundation
import Synchronization
import Testing
@testable import LearningKit

// Adversarial review of LearningKit. Every test in this file failed against
// the reviewed implementation; each one documents a defect (see the comment
// above each test for the scenario and the root cause). All are fixed and now
// pass; they stay as regression tests.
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
    /// benchmark only uses ASCII ids. On this machine a file created with a
    /// precomposed (NFC) name comes back decomposed (NFD) from
    /// `FileManager.contentsOfDirectory`, its enumerator and `URL.path`
    /// (checked in a temporary directory), so every path with an accent,
    /// dakuten or Hangul is an NFD id. `adjust` hashes each candidate id with
    /// String's hasher, which normalises non-NFC text scalar by scalar. This
    /// is the worst case (all 50 candidates NFD); the cost is roughly
    /// 1.4 us per such id.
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

    /// Brief (8): "no allocation beyond the output". The existing
    /// zero-allocation test only uses ASCII ids. With decomposed (NFD) paths a
    /// warm `adjust` allocates on every call (String hashing and comparison
    /// normalise through temporary buffers). Runs in a child process so the
    /// process-wide `malloc_logger` hook cannot disturb the other tests; the
    /// child's exit code is the number of extra allocations per `adjust` call
    /// compared with ASCII ids of the same shape (0 = pass).
    ///
    /// Corrected by the kit author: the comparison is only meaningful in an
    /// optimised build. In a debug build every hash, `==` and closure call
    /// allocates a context (~950 allocations per adjust whatever the ids), so
    /// the "extra" count there measures how many dictionary probes happen to
    /// compare equal-length keys, not normalisation. Release: 0 extra.
    @Test(.enabled(if: isReleaseBuild, "allocation counts are meaningful in release builds only"))
    func warmAdjustDoesNotAllocateForDecomposedIds() async {
        await #expect(processExitsWith: .success) {
            let store = LearningStore(storage: MemoryStorage(), clock: FakeClock(),
                                      scheduler: ManualScheduler())
            func ascii(_ i: Int) -> String {
                "/Users/someone/Documents/Projets/Societe Generale 2026/reunion-\(i)/compte-rendu-\(i) (revise).txt"
            }
            func accented(_ i: Int) -> String {
                "/Users/someone/Documents/Projets/Société Générale 2026/réunion-\(i)/compte-rendu-\(i) (révisé).txt"
                    .decomposedStringWithCanonicalMapping
            }
            for i in 0..<200 {
                store.recordPick(query: "", itemID: ascii(i))
                store.recordPick(query: "", itemID: accented(i))
            }
            store.recordPick(query: "ch", itemID: ascii(3))
            store.recordPick(query: "ch", itemID: accented(3))
            let calls = 100
            func allocations(_ f: (Int) -> String) -> Int {
                let template = (0..<50).map { Candidate(id: f($0), textScore: Double(($0 * 37) % 101), kind: .file) }
                var c = template
                store.adjust(query: "ch", candidates: &c)  // warm
                return reviewCountAllocations {
                    for _ in 0..<calls {
                        for i in 0..<template.count { c[i] = template[i] }
                        store.adjust(query: "ch", candidates: &c)
                    }
                } ?? 0
            }
            // Control: the hook must see allocations, else report "not measured" as a pass.
            let control = reviewCountAllocations {
                for _ in 0..<10 { _ = [Int](repeating: 1, count: 64 + Int.random(in: 0...1)) }
            } ?? 0
            guard control >= 10 else { exit(0) }
            let base = allocations(ascii)
            let extra = allocations(accented) - base
            exit(Int32(max(0, min(extra / calls, 250))))
        }
    }
}

// Allocation counter for the child process above (libmalloc's `malloc_logger`
// hook, filtered to the calling thread).
private typealias ReviewMallocLoggerFn = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
private let reviewCountedThread = Atomic<UInt32>(0)
private let reviewAllocationEvents = Atomic<Int>(0)
private let reviewAllocationHook: ReviewMallocLoggerFn = { type, _, _, _, _, _ in
    guard type & 2 != 0 else { return }  // MALLOC_LOG_TYPE_ALLOCATE
    if pthread_mach_thread_np(pthread_self()) == reviewCountedThread.load(ordering: .relaxed) {
        reviewAllocationEvents.add(1, ordering: .relaxed)
    }
}

private func reviewCountAllocations(_ body: () -> Void) -> Int? {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
    let slot = sym.assumingMemoryBound(to: Optional<ReviewMallocLoggerFn>.self)
    guard slot.pointee == nil else { return nil }
    reviewCountedThread.store(pthread_mach_thread_np(pthread_self()), ordering: .relaxed)
    reviewAllocationEvents.store(0, ordering: .relaxed)
    slot.pointee = reviewAllocationHook
    body()
    slot.pointee = nil
    reviewCountedThread.store(0, ordering: .relaxed)
    return reviewAllocationEvents.load(ordering: .relaxed)
}

// MARK: - 4. Bounds and staleness

@Suite struct AdversarialReviewBounds {

    /// The per-query cap protects the override owner; the item cap does not.
    /// When more items are referenced than the cap keeps, compaction orders
    /// them by decayed usage only, so a taught override last used a few months
    /// ago is thrown away before one-off picks made today. (With the default
    /// caps this needs more than 4,500 referenced items, hence a small cap here.)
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
        // Either decayed or evicted would do; it is neither.
        #expect(stray.learnedBoost < 1.5 * 8, "a 3-year-old single pick still has its full 1.5-unit boost")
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

// MARK: - 7. A file the store writes but refuses to read

@Suite struct AdversarialReviewFileSize {

    /// The write path has no size check, the read path refuses anything over
    /// `maxFileBytes` and treats it as corrupt. Ids up to `maxItemIDBytes`
    /// (4,096) are accepted, so the caps allow a 20 MB file against an 8 MB
    /// read limit: the store then quarantines its own valid file at the next
    /// launch and starts empty.
    @Test func storeNeverWritesAFileItWillRefuseToRead() throws {
        let env = Env()
        let pad = String(repeating: "x", count: 3_900)
        for i in 0..<2_500 { env.store.recordPick(query: "", itemID: "/\(i)/\(pad)") }
        env.store.recordPick(query: "ch", itemID: chrome)
        env.store.recordPick(query: "ch", itemID: chrome)
        try env.store.flush()
        let size = try #require(env.storage.data?.count)
        #expect(size <= LearningTuning().maxFileBytes, "wrote \(size) bytes")
        let next = env.reopened()
        #expect(next.loadStatus == .loaded)
        #expect(next.learnedItems(for: "ch").overrideID == chrome)
    }
}
