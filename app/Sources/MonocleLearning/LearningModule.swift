import Foundation
import LearningKit
import MonocleCore

/// Learned abbreviations and usage ranking (SPEC 5 and 13): the launcher adapts to what the user
/// picks. Type "ch", arrow down past Chess and pick Google Chrome: that pick is remembered for
/// "ch". The policy and the store are LearningKit's; this module is the adapter behind
/// `MonocleCore.Ranker` (`LearnedRanker`), plus what the user sees of it.
///
/// What it registers:
/// - the ranker (`registrar.setRanker`): a growing score boost per pick, `PinLevel.learned` after
///   the same pick twice running, weaker boosts for neighbouring texts ("c", "chr" for "ch"), and
///   use over time (30-day half-life) as whole `TieBreak.usageStep`s;
/// - "Forget Learned Pick" for all kinds (`ActionID.forget`, `countsAsPick: false`, `.keepOpen`),
///   shown only when `host.ranker.hasMemory(of:query:)` is true;
/// - the Settings > Learning page: the switch, the learned picks with Forget, Forget Everything…;
/// - `onStart` loads `<storage>/Modules/Learning/learning.json`; `onStop` flushes it. Between the
///   two the kit saves two seconds after a change, off the main thread.
///
/// Rows of kind calculation, text, action and clipboard are never learned. With an exclusive
/// keyword active and two or fewer characters after it, only what was learned for exactly that
/// text applies, so nothing learned without the keyword carries over. The switch is
/// `Settings.modules["Learning"].enabled` (default on).
public enum LearningModule: MonocleModule {
    public static let moduleName = "Learning"
    public static let isImplemented = true

    /// Rows whose title is made from the typed text (web searches, Ask rows).
    static func titleCarriesTypedText(_ item: Item) -> Bool {
        item.kind == .webSearch || item.kind == MonocleCore.ItemKind("ai.prompt")
    }

    public static func register(in registrar: ModuleRegistrar) {
        install(in: registrar)
    }

    /// `register` with the save scheduler exposed, so tests decide when the debounced write runs.
    @MainActor @discardableResult
    static func install(in registrar: ModuleRegistrar, scheduler: any LearningScheduler = DispatchScheduler(),
                        tuning: LearningTuning = LearnedRanker.tuning) -> LearnedRanker {
        let ranker = LearnedRanker(storage: registrar.storage, clock: registrar.clock, scheduler: scheduler, tuning: tuning,
                                   keywords: { [weak registrar] in registrar?.providers.flatMap(\.keywords) ?? [] },
                                   retention: { [weak registrar] item in
                                       // Looked up per pick, by which time every module is registered.
                                       registrar?.service(PickRetention.self)?.retention(of: item) ?? .textAndItem
                                   })
        ranker.isEnabled = LearningSettingsPage.isEnabled(in: registrar.settings.settings)
        ranker.settingsObservation = registrar.settings.observe { [weak ranker, weak registrar] old, new in
            let on = LearningSettingsPage.isEnabled(in: new)
            guard let ranker, on != ranker.isEnabled || on != LearningSettingsPage.isEnabled(in: old) else { return }
            ranker.isEnabled = on
            registrar?.settingsPaneDidChange(moduleName)
        }
        ranker.onChange = { [weak registrar] in registrar?.settingsPaneDidChange(moduleName) }

        registrar.setRanker(ranker)
        registrar.actions.registerForAllKinds(ForgetActionProvider())
        registrar.actions.registerForAllKinds(AbbreviationActionProvider(catalog: registrar.keywordCatalog))
        let page = LearningSettingsPage(ranker: ranker, settings: registrar.settings, clock: registrar.clock) { [weak registrar] id, typed in
            guard let provider = registrar?.providers.first(where: { $0.id == id.provider }) else { return nil }
            // A row whose title carries the typed text answers `item(for:)` with the rows of the
            // LAST text typed; ask the provider for the row as the learned text gives it.
            if let item = provider.item(for: id), !LearningModule.titleCarriesTypedText(item) { return item }
            return provider.candidate(for: id, query: Query(raw: typed, text: typed.trimmingCharacters(in: .whitespacesAndNewlines)))?.item
        }
        registrar.add(settingsPane: page.pane())
        registrar.onStart { ranker.load() }
        registrar.onStop { ranker.flush() }
        return ranker
    }
}
