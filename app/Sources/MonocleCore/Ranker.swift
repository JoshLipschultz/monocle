import Foundation

/// One committed choice: the user typed `query` and ran an action on `item`.
/// Fired for every commit path (Return, Command-digit, click, an action run
/// from the Tab list). `query` is always the ITEM query exactly as typed, never
/// the text typed to filter the action list. Not fired for actions with
/// `countsAsPick: false`, nor for one that only opens a further list or fails.
public struct PickEvent: Sendable, Equatable {
    public var query: String
    public var item: Item
    /// Row index of the item when it was picked (0 = it was already on top).
    public var position: Int
    /// The item that was on row 0 at that moment, i.e. what was passed over.
    public var topItemID: ItemID?
    public var actionID: ActionID
    public var date: Date
    /// Picked from the recent items on the empty field (SPEC 24): nothing was typed to find it,
    /// so the pick counts as use only and teaches no text, not even the empty one.
    public var fromRecents: Bool

    public init(query: String, item: Item, position: Int, topItemID: ItemID?, actionID: ActionID, date: Date,
                fromRecents: Bool = false) {
        self.query = query
        self.item = item
        self.position = position
        self.topItemID = topItemID
        self.actionID = actionID
        self.date = date
        self.fromRecents = fromRecents
    }
}

/// The hook where learned abbreviations and usage adjust or override the text
/// score (SPEC 5, 8.4, 13). The engine and providers know nothing about usage;
/// the pipeline calls the ranker on every query and on every pick.
///
/// Example the hook must support: the user types "ch", Chess is first, they
/// arrow down to Google Chrome and press Return. `recordPick` gets
/// (query "ch", item Chrome, position 1, topItemID Chess). On later "ch"
/// queries `rerank` raises Chrome's score, and once the ranker decides the pick
/// is an override it sets `pin = PinLevel.learned`, which puts Chrome on row 0.
/// If Chrome is not among the providers' results for a query (each provider
/// returns its best 50 at most), `learnedItemIDs` names it and the pipeline
/// asks Chrome's provider for it WITH ITS REAL TEXT SCORE
/// (`Provider.candidate(for:query:)`), so a boost adds to the right number.
///
/// What the ranker is told about the text:
/// - `query.raw` is the search field as typed. Key memory on
///   `Query.key(for: query.raw)` (trimmed, lowercased).
/// - `query.keyword` is non-nil when an EXCLUSIVE keyword is active
///   ("w cats": only the web-search provider answers). A pick made under a
///   keyword is remembered under its own raw text like any other; what a ranker
///   must not do is carry memory from keyword-less texts ("w") over to it.
///   The pipeline also refuses to inject an item whose provider is not routed.
/// - `query.text` is the text being matched (without the exclusive keyword).
///
/// What `rerank` sees: on a keystroke, the synchronous rows of every routed
/// provider (at most 50 each) plus the learned items that were brought back,
/// before sorting and before the cut to 50. An item that does not match the
/// text is never there: a learned id whose provider says it does not match is
/// dropped. `rerank` is ALSO called with a subset of the rows for the same
/// query: each streamed batch on its own, one provider's rows after its index
/// changed, even a single row. So what it does to a candidate must depend only
/// on that candidate and the query, never on which other rows are in the array.
///
/// Called on the main actor inside the keystroke: answer from memory, never do
/// I/O here. Load the store in `registrar.onStart` and write it in the
/// background and in `registrar.onStop`.
@MainActor
public protocol Ranker: AnyObject {
    /// Items remembered for this query (or for a neighbouring one) that should
    /// be considered even if no provider returned them. Unknown, stale and
    /// non-matching ids are dropped by the pipeline.
    func learnedItemIDs(for query: Query) -> [ItemID]
    /// Adjust `score`, `pin` and/or `tieBreak` of the candidates in place. Do
    /// not add or remove rows. For `tieBreak` add multiples of
    /// `TieBreak.usageStep`; leave the provider's low 16 bits alone.
    func rerank(query: Query, candidates: inout [Candidate])
    func recordPick(_ event: PickEvent)
    /// Forget what was learned about an item: for one typed query, or for all (nil).
    func forget(itemID: ItemID, query: String?)
    /// Whether anything is remembered for this item under this query (the Forget action shows only then).
    func hasMemory(of itemID: ItemID, query: String) -> Bool
    /// The items picked under exactly `query`, most recently picked first, at most `limit`.
    /// For lists that remember choices under a key of their own rather than typed text (Move
    /// to…'s recent destinations, 'monocle.dest'). Not for the keystroke: it may allocate.
    func recentPicks(forQuery query: String, limit: Int) -> [ItemID]
    /// The items used most recently, newest first, at most `limit` (the recent items on the
    /// empty field, SPEC 24). Asked at hide time, never on a keystroke. Default: none.
    func recentItemIDs(limit: Int) -> [ItemID]
}

public extension Ranker {
    /// A ranker that learns nothing remembers nothing.
    func recentPicks(forQuery query: String, limit: Int) -> [ItemID] { [] }
    func recentItemIDs(limit: Int) -> [ItemID] { [] }
}

/// What a learning ranker may keep of a pick, for the rows whose text is private to their
/// module: a web search on an engine whose "Remember searches" is off must not leave its
/// terms in the learning store either. Provided by MonocleWebSearch
/// (`registrar.provide(PickRetention.self, …)`), asked by MonocleLearning once per pick, never
/// on a keystroke. Without it everything is kept.
@MainActor
public protocol PickRetention: AnyObject {
    func retention(of item: Item) -> PickRetentionKept
}

public enum PickRetentionKept: Equatable, Sendable {
    /// The pick with the text it was made under.
    case textAndItem
    /// Only that the item was used; the typed text is not stored.
    case usageOnly
    /// Nothing: the item's own id carries the private text (a recent search's id is its query).
    case nothing
}

/// The ranker used until a learning module registers one: changes nothing.
@MainActor
public final class PassthroughRanker: Ranker {
    public init() {}
    public func learnedItemIDs(for query: Query) -> [ItemID] { [] }
    public func rerank(query: Query, candidates: inout [Candidate]) {}
    public func recordPick(_ event: PickEvent) {}
    public func forget(itemID: ItemID, query: String?) {}
    public func hasMemory(of itemID: ItemID, query: String) -> Bool { false }
}
