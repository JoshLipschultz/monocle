import Foundation
import Synchronization
import LearningKit

/// A clock the test moves by hand.
final class FakeClock: LearningClock {
    private let time: Mutex<Date>
    init(_ start: Date = Date(timeIntervalSinceReferenceDate: 800_000_000)) { time = Mutex(start) }
    func now() -> Date { time.withLock { $0 } }
    func advance(days: Double) { time.withLock { $0 = $0.addingTimeInterval(days * 86_400) } }
    func advance(seconds: Double) { time.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

/// A scheduler that only records work until the test runs it.
final class FakeScheduler: LearningScheduler {
    private let jobs = Mutex<[(delay: TimeInterval, work: @Sendable () -> Void)]>([])
    func schedule(after delay: TimeInterval, _ work: @escaping @Sendable () -> Void) {
        jobs.withLock { $0.append((delay, work)) }
    }
    var delays: [TimeInterval] { jobs.withLock { $0.map(\.delay) } }
    var pending: Int { jobs.withLock { $0.count } }
    /// Runs and removes every job scheduled so far.
    func runAll() {
        let now = jobs.withLock { j -> [(delay: TimeInterval, work: @Sendable () -> Void)] in
            defer { j.removeAll() }
            return j
        }
        for job in now { job.work() }
    }
}

/// Storage that calls `onWrite` while a write is in progress.
final class HookedStorage: LearningStorage {
    let inner = InMemoryLearningStorage()
    let onWrite = Mutex<(@Sendable () -> Void)?>(nil)
    func read() throws(LearningStorageReadError) -> Data? { try inner.read() }
    func write(_ data: Data) throws {
        let hook = onWrite.withLock { h -> (@Sendable () -> Void)? in defer { h = nil }; return h }
        hook?()
        try inner.write(data)
    }
    func setAside() throws { try inner.setAside() }
}

/// Margin used by every test: text scores are on a 0...100-ish scale and a
/// difference of 10 is "clearly better".
let margin = 10.0

func makeConfig(_ edit: (inout LearningConfig) -> Void = { _ in }) -> LearningConfig {
    var c = LearningConfig(clearTextMargin: margin)
    edit(&c)
    return c
}

struct Harness {
    let clock: FakeClock
    let scheduler: FakeScheduler
    let storage: any LearningStorage
    let config: LearningConfig
    var store: LearningStore

    init(storage: any LearningStorage = InMemoryLearningStorage(),
         clock: FakeClock = FakeClock(),
         config: LearningConfig = makeConfig()) {
        self.clock = clock
        self.scheduler = FakeScheduler()
        self.storage = storage
        self.config = config
        self.store = LearningStore(config: config, storage: storage, clock: clock, scheduler: scheduler)
    }

    /// Flushes and builds a fresh store over the same storage and clock.
    mutating func reload() throws {
        try store.flush()
        store = LearningStore(config: config, storage: storage, clock: clock, scheduler: scheduler)
    }

    /// Ranks `rows` (id, text score, kind) for `query` and returns the ids.
    func rank(_ query: String, _ rows: [(String, Double, ItemKind)]) -> [String] {
        var c = rows.map { Candidate(id: $0.0, textScore: $0.1, kind: $0.2) }
        store.adjust(query: query, candidates: &c)
        return c.map(\.id)
    }

    func candidates(_ query: String, _ rows: [(String, Double, ItemKind)]) -> [Candidate] {
        var c = rows.map { Candidate(id: $0.0, textScore: $0.1, kind: $0.2) }
        store.adjust(query: query, candidates: &c)
        return c
    }
}

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("LearningKitTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
