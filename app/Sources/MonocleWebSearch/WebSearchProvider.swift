import Foundation
import MonocleCore
import SearchKit

/// Rows for web searches, typed web addresses and the search engines themselves, from SearchKit's
/// table; this type places them among the others.
///
/// **Ordinary text** (no engine keyword, `query.keyword == nil`):
///
/// | Typed | Row | Tier |
/// |---|---|---|
/// | `eba`, `wiki`, `ebay`, `over` | the engine: "eBay", "Search eBay", its tile; Tab ⇥ enters its scope | ordinary, under an app whose name starts with the text |
/// | `w`, `a`, `g` (one letter) | the first engine whose NAME starts with the letter, one row only | fallback tier, above the fallback searches |
/// | `example.com`, `localhost:3000` | Open example.com | ordinary, scored like a name prefix |
/// | any text that is not maths | Search Google for “…” (each engine of the fallback list); Tab enters that engine's scope with the text | fallback tier |
///
/// **An engine keyword** (`ebay lego` typed, or `lego` in the eBay scope; the core hands over the
/// same `Query` either way, SPEC 16): the submit row "Search eBay for “lego”" first, then the
/// recent searches on that engine that start with the text (only while its history is on), and
/// nothing else: no fallback, no discovery. An empty scoped field lists the recent searches alone.
/// Text that reaches this provider without `query.keyword` is never read as a keyword search,
/// whatever it starts with: the keyword may be switched off.
///
/// **Not maths** means: the calculator does not read the text as maths (`MathsDetecting`), and
/// the text is not just numbers and signs (`isOnlyNumbers`), unless it is a number of four digits
/// or more that may be looked up, a ZIP code or a year (`isNumberToLookUp`).
///
/// **Keywords never take the field over.** They are declared non-exclusive, so while "w cats" is
/// typed without entering the scope (the pipeline alone, or a scope that is entered only by Tab)
/// the applications still answer. The submit row scores `ScoreScale.prefixMatch` of the whole
/// text: what the engine gives an application whose name starts with the typed text, and on that
/// tie the application is first (kind rank 0 against 6). A one-letter keyword ("g", "a", "w",
/// "r") scores a little under that, so "g chrome" lists Google Chrome above the search
/// (`keywordSearchScore`).
///
/// **Ids**: "keyword:<engine id>", "url", "fallback:<engine id>" (SearchKit's), "engine:<engine
/// id>" (an engine row), "recent:<engine id>:<query, lowercased>". Stable across keystrokes and
/// relaunches.
///
/// `query` does no I/O: one dictionary lookup, one address check and, per row, one template
/// expansion (SearchKit measures 1.6 µs per call in a release build); for ordinary text one
/// discovery pass over the table (about 0.4 µs) and the calculator's detector for the fallback
/// rows; with a keyword one pass over the stored recent searches (at most 1,000).
@MainActor
final class WebSearchProvider: Provider, KeywordEditingProvider, PickRetention {
    static let providerID: ProviderID = "websearch"
    let id = WebSearchProvider.providerID

    /// Within the fallback tier: under a row asked for by keyword ("ask …" scores a three-letter
    /// prefix, 88), above the plain ask rows (0). The one-letter engine row and the recent
    /// searches of an empty scope are here; the fallback searches under them.
    static let hintScore: Int32 = 48
    static let firstFallbackScore: Int32 = 32

    /// What a row issued for the latest query is, for the actions.
    struct Row: Equatable {
        enum Kind: Equatable {
            /// "Search eBay for “lego”": by keyword or in the scope.
            case search
            /// "Open example.com".
            case address
            /// "Search Google for “…”" under ordinary text.
            case fallback
            /// "eBay": the engine itself, which Tab (or Return) takes into its scope.
            case engine
            /// A recent search on the engine.
            case recent
        }
        var kind: Kind
        var item: Item
        var engineID: String?
        /// The search terms; for an address the typed text; empty for an engine row.
        var terms: String
    }

    let model: WebSearchModel
    private let isAnsweredByCalculator: @MainActor (Query) -> Bool
    private weak var host: (any ProviderHost)?
    private var buffer: [SearchResult] = []
    private var matches: [EngineMatch] = []
    /// The rows of the latest query that had any, for `item(for:)` and the actions.
    private var lastRows: [ItemID: Row] = [:]

    init(model: WebSearchModel, isAnsweredByCalculator: @escaping @MainActor (Query) -> Bool = { _ in false }) {
        self.model = model
        self.isAnsweredByCalculator = isAnsweredByCalculator
        model.onChange = { [weak self] in self?.tableDidChange() }
    }

