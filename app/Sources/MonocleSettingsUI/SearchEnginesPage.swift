import AppKit
import Observation
import SwiftUI
import MonocleCore

/// What the Search Engines page needs from outside itself.
@MainActor
struct SearchEnginesPageServices {
    /// Looked up when the page is shown: nil until a module publishes the engine table.
    var source: () -> (any SearchEngineSettingsSource)?
    /// Restore Defaults and Clear Search History ask first.
    var confirmer: any SettingsConfirmer
    /// Opens the Search Engines page of Settings, for when there is no source.
    var openWebSearchSettings: () -> Void = {}
    var window: () -> NSWindow? = { nil }
}

/// The Search Engines page: the engine table, the selected engine's two switches, the fallback
/// search, the remembered searches and Restore Defaults. Every change is saved at once.
@MainActor
@Observable
final class SearchEnginesPageModel {
    nonisolated static let pageTitle = "Search Engines"
    static let tableFooter = "Type an engine’s keyword and a space to search the site: “w cats” searches Wikipedia. Double-click an engine to edit it."
    static let unavailableText = "Search engines can be edited in Settings."
    static let openSettingsTitle = "Open Search Engines Settings"
    static func switchesFooter(_ name: String, offersSuggestions: Bool = true) -> String {
        offersSuggestions
            ? "Remembered searches are kept only on this Mac. Suggestions send each letter you type to \(name) as you type, so they are off until you turn them on."
            : "Remembered searches are kept only on this Mac. Nothing you type is sent to \(name) until you press Return."
    }
    static let fallbackFooter = "Shown below your results as “Search Google for …”. Press Tab on it to keep typing in Google."
    static let restoreFooter = "Restores the built-in engines and their keywords. Engines you added are kept."

    static let restoreQuestion = SettingsConfirmation(
        message: "Restore the default search engines?",
        detail: "Changes you made to the engines Monocle comes with are discarded, and the ones you removed come back. Engines you added are kept.",
        button: "Restore Defaults")

    static func clearQuestion(count: Int) -> SettingsConfirmation {
        SettingsConfirmation(
            message: "Clear the search history?",
            detail: count == 1 ? "1 remembered search is deleted from this Mac. You can’t undo this."
                : "All \(count.formatted()) remembered searches are deleted from this Mac. You can’t undo this.",
            button: "Clear History", losesData: true)
    }

    @ObservationIgnored let services: SearchEnginesPageServices
    @ObservationIgnored private(set) var source: (any SearchEngineSettingsSource)?

    private(set) var engines: [SearchEngineRow] = []
    private(set) var fallbackID: String?
    private(set) var historyCount = 0
    private(set) var hasSource = false
    var selection: String?
    /// The last change that was refused, in a sentence; cleared by the next change.
    private(set) var notice: String?
    /// What the last Restore Defaults did to engines whose keyword was taken, in one sentence;
    /// cleared by the next change. Said in the footer's own grey: nothing was refused.
    private(set) var note: String?
    /// The open Edit sheet, if any.
    var editor: EngineEditorModel?

    init(services: SearchEnginesPageServices) {
        self.services = services
        activate()
    }

