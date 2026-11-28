import Foundation

/// An immutable search index over a table of entries.
///
/// Memory: one flat byte buffer holding every entry's folded name and
/// keywords (about 215 KB for the bundled table) plus three small arrays.
///
/// Query cost: a linear scan of that buffer once per query word. There is no
/// per-entry allocation; a query allocates only its result array. See the
/// README for measured times.
public struct EmojiIndex: Sendable {
    /// One search hit. `index` is a position in `entries`.
    public struct Match: Sendable, Equatable {
        public let index: Int
        public let score: Int
    }

    /// The entries, in table order (grouped by category).
    public let entries: [EmojiEntry]
    /// Metadata of the table this index was built from (empty for custom tables).
    public let metadata: [String: String]
    /// Lines of the table that were skipped as malformed.
    public let issues: [EmojiTable.Issue]

    // Folded words of every entry: name words, then keyword words, each
    // followed by 0x20. Entry i owns bytes[starts[i] ..< starts[i + 1]] and
    // its name words end at nameEnds[i].
    private let bytes: [UInt8]
    private let starts: [UInt32]
    private let nameEnds: [UInt32]
    private let popularityBonus: [Int16]
    private let popularityOrder: [Int32]
    private let byKey: [String: Int32]

    /// The index over the bundled table. Built once on first use (a few
    /// milliseconds: see README); touch it at launch to keep that off the
    /// first keystroke.
    public static let bundled: EmojiIndex = EmojiIndex(tableText: EmojiTable.bundledText)

    /// Builds an index from table text (see `EmojiTable`).
    public init(tableText: String) {
        let parsed = EmojiTable.parse(tableText)
        self.init(entries: parsed.entries, metadata: parsed.metadata, issues: parsed.issues)
    }

    /// Builds an index from entries. Later entries whose string repeats an
    /// earlier one are dropped.
    public init(entries: [EmojiEntry]) {
        self.init(entries: entries, metadata: [:], issues: [])
    }

    private init(entries input: [EmojiEntry], metadata: [String: String], issues: [EmojiTable.Issue]) {
        var entries: [EmojiEntry] = []
        entries.reserveCapacity(input.count)
        var byKey: [String: Int32] = [:]
        byKey.reserveCapacity(input.count)
        var seen = Set<String>()
        var bytes: [UInt8] = []
        bytes.reserveCapacity(input.count * 72)
        var starts: [UInt32] = []
        var nameEnds: [UInt32] = []
        var maxRank = 1
        for e in input where !e.string.isEmpty && seen.insert(e.string).inserted {
            starts.append(UInt32(bytes.count))
            EmojiFold.appendWords(of: e.name, to: &bytes)
            nameEnds.append(UInt32(bytes.count))
            EmojiFold.appendWords(of: e.keywordText, to: &bytes)
            let key = EmojiText.lookupKey(e.string)
            if byKey[key] == nil { byKey[key] = Int32(entries.count) }
            maxRank = max(maxRank, e.popularityRank)
            entries.append(e)
        }
        // An exact string always finds its own entry, so the text symbol "©"
        // and the emoji "©️" (same key) stay distinct.
        for (i, e) in entries.enumerated() { byKey[e.string] = Int32(i) }
        starts.append(UInt32(bytes.count))
        bytes.append(0x20) // sentinel so one-past-the-end reads stay in bounds

        let logMax = log(Double(maxRank) + 1)
        self.popularityBonus = entries.map { e in
            e.popularityRank > 0 ? Int16(Double(Score.popularityMax) * (1 - log(Double(e.popularityRank)) / logMax)) : 0
        }
        self.popularityOrder = entries.indices.sorted { a, b in
            let ra = entries[a].popularityRank, rb = entries[b].popularityRank
            if (ra > 0) != (rb > 0) { return ra > 0 }
            return ra != rb ? ra < rb : a < b
        }.map(Int32.init)
        self.entries = entries
        self.metadata = metadata
        self.issues = issues
        self.bytes = bytes
        self.starts = starts
        self.nameEnds = nameEnds
        self.byKey = byKey
    }

    /// Size in bytes of the folded search buffer (for diagnostics).
    public var searchBufferSize: Int { bytes.count }

    // MARK: Lookup

    /// The entry for an emoji or symbol string: the exact string if listed,
    /// otherwise ignoring skin tone and variation selectors ("👍🏽" finds "👍").
    public func entry(for string: String) -> EmojiEntry? {
        indexOfEntry(for: string).map { entries[$0] }
    }

