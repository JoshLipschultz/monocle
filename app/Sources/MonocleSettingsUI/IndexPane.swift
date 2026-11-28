import AppKit
import Observation
import SwiftUI
import MonocleCore

/// Asks the user for folders to index. The real one runs an open panel; tests pass a fake.
@MainActor
protocol FolderChooser: AnyObject {
    /// Calls `completion` with the chosen folders, or with an empty list when the user cancels.
    func chooseFolders(attachedTo window: NSWindow?, completion: @escaping @MainActor ([URL]) -> Void)
    /// The same for a folder to leave out of the index (SPEC 22): the panel opens in
    /// `directory` (the first indexed folder) and says what the choice is for.
    func chooseFoldersToExclude(attachedTo window: NSWindow?, startingIn directory: URL?,
                                completion: @escaping @MainActor ([URL]) -> Void)
}

@MainActor
final class OpenPanelFolderChooser: FolderChooser {
    func chooseFolders(attachedTo window: NSWindow?, completion: @escaping @MainActor ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = "Add"
        panel.message = "Choose folders for Monocle to index."
        let done: (NSApplication.ModalResponse) -> Void = { response in
            let urls = response == .OK ? panel.urls : []
            MainActor.assumeIsolated { completion(urls) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
    }

    func chooseFoldersToExclude(attachedTo window: NSWindow?, startingIn directory: URL?,
                                completion: @escaping @MainActor ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.directoryURL = directory
        panel.prompt = "Exclude"
        panel.message = "Choose folders for Monocle to leave out of search, with everything in them."
        let done: (NSApplication.ModalResponse) -> Void = { response in
            let urls = response == .OK ? panel.urls : []
            MainActor.assumeIsolated { completion(urls) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
    }
}

/// The pure parts of the Index tab: how folders are written, joined and described.
enum IndexPaneModel {
    /// Folders offered with one click when they are not indexed yet (SPEC 4).
    static let suggestions: [(title: String, path: String)] = [("Pictures", "~/Pictures"), ("Movies", "~/Movies")]

    /// A folder as it is written in the settings: "~" for the home folder.
    static func abbreviate(_ path: String, home: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        if p == home { return "~" }
        if !home.isEmpty, p.hasPrefix(home + "/") { return "~" + p.dropFirst(home.count) }
        return p
    }

    static func expand(_ path: String, home: String) -> String {
        path == "~" ? home : path.hasPrefix("~/") ? home + path.dropFirst(1) : path
    }

    /// `folders` plus `added`, skipping any that are already there under either spelling.
    static func adding(_ added: [String], to folders: [String], home: String) -> [String] {
        var out = folders
        var seen = Set(folders.map { expand($0, home: home) })
        for path in added {
            let short = abbreviate(path, home: home)
            if seen.insert(expand(short, home: home)).inserted { out.append(short) }
        }
        return out
    }

    /// "node_modules, .git" to a list: comma or newline separated, trimmed, no blanks, no repeats.
    static func parseList(_ text: String) -> [String] {
        var out: [String] = []
        for part in text.split(whereSeparator: { $0 == "," || $0.isNewline }) {
            let t = part.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty && !out.contains(t) { out.append(t) }
        }
        return out
    }

    static func joinList(_ items: [String]) -> String { items.joined(separator: ", ") }

    static func count(_ n: Int, locale: Locale) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = locale
        return (f.string(from: NSNumber(value: n)) ?? "\(n)") + (n == 1 ? " item" : " items")
    }

    /// "just now", "5 minutes ago", "yesterday", then the date.
    static func ago(_ date: Date, now: Date, locale: Locale) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "just now" }
        if s < 3600 { let m = Int(s / 60); return "\(m) minute\(m == 1 ? "" : "s") ago" }
        if s < 86_400 { let h = Int(s / 3600); return "\(h) hour\(h == 1 ? "" : "s") ago" }
        if s < 172_800 { return "yesterday" }
        let f = DateFormatter()
        f.locale = locale
        f.dateStyle = .medium
        f.timeStyle = .none
        return "on " + f.string(from: date)
    }

    static let excludedBadge = "Excluded"
    static let excludedRootToolTip = "This folder is also under Excluded Folders, so Monocle does not read it. Exclusion wins: remove it there to search it again."
    static let deniedToolTip = "macOS did not let Monocle read this folder. Allow it under System Settings > Privacy & Security > Files & Folders, then click Rescan Now."

    /// The Files & Folders list of Privacy & Security, as SettingsPanesKit's catalogue spells it
    /// (pane `com.apple.settings.PrivacySecurity.extension`, anchor `Privacy_FilesAndFolders`).
    /// Only ever handed to the presenter's URL hook.
    static let filesAndFoldersURL = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders")!
    static let openPrivacyTitle = "Open Privacy & Security"

    /// Always shown under the list: why a prompt appears, and where to change the answer.
    static let permissionNote = "macOS asks before Monocle may read some folders, such as Desktop, Documents and Downloads: once for each folder, the first time it is scanned. If you chose Don’t Allow, turn the folder on for Monocle in System Settings > Privacy & Security > Files & Folders, then click Rescan Now."

    /// The switch at the top of the tab, and of the first-run step.
    static let enableTitle = "Find files and folders by name"
    static let offMessage = "File search is off. Monocle reads none of these folders, and macOS has not been asked for access to them."

    /// The badge for a folder's problem, in the style of the other badges ("Scanning", "No Access").
    static func badgeText(forProblem problem: String) -> String {
        switch problem {
        case "Folder not found": return "Not Found"
        case "Scan incomplete", "Not scanned to the end": return "Incomplete"
        case "Could not be read": return "Unreadable"
        case "Listed twice": return "Duplicate"
        case "Not a full path": return "Not a Full Path"
        default: return "Needs Attention"
        }
    }

    /// One list row per folder in the settings, joined with the index status by the path string.
    /// While file search is off the folders are listed as they are: nothing is known about them.
    static func rows(folders: [String], status: [IndexFolderStatus]?, enabled: Bool = true, now: Date, locale: Locale) -> [ListRow] {
        folders.map { path in
            var row = ListRow(id: path, symbol: "folder", title: path)
            guard let status, enabled else { return row }
            guard let s = status.first(where: { $0.path == path }) else {
                row.detail = "Waiting to be scanned"
                return row
            }
            if s.isExcluded {
                // The user's own choice (SPEC 22), not something wrong: a quiet badge.
                row.badge = ListBadge(text: excludedBadge, style: .neutral)
                row.toolTip = excludedRootToolTip
            } else if s.accessDenied {
                row.badge = ListBadge(text: "No Access", style: .warning)
                row.toolTip = deniedToolTip
            } else if let problem = s.problem {
                // The folder is missing, listed twice, or could not be read to the end: the badge
                // says which in a word or two, the tooltip in a sentence; the detail keeps the count.
                row.detail = s.entryCount > 0 ? count(s.entryCount, locale: locale) : ""
                row.badge = ListBadge(text: badgeText(forProblem: problem), style: .warning)
                row.toolTip = problem
            } else if s.isScanning {
                row.detail = s.entryCount > 0 ? count(s.entryCount, locale: locale) : ""
                row.badge = ListBadge(text: "Scanning", style: .progress)
            } else if let last = s.lastScan {
                row.detail = "\(count(s.entryCount, locale: locale)) · scanned \(ago(last, now: now, locale: locale))"
            } else {
                row.detail = count(s.entryCount, locale: locale)
            }
            return row
        }
    }

    /// The tab is only offered when a module publishes an index; this is for one that went away.
    static let noIndexMessage = "File search is not running. Folders and rules set here are still saved."

    /// The line under the list.
    static func summary(folders: [String], status: [IndexFolderStatus]?, enabled: Bool = true, locale: Locale) -> String {
        guard let status else { return noIndexMessage }
        guard enabled else { return offMessage }
        let known = status.filter { folders.contains($0.path) }
        let denied = known.filter(\.accessDenied).count
        let total = known.filter { !$0.accessDenied && !$0.isExcluded }.reduce(0) { $0 + $1.entryCount }
        // An excluded folder (SPEC 22) is not read, so it is not one of the folders searched.
        let excluded = Set(known.filter(\.isExcluded).map(\.path))
        let read = folders.filter { !excluded.contains($0) }.count
        var parts: [String] = []
        if folders.isEmpty {
            parts.append("No folders are listed, so no files are found. Applications are always found.")
        } else {
            parts.append("\(count(total, locale: locale)) in \(read) folder\(read == 1 ? "" : "s").")
        }
        if denied > 0 {
            parts.append("macOS has not allowed access to \(denied) folder\(denied == 1 ? "" : "s").")
        }
        return parts.joined(separator: " ")
    }

    // MARK: The first launch

    struct StandardFolder: Equatable {
        var title: String
        var path: String
        /// Ticked when the user has not chosen yet (SPEC 4).
        var isDefault: Bool
    }

    /// The folders offered on the first launch, in the order they are written to the settings.
    static let standardFolders = [
        StandardFolder(title: "Desktop", path: "~/Desktop", isDefault: true),
        StandardFolder(title: "Documents", path: "~/Documents", isDefault: true),
        StandardFolder(title: "Downloads", path: "~/Downloads", isDefault: true),
        StandardFolder(title: "Pictures", path: "~/Pictures", isDefault: false),
        StandardFolder(title: "Movies", path: "~/Movies", isDefault: false),
    ]

    /// Which standard folders start ticked: the ones already in the settings, or the defaults
    /// when the settings name none of them.
    static func initialTicks(folders: [String], home: String) -> [Bool] {
        let have = Set(folders.map { expand($0, home: home) })
        let ticks = standardFolders.map { have.contains(expand($0.path, home: home)) }
        return ticks.contains(true) ? ticks : standardFolders.map(\.isDefault)
    }

    /// The folders Done writes when file search is turned on: the ticked standard folders, then
    /// any other folder that was already listed (a hand-edited settings file keeps its own).
    /// With file search left off the list is not touched: the switch is what says "off".
    static func chosenFolders(enabled: Bool, ticks: [Bool], existing: [String], home: String) -> [String] {
        guard enabled else { return existing }
        let standard = Set(standardFolders.map { expand($0.path, home: home) })
        let ticked = zip(standardFolders, ticks).filter(\.1).map(\.0.path)
        return ticked + existing.filter { !standard.contains(expand($0, home: home)) }
    }
}

/// The File Search tab's state: the index's switch and one line about what is found. The
/// folders, their state and the rules are on the Folders page of the Index & Keywords window
/// (SPEC 16, 18), which Manage Folders… opens.
@MainActor
@Observable
final class FileSearchTabModel {
    struct Services {
        var store: SettingsStore
        /// Looked up each time the tab is shown: the index may register after this module.
        var indexStatus: () -> (any IndexStatusSource)?
        var relay: IndexChangeRelay
        var locale: Locale
        /// Opens the Folders page of the Index & Keywords window.
        var manageFolders: () -> Void

