import Foundation

/// A destination with the score the catalogue's matcher gave it.
public struct SettingsMatch: Sendable, Hashable {
    public let destination: SettingsDestination
    /// Higher is better. Comparable only between matches of one query.
    public let score: Int
}

/// A searchable catalogue of System Settings destinations.
///
/// `SettingsPaneCatalog.bundled` is the static macOS 27 table and needs no
/// scanning. `refreshed(with:)` reconciles a catalogue with what a
/// `SettingsPaneScanning` implementation found on the running Mac.
///
/// The catalogue is an immutable value: safe to share across threads.
public struct SettingsPaneCatalog: Sendable {
    /// Every destination, panes and sections, in catalogue order.
    public let destinations: [SettingsDestination]

    // Search index: every key (title, keyword, "parent title" form) folded
    // once into one byte arena. Per key the arena holds the spaced form
    // ("full disk access"), the compact form ("fulldiskaccess"), the offsets
    // of word starts inside the compact form, and the word initials ("fda").
    private let arena: [UInt8]
    private let keys: [Key]
    private let idToIndex: [String: Int]

    /// What a key is: the title or a keyword, of a pane or of a section.
    fileprivate enum Role: UInt8, Sendable {
        case paneTitle, paneKeyword, sectionTitle, sectionKeyword
    }

    private struct Key: Sendable {
        var destination: Int32
        var role: Role
        var spacedStart: Int32
        var spacedCount: Int32
        var compactStart: Int32
        var compactCount: Int32
        var wordStartsStart: Int32  // one byte per word: its offset in compact
        var wordCount: Int32
        var initialsStart: Int32
    }

    /// Builds a catalogue. Later destinations with an `id` already seen are
    /// dropped. Cost: one pass folding every title and keyword (measured at
    /// about 0.2 ms for the bundled table in a release build; see the tests).
    public init(destinations: [SettingsDestination]) {
        var unique: [SettingsDestination] = []
        var idToIndex: [String: Int] = [:]
        unique.reserveCapacity(destinations.count)
        for destination in destinations where idToIndex[destination.id] == nil {
            idToIndex[destination.id] = unique.count
            unique.append(destination)
        }
        var titles: [String: String] = [:]
        for destination in unique where destination.kind == .pane {
            titles[destination.paneIdentifier] = destination.title
        }

        var arena: [UInt8] = []
        var keys: [Key] = []
        func add(_ text: String, destination: Int, role: Role) {
            let spaced = TextFolding.key(text)
            guard !spaced.isEmpty, spaced.count <= 250 else { return }
            let spacedStart = arena.count
            arena.append(contentsOf: spaced)
            let compactStart = arena.count
            var wordStarts: [UInt8] = []
            var initials: [UInt8] = []
            var atWordStart = true
            var compactCount = 0
            for byte in spaced {
                if byte == 0x20 { atWordStart = true; continue }
                if atWordStart {
                    wordStarts.append(UInt8(compactCount))
                    initials.append(byte)
                    atWordStart = false
                }
                arena.append(byte)
                compactCount += 1
            }
            let wordStartsStart = arena.count
            arena.append(contentsOf: wordStarts)
            let initialsStart = arena.count
            arena.append(contentsOf: initials)
            keys.append(Key(
                destination: Int32(destination), role: role,
                spacedStart: Int32(spacedStart), spacedCount: Int32(spaced.count),
                compactStart: Int32(compactStart), compactCount: Int32(compactCount),
                wordStartsStart: Int32(wordStartsStart), wordCount: Int32(wordStarts.count),
                initialsStart: Int32(initialsStart)))
        }
        for (index, destination) in unique.enumerated() {
            let isPane = destination.kind == .pane
            add(destination.title, destination: index, role: isPane ? .paneTitle : .sectionTitle)
            for keyword in destination.keywords {
                add(keyword, destination: index, role: isPane ? .paneKeyword : .sectionKeyword)
            }
            if destination.kind == .section, let parent = titles[destination.paneIdentifier] {
                // "privacy camera", "sharing ssh": parent title in front.
                add(parent + " " + destination.title, destination: index, role: .sectionKeyword)
            }
        }
        self.destinations = unique
        self.arena = arena
        self.keys = keys
        self.idToIndex = idToIndex
    }

