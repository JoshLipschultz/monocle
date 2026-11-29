import Foundation
import Synchronization

/// One learned (query, item) association, for a settings screen.
public struct LearnedPick: Sendable, Equatable, Hashable {
    /// The normalised query ("ch").
    public var query: String
    public var itemID: String
    /// Times this item was picked for this query.
    public var count: Int
    public var lastUsed: Date
    /// True if this item is the hard override (ranked first) for this query.
    public var isOverride: Bool
}

/// Global usage of one item, for a settings screen.
public struct ItemUsage: Sendable, Equatable, Hashable {
    public var itemID: String
    /// Decayed use count now (one use counts 1, halving every half-life).
    public var score: Double
    public var lastUsed: Date
}

/// What the store would promote for a query: the adapter makes sure these
/// ids are in the top-K it passes to `adjust` (the engine may not rank a
/// learned item in its top 50 for a one-letter query).
public struct LearnedItems: Sendable, Equatable {
    /// The hard override for this exact query, if any.
    public var overrideID: String?
    /// Items with a learned boost for this query or a neighbour, strongest first
    /// (includes the override).
    public var boostedIDs: [String]
}

/// The launcher's memory of what the user picks. Thread-safe; every method
/// takes a short internal lock. See README.md for the model.
public final class LearningStore: Sendable {
    public let tuning: LearningTuning
    /// What happened when the file was read at start-up.
    public let loadStatus: LoadStatus

    private let model: Mutex<Model>
    private let writeLock = Mutex(())
    private let storage: any LearningStorage
    private let clock: any LearningClock
    private let scheduler: any LearningScheduler

    /// Creates the store and reads its file synchronously (call off the main
    /// thread at launch if the file might be large; typical files are KBs).
    public init(storage: any LearningStorage,
                clock: any LearningClock = SystemClock(),
                scheduler: any LearningScheduler = DispatchScheduler(),
                tuning: LearningTuning = LearningTuning()) {
        self.tuning = tuning
        self.storage = storage
        self.clock = clock
        self.scheduler = scheduler
        let now = clock.now().timeIntervalSince1970
        var m = Model(tuning: tuning)
        var status: LoadStatus
        do {
            switch try storage.read(maxBytes: tuning.maxFileBytes) {
            case .absent:
                status = .noFile
            case .tooLarge:
                status = .corruptMovedAside
            case .data(let data):
                switch Codec.decode(data, tuning: tuning, now: now) {
                case .ok(let loaded, let dropped):
                    m = loaded
                    status = dropped == 0 ? .loaded : .repaired(droppedEntries: dropped)
                    if dropped > 0 { m.dirty = true }
                case .corrupt:
                    status = .corruptMovedAside
                case .newer(let v):
                    status = .newerVersionMovedAside(version: v)
                }
            }
        } catch {
            status = .unreadable(reason: String(describing: error))
        }
        switch status {
        case .corruptMovedAside, .newerVersionMovedAside:
            let tag: String
            if case .newerVersionMovedAside(let v) = status { tag = "v\(v)" } else { tag = "corrupt" }
            do { try storage.quarantine(tag: tag) } catch {
                status = .unreadable(reason: "could not move aside: \(error)")
            }
        default: break
        }
        if case .unreadable = status { m.persistenceDisabled = true }
        self.loadStatus = status
        self.model = Mutex(m)
        if m.dirty { scheduleSave() }
    }

    // MARK: Hot path

