import Foundation
import MonocleCore
import SearchKit

/// The "Search Engines" settings page: the table of engines, a status line, the fallback list and
/// Restore Defaults. Every change goes through SearchKit's store, which validates it and saves it
/// at once; what the store refuses stays in the table as typed, with the reason in the status line.
///
/// **Why there is a draft of the table here.** A `.table` field hands over all its rows as text,
/// without row identities, and the settings window does not read the table again after a change
/// (it keeps its own rows while it is on screen). So this type keeps one slot per row on screen,
/// each tied to the engine it shows (or to none yet), and works out from the rows it is given
/// what happened: the same number of rows is an edit, one more is a new row at the end, one fewer
/// is a removal. When the table itself changes what a row shows (Restore Defaults, a keyword the
/// store lowercased, `%s` rewritten to `{searchTerms}`), the table field takes a new id, which is
/// the settings window's cue to build the page again from `rows()`.
@MainActor
final class WebSearchSettings {
    static let columns = ["Keyword", "Name", "URL"]

    struct Slot: Equatable {
        /// The engine this row is, nil for a row the store has not accepted yet.
        var engineID: String?
        /// Keyword, name, URL as on screen (trimmed).
        var cells: [String]
        /// Why the store does not hold what the row shows.
        var problem: String?
    }

    private let model: WebSearchModel
    /// The rows on screen. nil: the store's engines, in its order.
    private(set) var slots: [Slot]?
    /// Counts the times the page has to be built again; part of the table field's id.
    private(set) var generation = 0
    /// What went wrong with the last change that is not about one row (the fallback list, saving).
    private(set) var notice: String?

    /// What the page shows changed through the table (the module calls `settingsPaneDidChange`).
    var onChange: (() -> Void)?

    init(model: WebSearchModel) { self.model = model }

    // MARK: The page

    func pane() -> SettingsPane {
        SettingsPane(id: WebSearchModule.moduleName, title: "Search Engines", symbol: "magnifyingglass") { [self] in
            model.load()
            var fields = [
                SettingsField(id: tableFieldID, label: "Searches",
                              help: "Type a keyword, a space and what to look for: “w cats” searches Wikipedia. In the URL, {searchTerms} stands for the typed text.",
                              kind: .table(columns: WebSearchSettings.columns),
                              get: { [self] in .array(rows().map { .array($0.map { .string($0) }) }) },
                              set: { [self] value in
                                  // Anything but a list of rows is not a table: it must not read as "remove everything".
                                  guard let rows = value.arrayValue else { return }
                                  apply(rows.map { ($0.arrayValue ?? []).map { $0.stringValue ?? "" } })
                                  // The settings window reads the page again after a table changed; a
                                  // page drawn by anything else hears it here.
                                  onChange?()
                              }),
                SettingsField(id: "fallbacks", label: "Fallback searches",
                              help: "Offered under the results for any text, in this order. Names or keywords, separated by commas.",
                              kind: .text(placeholder: "None"),
                              get: { [self] in .string(fallbackText) },
                              set: { [self] value in setFallbacks(value.stringValue ?? "") }),
                SettingsField(id: "restoreDefaults", label: WebSearchSettings.restoreTitle,
                              help: "Puts back the searches Monocle comes with, their keywords and URLs, and Google as the only fallback. Searches you added stay.",
                              kind: .button(title: WebSearchSettings.restoreTitle),
                              confirmation: WebSearchSettings.restoreQuestion,
                              get: { .null }, set: { [self] _ in restoreDefaults() }),
            ]
            fields += [
                SettingsField(id: "history", label: "Recent searches",
                              help: "Searches made with a keyword or in a search’s own mode are listed there the next time. Kept only on this Mac.",
                              kind: .toggle,
                              get: { [self] in .bool(model.isHistoryEnabled) },
                              set: { [self] value in setHistoryEnabled(value.boolValue ?? true) }),
                SettingsField(id: "clearHistory", label: WebSearchSettings.clearHistoryTitle,
                              kind: .button(title: WebSearchSettings.clearHistoryTitle),
                              confirmation: clearHistoryQuestion,
                              get: { .null }, set: { [self] _ in clearHistory() }),
                SettingsField(id: "suggestions", label: "Live suggestions",
                              help: SearchEngineSettings.suggestionsPrivacyNote,
                              kind: .info, get: { .string("Off for every search") }),
            ]
            // A line under the table only when something needs attention: a count of the rows
            // just above it is not news.
            if problemLine != nil {
                fields.insert(SettingsField(id: "status", label: "Problem", kind: .info,
                                            get: { [self] in .string(problemLine ?? statusLine) }), at: 1)
            }
            return fields
        }
    }

