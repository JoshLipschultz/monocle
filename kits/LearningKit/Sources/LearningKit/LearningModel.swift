import Foundation

/// One item picked for one query.
struct PickRecord: Sendable, Equatable {
    var item: String
    var count: UInt32
    /// Seconds since the reference date.
    var last: Double
}

/// Everything learned for one exact normalised query.
struct QueryRecord: Sendable, Equatable {
    var picks: [PickRecord] = []
    /// The hard-override owner. Stored separately from the run so that one
    /// stray pick of another item does not take it away (anti-flapping).
    var override: String?
    /// The item of the current run of consecutive picks, and its length.
    var runItem: String?
    var runLength: UInt32 = 0

    var lastPicked: Double { picks.reduce(-Double.infinity) { max($0, $1.last) } }
}

/// Decayed global usage of one item: a single score and the time it was
/// last brought up to date, so nothing is recomputed on a schedule.
struct UsageRecord: Sendable, Equatable {
    var score: Double
    var last: Double
}

/// The pure learning model: no clock, no locks, no I/O. Time is passed in as
/// seconds since the reference date.
struct LearningModel: Sendable {
    let config: LearningConfig
    private(set) var queries: [String: QueryRecord] = [:]
    private(set) var usage: [String: UsageRecord] = [:]
    /// hash(key) -> keys with that hash (almost always one).
    private var exactIndex: [UInt64: [String]] = [:]
    /// hash(prefix of key that is 1...maxCarryDistance scalars shorter) -> keys.
    private var extensionIndex: [UInt64: [String]] = [:]

    /// Ceiling for stored pick counts, run lengths and usage scores. Far
    /// beyond any boost difference (the boost saturates after ~50 picks), and
    /// keeps hand-edited or corrupt files from overflowing `UInt32`.
    static let maxCount: UInt32 = 1_000_000

    init(config: LearningConfig) {
        self.config = config.sanitized
    }

    var isEmpty: Bool { queries.isEmpty && usage.isEmpty }

    // MARK: Index maintenance

    private mutating func index(_ key: String) {
        exactIndex[KeyBytes.hash(of: key), default: []].append(key)
        for length in KeyBytes.shorterPrefixLengths(key, maxDistance: config.maxCarryDistance) {
            extensionIndex[KeyBytes.hash(of: key, prefixLength: length), default: []].append(key)
        }
    }

    private mutating func unindex(_ key: String) {
        func drop(_ table: inout [UInt64: [String]], _ h: UInt64) {
            guard var bucket = table[h] else { return }
            bucket.removeAll { $0 == key }
            table[h] = bucket.isEmpty ? nil : bucket
        }
        drop(&exactIndex, KeyBytes.hash(of: key))
        for length in KeyBytes.shorterPrefixLengths(key, maxDistance: config.maxCarryDistance) {
            drop(&extensionIndex, KeyBytes.hash(of: key, prefixLength: length))
        }
    }

    private mutating func setRecord(_ record: QueryRecord?, for key: String) {
        let existed = queries[key] != nil
        queries[key] = record
        if record == nil, existed { unindex(key) }
        if record != nil, !existed { index(key) }
    }

    // MARK: Scoring helpers

    @inline(__always)
    func decay(_ age: Double, halfLife: Double) -> Double {
        if !halfLife.isFinite { return 1 }
        return exp2(-max(age, 0) / halfLife)
    }

    /// Boost in 0...1 for one pick record at `now`.
    @inline(__always)
    func boost(_ pick: PickRecord, now: Double) -> Double {
        let growth = 1 - pow(1 - config.boostGrowth, Double(pick.count))
        return growth * decay(now - pick.last, halfLife: config.boostHalfLife)
    }

    @inline(__always)
    func usageScore(_ record: UsageRecord, now: Double) -> Double {
        record.score * decay(now - record.last, halfLife: config.usageHalfLife)
    }

    // MARK: Keystroke path

