import Foundation

/// A keyword another feature of the app owns, for the app-wide Keywords
/// table (SPEC §16): `:` emoji, `=` maths, `ask`, `clip`, `quit` …
public struct ReservedKeyword: Sendable, Hashable {
    /// What the user types ("clip", ":").
    public var keyword: String
    /// The feature, as the user knows it ("Clipboard History").
    public var owner: String
    /// The feature takes any text that *starts* with `keyword` (":smile"),
    /// not only the whole word. Typical for one-character prefixes.
    public var matchesAsPrefix: Bool

    public init(keyword: String, owner: String, matchesAsPrefix: Bool = false) {
        self.keyword = keyword
        self.owner = owner
        self.matchesAsPrefix = matchesAsPrefix
    }
}

/// Why a keyword cannot be used, in plain words for the inline message.
public struct KeywordClash: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Another feature has the same keyword.
        case feature(owner: String)
        /// Another feature takes everything starting with `prefix`.
        case featurePrefix(owner: String, prefix: String)
        /// Another search engine has it.
        case engine(id: String, name: String)
        /// The keyword breaks a rule of its own (empty, spaces, too long, …).
        case invalid(SearchValidationIssue.Reason)
    }

    /// The keyword as it would be stored (trimmed, lowercased).
    public var keyword: String
    public var kind: Kind
    /// For example: "“clip” is already used by Clipboard History."
    public var message: String
}

extension SearchValidation {
    /// Every reason `keyword` cannot be given to the engine `engineID`:
    /// rule violations first, then clashes with other features (`reserved`,
    /// passed in by the app), then with other engines. Empty means it can be
    /// used. Comparison is on the stored form (trimmed, lowercased).
    ///
    /// `builtIn` is the launcher's own reserved set, checked by the same rule
    /// as `SearchEngineStore.update` (a keyword that is one of them, or starts
    /// with a one-character symbol among them, is `.invalid(.reserved)`). Pass
    /// the store's `reservedKeywords` (or call
    /// `SearchEngineStore.keywordClashes`) so the two always agree.
    public static func keywordClashes(
        for keyword: String,
        engineID: String?,
        engines: [SearchEngine],
        reserved: [ReservedKeyword],
        builtIn: Set<String> = defaultReservedKeywords
    ) -> [KeywordClash] {
        let k = normalizedKeyword(keyword)
        var out: [KeywordClash] = []
        // The rule checks, including the launcher's own reserved keywords;
        // the engine and feature checks are done below in more detail.
        for reason in validateKeyword(keyword, engineID: engineID, others: [], reserved: builtIn) {
            out.append(KeywordClash(keyword: k, kind: .invalid(reason), message: message(for: reason, keyword: k)))
        }
        if k.isEmpty { return out }
        for r in reserved {
            let owned = normalizedKeyword(r.keyword)
            guard !owned.isEmpty else { continue }
            if owned == k {
                out.append(KeywordClash(
                    keyword: k, kind: .feature(owner: r.owner),
                    message: "\u{201C}\(k)\u{201D} is already used by \(r.owner)."))
            } else if r.matchesAsPrefix, k.hasPrefix(owned) {
                out.append(KeywordClash(
                    keyword: k, kind: .featurePrefix(owner: r.owner, prefix: owned),
                    message: "Text starting with \u{201C}\(owned)\u{201D} goes to \(r.owner), so \u{201C}\(k)\u{201D} would never reach this search."))
            }
        }
        for e in engines where e.id != engineID && normalizedKeyword(e.keyword) == k {
            out.append(KeywordClash(
                keyword: k, kind: .engine(id: e.id, name: e.name),
                message: "\u{201C}\(k)\u{201D} is already the keyword for \(e.name)."))
        }
        return out
    }

    /// Clashes for every engine in a table, keyed by engine id (engines with
    /// none are left out), for showing inline in the Keywords table. Both
    /// engines of a duplicated keyword are reported.
    public static func keywordClashes(
        engines: [SearchEngine],
        reserved: [ReservedKeyword],
        builtIn: Set<String> = defaultReservedKeywords
    ) -> [String: [KeywordClash]] {
        var out: [String: [KeywordClash]] = [:]
        for e in engines {
            let clashes = keywordClashes(for: e.keyword, engineID: e.id, engines: engines, reserved: reserved, builtIn: builtIn)
            if !clashes.isEmpty { out[e.id] = clashes }
        }
        return out
    }

    /// A plain sentence for a keyword rule violation.
    public static func message(for reason: SearchValidationIssue.Reason, keyword: String) -> String {
        switch reason {
        case .empty: return "Enter a keyword."
        case .duplicate(let id): return "\u{201C}\(keyword)\u{201D} is already the keyword for another search (\(id))."
        case .reserved: return "\u{201C}\(keyword)\u{201D} is used by Monocle itself."
        case .containsWhitespace: return "A keyword cannot contain spaces."
        case .tooLong: return "A keyword can have at most \(maxKeywordLength) characters."
        case .looksLikeURL: return "\u{201C}\(keyword)\u{201D} would be read as a web address."
        case .invisibleCharacters: return "The keyword contains a character that cannot be seen."
        case .template: return "The search address is not valid."
        }
    }
}

extension SearchEngineStore {
    /// `SearchValidation.keywordClashes` against this store's table and its
    /// own `reservedKeywords`: empty exactly when the keyword rules of
    /// `update` (plus the other features in `reserved`) allow it.
    public func keywordClashes(for keyword: String, engineID: String?, reserved: [ReservedKeyword]) -> [KeywordClash] {
        SearchValidation.keywordClashes(
            for: keyword, engineID: engineID, engines: table.engines, reserved: reserved, builtIn: reservedKeywords)
    }

    /// Clashes for every engine in this store's table, keyed by engine id.
    public func keywordClashes(reserved: [ReservedKeyword]) -> [String: [KeywordClash]] {
        SearchValidation.keywordClashes(engines: table.engines, reserved: reserved, builtIn: reservedKeywords)
    }
}