    var tableFieldID: String { generation == 0 ? "engines" : "engines-\(generation)" }

    // MARK: Rows

    private static func cells(of engine: SearchEngine) -> [String] { [engine.keyword, engine.name, engine.urlTemplate] }

    private func storedSlots() -> [Slot] {
        model.table.engines.map { Slot(engineID: $0.id, cells: WebSearchSettings.cells(of: $0)) }
    }

    /// The table as it should be drawn: the rows on screen, drafts included.
    func rows() -> [[String]] { (slots ?? storedSlots()).map(\.cells) }

    /// The table was replaced from outside (a hand edit read by Rescan Now): drafts are dropped.
    func tableWasReplaced() {
        slots = nil
        notice = nil
        generation += 1
    }

    /// Takes the rows of the table field after the user changed something.
    func apply(_ newRows: [[String]]) {
        let store = model.load()
        let rows = newRows.map { row in (0..<3).map { $0 < row.count ? WebSearchProvider.trimmed(row[$0]) : "" } }
        var current = slots ?? storedSlots()
        var changedStore = false
        var rebuild = false
        notice = nil

        // Which row is which.
        var removed: [Slot] = []
        if rows.count == current.count + 1, Array(rows.dropLast()) == current.map(\.cells) {
            current.append(Slot(engineID: nil, cells: ["", "", ""]))
        } else if rows.count == current.count - 1,
                  let index = (0..<current.count).first(where: { i in
                      var rest = current.map(\.cells)
                      rest.remove(at: i)
                      return rest == rows
                  }) {
            removed.append(current.remove(at: index))
        } else if rows.count != current.count {
            // Not something the table control does: take the rows as the whole table.
            var unused = current
            current = rows.map { row in
                if let i = unused.firstIndex(where: { $0.cells == row }) { return unused.remove(at: i) }
                return Slot(engineID: nil, cells: ["", "", ""])
            }
            removed = unused
        }

        for slot in removed {
            guard let id = slot.engineID, model.table.engine(id: id) != nil else { continue }
            do {
                try store.remove(id: id)
                changedStore = true
            } catch {
                // It is still there, so it has to come back on screen.
                notice = WebSearchSettings.message(for: error, name: slot.cells[1])
                current.append(slot)
                rebuild = true
            }
        }
        if changedStore { model.refresh() }

        var edited: [Int] = []
        for i in current.indices where i < rows.count && current[i].cells != rows[i] {
            current[i].cells = rows[i]
            edited.append(i)
        }
        for i in edited {
            let outcome = commit(&current[i], store: store)
            changedStore = changedStore || outcome.saved
            rebuild = rebuild || outcome.rewritten
        }
        // A freed keyword may be what another row was waiting for.
        if changedStore {
            for i in current.indices where current[i].problem != nil && !edited.contains(i) {
                let outcome = commit(&current[i], store: store)
                rebuild = rebuild || outcome.rewritten
            }
        }
        slots = current
        if rebuild { generation += 1 }
    }

