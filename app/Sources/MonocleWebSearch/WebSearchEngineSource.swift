import Foundation
import MonocleCore
import SearchKit

/// The engine table for the Search Engines page of the Index & Keywords window
/// (`SearchEngineSettingsSource`, published by `WebSearchModule.register`).
///
/// Every change goes through SearchKit's store, which validates and saves it at once, and then
/// through `WebSearchModel.refresh()`, which takes a new snapshot and declares the keywords again,
/// so the next keystroke routes by it. Nothing is read until the page asks (`model.load()` is a
/// no-op once the provider has started).
///
/// - **On / off** is the module's own state (`WebSearchModel.setEngine(_:enabled:)`, kept in
///   settings): SearchKit's table has none. An engine that is off stays in the table and keeps
///   its edits, but has no keyword, no discovery row, no fallback row and is not offered by
///   Search With…. The fallback engine cannot be switched off (choose another fallback first).
/// - **Remember searches** is SearchKit's per-engine history switch; off deletes what was kept.
/// - **Suggestions** are not offered: Monocle fetches none yet, so the switch is dimmed and the
///   setter refuses (SPEC 16: off by default, and on would send each keystroke to the site).
/// - **The fallback** pop-up chooses one engine (SPEC 16: "default Google"), or none.
@MainActor
final class WebSearchEngineSource: SearchEngineSettingsSource {
    private let model: WebSearchModel
    /// After a change made here: the old Search Engines pane drops its drafts.
    var didChange: (@MainActor () -> Void)?
    var onChange: (@MainActor () -> Void)?

    init(model: WebSearchModel) { self.model = model }

    static let suggestionsUnavailable = "Monocle doesn’t fetch suggestions yet, so they stay off for every search engine."

    // MARK: Reading

    var engines: [SearchEngineRow] {
        let store = model.load()
        let table = model.table
        return table.engines.map { engine in
            SearchEngineRow(id: engine.id, name: engine.name, keyword: engine.keyword, urlTemplate: engine.urlTemplate,
                            tile: model.tiles[engine.id] ?? WebSearchEngineSource.tile(of: engine),
                            isEnabled: !model.disabledEngineIDs.contains(engine.id),
                            remembersSearches: engine.isHistoryEnabled,
                            showsSuggestions: false, offersSuggestions: false,
                            isBuiltIn: store.isDefault(id: engine.id))
        }
    }

    var fallbackEngineID: String? {
        model.load()
        return model.table.fallbackIDs.first
    }

    var rememberedSearchCount: Int {
        model.load()
        return model.historyCount
    }

    // MARK: The sheet

    static func tile(of engine: SearchEngine) -> MonogramTile { WebSearchModel.tile(of: engine) }

    /// The engine a draft describes: the edited one with the draft's fields, or a new one.
    private func engine(for draft: SearchEngineDraft, editing id: String?) -> SearchEngine? {
        var engine: SearchEngine
        if let id {
            guard let existing = model.table.engine(id: id) else { return nil }
            engine = existing
        } else {
            engine = SearchEngine(keyword: "", name: "", urlTemplate: "")
        }
        engine.name = WebSearchProvider.trimmed(draft.name)
        engine.keyword = WebSearchProvider.trimmed(draft.keyword)
        engine.urlTemplate = WebSearchProvider.trimmed(draft.urlTemplate)
        return engine
    }

    func problems(with draft: SearchEngineDraft, editing id: String?) -> [SearchEngineProblem] {
        let store = model.load()
        guard let engine = engine(for: draft, editing: id) else {
            return [SearchEngineProblem(.other, "This search engine is no longer in the table.")]
        }
        var out: [SearchEngineProblem] = []
        for issue in store.validate(engine) where issue.field != .keyword {
            let field: SearchEngineProblem.Field
            switch issue.field {
            case .name: field = .name
            case .urlTemplate: field = .urlTemplate
            default: field = .other
            }
            let message = WebSearchSettings.message(for: issue, engine: engine, table: model.table) + "."
            if !out.contains(where: { $0.field == field }) { out.append(SearchEngineProblem(field, message)) }
        }
        // The keyword against the other engines, the launcher's own prefixes and every other
        // feature's keyword, in the sentence that names the feature.
        if engine.keyword.isEmpty {
            out.append(SearchEngineProblem(.keyword, "Enter a keyword."))
        } else if let problem = model.keywordProblem(engine.keyword, engineID: id) {
            out.append(SearchEngineProblem(.keyword, problem))
        }
        if SearchEngineTiles.normalizedHex(draft.colorHex) == nil {
            out.append(SearchEngineProblem(.color, "Choose a colour for the tile."))
        }
        let monogram = WebSearchProvider.trimmed(draft.monogram)
        if !monogram.isEmpty {
            if EnginePresentation.normalizedMonogram(monogram) == nil {
                out.append(SearchEngineProblem(.monogram, "A monogram can’t contain spaces."))
            } else if monogram.count > WebSearchModel.maxMonogramLength {
                out.append(SearchEngineProblem(.monogram, "Use one or two letters."))
            }
        }
        return out
    }

    func previewURL(for draft: SearchEngineDraft, query: String) -> String? {
        (try? SearchTemplate(WebSearchProvider.trimmed(draft.urlTemplate)))?.url(for: query)?.absoluteString
    }