    package func indexOfEntry(for string: String) -> Int? {
        (byKey[string] ?? byKey[EmojiText.lookupKey(string)]).map(Int.init)
    }

    /// The entries of one category, in picker order.
    public func entries(in category: EmojiCategory) -> [EmojiEntry] {
        entries.filter { $0.category == category }
    }

    /// The categories that have at least one entry, in display order.
    public var categories: [EmojiCategory] {
        let present = Set(entries.map(\.category))
        return EmojiCategory.allCases.filter(present.contains)
    }

    /// The six forms of a tone-capable entry (default first, then light to
    /// dark), or just its string if it has no skin tones.
    public func variants(of entry: EmojiEntry) -> [String] {
        guard entry.supportsSkinTone else { return [entry.string] }
        return EmojiSkinTone.allCases.map { EmojiText.applying($0, to: entry.string) }
    }

    // MARK: Search

    /// Score constants. A query word scores by its best hit in the entry;
    /// the entry's score is the sum over the query words, plus bonuses.
    enum Score {
        static let nameWord: Int32 = 100        // word equals a word of the name
        static let namePrefix: Int32 = 75       // word starts a word of the name (+ up to 10 by coverage)
        static let firstWord: Int32 = 2         // ... and that word is the first of the name
        static let keyword: Int32 = 60          // word equals a keyword
        static let keywordPrefix: Int32 = 40    // word starts a keyword
        static let nameSubstring: Int32 = 25    // word is inside a name word (3+ letters only)
        static let keywordSubstring: Int32 = 12 // word is inside a keyword (3+ letters only)
        static let wholeName: Int32 = 60        // the query is the whole name
        static let namePrefixWhole: Int32 = 15  // a query of two or more words is the start of the name
        static let popularityMax = 40           // most popular entry; falls off with log(rank)
        static let usageMax = 60                // heavily used entry (applied by EmojiSearcher)
    }

    static let maxQueryBytes = 96
    static let maxQueryWords = 8
    /// A longer query is cut to this many Unicode scalars before anything
    /// else looks at it, so a huge paste costs the same as a short query.
    static let maxQueryScalars = 256

    /// Filler words. In a query that also has other words these are optional:
    /// they add a quarter of their score where they match but never remove an entry, so
    /// "trinidad and tobago" finds "Trinidad & Tobago" and a row does not
    /// vanish while "and" is being typed. A query made only of filler words
    /// ("a", "in on") is matched like any other.
    package static let fillerWords: [String] = ["a", "an", "and", "the", "of", "with", "in", "on", "for", "to", "or"]
    private static let fillerBytes: [[UInt8]] = fillerWords.map { Array($0.utf8) }

    @inline(__always)
    private static func isFiller(_ word: UnsafePointer<UInt8>, _ length: Int) -> Bool {
        guard length <= 4 else { return false }
        for f in fillerBytes where f.count == length {
            var j = 0
            while j < length && f[j] == word[j] { j += 1 }
            if j == length { return true }
        }
        return false
    }

    /// The best `limit` entries for `query`, best first.
    ///
    /// Matching: the query is split into words; every word must match the
    /// entry, as a whole word, a word start or (for words of three or more
    /// letters) a substring of its name or keywords. Filler words ("and",
    /// "of", "the": see `fillerWords`) are optional when the query has other
    /// words. Case, accents and punctuation are ignored, so ":thumbs_up:"
    /// equals "thumbs up". Ties go to the more popular entry, then to table
    /// order.
    ///
    /// A query that is itself a listed emoji or symbol returns that entry
    /// ("👍🏽", "—", "$"); one made of several returns each that is listed.
    /// Otherwise a blank query (nothing but whitespace, punctuation, control
    /// and format characters and variation selectors) returns the most
    /// popular entries, and a query with content but nothing searchable in
    /// it ("∰", a lone regional indicator) returns nothing.
    ///
    /// Only the first 256 Unicode scalars of a query are looked at, and of
    /// those the first 96 bytes of letters and 8 words.
    public func search(_ query: String, limit: Int = 50) -> [Match] {
        var out: [Match] = []
        search(query, limit: limit, usageBonus: nil, into: &out)
        return out
    }