    /// The destination with this `id`, if the catalogue has it.
    public func destination(id: String) -> SettingsDestination? {
        idToIndex[id].map { destinations[$0] }
    }

    /// Whole panes only, in catalogue order.
    public var panes: [SettingsDestination] {
        destinations.filter { $0.kind == .pane }
    }

    /// Destinations matching `query`, best first, at most `limit`.
    ///
    /// Matching is case-, punctuation- and diacritic-insensitive, treats "&"
    /// and the word "and" alike (both are ignored), and looks at titles and
    /// keywords. From best to worst:
    ///
    /// 1. a pane whose title is, or starts with, the query;
    /// 2. a pane with a keyword that is exactly the query ("audio" → Sound);
    /// 3. a section whose title is, or starts with, the query;
    /// 4. a section keyword that is exactly the query, then any keyword
    ///    starting with it;
    /// 5. word prefixes in order ("priv sec", "privacy camera"), a later word
    ///    ("items"), word initials of two letters or more ("fda"), a
    ///    substring of three letters or more, and last a subsequence of three
    ///    letters or more that starts at a word start ("bltth", "sysprefs").
    ///
    /// Inside 1, 3 and 4 a shorter name wins, and a query that only matches
    /// with a space of the name removed ("files" in "File Sharing") ranks
    /// below one that does not need that ("files" in "Files and Folders"). A last query word that is, or begins, "settings",
    /// "preferences", "prefs", "pane" or "and" is optional: "bluetooth
    /// settings" finds Bluetooth. While that word is half typed ("bluetooth
    /// s") the pane ranks below anything matching every typed letter
    /// (Bluetooth Sharing).
    /// An empty or all-punctuation query returns nothing.
    ///
    /// Cost per call: one linear pass over the index (several hundred short
    /// keys in the bundled table), using stack buffers only; the only heap
    /// allocation is the returned array (a non-ASCII query also allocates
    /// once for Unicode folding). Only the first 512 bytes of the query are
    /// read (512 scalars when it is not ASCII) and the first 96 folded bytes
    /// are matched, so the cost does not grow with a pasted megabyte.
    /// Measured in `BenchmarkTests`; see the README for the numbers.
    public func search(_ query: String, limit: Int = 8) -> [SettingsMatch] {
        guard limit > 0, !destinations.isEmpty else { return [] }
        let capacity = 96
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: capacity * 2) { scratch in
            // Fold the query: spaced form in the first half, compact in the second.
            var spacedCount = 0
            TextFolding.fold(query, inputLimit: TextFolding.queryInputLimit) { byte in
                scratch[spacedCount] = byte
                spacedCount += 1
                return spacedCount < capacity
            }
            while spacedCount > 0, scratch[spacedCount - 1] == 0x20 { spacedCount -= 1 }
            guard spacedCount > 0 else { return [] }
            spacedCount = TextFolding.dropAnd(scratch, count: spacedCount)
            var compactCount = 0
            for i in 0..<spacedCount where scratch[i] != 0x20 {
                scratch[capacity + compactCount] = scratch[i]
                compactCount += 1
            }
            let spaced = UnsafeBufferPointer(rebasing: scratch[0..<spacedCount])
            let compact = UnsafeBufferPointer(rebasing: scratch[capacity..<(capacity + compactCount)])

            // The query again without an optional last word ("settings", "and", …).
            var shortSpaced = UnsafeBufferPointer(rebasing: scratch[0..<0])
            var shortCompact = shortSpaced
            var shortPenalty: Int32 = 0
            if let lastBreak = spaced.lastIndex(of: 0x20) {
                shortPenalty = Score.optionalWordPenalty(UnsafeBufferPointer(rebasing: spaced[(lastBreak + 1)...]))
            }
            if shortPenalty > 0, let lastBreak = spaced.lastIndex(of: 0x20) {
                shortSpaced = UnsafeBufferPointer(rebasing: scratch[0..<lastBreak])
                let dropped = spacedCount - lastBreak - 1
                shortCompact = UnsafeBufferPointer(rebasing: scratch[capacity..<(capacity + compactCount - dropped)])
            }

            return withUnsafeTemporaryAllocation(of: Int32.self, capacity: destinations.count) { best in
                best.initialize(repeating: 0)
                var matched = 0
                arena.withUnsafeBufferPointer { arena in
                    for key in keys {
                        var score = Score.score(key: key, arena: arena, spaced: spaced, compact: compact)
                        if shortCompact.count > 0 {
                            let short = Score.score(key: key, arena: arena, spaced: shortSpaced, compact: shortCompact)
                            if short > 0 { score = max(score, max(1, short - shortPenalty)) }
                        }
                        guard score > 0 else { continue }
                        let d = Int(key.destination)
                        if score > best[d] {
                            if best[d] == 0 { matched += 1 }
                            best[d] = score
                        }
                    }
                }
                guard matched > 0 else { return [] }
                var results: [SettingsMatch] = []
                results.reserveCapacity(min(limit, matched))
                // Selection of the top `limit`: k passes over a short array,
                // ties broken by catalogue order.
                for _ in 0..<min(limit, matched) {
                    var top = -1
                    var topScore: Int32 = 0
                    for d in 0..<destinations.count where best[d] > topScore {
                        top = d
                        topScore = best[d]
                    }
                    guard top >= 0 else { break }
                    results.append(SettingsMatch(destination: destinations[top], score: Int(topScore)))
                    best[top] = 0
                }
                return results
            }
        }
    }

    // Score bands, best first (see `search`):
    //   2000        pane title, exact
    //   1830–1900   pane title, prefix
    //   1700        pane keyword, exact
    //   1600        section title, exact
    //   1430–1500   section title, prefix
    //   1300        section keyword, exact
    //   1180–1250   any keyword, prefix
    //   below 1100  word prefixes 1000, later word 900, initials 800,
    //               substring 600, subsequence 300–400; a keyword loses 60
    //               and a pane title gains 80 in these.
    // The order of the first five is what keeps the top row still while a
    // pane's name is typed: once its title prefix wins, no keyword of another
    // pane and no section can pass it.
    private enum Score {
        static let keywordPenalty: Int32 = 60
        static let paneTitleBonus: Int32 = 80

        @inline(__always)
        static func hasPrefix(
            _ hay: UnsafeBufferPointer<UInt8>, at offset: Int, count: Int,
            _ needle: UnsafeBufferPointer<UInt8>
        ) -> Bool {
            guard needle.count <= count else { return false }
            for i in 0..<needle.count where hay[offset + i] != needle[i] { return false }
            return true
        }

        /// What to take off a match found only after dropping the query's
        /// last word, or 0 if that word may not be dropped.
        ///
        /// - "settings", "preferences", "prefs", "pane" in full, and "a" or
        ///   "an" (the start of "and"): 700. A pane named by the other words
        ///   (at least 1830 - 700) then stays above anything that matches the
        ///   last word only as a word prefix (at most 1080), so "displays
        ///   settings" is Displays and "users a" keeps Users & Groups on top.
        /// - A beginning of one of those words ("bluetooth s"): 1100, which
        ///   puts the pane below every match that uses the typed letters
        ///   (Bluetooth Sharing) but keeps it in the list.
        static func optionalWordPenalty(_ word: UnsafeBufferPointer<UInt8>) -> Int32 {
            func match(_ full: StaticString) -> Int32 {
                guard word.count <= full.utf8CodeUnitCount else { return 0 }
                for i in 0..<word.count where full.utf8Start[i] != word[i] { return 0 }
                return word.count == full.utf8CodeUnitCount ? 700 : 1100
            }
            guard word.count > 0 else { return 0 }
            if match("and") > 0 { return 700 }
            // Smallest non-zero penalty: "prefs" in full, not a beginning of "preferences".
            var penalty: Int32 = 0
            @inline(__always) func take(_ candidate: Int32) {
                if candidate > 0, penalty == 0 || candidate < penalty { penalty = candidate }
            }
            take(match("settings"))
            take(match("preferences"))
            take(match("prefs"))
            take(match("pane"))
            return penalty
        }

        static func score(
            key: Key, arena: UnsafeBufferPointer<UInt8>,
            spaced: UnsafeBufferPointer<UInt8>, compact: UnsafeBufferPointer<UInt8>
        ) -> Int32 {
            let cStart = Int(key.compactStart), cCount = Int(key.compactCount)
            let qCount = compact.count
            let wordCount = Int(key.wordCount)
            // 1–2. Exact and prefix on the compact form.
            if hasPrefix(arena, at: cStart, count: cCount, compact) {
                if qCount == cCount {
                    switch key.role {
                    case .paneTitle: return 2000
                    case .paneKeyword: return 1700
                    case .sectionTitle: return 1600
                    case .sectionKeyword: return 1300
                    }
                }
                var quality: Int32 = 100 - Int32(min(cCount - qCount, 40))
                // Matches only with the key's spaces removed: "files" in "file sharing".
                if !hasPrefix(arena, at: Int(key.spacedStart), count: Int(key.spacedCount), spaced) { quality -= 30 }
                switch key.role {
                case .paneTitle: return 1800 + quality
                case .sectionTitle: return 1400 + quality
                case .paneKeyword, .sectionKeyword: return 1150 + quality
                }
            }
            let adjust: Int32
            switch key.role {
            case .paneTitle: adjust = paneTitleBonus
            case .sectionTitle: adjust = 0
            case .paneKeyword, .sectionKeyword: adjust = -keywordPenalty
            }
            // 3. Each query word is a prefix of a later key word, in order.
            if wordPrefixes(key: key, arena: arena, spaced: spaced) { return 1000 + adjust }
            // 4. Query starts at a later word of the key.
            if wordCount > 1, qCount <= cCount {
                for w in 1..<wordCount {
                    let offset = Int(arena[Int(key.wordStartsStart) + w])
                    if hasPrefix(arena, at: cStart + offset, count: cCount - offset, compact) {
                        return 900 - Int32(min(w, 20)) + adjust
                    }
                }
            }
            // 5. Word initials.
            if qCount >= 2, qCount <= wordCount,
               hasPrefix(arena, at: Int(key.initialsStart), count: wordCount, compact) {
                return 800 + adjust
            }
            guard qCount >= 3, qCount < cCount else { return 0 }
            // 6. Substring anywhere.
            for offset in 1...(cCount - qCount)
            where hasPrefix(arena, at: cStart + offset, count: cCount - offset, compact) {
                return 600 + adjust
            }
            // 7. Subsequence starting at a word start: "bltth", "sysprefs".
            var bestQuality: Int32 = -1
            for w in 0..<wordCount {
                let offset = Int(arena[Int(key.wordStartsStart) + w])
                guard arena[cStart + offset] == compact[0], cCount - offset >= qCount else { continue }
                var k = offset + 1
                var q = 1
                var nextWord = w + 1
                var wordStartHits: Int32 = 1
                while q < qCount, k < cCount {
                    while nextWord < wordCount, Int(arena[Int(key.wordStartsStart) + nextWord]) < k { nextWord += 1 }
                    if arena[cStart + k] == compact[q] {
                        if nextWord < wordCount, Int(arena[Int(key.wordStartsStart) + nextWord]) == k { wordStartHits += 1 }
                        q += 1
                    }
                    k += 1
                }
                // Letters scattered over more than about twice the query's
                // length are noise, not an abbreviation.
                guard q == qCount, k - offset <= 2 * qCount + 2 else { continue }
                let gaps = Int32(min(k - offset - qCount, 40))
                bestQuality = max(bestQuality, min(wordStartHits * 15, 60) + 40 - gaps)
            }
            return bestQuality < 0 ? 0 : 300 + bestQuality + adjust
        }

        static func wordPrefixes(
            key: Key, arena: UnsafeBufferPointer<UInt8>, spaced: UnsafeBufferPointer<UInt8>
        ) -> Bool {
            let kStart = Int(key.spacedStart), kEnd = kStart + Int(key.spacedCount)
            var k = kStart
            var q = 0
            var words = 0
            while q < spaced.count {
                var qEnd = q
                while qEnd < spaced.count, spaced[qEnd] != 0x20 { qEnd += 1 }
                let needle = UnsafeBufferPointer(rebasing: spaced[q..<qEnd])
                var found = false
                while k < kEnd {
                    var wordEnd = k
                    while wordEnd < kEnd, arena[wordEnd] != 0x20 { wordEnd += 1 }
                    let isMatch = hasPrefix(arena, at: k, count: wordEnd - k, needle)
                    k = min(wordEnd + 1, kEnd)
                    if isMatch { found = true; break }
                }
                guard found else { return false }
                words += 1
                q = qEnd + 1
            }
            return words > 0
        }
    }
}