    /// Hands one row to the store. `saved`: the store changed. `rewritten`: the store holds the
    /// row in another form than the one typed, so the table has to be drawn again.
    private func commit(_ slot: inout Slot, store: SearchEngineStore) -> (saved: Bool, rewritten: Bool) {
        let existing = slot.engineID.flatMap { model.table.engine(id: $0) }
        if slot.cells.allSatisfy(\.isEmpty) {
            // A new row nobody has typed in yet is not a mistake.
            slot.problem = existing == nil ? nil : "Use the minus button to remove \(existing?.name ?? "a search")"
            return (false, false)
        }
        var engine = existing ?? SearchEngine(keyword: "", name: "", urlTemplate: "")
        if existing != nil, WebSearchSettings.cells(of: engine) == slot.cells {
            slot.problem = nil
            return (false, false)
        }
        engine.keyword = slot.cells[0]
        engine.name = slot.cells[1]
        engine.urlTemplate = slot.cells[2]
        // A suggestions address that no longer compiles would block every edit of the row; nothing uses it.
        if let suggestions = engine.suggestionsTemplate, (try? SearchTemplate(suggestions)) == nil {
            engine.suggestionsTemplate = nil
        }
        // Another feature's keyword, as it is spelt now: say whose ("“clip” is already used by Clipboard History").
        let clashes = model.keywordClashes(engine.keyword, engineID: existing?.id)
        if let clash = clashes.first(where: \.isFeatureClash) {
            slot.problem = WebSearchSettings.fragment(clash.message)
            return (false, false)
        }
        // The store holds only the fixed prefixes, so a shipped feature word not yet freed is refused here.
        if clashes.contains(where: { $0.kind == .invalid(.reserved) }) {
            slot.problem = WebSearchSettings.message(for: SearchValidationIssue(field: .keyword, reason: .reserved),
                                                     engine: engine, table: model.table)
            return (false, false)
        }
        if let issue = store.validate(engine).first {
            slot.problem = WebSearchSettings.message(for: issue, engine: engine, table: model.table)
            return (false, false)
        }
        do {
            let stored = existing == nil ? try store.add(engine) : try store.update(engine)
            model.refresh()
            let rewritten = WebSearchSettings.cells(of: stored) != slot.cells
            slot = Slot(engineID: stored.id, cells: WebSearchSettings.cells(of: stored))
            return (true, rewritten)
        } catch SearchStoreError.validation(let issues) {
            slot.problem = issues.first.map { WebSearchSettings.message(for: $0, engine: engine, table: model.table) }
                ?? "This search cannot be saved"
        } catch {
            slot.problem = WebSearchSettings.message(for: error, name: engine.name)
        }
        return (false, false)
    }

    // MARK: Restore Defaults

    /// What Restore Defaults asks before it runs: it drops edits to the searches Monocle comes
    /// with (the settings window shows it as an alert; `set` runs only on a yes).
    static let restoreQuestion = SettingsConfirmation(
        message: "Restore the default web searches?",
        detail: "Changes you made to the searches Monocle comes with are discarded, the ones you removed come back, and Google becomes the only fallback. Searches you added are kept.",
        button: "Restore Defaults")

    func restoreDefaults() {
        do {
            // What happened to a shipped engine whose keyword was taken, or nothing.
            notice = RestoredKeyword.summary(try model.restoreDefaults())
            slots = nil
        } catch {
            model.refresh()
            notice = WebSearchSettings.message(for: error, name: nil)
        }
        generation += 1
    }

    // MARK: Recent searches

    static let clearHistoryTitle = "Clear Search History…"

    /// Asked before the history goes; it cannot be got back.
    var clearHistoryQuestion: SettingsConfirmation {
        let n = model.historyCount
        let what = n == 0 ? "No searches are stored." : n == 1 ? "1 recent search will be deleted." : "\(n) recent searches will be deleted."
        return SettingsConfirmation(message: "Clear the recent web searches?", detail: what + " You can’t undo this.",
                                    button: "Clear History", losesData: true)
    }

    func setHistoryEnabled(_ enabled: Bool) {
        notice = nil
        do { try model.setHistoryEnabled(enabled) } catch {
            notice = WebSearchSettings.message(for: error, name: nil)
        }
    }

    func clearHistory() {
        notice = nil
        do { try model.clearHistory() } catch {
            notice = "The recent searches could not be cleared"
        }
        onChange?()
    }

    // MARK: Fallbacks

    /// The fallback engines by name, in order.
    var fallbackText: String {
        model.table.fallbackIDs.compactMap { model.table.engine(id: $0)?.name }.joined(separator: ", ")
    }

    /// Names or keywords separated by commas; empty for no fallback at all.
    func setFallbacks(_ text: String) {
        let store = model.load()
        notice = nil
        var ids: [String] = []
        for part in text.split(separator: ",") {
            let token = WebSearchProvider.trimmed(String(part))
            guard !token.isEmpty else { continue }
            let engines = model.table.engines
            guard let engine = engines.first(where: { $0.name.caseInsensitiveCompare(token) == .orderedSame })
                    ?? engines.first(where: { !model.table.inactiveEngineIDs.contains($0.id) && $0.keyword.caseInsensitiveCompare(token) == .orderedSame }) else {
                notice = "Fallback searches: no search is called “\(token)”"
                return
            }
            guard model.table.searchURL(engineID: engine.id, query: "x") != nil else {
                notice = "Fallback searches: \(engine.name) has no usable URL"
                return
            }
            ids.append(engine.id)
        }
        do {
            try store.setFallbackIDs(ids)
            model.refresh()
        } catch {
            notice = WebSearchSettings.message(for: error, name: nil)
        }
    }

    // MARK: Status

    /// The button that puts the shipped searches back; it asks first, hence the ellipsis.
    static let restoreTitle = "Restore Defaults…"

