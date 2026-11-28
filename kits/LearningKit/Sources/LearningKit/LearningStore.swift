import Foundation
import Synchronization

/// The launcher's memory of what the user picks: learned "typed this, picked
/// that" associations with a two-in-a-row hard override, weaker boosts for
/// neighbouring queries, and decayed global usage. Safe to use from any
/// thread; nothing is async.
///
/// - `adjust(query:candidates:)` runs per keystroke: a short lock, no I/O.
/// - `recordPick`, `forget…`, `resetAll` run when the user acts; they schedule
///   a write through the injected `LearningScheduler` and return at once.
/// - `init` reads storage synchronously; `flush()` writes synchronously.
///   Both belong off the keystroke path (init at launch, flush at quit).
///
/// Lifetime: scheduled writes hold the store weakly. Call `flush()` before
/// releasing the last reference, or a pending debounced write is dropped.
public final class LearningStore: Sendable {

    private struct State {
        var model: LearningModel
        /// Reused per keystroke: normalised query bytes.
        var queryBytes: [UInt8]
        /// Reused per keystroke: learned boosts by item.
        var boosts: [String: Double]
        var generation: UInt64 = 0
        var savedGeneration: UInt64 = 0
        var writePending = false
        var writesEnabled: Bool
        var needsSetAside: Bool
        var lastWriteError: String?
    }

    private let state: Mutex<State>
    /// Serialises writes (snapshot, encode, write) so they land in order.
    private let writeLock = Mutex(())
    private let storage: any LearningStorage
    private let clock: any LearningClock
    private let scheduler: any LearningScheduler

    /// The effective (sanitised) configuration.
    public let config: LearningConfig
    /// How loading went.
    public let loadOutcome: LoadOutcome

    /// Reads `storage` synchronously. Never throws: unreadable storage gives
    /// an empty store and is reported in `loadOutcome`.
    public init(
        config: LearningConfig,
        storage: any LearningStorage,
        clock: any LearningClock = SystemLearningClock(),
        scheduler: any LearningScheduler = DispatchLearningScheduler()
    ) {
        let config = config.sanitized
        self.config = config
        self.storage = storage
        self.clock = clock
        self.scheduler = scheduler
        let now = clock.now().timeIntervalSinceReferenceDate
        var model = LearningModel(config: config)
        var writesEnabled = true
        var needsSetAside = false
        let outcome: LoadOutcome
        switch Result(catching: { () throws(LearningStorageReadError) -> Data? in try storage.read() }) {
        case .success(let data?) where !data.isEmpty:
            switch Result(catching: { () throws(LearningDecodeError) -> LearningModel in
                try LearningCodec.decode(data, config: config, now: now)
            }) {
            case .success(let decoded):
                model = decoded
                outcome = .loaded(queries: decoded.queries.count, items: decoded.usage.count)
            case .failure(.unsupportedVersion(let v)):
                outcome = .recovered(reason: "unsupported format version \(v)")
                needsSetAside = true
            case .failure(.malformed(let reason)):
                outcome = .recovered(reason: reason)
                needsSetAside = true
            }
        case .success:
            outcome = .empty
        case .failure(.tooLarge(let bytes)):
            outcome = .recovered(reason: "file too large (\(bytes) bytes)")
            needsSetAside = true
        case .failure(.unreadable(let reason)):
            outcome = .readFailed(reason: reason)
            writesEnabled = false
        }
        self.loadOutcome = outcome
        var queryBytes: [UInt8] = []
        queryBytes.reserveCapacity(QueryNormalizer.maxInputBytes)
        var boosts: [String: Double] = [:]
        boosts.reserveCapacity(Self.boostCapacity(config))
        self.state = Mutex(State(
            model: model, queryBytes: queryBytes, boosts: boosts,
            writesEnabled: writesEnabled, needsSetAside: needsSetAside))
    }

    /// Most distinct items `gather` can produce, so the reused dictionary
    /// never grows on the keystroke path.
    private static func boostCapacity(_ c: LearningConfig) -> Int {
        (1 + c.maxCarryDistance + c.maxExtensionsScanned) * c.maxPicksPerQuery
    }

    // MARK: Keystroke path

