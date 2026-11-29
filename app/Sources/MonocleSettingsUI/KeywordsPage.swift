import AppKit
import Observation
import SwiftUI
import MonocleCore

/// What the Keywords page needs from outside itself.
@MainActor
struct KeywordsPageServices {
    /// Every keyword the providers declare, with the user's changes (`registrar.keywordCatalog`).
    var catalog: KeywordCatalog
    /// Restore All Defaults asks first.
    var confirmer: any SettingsConfirmer
    var window: () -> NSWindow? = { nil }
}

/// The Keywords page: every feature keyword in one table, each renamed in place, switched off
/// with its checkbox, or put back with its own Restore Default. A keyword that clashes with
/// another is refused, with the catalog's sentence under the row; nothing is written until the
/// keyword is accepted.
@MainActor
@Observable
final class KeywordsPageModel {
    nonisolated static let pageTitle = "Keywords"
    static let featuresFooter = "Type a keyword in the launcher to go straight to its feature. Keywords are matched without regard to case."
    static let enginesFooter = "An engine’s keyword followed by a space searches that site. To turn engines on or off, or to add one, use Search Engines."
    static let restoreAllTitle = "Restore All Defaults…"
    static let restoreAllQuestion = SettingsConfirmation(
        message: "Restore every keyword?",
        detail: "Keywords you renamed or switched off go back to the ones Monocle comes with. Search engine keywords are restored in Search Engines.",
        button: "Restore Defaults")
    static let fixedHelp = "Used for browsing folders; it can’t be changed."
    static let managedHelp = "Turn engines on or off in Search Engines."
    /// After a feature's first keyword, its others are told apart by this.
    static let alternateSuffix = " (second keyword)"

    @ObservationIgnored let services: KeywordsPageServices
    @ObservationIgnored private var observation: SettingsStore.Observation?

    private(set) var entries: [KeywordEntry] = []
    /// The keyword field of each row as typed, by entry id, while it differs from what is stored.
    var drafts: [String: String] = [:]
    /// Why a row's typed keyword, or its last change, was refused, by entry id.
    private(set) var problems: [String: String] = [:]
    /// The other row of a refused clash, by the refused row's id: both fields are marked.
    private(set) var clashes: [String: String] = [:]

    init(services: KeywordsPageServices) {
        self.services = services
        refresh()
    }

    func activate() {
        if observation == nil {
            observation = services.catalog.settings.observe { [weak self] _, _ in self?.refresh() }
        }
        refresh()
    }

    func deactivate() {
        // A keyword being typed when the window closes or the page changes is written if it is accepted.
        for id in drafts.keys.sorted() { commit(id) }
        observation?.cancel()
        observation = nil
    }

    func refresh() {
        entries = services.catalog.entries
        let ids = Set(entries.map(\.id))
        drafts = drafts.filter { ids.contains($0.key) }
        problems = problems.filter { ids.contains($0.key) }
        clashes = clashes.filter { ids.contains($0.key) && problems[$0.key] != nil }
    }