    /// As `search(_:limit:)`, writing into a caller-owned array (cleared
    /// first, capacity kept), so a host that reuses one buffer across
    /// keystrokes allocates nothing per query.
    public func search(_ query: String, limit: Int, into out: inout [Match]) {
        search(query, limit: limit, usageBonus: nil, into: &out)
    }

    /// The core. `usageBonus`, if given, holds one extra score per entry.
    /// Returns true if the query was blank (and `out` holds the popular list).
    @discardableResult
    package func search(_ query: String, limit: Int, usageBonus: [Int16]?, into out: inout [Match]) -> Bool {
        out.removeAll(keepingCapacity: true)
        let limit = min(limit, entries.count)
        let usage = (usageBonus?.count == entries.count) ? usageBonus : nil

        var query = query
        if query.utf8.count > Self.maxQueryScalars {
            // Possibly too long: cut on a scalar boundary (allocates; long queries only).
            query = String(query.unicodeScalars.prefix(Self.maxQueryScalars))
        }
        let original = query
        var isASCII = true
        for b in query.utf8 where b >= 0x80 { isASCII = false; break }
        if !isASCII {
            // An emoji or symbol typed or pasted as the query finds itself.
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if let i = indexOfEntry(for: trimmed) {
                if limit > 0 { out.append(Match(index: i, score: Self.exactScore)) }
                return false
            }
            // Fold accents once (allocates; only on this rare path).
            query = EmojiFold.words(of: query).joined(separator: " ")
        }

        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.maxQueryBytes + 1) { q in
            withUnsafeTemporaryAllocation(of: Int.self, capacity: Self.maxQueryWords * 3) { words in
                // Fold the query into q as "word word word " and record
                // (start, length, optional) triples.
                var qLen = 0, wordCount = 0, wordStart = -1
                for b in query.utf8 {
                    var c = b
                    if c >= 0x41 && c <= 0x5A { c |= 0x20 }
                    let isWordByte = (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) || c >= 0x80
                    if isWordByte {
                        if qLen >= Self.maxQueryBytes { break }
                        if wordStart < 0 {
                            if wordCount == Self.maxQueryWords { break }
                            wordStart = qLen
                        }
                        q[qLen] = c; qLen += 1
                    } else if c == 0x27 {
                        continue
                    } else if wordStart >= 0 {
                        words[wordCount * 3] = wordStart; words[wordCount * 3 + 1] = qLen - wordStart
                        wordCount += 1; wordStart = -1
                        q[qLen] = 0x20; qLen += 1
                    }
                }
                if wordStart >= 0 {
                    words[wordCount * 3] = wordStart; words[wordCount * 3 + 1] = qLen - wordStart
                    wordCount += 1
                    q[qLen] = 0x20; qLen += 1
                }

                if wordCount == 0 {
                    // A listed symbol that has no letters ("$", or "#" in a custom table).
                    if isASCII, let i = indexOfEntry(for: original.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        if limit > 0 { out.append(Match(index: i, score: Self.exactScore)) }
                        return false
                    }
                    if EmojiFold.isBlank(original.unicodeScalars) {
                        for i in popularityOrder.prefix(max(0, limit)) {
                            out.append(Match(index: Int(i), score: Int(popularityBonus[Int(i)])))
                        }
                        return true
                    }
                    // Content, but no letters: the listed emoji and symbols it
                    // contains ("$", "→→", "👍👍"), or nothing.
                    appendEntries(containedIn: original, limit: limit, into: &out)
                    return false
                }
                guard limit > 0 else { return false }
                // Filler words are optional unless the query has nothing else.
                var required = 0
                for w in 0..<wordCount {
                    let filler = Self.isFiller(q.baseAddress! + words[w * 3], words[w * 3 + 1])
                    words[w * 3 + 2] = filler ? 1 : 0
                    if !filler { required += 1 }
                }
                if required == 0 { for w in 0..<wordCount { words[w * 3 + 2] = 0 } }
                out.reserveCapacity(limit)
                scan(q: UnsafeBufferPointer(rebasing: q[0..<qLen]), words: UnsafeBufferPointer(words),
                     wordCount: wordCount, limit: limit, usage: usage, into: &out)
                return false
            }
        }
    }

    private static let exactScore = Int(Score.nameWord + Score.wholeName) * 2

    /// The entries for the grapheme clusters of `text`, in order, each once.
    private func appendEntries(containedIn text: String, limit: Int, into out: inout [Match]) {
        guard limit > 0 else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = indexOfEntry(for: trimmed) {
            out.append(Match(index: i, score: Self.exactScore))
            return
        }
        for character in trimmed {
            guard out.count < limit else { return }
            guard let i = indexOfEntry(for: String(character)), !out.contains(where: { $0.index == i }) else { continue }
            out.append(Match(index: i, score: Self.exactScore))
        }
    }

    private func scan(q: UnsafeBufferPointer<UInt8>, words: UnsafeBufferPointer<Int>, wordCount: Int,
                      limit: Int, usage: [Int16]?, into out: inout [Match]) {
        let count = entries.count
        bytes.withUnsafeBufferPointer { b in
            starts.withUnsafeBufferPointer { starts in
                nameEnds.withUnsafeBufferPointer { nameEnds in
                    popularityBonus.withUnsafeBufferPointer { popularity in
                        var threshold = Int.min // score of the current last place once `out` is full
                        for i in 0..<count {
                            let lo = Int(starts[i]), hi = Int(starts[i + 1]), nameEnd = Int(nameEnds[i])
                            var total: Int32 = 0
                            var matched = true
                            for w in 0..<wordCount {
                                let s = Self.wordScore(b, lo: lo, nameEnd: nameEnd, hi: hi,
                                                       word: q.baseAddress! + words[w * 3], length: words[w * 3 + 1])
                                if words[w * 3 + 2] != 0 {
                                    // An optional filler word: a quarter of its score, and
                                    // no penalty if absent, so "heart and" still ranks by "heart".
                                    total += s >> 2
                                    continue
                                }
                                if s == 0 { matched = false; break }
                                total += s
                            }
                            guard matched else { continue }
                            // Whole-query bonus: the folded query against the folded name.
                            let nameLen = nameEnd - lo
                            if nameLen >= q.count - 1 {
                                var j = 0
                                let n = q.count - 1 // without the trailing space
                                while j < n && b[lo + j] == q[j] { j += 1 }
                                if j == n {
                                    if nameLen == q.count { total += Score.wholeName }
                                    else if wordCount > 1 { total += Score.namePrefixWhole }
                                }
                            }
                            var score = Int(total) + Int(popularity[i])
                            if let usage { score += Int(usage[i]) }
                            guard out.count < limit || score > threshold else { continue }
                            // Insert, keeping `out` sorted best first; equal scores keep table order.
                            if out.count == limit { out.removeLast() }
                            var pos = out.count
                            while pos > 0 && out[pos - 1].score < score { pos -= 1 }
                            out.insert(Match(index: i, score: score), at: pos)
                            if out.count == limit { threshold = out[limit - 1].score }
                        }
                    }
                }
            }
        }
    }

    /// The best score of one query word within one entry's bytes, 0 if absent.
    @inline(__always)
    private static func wordScore(_ b: UnsafeBufferPointer<UInt8>, lo: Int, nameEnd: Int, hi: Int,
                                  word: UnsafePointer<UInt8>, length: Int) -> Int32 {
        var best: Int32 = 0
        let base = b.baseAddress!
        let first = Int32(word[0])
        // A hit must leave room for the word's trailing space.
        var last = hi - length - 1
        var p = lo
        while p <= last {
            // memchr finds the next candidate position; most entries have none.
            guard let hit = memchr(base + p, first, last - p + 1) else { break }
            p = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
            var j = 1
            while j < length && b[p + j] == word[j] { j += 1 }
            if j == length {
                let atWordStart = p == lo || b[p - 1] == 0x20
                let atWordEnd = b[p + length] == 0x20
                let inName = p < nameEnd
                var s: Int32 = 0
                if atWordStart {
                    if inName {
                        if atWordEnd {
                            s = Score.nameWord
                        } else {
                            var end = p + length
                            while b[end] != 0x20 { end += 1 }
                            s = Score.namePrefix + Int32(10 * length / (end - p))
                        }
                        if p == lo { s += Score.firstWord }
                    } else {
                        s = atWordEnd ? Score.keyword : Score.keywordPrefix
                    }
                } else if length >= 3 {
                    s = inName ? Score.nameSubstring : Score.keywordSubstring
                }
                if s > best {
                    best = s
                    if best >= Score.nameWord { return best }
                    // Nothing in the keywords can beat a name hit of keyword strength
                    // or better: stop looking at the end of the name.
                    if best >= Score.keyword { last = min(last, nameEnd - 1) }
                }
            }
            p += 1
        }
        return best
    }
}
