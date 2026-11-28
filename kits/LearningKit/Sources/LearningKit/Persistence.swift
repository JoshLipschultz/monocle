import Foundation

/// What happened when the store read its file at start-up.
public enum LoadStatus: Sendable, Equatable {
    /// No file yet; the store starts empty.
    case noFile
    /// The file was read in full.
    case loaded
    /// The file was read, but invalid entries were dropped (counted here).
    case repaired(droppedEntries: Int)
    /// The file was not valid JSON of this schema (or too large). It was moved
    /// aside as `learning.corrupt.json` and the store starts empty.
    case corruptMovedAside
    /// The file was written by a newer schema version. It was moved aside as
    /// `learning.v<N>.json` (so a downgrade never destroys it) and the store
    /// starts empty.
    case newerVersionMovedAside(version: Int)
    /// The file could not be read or moved aside. The store starts empty and
    /// does not save, so it never overwrites data it could not read.
    case unreadable(reason: String)
}

// Schema v1 (compact JSON; short keys because the file is never edited by hand):
// {
//   "version": 1,
//   "items":   [ { "id": "/Applications/Chess.app", "u": 2.5, "t": 1764300000 } ],
//   "queries": [ { "q": "ch", "o": 0, "l": 0, "r": 2,
//                  "p": [ { "i": 0, "n": 3, "t": 1764300000 } ] } ]
// }
// items.u: decayed use count as of items.t (seconds since 1970, whole seconds).
// queries.o / .l: index into "items" of the override owner / last pick (absent = none);
// .r: consecutive picks of .l; .p: picks with item index, count, last-used time.

struct StoredFile: Codable {
    var version: Int
    var items: [Lossy<StoredItem>]
    var queries: [Lossy<StoredQuery>]
}

struct StoredItem: Codable {
    var id: String
    var u: Double
    var t: Double
}

struct StoredQuery: Codable {
    var q: String
    var o: Int?
    var l: Int?
    var r: Int?
    var p: [Lossy<StoredPick>]
}

struct StoredPick: Codable {
    var i: Int
    var n: Int
    var t: Double
}

/// Decodes one element, keeping its position (nil) when it is malformed, so
/// one bad entry does not cost the whole file and indexes stay aligned.
struct Lossy<T: Codable>: Codable {
    var value: T?
    init(_ value: T?) { self.value = value }
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}

private struct Header: Decodable { var version: Int }

enum DecodeOutcome {
    case ok(Model, dropped: Int)
    case corrupt
    case newer(Int)
}

enum Codec {
    static let currentVersion = 1

