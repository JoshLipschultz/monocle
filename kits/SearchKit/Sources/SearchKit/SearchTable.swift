import Foundation

/// One row SearchKit proposes for the typed text. A value: nothing is opened.
public struct SearchResult: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// "w cats": search the keyword's engine for the rest of the input.
        case keywordSearch
        /// "w" alone: the engine is offered, but there is no query yet.
        /// `url` is nil; the UI should show the hint and keep the keyword.
        case keywordHint
        /// The input is itself a web address.
        case openURL
        /// "Search Google for …" using the whole input.
        case fallbackSearch
    }

    public var kind: Kind
    /// Stable across keystrokes for the same row ("keyword:wikipedia",
    /// "url", "fallback:google"), so the UI can keep selection.
    public var id: String
    public var title: String
    public var subtitle: String
    /// The URL the default action would open. Nil only for `.keywordHint`.
    public var url: URL?
    /// The engine used, nil for `.openURL`.
    public var engineID: String?
    public var iconHint: String?
    /// The search terms (without the keyword); for `.openURL` the typed text.
    public var query: String
}

/// An immutable, precompiled snapshot of the engine table for the keystroke
/// path. Build it once per table change (`SearchEngineStore.table`), then
/// call `results(for:)` on every keystroke from any thread.
public struct SearchTable: Sendable {
    /// Every engine, in display order (including ones whose template is
    /// invalid or whose keyword is shadowed; see `inactiveEngineIDs`).
    public let engines: [SearchEngine]
    /// Engine ids offered as "Search X for …" for any input, in order.
    public let fallbackIDs: [String]
    /// Engines that cannot be reached by keyword: invalid template, empty
    /// keyword, a keyword containing whitespace (it can never equal the
    /// first typed token), or a keyword already taken by an earlier engine.
    public let inactiveEngineIDs: Set<String>

    private let templates: [SearchTemplate?]
    private let suggestionTemplates: [SearchTemplate?]
    private let hosts: [String]
    private let byKeyword: [String: Int]
    private let byID: [String: Int]
    private let fallbackIndexes: [Int]
    /// Precomputed folded names and keywords for `engines(matching:)`.
    let discovery: EngineDiscoveryIndex

    /// Earlier engines win id collisions. Keyword collisions go to the engines
    /// named in `keywordPriority` first (the store passes the user's own
    /// engines, so an updated default never steals a user's keyword), then to
    /// the earlier engine. Unknown or unusable fallback ids are ignored.
    public init(
        engines: [SearchEngine],
        fallbackIDs: [String] = DefaultEngines.defaultFallbackIDs,
        keywordPriority: Set<String> = []
    ) {
        var kept: [SearchEngine] = []
        var templates: [SearchTemplate?] = []
        var suggestions: [SearchTemplate?] = []
        var hosts: [String] = []
        var byKeyword: [String: Int] = [:]
        var byID: [String: Int] = [:]
        var inactive: Set<String> = []
        for engine in engines {
            guard !engine.id.isEmpty, byID[engine.id] == nil else { continue }
            let index = kept.count
            byID[engine.id] = index
            kept.append(engine)
            let template = try? SearchTemplate(engine.urlTemplate)
            templates.append(template)
            suggestions.append(engine.suggestionsTemplate.flatMap { try? SearchTemplate($0) })
            hosts.append(template.flatMap { URL(string: $0.expand(""))?.host } ?? "")
        }
        for pass in 0..<2 {
            for (index, engine) in kept.enumerated() where keywordPriority.contains(engine.id) == (pass == 0) {
                let keyword = engine.keyword.lowercased()
                if templates[index] == nil || keyword.isEmpty || byKeyword[keyword] != nil
                    || keyword.contains(where: { $0.isWhitespace }) {
                    inactive.insert(engine.id)
                } else {
                    byKeyword[keyword] = index
                }
            }
        }
        var fallbackIndexes: [Int] = []
        var usedFallbacks: [String] = []
        for id in fallbackIDs {
            guard let i = byID[id], templates[i] != nil, !fallbackIndexes.contains(i) else { continue }
            fallbackIndexes.append(i)
            usedFallbacks.append(id)
        }
        self.engines = kept
        self.templates = templates
        self.suggestionTemplates = suggestions
        self.hosts = hosts
        self.byKeyword = byKeyword
        self.byID = byID
        self.inactiveEngineIDs = inactive
        self.fallbackIndexes = fallbackIndexes
        self.fallbackIDs = usedFallbacks
        self.discovery = EngineDiscoveryIndex(
            engines: kept, usable: templates.map { $0 != nil }, inactive: inactive)
    }

    public func engine(id: String) -> SearchEngine? {
        byID[id].map { engines[$0] }
    }

