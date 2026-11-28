import Foundation
import Synchronization

/// One row for the launcher.
public struct EmojiResult: Sendable, Equatable {
    public let entry: EmojiEntry
    /// The string to copy or insert: `entry.string` with the remembered skin
    /// tone applied. Always one grapheme cluster.
    public let string: String
    /// Higher is better. Comparable only within one result list.
    public let score: Int
}

/// Emoji and symbol search with remembered skin tone and usage history.
///
/// Thread-safe. `search` takes a short lock to read the usage snapshot and
/// then scans without holding it. The mutating calls update memory under that
/// lock and then write the usage file synchronously outside it (one small
/// JSON file, on a pick, never per keystroke), so a slow disk never delays a
/// search on another thread.
public final class EmojiSearcher: Sendable {
    public let index: EmojiIndex
    private let storage: any EmojiStorage
    private let clock: any EmojiClock
    private let state: Mutex<State>
    /// Serialises file writes; holds the generation of the last one written.
    private let lastSavedGeneration = Mutex<UInt64>(0)

    /// Usage fades with this half-life (SPEC §13: 30 days).
    public static let usageHalfLife: TimeInterval = 30 * 24 * 3600
    /// At most this many emoji are remembered; the least used are dropped
    /// (never the one just picked).
    public static let maxRememberedEntries = 300
    /// The usage-file version this build reads and writes.
    public static let fileVersion = 1

    // Bounds applied to values read from the file, so no stored number can
    // overflow or trap later.
    private static let maxScore = 1_000_000.0
    private static let maxCount = 1_000_000_000
    /// A `last` further ahead of the clock than this is taken to be wrong.
    private static let futureTolerance: Double = 24 * 3600

    private struct Usage: Codable {
        var count: Int
        /// Decayed use count as of `last`.
        var score: Double
        /// Seconds since the reference date.
        var last: Double
        /// Pick order: higher is more recent. Recents sort by this, not by
        /// `last`, so a clock that steps back cannot reorder them.
        var seq: UInt64

        init(count: Int, score: Double, last: Double, seq: UInt64) {
            self.count = count; self.score = score; self.last = last; self.seq = seq
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 1
            score = try c.decodeIfPresent(Double.self, forKey: .score) ?? 1
            last = try c.decodeIfPresent(Double.self, forKey: .last) ?? 0
            seq = try c.decodeIfPresent(UInt64.self, forKey: .seq) ?? 0
        }
    }

    private struct Stored: Codable {
        var version = EmojiSearcher.fileVersion
        var defaultSkinTone: UInt8 = 0
        var skinTones: [String: UInt8] = [:]
        var usage: [String: Usage] = [:]

        init() {}