    /// Re-scores and re-orders the engine's top-K in place.
    ///
    /// For each candidate: `score = textScore + learnedBonus + usageBonus`,
    /// where (with M = `clearTextMargin`)
    /// - `learnedBonus = M * boostWeight * b`, b in 0...1 the larger of the
    ///   exact-query boost and any neighbour boost (`carryFactor^distance`);
    /// - `usageBonus = M * usageWeight * s / (s + usageHalfSaturation)`, s the
    ///   decayed usage score; always below M.
    /// The override owner for this exact query, if present, is placed first
    /// with its score raised to at least one M above every other. The rest are
    /// ordered by score, then kind (app, file, other), then their incoming
    /// order (stable).
    ///
    /// Cost: normalising the query (in place, allocation-free for ASCII), a
    /// bounded set of hash probes for the query and its neighbours, two
    /// dictionary lookups per candidate (learned boosts, usage), one `exp2`
    /// per candidate with usage, and an in-place insertion sort (K² / 4
    /// comparisons on average; about 600 for K = 50, fewer when the input is
    /// nearly sorted). No heap allocation for ASCII queries, provided the
    /// caller's array is uniquely referenced (otherwise Swift copies it once).
    /// Measured figures are in the README.
    public func adjust(query: String, candidates: inout [Candidate]) {
        let now = clock.now().timeIntervalSinceReferenceDate
        state.withLock { s in
            let learnable = QueryNormalizer.normalize(query, into: &s.queryBytes)
            // Take the reused buffers out of `s` (no copy: they are swapped
            // and only retained), so nothing below overlaps an access to `s`.
            var boosts: [String: Double] = [:]
            swap(&boosts, &s.boosts)
            boosts.removeAll(keepingCapacity: true)
            let model = s.model
            var override: String?
            if learnable {
                let bytes = s.queryBytes
                override = bytes.withUnsafeBufferPointer { buf in
                    model.gather(buf, count: buf.count, now: now, into: &boosts)
                }
            }
            Self.score(&candidates, model: model, boosts: boosts, override: override, now: now)
            swap(&boosts, &s.boosts)
        }
        Self.sort(&candidates)
    }

    private static func score(_ candidates: inout [Candidate], model: LearningModel,
                              boosts: [String: Double], override: String?, now: Double) {
        let c = model.config
        let margin = c.clearTextMargin
        let learnedScale = margin * c.boostWeight
        let usageScale = margin * c.usageWeight
        let hasBoosts = !boosts.isEmpty
        var overrideIndex = -1
        var bestOther = -Double.infinity
        for i in candidates.indices {
            let id = candidates[i].id
            let text = candidates[i].textScore.isNaN ? -Double.infinity : candidates[i].textScore
            var learned = 0.0
            if hasBoosts, let b = boosts[id] { learned = learnedScale * b }
            var used = 0.0
            if let u = model.usage[id] {
                let sc = model.usageScore(u, now: now)
                used = usageScale * (sc / (sc + c.usageHalfSaturation))
            }
            candidates[i].learnedBonus = learned
            candidates[i].usageBonus = used
            candidates[i].score = text + learned + used
            candidates[i].isOverride = false
            if overrideIndex < 0, let override, id == override {
                overrideIndex = i
            } else if candidates[i].score > bestOther {
                bestOther = candidates[i].score
            }
        }
        if overrideIndex >= 0 {
            candidates[overrideIndex].isOverride = true
            if bestOther > -Double.infinity {
                candidates[overrideIndex].score = max(candidates[overrideIndex].score, bestOther + margin)
            }
        }
    }

    /// Stable in-place insertion sort: override first, then score descending,
    /// then kind. Allocation-free.
    private static func sort(_ candidates: inout [Candidate]) {
        @inline(__always)
        func before(_ a: Candidate, _ b: Candidate) -> Bool {
            if a.isOverride != b.isOverride { return a.isOverride }
            if a.score != b.score { return a.score > b.score }
            return a.kind.rawValue < b.kind.rawValue
        }
        guard candidates.count > 1 else { return }
        candidates.withUnsafeMutableBufferPointer { buf in
            for i in 1..<buf.count {
                var j = i
                while j > 0, before(buf[j], buf[j - 1]) {
                    buf.swapAt(j, j - 1)
                    j -= 1
                }
            }
        }
    }

    // MARK: Mutations

    /// Records that the user picked `item` after typing `query`. Call when a
    /// result is actioned (Return or an action from the Tab list), not on
    /// selection. Schedules a debounced write.
    @discardableResult
    public func recordPick(query: String, item: String) -> PickOutcome {
        let now = clock.now().timeIntervalSinceReferenceDate
        let key = QueryNormalizer.normalize(query)
        let (outcome, schedule) = state.withLock { s -> (PickOutcome, TimeInterval?) in
            let outcome = s.model.recordPick(key: key, item: item, now: now)
            guard outcome.learned || s.model.usage[item] != nil else { return (outcome, nil) }
            return (outcome, Self.noteMutation(&s, prompt: false, config: config))
        }
        if let schedule { scheduleWrite(after: schedule) }
        return outcome
    }