    var keywords: [ProviderKeyword] { model.keywords }
    var status: ProviderStatus { ProviderStatus(itemCount: model.table.engines.count) }

    func start(host: any ProviderHost) {
        // The host is set afterwards: nothing is showing yet, so only the keywords are announced.
        let before = model.keywords
        model.load()
        self.host = host
        if model.keywords != before { host.keywordsDidChange(id) }
    }

    func stop() { lastRows.removeAll() }

    /// Rescan Now: read the table again if the file was edited by hand.
    func reindex() { model.reloadFromStorage() }

    private func tableDidChange() {
        lastRows.removeAll()
        host?.keywordsDidChange(id)
        host?.indexDidChange(id)
    }

    // MARK: Query

    func query(_ query: Query, into results: inout [Candidate]) {
        rows(for: query, remember: true, into: &results)
    }

    /// One row for a text, without touching what the actions know of the latest query (the
    /// Learning page names a learned search by the text it was learned for).
    func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard id.provider == self.id else { return nil }
        var found: [Candidate] = []
        rows(for: query, remember: false, into: &found)
        return found.first { $0.item.id == id }
    }

    private func rows(for query: Query, remember: Bool, into results: inout [Candidate]) {
        var issued: [(Candidate, Row)] = []
        if let keyword = query.keyword, let engine = model.engine(forKeyword: keyword.prefix) {
            engineRows(engine, keyword: keyword.prefix, query: query, into: &issued)
        } else {
            ordinaryRows(query, remember: remember, into: &issued)
        }
        guard !issued.isEmpty else { return }
        if remember {
            lastRows.removeAll(keepingCapacity: true)
            for (_, row) in issued { lastRows[row.item.id] = row }
        }
        for (candidate, _) in issued { results.append(candidate) }
    }

    /// An engine's keyword: the submit row, then its recent searches.
    private func engineRows(_ engine: SearchEngine, keyword: String, query: Query, into out: inout [(Candidate, Row)]) {
        let text = query.text
        let icon = model.icon(engineID: engine.id)
        if !text.isEmpty {
            var buffer: [SearchResult] = []
            swap(&buffer, &self.buffer)
            defer { swap(&buffer, &self.buffer) }
            model.active.results(for: query.raw, into: &buffer)
            if let result = buffer.first(where: { $0.kind == .keywordSearch && $0.engineID == engine.id && $0.url != nil }) {
                // Tab outside the scope (typed "w cats" that did not enter it) takes the text in;
                // inside its own scope the launcher opens the actions instead.
                let item = Item(id: ItemID(provider: id, key: result.id), kind: .webSearch, title: result.title,
                                subtitle: WebSearchModel.bareHost(result.subtitle), icon: icon,
                                payload: result.url.map { .url($0) } ?? .none,
                                scopeEntry: ScopeEntry(provider: id, keyword: keyword, text: text))
                out.append((Candidate(item: item, score: keywordSearchScore(engine, raw: query.raw)),
                            Row(kind: .search, item: item, engineID: engine.id, terms: result.query)))
            }
        }
        // Under it, in the fallback tier (so that, outside the scope, they stay under every real
        // result): what was searched on this engine before and starts with the text, newest first.
        var score = WebSearchProvider.hintScore
        for entry in model.recent(engineID: engine.id, prefix: text) {
            guard entry.query.caseInsensitiveCompare(text) != .orderedSame,
                  let url = model.active.searchURL(engineID: engine.id, query: entry.query) else { continue }
            let item = Item(id: ItemID(provider: id, key: WebSearchProvider.recentPrefix + "\(engine.id):\(entry.query.lowercased())"), kind: .webSearch,
                            title: entry.query, icon: .symbol(WebSearchProvider.recentSymbol), payload: .url(url))
            out.append((Candidate(item: item, score: max(1, score), pin: PinLevel.fallback),
                        Row(kind: .recent, item: item, engineID: engine.id, terms: entry.query)))
            score -= 1
        }
    }

    static let recentSymbol = "clock.arrow.circlepath"

    /// Text without an engine keyword: the engines it names, a typed address, the fallback searches.
    private func ordinaryRows(_ query: Query, remember: Bool, into out: inout [(Candidate, Row)]) {
        discoveryRows(query, into: &out)

        var buffer: [SearchResult] = []
        if remember { swap(&buffer, &self.buffer) }
        defer { if remember { swap(&buffer, &self.buffer) } }
        model.active.results(for: query.raw, into: &buffer)
        guard !buffer.isEmpty else { return }
        let length = min(WebSearchProvider.trimmed(query.raw).utf8.count, 64)
        // What the fallback searches search for: the question after "ask " / "claude " /
        // "gemini "; nothing for a launcher keyword alone ("quit ", "clip "). A keyword row of the
        // kit is never used here: without `query.keyword` the keyword is not on.
        let fallback = fallbackText(for: query.raw, hasKeywordRow: false)
        if let text = fallback, text != query.raw {
            var other: [SearchResult] = []
            model.active.results(for: text, into: &other)
            buffer.removeAll { $0.kind == .fallbackSearch }
            buffer += other.filter { $0.kind == .fallbackSearch }
        }
        var fallbackIndex: Int32 = 0
        var isMaths: Bool?
        for result in buffer {
            switch result.kind {
            case .keywordSearch, .keywordHint:
                continue
            case .openURL:
                guard let url = result.url else { continue }
                let item = Item(id: ItemID(provider: id, key: result.id), kind: .webSearch, title: result.title,
                                subtitle: result.subtitle, icon: .symbol("globe"), payload: .url(url))
                out.append((Candidate(item: item, score: ScoreScale.prefixMatch(queryLength: length)),
                            Row(kind: .address, item: item, engineID: nil, terms: result.query)))
            case .fallbackSearch:
                guard let url = result.url, let text = fallback else { continue }
                if isMaths == nil {
                    // A bare number long enough to be looked up (a ZIP code, an order number, a
                    // year) is searched; a shorter one, or one with signs, may be a sum on its way.
                    isMaths = WebSearchProvider.isOnlyNumbers(text)
                        ? !WebSearchProvider.isNumberToLookUp(text)
                        : isAnsweredByCalculator(Query(raw: text, text: WebSearchProvider.trimmed(text)))
                }
                if isMaths == true { continue }
                // Tab takes the text into that engine's scope (when its keyword is on).
                let entry = result.engineID.flatMap { model.keywordByEngine[$0] }
                    .map { ScopeEntry(provider: id, keyword: $0, text: WebSearchProvider.trimmed(text)) }
                let item = Item(id: ItemID(provider: id, key: result.id), kind: .webSearch, title: result.title,
                                subtitle: WebSearchModel.bareHost(result.subtitle), icon: model.icon(engineID: result.engineID),
                                payload: .url(url),
                                scopeEntry: entry)
                out.append((Candidate(item: item, score: max(1, WebSearchProvider.firstFallbackScore - fallbackIndex),
                                      pin: PinLevel.fallback),
                            Row(kind: .fallback, item: item, engineID: result.engineID, terms: result.query)))
                fallbackIndex += 1
            }
        }
    }

    /// The engines whose name or keyword the text starts (SearchKit's discovery rules), as rows
    /// that Tab or Return take into the engine's scope.
    ///
    /// - Two characters or more: up to five, in the ordinary tier. A name that starts with the
    ///   text ("eba", "ebay") scores as a name prefix, so an application whose name starts with
    ///   the same text ties and is first; a match the title does not show (a keyword, "gh" for
    ///   GitHub, or its start; a later word of the name, "over" for Stack Overflow) scores under
    ///   every row whose title starts a word with the text (MODULE_GUIDE, "Wording").
    /// - One character: only an engine whose name starts with it, only the first, and in the
    ///   fallback tier, so it shows only under everything that matched better.
    /// - Only engines that have a keyword (no scope otherwise).
    private func discoveryRows(_ query: Query, into out: inout [(Candidate, Row)]) {
        let text = query.text
        guard !text.isEmpty, text.utf8.count <= SearchTable.maxDiscoveryBytes else { return }
        let oneCharacter = text.count == 1
        model.active.engines(matching: text, limit: 5, into: &matches)
        let length = text.utf8.count
        for match in matches {
            let engine = match.engine
            guard let keyword = model.keywordByEngine[engine.id] else { continue }
            let score: Int32
            let pin: Int32
            if oneCharacter {
                guard match.field == .name, let first = engine.name.first,
                      String(first).compare(text, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
                else { continue }
                score = WebSearchProvider.hintScore
                pin = PinLevel.fallback
            } else {
                let startsName = engine.name.range(of: text, options: [.anchored, .caseInsensitive, .diacriticInsensitive,
                                                                        .widthInsensitive]) != nil
                score = startsName
                    ? ScoreScale.prefixMatch(queryLength: length)
                    : ScoreScale.wordStartMatch(queryLength: length) - 1
                pin = PinLevel.none
            }
            let item = Item(id: ItemID(provider: id, key: match.id), kind: .webSearch, title: match.title,
                            subtitle: match.subtitle, icon: model.icon(engineID: engine.id),
                            scopeEntry: ScopeEntry(provider: id, keyword: keyword))
            out.append((Candidate(item: item, score: score, pin: pin),
                        Row(kind: .engine, item: item, engineID: engine.id, terms: "")))
            if oneCharacter { break }
        }
    }

    /// A keyword search scores as a name prefix of the whole text ("yt cats", "maps paris"), so
    /// it sits among the real results and an application whose name starts with the same text
    /// ties and comes first. A ONE-letter keyword is also how names start ("g chrome" for Google
    /// Chrome, "a photo" for Affinity Photo): its search scores two consecutive-letter bonuses
    /// under that. An application matching the letter at its name start and the rest at a later
    /// word loses only a gap to a prefix match (202 against 208 for "g chrome"), so it is above
    /// the search; one matching scattered letters loses a consecutive bonus per break, and stays
    /// under it.
    static let oneLetterKeywordDeficit = 2 * ScoringConfig.apps.consecutive

    private func keywordSearchScore(_ engine: SearchEngine, raw: String) -> Int32 {
        let prefix = ScoreScale.prefixMatch(queryLength: min(WebSearchProvider.trimmed(raw).utf8.count, 64))
        guard SearchValidation.normalizedKeyword(engine.keyword).count == 1 else { return prefix }
        return prefix - WebSearchProvider.oneLetterKeywordDeficit
    }

    func item(for id: ItemID) -> Item? {
        // A row carries the typed text, so only the ones issued last can be given back.
        id.provider == self.id ? lastRows[id]?.item : nil
    }

    /// A search used recently is listed as its engine ("Wikipedia", "Search Wikipedia"), never
    /// with the terms it was made with (SPEC 24): from any of the engine's ids ("keyword:",
    /// "fallback:", "engine:", "recent:"). nil for an engine that is gone or has no keyword, and
    /// for an address.
    func recentItem(for id: ItemID) -> Item? {
        guard id.provider == self.id else { return nil }
        let key = id.key
        let engineID: String
        if key.hasPrefix(WebSearchProvider.recentPrefix) {
            engineID = String(key.dropFirst(WebSearchProvider.recentPrefix.count).prefix { $0 != ":" })
        } else if let colon = key.firstIndex(of: ":") {
            engineID = String(key[key.index(after: colon)...])
        } else {
            return nil
        }
        guard let engine = model.active.engine(id: engineID), let keyword = model.keywordByEngine[engineID] else { return nil }
        return Item(id: ItemID(provider: self.id, key: "engine:" + engineID), kind: .webSearch, title: engine.name,
                    subtitle: "Search \(engine.name)", icon: model.icon(engineID: engineID),
                    scopeEntry: ScopeEntry(provider: self.id, keyword: keyword))
    }

    /// What a row issued for the latest query is (the engine, the search terms).
    func row(for item: Item) -> Row? {
        guard item.id.provider == id, let row = lastRows[item.id], row.item == item else { return nil }
        return row
    }

    // MARK: What the learning store may keep of a pick (PickRetention)

    /// A search by keyword or in a scope keeps its terms in the learning store only while its
    /// engine's Remember searches is on; otherwise only its use is counted. A recent search is
    /// never learned: its id is its query, and the history is where it is kept (and cleared).
    func retention(of item: Item) -> PickRetentionKept {
        guard item.id.provider == id, item.kind == .webSearch else { return .textAndItem }
        let key = item.id.key
        if key.hasPrefix(WebSearchProvider.recentPrefix) { return .nothing }
        guard key.hasPrefix(WebSearchProvider.keywordPrefix) else { return .textAndItem }
        let engineID = row(for: item)?.engineID ?? String(key.dropFirst(WebSearchProvider.keywordPrefix.count))
        return model.table.engine(id: engineID)?.isHistoryEnabled == true ? .textAndItem : .usageOnly
    }

    /// The id of a search row by keyword or in a scope ("keyword:<engine id>", SearchKit's).
    static let keywordPrefix = "keyword:"
    static let recentPrefix = "recent:"
    static func keywordItemID(engineID: String) -> ItemID { ItemID(provider: providerID, key: keywordPrefix + engineID) }

    // MARK: Keywords kept in the engine table (KeywordEditingProvider)

    /// Every keyword this provider declares is an engine's, and lives in SearchKit's table: the
    /// Keywords table renames it there, so the Search Engines table shows the same keyword.
    func managesKeyword(_ keyword: ProviderKeyword) -> Bool { model.engine(forKeyword: keyword.prefix) != nil }

    /// The shipped keyword of a shipped engine; a search the user added has no other default.
    func defaultPrefix(of keyword: ProviderKeyword) -> String {
        guard let engine = model.engine(forKeyword: keyword.prefix) else { return keyword.prefix }
        return DefaultEngines.all.first { $0.id == engine.id }?.keyword ?? engine.keyword
    }

    static func cannotSwitchOff(_ name: String) -> String {
        "A search keeps its keyword. To stop using \(name), turn it off in Search Engines."
    }

    func setKeyword(_ keyword: ProviderKeyword, to prefix: String?) -> String? {
        guard var engine = model.engine(forKeyword: keyword.prefix) else { return "This search no longer exists." }
        guard let prefix else { return WebSearchProvider.cannotSwitchOff(engine.name) }
        if let problem = model.keywordProblem(prefix, engineID: engine.id) { return problem }
        let store = model.load()
        engine.keyword = prefix
        do {
            try store.update(engine)
        } catch {
            return WebSearchSettings.message(for: error, name: engine.name) + "."
        }
        model.refresh()   // declares the new keyword and calls `host.keywordsDidChange`
        model.onExternalChange?()   // the Search Engines table shows the new keyword
        return nil
    }

    /// Digits with signs and punctuation and no letter at all: a number or a sum, whole or still
    /// being typed ("42", "42*", "(3+"). The calculator shows nothing for the unfinished ones, and
    /// a web search flickering under a sum on its way would be noise; "g 1984" still searches.
    static func isOnlyNumbers(_ text: String) -> Bool {
        var hasDigit = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isAlphabetic { return false }
            if scalar.properties.numericType != nil { hasDigit = true }
        }
        return hasDigit
    }

    /// Four digits or more with nothing but spaces and "#" between them: "90210", "2026",
    /// "#10442". Not "2", "1,234.5" or "12+3": those may be a sum being typed, and the
    /// calculator answers the finished one.
    static func isNumberToLookUp(_ text: String) -> Bool {
        var digits = 0
        for scalar in trimmed(text).unicodeScalars {
            if scalar.properties.numericType != nil, scalar.isASCII { digits += 1; continue }
            guard " #".unicodeScalars.contains(scalar) else { return false }
        }
        return digits >= 4
    }

    /// Words the launcher and its modules read as keywords (`WebSearchModel.reserved`, which
    /// holds the other providers' prefixes once the table is loaded), plus the clipboard's.
    private var wordKeywords: [String] {
        if let cached = wordKeywordCache, cached.reserved == model.reserved { return cached.words }
        let words = model.reserved.union(["clip", "clipboard"]).filter { !$0.isEmpty && $0.allSatisfy(\.isLetter) }
            .sorted { $0.count > $1.count }                  // "clipboard" before "clip"
        wordKeywordCache = (model.reserved, words)
        return words
    }
    private var wordKeywordCache: (reserved: Set<String>, words: [String])?

    /// The assistants' keywords: what follows them is a question, and that is what is searched.
    static let questionKeywords: Set<String> = ["ask", "claude", "gemini"]

    /// The text the fallback searches are for, or nil for none.
    func fallbackText(for raw: String, hasKeywordRow: Bool) -> String? {
        guard !hasKeywordRow else { return nil }
        for keyword in wordKeywords {
            let prefix = keyword + " "
            guard raw.count >= prefix.count,
                  raw.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame else { continue }
            let rest = WebSearchProvider.trimmed(String(raw.dropFirst(prefix.count)))
            if rest.isEmpty { return nil }
            // "quit smoking", "running shoes", "clip art": a phrase that starts with the word.
            return WebSearchProvider.questionKeywords.contains(keyword) ? rest : raw
        }
        return raw
    }

    static func trimmed(_ raw: String) -> String { raw.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// The module's wording.
enum WebSearchText {
    /// Search terms as they appear inside another title: one line, at most `limit` characters.
    static func shortened(_ text: String, limit: Int = 40) -> String {
        let oneLine = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return oneLine.count <= limit ? oneLine : String(oneLine.prefix(limit - 1)) + "…"
    }

    /// For the log: never the contents of the file.
    static func logLine(for issue: SearchEngineStore.LoadIssue) -> String {
        switch issue {
        case .unreadable: return "the saved searches could not be read; the shipped table is in use"
        case .corrupt: return "the saved searches are not valid; a copy was kept and the shipped table is in use"
        case .unsupportedVersion(let v): return "the saved searches are in a newer format (\(v)); the shipped table is in use"
        case .skippedRows(let n): return "\(n) saved searches could not be read and were left out"
        }
    }
}