    /// Collects learned boosts for the normalised query in `bytes[0..<count]`
    /// into `boosts` (item -> boost in 0...1, combined by maximum) and returns
    /// the override owner, if any. `boosts` must be empty on entry.
    ///
    /// Cost: one hash + bucket probe for the exact query, one per shorter
    /// neighbour (at most `maxCarryDistance`), one for longer neighbours
    /// (at most `maxExtensionsScanned` keys), and a dictionary update per
    /// learned item found. Allocation-free when `boosts` has spare capacity.
    func gather(_ bytes: UnsafeBufferPointer<UInt8>, count: Int, now: Double,
                into boosts: inout [String: Double]) -> String? {
        guard count > 0, count <= config.maxQueryBytes else { return nil }
        var override: String?

        @inline(__always)
        func add(_ record: QueryRecord, factor: Double) {
            for pick in record.picks {
                let value = boost(pick, now: now) * factor
                if value > (boosts[pick.item] ?? 0) { boosts[pick.item] = value }
            }
        }

        // Exact query.
        if let bucket = exactIndex[KeyBytes.hash(bytes, count)] {
            for key in bucket where KeyBytes.matches(key, bytes, count, exact: true) {
                if let record = queries[key] {
                    override = record.override
                    add(record, factor: 1)
                }
            }
        }
        let maxDistance = config.maxCarryDistance
        guard maxDistance > 0, config.carryFactor > 0 else { return override }

        // Shorter neighbours: prefixes of the query.
        var distance = 0
        var factor = 1.0
        var j = count - 1
        while j > 0, distance < maxDistance {
            if KeyBytes.isScalarStart(bytes[j]) {
                distance += 1
                factor *= config.carryFactor
                if let bucket = exactIndex[KeyBytes.hash(bytes, j)] {
                    for key in bucket where KeyBytes.matches(key, bytes, j, exact: true) {
                        if let record = queries[key] { add(record, factor: factor) }
                    }
                }
            }
            j -= 1
        }

        // Longer neighbours: learned queries that extend this one. The bucket
        // is in learning order, so the cap keeps the earliest-learned
        // extensions when there are more than `maxExtensionsScanned`.
        if let bucket = extensionIndex[KeyBytes.hash(bytes, count)] {
            var scanned = 0
            for key in bucket {
                if scanned >= config.maxExtensionsScanned { break }
                scanned += 1
                guard KeyBytes.matches(key, bytes, count, exact: false) else { continue }
                let d = KeyBytes.scalarCount(key, from: count)
                guard d >= 1, d <= maxDistance, let record = queries[key] else { continue }
                add(record, factor: pow(config.carryFactor, Double(d)))
            }
        }
        return override
    }

    // MARK: Mutations

    /// Records a pick. `key` is the normalised query (nil or empty: usage only).
    mutating func recordPick(key: String?, item: String, now: Double) -> PickOutcome {
        guard !item.isEmpty, item.utf8.count <= config.maxItemIDBytes, now.isFinite else {
            return PickOutcome(learned: false, runLength: 0, overrideItem: nil)
        }
        // Usage.
        if var u = usage[item] {
            u.score = min(usageScore(u, now: now) + 1, Double(Self.maxCount))
            u.last = max(u.last, now)
            usage[item] = u
        } else {
            usage[item] = UsageRecord(score: 1, last: now)
            if usage.count > config.maxUsageItems { evictUsage(now: now) }
        }

        guard let key, !key.isEmpty, key.utf8.count <= config.maxQueryBytes else {
            return PickOutcome(learned: false, runLength: 0, overrideItem: nil)
        }
        var record = queries[key] ?? QueryRecord()
        if let i = record.picks.firstIndex(where: { $0.item == item }) {
            record.picks[i].count = min(record.picks[i].count &+ 1, Self.maxCount)
            record.picks[i].last = max(record.picks[i].last, now)
        } else {
            record.picks.append(PickRecord(item: item, count: 1, last: now))
        }
        if record.runItem == item {
            record.runLength = min(record.runLength &+ 1, Self.maxCount)
        } else {
            record.runItem = item
            record.runLength = 1
        }
        if record.runLength >= UInt32(config.overrideRunLength) {
            record.override = item
        }
        trimPicks(&record)
        let isNew = queries[key] == nil
        setRecord(record, for: key)
        if isNew, queries.count > config.maxQueries { evictQueries() }
        return PickOutcome(learned: true, runLength: Int(record.runLength), overrideItem: record.override)
    }

    /// Drops the least recently picked items beyond `maxPicksPerQuery`,
    /// never the override owner or the current run's item.
    private func trimPicks(_ record: inout QueryRecord) {
        while record.picks.count > config.maxPicksPerQuery {
            var victim: Int?
            for (i, p) in record.picks.enumerated() where p.item != record.override && p.item != record.runItem {
                if victim == nil || p.last < record.picks[victim!].last { victim = i }
            }
            guard let victim else { return }
            record.picks.remove(at: victim)
        }
    }

    private mutating func evictQueries() {
        let target = max(1, config.maxQueries - max(1, config.maxQueries / 10))
        var ranked: [(key: String, last: Double)] = queries.map { (key: $0.key, last: $0.value.lastPicked) }
        ranked.sort { a, b in a.last != b.last ? a.last < b.last : a.key < b.key }
        for victim in ranked.prefix(queries.count - target) { setRecord(nil, for: victim.key) }
    }

    private mutating func evictUsage(now: Double) {
        let target = max(1, config.maxUsageItems - max(1, config.maxUsageItems / 10))
        var ranked: [(item: String, score: Double)] = usage.map { (item: $0.key, score: usageScore($0.value, now: now)) }
        ranked.sort { a, b in a.score != b.score ? a.score < b.score : a.item < b.item }
        for victim in ranked.prefix(usage.count - target) { usage[victim.item] = nil }
    }

