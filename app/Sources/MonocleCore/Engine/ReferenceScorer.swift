import Foundation

/// Plain full-table dynamic programme: a literal port of bench/reference.py,
/// parameterised by `ScoringConfig`. Slow on purpose. It is the oracle the fast
/// scorer in `MatchEngine` is tested against; nothing on the keystroke path uses it.
public enum ReferenceScorer {
    static let neg = Int32.min / 2

    /// ASCII A-Z to a-z, every other byte unchanged.
    public static func lowered(_ bytes: [UInt8]) -> [UInt8] {
        bytes.map { ($0 >= 65 && $0 <= 90) ? $0 + 32 : $0 }
    }

    public static func bonuses(_ name: [UInt8], config: ScoringConfig) -> [UInt8] {
        name.indices.map { config.bonus(index: $0, previous: $0 > 0 ? name[$0 - 1] : 0, current: name[$0]) }
    }

    /// The bytes a text is matched in, written the plain way: ASCII text as it is; anything
    /// else through `MatchEngine.searchKey` (one normal form, accents removed), with every
    /// non-ASCII letter in its lowercase form; under a config that does not fold (`bench`),
    /// the UTF-8 bytes whatever they are. ASCII capitals are kept: `lowered` folds them,
    /// and `bonuses` reads them.
    public static func matchBytes(_ text: String, config: ScoringConfig) -> [UInt8] {
        if !config.foldsAccents || text.utf8.allSatisfy({ $0 < 0x80 }) { return Array(text.utf8) }
        var out: [UInt8] = []
        for scalar in MatchEngine.searchKey(text).unicodeScalars {
            if scalar.isASCII { out.append(UInt8(scalar.value)) } else { out.append(contentsOf: Array(String(scalar).lowercased().utf8)) }
        }
        return out
    }

    /// Best-alignment score, or nil when `query` is not a subsequence of the
    /// lowered name. Names are clamped to 255 bytes like the engine, and like the
    /// engine a query over 64 bytes matches nothing. Names and queries with
    /// non-ASCII characters are compared through `matchBytes`.
    public static func score(name: String, query: String, config: ScoringConfig) -> Int32? {
        let raw = Array(matchBytes(name, config: config).prefix(MatchEngine.maxNameBytes))
        let queryBytes = matchBytes(query, config: config)
        guard queryBytes.count <= MatchEngine.maxQueryBytes else { return nil }
        let q = lowered(queryBytes)
        let low = lowered(raw)
        let bon = bonuses(raw, config: config)
        let n = low.count
        guard !q.isEmpty, n > 0 else { return nil }
        var prev = [Int32](repeating: neg, count: n)
        for (j, qc) in q.enumerated() {
            var cur = [Int32](repeating: neg, count: n)
            if j == 0 {
                for i in 0..<n where low[i] == qc {
                    cur[i] = config.matchBase + Int32(bon[i]) * config.firstCharMultiplier
                }
            } else {
                var e = neg
                for i in 0..<n {
                    let e1 = e > neg ? e - config.gapExtend : neg
                    let e2 = (i >= 2 && prev[i - 2] > neg) ? prev[i - 2] - config.gapOpen : neg
                    e = max(e1, e2)
                    if low[i] == qc {
                        let c = (i >= 1 && prev[i - 1] > neg) ? prev[i - 1] + config.consecutive : neg
                        let t = max(c, e)
                        if t > neg { cur[i] = config.matchBase + Int32(bon[i]) + t }
                    }
                }
            }
            prev = cur
        }
        let best = prev.max() ?? neg
        return best > neg ? best : nil
    }

    /// Every match, ordered like the engine: score descending, priority
    /// descending, clamped name length ascending, id ascending. `names[i] == nil`
    /// is a removed slot; `priorities` is empty (all 0) or one value per slot.
    public static func ranked(names: [String?], priorities: [UInt16] = [], query: String, config: ScoringConfig) -> [Hit] {
        var out: [(Hit, Int, UInt16)] = []
        for (id, name) in names.enumerated() {
            guard let name, let s = score(name: name, query: query, config: config) else { continue }
            out.append((Hit(id: id, score: s), min(matchBytes(name, config: config).count, MatchEngine.maxNameBytes),
                        priorities.isEmpty ? 0 : priorities[id]))
        }
        out.sort { a, b in
            if a.0.score != b.0.score { return a.0.score > b.0.score }
            if a.2 != b.2 { return a.2 > b.2 }
            if a.1 != b.1 { return a.1 < b.1 }
            return a.0.id < b.0.id
        }
        return out.map(\.0)
    }
}