        // Every key is optional: a version-1 file with only some of them loads.
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decodeIfPresent(Int.self, forKey: .version) ?? EmojiSearcher.fileVersion
            defaultSkinTone = try c.decodeIfPresent(UInt8.self, forKey: .defaultSkinTone) ?? 0
            skinTones = try c.decodeIfPresent([String: UInt8].self, forKey: .skinTones) ?? [:]
            usage = try c.decodeIfPresent([String: Usage].self, forKey: .usage) ?? [:]
        }
    }

    private struct VersionProbe: Decodable { var version: Int? }

    private struct State {
        var stored = Stored()
        var nextSeq: UInt64 = 1
        var usageBonus: [Int16] = []
        /// Entry indices of the used entries, most recent pick first.
        var recent: [Int] = []
        var bonusComputedAt: Double = 0
        var persistenceError: String? = nil
        /// Set when the file on disk must not be overwritten in this run.
        var savingSuspended = false
        var generation: UInt64 = 0
    }

    /// - Parameters:
    ///   - index: the table to search; the bundled one by default.
    ///   - storage: where usage and skin-tone choices persist.
    ///   - clock: the time source.
    ///
    /// What the stored file means for this run (see `persistenceError`):
    /// - no file: a fresh start, saved on the first change;
    /// - a file that cannot be read (`load` throws), or one written by a newer
    ///   version: a fresh start in memory, and **nothing is saved in this
    ///   run**, so the file is left exactly as it is;
    /// - a file that was read but is not a usage file (empty, not JSON, wrong
    ///   types): a fresh start, and the file is replaced on the next save.
    public init(index: EmojiIndex = .bundled, storage: any EmojiStorage, clock: any EmojiClock = SystemEmojiClock()) {
        self.index = index
        self.storage = storage
        self.clock = clock
        let now = clock.now().timeIntervalSinceReferenceDate
        var state = State()
        let data: Data?
        do {
            data = try storage.load()
        } catch {
            data = nil
            state.savingSuspended = true
            state.persistenceError = "usage file could not be read (\(error.localizedDescription)); history is kept in memory and not saved in this run, so the file is left as it is"
        }
        if let data {
            if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data), let v = probe.version, v > Self.fileVersion {
                state.savingSuspended = true
                state.persistenceError = "usage file is version \(v), newer than this build reads (\(Self.fileVersion)); history is kept in memory and not saved in this run, so the file is left as it is"
            } else {
                do {
                    let stored = try JSONDecoder().decode(Stored.self, from: data)
                    guard stored.version == Self.fileVersion else { throw CocoaError(.coderInvalidValue) }
                    state.stored = stored
                } catch {
                    state.persistenceError = "usage file ignored and will be replaced on the next save: \(error.localizedDescription)"
                }
            }
        }
        Self.normalize(&state, index: index, now: now)
        Self.recompute(&state, index: index, now: now)
        self.state = Mutex(state)
    }

    /// The last load or save problem, or nil. Searching keeps working either
    /// way. After a file that could not be read, or a newer-version file, it
    /// stays set for the whole run (nothing is being saved).
    public var persistenceError: String? { state.withLock { $0.persistenceError } }

    // MARK: Search

    /// The best `limit` results for `query`, best first. Synchronous and safe
    /// to call per keystroke (cost: see `EmojiIndex.search` and the README).
    ///
    /// A blank query (see `EmojiIndex.isBlank`) returns recently used
    /// entries, newest first, then the most popular ones. Otherwise text
    /// match decides, with recent and frequent use and popularity as bonuses.
    /// A limit of zero or less returns nothing.
    public func search(_ query: String, limit: Int = 50) -> [EmojiResult] {
        guard limit > 0 else { return [] }
        let now = clock.now().timeIntervalSinceReferenceDate
        let (bonus, stored, recent): ([Int16], Stored, [Int]) = state.withLock { state in
            if abs(now - state.bonusComputedAt) > 24 * 3600 {
                Self.recompute(&state, index: index, now: now)
            }
            return (state.usageBonus, state.stored, state.recent)
        }
        var matches: [EmojiIndex.Match] = []
        let blank = index.search(query, limit: limit, usageBonus: bonus, into: &matches)
        guard blank, !recent.isEmpty else {
            return matches.map { result(for: $0.index, score: $0.score, stored: stored) }
        }
        // Blank query: recents first, then the popular ones not already shown.
        var results: [EmojiResult] = []
        results.reserveCapacity(min(limit, recent.count + matches.count))
        for i in recent.prefix(limit) { results.append(result(for: i, score: Int(bonus[i]), stored: stored)) }
        for m in matches where results.count < limit && !recent.contains(m.index) {
            results.append(result(for: m.index, score: m.score, stored: stored))
        }
        return results
    }

    /// Recently used entries, newest first.
    public func recents(limit: Int = 30) -> [EmojiResult] {
        let (stored, recent) = state.withLock { ($0.stored, $0.recent) }
        return recent.prefix(max(0, limit)).map { result(for: $0, score: 0, stored: stored) }
    }

    /// The most used entries, by use count faded with `usageHalfLife`.
    public func frequentlyUsed(limit: Int = 30) -> [EmojiResult] {
        let stored = state.withLock { $0.stored }
        let now = clock.now().timeIntervalSinceReferenceDate
        let ranked = stored.usage.compactMap { key, usage -> (Int, Double)? in
            guard let i = index.indexOfEntry(for: key) else { return nil }
            return (i, Self.decayed(usage, to: now))
        }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        return ranked.prefix(max(0, limit)).map {
            result(for: $0.0, score: Int(min($0.1, Self.maxScore).rounded()), stored: stored)
        }
    }

    private func result(for i: Int, score: Int, stored: Stored) -> EmojiResult {
        let entry = index.entries[i]
        return EmojiResult(entry: entry, string: Self.string(for: entry, stored: stored), score: score)
    }

    private static func tone(for entry: EmojiEntry, stored: Stored) -> EmojiSkinTone {
        guard entry.supportsSkinTone else { return .none }
        return EmojiSkinTone(rawValue: stored.skinTones[entry.string] ?? stored.defaultSkinTone) ?? .none
    }

    private static func string(for entry: EmojiEntry, stored: Stored) -> String {
        let tone = tone(for: entry, stored: stored)
        return tone == .none ? entry.string : EmojiText.applying(tone, to: entry.string)
    }

    // MARK: Skin tone

    /// The tone applied to every tone-capable emoji without its own choice.
    public var defaultSkinTone: EmojiSkinTone {
        state.withLock { EmojiSkinTone(rawValue: $0.stored.defaultSkinTone) ?? .none }
    }

    /// Sets and persists the default tone. Per-emoji choices are forgotten
    /// unless `keepingPerEmojiChoices` is true.
    public func setDefaultSkinTone(_ tone: EmojiSkinTone, keepingPerEmojiChoices: Bool = false) {
        mutate { state, _ in
            state.stored.defaultSkinTone = tone.rawValue
            if !keepingPerEmojiChoices { state.stored.skinTones.removeAll() }
        }
    }

    /// The tone `search` will apply to `entry`.
    public func skinTone(for entry: EmojiEntry) -> EmojiSkinTone {
        state.withLock { Self.tone(for: entry, stored: $0.stored) }
    }

    /// The forms of `entry` for a variant picker: the default form, then
    /// light to dark. One element if the entry has no skin tones.
    public func variants(of entry: EmojiEntry) -> [String] { index.variants(of: entry) }

    // MARK: Usage

    /// Records that `string` was picked (copied or inserted).
    ///
    /// `string` must be one listed emoji or symbol: an entry's own string
    /// (with or without its variation selector) or, for an entry that
    /// supports skin tones, one of the forms `variants(of:)` returns. If its
    /// tone differs from the one `search` would have shown, that tone is
    /// remembered for this emoji, as the system picker does. Returns false,
    /// and records nothing, for anything else: text, two emoji, a stray
    /// modifier, a tone on an emoji that has none, mixed tones.
    @discardableResult
    public func recordUse(of string: String) -> Bool {
        guard let (i, picked) = pick(string) else { return false }
        let entry = index.entries[i]
        mutate { state, now in
            var usage = state.stored.usage[entry.string] ?? Usage(count: 0, score: 0, last: now, seq: 0)
            usage.score = min(Self.decayed(usage, to: now) + 1, Self.maxScore)
            usage.count = min(usage.count, Self.maxCount - 1) + 1
            usage.last = now
            usage.seq = state.nextSeq
            state.nextSeq += 1
            state.stored.usage[entry.string] = usage
            if entry.supportsSkinTone, picked != Self.tone(for: entry, stored: state.stored) {
                state.stored.skinTones[entry.string] = picked.rawValue
            }
            Self.trim(&state.stored, keeping: entry.string, now: now)
        }
        return true
    }

    /// The entry and tone a picked string stands for, or nil if it is not
    /// exactly one listed emoji in a form this kit produces.
    private func pick(_ string: String) -> (Int, EmojiSkinTone)? {
        guard string.count == 1, let i = index.indexOfEntry(for: string) else { return nil }
        let entry = index.entries[i]
        let tone = EmojiText.skinTone(of: string)
        if tone == .none { return (i, .none) }
        guard entry.supportsSkinTone, string == EmojiText.applying(tone, to: entry.string) else { return nil }
        return (i, tone)
    }

    /// Forgets the usage history of one emoji (its skin-tone choice stays).
    public func forgetUse(of string: String) {
        guard let entry = index.entry(for: string) else { return }
        mutate { state, _ in state.stored.usage[entry.string] = nil }
    }

    /// Forgets all usage history (skin-tone choices stay).
    public func clearHistory() {
        mutate { state, _ in state.stored.usage.removeAll() }
    }

    // MARK: Internals

    private static func decayed(_ usage: Usage, to now: Double) -> Double {
        let age = max(0, now - usage.last)
        return usage.score * pow(0.5, age / usageHalfLife)
    }

    /// Drops the least used entries beyond the cap, never `kept`.
    private static func trim(_ stored: inout Stored, keeping kept: String?, now: Double) {
        while stored.usage.count > maxRememberedEntries {
            var victim: (key: String, score: Double, seq: UInt64)? = nil
            for (key, usage) in stored.usage where key != kept {
                let score = decayed(usage, to: now)
                if victim == nil || score < victim!.score || (score == victim!.score && usage.seq < victim!.seq) {
                    victim = (key, score, usage.seq)
                }
            }
            guard let victim else { return }
            stored.usage[victim.key] = nil
        }
    }

    /// Makes loaded data safe and canonical: out-of-range values are dropped
    /// or clamped, keys that name the same entry ("👍" and "👍🏽", "☺" and
    /// "☺️") are merged under the entry's own string, and pick order is
    /// renumbered. Keys the table does not know are kept untouched, so a
    /// later table that lists them finds their history.
    private static func normalize(_ state: inout State, index: EmojiIndex, now: Double) {
        var stored = state.stored
        stored.version = fileVersion
        if EmojiSkinTone(rawValue: stored.defaultSkinTone) == nil { stored.defaultSkinTone = 0 }
        func canonical(_ key: String) -> String { index.indexOfEntry(for: key).map { index.entries[$0].string } ?? key }

        var tones: [String: UInt8] = [:]
        for (key, tone) in stored.skinTones where EmojiSkinTone(rawValue: tone) != nil {
            let c = canonical(key)
            if c == key || tones[c] == nil { tones[c] = tone } // the entry's own key wins
        }
        stored.skinTones = tones

        var merged: [String: Usage] = [:]
        for (key, var usage) in stored.usage {
            guard usage.score.isFinite, usage.last.isFinite, usage.score >= 0 else { continue }
            usage.score = min(usage.score, maxScore)
            usage.count = max(0, min(usage.count, maxCount))
            if usage.last > now + futureTolerance { usage.last = now }
            let c = canonical(key)
            if let other = merged[c] {
                let last = max(usage.last, other.last)
                usage = Usage(count: min(usage.count + other.count, maxCount),
                              score: min(decayed(usage, to: last) + decayed(other, to: last), maxScore),
                              last: last, seq: max(usage.seq, other.seq))
            }
            merged[c] = usage
        }
        // Renumber pick order 1...n: by stored order, then time, then key.
        let ordered = merged.sorted { a, b in
            if a.value.seq != b.value.seq { return a.value.seq < b.value.seq }
            if a.value.last != b.value.last { return a.value.last < b.value.last }
            return a.key < b.key
        }
        for (n, item) in ordered.enumerated() { merged[item.key]!.seq = UInt64(n + 1) }
        stored.usage = merged
        trim(&stored, keeping: nil, now: now)
        state.stored = stored
        state.nextSeq = UInt64(merged.count) + 1
    }

    /// Rebuilds what `search` reads: the per-entry usage bonus and the
    /// recents order. About 300 dictionary lookups at most.
    private static func recompute(_ state: inout State, index: EmojiIndex, now: Double) {
        var bonus = [Int16](repeating: 0, count: index.entries.count)
        var recent: [(index: Int, seq: UInt64)] = []
        recent.reserveCapacity(state.stored.usage.count)
        for (key, usage) in state.stored.usage {
            guard let i = index.indexOfEntry(for: key) else { continue }
            let score = decayed(usage, to: now)
            bonus[i] = max(bonus[i], Int16((Double(EmojiIndex.Score.usageMax) * (1 - exp(-score / 2.5))).rounded()))
            recent.append((i, usage.seq))
        }
        recent.sort { $0.seq != $1.seq ? $0.seq > $1.seq : $0.index < $1.index }
        var seen = Set<Int>()
        state.recent = recent.compactMap { seen.insert($0.index).inserted ? $0.index : nil }
        state.usageBonus = bonus
        state.bonusComputedAt = now
    }

    private func mutate(_ body: (inout State, Double) -> Void) {
        let now = clock.now().timeIntervalSinceReferenceDate
        let pending: (Stored, UInt64)? = state.withLock { state in
            body(&state, now)
            Self.recompute(&state, index: index, now: now)
            guard !state.savingSuspended else { return nil }
            state.generation += 1
            return (state.stored, state.generation)
        }
        guard let (stored, generation) = pending else { return }
        // Written outside the state lock. A save that lost the race to a newer
        // one is skipped, so the file always ends up with the latest state.
        // Lock order is always save, then state.
        lastSavedGeneration.withLock { last in
            guard generation > last else { return }
            var failure: String? = nil
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                try storage.save(try encoder.encode(stored))
                last = generation
            } catch {
                failure = "usage file not saved: \(error.localizedDescription)"
            }
            state.withLock { $0.persistenceError = failure }
        }
    }
}