    static func encode(_ m: Model) throws -> Data {
        let items = m.items.map { item in
            Lossy(StoredItem(id: item.id,
                             u: finite((item.usage * 10_000).rounded() / 10_000),
                             t: finite(item.usageAt.rounded())))
        }
        let queries = m.queries.map { rec in
            Lossy(StoredQuery(
                q: rec.key,
                o: rec.owner >= 0 ? Int(rec.owner) : nil,
                l: rec.lastPicked >= 0 ? Int(rec.lastPicked) : nil,
                r: rec.lastPicked >= 0 ? Int(rec.run) : nil,
                p: rec.picks.map { Lossy(StoredPick(i: Int($0.item), n: Int($0.count), t: finite($0.lastUsed.rounded()))) }))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(StoredFile(version: currentVersion, items: items, queries: queries))
    }

    private static func finite(_ x: Double) -> Double { x.isFinite ? x : 0 }

    /// Encodes `m`, guaranteeing the result is no larger than `maxBytes` (the
    /// limit the store reads back), so the store never writes a file it would
    /// then refuse and quarantine. With the default caps a full store is well
    /// under the limit and this is a single encode. Otherwise the snapshot
    /// (never the live store) is compacted to proportionally smaller item and
    /// query caps, keeping override owners and the most used items, and encoded
    /// again; a few rounds at most (items for four rounds, then queries too),
    /// ending at worst with an empty file, which always fits a sane limit.
    static func encode(fitting m: Model, maxBytes: Int, now: Double) throws -> Data {
        var data = try encode(m)
        guard data.count > maxBytes else { return data }
        var shrunk = m
        for round in 0..<16 {
            let ratio = max(0, min(0.9, 0.9 * Double(maxBytes) / Double(max(data.count, 1))))
            // Items first (queries whose picks all go are dropped with them,
            // and override owners are kept longest); query count only if that
            // is not enough, since queries are trimmed least recently used first.
            shrunk.tuning.maxItems = Int(Double(shrunk.items.count) * ratio)
            if round >= 4 || shrunk.items.isEmpty {
                shrunk.tuning.maxQueries = Int(Double(shrunk.queries.count) * ratio)
            }
            shrunk.tuning.evictionTarget = 1
            shrunk.compact(now: now)
            data = try encode(shrunk)
            if data.count <= maxBytes || (shrunk.items.isEmpty && shrunk.queries.isEmpty) { return data }
        }
        // Did not converge (absurd limits): write an empty store rather than a
        // file the next launch would refuse and quarantine.
        return try encode(Model(tuning: m.tuning))
    }

    static func decode(_ data: Data, tuning: LearningTuning, now: Double) -> DecodeOutcome {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { return .corrupt }
        if header.version > currentVersion { return .newer(header.version) }
        guard header.version == currentVersion,
              let file = try? decoder.decode(StoredFile.self, from: data) else { return .corrupt }

        var m = Model(tuning: tuning)
        var dropped = 0

        // Items.
        var map = [Int32](repeating: -1, count: file.items.count)
        var seen: [ItemKey: Int32] = [:]
        for (i, entry) in file.items.enumerated() {
            guard let it = entry.value, !it.id.isEmpty, it.id.utf8.count <= tuning.maxItemIDBytes,
                  seen[ItemKey(it.id)] == nil else { dropped += 1; continue }
            var usage = it.u, at = it.t
            if !usage.isFinite || usage < 0 { usage = 0; dropped += 1 }
            if !at.isFinite { at = 0; usage = 0; dropped += 1 }
            let index = Int32(m.items.count)
            // Timestamps are kept exactly as stored, even if they are ahead of
            // this launch's clock: a launch with a wrong clock must not rewrite
            // history. Readers clamp instead (decay uses max(0, now - t), the
            // listing shows min(t, now)).
            m.items.append(ItemRecord(id: it.id, usage: min(usage, maxUsage), usageAt: at))
            seen[ItemKey(it.id)] = index
            map[i] = index
        }
        func item(_ i: Int?) -> Int32 {
            guard let i, i >= 0, i < map.count else { return -1 }
            return map[i]
        }

        // Queries.
        var keys = Set<String>()
        for entry in file.queries {
            guard let sq = entry.value else { dropped += 1; continue }
            let key = QueryNormalizer.normalize(sq.q)
            guard !key.isEmpty, key.utf8.count <= tuning.maxQueryBytes, !keys.contains(key) else {
                dropped += 1; continue
            }
            var picks: [PickStat] = []
            for pe in sq.p {
                guard let sp = pe.value else { dropped += 1; continue }
                let ii = item(sp.i)
                guard ii >= 0, sp.n >= 1, sp.t.isFinite, !picks.contains(where: { $0.item == ii }) else {
                    dropped += 1; continue
                }
                picks.append(PickStat(item: ii, count: Int32(clamping: min(sp.n, Int(maxCount))), lastUsed: sp.t))
            }
            let cap = max(1, tuning.maxPicksPerQuery)
            if picks.count > cap {
                dropped += picks.count - cap
                let keepFirst = item(sq.o)  // never trim the override owner
                picks.sort {
                    if ($0.item == keepFirst) != ($1.item == keepFirst) { return $0.item == keepFirst }
                    return $0.count != $1.count ? $0.count > $1.count : $0.lastUsed > $1.lastUsed
                }
                picks.removeSubrange(cap...)
            }
            guard !picks.isEmpty else { dropped += 1; continue }
            var rec = QueryRecord(key: key, picks: picks, lastUsed: picks.map(\.lastUsed).max() ?? now)
            let owner = item(sq.o)
            if owner >= 0, picks.contains(where: { $0.item == owner }) { rec.owner = owner }
            else if sq.o != nil { dropped += 1 }
            let last = item(sq.l)
            if last >= 0, picks.contains(where: { $0.item == last }) {
                rec.lastPicked = last
                rec.run = Int32(clamping: min(max(sq.r ?? 1, 1), Int(maxCount)))
            } else if sq.l != nil { dropped += 1 }
            keys.insert(key)
            m.queries.append(rec)
        }
        m.rebuildIndexes()
        m.compact(now: now)
        return .ok(m, dropped: dropped)
    }
}