    func tile(for draft: SearchEngineDraft) -> MonogramTile {
        let monogram = WebSearchProvider.trimmed(draft.monogram)
        let engine = SearchEngine(keyword: draft.keyword, name: draft.name, urlTemplate: draft.urlTemplate,
                                  colorHex: SearchEngineTiles.normalizedHex(draft.colorHex),
                                  monogram: monogram.isEmpty ? nil : monogram)
        return WebSearchEngineSource.tile(of: engine)
    }

    // MARK: Changes

    func save(_ draft: SearchEngineDraft, editing id: String?) -> [SearchEngineProblem] {
        let problems = self.problems(with: draft, editing: id)
        guard problems.isEmpty else { return problems }
        let store = model.load()
        guard var engine = engine(for: draft, editing: id) else {
            return [SearchEngineProblem(.other, "This search engine is no longer in the table.")]
        }
        // Only a tile part that differs from what is drawn now is stored, so opening the sheet
        // and pressing Done records nothing for a shipped engine.
        let before = id.flatMap { model.table.engine(id: $0) }?.presentation
        let hex = SearchEngineTiles.normalizedHex(draft.colorHex)
        if before.map({ hex?.caseInsensitiveCompare($0.color.hex) != .orderedSame }) ?? true { engine.colorHex = hex }
        let monogram = EnginePresentation.normalizedMonogram(draft.monogram)
        // What the table shows (the kit's monogram, or Monocle's shorter one for a shipped engine).
        let shown = id.flatMap { model.tiles[$0]?.monogram }
        if let before {
            if monogram != before.monogram, monogram != shown { engine.monogram = monogram }
        } else {
            engine.monogram = monogram
        }
        // A suggestions address that no longer compiles would block every edit; nothing uses it.
        if let suggestions = engine.suggestionsTemplate, (try? SearchTemplate(suggestions)) == nil {
            engine.suggestionsTemplate = nil
        }
        do {
            if id == nil { _ = try store.add(engine) } else { _ = try store.update(engine) }
        } catch SearchStoreError.validation(let issues) {
            return issues.map { issue in
                let field: SearchEngineProblem.Field
                switch issue.field {
                case .name: field = .name
                case .keyword: field = .keyword
                case .urlTemplate: field = .urlTemplate
                default: field = .other
                }
                return SearchEngineProblem(field, WebSearchSettings.message(for: issue, engine: engine, table: model.table) + ".")
            }
        } catch {
            return [SearchEngineProblem(.other, WebSearchSettings.message(for: error, name: engine.name) + ".")]
        }
        changed()
        return []
    }

    func remove(_ id: String) -> String? {
        let store = model.load()
        guard let engine = model.table.engine(id: id) else { return nil }
        do { try store.remove(id: id) } catch {
            return WebSearchSettings.message(for: error, name: engine.name) + "."
        }
        model.clearDisabled([id])
        changed()
        return nil
    }

    func setEnabled(_ enabled: Bool, for id: String) -> String? {
        model.load()
        guard let engine = model.table.engine(id: id) else { return "This search engine is no longer in the table." }
        if !enabled, model.table.fallbackIDs.first == id {
            return "\(engine.name) is the fallback search. Choose another fallback search before turning it off."
        }
        // While it was off another feature may have taken its keyword (renamed on the Keywords page).
        if enabled, model.disabledEngineIDs.contains(id), let problem = model.keywordProblem(engine.keyword, engineID: id) {
            return "\(problem) Change one of the keywords before turning \(engine.name) on."
        }
        let saved = model.setEngine(id, enabled: enabled)
        changed()
        return saved ? nil : "The change applies now but could not be saved, so it is lost when Monocle quits."
    }

    func setRemembersSearches(_ on: Bool, for id: String) -> String? {
        model.load()
        guard let engine = model.table.engine(id: id), model.history != nil else {
            return "This search engine is no longer in the table."
        }
        do { try model.setHistoryEnabled(on, engineID: id) } catch {
            return WebSearchSettings.message(for: error, name: engine.name) + "."
        }
        changed()
        return nil
    }

    func setShowsSuggestions(_ on: Bool, for id: String) -> String? {
        on ? WebSearchEngineSource.suggestionsUnavailable : nil
    }

    func setFallbackEngine(_ id: String?) -> String? {
        let store = model.load()
        var ids: [String] = []
        if let id {
            guard let engine = model.table.engine(id: id) else { return "This search engine is no longer in the table." }
            if model.disabledEngineIDs.contains(id) { return "\(engine.name) is turned off. Turn it on first." }
            guard model.table.searchURL(engineID: id, query: "x") != nil else {
                return "\(engine.name) has no usable URL, so it can’t be the fallback search."
            }
            ids = [id]
        }
        do { try store.setFallbackIDs(ids) } catch {
            return WebSearchSettings.message(for: error, name: nil) + "."
        }
        changed()
        return nil
    }

    func restoreDefaults() -> SearchEngineRestoreResult {
        let restored: [RestoredKeyword]
        do { restored = try model.restoreDefaults() } catch {
            // The store may have restored before a later rename failed: show what is there now.
            changed()
            return SearchEngineRestoreResult(problem: WebSearchSettings.message(for: error, name: nil) + ".")
        }
        changed()
        return SearchEngineRestoreResult(note: RestoredKeyword.summary(restored))
    }

    func clearSearchHistory() -> String? {
        do { try model.clearHistory() } catch {
            return "The search history could not be cleared."
        }
        return nil
    }

    /// A change made here: a new snapshot and keywords for the launcher (the provider tells its
    /// host), and the old pane's drafts dropped.
    private func changed() {
        model.refresh()
        didChange?()
    }
}
