import Foundation
import Testing
import LearningKit

private func json(_ s: String) -> Data { Data(s.utf8) }

@Suite struct PersistenceTests {
    @Test func roundTripPreservesEverything() throws {
        var h = Harness()
        h.store.recordPick(query: "ch", item: "chrome")
        h.store.recordPick(query: "ch", item: "chrome")
        h.store.recordPick(query: "ch", item: "chess")
        h.clock.advance(days: 3)
        h.store.recordPick(query: "fi", item: "/Applications/Finder.app")
        h.store.recordPick(query: "", item: "usage-only")
        let picks = h.store.learnedPicks()
        let usage = h.store.usageEntries()
        try h.reload()
        #expect(h.store.loadOutcome == .loaded(queries: 2, items: 4))
        #expect(h.store.learnedPicks() == picks)
        let reloaded = h.store.usageEntries()
        #expect(reloaded.map(\.item) == usage.map(\.item))
        for (a, b) in zip(reloaded, usage) { #expect(abs(a.score - b.score) < 1e-3) }
        // Override and run state survived: chess (run 1) needs one more pick.
        #expect(h.store.recordPick(query: "ch", item: "chess") == PickOutcome(learned: true, runLength: 2, overrideItem: "chess"))
    }

    @Test func encodingIsDeterministicAndCompact() throws {
        let a = Harness(), b = Harness()
        for h in [a, b] {
            h.store.recordPick(query: "b", item: "2")
            h.store.recordPick(query: "a", item: "1")
            h.store.recordPick(query: "a", item: "3")
            try h.store.flush()
        }
        let da = (a.storage as! InMemoryLearningStorage).data!
        let db = (b.storage as! InMemoryLearningStorage).data!
        #expect(da == db)
        let text = String(decoding: da, as: UTF8.self)
        #expect(text.hasPrefix("{\"q\":[{\"k\":\"a\""))
        #expect(text.contains("\"v\":1"))
        #expect(!text.contains(" "))
    }

    @Test func emptyStorageAndZeroLengthFile() {
        #expect(Harness().store.loadOutcome == .empty)
        #expect(Harness(storage: InMemoryLearningStorage(data: Data())).store.loadOutcome == .empty)
    }

    @Test(arguments: [
        "{broken", "", "null", "[]", "{}", "\u{0}\u{1}\u{2}", "{\"v\":\"1\"}",
        "{\"v\":1}", "{\"v\":1,\"q\":{},\"u\":[]}", "{\"v\":1,\"q\":[{\"k\":5}],\"u\":[]}",
        "{\"v\":1,\"q\":[],\"u\":[{\"i\":\"a\",\"s\":1e999,\"t\":0}]}",
    ])
    func corruptBytesRecoverAndAreSetAsideNotOverwritten(_ text: String) throws {
        let storage = InMemoryLearningStorage(data: text.isEmpty ? Data([0xFF, 0xFE]) : json(text))
        let original = storage.data!
        let h = Harness(storage: storage)
        guard case .recovered = h.store.loadOutcome else {
            Issue.record("expected recovered, got \(h.store.loadOutcome) for \(text.debugDescription)")
            return
        }
        #expect(h.store.learnedPicks().isEmpty)
        // Works normally, and the first write sets the old bytes aside.
        h.store.recordPick(query: "ch", item: "chrome")
        try h.store.flush()
        #expect(storage.setAsideData == [original])
        #expect(storage.writeCount == 1)
        // Only once.
        h.store.recordPick(query: "ch", item: "chrome")
        try h.store.flush()
        #expect(storage.setAsideData.count == 1)
        #expect(LearningStore(config: h.config, storage: storage, clock: h.clock, scheduler: h.scheduler).loadOutcome
            == .loaded(queries: 1, items: 1))
    }

