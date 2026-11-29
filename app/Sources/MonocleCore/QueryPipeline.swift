import Foundation

/// The rule for folding late results into a list the user is already looking
/// at (SPEC 8.2): nothing that is on screen at or above the selection moves,
/// and rows that were already shown never change their order relative to each
/// other. New rows can only appear below the selection, placed by rank among
/// the rows there.
public enum MergePolicy {
    /// - Parameters:
    ///   - existing: the rows shown now, in shown order.
    ///   - incoming: new rows (any order; rows whose id is already shown must have been removed by the caller).
    ///   - frozenCount: how many leading rows may not be disturbed (selected index + 1).
    ///   - limit: maximum rows kept. Rows are dropped from the end, never from the frozen part.
    ///   - precedes: strict "a ranks before b".
    public static func merge<T>(existing: [T], incoming: [T], frozenCount: Int, limit: Int,
                                precedes: (T, T) -> Bool) -> [T] {
        let frozen = min(max(0, frozenCount), existing.count)
        var out = Array(existing[..<frozen])
        out.reserveCapacity(min(limit, existing.count + incoming.count))
        var newRows = incoming
        newRows.sort(by: precedes)  // stable in practice is not needed: precedes is a total order on distinct ids
        var i = frozen, j = 0
        while i < existing.count || j < newRows.count {
            if j < newRows.count, i == existing.count || precedes(newRows[j], existing[i]) {
                out.append(newRows[j]); j += 1
            } else {
                out.append(existing[i]); i += 1
            }
        }
        let cap = max(limit, frozen)
        if out.count > cap { out.removeSubrange(cap...) }
        return out
    }
}

/// Runs a query through the providers, the ranker and the merge rule.
///
/// `setQuery` is the keystroke path: synchronous providers, learned items and
/// the ranker, sorted and cut to `limit`, all before it returns. Streams from
/// asynchronous providers start afterwards and arrive through `onAsyncUpdate`.
/// `refresh(changed:)` is the path for a provider whose index changed while a
/// query is showing: it follows the same no-reorder rule as late results.
@MainActor
public final class QueryPipeline {
    public static let defaultLimit = MatchEngine.topK

    public let limit: Int
    public private(set) var providers: [any Provider]
    public var ranker: any Ranker
    /// Rank of a kind on equal scores; lower is earlier. Kinds not listed get
    /// `defaultKindRank`. Modules set theirs through `ModuleRegistrar.setKindRank`.
    public var kindRank: [ItemKind: Int] = QueryPipeline.standardKindRank
    public var defaultKindRank = QueryPipeline.standardDefaultKindRank

    public static let standardKindRank: [ItemKind: Int] = [.app: 0, .calculation: 1, .text: 2, .action: 3, .clipboard: 5,
                                                           .webSearch: 6, .folder: 20, .file: 21]
    public static let standardDefaultKindRank = 10

    /// Trailing texts made when a row is drawn, by kind (`ModuleRegistrar.add(rowDetail:for:)`).
    public var rowDetails: [ItemKind: @MainActor (Item) -> String] = [:]

    /// The trailing text a module gives this row, or nil when its kind has none registered (the
    /// launcher then decides by itself). Called by the launcher for visible rows only.
    public func rowDetail(for item: Item) -> String? { rowDetails[item.kind]?(item) }

    /// Instant Send with selected text held (SPEC 20): the rows that take the text as their query,
    /// from `ActionRegistry.queryTargets(for:)`. While it is set, those rows go to
    /// `PinLevel.subjectQuery` for a text of at most `subjectQueryMaxLength` characters, so "w"
    /// offers Wikipedia before WhatsApp, an app that could not take the text. The rule is applied
    /// after the ranker and only raises an ordinary or fallback row, so a learned pick
    /// (`PinLevel.learned`, an override the user taught for exactly this text) and an answer stay
    /// above it. Longer text spells a name, and its text score decides as usual. Not inside a
    /// scope or an exclusive keyword: only one provider answers there. The launcher sets it when it
    /// shows a subject and clears it when the subject goes; nil (no subject, or files) changes nothing.
    public var subjectQueryTargets: (@MainActor (Item) -> Bool)?
    /// The longest text, in characters, that `subjectQueryTargets` raises rows for: an abbreviation.
    public static let subjectQueryMaxLength = 3

