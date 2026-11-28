import Foundation
import Testing
@testable import LearningKit

@Suite struct Persistence {

    func json(_ s: String) -> Data { Data(s.utf8) }

    @Test func roundTripPreservesEverything() throws {
        let env = Env()
        let s = env.store
        s.recordPick(query: "ch", itemID: chrome)
        s.recordPick(query: "ch", itemID: chrome)
        s.recordPick(query: "ch", itemID: chess)  // run state: chess x1, owner chrome
        s.recordPick(query: "café", itemID: "/Users/me/Documents/café menu.pdf")
        s.recordPick(query: "", itemID: "/Applications/Safari.app")
        try s.flush()
        let t = env.reopened()
        #expect(t.loadStatus == .loaded)
        #expect(t.learnedPicks() == s.learnedPicks())
        #expect(t.usage().map(\.itemID) == s.usage().map(\.itemID))
        for (a, b) in zip(t.usage(), s.usage()) { #expect(abs(a.score - b.score) < 1e-3) }
        #expect(t.ranked("ch", chResults()) == s.ranked("ch", chResults()))
        // The run state survived: one more Chess pick takes the override.
        t.recordPick(query: "ch", itemID: chess)
        #expect(t.learnedItems(for: "ch").overrideID == chess)
    }

    @Test func roundTripThroughRealDirectoryStorage() throws {
        let dir = TempDir()
        defer { dir.cleanup() }
        let clock = FakeClock()
        let sched = ManualScheduler()
        let storage = DirectoryStorage(directory: dir.url.appendingPathComponent("nested"))
        let s = LearningStore(storage: storage, clock: clock, scheduler: sched)
        #expect(s.loadStatus == .noFile)
        s.recordPick(query: "ch", itemID: chrome)
        s.recordPick(query: "ch", itemID: chrome)
        sched.runAll()
        #expect(FileManager.default.fileExists(atPath: storage.fileURL.path))
        let t = LearningStore(storage: storage, clock: clock, scheduler: sched)
        #expect(t.loadStatus == .loaded)
        #expect(t.learnedItems(for: "ch").overrideID == chrome)
        // Compact JSON, version stamped.
        let text = try String(contentsOf: storage.fileURL, encoding: .utf8)
        #expect(text.contains("\"version\":1"))
        #expect(!text.contains("\n"))
        #expect(text.contains("/Applications/Google Chrome.app"))  // slashes not escaped
        // Only learning.json in the directory (atomic write leaves no temp file).
        let names = try FileManager.default.contentsOfDirectory(atPath: storage.directory.path)
        #expect(names == ["learning.json"])
    }

    @Test func realStorageQuarantinesCorruptFile() throws {
        let dir = TempDir()
        defer { dir.cleanup() }
        try FileManager.default.createDirectory(at: dir.url, withIntermediateDirectories: true)
        let storage = DirectoryStorage(directory: dir.url)
        try Data("{ not json".utf8).write(to: storage.fileURL)
        let s = LearningStore(storage: storage, clock: FakeClock(), scheduler: ManualScheduler())
        #expect(s.loadStatus == .corruptMovedAside)
        let aside = dir.url.appendingPathComponent("learning.corrupt.json")
        #expect(try Data(contentsOf: aside) == Data("{ not json".utf8))
        #expect(!FileManager.default.fileExists(atPath: storage.fileURL.path))
        // A second corruption rotates: the newest copy takes the plain name,
        // the first one is kept as .1. Only DirectoryStorage.quarantineCopies are kept.
        try Data("garbage 2".utf8).write(to: storage.fileURL)
        _ = LearningStore(storage: storage, clock: FakeClock(), scheduler: ManualScheduler())
        #expect(try Data(contentsOf: aside) == Data("garbage 2".utf8))
        let first = dir.url.appendingPathComponent("learning.corrupt.1.json")
        #expect(try Data(contentsOf: first) == Data("{ not json".utf8))
        for k in 3...5 {
            try Data("garbage \(k)".utf8).write(to: storage.fileURL)
            _ = LearningStore(storage: storage, clock: FakeClock(), scheduler: ManualScheduler())
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.url.path).sorted()
        #expect(names == ["learning.corrupt.1.json", "learning.corrupt.2.json", "learning.corrupt.json"])
        #expect(try Data(contentsOf: aside) == Data("garbage 5".utf8))
        #expect(try Data(contentsOf: dir.url.appendingPathComponent("learning.corrupt.2.json")) == Data("garbage 3".utf8))
        // Too large is refused without reading.
        var t = LearningTuning()
        t.maxFileBytes = 4
        try Data("{\"version\":1,\"items\":[],\"queries\":[]}".utf8).write(to: storage.fileURL)
        #expect(LearningStore(storage: storage, clock: FakeClock(), scheduler: ManualScheduler(), tuning: t).loadStatus
                == .corruptMovedAside)
    }

