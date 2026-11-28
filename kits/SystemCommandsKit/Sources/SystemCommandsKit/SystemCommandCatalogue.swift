import Foundation

/// How well a query matched a command's best phrase. Lower is better.
public enum SystemCommandMatchTier: Int, Sendable, Comparable {
    /// The query is the whole phrase ("reboot").
    case exact = 0
    /// The query starts the phrase ("rest" for "restart").
    case prefix = 1
    /// The query starts a later word of the phrase ("dark" for "toggle dark mode").
    case wordPrefix = 2

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One search hit.
public struct SystemCommandMatch: Sendable, Equatable {
    public let command: SystemCommand
    public let tier: SystemCommandMatchTier
    /// The phrase (title or alias) that produced ``tier``, as written in the catalogue.
    public let matchedTerm: String
    /// True when ``matchedTerm`` is an alias rather than the title.
    public let matchedAlias: Bool
    let order: Int
}

/// An ordered set of commands with a prebuilt search index.
///
/// Build once (or once per panel show via ``filtered(settings:availability:)``); the
/// value is immutable and `Sendable`, so it can be read from any thread.
public struct SystemCommandCatalogue: Sendable {
    /// Commands in display order. Duplicate ids are dropped, first one wins.
    public let commands: [SystemCommand]

    private struct Entry: Sendable {
        var terms: [[UInt8]]
    }
    private let entries: [Entry]
    private let indexByID: [SystemCommandID: Int]

    public init(commands: [SystemCommand]) {
        var kept: [SystemCommand] = []
        var entries: [Entry] = []
        var indexByID: [SystemCommandID: Int] = [:]
        kept.reserveCapacity(commands.count)
        for command in commands where indexByID[command.id] == nil {
            indexByID[command.id] = kept.count
            kept.append(command)
            entries.append(Entry(terms: command.searchTerms.map(Self.fold)))
        }
        self.commands = kept
        self.entries = entries
        self.indexByID = indexByID
    }

    /// O(1) lookup by id.
    public func command(id: SystemCommandID) -> SystemCommand? {
        indexByID[id].map { commands[$0] }
    }

    /// The commands the user should see right now: enabled in `settings` and available
    /// per `availability`. Rebuilds the index, so call it when the panel shows or when
    /// either input changes, not per keystroke (measured at a few microseconds anyway).
    public func filtered(
        settings: SystemCommandSettings,
        availability: SystemAvailability = .assumeAll
    ) -> SystemCommandCatalogue {
        SystemCommandCatalogue(commands: commands.filter {
            settings.isEnabled($0.id) && availability.isAvailable($0)
        })
    }

    /// Commands whose title or an alias matches `query`. Order: best tier first; within a
    /// tier, commands matched by their title before commands matched only by an alias
    /// (so "un" offers Unmute before Eject All Disks' alias "unmount all disks"); then
    /// catalogue order.
    ///
    /// Matching is case-, diacritic- and width-insensitive, ignores leading/trailing
    /// whitespace and collapses inner runs of whitespace. A query matches a phrase when
    /// it is the whole phrase, a prefix of it, or a prefix starting at a later word. A
    /// hyphen counts as a space on both sides, so "shut-down" finds "Shut Down". There is no mid-word or subsequence matching: the
    /// app's own matcher can be run over ``SystemCommand/searchTerms`` for that. An empty
    /// query returns nothing.
    ///
    /// Per-keystroke cost: one small byte array for the folded query and one result
    /// array; phrases were folded at init. Linear in total phrase bytes (about 700 for
    /// the standard catalogue). See the README for measured timings.
    public func search(_ query: String, limit: Int = .max) -> [SystemCommandMatch] {
        guard limit > 0 else { return [] }
        let needle = Self.fold(query)
        guard !needle.isEmpty else { return [] }

        var matches: [SystemCommandMatch] = []
        for (index, entry) in entries.enumerated() {
            var best: (tier: SystemCommandMatchTier, term: Int)?
            for (termIndex, term) in entry.terms.enumerated() {
                guard let tier = Self.tier(of: needle, in: term) else { continue }
                if best == nil || tier < best!.tier { best = (tier, termIndex) }
                if tier == .exact { break }
            }
            if let best {
                let command = commands[index]
                matches.append(SystemCommandMatch(
                    command: command,
                    tier: best.tier,
                    matchedTerm: command.searchTerms[best.term],
                    matchedAlias: best.term != 0,
                    order: index))
            }
        }
        matches.sort {
            ($0.tier.rawValue, $0.matchedAlias ? 1 : 0, $0.order)
                < ($1.tier.rawValue, $1.matchedAlias ? 1 : 0, $1.order)
        }
        if matches.count > limit { matches.removeLast(matches.count - limit) }
        return matches
    }

    // MARK: Folding and matching

    private static let space: UInt8 = 0x20
    private static let hyphen: UInt8 = 0x2D

    /// Lowercases, strips diacritics, turns `-` into a space, trims and collapses
    /// whitespace. ASCII input takes a
    /// single pass with no intermediate String.
    static func fold(_ string: String) -> [UInt8] {
        var isASCII = true
        for byte in string.utf8 where byte >= 0x80 {
            isASCII = false
            break
        }
        if isASCII { return foldBytes(string.utf8) }
        let folded = string.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        // Unicode spaces (no-break, ideographic, ...) become plain spaces before trimming.
        let spaced = String(String.UnicodeScalarView(folded.unicodeScalars.map {
            $0.properties.isWhitespace ? " " : $0
        }))
        return foldBytes(spaced.utf8)
    }

    private static func foldBytes(_ bytes: String.UTF8View) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var pendingSpace = false
        for byte in bytes {
            if byte == space || byte == hyphen || (byte >= 0x09 && byte <= 0x0D) {
                pendingSpace = !out.isEmpty
                continue
            }
            if pendingSpace {
                out.append(space)
                pendingSpace = false
            }
            out.append(byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte)
        }
        return out
    }

    private static func tier(of needle: [UInt8], in term: [UInt8]) -> SystemCommandMatchTier? {
        let n = needle.count
        let t = term.count
        guard n <= t else { return nil }
        var start = 0
        while start + n <= t {
            if start == 0 || term[start - 1] == space {
                var i = 0
                while i < n && term[start + i] == needle[i] { i += 1 }
                if i == n {
                    if start > 0 { return .wordPrefix }
                    return n == t ? .exact : .prefix
                }
            }
            start += 1
        }
        return nil
    }
}