    func activate() {
        source = services.source()
        source?.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    func deactivate() {
        source?.onChange = nil
    }

    func refresh() {
        hasSource = source != nil
        engines = source?.engines ?? []
        fallbackID = source?.fallbackEngineID
        historyCount = source?.rememberedSearchCount ?? 0
        if let s = selection, !engines.contains(where: { $0.id == s }) { selection = nil }
    }

    var selected: SearchEngineRow? { selection.flatMap { id in engines.first { $0.id == id } } }

    static func historySummary(_ count: Int) -> String {
        switch count {
        case 0: return "None"
        case 1: return "1 search"
        default: return "\(count.formatted()) searches"
        }
    }

    // MARK: Changes

    private func run(_ change: (any SearchEngineSettingsSource) -> String?) {
        guard let source else { return }
        note = nil
        notice = change(source)
        refresh()
    }

    /// Up and down arrows in the table.
    static func switchesTitle(_ engine: String) -> String { "Settings for \(engine)" }

    func moveSelection(by step: Int) { selection = movedSelection(selection, by: step, in: engines.map(\.id)) }

    func setEnabled(_ on: Bool, for id: String) { run { $0.setEnabled(on, for: id) } }
    func setRemembersSearches(_ on: Bool, for id: String) { run { $0.setRemembersSearches(on, for: id) } }
    func setShowsSuggestions(_ on: Bool, for id: String) { run { $0.setShowsSuggestions(on, for: id) } }
    func setFallback(_ id: String?) { run { $0.setFallbackEngine(id) } }

    func removeSelected() {
        guard let id = selection, let index = engines.firstIndex(where: { $0.id == id }) else { return }
        run { $0.remove(id) }
        if !engines.contains(where: { $0.id == id }) {
            selection = engines.isEmpty ? nil : engines[min(index, engines.count - 1)].id
        }
    }

    func restoreDefaults() {
        services.confirmer.confirm(SearchEnginesPageModel.restoreQuestion, attachedTo: services.window()) { [weak self] yes in
            guard yes, let self, let source = self.source else { return }
            let result = source.restoreDefaults()
            self.notice = result.problem
            self.note = result.note
            self.refresh()
        }
    }

    func clearHistory() {
        services.confirmer.confirm(SearchEnginesPageModel.clearQuestion(count: historyCount), attachedTo: services.window()) { [weak self] yes in
            guard yes else { return }
            self?.run { $0.clearSearchHistory() }
        }
    }

    // MARK: The sheet

    func addEngine() {
        guard let source else { return }
        editor = EngineEditorModel(source: source, editing: nil, draft: SearchEngineDraft())
    }

    func editSelected() {
        guard let source, let row = selected else { return }
        editor = EngineEditorModel(source: source, editing: row.id, draft: SearchEngineDraft(row))
    }

    /// The sheet's Add or Done. Closes it when the source took the draft.
    func commitEditor() {
        guard let editor else { return }
        if editor.save() {
            note = nil
            refresh()
            if editor.editingID == nil {
                // The new engine is the one that was not there before.
                selection = engines.last(where: { $0.name == editor.draft.name.trimmingCharacters(in: .whitespaces) })?.id ?? selection
            }
            self.editor = nil
        }
    }

    func cancelEditor() { editor = nil }
}

/// The Edit sheet's state: the draft, what is wrong with it, and what it would open.
@MainActor
@Observable
final class EngineEditorModel: Identifiable {
    static let sampleQuery = "lego bricks"
    static let urlHelp = "Put {searchTerms} where the typed text goes."

    @ObservationIgnored let source: any SearchEngineSettingsSource
    let editingID: String?
    let id = UUID()
    var draft: SearchEngineDraft
    /// Fields the user has typed in: a problem with an untouched field of a new engine is not shown yet.
    var touched: Set<SearchEngineProblem.Field> = []
    /// What the source said when Save was refused.
    private(set) var refused: [SearchEngineProblem] = []

    init(source: any SearchEngineSettingsSource, editing: String?, draft: SearchEngineDraft) {
        self.source = source
        self.editingID = editing
        self.draft = draft
        if editing != nil { touched = Set(SearchEngineProblem.Field.allCases) }
    }

    var isNew: Bool { editingID == nil }
    var title: String { isNew ? "Add Search Engine" : "Edit \(draft.name.isEmpty ? "Search Engine" : draft.name)" }
    var commitTitle: String { isNew ? "Add" : "Save" }
    static let previewMissing = "Add {searchTerms} to the URL to see a preview."
    static let tileFooter = "One or two letters on the engine’s colour, drawn on this Mac. No logo is fetched."

    var problems: [SearchEngineProblem] { source.problems(with: draft, editing: editingID) }
    var canSave: Bool { problems.isEmpty }

    /// The problems to show now: those of fields typed in, then whatever Save was refused for.
    var shownProblems: [SearchEngineProblem] {
        var out = problems.filter { touched.contains($0.field) || $0.field == .other }
        for p in refused where !out.contains(p) { out.append(p) }
        return out
    }

    func problem(_ field: SearchEngineProblem.Field) -> String? { shownProblems.first { $0.field == field }?.message }

    var previewURL: String? { source.previewURL(for: draft, query: EngineEditorModel.sampleQuery) }
    var tile: MonogramTile { source.tile(for: draft) }