    @Test func randomAndTruncatedBytesNeverCrash() throws {
        let good = Harness()
        for i in 0..<20 { good.store.recordPick(query: "q\(i)", item: "item\(i)") }
        try good.store.flush()
        let data = (good.storage as! InMemoryLearningStorage).data!
        var generator = SystemRandomNumberGenerator()
        for cut in stride(from: 0, to: data.count, by: max(1, data.count / 40)) {
            _ = LearningStore(config: good.config, storage: InMemoryLearningStorage(data: data.prefix(cut)))
        }
        for _ in 0..<50 {
            var bytes = data
            for _ in 0..<5 { bytes[Int.random(in: 0..<bytes.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator) }
            let s = LearningStore(config: good.config, storage: InMemoryLearningStorage(data: bytes))
            var c = [Candidate(id: "item1", textScore: 1, kind: .file)]
            s.adjust(query: "q1", candidates: &c)
        }
    }

    @Test func unknownVersionIsSetAside() throws {
        let storage = InMemoryLearningStorage(data: json("{\"v\":2,\"whatever\":true}"))
        let h = Harness(storage: storage)
        #expect(h.store.loadOutcome == .recovered(reason: "unsupported format version 2"))
        h.store.recordPick(query: "a", item: "b")
        try h.store.flush()
        #expect(storage.setAsideData.count == 1)
    }

    @Test func damagedEntriesAreDroppedOneByOne() {
        let file = """
        {"v":1,"extra":"ignored","q":[
          {"k":"ok","o":"a","r":"a","n":2,"p":[{"i":"a","c":2,"t":800000000}]},
          {"k":"ok","p":[{"i":"dup-key","c":1,"t":800000000}]},
          {"k":"NotNormal","p":[{"i":"a","c":1,"t":800000000}]},
          {"k":"cafe\\u0301","p":[{"i":"a","c":1,"t":800000000}]},
          {"k":"","p":[{"i":"a","c":1,"t":800000000}]},
          {"k":"nopicks","p":[]},
          {"k":"badpicks","p":[{"i":"","c":1,"t":800000000},{"i":"z","c":0,"t":800000000},{"i":"z","c":-4,"t":800000000}]},
          {"k":"ghost","o":"missing","r":"missing","n":5,"p":[{"i":"x","c":1,"t":800000000},{"i":"x","c":9,"t":800000000}]},
          {"k":"neg","r":"y","n":-1,"p":[{"i":"y","c":3,"t":800000000}]}
        ],"u":[
          {"i":"a","s":2,"t":800000000},
          {"i":"a","s":9,"t":800000000},
          {"i":"","s":1,"t":800000000},
          {"i":"zero","s":0,"t":800000000},
          {"i":"neg","s":-1,"t":800000000}
        ]}
        """
        let h = Harness(storage: InMemoryLearningStorage(data: json(file)))
        #expect(h.store.loadOutcome == .loaded(queries: 3, items: 1))
        let picks = h.store.learnedPicks()
        #expect(Set(picks.map(\.query)) == ["ok", "ghost", "neg"])
        #expect(picks.first { $0.query == "ok" }!.isOverride)
        #expect(picks.first { $0.query == "ghost" }!.count == 1)  // duplicate dropped, first wins
        #expect(!picks.contains { $0.query == "ghost" && $0.isOverride })
        #expect(h.store.usageEntries().map(\.item) == ["a"])
        #expect(abs(h.store.usageEntries()[0].score - 2) < 0.1)
        // A run with a bad length is dropped: the next pick starts at 1.
        #expect(h.store.recordPick(query: "neg", item: "y").runLength == 1)
    }

    @Test func futureTimestampsAndHugeCountsAreClamped() {
        let clock = FakeClock()
        let now = clock.now().timeIntervalSinceReferenceDate
        let file = """
        {"v":1,"q":[{"k":"a","p":[{"i":"x","c":99999999999,"t":\(now + 1e9)}]}],
         "u":[{"i":"x","s":1e300,"t":\(now + 1e9)}]}
        """
        let h = Harness(storage: InMemoryLearningStorage(data: json(file)), clock: clock)
        let p = h.store.learnedPicks()[0]
        #expect(p.lastUsed == clock.now())
        #expect(p.count == 1_000_000)
        #expect(h.store.usageEntries()[0].score == 1_000_000)
        let c = h.candidates("a", [("x", 0, .file)])
        #expect(c[0].score.isFinite && c[0].usageBonus < margin)
    }

    @Test func readErrorDisablesWritesAndKeepsTheFile() throws {
        let storage = InMemoryLearningStorage(data: json("{\"v\":1,\"q\":[],\"u\":[]}"))
        storage.failReads(with: .unreadable("permission denied"))
        let h = Harness(storage: storage)
        #expect(h.store.loadOutcome == .readFailed(reason: "permission denied"))
        #expect(!h.store.writesEnabled)
        h.store.recordPick(query: "ch", item: "chrome")
        #expect(h.rank("ch", [("x", 50, .file), ("chrome", 45, .app)]).first == "chrome")
        try h.store.flush()
        h.scheduler.runAll()
        #expect(storage.writeCount == 0 && storage.setAsideData.isEmpty)
        #expect(h.scheduler.pending == 0)
    }

    @Test func tooLargeIsTreatedAsCorrupt() {
        let storage = InMemoryLearningStorage()
        storage.failReads(with: .tooLarge(bytes: 99_999_999))
        #expect(Harness(storage: storage).store.loadOutcome == .recovered(reason: "file too large (99999999 bytes)"))
    }
}

@Suite struct DebouncedWriteTests {
    @Test func burstOfPicksGivesOneDebouncedWrite() {
        let h = Harness()
        let storage = h.storage as! InMemoryLearningStorage
        for i in 0..<10 { h.store.recordPick(query: "q", item: "i\(i)") }
        #expect(h.scheduler.delays == [2])
        #expect(storage.writeCount == 0)
        #expect(h.store.hasUnsavedChanges)
        h.scheduler.runAll()
        #expect(storage.writeCount == 1)
        #expect(!h.store.hasUnsavedChanges)
        // The next mutation schedules a new write.
        h.store.recordPick(query: "q", item: "again")
        #expect(h.scheduler.delays == [2])
    }