        init(store: SettingsStore, indexStatus: @escaping () -> (any IndexStatusSource)?, relay: IndexChangeRelay,
             locale: Locale, manageFolders: @escaping () -> Void) {
            self.store = store
            self.indexStatus = indexStatus
            self.relay = relay
            self.locale = locale
            self.manageFolders = manageFolders
        }
    }

    @ObservationIgnored let services: Services
    @ObservationIgnored private var source: (any IndexStatusSource)?
    @ObservationIgnored private var relayToken: Int?
    @ObservationIgnored private var observation: SettingsStore.Observation?

    private(set) var isEnabled = false
    private(set) var hasIndex = false
    private(set) var summary = ""
    private(set) var folderCount = 0

    init(services: Services) {
        self.services = services
        refresh()
    }

    /// Starts following the index (through the relay, which the Folders page shares) and the store.
    func activate() {
        source = services.indexStatus()
        if relayToken == nil { relayToken = services.relay.listen(to: source) { [weak self] in self?.refresh() } }
        if observation == nil {
            observation = services.store.observe { [weak self] _, _ in self?.refresh() }
        }
        refresh()
    }

    func deactivate() {
        if let relayToken { services.relay.stop(relayToken) }
        relayToken = nil
        source = nil
        observation?.cancel()
        observation = nil
    }

