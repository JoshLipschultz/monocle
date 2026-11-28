import Foundation
import MonocleCore

/// STUB. Learned abbreviations and usage ranking (SPEC 5 and 13): the launcher adapts to what the user
/// picks. Type "ch", arrow down past Chess and pick Google Chrome: that pick is remembered for
/// "ch". Agreed behaviour to implement behind `MonocleCore.Ranker`:
/// - implicit, from picks (`recordPick`); no hand-assigned abbreviations in v1;
/// - the same pick twice running for a typed query makes it the top result for that query
///   (`pin = PinLevel.learned`); before that it gets a growing score boost;
/// - weaker boosts carry to neighbouring queries ("c", "chr" for a pick made under "ch");
/// - recent and frequent use breaks ties and fades with a 30-day half-life (use `registrar.clock`);
/// - `learnedItemIDs(for:)` returns remembered items so the pipeline can bring back one that the
///   engine's top 50 cut off;
/// - a "Forget" action (`ActionID.forget`, `countsAsPick: false`) registered for all kinds, shown
///   when `hasMemory(of:query:)` is true, undoes a learned pick;
/// - the store lives under `registrar.storage.moduleDirectory("Learning")`, separate from the name index.
///
/// When filled in, `register` should call `registrar.setRanker(...)` and
/// `registrar.actions.registerForAllKinds(...)`. The hook is already exercised end to end by
/// MonocleCoreTests/RankerHookTests with a test double.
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