    /// Whether a text reads as maths (`MathsDetecting`, set by `ModuleRegistrar.makePipeline`):
    /// text on its way to a sum or a conversion ("100 usd in") gets no no-match rows.
    public var readsAsMaths: (@MainActor (String) -> Bool)?
    /// The hand-assigned abbreviations (SPEC 24), set by `ModuleRegistrar.makePipeline`: text
    /// that is exactly one puts its item first (`PinLevel.abbreviation`), matching or not.
    public var abbreviations: AbbreviationStore?
    /// The item the current text is the abbreviation of, found once per `setQuery`.
    public private(set) var abbreviatedItem: ItemID?

    /// `addNoMatchRows` was asked for the current text: index changes and late rows keep its
    /// rows up to date (the reason row follows a crawl, and goes once a real row arrives).
    /// `setQuery` clears it.
    public private(set) var showsNoMatchRows = false

    /// The query as the ranker sees it: `raw` as typed; `keyword` set when an exclusive keyword is active.
    public private(set) var query = Query(raw: "")
    public private(set) var results: [Candidate] = []
    /// The selected row. Rows at or above it are not disturbed by late results
    /// or by `refresh(changed:)`. Reset to 0 by `setQuery`.
    public var selectedIndex = 0
    /// Called on the main actor each time a streamed batch changed `results`.
    public var onAsyncUpdate: (([Candidate]) -> Void)?
    /// Streams of the current query that have not ended yet. While this is above zero the
    /// result set of the query is not fully known: a provider may still answer.
    public private(set) var pendingStreams = 0
    /// A provider is still streaming rows for the current query.
    public var isAwaitingStreams: Bool { pendingStreams > 0 }
    /// Called on the main actor when the last stream of the current query ended (with or
    /// without rows): the result set is now complete. Not called for a query whose streams
    /// were cancelled by the next keystroke.
    public var onStreamsFinished: (() -> Void)?
    /// Seconds the last `setQuery` spent in providers (the "engine" share) and in total.
    public private(set) var lastProviderSeconds = 0.0
    public private(set) var lastTotalSeconds = 0.0
    /// Exclusive keywords claimed by two providers, as found at the last `reloadKeywords`.
    public private(set) var keywordConflicts: [String] = []
    /// The user's renamed and switched-off keywords (`Settings.keywordOverrides`). Setting a
    /// different list reads every provider's keywords again. `ModuleRegistrar.makePipeline`
    /// keeps it equal to the settings.
    public var keywordOverrides: [KeywordOverride] = [] {
        didSet { if keywordOverrides != oldValue { reloadKeywords() } }
    }
    /// The search scope the last `setQuery` ran in (SPEC 16), or nil.
    public private(set) var scope: SearchScope?
    /// The text the last `setQuery` was given (inside a scope: the query alone, without the keyword).
    public private(set) var typedText = ""
    private var settingsObservation: SettingsStore.Observation?

    private var router = QueryRouter()
    private var byID: [ProviderID: any Provider] = [:]
    private var generation = 0
    private var tasks: [Task<Void, Never>] = []
    private var scratch: [Candidate] = []
    private var routes: [QueryRouter.Route] = []
    /// Ids that arrived through a stream for the current query.
    private var streamed = Set<ItemID>()

    private struct SortKey {
        var pin: Int32
        var score: Int32
        var rank: Int32
        var tieBreak: Int32
        var titleLength: Int32
        var index: Int32
    }
    private var keys: [SortKey] = []

    public init(providers: [any Provider], ranker: any Ranker = PassthroughRanker(), limit: Int = QueryPipeline.defaultLimit) {
        self.providers = providers
        self.ranker = ranker
        self.limit = max(1, limit)
        for p in providers { byID[p.id] = p }
        reloadKeywords()
        scratch.reserveCapacity(4 * self.limit)
        keys.reserveCapacity(4 * self.limit)
    }

    /// Reads every provider's `keywords` again. The app calls this when a provider
    /// reports `keywordsDidChange`, so an edited keyword table takes effect
    /// without a relaunch. Two providers claiming the same exclusive keyword are
    /// logged once; the one registered first keeps it.
    public func reloadKeywords() {
        router = QueryRouter()
        for p in providers { router.register(provider: p.id, keywords: p.keywords, overrides: keywordOverrides) }
        for line in router.conflicts where !keywordConflicts.contains(line) { Log.line("keywords: \(line)") }
        keywordConflicts = router.conflicts
        routes = resolution(typedText, scope: scope).routes
    }

