import Foundation
import MonocleCore
import SearchKit

/// Web searches by keyword (SPEC 8.5, SPEC 10 "Custom searches"), built on SearchKit.
///
/// `register` adds:
/// - the provider "websearch" (`WebSearchProvider`), issuing `.webSearch` rows with a `.url`
///   payload: "Search Wikipedia for “cats”" for `w cats`, "Open example.com" for a typed web
///   address, "Search Google for “…”" in the fallback tier under the real results for any text
///   the calculator does not answer, and the engine with a hint for a keyword on its own;
/// - one **non-exclusive** `ProviderKeyword(requiresSpace: true)` per usable engine, so a
///   one-letter keyword ("a", "g", "w", "r") never takes the field away from the applications;
/// - the actions of `.webSearch` (this module owns the kind): Open in Browser (the default,
///   through `ActionHost.openURL`), Copy Link, Search With… (the other engines, as a nested list);
/// - a settings page, "Web Searches": the table of engines (keyword, name, URL with
///   `{searchTerms}`), a status line with what is wrong with a row, the fallback list, and
///   Restore Defaults.
///
/// The table is SearchKit's `SearchEngineStore` over `Modules/WebSearch/search-engines.json`
/// under the storage root. Only the user's changes are stored there, so nothing is written until
/// the table is edited. The file is read in the provider's `start(host:)` (or when the settings
/// page is first shown), never in `register`; until then the shipped table answers.
///
/// Kit linked to this target: `SearchKit`. See ../kits/SearchKit/README.md.
public enum WebSearchModule: MonocleModule {
    public static let moduleName = "WebSearch"
    public static let isImplemented = true

    /// The provider whose answer means "this text is maths": no fallback search is offered then.
    static let calculatorProviderID: ProviderID = "calc"

    public static func register(in registrar: ModuleRegistrar) {
        let directory = registrar.storage.moduleDirectory(moduleName)
        register(in: registrar, makeStorage: { FileSearchStorage(directory: directory) })
    }

    /// The same with an injected storage (tests pass `InMemorySearchStorage`).
    @MainActor @discardableResult
    static func register(in registrar: ModuleRegistrar,
                         makeStorage: @escaping @MainActor () -> any SearchStorage) -> WebSearchProvider {
        let model = WebSearchModel(makeStorage: makeStorage, otherKeywords: { [weak registrar] in
            // Looked up when the table is loaded or edited, by which time every module is registered.
            var claimed: Set<String> = []
            for provider in registrar?.providers ?? [] where provider.id != WebSearchProvider.providerID {
                for keyword in provider.keywords { claimed.insert(keyword.prefix.lowercased()) }
            }
            return claimed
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

        let settings = WebSearchSettings(model: model)
        model.onExternalChange = { [weak registrar, weak settings] in
            settings?.tableWasReplaced()
            registrar?.settingsPaneDidChange(moduleName)
        }
        settings.onChange = { [weak registrar] in registrar?.settingsPaneDidChange(moduleName) }
        registrar.add(settingsPane: settings.pane())
        return provider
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