    /// The first thing that needs attention, or nil when nothing does.
    var problemLine: String? {
        let line = statusLine
        let n = model.table.engines.count
        return line == (n == 1 ? "1 search" : "\(n) searches") ? nil : line
    }

    /// One line: the first thing that needs attention, or how many searches there are.
    var statusLine: String {
        let current = slots ?? []
        let unreadable = "The saved searches could not be read, so changes are not kept"
        if model.store?.isEditingBlocked == true { return unreadable }
        if let i = current.firstIndex(where: { $0.problem != nil }), let problem = current[i].problem {
            let more = current.filter { $0.problem != nil }.count - 1
            return "Row \(i + 1): \(problem)" + (more > 0 ? " (and \(more) more)" : "")
        }
        if let notice { return notice }
        if let store = model.store {
            switch store.loadIssue {
            case .unreadable?: return unreadable
            case .corrupt?, .unsupportedVersion?:
                return "The saved searches could not be used. A copy was kept as \(FileSearchStorage.unreadableFileName)"
            case .skippedRows(let n)?:
                return "\(n) saved \(n == 1 ? "search" : "searches") could not be read. A copy was kept as \(FileSearchStorage.unreadableFileName)"
            case nil: break
            }
        }
        let table = model.table
        if let engine = table.engines.first(where: { model.blockedEngineIDs.contains($0.id) }) {
            return "“\(engine.keyword)” belongs to another command, so \(engine.name) has no keyword"
        }
        if let engine = table.engines.first(where: { table.inactiveEngineIDs.contains($0.id) }) {
            return "\(engine.name) is not in use: its keyword belongs to another search, or its URL is not valid"
        }
        let n = table.engines.count
        return n == 1 ? "1 search" : "\(n) searches"
    }

    // MARK: Messages

    /// A sentence of the kit's, as the fragments of this page are written: without its full stop.
    static func fragment(_ sentence: String) -> String {
        sentence.hasSuffix(".") ? String(sentence.dropLast()) : sentence
    }

    static func message(for issue: SearchValidationIssue, engine: SearchEngine, table: SearchTable) -> String {
        let keyword = SearchValidation.normalizedKeyword(engine.keyword)
        switch (issue.field, issue.reason) {
        case (.name, _): return "Enter a name"
        case (.keyword, .empty): return "Enter a keyword"
        case (.keyword, .duplicate(let id)):
            return "The keyword “\(keyword)” already belongs to \(table.engine(id: id)?.name ?? "another search")"
        case (.keyword, .reserved): return "The keyword “\(keyword)” is used by Monocle itself"
        case (.keyword, .containsWhitespace): return "A keyword cannot contain spaces"
        case (.keyword, .tooLong): return "A keyword can have at most \(SearchValidation.maxKeywordLength) characters"
        case (.keyword, .looksLikeURL): return "The keyword “\(keyword)” would be read as a web address"
        case (.keyword, .invisibleCharacters): return "The keyword contains a character that cannot be seen"
        case (.urlTemplate, .template(let error)): return message(for: error)
        case (.urlTemplate, _): return "Enter a URL containing {searchTerms}"
        default: return "This search cannot be saved"
        }
    }

    static func message(for error: SearchTemplateError) -> String {
        switch error {
        case .empty: return "Enter a URL containing {searchTerms}"
        case .missingPlaceholder: return "The URL needs {searchTerms} where the typed text goes"
        case .unknownPlaceholder: return "The only placeholder a URL can contain is {searchTerms}"
        case .unbalancedBrace: return "The URL has a brace without its partner"
        case .unsupportedScheme: return "The URL must start with https:// or http://"
        case .missingHost: return "The URL needs a site after https://"
        case .placeholderInHost: return "{searchTerms} cannot be part of the site’s name"
        case .invalidURL: return "The URL is not a valid web address"
        case .tooLong: return "The URL is too long"
        case .tooManyPlaceholders: return "The URL can contain {searchTerms} at most \(SearchTemplate.maxPlaceholders) times"
        case .invalidHost: return "The site in the URL is not a valid name"
        }
    }

    /// For what the store throws besides validation.
    static func message(for error: any Error, name: String?) -> String {
        if case SearchStoreError.storageNotLoaded = error {
            return "The saved searches could not be read, so changes are not kept"
        }
        if case SearchStoreError.validation(let issues) = error, let first = issues.first, case .template(let e) = first.reason {
            return message(for: e)
        }
        return "The change could not be saved"
    }
}
