import AppKit
import Observation
import SwiftUI
import MonocleCore

/// `IndexStatusSource.onChange` has one slot, and the Settings window's File Search tab and the
/// Folders page can both be open. The presenter owns one relay; each view listens to it, and the
/// relay holds the slot while anyone listens and gives it back when the last one stops.
@MainActor
final class IndexChangeRelay {
    private var listeners: [Int: @MainActor () -> Void] = [:]
    private var next = 0
    private var source: (any IndexStatusSource)?

    /// Starts calling `handler` when `source` changes. Returns the token for `stop`.
    func listen(to source: (any IndexStatusSource)?, _ handler: @escaping @MainActor () -> Void) -> Int {
        next += 1
        listeners[next] = handler
        if let source, self.source !== source {
            self.source?.onChange = nil
            self.source = source
            source.onChange = { [weak self] in self?.fire() }
        }
        return next
    }

    func stop(_ token: Int) {
        listeners[token] = nil
        if listeners.isEmpty {
            source?.onChange = nil
            source = nil
        }
    }

    var listenerCount: Int { listeners.count }

    private func fire() {
        for key in listeners.keys.sorted() { listeners[key]?() }
    }
}

/// What the Folders page reads and writes. The real ones are made by the presenter; tests pass fakes.
@MainActor
struct FoldersPageServices {
    var store: SettingsStore
    /// Looked up each time the page is shown: the index may register after this module.
    var indexStatus: () -> (any IndexStatusSource)?
    var relay: IndexChangeRelay
    var chooser: any FolderChooser
    /// The presenter's hook for opening System Settings. Nothing here opens a URL itself.
    var openURL: (URL) -> Void
    var clock: any MonocleClock
    var home: String
    var locale: Locale
    /// The window the open panel is attached to, nil off screen.
    var window: () -> NSWindow? = { nil }
}

/// The Folders page: which folders file search reads, what each holds, what is left out, and
/// why macOS may have refused one. Every change is written at once.
@MainActor
@Observable
final class FoldersPageModel {
    nonisolated static let pageTitle = "Folders"
    static let emptyListText = "No folders. Click + to add one."
    static let exclusionsFooter = "Separate entries with commas. A pattern such as *.log matches names; one with a slash, such as Archive/**, matches paths inside the folder."
    static let accessTitle = "Folder access"
    static let accessDetail = "macOS asks once for each folder. To change an answer, use Privacy & Security."

    @ObservationIgnored let services: FoldersPageServices
    @ObservationIgnored private var source: (any IndexStatusSource)?
    @ObservationIgnored private var relayToken: Int?
    @ObservationIgnored private var observation: SettingsStore.Observation?

    private(set) var rows: [ListRow] = []
    private(set) var isEnabled = false
    private(set) var hasIndex = false
    private(set) var summary = ""
    var selection: String?
    private(set) var hiddenFiles = false
    private(set) var packageContents = false
    /// The two rule fields as typed; written to the settings when the field is left or Return is pressed.
    var folderNamesText = ""
    var patternsText = ""

    init(services: FoldersPageServices) {
        self.services = services
        refresh()
    }

    var canRescan: Bool { hasIndex && isEnabled && !services.store.settings.indexedFolders.isEmpty }
    var canRemove: Bool { selection.map { id in rows.contains { $0.id == id } } ?? false }

    // MARK: Following the index and the settings

    func activate() {
        source = services.indexStatus()
        if relayToken == nil { relayToken = services.relay.listen(to: source) { [weak self] in self?.refresh() } }
        if observation == nil {
            observation = services.store.observe { [weak self] _, _ in self?.refresh() }
        }
        refresh(rules: true)
    }

    func deactivate() {
        // A rule being typed when the window closes or the page changes is kept.
        commitFolderNames()
        commitPatterns()
        if let relayToken { services.relay.stop(relayToken) }
        relayToken = nil
        observation?.cancel()
        observation = nil
        source = nil
    }