    func touch(_ field: SearchEngineProblem.Field) { touched.insert(field) }

    func save() -> Bool {
        touched = Set(SearchEngineProblem.Field.allCases)
        guard canSave else { return false }
        refused = source.save(draft, editing: editingID)
        return refused.isEmpty
    }

    /// The colour well's colour, as the draft's "#RRGGBB".
    var color: Color {
        get {
            let tile = SearchEngineTiles.tile(for: draft)
            let c = SearchEngineTiles.components(tile.colorHex) ?? (0.56, 0.56, 0.58)
            return Color(.sRGB, red: c.0, green: c.1, blue: c.2)
        }
        set {
            guard let ns = NSColor(newValue).usingColorSpace(.sRGB) else { return }
            func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
            draft.colorHex = String(format: "#%02X%02X%02X", byte(ns.redComponent), byte(ns.greenComponent), byte(ns.blueComponent))
            touch(.color)
        }
    }
}

// MARK: Views

struct SearchEnginesPageView: View {
    @Bindable var model: SearchEnginesPageModel

    var body: some View {
        SwiftUI.Form {
            if !model.hasSource {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(SearchEnginesPageModel.unavailableText)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(SearchEnginesPageModel.openSettingsTitle) { model.services.openWebSearchSettings() }
                    }
                    .padding(.vertical, 2)
                }
            } else {
                engineTable
                if let engine = model.selected { switches(for: engine) }
                Section {
                    Picker("Fallback search", selection: Binding(get: { model.fallbackID }, set: { model.setFallback($0) })) {
                        Text("None").tag(String?.none)
                        Divider()
                        ForEach(model.engines.filter(\.isEnabled)) { engine in
                            Text(engine.name).tag(Optional(engine.id))
                        }
                    }
                } footer: {
                    FooterText(SearchEnginesPageModel.fallbackFooter)
                }
                Section {
                    LabeledContent("Search history") {
                        HStack(spacing: 12) {
                            Text(SearchEnginesPageModel.historySummary(model.historyCount)).foregroundStyle(.secondary)
                            Button("Clear Search History…") { model.clearHistory() }
                                .disabled(model.historyCount == 0)
                        }
                    }
                    LabeledContent("Default engines") {
                        Button("Restore Defaults…") { model.restoreDefaults() }
                    }
                } footer: {
                    FooterText(SearchEnginesPageModel.restoreFooter)
                }
            }
        }
        .formStyle(.grouped)
        .focusable()
        .focusEffectDisabled()
        // The table from the keyboard: arrows select, Return edits, Delete removes.
        .onKeyPress(.upArrow) { model.moveSelection(by: -1); return .handled }
        .onKeyPress(.downArrow) { model.moveSelection(by: 1); return .handled }
        .onKeyPress(.return) { model.selected == nil ? .ignored : { model.editSelected(); return .handled }() }
        .onKeyPress(.delete) { model.selected == nil ? .ignored : { model.removeSelected(); return .handled }() }
        .sheet(item: $model.editor) { editor in
            EngineEditorView(model: editor, commit: { model.commitEditor() }, cancel: { model.cancelEditor() })
        }
    }

    /// Rows shown before the table scrolls: enough to see the shipped engines' shape, few enough
    /// that the selected engine's switches, the fallback and the history stay in the window.
    static let visibleEngineRows = 8

    private var engineTable: some View {
        Section {
            ColumnTitles {
                // The switch at the leading edge, as Login Items and Keyboard Shortcuts have it.
                Text("On").frame(width: ListColumns.check, alignment: .center)
                Text("Name").padding(.leading, EngineRowView.tileSide + 8)
                Spacer()
                Text("Keyword").frame(width: ListColumns.keyword, alignment: .leading)
            }
            // Rows packed with a separator between them: the highlight fills a row between its
            // separators, never over one (`PackedListMetrics`), as a native table's does. The
            // separators end where the section's own do.
            ScrollView(.vertical) {
                let selectedIndex = model.engines.firstIndex { $0.id == model.selection }
                VStack(spacing: 0) {
                    ForEach(Array(model.engines.enumerated()), id: \.element.id) { index, engine in
                        if index > 0 {
                            Divider()
                                .frame(height: PackedListMetrics.separatorHeight)
                                .padding(.leading, EngineRowView.separatorInset)
                                // Hidden, not removed, so the rows do not move when the selection does.
                                .opacity(PackedListMetrics.showsSeparator(before: index, selected: selectedIndex) ? 1 : 0)
                        }
                        SelectableRow(isSelected: model.selection == engine.id, outset: PackedListMetrics.selectionOutset,
                                      select: { model.selection = engine.id }, open: { model.editSelected() }) {
                            EngineRowView(engine: engine, isSelected: model.selection == engine.id,
                                          setEnabled: { model.setEnabled($0, for: engine.id) })
                        }
                    }
                }
                .padding(.horizontal, PackedListMetrics.sideOutset)
            }
            .padding(.horizontal, -PackedListMetrics.sideOutset)
            .frame(height: PackedListMetrics.height(rows: min(model.engines.count, SearchEnginesPageView.visibleEngineRows),
                                                    rowHeight: EngineRowView.height))
            PlusMinusBar(addHelp: "Add Search Engine…", removeHelp: "Remove Search Engine",
                         canRemove: model.selected != nil, add: { model.addEngine() }, remove: { model.removeSelected() }) {
                Button("Edit…") { model.editSelected() }
                    .buttonStyle(.automatic)
                    .disabled(model.selected == nil)
            }
        } header: {
            Text("Search engines")
        } footer: {
            if let notice = model.notice {
                ProblemText(message: notice)
            } else {
                FooterText(model.note ?? SearchEnginesPageModel.tableFooter)
            }
        }
    }

    private func switches(for engine: SearchEngineRow) -> some View {
        Section {
            Toggle("Remember searches", isOn: Binding(get: { engine.remembersSearches },
                                                      set: { model.setRemembersSearches($0, for: engine.id) }))
            // Only an engine that has suggestions to offer shows the switch: a dimmed one would only say "not yet".
            if engine.offersSuggestions {
                Toggle("Show suggestions as you type", isOn: Binding(get: { engine.showsSuggestions },
                                                                     set: { model.setShowsSuggestions($0, for: engine.id) }))
            }
        } header: {
            // Named as the selected engine's: the bare name read as one more global section.
            Text(SearchEnginesPageModel.switchesTitle(engine.name))
        } footer: {
            FooterText(SearchEnginesPageModel.switchesFooter(engine.name, offersSuggestions: engine.offersSuggestions))
        }
    }
}