    /// Keeps `keywordOverrides` equal to the settings' from now on (the app's pipeline and the
    /// integration harness both get this from `ModuleRegistrar.makePipeline`).
    public func followKeywordOverrides(of store: SettingsStore) {
        keywordOverrides = store.settings.keywordOverrides
        settingsObservation = store.observe { [weak self] old, new in
            guard old.keywordOverrides != new.keywordOverrides else { return }
            self?.keywordOverrides = new.keywordOverrides
        }
    }

    private func resolution(_ text: String, scope: SearchScope?) -> QueryRouter.Resolution {
        if let scope { return router.resolve(text, in: scope) }
        return router.resolve(text)
    }

    // MARK: Search scopes (SPEC 16)

    /// The scope an item's Tab names (`Item.scopeEntry`), if its provider declared it.
    public func scope(for entry: ScopeEntry) -> SearchScope? { router.scope(for: entry) }

    /// Whether `word`, as typed, is a keyword that takes a space after it ("claude", "ebay",
    /// "quit"): Space then types the space instead of acting on the selected row (SPEC 23).
    public func isSpacedKeyword(_ word: String) -> Bool {
        guard !word.isEmpty, !word.contains(" ") else { return false }
        return router.resolve(word + " ").routes.contains { $0.query.keyword?.requiresSpace == true }
    }

    /// The scope a provider declared under its keyword `prefix` (as declared), if any.
    public func scope(provider: ProviderID, keyword prefix: String) -> SearchScope? {
        router.scope(provider: provider, keyword: prefix)
    }

    /// Whether typing `raw` enters a scope (a scope keyword as the user spells it, a space, and
    /// for a one-letter keyword one more character), with the text after it.
    public func scopeEntered(byTyping raw: String) -> (scope: SearchScope, rest: String)? {
        router.scopeEntered(byTyping: raw)
    }

    /// Tells every provider the launcher was just shown (`Provider.launcherDidShow`).
    public func launcherDidShow() {
        for p in providers { p.launcherDidShow() }
    }

    /// Strict ranking order.
    public func precedes(_ a: Candidate, _ b: Candidate) -> Bool {
        if a.pin != b.pin { return a.pin > b.pin }
        if a.score != b.score { return a.score > b.score }
        let ra = kindRank[a.item.kind] ?? defaultKindRank, rb = kindRank[b.item.kind] ?? defaultKindRank
        if ra != rb { return ra < rb }
        if a.tieBreak != b.tieBreak { return a.tieBreak > b.tieBreak }
        let la = a.item.title.utf8.count, lb = b.item.title.utf8.count
        if la != lb { return la < lb }
        if a.item.id.key != b.item.id.key { return a.item.id.key < b.item.id.key }
        return a.item.id.provider.rawValue < b.item.id.provider.rawValue
    }

    /// `rows` in ranking order, cut to `limit`. Same order as `precedes`, with
    /// each row's kind looked up once instead of on every comparison.
    private func ranked(_ rows: [Candidate]) -> [Candidate] {
        keys.removeAll(keepingCapacity: true)
        var lastKind: ItemKind?
        var lastRank: Int32 = 0
        for (i, c) in rows.enumerated() {
            if c.item.kind != lastKind {
                lastKind = c.item.kind
                lastRank = Int32(clamping: kindRank[c.item.kind] ?? defaultKindRank)
            }
            keys.append(SortKey(pin: c.pin, score: c.score, rank: lastRank, tieBreak: c.tieBreak,
                                titleLength: Int32(clamping: c.item.title.utf8.count), index: Int32(i)))
        }
        keys.sort { a, b in
            if a.pin != b.pin { return a.pin > b.pin }
            if a.score != b.score { return a.score > b.score }
            if a.rank != b.rank { return a.rank < b.rank }
            if a.tieBreak != b.tieBreak { return a.tieBreak > b.tieBreak }
            if a.titleLength != b.titleLength { return a.titleLength < b.titleLength }
            let x = rows[Int(a.index)].item.id, y = rows[Int(b.index)].item.id
            if x.key != y.key { return x.key < y.key }
            return x.provider.rawValue < y.provider.rawValue
        }
        var out: [Candidate] = []
        out.reserveCapacity(min(limit, keys.count))
        for k in keys.prefix(limit) { out.append(rows[Int(k.index)]) }
        return out
    }

    /// The keystroke path. Returns the same-frame rows; `results` holds them too.
    @discardableResult
    public func setQuery(_ raw: String) -> [Candidate] { setQuery(raw, scope: nil) }