    func refresh(rules: Bool = false) {
        let settings = services.store.settings
        let live = source ?? services.indexStatus()
        hasIndex = live != nil
        isEnabled = live?.isEnabled ?? false
        let status = live?.indexFolders
        rows = IndexPaneModel.rows(folders: settings.indexedFolders, status: status, enabled: isEnabled,
                                   now: services.clock.now(), locale: services.locale)
        summary = IndexPaneModel.summary(folders: settings.indexedFolders, status: status, enabled: isEnabled,
                                         locale: services.locale)
        if let s = selection, !rows.contains(where: { $0.id == s }) { selection = nil }
        hiddenFiles = settings.exclusions.hiddenFiles
        packageContents = settings.exclusions.packageContents
        if rules || folderNamesText.isEmpty && patternsText.isEmpty {
            folderNamesText = IndexPaneModel.joinList(settings.exclusions.folderNames)
            patternsText = IndexPaneModel.joinList(settings.exclusions.patterns)
        }
    }

    // MARK: Changes

    /// Turning file search on is when the index first reads the folders, and so when macOS may ask.
    func setFileSearch(_ on: Bool) {
        (source ?? services.indexStatus())?.setEnabled(on)
        refresh()
    }

    func addFolders() {
        services.chooser.chooseFolders(attachedTo: services.window()) { [weak self] urls in
            guard let self, !urls.isEmpty else { return }
            self.add(paths: urls.map(\.path))
        }
    }

    func add(paths: [String]) {
        let home = services.home
        let before = services.store.settings.indexedFolders
        let after = IndexPaneModel.adding(paths, to: before, home: home)
        guard after != before else { return }
        services.store.update { $0.indexedFolders = IndexPaneModel.adding(paths, to: $0.indexedFolders, home: home) }
        refresh()
        selection = after.last
    }

    /// Stops reading a folder. Nothing on disk is touched, so there is nothing to confirm.
    func removeSelected() {
        guard let path = selection else { return }
        let folders = services.store.settings.indexedFolders
        guard let index = folders.firstIndex(of: path) else { return }
        services.store.update { $0.indexedFolders.removeAll { $0 == path } }
        refresh()
        let rest = services.store.settings.indexedFolders
        selection = rest.isEmpty ? nil : rest[min(index, rest.count - 1)]
    }

    /// The one-click folders (Pictures, Movies) not listed yet.
    var suggestions: [(index: Int, title: String)] {
        let folders = services.store.settings.indexedFolders
        return IndexPaneModel.suggestions.enumerated().compactMap { i, s in
            IndexPaneModel.adding([s.path], to: folders, home: services.home).count == folders.count ? nil : (i, s.title)
        }
    }

    func addSuggestion(_ index: Int) {
        guard IndexPaneModel.suggestions.indices.contains(index) else { return }
        add(paths: [IndexPaneModel.expand(IndexPaneModel.suggestions[index].path, home: services.home)])
    }

    /// Up and down arrows in the list.
    func moveSelection(by step: Int) { selection = movedSelection(selection, by: step, in: rows.map(\.id)) }

    func rescan() {
        (source ?? services.indexStatus())?.rescan()
        refresh()
    }

    func openPrivacySettings() { services.openURL(IndexPaneModel.filesAndFoldersURL) }

    func setHiddenFiles(_ on: Bool) { services.store.update { $0.exclusions.hiddenFiles = on } }
    func setPackageContents(_ on: Bool) { services.store.update { $0.exclusions.packageContents = on } }

    func commitFolderNames() {
        let names = IndexPaneModel.parseList(folderNamesText)
        if names != services.store.settings.exclusions.folderNames { services.store.update { $0.exclusions.folderNames = names } }
        folderNamesText = IndexPaneModel.joinList(names)
    }

    func commitPatterns() {
        let patterns = IndexPaneModel.parseList(patternsText)
        if patterns != services.store.settings.exclusions.patterns { services.store.update { $0.exclusions.patterns = patterns } }
        patternsText = IndexPaneModel.joinList(patterns)
    }
}

struct FoldersPageView: View {
    @Bindable var model: FoldersPageModel
    private enum Field { case names, patterns }
    @FocusState private var focus: Field?

