import Foundation

/// One committed choice: the user typed `query` and ran an action on `item`.
/// Fired for every commit path (Return, Command-digit, click, an action run
/// from the Tab list). `query` is always the ITEM query, never the text typed
/// to filter the action list.
public struct PickEvent: Sendable, Equatable {
    public var query: String
    public var item: Item
    /// Row index of the item when it was picked (0 = it was already on top).
    public var position: Int
    /// The item that was on row 0 at that moment, i.e. what was passed over.
    public var topItemID: ItemID?
    public var actionID: ActionID
    public var date: Date

    public init(query: String, item: Item, position: Int, topItemID: ItemID?, actionID: ActionID, date: Date) {
        self.query = query
        self.item = item
        self.position = position
        self.topItemID = topItemID
        self.actionID = actionID
        self.date = date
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
/// If Chrome would not even be among the providers' results for a query,
/// `learnedItemIDs` names it and the pipeline fetches it from its provider.
///
/// Called on the main actor inside the keystroke: answer from memory, never do I/O here.
@MainActor
public protocol Ranker: AnyObject {
    /// Items remembered for this query that must be considered even if no
    /// provider returned them. Unknown or stale ids are dropped by the pipeline.
    func learnedItemIDs(for query: Query) -> [ItemID]
    /// Adjust `score` and/or `pin` of the candidates in place. Do not add or remove rows.
    func rerank(query: Query, candidates: inout [Candidate])
    func recordPick(_ event: PickEvent)
    /// Forget what was learned about an item: for one typed query, or for all (nil).
    func forget(itemID: ItemID, query: String?)
    /// Whether anything is remembered for this item under this query (the Forget action shows only then).
    func hasMemory(of itemID: ItemID, query: String) -> Bool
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