    /// The keystroke path inside a search scope: `text` is the field without the keyword and
    /// goes to the scope's provider alone, as if "<keyword> <text>" had been typed (SPEC 16).
    /// `scope: nil` is the ordinary path.
    @discardableResult
    public func setQuery(_ raw: String, scope: SearchScope?) -> [Candidate] {
        let t0 = DispatchTime.now().uptimeNanoseconds
        generation += 1
        for t in tasks { t.cancel() }
        tasks.removeAll(keepingCapacity: true)
        pendingStreams = 0
        selectedIndex = 0
        showsNoMatchRows = false
        streamed.removeAll(keepingCapacity: true)
        typedText = raw
        self.scope = scope
        let resolution = resolution(raw, scope: scope)
        routes = resolution.routes
        // The ranker's view: the exclusive keyword, when one is active, and the text without it.
        query = resolution.exclusive?.query ?? Query(raw: raw, text: QueryRouter.trimmed(raw))
        scratch.removeAll(keepingCapacity: true)

        var answered = 0
        for route in routes {
            let before = scratch.count
            byID[route.provider]?.query(route.query, into: &scratch)
            if scratch.count > before { answered += 1 }
        }
        let t1 = DispatchTime.now().uptimeNanoseconds

        // Learned picks the providers did not return (cut off by their top 50). Each is fetched from
        // its provider with its real text score, and only if that provider is routed for this text.
        let learned = ranker.learnedItemIDs(for: query)
        if !learned.isEmpty {
            var seen = Set(scratch.map(\.item.id))
            for id in learned where seen.insert(id).inserted {
                guard let route = routes.first(where: { $0.provider == id.provider }),
                      let row = byID[id.provider]?.candidate(for: id, query: route.query) else { continue }
                scratch.append(row)
            }
        }
        // A hand-assigned abbreviation names its item whether or not the text matches its name
        // ("ff" for Downloads), so the item is fetched as it is; `rerank` pins it. Not inside a
        // scope or an exclusive keyword: only one provider answers there.
        abbreviatedItem = scope == nil && query.keyword == nil ? abbreviations?.itemID(forQuery: raw) : nil
        if let id = abbreviatedItem, !scratch.contains(where: { $0.item.id == id }), let p = byID[id.provider],
           let item = p.item(for: id) ?? p.recentItem(for: id) {
            scratch.append(Candidate(item: item, score: 0))
        }
        // One provider cannot collide with another's ids; its own duplicates are its own bug.
        if answered > 1 { dedupe(&scratch) }
        rerank(&scratch)
        results = ranked(scratch)

        let gen = generation
        for route in routes {
            guard let stream = byID[route.provider]?.queryStream(route.query) else { continue }
            pendingStreams += 1
            tasks.append(Task { [weak self] in
                for await batch in stream {
                    guard let self, !Task.isCancelled, gen == self.generation else { return }
                    self.mergeLate(batch)
                }
                // The stream ended by itself (not cut off by the next keystroke).
                guard let self, !Task.isCancelled, gen == self.generation else { return }
                self.pendingStreams -= 1
                if self.pendingStreams == 0 { self.onStreamsFinished?() }
            })
        }
        let t2 = DispatchTime.now().uptimeNanoseconds
        lastProviderSeconds = Double(t1 - t0) / 1e9
        lastTotalSeconds = Double(t2 - t0) / 1e9
        return results
    }

    /// Runs the current text again from scratch. Rows may reorder and the
    /// selection goes back to row 0: for a change of the ranker's memory, not
    /// for an index change (use `refresh(changed:)`).
    @discardableResult
    public func refresh() -> [Candidate] { setQuery(typedText, scope: scope) }