    var body: some View {
        SwiftUI.Form {
            Section {
                Toggle(IndexPaneModel.enableTitle, isOn: Binding(get: { model.isEnabled }, set: { model.setFileSearch($0) }))
                    .settingsSwitch()
                    .disabled(!model.hasIndex)
            } footer: {
                FooterText(model.summary)
            }

            Section {
                if model.rows.isEmpty {
                    Text(FoldersPageModel.emptyListText)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                }
                ForEach(model.rows, id: \.id) { row in
                    SelectableRow(isSelected: model.selection == row.id, select: { model.selection = row.id }) {
                        FolderRowView(row: row, isSelected: model.selection == row.id)
                    }
                    .help(row.toolTip ?? "")
                }
                PlusMinusBar(addHelp: "Add Folder…", removeHelp: "Remove Folder", canRemove: model.canRemove,
                             add: { model.addFolders() }, remove: { model.removeSelected() }) {
                    Button("Rescan Now") { model.rescan() }
                        .buttonStyle(.automatic)
                        .disabled(!model.canRescan)
                }
            } header: {
                Text("Folders")
            } footer: {
                if !model.suggestions.isEmpty {
                    HStack(spacing: 8) {
                        Text("Suggestions").font(.footnote).foregroundStyle(.secondary)
                        ForEach(model.suggestions, id: \.index) { s in
                            Button("Add \(s.title)") { model.addSuggestion(s.index) }.controlSize(.small)
                        }
                    }
                }
            }

            Section {
                LabeledContent {
                    Button(IndexPaneModel.openPrivacyTitle) { model.openPrivacySettings() }
                } label: {
                    RowLabel(title: FoldersPageModel.accessTitle, detail: FoldersPageModel.accessDetail)
                }
                .help(IndexPaneModel.permissionNote)
            }

            Section {
                // Checkboxes: several things picked from a list (DESIGN 6.4).
                Toggle("Hidden files and folders", isOn: Binding(get: { model.hiddenFiles }, set: { model.setHiddenFiles($0) }))
                    .toggleStyle(.checkbox)
                Toggle("Contents of apps and other packages",
                       isOn: Binding(get: { model.packageContents }, set: { model.setPackageContents($0) }))
                    .toggleStyle(.checkbox)
                LabeledContent("Folders named") {
                    TextField("Folders named", text: $model.folderNamesText, prompt: Text("node_modules, .git"), axis: .vertical)
                        .labelsHidden()
                        .lineLimit(1...3)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(width: 300)
                        .focused($focus, equals: .names)
                        .onSubmit { model.commitFolderNames() }
                }
                LabeledContent("Names matching") {
                    TextField("Names matching", text: $model.patternsText, prompt: Text("*.log, Archive/**/old-*"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(width: 300)
                        .focused($focus, equals: .patterns)
                        .onSubmit { model.commitPatterns() }
                }
            } header: {
                Text("Exclude")
            } footer: {
                FooterText(FoldersPageModel.exclusionsFooter)
            }
        }
        .formStyle(.grouped)
        .focusable()
        .focusEffectDisabled()
        // The list from the keyboard, while no rule field is being typed in.
        .onKeyPress(.upArrow) { focus == nil ? { model.moveSelection(by: -1); return .handled }() : .ignored }
        .onKeyPress(.downArrow) { focus == nil ? { model.moveSelection(by: 1); return .handled }() : .ignored }
        .onKeyPress(.delete) { focus == nil && model.canRemove ? { model.removeSelected(); return .handled }() : .ignored }
        .onChange(of: focus) { old, _ in
            // Leaving a rule field saves it, as Return does.
            if old == .names { model.commitFolderNames() }
            if old == .patterns { model.commitPatterns() }
        }
    }
}

struct FolderRowView: View {
    var row: ListRow
    var isSelected: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSImage(named: NSImage.folderName) ?? NSImage())
                .resizable()
                .frame(width: 18, height: 18)
            Text(row.title)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if !row.detail.isEmpty {
                Text(row.detail)
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            if let badge = row.badge { StateBadge(badge: badge).layoutPriority(1) }
        }
    }
}