    @Test func debounceCoalescesWrites() throws {
        let env = Env()
        for i in 0..<50 { env.store.recordPick(query: "q\(i % 5)", itemID: "x\(i)") }
        #expect(env.scheduler.pending == 1)
        #expect(env.scheduler.delays == [2])
        #expect(env.storage.writes == 0)
        env.scheduler.runAll()
        #expect(env.storage.writes == 1)
        #expect(!env.store.hasUnsavedChanges)
        // Next change schedules again.
        env.store.recordPick(query: "q", itemID: "y")
        #expect(env.scheduler.pending == 1)
        try env.store.flush()
        #expect(env.storage.writes == 2)
        env.scheduler.runAll()  // timer after an explicit flush: nothing to write
        #expect(env.storage.writes == 2)
    }

    @Test func failedWriteStaysDirtyAndRetries() throws {
        let env = Env()
        env.storage.set(failWrites: true)
        env.store.recordPick(query: "q", itemID: "x")
        env.scheduler.runAll()
        #expect(env.store.hasUnsavedChanges)
        #expect(env.store.lastSaveError != nil)
        #expect(throws: MemoryStorage.Failure.self) { try env.store.flush() }
        env.storage.set(failWrites: false)
        env.store.recordPick(query: "q", itemID: "x")  // next change reschedules
        #expect(env.scheduler.pending == 1)
        env.scheduler.runAll()
        #expect(!env.store.hasUnsavedChanges)
        #expect(env.store.lastSaveError == nil)
        #expect(env.reopened().learnedPicks().first?.count == 2)
    }

    @Test func timerFiringAfterResetIsHarmless() {
        let env = Env()
        env.store.recordPick(query: "q", itemID: "x")
        env.store.resetAll()
        env.scheduler.runAll()
        let t = env.reopened()
        #expect(t.loadStatus == .loaded)
        #expect(t.learnedPicks().isEmpty)
    }

    @Test func storeReleasedBeforeTimerIsHarmless() {
        let storage = MemoryStorage()
        let sched = ManualScheduler()
        do {
            let s = LearningStore(storage: storage, clock: FakeClock(), scheduler: sched)
            s.recordPick(query: "q", itemID: "x")
        }
        sched.runAll()  // weak self: no crash, no write
        #expect(storage.writes == 0)
    }

    @Test func corruptDataIsMovedAsideAndStoreStartsEmpty() throws {
        for bad in ["", "null", "[]", "{}", "{\"version\":\"1\"}", "{\"version\":0,\"items\":[],\"queries\":[]}",
                    "{\"version\":1}", "{\"version\":1,\"items\":{},\"queries\":[]}", "\u{0}\u{1}\u{2}",
                    "{\"version\":1,\"items\":[],\"queries\":[]", String(repeating: "[", count: 10_000)] {
            let env = Env(data: json(bad))
            #expect(env.store.loadStatus == .corruptMovedAside, "input: \(bad.prefix(40))")
            #expect(env.storage.quarantined["corrupt"] == json(bad))
            #expect(env.store.learnedPicks().isEmpty)
            env.store.recordPick(query: "q", itemID: "x")
            try env.store.flush()
            #expect(env.reopened().loadStatus == .loaded)
        }
    }

    @Test func newerVersionIsPreserved() {
        let newer = json("{\"version\":7,\"whatever\":true}")
        let env = Env(data: newer)
        #expect(env.store.loadStatus == .newerVersionMovedAside(version: 7))
        #expect(env.storage.quarantined["v7"] == newer)
    }

