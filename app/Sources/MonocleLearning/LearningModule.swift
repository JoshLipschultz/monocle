import Foundation
import MonocleCore

/// STUB. Learned abbreviations and usage ranking (SPEC 5 and 13): the launcher adapts to what the user
/// picks. Type "ch", arrow down past Chess and pick Google Chrome: that pick is remembered for
/// "ch". Agreed behaviour to implement behind `MonocleCore.Ranker`:
/// - implicit, from picks (`recordPick`); no hand-assigned abbreviations in v1;
/// - the same pick twice running for a typed query makes it the top result for that query
///   (`pin = PinLevel.learned`); before that it gets a growing score boost;
/// - weaker boosts carry to neighbouring queries ("c", "chr" for a pick made under "ch");
/// - recent and frequent use breaks ties and fades with a 30-day half-life (use `registrar.clock`):
///   add whole multiples of `TieBreak.usageStep` to `Candidate.tieBreak` and leave the low 16 bits
///   (the provider's own value, a file's date) alone, so usage outranks dates and dates still
///   order items with equal usage;
/// - a "Forget" action (`ActionID.forget`, `countsAsPick: false`, outcome `.keepOpen`) registered
///   for all kinds, shown when `context.host.ranker.hasMemory(of:query:)` is true, undoes a learned pick;
/// - the store lives under `registrar.storage.moduleDirectory("Learning")`, separate from the name index.
///
/// What the hook gives you, exactly:
/// - **Keys.** `PickEvent.query` is the search field as typed. Remember under
///   `Query.key(for: event.query)` and look up `Query.key(for: query.raw)`: trimmed and
///   lowercased, so "Ch", "ch" and "ch " are one abbreviation.
/// - **Items beyond the top 50.** Each provider returns at most 50 rows, so a learned item is
///   often missing from `rerank`'s candidates. Return its id from `learnedItemIDs(for:)`: the
///   pipeline asks the item's provider for it (`Provider.candidate(for:query:)`) and hands it to
///   `rerank` with its REAL text score, so `score += boost` is a boost on the right number. An id
///   whose item is gone, whose provider is not routed, or that does not match the text is dropped;
///   you do not need to re-score titles yourself. For neighbouring queries simply return the ids
///   remembered for the neighbours as well.
/// - **Keywords.** `query.keyword != nil` means an exclusive keyword is active ("w cats"): do not
///   carry memory from keyword-less texts over to it (return nothing from `learnedItemIDs` unless
///   it was learned for exactly this raw text).
/// - **Subsets.** `rerank` is also called with part of the rows for the same query: each
///   streamed batch on its own, one provider's rows after its index changed, a single row. What
///   it does to a candidate must depend only on that candidate and the query, never on which
///   other rows are in the array (no "boost the best of these", no normalising across the array).
/// - **Picks.** `recordPick` fires for Return, Command-digit, a click and an action chosen from
///   the Tab list (with the item query, `position` and `topItemID`), not for `countsAsPick: false`
///   actions, nor for an action that only opened a further list or failed.
///
/// Lifecycle: `register` calls `registrar.setRanker(...)` and
/// `registrar.actions.registerForAllKinds(...)`; load the store in `registrar.onStart { ... }`
/// (before the first keystroke) and flush pending writes in `registrar.onStop { ... }`. `rerank`
/// and `learnedItemIDs` run inside the keystroke: memory only, no I/O. A "Forget everything"
/// button and an on/off switch belong in a `SettingsPane` (`registrar.add(settingsPane:)`), with
/// the values under `Settings.modules["Learning"]`.
///
/// The hook is exercised end to end with test doubles in MonocleCoreTests/RankerHookTests,
/// MonocleCoreTests/InterfaceReviewTests and MonocleUITests/InterfaceReviewUITests (the "ch" to
/// Chrome example through real key handling, including Forget).
///
/// This file is the module's entry point: the app's composition root already lists
/// `LearningModule` and calls `register(in:)` at launch, so filling the module in needs no
/// change outside Sources/MonocleLearning and Tests/MonocleLearningTests (see docs/MODULE_GUIDE.md).
public enum LearningModule: MonocleModule {
    public static let moduleName = "Learning"
    /// false until the module is implemented. Flip it when `register` starts doing real work.
    public static let isImplemented = false

    public static func register(in registrar: ModuleRegistrar) {
        // Nothing yet.
    }
}