struct EngineRowView: View {
    /// A list row (DESIGN 6.4: a 16 pt icon) with its 16 pt tile.
    static let height: CGFloat = 24
    static let tileSide: CGFloat = 16
    static let tileRadius: CGFloat = 4
    /// Where the separator between two rows starts: after the switch, under the tile, as a native
    /// list starts it after the icon.
    static let separatorInset: CGFloat = ListColumns.check + 8

    var engine: SearchEngineRow
    var isSelected: Bool
    var setEnabled: @MainActor (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { engine.isEnabled }, set: { setEnabled($0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .frame(width: ListColumns.check, alignment: .center)
                .help(engine.isEnabled ? "Turn off \(engine.name)" : "Turn on \(engine.name)")
            Image(nsImage: TileImage.image(engine.tile, side: EngineRowView.tileSide, radius: EngineRowView.tileRadius))
                .frame(width: EngineRowView.tileSide, height: EngineRowView.tileSide)
                .overlay(TileEdge(radius: EngineRowView.tileRadius, selected: isSelected))
            Text(engine.name).lineLimit(1)
                .foregroundStyle(engine.isEnabled || isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            Spacer(minLength: 8)
            Text(engine.keyword)
                .foregroundStyle(isSelected ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .frame(width: ListColumns.keyword, alignment: .leading)
        }
        .frame(height: EngineRowView.height)
    }
}

/// The Add and Edit sheet: name, keyword, URL with a live preview, and the tile.
struct EngineEditorView: View {
    @Bindable var model: EngineEditorModel
    var commit: () -> Void
    var cancel: () -> Void

    static let width: CGFloat = 500
    /// Tall enough for every field with two problems showing; the form does not scroll.
    static let height: CGFloat = 660

    var body: some View {
        VStack(spacing: 0) {
            Text(model.title)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 20)
            SwiftUI.Form {
                Section {
                    // Each problem under its own field, with a mark in the field's row (DESIGN 6.4).
                    field("Name", \.name, .name, prompt: "Example")
                    field("Keyword", \.keyword, .keyword, prompt: "ex")
                    // The address on a row of its own, full width and leading-aligned, so the
                    // template can be read and edited.
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("URL")
                            Spacer()
                            if model.problem(.urlTemplate) != nil { ProblemMark() }
                        }
                        TextField("URL", text: binding(\.urlTemplate, .urlTemplate),
                                  prompt: Text("https://example.com/search?q={searchTerms}"), axis: .vertical)
                            .labelsHidden()
                            .lineLimit(1...3)
                            .multilineTextAlignment(.leading)
                            .textFieldStyle(.roundedBorder)
                        if let problem = model.problem(.urlTemplate) { ProblemText(message: problem) }
                    }
                    if let other = model.problem(.other) { ProblemText(message: other) }
                } footer: {
                    FooterText(EngineEditorModel.urlHelp)
                }
                Section {
                    LabeledContent("Searching for “\(EngineEditorModel.sampleQuery)” opens") {
                        if let preview = model.previewURL {
                            Text(preview)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        } else {
                            Text(EngineEditorModel.previewMissing)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
                Section {
                    HStack(spacing: 12) {
                        Image(nsImage: TileImage.image(model.tile, side: 40, radius: 9))
                            .frame(width: 40, height: 40)
                            .overlay(TileEdge(radius: 9))
                        ScopeTokenPreview(name: model.draft.name.isEmpty ? "Example" : model.draft.name, tile: model.tile)
                        Spacer()
                    }
                    .padding(.vertical, 2)
                    // A label and its control on one centre line.
                    LabeledContent("Colour") {
                        ColorPicker("Colour", selection: $model.color, supportsOpacity: false).labelsHidden()
                    }
                    field("Monogram", \.monogram, .monogram, prompt: String(model.draft.name.prefix(1)).uppercased())
                    if let problem = model.problem(.color) { ProblemText(message: problem) }
                } header: {
                    Text("Tile")
                } footer: {
                    FooterText(EngineEditorModel.tileFooter)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(model.commitTitle, action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSave)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(width: EngineEditorView.width, height: EngineEditorView.height)
        // One surface from the title to the buttons, as a system sheet is.
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// A labelled field whose problem, if any, is marked in its row and said under it.
    private func field(_ label: String, _ path: WritableKeyPath<SearchEngineDraft, String>, _ field: SearchEngineProblem.Field,
                       prompt: String) -> some View {
        let problem = model.problem(field)
        return LabeledContent(label) {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 6) {
                    TextField(label, text: binding(path, field), prompt: Text(prompt))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                    if problem != nil { ProblemMark() }
                }
                if let problem { ProblemText(message: problem).multilineTextAlignment(.trailing) }
            }
        }
    }

    private func binding(_ path: WritableKeyPath<SearchEngineDraft, String>, _ field: SearchEngineProblem.Field) -> Binding<String> {
        Binding(get: { model.draft[keyPath: path] },
                set: { model.draft[keyPath: path] = $0; model.touch(field) })
    }
}

/// The token the launcher's field shows in the engine's scope, small, so the colour and the
/// monogram can be judged where they will be seen.
struct ScopeTokenPreview: View {
    var name: String
    var tile: MonogramTile

    var body: some View {
        let c = SearchEngineTiles.components(tile.colorHex) ?? (0.56, 0.56, 0.58)
        let colour = Color(.sRGB, red: c.0, green: c.1, blue: c.2)
        HStack(spacing: 6) {
            Image(nsImage: TileImage.image(tile, side: 20, radius: 5)).frame(width: 20, height: 20)
            Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1)
            Text("›").foregroundStyle(.secondary)
        }
        .padding(.leading, 4)
        .padding(.trailing, 10)
        .frame(height: 28)
        .background(Capsule(style: .continuous).fill(colour.opacity(0.2)))
    }
}