    func refresh() {
        let live = source ?? services.indexStatus()
        isEnabled = live?.isEnabled ?? false
        hasIndex = live != nil
        let folders = services.store.settings.indexedFolders
        folderCount = folders.count
        summary = IndexPaneModel.summary(folders: folders, status: live?.indexFolders, enabled: isEnabled, locale: services.locale)
    }

    /// The switch. Turning it on is when the index first reads the folders, and so when macOS
    /// may ask about them.
    func setFileSearch(_ on: Bool) {
        (source ?? services.indexStatus())?.setEnabled(on)
        refresh()
    }

    func manageFolders() { services.manageFolders() }
}

struct FileSearchTabView: View {
    var model: FileSearchTabModel

    var body: some View {
        Form {
            Section {
                Toggle(IndexPaneModel.enableTitle, isOn: Binding(get: { model.isEnabled }, set: { model.setFileSearch($0) }))
                    .settingsSwitch()
                    .disabled(!model.hasIndex)
            } footer: {
                NoteText(text: model.summary)
            }
            Section {
                LabeledContent {
                    Button(IndexPaneViewController.manageTitle) { model.manageFolders() }
                } label: {
                    RowLabel(title: "Folders and exclusions", detail: IndexPaneViewController.manageDetail(folders: model.folderCount))
                }
            } footer: {
                NoteText(text: IndexPaneViewController.manageNote)
            }
        }
        .paneForm(width: PaneMetrics.formWidth)
    }
}

/// The File Search tab of Settings.
@MainActor
final class IndexPaneViewController: PaneHostingController<FileSearchTabView> {
    typealias Services = FileSearchTabModel.Services
    /// The tab's name: what it is about (which folders are searched), not how (an index).
    static let tabTitle = "File Search"
    static let manageTitle = "Manage Folders…"
    static let manageNote = "Index & Keywords also opens from the launcher with ⌥⌘I."

    static func manageDetail(folders n: Int) -> String {
        n == 0 ? "No folders chosen" : "\(n) folder\(n == 1 ? "" : "s") chosen"
    }

    let model: FileSearchTabModel

    init(services: Services) {
        let model = FileSearchTabModel(services: services)
        self.model = model
        super.init(rootView: FileSearchTabView(model: model), title: IndexPaneViewController.tabTitle)
        onAppear = { [weak model] in model?.activate() }
        onDisappear = { [weak model] in model?.deactivate() }
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("not used") }

    func activate() { model.activate() }
    func deactivate() { model.deactivate() }
}