    /// The row's title: the feature's name, and for a feature's second keyword ("clipboard"
    /// after "clip") the same name marked as the alternate, so the two rows are told apart.
    func title(for entry: KeywordEntry) -> String {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }),
              entries[..<index].contains(where: { $0.provider == entry.provider && $0.title == entry.title }) else { return entry.title }
        return entry.title + KeywordsPageModel.alternateSuffix
    }

    /// Whether the row's field is marked: its own keyword is refused, or another row's refused
    /// keyword is the one it holds.
    func isMarked(_ id: String) -> Bool { problems[id] != nil || clashes.values.contains(id) }

    /// Records a refusal and, for a clash, the row it clashes with.
    private func refuse(_ id: String, _ problem: KeywordProblem?) {
        problems[id] = problem?.message
        clashes[id] = nil
        if case .clash(_, let other, _, _)? = problem,
           let partner = entries.first(where: { $0.id != id && $0.currentPrefix?.caseInsensitiveCompare(other) == .orderedSame }) {
            clashes[id] = partner.id
        }
    }

    /// Search engines' keywords, listed in their own section.
    static func isEngine(_ entry: KeywordEntry) -> Bool { entry.opensScope || entry.provider.rawValue == "websearch" }
    var featureEntries: [KeywordEntry] { entries.filter { !KeywordsPageModel.isEngine($0) } }
    var engineEntries: [KeywordEntry] { entries.filter(KeywordsPageModel.isEngine) }

    func entry(_ id: String) -> KeywordEntry? { entries.first { $0.id == id } }

    /// What the row's field shows: the draft, else the keyword in use, else (switched off) the default.
    func text(for entry: KeywordEntry) -> String { drafts[entry.id] ?? entry.currentPrefix ?? entry.defaultPrefix }

    /// The field changed: checked at once, written when the field is left or Return is pressed.
    func edit(_ id: String, _ text: String) {
        guard let entry = entry(id) else { return }
        drafts[id] = text
        if KeywordCatalog.normalized(text).caseInsensitiveCompare(entry.currentPrefix ?? "") == .orderedSame && entry.isEnabled {
            refuse(id, nil)
        } else {
            refuse(id, services.catalog.validate(text, for: entry))
        }
    }

    /// Writes the typed keyword, or leaves it on screen with the reason when it is refused.
    func commit(_ id: String) {
        guard let entry = entry(id), let draft = drafts[id] else { return }
        let p = KeywordCatalog.normalized(draft)
        if entry.isEnabled, p.caseInsensitiveCompare(entry.currentPrefix ?? "") == .orderedSame, p == entry.currentPrefix {
            drafts[id] = nil
            refuse(id, nil)
            return
        }
        if let problem = services.catalog.setPrefix(p, for: entry) {
            refuse(id, problem)
            return
        }
        drafts[id] = nil
        refuse(id, nil)
        refresh()
    }

    /// Puts the stored keyword back in the field (Escape).
    func discardDraft(_ id: String) {
        drafts[id] = nil
        refuse(id, nil)
    }

    func setEnabled(_ enabled: Bool, for id: String) {
        guard let entry = entry(id) else { return }
        drafts[id] = nil
        refuse(id, services.catalog.setEnabled(enabled, for: entry))
        refresh()
    }

    func restoreDefault(_ id: String) {
        guard let entry = entry(id) else { return }
        drafts[id] = nil
        refuse(id, services.catalog.restoreDefault(for: entry))
        refresh()
    }

    var anyChanged: Bool { entries.contains { $0.isChanged && !$0.isManagedByProvider } }

    func restoreAll() {
        services.confirmer.confirm(KeywordsPageModel.restoreAllQuestion, attachedTo: services.window()) { [weak self] yes in
            guard yes, let self else { return }
            let kept = self.services.catalog.restoreAllDefaults()
            self.drafts = [:]
            self.problems = [:]
            self.clashes = [:]
            self.refresh()
            // A keyword whose default is taken keeps its change; its row says by whom, and the
            // row holding the default is marked, as for a clash typed in.
            for k in kept { self.refuse(k.entry.id, k.problem) }
        }
    }
}

struct KeywordsPageView: View {
    @Bindable var model: KeywordsPageModel
    @FocusState private var focus: String?

    var body: some View {
        SwiftUI.Form {
            section("Features", "Feature", model.featureEntries, footer: KeywordsPageModel.featuresFooter,
                    restoreAll: model.engineEntries.isEmpty)
            if !model.engineEntries.isEmpty {
                section("Search engines", "Search Engine", model.engineEntries, footer: KeywordsPageModel.enginesFooter,
                        restoreAll: true)
            }
        }
        .formStyle(.grouped)
        .onChange(of: focus) { old, _ in
            // Leaving a field writes it, as Return does.
            if let old { model.commit(old) }
        }
    }

