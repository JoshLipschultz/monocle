import Foundation
import MonocleCore
import SearchKit

/// The engine table shared by the provider, the actions and the settings page: SearchKit's store,
/// the immutable snapshot the keystroke path reads, the keywords (each opening the engine's search
/// scope, SPEC 16) declared to the router, the engines' tiles, and the per-engine search history.
///
/// The other features' keywords as the user spells them now (`WebSearchModel.otherKeywords`).
struct FeatureKeywords: Equatable {
    /// Each keyword that is on, under its current spelling and its feature's name.
    var claimed: [ReservedKeyword] = []
    /// Words a feature declares but the user renamed it from or switched off (lowercased): no
    /// longer taken, even when `WebSearchModel.featureDefaults` lists them.
    var released: Set<String> = []
    /// The hand-assigned abbreviations (SPEC 24), each the whole text as an engine's keyword
    /// typed alone would be: an engine being added or edited may not take one. Checked at edit
    /// time only, never part of `reserved`, so the keystroke path and the table are as before.
    var abbreviations: [ReservedKeyword] = []
}

/// Before `load()` the shipped table answers, with no disk access: `register(in:)` must not read
/// anything, and the pipeline reads the provider's keywords before it is started. No history is
/// shown or kept before `load()` either.
@MainActor
final class WebSearchModel {
    /// The launcher's own prefixes, which no feature declares and no setting renames. The store
    /// is built with these alone, so its validation never refuses a feature word the user freed.
    static let fixedKeywords: Set<String> = ["/", "~", ">", "?"]
    /// The other modules' keywords as they ship, held even while their module is not registered
    /// (so an engine cannot take "ask" that Ask mode would claim on the next launch), but given
    /// up as soon as the user renames or switches the feature's keyword off (`FeatureKeywords.released`).
    static let featureDefaults: Set<String> = ["=", ":", "ask", "claude", "gemini", "emoji", "running", "quit", "switch"]
    /// Every prefix an engine may not take while nothing has been renamed.
    static let launcherKeywords = fixedKeywords.union(featureDefaults)

    /// Typing an engine's keyword and a space enters its scope (SPEC 16: "`ebay lego`, `w cats`").
    /// For a one-letter keyword the router waits for one more character ("w c"). One switch for
    /// every engine: false would leave Tab on a row as the only way in, which keeps "g chrome"
    /// finding Google Chrome in the live launcher (inside a scope only the engine answers).
    static let scopesEnterWhenTyped = true

    /// How many recent searches the scope lists under its submit row.
    static let recentLimit = 8

    private let makeStorage: @MainActor () -> any SearchStorage
    private let makeHistoryStorage: @MainActor () -> any SearchStorage
    private let otherKeywords: @MainActor () -> FeatureKeywords
    private let now: @MainActor () -> Date
    private let readDisabled: @MainActor () -> Set<String>
    private let writeDisabled: @MainActor (Set<String>) -> Bool

    /// nil until `load()`.
    private(set) var store: SearchEngineStore?
    /// nil until `load()`: nothing is listed or recorded before the stored table is read.
    private(set) var history: SearchHistoryStore?
    /// The store's whole table, switched-off engines included (the settings pages show it).
    /// Replaced whenever the store changes.
    private(set) var table = SearchTable(engines: DefaultEngines.all, fallbackIDs: DefaultEngines.defaultFallbackIDs)
    /// The snapshot the keystroke path reads: `table` without the engines switched off in the
    /// Search Engines table, so they have no keyword, no discovery row, no fallback row and are
    /// not offered by Search With…. The same value as `table` while none is off.
    private(set) var active = SearchTable(engines: DefaultEngines.all, fallbackIDs: DefaultEngines.defaultFallbackIDs)
    /// Engines switched off in the Search Engines table, by id. SearchKit's table has no such
    /// state, so the module keeps it in settings (`modules.WebSearch.disabledEngines`). Read in
    /// `load()`, never in `register`.
    private(set) var disabledEngineIDs: Set<String> = []
    /// Keywords an engine may not use, lowercased: the fixed prefixes, the shipped feature words
    /// not released, and every feature keyword as it is spelt now.
    private(set) var reserved = WebSearchModel.launcherKeywords
    /// The other features' keywords with their names, for clash messages ("“clip” is already used by Clipboard History.").
    private(set) var features: [ReservedKeyword] = []
    /// `FeatureKeywords.abbreviations` as last read, for `keywordClashes`.
    private var abbreviations: [ReservedKeyword] = []
    /// Engines whose keyword belongs to the launcher or another module: no keyword row for them.
    private(set) var blockedEngineIDs: Set<String> = []
    /// One per engine that can be reached by its keyword, in table order, each with its scope.
    private(set) var keywords: [ProviderKeyword] = []
    /// The engine behind each declared keyword, by lowercased prefix.
    private(set) var engineByKeyword: [String: SearchEngine] = [:]
    /// The declared keyword of each engine that has one, by engine id.
    private(set) var keywordByEngine: [String: String] = [:]
    /// Each engine's tile, worked out once per table change (deriving one compiles the template).
    private(set) var tiles: [String: MonogramTile] = [:]

