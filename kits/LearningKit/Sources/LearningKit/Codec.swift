import Foundation

/// Why stored bytes could not be turned into a model.
enum LearningDecodeError: Error, Equatable {
    case malformed(String)
    case unsupportedVersion(Int)
}

/// The on-disk format: compact JSON with short keys.
///
/// ```json
/// {"v":1,
///  "q":[{"k":"ch","o":"com.google.Chrome","r":"com.google.Chrome","n":2,
///        "p":[{"i":"com.google.Chrome","c":2,"t":786000000}]}],
///  "u":[{"i":"com.google.Chrome","s":1.97,"t":786000000}]}
/// ```
/// `k` query, `o` override owner, `r`/`n` current run item and length,
/// `p` picks (`i` item, `c` count, `t` last pick in whole seconds since
/// 2001-01-01), `u` usage (`s` decayed score as of `t`).
enum LearningCodec {
    /// Version written by `encode`. Bump on any incompatible change and keep
    /// a decoder for every older version.
    static let formatVersion = 1

    private struct VersionProbe: Decodable { var v: Int }

    private struct File: Codable {
        var v: Int
        var q: [StoredQuery]
        var u: [StoredUsage]
    }

    private struct StoredQuery: Codable {
        var k: String
        var o: String?
        var r: String?
        var n: Int?
        var p: [StoredPick]
    }

    private struct StoredPick: Codable {
        var i: String
        var c: Int
        var t: Double
    }

    private struct StoredUsage: Codable {
        var i: String
        var s: Double
        var t: Double
    }

    /// Deterministic (sorted) output, so equal models give equal bytes.
    /// Linear in the store. Never throws for a model built by this kit: every
    /// number is clamped finite first.
    static func encode(_ model: LearningModel) throws -> Data {
        func time(_ t: Double) -> Double { t.isFinite ? t.rounded() : 0 }
        let queries = model.queries
            .map { key, record in
                StoredQuery(
                    k: key, o: record.override, r: record.runItem,
                    n: record.runItem == nil ? nil : Int(record.runLength),
                    p: record.picks
                        .map { StoredPick(i: $0.item, c: Int($0.count), t: time($0.last)) }
                        .sorted { $0.i < $1.i })
            }
            .sorted { $0.k < $1.k }
        let usage = model.usage
            .map { item, u in
                StoredUsage(i: item, s: u.score.isFinite ? (u.score * 1_000).rounded() / 1_000 : 0, t: time(u.last))
            }
            .sorted { $0.i < $1.i }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(File(v: formatVersion, q: queries, u: usage))
    }

    /// Rebuilds a model. Bytes that are not version-1 JSON of the right
    /// shape throw. Inside a well-formed file, bad entries are dropped rather
    /// than trusted: empty or over-long ids, keys that are not in normalised
    /// form, non-positive or non-finite numbers, duplicates (first wins), and
    /// override or run items that are not among the query's picks. Times in
    /// the future are pulled back to `now`. Finishes with a prune pass.
    static func decode(_ data: Data, config: LearningConfig, now: Double) throws(LearningDecodeError) -> LearningModel {
        var model = LearningModel(config: config)
        let config = model.config
        let decoder = JSONDecoder()
        let probe: VersionProbe
        do {
            probe = try decoder.decode(VersionProbe.self, from: data)
        } catch {
            throw .malformed(describe(error))
        }
        guard probe.v == formatVersion else { throw .unsupportedVersion(probe.v) }
        let file: File
        do {
            file = try decoder.decode(File.self, from: data)
        } catch {
            throw .malformed(describe(error))
        }
        let now = now.isFinite ? now : 0
        func validID(_ id: String) -> Bool { !id.isEmpty && id.utf8.count <= config.maxItemIDBytes }

        for stored in file.q {
            guard !stored.k.isEmpty, stored.k.utf8.count <= config.maxQueryBytes,
                  model.queries[stored.k] == nil,
                  isNormalised(stored.k) else { continue }
            var record = QueryRecord()
            for pick in stored.p {
                guard validID(pick.i), pick.c > 0, pick.t.isFinite,
                      !record.picks.contains(where: { $0.item == pick.i }) else { continue }
                record.picks.append(PickRecord(
                    item: pick.i,
                    count: UInt32(min(pick.c, Int(LearningModel.maxCount))),
                    last: min(pick.t, now)))
            }
            guard !record.picks.isEmpty else { continue }
            if record.picks.count > config.maxPicksPerQuery {
                record.picks.sort { $0.last > $1.last }
                record.picks.removeLast(record.picks.count - config.maxPicksPerQuery)
            }
            if let o = stored.o, record.picks.contains(where: { $0.item == o }) { record.override = o }
            if let r = stored.r, let n = stored.n, n > 0, record.picks.contains(where: { $0.item == r }) {
                record.runItem = r
                record.runLength = UInt32(min(n, Int(LearningModel.maxCount)))
            }
            model.insertDecoded(key: stored.k, record: record)
        }
        for stored in file.u {
            guard validID(stored.i), model.usage[stored.i] == nil,
                  stored.s.isFinite, stored.s > 0, stored.t.isFinite else { continue }
            model.insertDecodedUsage(
                item: stored.i,
                record: UsageRecord(score: min(stored.s, Double(LearningModel.maxCount)), last: min(stored.t, now)))
        }
        model.prune(now: now)
        return model
    }

    /// Byte-for-byte, not `String ==`: an NFD key equals its NFC form under
    /// canonical equivalence but would never match the NFC bytes `adjust`
    /// probes with.
    private static func isNormalised(_ key: String) -> Bool {
        guard let normal = QueryNormalizer.normalize(key) else { return false }
        return normal.utf8.elementsEqual(key.utf8)
    }

    private static func describe(_ error: any Error) -> String {
        guard let error = error as? DecodingError else { return "undecodable" }
        switch error {
        case .dataCorrupted(let c): return "data corrupted: \(c.debugDescription)"
        case .keyNotFound(let key, _): return "missing key \(key.stringValue)"
        case .typeMismatch(_, let c): return "type mismatch: \(c.debugDescription)"
        case .valueNotFound(_, let c): return "missing value: \(c.debugDescription)"
        @unknown default: return "undecodable"
        }
    }
}