    private func section(_ title: String, _ column: String, _ entries: [KeywordEntry], footer: String,
                         restoreAll: Bool) -> some View {
        Section {
            ColumnTitles {
                Text(column).padding(.leading, ListColumns.check + 8)
                Spacer()
                Text("Keyword").frame(width: ListColumns.keyword, alignment: .leading)
                Text("Default").frame(width: ListColumns.defaultKeyword, alignment: .leading)
                Color.clear.frame(width: ListColumns.trailingButton, height: 1)
            }
            ForEach(entries) { entry in
                KeywordRowView(model: model, entry: entry, focus: $focus)
            }
        } header: {
            Text(title)
        } footer: {
            VStack(alignment: .leading, spacing: 12) {
                FooterText(footer)
                if restoreAll {
                    // Under the last section, right-aligned (DESIGN 6.4 "Actions").
                    HStack {
                        Spacer()
                        Button(KeywordsPageModel.restoreAllTitle) { model.restoreAll() }
                            .disabled(!model.anyChanged)
                    }
                }
            }
        }
    }
}

struct KeywordRowView: View {
    @Bindable var model: KeywordsPageModel
    var entry: KeywordEntry
    var focus: FocusState<String?>.Binding

    /// The keyword differs from the one Monocle comes with: the Default column and the restore
    /// button say so; on an unchanged row both stay empty.
    private var differsFromDefault: Bool { entry.isChanged }
    private var keywordDiffers: Bool {
        entry.currentPrefix.map { $0.caseInsensitiveCompare(entry.defaultPrefix) != .orderedSame } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                // A keyword its provider keeps (an engine's) is turned on or off with the engine,
                // and a reserved one (`~/`, `/`) cannot be: neither has a box here.
                if entry.isEditable && !entry.isManagedByProvider {
                    Toggle("", isOn: Binding(get: { entry.isEnabled }, set: { model.setEnabled($0, for: entry.id) }))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .frame(width: ListColumns.check)
                        .help(entry.isEnabled ? "Turn off “\(entry.currentPrefix ?? entry.defaultPrefix)”" : "Turn on")
                } else {
                    Color.clear.frame(width: ListColumns.check, height: 1)
                }
                Text(model.title(for: entry))
                    .lineLimit(1)
                    .foregroundStyle(entry.isEnabled ? .primary : .secondary)
                    .help(entry.isManagedByProvider ? KeywordsPageModel.managedHelp : "")
                Spacer(minLength: 8)
                if entry.isEditable {
                    TextField("Keyword for \(entry.title)", text: Binding(get: { model.text(for: entry) },
                                                                          set: { model.edit(entry.id, $0) }))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .overlay {
                            if model.isMarked(entry.id) {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(Color(nsColor: .systemRed), lineWidth: 1)
                            }
                        }
                        .frame(width: ListColumns.keyword)
                        .disabled(!entry.isEnabled)
                        .focused(focus, equals: entry.id)
                        .onSubmit { model.commit(entry.id) }
                        .onExitCommand { model.discardDraft(entry.id) }
                } else {
                    // A prefix the launcher itself means: a value to read, not a field to edit.
                    Text(entry.defaultPrefix)
                        .foregroundStyle(.secondary)
                        // In the column of the fields' text, which starts inside their border.
                        .padding(.leading, ListColumns.fieldTextInset)
                        .frame(width: ListColumns.keyword, alignment: .leading)
                        .help(KeywordsPageModel.fixedHelp)
                }
                // The default only where the keyword itself differs (a row merely switched off
                // keeps its keyword: the restore button alone turns it back on).
                Text(keywordDiffers && entry.isEditable ? entry.defaultPrefix : "")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: ListColumns.defaultKeyword, alignment: .leading)
                Button { model.restoreDefault(entry.id) } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.borderless)
                .help("Restore Default")
                .accessibilityLabel("Restore Default")
                .frame(width: ListColumns.trailingButton)
                .opacity(differsFromDefault && entry.isEditable ? 1 : 0)
                .disabled(!differsFromDefault || !entry.isEditable)
            }
            if let problem = model.problems[entry.id] {
                ProblemText(message: problem).padding(.leading, ListColumns.check + 8)
            }
        }
    }
}