    /// Removes `item` from the record for `key`. Returns whether it changed.
    private mutating func remove(item: String, fromQuery key: String) -> Bool {
        guard var record = queries[key] else { return false }
        let before = record
        record.picks.removeAll { $0.item == item }
        if record.override == item { record.override = nil }
        if record.runItem == item { record.runItem = nil; record.runLength = 0 }
        guard record != before else { return false }
        setRecord(record.picks.isEmpty ? nil : record, for: key)
        return true
    }

    /// Forgets `item` for the normalised query `key` and, if asked, for the
    /// learned queries that carry a boost to it. Usage is kept.
    mutating func forget(item: String, forKey key: String, includingNeighbours: Bool) -> Bool {
        var changed = remove(item: item, fromQuery: key)
        guard includingNeighbours, config.maxCarryDistance > 0 else { return changed }
        let bytes = Array(key.utf8)
        for length in KeyBytes.shorterPrefixLengths(key, maxDistance: config.maxCarryDistance) {
            let prefix = String(decoding: bytes[0..<length], as: UTF8.self)
            changed = remove(item: item, fromQuery: prefix) || changed
        }
        let longer = bytes.withUnsafeBufferPointer { buf -> [String] in
            (extensionIndex[KeyBytes.hash(buf, buf.count)] ?? []).filter {
                KeyBytes.matches($0, buf, buf.count, exact: false)
                    && (1...config.maxCarryDistance).contains(KeyBytes.scalarCount($0, from: buf.count))
            }
        }
        for other in longer { changed = remove(item: item, fromQuery: other) || changed }
        return changed
    }

    /// Removes every trace of `item`, usage included.
    mutating func forget(item: String) -> Bool {
        var changed = usage.removeValue(forKey: item) != nil
        for key in Array(queries.keys) { changed = remove(item: item, fromQuery: key) || changed }
        return changed
    }

    /// Removes every item for which `shouldRemove` is true. Returns the count.
    mutating func removeItems(where shouldRemove: (String) -> Bool) -> Int {
        var items = Set(usage.keys)
        for record in queries.values { for p in record.picks { items.insert(p.item) } }
        var removed = 0
        for item in items where shouldRemove(item) {
            if forget(item: item) { removed += 1 }
        }
        return removed
    }

    mutating func removeAll() {
        queries = [:]
        usage = [:]
        exactIndex = [:]
        extensionIndex = [:]
    }

    /// Drops expired picks and faded usage, and enforces the size bounds.
    /// Returns how many entries were removed.
    @discardableResult
    mutating func prune(now: Double) -> Int {
        var removed = 0
        let lifetime = config.learnedLifetime
        if lifetime.isFinite {
            for (key, record) in queries {
                var r = record
                r.picks.removeAll { now - $0.last > lifetime }
                if r.picks.count == record.picks.count { continue }
                removed += record.picks.count - r.picks.count
                if let o = r.override, !r.picks.contains(where: { $0.item == o }) { r.override = nil }
                if let ri = r.runItem, !r.picks.contains(where: { $0.item == ri }) { r.runItem = nil; r.runLength = 0 }
                setRecord(r.picks.isEmpty ? nil : r, for: key)
            }
        }
        for (item, u) in usage where usageScore(u, now: now) < config.minimumUsageScore {
            usage[item] = nil
            removed += 1
        }
        if queries.count > config.maxQueries {
            let before = queries.count
            evictQueries()
            removed += before - queries.count
        }
        if usage.count > config.maxUsageItems {
            let before = usage.count
            evictUsage(now: now)
            removed += before - usage.count
        }
        return removed
    }

    // MARK: Loading

    /// Inserts a decoded record, used only by the decoder. Bad entries have
    /// already been filtered.
    mutating func insertDecoded(key: String, record: QueryRecord) {
        setRecord(record, for: key)
    }

    mutating func insertDecodedUsage(item: String, record: UsageRecord) {
        usage[item] = record
    }

    // MARK: Listing

    func learnedPicks() -> [LearnedPick] {
        var result: [LearnedPick] = []
        for (key, record) in queries {
            for p in record.picks {
                result.append(LearnedPick(
                    query: key, item: p.item, count: Int(p.count),
                    lastUsed: Date(timeIntervalSinceReferenceDate: p.last),
                    isOverride: record.override == p.item))
            }
        }
        return result.sorted {
            if $0.lastUsed != $1.lastUsed { return $0.lastUsed > $1.lastUsed }
            if $0.query != $1.query { return $0.query < $1.query }
            return $0.item < $1.item
        }
    }

    func usageEntries(now: Double) -> [UsageEntry] {
        usage.map {
            UsageEntry(item: $0.key, score: usageScore($0.value, now: now),
                       lastUsed: Date(timeIntervalSinceReferenceDate: $0.value.last))
        }
        .sorted { $0.score != $1.score ? $0.score > $1.score : $0.item < $1.item }
    }
}
