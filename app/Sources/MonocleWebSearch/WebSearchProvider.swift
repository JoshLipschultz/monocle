import Foundation
import MonocleCore
import SearchKit

/// Rows for web searches and typed web addresses. Everything comes from SearchKit's
/// `SearchTable.results(for:)` on the field as typed; this type places the rows among the others.
///
/// | Typed | Row | Tier |
/// |---|---|---|
/// | `w cats` | Search Wikipedia for “cats” | an ordinary match, scored like a name prefix |
/// | `example.com`, `localhost:3000` | Open example.com | the same |
/// | `w`, `w ` | Search Wikipedia, with a hint | fallback tier, above the fallback searches |
/// | any text that is not maths | Search Google for “…” (each engine of the fallback list) | fallback tier |
///
/// **Not maths** means: the calculator does not read the text as maths (`MathsDetecting`), and
/// the text is not just numbers and signs (`isOnlyNumbers`), unless it is a number of four digits
/// or more that may be looked up, a ZIP code or a year (`isNumberToLookUp`).
///
/// **Keywords never take the field over.** They are declared non-exclusive, and a keyword row
/// appears only once the keyword is followed by a space and at least one more character. Its
/// score is `ScoreScale.prefixMatch` of the whole text: what the engine gives an application whose
/// name starts with the typed text, and on that tie the application is first (kind rank 0 against
/// 6). Anything that merely contains the letters scores less and is listed under the search. A
/// one-letter keyword ("g", "a", "w", "r") scores a little under that, so "g chrome" lists Google
/// Chrome above the search (`keywordSearchScore`).
///
/// **The fallback searches** search the text as typed, except: none under a search asked for by
/// keyword ("w cats" does not also offer Google for "w cats"); the question after "ask",
/// "claude" or "gemini"; none for a launcher keyword alone ("quit ", "clip "). A phrase that
/// starts with a launcher word ("quit smoking") is searched as typed (`fallbackText`).
///
/// **Ids** are SearchKit's: "keyword:<engine id>", "url", "fallback:<engine id>". They are stable
/// across keystrokes and relaunches; the hint for `w` has the id of the search it becomes.
///
/// `query` does no I/O: one dictionary lookup, one address check and, per row, one template
/// expansion (SearchKit measures 1.6 µs per call in a release build), plus the calculator's
/// detector for the fallback rows.
@MainActor
final class WebSearchProvider: Provider {
    static let providerID: ProviderID = "websearch"
    let id = WebSearchProvider.providerID

    /// Within the fallback tier: under a row asked for by keyword ("ask …" scores a three-letter
    /// prefix, 88), above the plain ask rows (0).
    static let hintScore: Int32 = 48
    static let firstFallbackScore: Int32 = 32

