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
@MainActor
public final class QueryPipeline {
    public static let defaultLimit = MatchEngine.topK

    public let limit: Int
    public private(set) var providers: [any Provider]
    public var ranker: any Ranker
    /// Rank of a kind on equal scores; lower is earlier. Kinds not listed get `defaultKindRank`.
    public var kindRank: [ItemKind: Int] = [.app: 0, .calculation: 1, .text: 2, .action: 3, .clipboard: 5,
                                            .webSearch: 6, .folder: 20, .file: 21]
    public var defaultKindRank = 10

    public private(set) var query = Query(raw: "")
    public private(set) var results: [Candidate] = []
    /// The selected row. Rows at or above it are not disturbed by late results. Reset to 0 by `setQuery`.
    public var selectedIndex = 0
    /// Called on the main actor each time a streamed batch changed `results`.
    public var onAsyncUpdate: (([Candidate]) -> Void)?
    /// Seconds the last `setQuery` spent in providers (the "engine" share) and in total.
    public private(set) var lastProviderSeconds = 0.0
    public private(set) var lastTotalSeconds = 0.0

    private var router = QueryRouter()
    private var byID: [ProviderID: any Provider] = [:]
    private var generation = 0
    private var tasks: [Task<Void, Never>] = []
    private var scratch: [Candidate] = []

    public init(providers: [any Provider], ranker: any Ranker = PassthroughRanker(), limit: Int = QueryPipeline.defaultLimit) {
        self.providers = providers
        self.ranker = ranker
        self.limit = max(1, limit)
        for p in providers { byID[p.id] = p }
        reloadKeywords()
        scratch.reserveCapacity(4 * self.limit)
    }

    /// Reads every provider's `keywords` again. The app calls this when a provider
    /// reports a change, so an edited keyword table takes effect without a relaunch.
    public func reloadKeywords() {
        router = QueryRouter()
        for p in providers { router.register(provider: p.id, keywords: p.keywords) }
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

    /// The keystroke path. Returns the same-frame rows; `results` holds them too.
    @discardableResult
    public func setQuery(_ raw: String) -> [Candidate] {
        let t0 = DispatchTime.now().uptimeNanoseconds
        generation += 1
        for t in tasks { t.cancel() }
        tasks.removeAll(keepingCapacity: true)
        selectedIndex = 0
        query = Query(raw: raw)
        scratch.removeAll(keepingCapacity: true)

        let routes = router.routes(for: raw)
        for route in routes {
            byID[route.provider]?.query(route.query, into: &scratch)
        }
        let t1 = DispatchTime.now().uptimeNanoseconds

        // Learned picks the providers did not return (cut off by top-K, or not a text match at all).
        let learned = ranker.learnedItemIDs(for: query)
        if !learned.isEmpty {
            var seen = Set(scratch.map(\.item.id))
            for id in learned where seen.insert(id).inserted {
                if let item = byID[id.provider]?.item(for: id) { scratch.append(Candidate(item: item, score: 0)) }
            }
        }
        dedupe(&scratch)
        ranker.rerank(query: query, candidates: &scratch)
        scratch.sort(by: precedes)
        if scratch.count > limit { scratch.removeSubrange(limit...) }
        results = scratch

        let gen = generation
        for route in routes {
            guard let stream = byID[route.provider]?.queryStream(route.query) else { continue }
            tasks.append(Task { [weak self] in
                for await batch in stream {
                    guard let self, !Task.isCancelled, gen == self.generation else { return }
                    self.mergeLate(batch)
                }
            })
        }
        let t2 = DispatchTime.now().uptimeNanoseconds
        lastProviderSeconds = Double(t1 - t0) / 1e9
        lastTotalSeconds = Double(t2 - t0) / 1e9
        return results
    }

    /// Runs the current text again (a provider's index changed). Rows may reorder.
    @discardableResult
    public func refresh() -> [Candidate] { setQuery(query.raw) }

    /// Stops streams for the current query.
    public func cancelStreams() {
        generation += 1
        for t in tasks { t.cancel() }
        tasks.removeAll(keepingCapacity: true)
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
        ranker.rerank(query: query, candidates: &fresh)
        let frozen = results.isEmpty ? 0 : min(selectedIndex, results.count - 1) + 1
        let merged = MergePolicy.merge(existing: results, incoming: fresh, frozenCount: frozen, limit: limit,
                                       precedes: precedes)
        guard merged != results else { return }
        results = merged
        onAsyncUpdate?(results)
    }

    /// Reports a committed choice to the ranker.
    public func recordPick(item: Item, position: Int, actionID: ActionID, queryText: String, date: Date) {
        ranker.recordPick(PickEvent(query: queryText, item: item, position: position,
                                    topItemID: results.first?.item.id, actionID: actionID, date: date))
    }
}