    /// The engine a keyword routes to (case-insensitive), if any.
    public func engine(forKeyword keyword: String) -> SearchEngine? {
        byKeyword[keyword.lowercased()].map { engines[$0] }
    }

    /// The search URL for an engine and query, or nil for an unknown engine
    /// or one with an invalid template.
    public func searchURL(engineID: String, query: String) -> URL? {
        guard let i = byID[engineID], let template = templates[i] else { return nil }
        return template.url(for: query)
    }

    /// The suggestions URL for an engine and query, if it has a valid
    /// suggestions template. SearchKit never fetches it.
    public func suggestionsURL(engineID: String, query: String) -> URL? {
        guard let i = byID[engineID], let template = suggestionTemplates[i] else { return nil }
        return template.url(for: query)
    }

    // MARK: Keystroke path

    /// Longest input (in UTF-8 bytes) that produces rows. Longer text (a
    /// large paste) gives no rows at all rather than a silently truncated
    /// search: it would not make a usable URL, and encoding it, parsing it
    /// and copying it into every title is far outside the keystroke budget.
    /// Rows are therefore bounded: a title is at most this plus the engine
    /// name and a few words.
    public static let maxInputBytes = 2048

    /// Rows for the typed text, in this order: keyword match (search or
    /// hint), direct URL, then the fallback searches. Empty, all-whitespace
    /// or over-long (`maxInputBytes`) input gives no rows; an unknown keyword
    /// gives only URL/fallback rows.
    ///
    /// Cost per call: one trim and keyword dictionary lookup, one URL
    /// detection pass, and for each row produced one template expansion,
    /// one `URL(string:)` and the title/subtitle strings. See the README
    /// for measured timings.
    public func results(for input: String) -> [SearchResult] {
        var out: [SearchResult] = []
        results(for: input, into: &out)
        return out
    }

    /// As `results(for:)`, reusing the caller's buffer (cleared first).
    public func results(for input: String, into out: inout [SearchResult]) {
        out.removeAll(keepingCapacity: true)
        guard input.utf8.count <= Self.maxInputBytes else { return }
        guard let start = input.firstIndex(where: { !$0.isWhitespace }) else { return }
        let end = input.lastIndex(where: { !$0.isWhitespace })!
        let trimmed = input[start...end]

        // Keyword: the first whitespace-delimited token.
        let tokenEnd = trimmed.firstIndex(where: { $0.isWhitespace }) ?? trimmed.endIndex
        let token = trimmed[..<tokenEnd]
        if let i = byKeyword[Self.lowercasedKey(token)], let template = templates[i] {
            let engine = engines[i]
            let rest = trimmed[tokenEnd...].drop(while: { $0.isWhitespace })
            // "w " (keyword then space) is still a hint: `rest` is empty,
            // because trailing whitespace was trimmed from the raw input.
            if rest.isEmpty {
                out.append(SearchResult(
                    kind: .keywordHint, id: "keyword:\(engine.id)",
                    title: "Search \(engine.name)",
                    subtitle: "Type a query to search \(hosts[i])",
                    url: nil, engineID: engine.id, iconHint: engine.iconHint, query: ""))
            } else {
                let query = String(rest)
                out.append(SearchResult(
                    kind: .keywordSearch, id: "keyword:\(engine.id)",
                    title: "Search \(engine.name) for \u{201C}\(query)\u{201D}",
                    subtitle: hosts[i],
                    url: template.url(for: query), engineID: engine.id,
                    iconHint: engine.iconHint, query: query))
            }
        }

        let whole = String(trimmed)
        if tokenEnd == trimmed.endIndex, let url = URLDetector.detect(whole) {
            out.append(SearchResult(
                kind: .openURL, id: "url",
                title: "Open \(url.host ?? whole)",
                subtitle: url.absoluteString,
                url: url, engineID: nil, iconHint: url.host, query: whole))
        }

        for i in fallbackIndexes {
            guard let template = templates[i] else { continue }
            let engine = engines[i]
            out.append(SearchResult(
                kind: .fallbackSearch, id: "fallback:\(engine.id)",
                title: "Search \(engine.name) for \u{201C}\(whole)\u{201D}",
                subtitle: hosts[i],
                url: template.url(for: whole), engineID: engine.id,
                iconHint: engine.iconHint, query: whole))
        }
    }

    /// Lowercases only when needed, so a lowercase ASCII keyword of up to 15
    /// bytes (every shipped one) is looked up without a heap allocation.
    private static func lowercasedKey(_ token: Substring) -> String {
        for b in token.utf8 where b >= 0x80 || (b >= 0x41 && b <= 0x5A) {
            return token.lowercased()
        }
        return String(token)
    }
}
