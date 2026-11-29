import Foundation
import MonocleCore
import SearchKit

/// Web searches by keyword (SPEC 8.5, SPEC 10 "Custom searches"), built on SearchKit.
///
/// `register` adds:
/// - the provider "websearch" (`WebSearchProvider`), issuing `.webSearch` rows: "Search Wikipedia
///   for “cats”" for `w cats` (or `cats` in the Wikipedia scope) with that engine's recent
///   searches under it, "Open example.com" for a typed web address, the engines themselves
///   ("eBay", Tab ⇥) for the start of a name or keyword, and "Search Google for “…”" in the
///   fallback tier under the real results for any text the calculator does not answer. Every
///   engine row carries the engine's generated tile (`ItemIcon.tile`);
/// - one **non-exclusive** `ProviderKeyword(requiresSpace: true)` per usable engine, each opening
///   the engine's search scope (`ScopeToken`: name, tile, "Search <Name>"), so `ebay ` enters the
///   eBay scope and a one-letter keyword ("a", "g", "w", "r") never takes the field away from
///   the applications before it does. The keywords are kept in the engine table: the provider is
///   a `KeywordEditingProvider`, so the Keywords table renames them there;
/// - the actions of `.webSearch` (this module owns the kind): Open in Browser (the default,
///   through `ActionHost.openURL`, which also records the search), Copy Link, Search With… (the
///   other engines, as a nested list), Remove from Recent Searches;
/// - a settings page, "Search Engines": the table of engines (keyword, name, URL with
///   `{searchTerms}`), a status line with what is wrong with a row, the fallback list, Restore
///   Defaults, the recent-searches switch, Clear Search History, and a line on live
///   suggestions (off; not built).
///
/// The table is SearchKit's `SearchEngineStore` over `Modules/WebSearch/search-engines.json`
/// under the storage root. Only the user's changes are stored there, so nothing is written until
/// the table is edited. The file is read in the provider's `start(host:)` (or when the settings
/// page is first shown), never in `register`; until then the shipped table answers.
///
/// Recent searches per engine (SPEC 16) are SearchKit's `SearchHistoryStore` over
/// `Modules/WebSearch/search-history.json`, read with the table, written only when a search is
/// opened (never for an engine whose history is off), and pruned after every change of the table.
/// Suggestions stay off: nothing is fetched.
///
/// Kit linked to this target: `SearchKit`. See ../kits/SearchKit/README.md.
public enum WebSearchModule: MonocleModule {
    public static let moduleName = "WebSearch"
    public static let isImplemented = true

    /// The provider whose answer means "this text is maths": no fallback search is offered then.
    static let calculatorProviderID: ProviderID = "calc"

    public static func register(in registrar: ModuleRegistrar) {
        let directory = registrar.storage.moduleDirectory(moduleName)
        register(in: registrar, makeStorage: { FileSearchStorage(directory: directory) },
                 makeHistoryStorage: { FileSearchStorage.history(directory: directory) })
    }

