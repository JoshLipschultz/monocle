import Foundation
import Synchronization
@testable import LearningKit

/// A clock the test moves by hand.
final class FakeClock: LearningClock {
    private let t: Mutex<Double>
    init(_ start: Double = 1_764_300_000) { t = Mutex(start) }  // late Nov 2025
    func now() -> Date { Date(timeIntervalSince1970: t.withLock { $0 }) }
    func advance(seconds: Double) { t.withLock { $0 += seconds } }
    func advance(days: Double) { advance(seconds: days * 86_400) }
    func set(_ v: Double) { t.withLock { $0 = v } }
}

/// In-memory storage that counts writes and can be made to fail.
final class MemoryStorage: LearningStorage {
    struct State {
        var data: Data?
        var writes = 0
        var failWrites = false
        var failReads = false
        var failQuarantine = false
        var quarantined: [String: Data] = [:]
    }
    let state: Mutex<State>
    init(_ data: Data? = nil) { state = Mutex(State(data: data)) }

    struct Failure: Error {}

    var data: Data? { state.withLock { $0.data } }
    var writes: Int { state.withLock { $0.writes } }
    var quarantined: [String: Data] { state.withLock { $0.quarantined } }
    func set(failWrites: Bool) { state.withLock { $0.failWrites = failWrites } }

    func read(maxBytes: Int) throws -> StorageReadResult {
        try state.withLock { s in
            if s.failReads { throw Failure() }
            guard let d = s.data else { return .absent }
            return d.count > maxBytes ? .tooLarge : .data(d)
        }
    }
    func write(_ data: Data) throws {
        try state.withLock { s in
            if s.failWrites { throw Failure() }
            s.data = data
            s.writes += 1
        }
    }
    func quarantine(tag: String) throws {
        try state.withLock { s in
            if s.failQuarantine { throw Failure() }
            if let d = s.data { s.quarantined[tag] = d }
            s.data = nil
        }
    }
    func discardQuarantined() throws {
        state.withLock { $0.quarantined.removeAll() }
    }
}

/// Holds scheduled work until the test runs it.
final class ManualScheduler: LearningScheduler {
    private let work = Mutex<[(TimeInterval, @Sendable () -> Void)]>([])
    func schedule(after seconds: TimeInterval, _ w: @escaping @Sendable () -> Void) {
        work.withLock { $0.append((seconds, w)) }
    }
    var pending: Int { work.withLock { $0.count } }
    var delays: [TimeInterval] { work.withLock { $0.map(\.0) } }
    func runAll() {
        let items = work.withLock { w -> [(TimeInterval, @Sendable () -> Void)] in
            let all = w
            w.removeAll()
            return all
        }
        for (_, w) in items { w() }
    }
}

struct Env {
    let clock = FakeClock()
    let storage: MemoryStorage
    let scheduler = ManualScheduler()
    let store: LearningStore

    init(tuning: LearningTuning = LearningTuning(), data: Data? = nil) {
        storage = MemoryStorage(data)
        store = LearningStore(storage: storage, clock: clock, scheduler: scheduler, tuning: tuning)
    }

    /// A store reading the same storage, as after a relaunch.
    func reopened(tuning: LearningTuning = LearningTuning()) -> LearningStore {
        LearningStore(storage: storage, clock: clock, scheduler: scheduler, tuning: tuning)
    }
}

extension LearningStore {
    /// Adjusts and returns the ids in final order.
    func ranked(_ query: String, _ cands: [Candidate]) -> [String] {
        var c = cands
        adjust(query: query, candidates: &c)
        return c.map(\.id)
    }
    func adjusted(_ query: String, _ cands: [Candidate]) -> [Candidate] {
        var c = cands
        adjust(query: query, candidates: &c)
        return c
    }
}

func cand(_ id: String, _ score: Double, _ kind: ItemKind = .app) -> Candidate {
    Candidate(id: id, textScore: score, kind: kind)
}

/// A unique temporary directory, removed by `cleanup()`.
struct TempDir {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LearningKitTests-\(UUID().uuidString)", isDirectory: true)
    }
    func cleanup() { try? FileManager.default.removeItem(at: url) }
}