    /// Re-scores the engine's top-K for `query` and sorts it into final order.
    ///
    /// For each candidate: `score = textScore + learnedBoost + usageBonus`,
    /// where `learnedBoost` is the strongest of the exact query's pick boost and
    /// the weaker carried boosts from its prefixes/extensions, and `usageBonus`
    /// (< one unit) is the global frecency tie-breaker. The item that is the
    /// hard override for this exact query (if present) goes first. Ties break
    /// on `kind`, then on the incoming order.
    ///
    /// Cost (K = 50, ASCII query): one key normalisation into a stack buffer,
    /// one trie walk (at most 256 nodes by default), one byte-wise id hash
    /// lookup per candidate (same cost for NFD ids), integer compares
    /// against at most (1 + maxNeighbourQueries) x maxPicksPerQuery picks, and
    /// an in-place insertion sort. No heap allocation once the store is warm
    /// and `candidates` is uniquely referenced (else one copy-on-write).
    /// Non-ASCII queries allocate during normalisation; K > 64 uses the
    /// standard library sort.
    public func adjust(query: String, candidates: inout [Candidate]) {
        let now = clock.now().timeIntervalSince1970
        QueryNormalizer.withNormalized(query) { key in
            model.withLock { m in m.adjust(key: key, candidates: &candidates, now: now) }
        }
    }

    // MARK: Recording

    /// Records that the user picked `itemID` after typing `query`. Updates the
    /// pick count, the run/override state for the exact query, and the item's
    /// global usage. An empty query updates usage only. Schedules a save.
    public func recordPick(query: String, itemID: String) {
        let now = clock.now().timeIntervalSince1970
        let changed = QueryNormalizer.withNormalized(query) { key in
            model.withLock { m in m.recordPick(key: key, id: itemID, now: now) }
        }
        if changed { markDirty() }
    }

    /// The override and boosted ids for `query` (allocates; once per keystroke
    /// at most, before asking the engine for its top-K).
    public func learnedItems(for query: String) -> LearnedItems {
        QueryNormalizer.withNormalized(query) { key in
            model.withLock { m -> LearnedItems in
                let owner = m.collectContributions(key)
                var best: [Int32: Double] = [:]
                for c in m.contrib {
                    for p in m.queries[Int(c.query)].picks {
                        let b = (1 - exp2(-Double(p.count))) * c.factor
                        best[p.item] = max(best[p.item] ?? 0, b)
                    }
                }
                let ordered = best.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                return LearnedItems(overrideID: owner >= 0 ? m.items[Int(owner)].id : nil,
                                    boostedIDs: ordered.map { m.items[Int($0.key)].id })
            }
        }
    }

    // MARK: Forgetting

    /// Forgets that `itemID` was picked for exactly `query` (its boost and, if
    /// it was the override, the override). Global usage is kept, and so are
    /// picks of the item under neighbouring queries, which may still carry a
    /// weaker boost to `query`. Returns false if there was no such pick (e.g.
    /// the row was boosted only by a neighbour): the adapter can then offer
    /// `forget(itemID:)` instead.
    @discardableResult
    public func forget(query: String, itemID: String) -> Bool {
        let now = clock.now().timeIntervalSince1970
        let changed = QueryNormalizer.withNormalized(query) { key in
            model.withLock { m in m.forget(key: key, id: itemID, now: now) }
        }
        if changed { markDirty() }
        return changed
    }

    /// Forgets `itemID` everywhere: every query's pick of it and its usage.
    public func forget(itemID: String) {
        forget(itemIDs: [itemID])
    }

    /// Forgets only that `itemID` was used: its usage record is cleared (score 0, never used),
    /// and every learned pick of it stays, so what was typed to find it still finds it. For a
    /// "recently used" list: removing an item from it must not undo its ranking.
    public func forgetUsage(itemID: String) {
        let now = clock.now().timeIntervalSince1970
        if model.withLock({ $0.forgetUsage(id: itemID, now: now) }) { markDirty() }
    }

    /// Forgets several items everywhere (e.g. ones the index reports deleted).
    public func forget(itemIDs: Set<String>) {
        let now = clock.now().timeIntervalSince1970
        if model.withLock({ $0.forget(ids: itemIDs, now: now) }) { markDirty() }
    }