    let model: WebSearchModel
    private let isAnsweredByCalculator: @MainActor (Query) -> Bool
    private weak var host: (any ProviderHost)?
    private var buffer: [SearchResult] = []
    /// The rows of the latest query that had any, for `item(for:)` and the actions.
    private var lastRows: [ItemID: (item: Item, result: SearchResult)] = [:]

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
        var buffer: [SearchResult] = []
        if remember { swap(&buffer, &self.buffer) }
        defer { if remember { swap(&buffer, &self.buffer) } }
        model.table.results(for: query.raw, into: &buffer)
        guard !buffer.isEmpty else { return }
        let length = min(WebSearchProvider.trimmed(query.raw).utf8.count, 64)
        var fresh = true
        var fallbackIndex: Int32 = 0
        var isMaths: Bool?
        // What the fallback searches search for: nothing under a search asked for by keyword
        // ("w cats" lists Wikipedia, not also Google for "w cats"); the question after "ask " /
        // "claude " / "gemini "; nothing for a launcher keyword alone ("quit ", "clip ").
        // (A keyword typed alone, "maps" or "so", is also a word: its hint does not stop the search.)
        let fallback = fallbackText(for: query.raw, hasKeywordRow: buffer.contains {
            $0.kind == .keywordSearch && $0.url != nil && !isBlocked($0)
        })
        if let text = fallback, text != query.raw {
            var other: [SearchResult] = []
            model.table.results(for: text, into: &other)
            buffer.removeAll { $0.kind == .fallbackSearch }
            buffer += other.filter { $0.kind == .fallbackSearch }
        }
        for result in buffer {
            let candidate: Candidate
            switch result.kind {
            case .keywordSearch:
                guard result.url != nil, !isBlocked(result) else { continue }
                candidate = Candidate(item: item(result, symbol: "magnifyingglass"),
                                      score: keywordSearchScore(result, length: length))
            case .keywordHint:
                guard !isBlocked(result), let engine = result.engineID.flatMap({ model.table.engine(id: $0) }) else { continue }
                var row = item(result, symbol: "magnifyingglass")
                row.subtitle = WebSearchText.hintSubtitle(keyword: engine.keyword, host: model.host(of: engine))
                row.payload = .none
                candidate = Candidate(item: row, score: WebSearchProvider.hintScore, pin: PinLevel.fallback)
            case .openURL:
                guard result.url != nil else { continue }
                candidate = Candidate(item: item(result, symbol: "globe"),
                                      score: ScoreScale.prefixMatch(queryLength: length))
            case .fallbackSearch:
                guard result.url != nil, let text = fallback else { continue }
                if isMaths == nil {
                    // A bare number long enough to be looked up (a ZIP code, an order number, a
                    // year) is searched; a shorter one, or one with signs, may be a sum on its way.
                    isMaths = WebSearchProvider.isOnlyNumbers(text)
                        ? !WebSearchProvider.isNumberToLookUp(text)
                        : isAnsweredByCalculator(Query(raw: text, text: WebSearchProvider.trimmed(text)))
                }
                if isMaths == true { continue }
                candidate = Candidate(item: item(result, symbol: "magnifyingglass"),
                                      score: max(1, WebSearchProvider.firstFallbackScore - fallbackIndex),
                                      pin: PinLevel.fallback)
                fallbackIndex += 1
            }
            if remember {
                if fresh {
                    lastRows.removeAll(keepingCapacity: true)
                    fresh = false
                }
                lastRows[candidate.item.id] = (candidate.item, result)
            }
            results.append(candidate)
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

    private func keywordSearchScore(_ result: SearchResult, length: Int) -> Int32 {
        let prefix = ScoreScale.prefixMatch(queryLength: length)
        guard let engine = result.engineID.flatMap({ model.table.engine(id: $0) }),
              SearchValidation.normalizedKeyword(engine.keyword).count == 1 else { return prefix }
        return prefix - WebSearchProvider.oneLetterKeywordDeficit
    }

    private func isBlocked(_ result: SearchResult) -> Bool {
        result.engineID.map { model.blockedEngineIDs.contains($0) } ?? false
    }

    private func item(_ result: SearchResult, symbol: String) -> Item {
        Item(id: ItemID(provider: id, key: result.id), kind: .webSearch, title: result.title,
             subtitle: result.subtitle, icon: .symbol(symbol),
             payload: result.url.map { .url($0) } ?? .none)
    }

    func item(for id: ItemID) -> Item? {
        // A row carries the typed text, so only the ones issued last can be given back.
        id.provider == self.id ? lastRows[id]?.item : nil
    }

    /// What SearchKit said about a row issued for the latest query (the engine, the search terms).
    func result(for item: Item) -> SearchResult? {
        guard item.id.provider == id, let row = lastRows[item.id], row.item == item else { return nil }
        return row.result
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
    /// Under "Search Wikipedia" when only the keyword has been typed: what the row is, since
    /// there is nothing to open yet.
    static func hintSubtitle(keyword: String, host: String) -> String {
        "Searches \(host.isEmpty ? "the web" : host) for what follows “\(keyword)” and a space"
    }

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
