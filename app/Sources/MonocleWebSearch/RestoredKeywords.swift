import Foundation
import SearchKit

/// What Restore Defaults gave a shipped engine whose own keyword was taken (SPEC 16).
///
/// SearchKit's `restoreDefaults` puts every shipped engine back with its shipped keyword, but an
/// engine the user added keeps the keyword it has, and a feature may have been renamed to one: the
/// restored engine was then left with no keyword at all, and nothing said so. `resolve` decides,
/// in a fixed order, what each such engine gets instead.
struct RestoredKeyword: Equatable {
    enum Outcome: Equatable {
        /// Its keyword from before Restore Defaults, still free.
        case kept
        /// A free word made from the shipped one ("w2").
        case variant
        /// Nothing free was found; the engine shows its shipped keyword and is not reachable by it.
        case none
    }

    var engineID: String
    var name: String
    /// The shipped keyword, which is taken.
    var wanted: String
    /// Who holds `wanted`, as the user knows them ("Clipboard History", "My Wiki").
    var takenBy: String
    /// What the engine has now (`wanted` for `.none`).
    var given: String
    var outcome: Outcome

    /// The highest number tried after the shipped keyword ("w2" … "w99"). A feature that takes
    /// every text starting with the word would block them all.
    static let variantLimit = 99

    /// The keyword each restored engine gets, deterministically:
    /// 1. every restored engine whose shipped keyword is free takes it (first, so an engine that
    ///    held another's shipped word before the restore cannot keep it from that engine);
    /// 2. the rest, in table order, keep the keyword they had before (`previous`) if it is free,
    ///    or take the first free variant of the shipped keyword ("w2", "w3", …).
    ///
    /// Free means `SearchValidation.keywordClashes` finds nothing: not one of `reserved`, not a
    /// feature's keyword in `features` (nor started by one that takes any text after it), not
    /// held by an engine in `others` or by a restored engine already given it. Returns only the
    /// engines that did not get their shipped keyword, in table order.
    static func resolve(restored: [SearchEngine], previous: [String: String], others: [SearchEngine],
                        features: [ReservedKeyword], reserved: Set<String>) -> [RestoredKeyword] {
        func clash(_ keyword: String, for engine: SearchEngine, holders: [SearchEngine]) -> KeywordClash? {
            let all = SearchValidation.keywordClashes(for: keyword, engineID: engine.id, engines: holders,
                                                      reserved: features, builtIn: reserved)
            // A feature's keyword is also in `reserved`: the clash that names the feature says who.
            return all.first(where: \.isFeatureClash) ?? all.first
        }
        var holders = others
        var pending: [(engine: SearchEngine, takenBy: String)] = []
        for engine in restored {
            let wanted = SearchValidation.normalizedKeyword(engine.keyword)
            if let c = clash(wanted, for: engine, holders: holders) {
                pending.append((engine, owner(of: c)))
            } else {
                holders.append(engine)
            }
        }
        var out: [RestoredKeyword] = []
        for (engine, takenBy) in pending {
            let wanted = SearchValidation.normalizedKeyword(engine.keyword)
            var result = RestoredKeyword(engineID: engine.id, name: engine.name, wanted: wanted, takenBy: takenBy,
                                         given: wanted, outcome: .none)
            let before = previous[engine.id].map(SearchValidation.normalizedKeyword)
            if let before, !before.isEmpty, before != wanted, clash(before, for: engine, holders: holders) == nil {
                result.given = before
                result.outcome = .kept
            } else if let variant = (2...variantLimit).lazy.map({ wanted + String($0) })
                .first(where: { clash($0, for: engine, holders: holders) == nil }) {
                result.given = variant
                result.outcome = .variant
            }
            if result.outcome != .none {
                var given = engine
                given.keyword = result.given
                holders.append(given)
            }
            out.append(result)
        }
        return out
    }

    /// Who holds a keyword, for the sentence.
    private static func owner(of clash: KeywordClash) -> String {
        switch clash.kind {
        case .feature(let owner), .featurePrefix(let owner, _): return owner
        case .engine(_, let name): return name
        case .invalid: return "Monocle"
        }
    }

    /// The one line the Search Engines page shows after Restore Defaults, or nil when every
    /// engine got its shipped keyword.
    static func summary(_ list: [RestoredKeyword]) -> String? {
        guard let first = list.first else { return nil }
        if list.count == 1 {
            let taken = "“\(first.wanted)” is used by \(first.takenBy), so "
            switch first.outcome {
            case .kept: return taken + "\(first.name) keeps “\(first.given)”."
            case .variant: return taken + "\(first.name)’s keyword is now “\(first.given)”."
            case .none: return taken + "\(first.name) has no keyword. Edit it to give it one."
            }
        }
        let parts = list.map { r in
            switch r.outcome {
            case .kept: return "\(r.name) keeps “\(r.given)”"
            case .variant: return "\(r.name) is now “\(r.given)”"
            case .none: return "\(r.name) has none"
            }
        }
        let joined = parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
        return "\(list.count) default keywords are in use, so " + joined + "."
    }
}