    @Test func flushWritesAtOnceAndOnlyWhenDirty() throws {
        let h = Harness()
        let storage = h.storage as! InMemoryLearningStorage
        try h.store.flush()
        #expect(storage.writeCount == 0)
        h.store.recordPick(query: "q", item: "a")
        try h.store.flush()
        #expect(storage.writeCount == 1)
        h.scheduler.runAll()  // the debounced job finds nothing to do
        #expect(storage.writeCount == 1)
    }

    @Test func forgetAndResetWritePromptly() {
        let h = Harness()
        h.store.recordPick(query: "q", item: "a")
        h.scheduler.runAll()
        h.store.forget(query: "q", item: "a")
        #expect(h.scheduler.delays == [0])
        h.scheduler.runAll()
        h.store.resetAll()
        #expect(h.scheduler.delays == [0])
        h.store.resetAll()  // nothing left: no further write
        #expect(h.scheduler.delays == [0])
    }

    @Test func mutationDuringAWriteLeavesTheStoreDirty() {
        let storage = HookedStorage()
        let h = Harness(storage: storage)
        let store = h.store
        h.store.recordPick(query: "q", item: "a")
        storage.onWrite.withLock { $0 = { store.recordPick(query: "q", item: "b") } }
        h.scheduler.runAll()
        #expect(storage.inner.writeCount == 1)
        #expect(h.store.hasUnsavedChanges)
        h.scheduler.runAll()
        #expect(storage.inner.writeCount == 2)
        #expect(!h.store.hasUnsavedChanges)
    }

    @Test func failedWriteIsReportedAndRetried() throws {
        let h = Harness()
        let storage = h.storage as! InMemoryLearningStorage
        storage.failWrites("disk full")
        h.store.recordPick(query: "q", item: "a")
        h.scheduler.runAll()
        #expect(h.store.lastWriteError?.contains("disk full") == true)
        #expect(h.store.hasUnsavedChanges)
        #expect(throws: (any Error).self) { try h.store.flush() }
        storage.failWrites(nil)
        try h.store.flush()
        #expect(h.store.lastWriteError == nil)
        #expect(!h.store.hasUnsavedChanges)
    }