    /// A provider's index changed while its rows may be on screen. Only that
    /// provider is asked again, and its answer is folded in under the rule late
    /// results follow: the selected row and the rows above it keep their places
    /// (a row whose item is gone is removed; one that changed is updated), and
    /// everything below is put in ranking order. `selectedIndex` is moved so
    /// that it stays on the same item; if that item is gone it stays on the
    /// same position. Streams keep running.
    @discardableResult
    public func refresh(changed provider: ProviderID) -> [Candidate] {
        guard let p = byID[provider] else { return results }
        // The no-match rows are worked out again at the end, for the rows as they then are.
        if showsNoMatchRows { stripNoMatchRows() }
        let route = routes.first { $0.provider == provider }
        var fresh: [Candidate] = []
        if let route {
            p.query(route.query, into: &fresh)
            dedupe(&fresh)
            let learned = ranker.learnedItemIDs(for: query).filter { $0.provider == provider }
            if !learned.isEmpty {
                var seen = Set(fresh.map(\.item.id))
                for id in learned where seen.insert(id).inserted {
                    if let row = p.candidate(for: id, query: route.query) { fresh.append(row) }
                }
            }
            // The abbreviated item stays, though its name may not match the text.
            if let id = abbreviatedItem, id.provider == provider, !fresh.contains(where: { $0.item.id == id }),
               let item = p.item(for: id) ?? p.recentItem(for: id) {
                fresh.append(Candidate(item: item, score: 0))
            }
            rerank(&fresh)
        }
        var freshByID: [ItemID: Candidate] = [:]
        freshByID.reserveCapacity(fresh.count)
        for c in fresh { freshByID[c.item.id] = c }

        let old = results
        let frozenCount = old.isEmpty ? 0 : min(max(0, selectedIndex), old.count - 1) + 1
        var out: [Candidate] = []
        out.reserveCapacity(limit)
        var kept = Set<ItemID>()
        var newSelected = 0
        for (i, row) in old[..<frozenCount].enumerated() {
            var keep: Candidate? = row
            // A streamed row is not something the synchronous path can confirm or deny: it stays.
            if row.item.id.provider == provider, !streamed.contains(row.item.id) {
                if let f = freshByID[row.item.id] {
                    keep = f
                } else if let route, let c = p.candidate(for: row.item.id, query: route.query) {
                    var one = [c]
                    rerank(&one)
                    keep = one[0]
                } else {
                    keep = nil  // gone, or it no longer matches
                }
            }
            if let keep {
                out.append(keep)
                kept.insert(keep.item.id)
            }
            if i == frozenCount - 1 { newSelected = keep == nil ? out.count : out.count - 1 }
        }
        var below: [Candidate] = []
        for row in old[frozenCount...] where !kept.contains(row.item.id) {
            if row.item.id.provider != provider || streamed.contains(row.item.id) { below.append(row) }
        }
        var belowIDs = Set(below.map(\.item.id))
        for row in fresh where !kept.contains(row.item.id) && belowIDs.insert(row.item.id).inserted { below.append(row) }
        let room = max(0, limit - out.count)
        if room > 0 { out.append(contentsOf: ranked(below).prefix(room)) }
        appendNoMatchRows(&out)
        results = out
        selectedIndex = out.isEmpty ? 0 : min(newSelected, out.count - 1)
        return results
    }

    /// Stops streams for the current query.
    public func cancelStreams() {
        generation += 1
        for t in tasks { t.cancel() }
        tasks.removeAll(keepingCapacity: true)
        pendingStreams = 0
    }

    /// Keeps the first occurrence of each id.
    private func dedupe(_ rows: inout [Candidate]) {
        var seen = Set<ItemID>()
        seen.reserveCapacity(rows.count)
        rows.removeAll { !seen.insert($0.item.id).inserted }
    }

    private func mergeLate(_ batch: [Candidate]) {
        let shown = Set(results.map(\.item.id))
        var fresh = batch.filter { !shown.contains($0.item.id) }
        dedupe(&fresh)
        guard !fresh.isEmpty else { return }
        rerank(&fresh)
        // A real row arriving takes the no-match rows away; they come back only while nothing real is shown.
        let existing = showsNoMatchRows ? results.filter { $0.pin != PinLevel.noMatch } : results
        let frozen = existing.isEmpty ? 0 : min(selectedIndex, existing.count - 1) + 1
        var merged = MergePolicy.merge(existing: existing, incoming: fresh, frozenCount: frozen, limit: limit,
                                       precedes: precedes)
        appendNoMatchRows(&merged)
        guard merged != results else { return }
        for c in fresh { streamed.insert(c.item.id) }
        results = merged
        onAsyncUpdate?(results)
    }