    @Test func unreadableFileIsNeverOverwritten() throws {
        let storage = MemoryStorage(json("{\"version\":1,\"items\":[],\"queries\":[]}"))
        storage.state.withLock { $0.failReads = true; $0.failQuarantine = true }
        let s = LearningStore(storage: storage, clock: FakeClock(), scheduler: ManualScheduler())
        guard case .unreadable = s.loadStatus else { Issue.record("status \(s.loadStatus)"); return }
        s.recordPick(query: "q", itemID: "x")
        try s.flush()
        #expect(storage.writes == 0)
        // Corrupt + quarantine failing: also does not save.
        let s2Storage = MemoryStorage(json("junk"))
        s2Storage.state.withLock { $0.failQuarantine = true }
        let s2 = LearningStore(storage: s2Storage, clock: FakeClock(), scheduler: ManualScheduler())
        guard case .unreadable = s2.loadStatus else { Issue.record("status \(s2.loadStatus)"); return }
        s2.recordPick(query: "q", itemID: "x")
        try s2.flush()
        #expect(s2Storage.data == json("junk"))
    }

    @Test func malformedEntriesAreDroppedIndividually() {
        let now = FakeClock().now().timeIntervalSince1970
        let future = now + 10 * 86_400
        let file = """
        {"version":1,
         "items":[
           {"id":"a","u":2,"t":\(now)},
           {"id":"","u":1,"t":\(now)},
           {"id":"a","u":1,"t":\(now)},
           {"id":"b","u":-5,"t":\(now)},
           {"id":"c","u":1,"t":\(future)},
           {"nope":1},
           17,
           {"id":"d","u":1e400,"t":\(now)}
         ],
         "queries":[
           {"q":"ch","o":0,"l":0,"r":2,"p":[{"i":0,"n":3,"t":\(now)},{"i":99,"n":1,"t":\(now)},{"i":3,"n":0,"t":\(now)},{"i":0,"n":1,"t":\(now)},{"i":4,"n":1,"t":\(future)}]},
           {"q":"CH","p":[{"i":0,"n":1,"t":\(now)}]},
           {"q":"   ","p":[{"i":0,"n":1,"t":\(now)}]},
           {"q":"empty","p":[]},
           {"q":"badowner","o":3,"l":-1,"p":[{"i":0,"n":1,"t":\(now)}]},
           {"q":"Mixed  Case","p":[{"i":4,"n":2,"t":\(now)}]},
           {"q":"bad","p":"x"},
           "string"
         ]}
        """
        let env = Env(data: json(file))
        guard case .repaired(let n) = env.store.loadStatus else {
            Issue.record("status \(env.store.loadStatus)"); return
        }
        #expect(n >= 10)
        let picks = env.store.learnedPicks()
        #expect(picks.map(\.query).sorted() == ["badowner", "ch", "ch", "mixed case"])
        let ch = picks.filter { $0.query == "ch" }
        #expect(ch.first { $0.itemID == "a" }?.count == 3)
        #expect(ch.first { $0.itemID == "a" }?.isOverride == true)
        // Future timestamps clamped to now.
        #expect(ch.first { $0.itemID == "c" }!.lastUsed.timeIntervalSince1970 <= now)
        #expect(env.store.usage().first { $0.itemID == "c" }!.score <= 1)
        #expect(env.store.learnedItems(for: "badowner").overrideID == nil)
        // Repaired data is saved back (debounced).
        #expect(env.scheduler.pending == 1)
        env.scheduler.runAll()
        #expect(env.reopened().loadStatus == .loaded)
    }

    @Test func staleQueriesAreDroppedOnLoad() throws {
        let env = Env()
        env.store.recordPick(query: "old", itemID: "x")
        env.clock.advance(days: 300)
        env.store.recordPick(query: "new", itemID: "y")
        try env.store.flush()
        env.clock.advance(days: 100)  // "old" is now 400 days unused, "new" 100
        // Staleness is measured against the user's latest activity ("new", day
        // 300), so 100 days without the launcher do not count yet: "old" is
        // 300 days older than that and is kept.
        let t = env.reopened()
        #expect(t.learnedPicks().map(\.query) == ["new", "old"])
        // Once the user is active again (day 400), "old" is 400 days behind.
        t.recordPick(query: "sa", itemID: "z")
        try t.flush()
        let u = env.reopened()
        #expect(u.learnedPicks().map(\.query) == ["new", "sa"])
        // x: unreferenced, usage ~ 2^-13 < floor: dropped. y, z kept (referenced).
        #expect(Set(u.usage().map(\.itemID)) == ["y", "z"])
    }