    @Test func pendingWriteAfterTheStoreIsReleasedIsDropped() {
        let scheduler = FakeScheduler()
        let storage = InMemoryLearningStorage()
        do {
            let store = LearningStore(config: makeConfig(), storage: storage, clock: FakeClock(), scheduler: scheduler)
            store.recordPick(query: "q", item: "a")
        }
        scheduler.runAll()
        #expect(storage.writeCount == 0)
    }

    @Test func realDispatchSchedulerWritesInTheBackground() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = FileLearningStorage(directory: dir)
        var config = makeConfig()
        config.debounceInterval = 0.01
        let store = LearningStore(config: config, storage: storage)
        store.recordPick(query: "ch", item: "chrome")
        for _ in 0..<200 where store.hasUnsavedChanges { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!store.hasUnsavedChanges)
        #expect(FileManager.default.fileExists(atPath: storage.fileURL.path))
    }
}

@Suite struct FileStorageTests {
    @Test func roundTripInATemporaryDirectory() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("nested/Monocle", isDirectory: true)
        let storage = FileLearningStorage(directory: dir)
        #expect(try storage.read() == nil)
        var h = Harness(storage: storage)
        #expect(h.store.loadOutcome == .empty)
        h.store.recordPick(query: "ch", item: "/Applications/Google Chrome.app")
        h.store.recordPick(query: "ch", item: "/Applications/Google Chrome.app")
        try h.reload()
        #expect(h.store.loadOutcome == .loaded(queries: 1, items: 1))
        #expect(h.rank("ch", [("/System/Applications/Chess.app", 100, .app),
                              ("/Applications/Google Chrome.app", 80, .app)]).first == "/Applications/Google Chrome.app")
        // No temporary files left behind by the atomic write.
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names == ["learning.json"])
    }

    @Test func setAsideKeepsABoundedNumberOfNumberedCopies() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = FileLearningStorage(directory: dir, keptCorruptCopies: 3)
        try storage.setAside()  // nothing there: no-op
        #expect(storage.corruptCopies().isEmpty)
        for i in 1...5 {
            try Data("garbage \(i)".utf8).write(to: storage.fileURL)
            let store = LearningStore(config: makeConfig(), storage: storage, clock: FakeClock(), scheduler: FakeScheduler())
            guard case .recovered = store.loadOutcome else { Issue.record("not recovered"); return }
            store.recordPick(query: "q", item: "a")
            try store.flush()
        }
        let copies = storage.corruptCopies()
        #expect(copies.map(\.number) == [3, 4, 5])
        #expect(try String(contentsOf: copies.last!.url, encoding: .utf8) == "garbage 5")
        #expect(try String(contentsOf: copies.first!.url, encoding: .utf8) == "garbage 3")
    }

    @Test func oversizedFileIsRefused() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = FileLearningStorage(directory: dir, maxBytes: 100)
        try Data(repeating: 0x20, count: 101).write(to: storage.fileURL)
        #expect(throws: LearningStorageReadError.tooLarge(bytes: 101)) { try storage.read() }
        let store = LearningStore(config: makeConfig(), storage: storage, clock: FakeClock(), scheduler: FakeScheduler())
        #expect(store.loadOutcome == .recovered(reason: "file too large (101 bytes)"))
        store.recordPick(query: "q", item: "a")
        try store.flush()
        #expect(storage.corruptCopies().count == 1)
    }

    @Test func unreadableFileIsAReadErrorNotCorruption() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = FileLearningStorage(directory: dir)
        // A directory where the file should be cannot be read as data.
        try FileManager.default.createDirectory(at: storage.fileURL, withIntermediateDirectories: true)
        let store = LearningStore(config: makeConfig(), storage: storage, clock: FakeClock(), scheduler: FakeScheduler())
        guard case .readFailed = store.loadOutcome else {
            Issue.record("expected readFailed, got \(store.loadOutcome)")
            return
        }
        store.recordPick(query: "q", item: "a")
        try store.flush()
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: storage.fileURL.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        #expect(storage.corruptCopies().isEmpty)
    }
}