    /// Forgets every stored item for which `isGone` returns true. `isGone` runs
    /// outside the lock, so it may do I/O (e.g. check that a path exists).
    public func forgetItems(where isGone: (String) -> Bool) {
        let ids = model.withLock { m in m.items.map(\.id) }
        let gone = Set(ids.filter(isGone))
        if !gone.isEmpty { forget(itemIDs: gone) }
    }

    /// Forgets everything, including any moved-aside (quarantined) copies of
    /// old files, since they hold the user's typed queries. The empty store is
    /// saved through the normal debounce. Returns the error from removing the
    /// quarantined copies, if any (the in-memory reset happens regardless).
    @discardableResult
    public func resetAll() -> (any Error)? {
        model.withLock { $0.reset() }
        markDirty()
        do { try storage.discardQuarantined() } catch { return error }
        return nil
    }

    // MARK: Listing

    /// Every learned (query, item) pair, by query then count (highest first).
    /// Dates are never later than now (a timestamp stored by a launch whose
    /// clock was ahead is shown as now).
    public func learnedPicks() -> [LearnedPick] {
        let now = clock.now().timeIntervalSince1970
        return model.withLock { m in
            var out: [LearnedPick] = []
            for q in m.queries {
                for p in q.picks {
                    out.append(LearnedPick(query: q.key, itemID: m.items[Int(p.item)].id, count: Int(p.count),
                                           lastUsed: Date(timeIntervalSince1970: min(p.lastUsed, now)),
                                           isOverride: p.item == q.owner))
                }
            }
            return out.sorted {
                if $0.query != $1.query { return $0.query < $1.query }
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.itemID < $1.itemID
            }
        }
    }

    /// Global usage of every remembered item, highest score first.
    public func usage() -> [ItemUsage] {
        let now = clock.now().timeIntervalSince1970
        return model.withLock { m in
            m.items.map { ItemUsage(itemID: $0.id, score: m.decayedUsage($0, now: now),
                                    lastUsed: Date(timeIntervalSince1970: min($0.usageAt, now))) }
                .sorted { $0.score != $1.score ? $0.score > $1.score : $0.itemID < $1.itemID }
        }
    }

    // MARK: Persistence

    /// True if a change has not been handed to storage yet (false while the
    /// latest snapshot is being written; true again if that write fails).
    public var hasUnsavedChanges: Bool { model.withLock { $0.dirty } }

    /// The error from the last failed background save, if the latest save failed.
    public var lastSaveError: String? { model.withLock { $0.lastSaveError } }

    /// Writes pending changes now (call on quit). Throws the storage error; the
    /// changes then stay pending and are retried on the next save.
    public func flush() throws {
        try writeLock.withLock { _ in
            let snapshot: Model? = model.withLock { m in
                m.saveScheduled = false
                guard m.dirty, !m.persistenceDisabled else { return nil }
                m.dirty = false
                // Copy-on-write: shares the arrays until the next mutation.
                // Drop the copy's hold on the hot-path scratch buffers so an
                // `adjust` during the write does not copy them.
                var copy = m
                copy.contrib = []
                copy.bfs = []
                return copy
            }
            guard let snapshot else { return }
            do {
                try storage.write(Codec.encode(fitting: snapshot, maxBytes: tuning.maxFileBytes,
                                               now: clock.now().timeIntervalSince1970))
                model.withLock { $0.lastSaveError = nil }
            } catch {
                model.withLock { m in
                    m.dirty = true
                    m.lastSaveError = String(describing: error)
                }
                throw error
            }
        }
    }

    private func markDirty() {
        let schedule = model.withLock { m -> Bool in
            m.dirty = true
            guard !m.saveScheduled, !m.persistenceDisabled else { return false }
            m.saveScheduled = true
            return true
        }
        if schedule { scheduleSave() }
    }

    private func scheduleSave() {
        model.withLock { $0.saveScheduled = true }
        scheduler.schedule(after: max(0, tuning.saveDebounce)) { [weak self] in
            try? self?.flush()
        }
    }
}