    @Test func longAbsenceKeepsEverything() throws {
        let env = Env()
        env.store.recordPick(query: "ch", itemID: "chrome")
        env.store.recordPick(query: "ch", itemID: "chrome")
        try env.store.flush()
        env.clock.advance(days: 1_000)  // the launcher unused for almost 3 years
        let t = env.reopened()
        #expect(t.loadStatus == .loaded)
        #expect(t.learnedItems(for: "ch").overrideID == "chrome")
        // Usage still decays with real time.
        #expect(t.usage()[0].score < 0.001)
    }

    @Test func storedFutureTimestampsAreKeptButNeverShownAhead() throws {
        let env = Env()
        env.store.recordPick(query: "ch", itemID: "chrome")
        try env.store.flush()
        let real = env.clock.now().timeIntervalSince1970
        env.clock.set(real - 86_400)  // a launch with the clock one day behind
        let t = env.reopened()
        #expect(t.learnedPicks()[0].lastUsed.timeIntervalSince1970 == real - 86_400)
        #expect(t.usage()[0].lastUsed.timeIntervalSince1970 == real - 86_400)
        #expect(abs(t.usage()[0].score - 1) < 1e-12)  // never inflated above the stored value
        t.recordPick(query: "", itemID: "other")
        try t.flush()
        env.clock.set(real)
        let u = env.reopened()
        #expect(u.learnedPicks()[0].lastUsed.timeIntervalSince1970 == real)  // history not rewritten
    }
}

@Suite struct Bounds {
    @Test func picksPerQueryCapNeverEvictsOwner() {
        var t = LearningTuning()
        t.maxPicksPerQuery = 3
        let env = Env(tuning: t)
        let s = env.store
        s.recordPick(query: "q", itemID: "owner")
        s.recordPick(query: "q", itemID: "owner")
        for i in 0..<10 {
            env.clock.advance(seconds: 1)
            s.recordPick(query: "q", itemID: "other\(i)")
        }
        let picks = s.learnedPicks()
        #expect(picks.count == 3)
        #expect(picks.contains { $0.itemID == "owner" && $0.isOverride })
        #expect(picks.contains { $0.itemID == "other9" })  // the newest pick is kept
    }

    @Test func picksCapOfOneReplacesEvenTheOwner() {
        var t = LearningTuning()
        t.maxPicksPerQuery = 1
        let s = Env(tuning: t).store
        s.recordPick(query: "q", itemID: "a")
        s.recordPick(query: "q", itemID: "a")
        s.recordPick(query: "q", itemID: "b")
        #expect(s.learnedPicks().map(\.itemID) == ["b"])
        #expect(s.learnedItems(for: "q").overrideID == nil)
    }

    @Test func queryCapEvictsLeastRecentlyUsed() {
        var t = LearningTuning()
        t.maxQueries = 100
        let env = Env(tuning: t)
        for i in 0..<101 {
            env.clock.advance(seconds: 1)
            env.store.recordPick(query: "q\(i)", itemID: "item")
        }
        let queries = Set(env.store.learnedPicks().map(\.query))
        #expect(queries.count == 90)  // evicted down to 90% of the cap
        #expect(queries.contains("q100"))
        #expect(!queries.contains("q0"))
        // Index still consistent after renumbering.
        #expect(env.store.adjusted("q100", [cand("item", 0)])[0].learnedBoost > 0)
        #expect(env.store.adjusted("q0", [cand("item", 0)])[0].learnedBoost == 0)
    }

    @Test func itemCapEvictsUnreferencedLowUsageFirst() {
        var t = LearningTuning()
        t.maxItems = 50
        let env = Env(tuning: t)
        env.store.recordPick(query: "keep", itemID: "taught")
        for i in 0..<60 { env.store.recordPick(query: "", itemID: "u\(i)") }
        let ids = Set(env.store.usage().map(\.itemID))
        #expect(ids.count <= 50)
        #expect(ids.contains("taught"))
        #expect(env.store.learnedItems(for: "keep").boostedIDs == ["taught"])
    }