    /// The "Forget" action on a result: undoes what was learned about `item`
    /// for `query`, including its override, and by default for the learned
    /// queries within carry distance that would still boost it here. Usage
    /// is kept. Writes promptly. Returns whether anything was removed.
    @discardableResult
    public func forget(query: String, item: String, includingNeighbours: Bool = true) -> Bool {
        guard let key = QueryNormalizer.normalize(query), !key.isEmpty else { return false }
        return mutate { $0.forget(item: item, forKey: key, includingNeighbours: includingNeighbours) }
    }

    /// Removes every trace of `item` (all queries and usage). Writes promptly.
    @discardableResult
    public func forget(item: String) -> Bool {
        mutate { $0.forget(item: item) }
    }

    /// Removes every item for which `shouldRemove` returns true, for example
    /// items whose file no longer exists. `shouldRemove` runs under the store's
    /// lock: keep it cheap, or collect ids with `learnedPicks()` and
    /// `usageEntries()` first and call `forget(item:)`. Returns the count.
    @discardableResult
    public func removeItems(where shouldRemove: (String) -> Bool) -> Int {
        var count = 0
        _ = mutate { model in
            count = model.removeItems(where: shouldRemove)
            return count > 0
        }
        return count
    }

    /// Forgets everything. Writes promptly.
    public func resetAll() {
        _ = mutate { model in
            guard !model.isEmpty else { return false }
            model.removeAll()
            return true
        }
    }

    private func mutate(_ body: (inout LearningModel) -> Bool) -> Bool {
        let (changed, schedule) = state.withLock { s -> (Bool, TimeInterval?) in
            guard body(&s.model) else { return (false, nil) }
            return (true, Self.noteMutation(&s, prompt: true, config: config))
        }
        if let schedule { scheduleWrite(after: schedule) }
        return changed
    }

    /// Marks a change; returns the delay to schedule a write with, if needed.
    private static func noteMutation(_ s: inout State, prompt: Bool, config: LearningConfig) -> TimeInterval? {
        s.generation &+= 1
        guard s.writesEnabled else { return nil }
        if prompt { s.writePending = true; return 0 }
        if s.writePending { return nil }
        s.writePending = true
        return config.debounceInterval
    }

    private func scheduleWrite(after delay: TimeInterval) {
        scheduler.schedule(after: delay) { [weak self] in
            guard let self else { return }
            do {
                try self.write()
            } catch {
                self.state.withLock { $0.lastWriteError = String(describing: error) }
            }
        }
    }

    // MARK: Listing

    /// Every learned pair, most recently used first.
    public func learnedPicks() -> [LearnedPick] {
        state.withLock { $0.model }.learnedPicks()
    }

    /// Every item with usage, highest decayed score first.
    public func usageEntries() -> [UsageEntry] {
        let now = clock.now().timeIntervalSinceReferenceDate
        return state.withLock { $0.model }.usageEntries(now: now)
    }

    // MARK: Persistence

    /// True when there are changes not yet written.
    public var hasUnsavedChanges: Bool {
        state.withLock { $0.generation != $0.savedGeneration }
    }

    /// False when loading hit an I/O error and the store will not write.
    public var writesEnabled: Bool { state.withLock { $0.writesEnabled } }

    /// The error from the most recent failed background write, cleared by
    /// the next successful one. The data stays dirty and is retried on the
    /// next mutation or `flush()`.
    public var lastWriteError: String? { state.withLock { $0.lastWriteError } }

    /// Writes now if anything changed. Call at quit and before releasing the
    /// store. Throws the storage's error; a no-op when writes are disabled.
    public func flush() throws {
        try write()
    }

    private func write() throws {
        try writeLock.withLock { _ in
            let now = clock.now().timeIntervalSinceReferenceDate
            // O(1) snapshot under the lock (copy-on-write); pruning and
            // encoding happen on the copy, outside it, so a keystroke never
            // waits for them. The live model is pruned at the next launch.
            let snapshot = state.withLock { s -> (LearningModel, UInt64, Bool)? in
                s.writePending = false
                guard s.writesEnabled, s.generation != s.savedGeneration else { return nil }
                return (s.model, s.generation, s.needsSetAside)
            }
            guard let (snapshotModel, generation, needsSetAside) = snapshot else { return }
            var model = snapshotModel
            let pruned = model.prune(now: now)
            let data = try LearningCodec.encode(model)
            if needsSetAside {
                try storage.setAside()
                state.withLock { $0.needsSetAside = false }
            }
            try storage.write(data)
            // Adopt the pruned copy if nothing changed meanwhile, so expired
            // entries also leave memory in a long session. The swap is O(1);
            // the old model is released after the lock is dropped.
            var replacement = model
            state.withLock { s in
                s.savedGeneration = generation
                s.lastWriteError = nil
                if pruned > 0, s.generation == generation { swap(&s.model, &replacement) }
            }
        }
    }
}