    /// The ranker, then the Instant Send rule (`subjectQueryTargets`). Per candidate, like the
    /// ranker itself, because it is also given single rows and streamed batches.
    private func rerank(_ rows: inout [Candidate]) {
        ranker.rerank(query: query, candidates: &rows)
        if let id = abbreviatedItem {
            for i in rows.indices where rows[i].item.id == id { rows[i].pin = PinLevel.abbreviation }
        }
        guard let takesSubject = subjectQueryTargets, scope == nil, query.keyword == nil,
              !query.text.isEmpty, query.text.count <= QueryPipeline.subjectQueryMaxLength else { return }
        for i in rows.indices where rows[i].pin < PinLevel.subjectQuery && takesSubject(rows[i].item) {
            rows[i].pin = PinLevel.subjectQuery
        }
    }

    // MARK: Text that finds nothing (SPEC 24)

    /// No row of the current results stands above the fallback searches: nothing real was
    /// found. The results are in ranking order, so the first row decides (no pass over them).
    public var findsNothingReal: Bool { results.first.map { $0.pin <= PinLevel.fallback } ?? true }

    /// The text has stood and found nothing real: each routed provider may add a row that helps
    /// (Ask Claude) or says why (`Provider.noMatchRows`), under everything else, with at most one
    /// reason. Not inside a scope or an exclusive keyword, and not under text that reads as
    /// maths. The launcher calls it once the text has settled, never on a keystroke; it stays in
    /// force for this text until the next `setQuery`.
    @discardableResult
    public func addNoMatchRows() -> [Candidate] {
        showsNoMatchRows = true
        appendNoMatchRows(&results)
        return results
    }

    private func appendNoMatchRows(_ rows: inout [Candidate]) {
        guard showsNoMatchRows, scope == nil, query.keyword == nil, !query.text.isEmpty,
              rows.first.map({ $0.pin <= PinLevel.fallback }) ?? true,
              !(readsAsMaths?(query.text) ?? false) else { return }
        var extra: [Candidate] = []
        for route in routes { byID[route.provider]?.noMatchRows(for: route.query, into: &extra) }
        guard !extra.isEmpty else { return }
        var seen = Set(rows.map(\.item.id))
        var reason: Candidate?
        for var row in extra where seen.insert(row.item.id).inserted {
            row.pin = PinLevel.noMatch
            if row.item.kind == .noMatchReason {
                if reason == nil { reason = row }       // the first provider's: one honest reason is enough
            } else if rows.count < limit {
                rows.append(row)
            }
        }
        if let reason, rows.count < limit { rows.append(reason) }
    }

    /// Takes the no-match rows out of `results`, keeping the selection on the row it was on
    /// (or the last row left).
    private func stripNoMatchRows() {
        guard results.contains(where: { $0.pin == PinLevel.noMatch }) else { return }
        results.removeAll { $0.pin == PinLevel.noMatch }
        selectedIndex = results.isEmpty ? 0 : min(selectedIndex, results.count - 1)
    }

    /// Reports a committed choice to the ranker. `fromRecents`: picked from the recent items.
    public func recordPick(item: Item, position: Int, actionID: ActionID, queryText: String, date: Date,
                           fromRecents: Bool = false) {
        ranker.recordPick(PickEvent(query: queryText, item: item, position: position,
                                    topItemID: results.first?.item.id, actionID: actionID, date: date, fromRecents: fromRecents))
    }

    // MARK: Recent items (SPEC 24)

    /// Kinds never listed among the recent items: passing content (clipboard entries,
    /// answers), action rows, prompts, and the rows that explain rather than open something.
    public static let recentExcludedKinds: Set<ItemKind> = [.clipboard, .calculation, .text, .action, ItemKind("ai.prompt"),
                                                            .noMatchReason]

    /// The most recently used distinct items, newest first, at most `limit`, as their providers
    /// show them now (`Provider.recentItem`): an item that is gone, or a file or folder that no
    /// longer exists, is left out. For the empty field; asked at hide time (a stat per file listed).
    public func recentItems(limit: Int, fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [Item] {
        guard limit > 0 else { return [] }
        var out: [Item] = []
        var seen = Set<ItemID>()
        // More ids than rows: some are gone, excluded or the same engine twice.
        for id in ranker.recentItemIDs(limit: limit * 4) {
            guard let item = byID[id.provider]?.recentItem(for: id), !QueryPipeline.recentExcludedKinds.contains(item.kind),
                  seen.insert(item.id).inserted else { continue }
            // A file or folder deleted since the index last heard of it (an application that
            // went is gone from its provider already).
            if item.kind == .file || item.kind == .folder || item.kind == .project, let url = item.payload.fileURL, url.isFileURL, !fileExists(url) { continue }
            out.append(item)
            if out.count == limit { break }
        }
        return out
    }
}