    @Test func fileSizeStaysBoundedAtTheCaps() throws {
        let env = Env()
        var rng = SystemRandomNumberGenerator()
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        for i in 0..<20_000 {
            let len = Int.random(in: 1...4, using: &rng)
            let q = String((0..<len).map { _ in letters.randomElement(using: &rng)! })
            env.store.recordPick(query: q, itemID: "/Users/me/Documents/projects/folder-\(i % 6_000)/file-\(i).txt")
        }
        try env.store.flush()
        let size = env.storage.data!.count
        #expect(size < LearningTuning().maxFileBytes / 4)
        #expect(env.store.usage().count <= LearningTuning().maxItems)
        print("[LearningKit] file at caps: \(size) bytes, \(env.store.learnedPicks().count) picks, \(env.store.usage().count) items")
        #expect(env.reopened().loadStatus == .loaded)
    }
}

@Suite struct PersistenceMore {
    @Test func loadTrimKeepsTheOverrideOwner() {
        var t = LearningTuning()
        t.maxPicksPerQuery = 2
        let now = FakeClock().now().timeIntervalSince1970
        let file = """
        {"version":1,"items":[{"id":"a","u":1,"t":\(now)},{"id":"b","u":1,"t":\(now)},{"id":"c","u":1,"t":\(now)}],
         "queries":[{"q":"q","o":2,"l":2,"r":2,"p":[{"i":0,"n":50,"t":\(now)},{"i":1,"n":40,"t":\(now)},{"i":2,"n":2,"t":\(now)}]}]}
        """
        let env = Env(tuning: t, data: Data(file.utf8))
        #expect(env.store.learnedItems(for: "q").overrideID == "c")
        #expect(Set(env.store.learnedPicks().map(\.itemID)) == ["a", "c"])
    }

    @Test func realSchedulerAndClockSaveToTempDirectory() async throws {
        let dir = TempDir()
        defer { dir.cleanup() }
        var t = LearningTuning()
        t.saveDebounce = 0.01
        let storage = DirectoryStorage(directory: dir.url)
        let s = LearningStore(storage: storage, tuning: t)  // SystemClock + DispatchScheduler
        s.recordPick(query: "ch", itemID: chrome)
        s.recordPick(query: "ch", itemID: chrome)
        var waited = 0
        while (s.hasUnsavedChanges || !FileManager.default.fileExists(atPath: storage.fileURL.path)) && waited < 200 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waited += 1
        }
        #expect(!s.hasUnsavedChanges)
        let reopened = LearningStore(storage: storage, tuning: t)
        #expect(reopened.loadStatus == .loaded)
        #expect(reopened.learnedItems(for: "ch").overrideID == chrome)
        let lastUsed = try #require(reopened.learnedPicks().first?.lastUsed)
        #expect(abs(lastUsed.timeIntervalSinceNow) < 120)
    }

    @Test func concurrentUseStaysConsistent() throws {
        let dir = TempDir()
        defer { dir.cleanup() }
        var t = LearningTuning()
        t.saveDebounce = 0.001
        t.maxQueries = 200
        t.maxItems = 300
        let storage = DirectoryStorage(directory: dir.url)
        let s = LearningStore(storage: storage, tuning: t)
        let ids = (0..<400).map { "/Applications/App \($0).app" }
        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            var rng = SeededRNG(seed: UInt64(worker + 1))
            for i in 0..<2_000 {
                let q = String("abcdef".randomElement(using: &rng)!) + String("ghij".randomElement(using: &rng)!)
                switch (worker + i) % 10 {
                case 0: s.forget(query: q, itemID: ids.randomElement(using: &rng)!)
                case 1: try? s.flush()
                case 2, 3, 4: s.recordPick(query: q, itemID: ids.randomElement(using: &rng)!)
                default:
                    var c = (0..<50).map { cand(ids[($0 * 7 + i) % ids.count], Double($0)) }
                    s.adjust(query: q, candidates: &c)
                    precondition(c.count == 50)
                    precondition(c.filter(\.isOverride).count <= 1)
                }
            }
        }
        try s.flush()
        let reopened = LearningStore(storage: storage, tuning: t)
        #expect(reopened.loadStatus == .loaded)
        func shape(_ ps: [LearnedPick]) -> [String] { ps.map { "\($0.query)|\($0.itemID)|\($0.count)|\($0.isOverride)" } }
        #expect(shape(reopened.learnedPicks()) == shape(s.learnedPicks()))
        #expect(reopened.usage().count <= 300)
        for p in reopened.learnedPicks() where p.isOverride {
            #expect(reopened.learnedItems(for: p.query).overrideID == p.itemID)
        }
    }
}
