import Foundation

/// An engine offered because the typed text is the start of its name or
/// keyword: the "eBay — Search eBay — Tab ⇥" row of SPEC §16.
public struct EngineMatch: Sendable, Equatable, Identifiable {
    public enum Field: Sendable, Equatable {
        /// The typed text starts the keyword ("eb" for `ebay`).
        case keyword
        /// The typed text starts a word of the name ("over" for Stack Overflow).
        case name
    }

    public var engine: SearchEngine
    /// What matched. When both do, the better-ranked one.
    public var field: Field
    /// The typed text is the whole keyword.
    public var isExactKeyword: Bool

    /// Stable row id across keystrokes ("engine:ebay"); distinct from the
    /// `keyword:` and `fallback:` ids of `SearchResult`.
    public var id: String { "engine:\(engine.id)" }
    /// "eBay"
    public var title: String { engine.name }
    /// "Search eBay"
    public var subtitle: String { "Search \(engine.name)" }
}

/// Folded (case- and diacritic-insensitive) names and keywords, built once
/// per `SearchTable`.
struct EngineDiscoveryIndex: Sendable {
    struct Entry: Sendable {
        var index: Int
        /// Folded keyword bytes; empty when the keyword cannot route (an
        /// inactive engine is still found by name).
        var keyword: [UInt8]
        var keywordIsOneCharacter: Bool
        var name: [UInt8]
        /// Byte offsets in `name` where a word starts.
        var wordStarts: [Int]
    }

    let entries: [Entry]

    init(engines: [SearchEngine], usable: [Bool], inactive: Set<String>) {
        var entries: [Entry] = []
        for (i, engine) in engines.enumerated() where usable[i] {
            let keyword = inactive.contains(engine.id) ? [] : Self.fold(engine.keyword)
            let name = Self.fold(engine.name.trimmingCharacters(in: .whitespacesAndNewlines))
            var starts: [Int] = []
            var previousIsSeparator = true
            for (offset, byte) in name.enumerated() {
                let separator = Self.isSeparator(byte)
                if previousIsSeparator && !separator { starts.append(offset) }
                previousIsSeparator = separator
            }
            entries.append(Entry(
                index: i, keyword: keyword,
                keywordIsOneCharacter: SearchValidation.normalizedKeyword(engine.keyword).count == 1,
                name: name, wordStarts: starts))
        }
        self.entries = entries
    }

    /// ASCII bytes that end a word: everything that is not a letter or digit.
    /// Non-ASCII bytes count as letters.
    static func isSeparator(_ b: UInt8) -> Bool {
        guard b < 0x80 else { return false }
        return !((b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A))
    }

    static func fold(_ text: String) -> [UInt8] {
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            return text.utf8.map { $0 >= 0x41 && $0 <= 0x5A ? $0 | 0x20 : $0 }
        }
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return Array(folded.precomposedStringWithCanonicalMapping.utf8)
    }

    static func hasPrefix(_ whole: [UInt8], from start: Int, _ prefix: [UInt8]) -> Bool {
        guard whole.count - start >= prefix.count else { return false }
        for j in 0..<prefix.count where whole[start + j] != prefix[j] { return false }
        return true
    }
}

extension SearchTable {
    /// Longest typed text (UTF-8 bytes) that is looked up; longer text gives
    /// no matches. No name a person would type is longer.
    public static let maxDiscoveryBytes = 64

    /// Engines whose keyword, or a word of whose name, starts with the typed
    /// text, for the "Tab ⇥ to search eBay" row. Case-, diacritic- and
    /// width-insensitive; surrounding whitespace is ignored. A word starts
    /// after a space or ASCII punctuation ("over" finds Stack Overflow, "hub"
    /// does not find GitHub).
    ///
    /// A single typed character never matches a single-character keyword on
    /// its own (`a` is not offered as Amazon because of its keyword `a`); it
    /// still matches a name that starts with it, so `a` finds Amazon by name
    /// and AliExpress by name and keyword, but a custom engine "Twitter" with
    /// keyword `x` is not offered for `x`.
    ///
    /// Order: exact keyword, then names starting with the text, then keyword
    /// prefixes, then later words of a name; ties keep table order. Engines
    /// with an invalid template are never offered; an engine whose keyword is
    /// shadowed (`inactiveEngineIDs`) is offered by name only.
    ///
    /// Cost: one fold of the typed text (no Foundation call when it is
    /// ASCII), then a byte-prefix comparison per engine keyword and name
    /// word: O(engines × words × typed length), about 19 × 2 comparisons for
    /// the shipped table. README has measured timings.
    public func engines(matching typed: String, limit: Int = 5) -> [EngineMatch] {
        var out: [EngineMatch] = []
        engines(matching: typed, limit: limit, into: &out)
        return out
    }

    /// As `engines(matching:limit:)`, reusing the caller's buffer (cleared first).
    public func engines(matching typed: String, limit: Int = 5, into out: inout [EngineMatch]) {
        out.removeAll(keepingCapacity: true)
        guard limit > 0, typed.utf8.count <= Self.maxDiscoveryBytes * 4 else { return }
        guard let start = typed.firstIndex(where: { !$0.isWhitespace }) else { return }
        let end = typed.lastIndex(where: { !$0.isWhitespace })!
        let trimmed = typed[start...end]
        guard trimmed.utf8.count <= Self.maxDiscoveryBytes else { return }
        let needle = EngineDiscoveryIndex.fold(String(trimmed))
        guard !needle.isEmpty else { return }
        let oneCharacter = trimmed.count == 1

        // (rank, entry position); at most one per engine.
        var found: [(rank: Int, position: Int, field: EngineMatch.Field, exact: Bool)] = []
        for (position, entry) in discovery.entries.enumerated() {
            var rank = Int.max
            var field = EngineMatch.Field.name
            var exact = false
            if !entry.keyword.isEmpty, !(oneCharacter && entry.keywordIsOneCharacter),
               EngineDiscoveryIndex.hasPrefix(entry.keyword, from: 0, needle) {
                exact = entry.keyword.count == needle.count
                rank = exact ? 0 : 2
                field = .keyword
            }
            if rank > 1 {
                for start in entry.wordStarts where EngineDiscoveryIndex.hasPrefix(entry.name, from: start, needle) {
                    let r = start == entry.wordStarts.first ? 1 : 3
                    if r < rank { rank = r; field = .name }
                    break
                }
            }
            if rank != Int.max { found.append((rank, position, field, exact)) }
        }
        found.sort { ($0.rank, $0.position) < ($1.rank, $1.position) }
        for f in found.prefix(limit) {
            let entry = discovery.entries[f.position]
            out.append(EngineMatch(engine: engines[entry.index], field: f.field, isExactKeyword: f.exact))
        }
    }
}