    /// The same with an injected storage (tests pass `InMemorySearchStorage`). The recent
    /// searches are kept in memory unless a storage is given for them.
    @MainActor @discardableResult
    static func register(in registrar: ModuleRegistrar,
                         makeStorage: @escaping @MainActor () -> any SearchStorage,
                         makeHistoryStorage: @escaping @MainActor () -> any SearchStorage = { InMemorySearchStorage() })
        -> WebSearchProvider {
        let model = WebSearchModel(makeStorage: makeStorage, makeHistoryStorage: makeHistoryStorage, otherKeywords: { [weak registrar] in
            // Looked up when the table is loaded or edited and when a keyword is renamed, by which
            // time every module is registered. Each keyword as the user spells it now (the
            // Keywords table's renames applied, switched-off ones left out), so an engine can
            // neither take a feature's new keyword nor be refused its old one: the word a
            // feature was renamed from, or switched off under, is released.
            var claimed: [ReservedKeyword] = []
            let overrides = registrar?.settings.settings.keywordOverrides ?? []
            // From the rows themselves, so a word stays free while its module is not loaded.
            let released = Set(overrides.filter { $0.provider != WebSearchProvider.providerID }.map { $0.keyword.lowercased() })
            for provider in registrar?.providers ?? [] where provider.id != WebSearchProvider.providerID {
                for keyword in provider.keywords where !keyword.prefix.isEmpty {
                    let prefix: String
                    switch KeywordOverride.change(for: provider.id, prefix: keyword.prefix, in: overrides) {
                    case nil: prefix = keyword.prefix
                    case .rename(let renamed)?: prefix = renamed
                    case .disable?: continue
                    }
                    guard !prefix.isEmpty else { continue }
                    claimed.append(ReservedKeyword(keyword: prefix.lowercased(),
                                                   owner: keyword.title.isEmpty ? provider.id.rawValue : keyword.title,
                                                   matchesAsPrefix: !keyword.requiresSpace))
                }
            }
            // An engine may not take a hand-assigned abbreviation (SPEC 24; the catalog checks
            // the other way).
            let abbreviations = (registrar?.abbreviations.entries ?? []).map {
                ReservedKeyword(keyword: AbbreviationStore.fold($0.text), owner: "the abbreviation for \($0.title)")
            }
            return FeatureKeywords(claimed: claimed, released: released, abbreviations: abbreviations)
        }, now: { [weak registrar] in registrar?.clock.now() ?? Date() },
        readDisabled: { [weak registrar] in WebSearchModule.disabledEngines(in: registrar?.settings.settings) },
        writeDisabled: { [weak registrar] ids in
            registrar?.settings.update { WebSearchModule.setDisabledEngines(ids, in: &$0) } ?? false
        })
        let probe = CalculatorProbe()
        let provider = WebSearchProvider(model: model, isAnsweredByCalculator: { [weak registrar] query in
            // The calculator's own word for "this is maths" (`MathsDetecting`, looked up when a
            // text is typed, never in `register`): true also for a sum that has no answer yet,
            // so no search is offered under "1e3", "5 km" or "50% off" on their way to one.
            if let maths = registrar?.service(MathsDetecting.self) { return maths.readsAsMaths(WebSearchProvider.trimmed(query.raw)) }
            // Without that service: whether the provider called "calc" shows an answer.
            guard let calculator = registrar?.providers.first(where: { $0.id == calculatorProviderID }) else { return false }
            return probe.answers(query, calculator)
        })
        registrar.add(provider: provider)
        registrar.add(actions: WebSearchActions(provider: provider), for: [.webSearch])
        // A feature keyword renamed or switched off on the Keywords page: what engines may use changes.
        model.settingsObservation = registrar.settings.observe { [weak model] old, new in
            guard old.keywordOverrides != new.keywordOverrides else { return }
            model?.otherKeywordsChanged()
        }
        // Remember searches off: the learning store keeps a search's use, not its terms; and
        // what it kept goes when the history is cleared or switched off.
        registrar.provide(PickRetention.self, provider)
        model.onSearchesForgotten = { [weak registrar] ids in
            guard let ranker = registrar?.ranker else { return }
            for id in ids { ranker.forget(itemID: WebSearchProvider.keywordItemID(engineID: id), query: nil) }
        }

        let settings = WebSearchSettings(model: model)
        // The Search Engines page of the Index & Keywords window. Once it is published, Settings
        // hides the old "Search Engines" pane, which edits the same table.
        let source = WebSearchEngineSource(model: model)
        model.onExternalChange = { [weak registrar, weak settings, weak source] in
            settings?.tableWasReplaced()
            registrar?.settingsPaneDidChange(moduleName)
            source?.onChange?()
        }
        settings.onChange = { [weak registrar] in registrar?.settingsPaneDidChange(moduleName) }
        source.didChange = { [weak registrar, weak settings] in
            settings?.tableWasReplaced()
            registrar?.settingsPaneDidChange(moduleName)
        }
        registrar.add(settingsPane: settings.pane())
        registrar.provide(SearchEngineSettingsSource.self, source)
        return provider
    }
}

extension WebSearchModule {
    /// The settings key under `modules.WebSearch` that lists the engines switched off in the
    /// Search Engines table, by id.
    static let disabledEnginesKey = "disabledEngines"

    static func disabledEngines(in settings: Settings?) -> Set<String> {
        let list = settings?.modules[moduleName]?[disabledEnginesKey]?.arrayValue ?? []
        return Set(list.compactMap(\.stringValue))
    }

    static func setDisabledEngines(_ ids: Set<String>, in settings: inout Settings) {
        var object = settings.modules[moduleName]?.objectValue ?? [:]
        object[disabledEnginesKey] = ids.isEmpty ? nil : .array(ids.sorted().map { .string($0) })
        settings.modules[moduleName] = object.isEmpty ? nil : .object(object)
    }
}

/// Asks the calculator whether it has an answer for a text, reusing one buffer. The fallback
/// for a composition without `MathsDetecting` (MonocleCalc provides it in the app): this
/// target cannot link CalcKit, so the provider with id "calc" is asked the way the pipeline
/// asks it. It only knows about answers, so text on its way to one still gets a search. A text that is not maths costs its detector alone (well under a
/// microsecond); a sum is evaluated a second time (a few microseconds).
@MainActor
final class CalculatorProbe {
    private var scratch: [Candidate] = []

    func answers(_ query: Query, _ calculator: any Provider) -> Bool {
        scratch.removeAll(keepingCapacity: true)
        calculator.query(Query(raw: query.raw, text: WebSearchProvider.trimmed(query.raw)), into: &scratch)
        return !scratch.isEmpty
    }
}
