import Foundation
import MonocleCore
import SearchKit

/// The engine table shared by the provider, the actions and the settings page: SearchKit's store,
/// the immutable snapshot the keystroke path reads, and the keywords declared to the router.
///
/// Before `load()` the shipped table answers, with no disk access: `register(in:)` must not read
/// anything, and the pipeline reads the provider's keywords before it is started.
@MainActor
final class WebSearchModel {
    /// Prefixes the launcher and its other modules use. An engine cannot take one of them: the
    /// kit's validation refuses it, and an engine that has one anyway (a hand-edited file) gets
    /// no keyword. The prefixes of the providers actually registered are added when the table is
    /// loaded (`otherKeywords`).
    static let launcherKeywords: Set<String> = ["=", ":", "/", "~", ">", "?", "ask", "claude", "gemini", "emoji",
                                                "running", "quit", "switch"]

    private let makeStorage: @MainActor () -> any SearchStorage
    private let otherKeywords: @MainActor () -> Set<String>

    /// nil until `load()`.
    private(set) var store: SearchEngineStore?
    /// The snapshot `query` reads. Replaced whenever the store changes.
    private(set) var table = SearchTable(engines: DefaultEngines.all, fallbackIDs: DefaultEngines.defaultFallbackIDs)
    /// Keywords an engine may not use, lowercased.
    private(set) var reserved = WebSearchModel.launcherKeywords
    /// Engines whose keyword belongs to the launcher or another module: no keyword row for them.
    private(set) var blockedEngineIDs: Set<String> = []
    /// One per engine that can be reached by its keyword, in table order.
    private(set) var keywords: [ProviderKeyword] = []

    /// The table or the keywords changed (the provider tells its host).
    var onChange: (() -> Void)?
    /// The table changed behind the settings page's back (the file was edited by hand).
    var onExternalChange: (() -> Void)?

    init(makeStorage: @escaping @MainActor () -> any SearchStorage,
         otherKeywords: @escaping @MainActor () -> Set<String> = { [] }) {
        self.makeStorage = makeStorage
        self.otherKeywords = otherKeywords
        recompute()
    }

    /// Reads the stored table once. Called from the provider's `start(host:)` and by the settings
    /// page when it is shown first. Reading only: nothing is written until the table is edited.
    @discardableResult
    func load() -> SearchEngineStore {
        if let store { return store }
        reserved = WebSearchModel.launcherKeywords.union(otherKeywords())
        let store = SearchEngineStore(storage: makeStorage(), reservedKeywords: reserved)
        self.store = store
        if let issue = store.loadIssue { Log.line("websearch: \(WebSearchText.logLine(for: issue))") }
        refresh()
        return store
    }

    /// Picks up a hand edit of the file (Rescan Now).
    func reloadFromStorage() {
        guard let store else { return }
        guard (try? store.reloadIfChanged()) == true else { return }
        refresh()
        onExternalChange?()
    }

    /// Takes a new snapshot after the store changed and says so.
    func refresh() {
        if let store { table = store.table }
        reserved = WebSearchModel.launcherKeywords.union(otherKeywords())
        recompute()
        onChange?()
    }

    private func recompute() {
        var blocked: Set<String> = []
        var list: [ProviderKeyword] = []
        for engine in table.engines where !table.inactiveEngineIDs.contains(engine.id) {
            let keyword = SearchValidation.normalizedKeyword(engine.keyword)
            if SearchValidation.validateKeyword(keyword, engineID: engine.id, others: [], reserved: reserved).contains(.reserved) {
                blocked.insert(engine.id)
            } else {
                // Never exclusive: "a", "g", "w" and "r" are also how application names start, and
                // a keyword followed by a space must not silence the applications.
                list.append(ProviderKeyword(prefix: keyword, requiresSpace: true, exclusive: false,
                                            title: "Search \(engine.name)"))
            }
        }
        blockedEngineIDs = blocked
        keywords = list
    }

    /// Engines that can be searched (a valid URL template), in table order.
    func searchableEngines() -> [SearchEngine] {
        table.engines.filter { table.searchURL(engineID: $0.id, query: "x") != nil }
    }

    /// The host an engine's searches go to, for a subtitle.
    func host(of engine: SearchEngine) -> String {
        table.searchURL(engineID: engine.id, query: "")?.host ?? ""
    }
}