    /// The table or the keywords changed (the provider tells its host).
    var onChange: (() -> Void)?
    /// The table changed behind the settings page's back (the file was edited by hand).
    var onExternalChange: (() -> Void)?
    /// Searches on these engines were just forgotten (Clear Search History, Remember searches
    /// switched off): what the learning store kept of them goes too (`WebSearchModule`).
    var onSearchesForgotten: (@MainActor (_ engineIDs: [String]) -> Void)?

    init(makeStorage: @escaping @MainActor () -> any SearchStorage,
         makeHistoryStorage: @escaping @MainActor () -> any SearchStorage = { InMemorySearchStorage() },
         otherKeywords: @escaping @MainActor () -> FeatureKeywords = { FeatureKeywords() },
         now: @escaping @MainActor () -> Date = { Date() },
         readDisabled: @escaping @MainActor () -> Set<String> = { [] },
         writeDisabled: @escaping @MainActor (Set<String>) -> Bool = { _ in true }) {
        self.makeStorage = makeStorage
        self.makeHistoryStorage = makeHistoryStorage
        self.otherKeywords = otherKeywords
        self.now = now
        self.readDisabled = readDisabled
        self.writeDisabled = writeDisabled
        recompute()
    }

    /// Reads the stored table and the stored history once. Called from the provider's
    /// `start(host:)` and by the settings page when it is shown first. Reading only: nothing is
    /// written until the table is edited or a search is made.
    @discardableResult
    func load() -> SearchEngineStore {
        if let store { return store }
        readOtherKeywords()
        // Only the launcher's fixed prefixes are the store's: the other features' keywords can be
        // renamed while it is open, so they are checked here (`keywordClashes`, `recompute`)
        // against what they are now, not frozen into the store when it is read.
        let store = SearchEngineStore(storage: makeStorage(), reservedKeywords: WebSearchModel.fixedKeywords)
        self.store = store
        if let issue = store.loadIssue { Log.line("websearch: \(WebSearchText.logLine(for: issue))") }
        let history = SearchHistoryStore(storage: makeHistoryStorage())
        self.history = history
        if let issue = history.loadIssue { Log.line("websearch: recent searches: \(WebSearchText.logLine(for: issue))") }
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

    /// Takes a new snapshot after the store changed and says so. The history follows the table
    /// (`prune`): searches of a removed engine, or of one whose history was switched off, go.
    /// Only against a table read from the file: pruning against the shipped table while the
    /// file could not be read would delete the history of every engine the user added.
    func refresh() {
        if let store {
            table = store.table
            if store.loadIssue == nil, let history {
                do { try history.prune(keeping: table) } catch {
                    Log.line("websearch: recent searches could not be brought up to date with the table")
                }
            }
            disabledEngineIDs = readDisabled()
        }
        active = WebSearchModel.activeTable(table, without: disabledEngineIDs)
        readOtherKeywords()
        recompute()
        onChange?()
    }

    /// `table` without the engines in `disabled`. Engines that hold their keyword in the whole
    /// table keep it (a shadowed default stays shadowed), and the fallback order is kept.
    static func activeTable(_ table: SearchTable, without disabled: Set<String>) -> SearchTable {
        guard table.engines.contains(where: { disabled.contains($0.id) }) else { return table }
        let kept = table.engines.filter { !disabled.contains($0.id) }
        return SearchTable(engines: kept, fallbackIDs: table.fallbackIDs,
                           keywordPriority: Set(kept.map(\.id)).subtracting(table.inactiveEngineIDs))
    }

    /// Switches an engine on or off in the launcher; it stays in the table either way.
    /// False when the setting could not be saved (it still applies until the next launch).
    @discardableResult
    func setEngine(_ id: String, enabled: Bool) -> Bool {
        load()
        var ids = readDisabled()
        if enabled { ids.remove(id) } else { ids.insert(id) }
        let saved = writeDisabled(ids)
        refresh()
        return saved
    }

    /// Forgets the switch of engines that are no longer in the table, and of the given ones.
    func clearDisabled(_ ids: Set<String>) {
        let current = readDisabled()
        let kept = current.subtracting(ids).filter { id in table.engines.contains { $0.id == id } }
        if kept != current { _ = writeDisabled(kept) }
    }

    /// Kept so the observation of `Settings.keywordOverrides` lives as long as the model.
    var settingsObservation: SettingsStore.Observation?

    func readOtherKeywords() {
        let now = otherKeywords()
        features = now.claimed
        abbreviations = now.abbreviations
        reserved = WebSearchModel.reserved(now)
    }

    /// What an engine may not use given the features' keywords now: a word the user freed is free.
    static func reserved(_ features: FeatureKeywords) -> Set<String> {
        fixedKeywords.union(featureDefaults.subtracting(features.released)).union(features.claimed.map { $0.keyword.lowercased() })
    }

    /// Another feature's keyword was renamed or switched off: an engine whose keyword it now is
    /// loses its keyword (one keyword, one owner), and one whose keyword it no longer is gets it back.
    func otherKeywordsChanged() {
        let before = reserved
        readOtherKeywords()
        guard reserved != before else { return }
        recompute()
        onChange?()
    }

    private func recompute() {
        var blocked: Set<String> = []
        var list: [ProviderKeyword] = []
        var byKeyword: [String: SearchEngine] = [:]
        var byEngine: [String: String] = [:]
        var tiles: [String: MonogramTile] = [:]
        for engine in table.engines { tiles[engine.id] = WebSearchModel.tile(of: engine) }
        for engine in active.engines where !active.inactiveEngineIDs.contains(engine.id) {
            let keyword = SearchValidation.normalizedKeyword(engine.keyword)
            if SearchValidation.validateKeyword(keyword, engineID: engine.id, others: [], reserved: reserved).contains(.reserved) {
                blocked.insert(engine.id)
                continue
            }
            guard let tile = tiles[engine.id], byKeyword[keyword] == nil else { continue }
            // Never exclusive: "a", "g", "w" and "r" are also how application names start, and
            // a keyword followed by a space must not silence the applications before it enters
            // the scope (or when it does not).
            let scope = ScopeToken(title: engine.name, tile: tile, placeholder: nil,
                                   entersWhenTyped: WebSearchModel.scopesEnterWhenTyped)
            list.append(ProviderKeyword(prefix: keyword, requiresSpace: true, exclusive: false,
                                        title: "Search \(engine.name)", scope: scope))
            byKeyword[keyword] = engine
            byEngine[engine.id] = keyword
        }
        blockedEngineIDs = blocked
        keywords = list
        engineByKeyword = byKeyword
        keywordByEngine = byEngine
        self.tiles = tiles
    }

    // MARK: Tiles

    /// The most letters a tile shows (SPEC 16, DESIGN 4: "a one- or two-letter monogram"); a third
    /// letter is unreadable at the token's 20 pt.
    nonisolated static let maxMonogramLength = 2

    /// What the shipped engines whose kit monogram is three letters or a mixed-case pair show
    /// instead, as long as the user has not given the engine a monogram of their own.
    nonisolated static let shippedMonograms: [String: String] = [
        "google-maps": "M", "google-images": "I", "google-translate": "T", "amazon": "a",
        "aliexpress": "A", "duckduckgo": "D", "mdn": "M", "etsy": "E",
    ]

    /// An engine's tile as Monocle draws it: SearchKit's colour and text style, and its monogram
    /// cut to two letters (`shippedMonograms` for a shipped engine still on its own monogram).
    nonisolated static func tile(of engine: SearchEngine) -> MonogramTile {
        let p = engine.presentation
        var monogram = p.monogram
        if let shown = shippedMonograms[engine.id],
           let shipped = DefaultEngines.all.first(where: { $0.id == engine.id }), engine.monogram == shipped.monogram {
            monogram = shown
        }
        return MonogramTile(colorHex: p.color.hex, monogram: String(monogram.prefix(maxMonogramLength)),
                            darkText: p.textStyle == .dark)
    }

    /// The engine a declared keyword belongs to.
    func engine(forKeyword prefix: String) -> SearchEngine? { engineByKeyword[prefix.lowercased()] }

    /// Engines that can be searched (a valid URL template), in table order.
    func searchableEngines() -> [SearchEngine] {
        active.engines.filter { active.searchURL(engineID: $0.id, query: "x") != nil }
    }

    /// The host an engine's searches go to, for a subtitle.
    func host(of engine: SearchEngine) -> String {
        WebSearchModel.bareHost(table.searchURL(engineID: engine.id, query: "")?.host ?? "")
    }

    /// A host as a subtitle shows it: without "www." (DESIGN 2.3: "google.com, not www.google.com").
    nonisolated static func bareHost(_ host: String) -> String {
        host.hasPrefix("www.") && host.utf8.count > 4 ? String(host.dropFirst(4)) : host
    }

    /// The engine's tile as a row icon; the magnifying glass for an engine the table no longer has.
    func icon(engineID: String?) -> ItemIcon {
        engineID.flatMap { tiles[$0] }.map { ItemIcon.tile($0) } ?? .symbol("magnifyingglass")
    }

    // MARK: Recent searches

    /// Recent searches on an engine whose query starts with `prefix`, newest first. Empty before
    /// `load()`, and as soon as the table says the engine's history is off.
    func recent(engineID: String, prefix: String, limit: Int = WebSearchModel.recentLimit) -> [SearchHistoryEntry] {
        history?.recent(engineID: engineID, prefix: prefix, limit: limit, in: table) ?? []
    }

    /// Remembers a search that was just opened. Nothing is stored when the engine's history is
    /// off. A failed write is logged and never stops the search from opening.
    func recordSearch(_ terms: String, engineID: String) {
        guard let history else { return }
        do { try history.record(query: terms, engineID: engineID, in: table, date: now()) } catch {
            Log.line("websearch: a search could not be added to the recent searches")
        }
    }

    /// Forgets one recent search.
    func forget(_ query: String, engineID: String) {
        do { try history?.delete(engineID: engineID, query: query) } catch {
            Log.line("websearch: a recent search could not be removed")
        }
    }

    /// Whether every engine keeps its recent searches (the settings switch).
    var isHistoryEnabled: Bool { table.engines.allSatisfy(\.isHistoryEnabled) }

    /// Switches recent searches on or off for every engine. Off deletes what was stored.
    func setHistoryEnabled(_ enabled: Bool) throws {
        let store = load()
        guard let history else { return }
        var switchedOff: [String] = []
        for engine in table.engines where engine.isHistoryEnabled != enabled {
            try store.setHistoryEnabled(enabled, engineID: engine.id, history: history)
            if !enabled { switchedOff.append(engine.id) }
        }
        refresh()
        if !switchedOff.isEmpty { onSearchesForgotten?(switchedOff) }
    }

    /// Switches one engine's recent searches on or off. Off deletes what was stored, here and in
    /// the learning store.
    func setHistoryEnabled(_ enabled: Bool, engineID: String) throws {
        let store = load()
        guard let history else { return }
        try store.setHistoryEnabled(enabled, engineID: engineID, history: history)
        if !enabled { onSearchesForgotten?([engineID]) }
    }

    /// How many recent searches are stored, for Clear Search History's question.
    var historyCount: Int { history?.entries.count ?? 0 }

    func clearHistory() throws {
        load()
        try history?.clearAll()
        onSearchesForgotten?(table.engines.map(\.id))
    }

    // MARK: Restore Defaults

    /// Puts the shipped engines back (engines the user added are kept) and gives each one whose
    /// shipped keyword is now taken another (`RestoredKeyword.resolve`), so none is left without
    /// one in silence. Returns those engines, for the line the settings page shows.
    func restoreDefaults() throws -> [RestoredKeyword] {
        let store = load()
        readOtherKeywords()
        let previous = Dictionary(store.table.engines.map { ($0.id, $0.keyword) }, uniquingKeysWith: { first, _ in first })
        try store.restoreDefaults()
        let restored = store.table
        let shipped = restored.engines.filter { store.isDefault(id: $0.id) }
        let others = restored.engines.filter { !store.isDefault(id: $0.id) && !restored.inactiveEngineIDs.contains($0.id) }
        let list = RestoredKeyword.resolve(restored: shipped, previous: previous, others: others,
                                           features: features, reserved: reserved)
        for r in list where r.outcome != .none {
            guard var engine = store.table.engine(id: r.engineID) else { continue }
            engine.keyword = r.given
            try store.update(engine)
        }
        clearDisabled(Set(DefaultEngines.all.map(\.id)))
        refresh()
        return list
    }

    // MARK: Keywords

    /// Why `keyword` cannot be the keyword of `engineID` (nil for a new engine), in the kit's
    /// words, against the other engines, the launcher's own prefixes and the other features'
    /// keywords; nil when it can.
    func keywordProblem(_ keyword: String, engineID: String?) -> String? {
        let clashes = keywordClashes(keyword, engineID: engineID)
        // A feature's keyword is also in `reserved`, so it is reported twice; the sentence that
        // names the feature is the one to show.
        return (clashes.first(where: \.isFeatureClash) ?? clashes.first)?.message
    }

    /// The kit's clashes for `keyword` against the table and the features' keywords as they are
    /// now (`reserved`, not the store's fixed set), so a renamed feature's old word is free.
    func keywordClashes(_ keyword: String, engineID: String?) -> [KeywordClash] {
        let store = load()
        readOtherKeywords()
        return SearchValidation.keywordClashes(for: keyword, engineID: engineID, engines: store.table.engines,
                                               reserved: features + abbreviations, builtIn: reserved)
    }
}

extension KeywordClash {
    /// The keyword belongs to another feature of the launcher (not to an engine, not a rule).
    var isFeatureClash: Bool {
        switch kind {
        case .feature, .featurePrefix: return true
        case .engine, .invalid: return false
        }
    }
}
