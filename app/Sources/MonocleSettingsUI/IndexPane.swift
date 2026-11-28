import AppKit
import MonocleCore

/// Asks the user for folders to index. The real one runs an open panel; tests pass a fake.
@MainActor
protocol FolderChooser: AnyObject {
    /// Calls `completion` with the chosen folders, or with an empty list when the user cancels.
    func chooseFolders(attachedTo window: NSWindow?, completion: @escaping @MainActor ([URL]) -> Void)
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

    static let deniedToolTip = "macOS did not let Monocle read this folder. Allow it under System Settings > Privacy & Security > Files & Folders, then click Rescan Now."

    /// The Files & Folders list of Privacy & Security, as SettingsPanesKit's catalogue spells it
    /// (pane `com.apple.settings.PrivacySecurity.extension`, anchor `Privacy_FilesAndFolders`).
    /// Only ever handed to the presenter's URL hook.
    static let filesAndFoldersURL = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders")!
    static let openPrivacyTitle = "Open Files & Folders Settings…"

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
        default: return "Problem"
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
            if s.accessDenied {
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
        let total = known.filter { !$0.accessDenied }.reduce(0) { $0 + $1.entryCount }
        var parts: [String] = []
        if folders.isEmpty {
            parts.append("No folders are listed, so no files are found. Applications are always found.")
        } else {
            parts.append("\(count(total, locale: locale)) in \(folders.count) folder\(folders.count == 1 ? "" : "s").")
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

/// The Index tab: which folders are crawled, what each holds, what is left out.
/// It reads `IndexStatusSource` when there is one and still works without it
/// (the folders and rules are settings; only counts and Rescan need the index).
@MainActor
final class IndexPaneViewController: NSViewController {
    /// The tab's name: what it is about (which folders are searched), not how (an index).
    static let tabTitle = "File Search"

    struct Services {
        var store: SettingsStore
        /// Looked up each time the tab is shown: the index may register after this module.
        var indexStatus: () -> (any IndexStatusSource)?
        var chooser: any FolderChooser
        /// The presenter's hook for opening System Settings. Nothing here opens a URL itself.
        var openURL: (URL) -> Void
        var clock: any MonocleClock
        var home: String
        var locale: Locale
    }

    private let services: Services
    private var source: (any IndexStatusSource)?
    private var observation: SettingsStore.Observation?
    private let form = Form()

    static let listSize = NSSize(width: PaneMetrics.controlColumn, height: 132)

    let enableCheckbox = NSButton(checkboxWithTitle: IndexPaneModel.enableTitle, target: nil, action: nil)
    let folderList = SimpleListView()
    let addRemove = NSSegmentedControl(images: [], trackingMode: .momentary, target: nil, action: nil)
    let rescanButton = NSButton(title: "Rescan Now", target: nil, action: nil)
    let summaryLabel = Form.note("", width: PaneMetrics.controlColumn)
    let permissionLabel = Form.note(IndexPaneModel.permissionNote, width: PaneMetrics.controlColumn)
    let privacyButton = NSButton(title: IndexPaneModel.openPrivacyTitle, target: nil, action: nil)
    let suggestionRow = NSStackView()
    private(set) var suggestionButtons: [NSButton] = []
    let hiddenCheckbox = NSButton(checkboxWithTitle: "Hidden files and folders", target: nil, action: nil)
    let packagesCheckbox = NSButton(checkboxWithTitle: "Contents of apps and other packages", target: nil, action: nil)
    let folderNamesField = NSTextField(string: "")
    let patternsField = NSTextField(string: "")

    init(services: Services) {
        self.services = services
        super.init(nibName: nil, bundle: nil)
        title = IndexPaneViewController.tabTitle
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    var formLabels: [NSTextField] { form.labels }

    override func loadView() {
        let root = makePaneRoot(height: 520)
        let width = PaneMetrics.controlColumn

        // The master switch: nothing below is read while it is off.
        form.onAction(enableCheckbox) { [weak self] c in self?.setFileSearch((c as? NSButton)?.state == .on) }
        form.row("File search", enableCheckbox)

        // Folders
        folderList.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            folderList.widthAnchor.constraint(equalToConstant: IndexPaneViewController.listSize.width),
            folderList.heightAnchor.constraint(equalToConstant: IndexPaneViewController.listSize.height),
        ])
        folderList.emptyText = "No folders. Click + to add one."
        folderList.onSelectionChange = { [weak self] _ in self?.refreshButtons() }
        folderList.onDelete = { [weak self] id in self?.remove(id) }
        form.row("Folders", folderList, top: true, labelOffset: 8)

        addRemove.segmentCount = 2
        addRemove.segmentStyle = .smallSquare
        addRemove.setImage(NSImage(systemSymbolName: "plus", accessibilityDescription: "Add Folder"), forSegment: 0)
        addRemove.setImage(NSImage(systemSymbolName: "minus", accessibilityDescription: "Remove Folder"), forSegment: 1)
        addRemove.setWidth(28, forSegment: 0)
        addRemove.setWidth(28, forSegment: 1)
        addRemove.setToolTip("Add a folder", forSegment: 0)
        addRemove.setToolTip("Stop indexing the selected folder", forSegment: 1)
        form.onAction(addRemove) { [weak self] c in
            guard let self, let seg = c as? NSSegmentedControl else { return }
            if seg.selectedSegment == 0 { self.addFolders() } else if let id = self.folderList.selectedID { self.remove(id) }
        }
        form.onAction(rescanButton) { [weak self] _ in self?.rescan() }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [addRemove, spacer, rescanButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.translatesAutoresizingMaskIntoConstraints = false
        buttons.widthAnchor.constraint(equalToConstant: width).isActive = true
        let buttonRow = form.grid.addRow(with: [NSGridCell.emptyContentView, buttons])
        buttonRow.rowAlignment = .none
        buttonRow.topPadding = -2

        suggestionRow.orientation = .horizontal
        suggestionRow.alignment = .firstBaseline
        suggestionRow.spacing = 6
        let suggestionLabel = NSTextField(labelWithString: "Suggestions:")
        suggestionLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        suggestionLabel.textColor = .secondaryLabelColor
        suggestionRow.addArrangedSubview(suggestionLabel)
        for (i, s) in IndexPaneModel.suggestions.enumerated() {
            let b = NSButton(title: "Add \(s.title)", target: nil, action: nil)
            b.controlSize = .small
            b.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            b.tag = i
            form.onAction(b) { [weak self] c in self?.addSuggestion(c.tag) }
            suggestionButtons.append(b)
            suggestionRow.addArrangedSubview(b)
        }
        let suggestionGridRow = form.grid.addRow(with: [NSGridCell.emptyContentView, suggestionRow])
        suggestionGridRow.rowAlignment = .none

        form.noteRow(summaryLabel)
        form.grid.row(at: form.grid.numberOfRows - 2).bottomPadding = 0

        // Permission: said whether or not a folder was refused, since the prompt comes from macOS unannounced.
        form.noteRow(permissionLabel)
        form.grid.row(at: form.grid.numberOfRows - 2).bottomPadding = 0
        privacyButton.controlSize = .small
        privacyButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        form.onAction(privacyButton) { [weak self] _ in self?.openPrivacySettings() }
        let privacyRow = form.grid.addRow(with: [NSGridCell.emptyContentView, privacyButton])
        privacyRow.rowAlignment = .none
        form.grid.row(at: form.grid.numberOfRows - 2).bottomPadding = -2
        form.separator()

        // Exclusions
        form.onAction(hiddenCheckbox) { [weak self] c in
            self?.services.store.update { $0.exclusions.hiddenFiles = (c as? NSButton)?.state == .on }
        }
        form.onAction(packagesCheckbox) { [weak self] c in
            self?.services.store.update { $0.exclusions.packageContents = (c as? NSButton)?.state == .on }
        }
        form.row("Exclude", hiddenCheckbox)
        let packagesRow = form.row("", packagesCheckbox)
        form.grid.row(at: form.grid.index(of: packagesRow) - 1).bottomPadding = -4

        for field in [folderNamesField, patternsField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.lineBreakMode = .byWordWrapping
            field.usesSingleLineMode = false
        }
        folderNamesField.heightAnchor.constraint(equalToConstant: 56).isActive = true
        folderNamesField.placeholderString = "node_modules, .git"
        patternsField.heightAnchor.constraint(equalToConstant: 22).isActive = true
        patternsField.cell?.wraps = false
        patternsField.cell?.isScrollable = true
        patternsField.placeholderString = "*.log, Archive/**/old-*"
        form.onAction(folderNamesField) { [weak self] c in
            let names = IndexPaneModel.parseList(c.stringValue)
            self?.services.store.update { $0.exclusions.folderNames = names }
            self?.refreshRules()
        }
        form.onAction(patternsField) { [weak self] c in
            let patterns = IndexPaneModel.parseList(c.stringValue)
            self?.services.store.update { $0.exclusions.patterns = patterns }
            self?.refreshRules()
        }
        form.row("Folders named", folderNamesField, top: true)
        form.note("Folders with these names are skipped wherever they are. Separate names with commas.")
        form.row("Names matching", patternsField)
        form.note("Files and folders whose names match are skipped, for example *.log. Separate patterns with commas; a pattern with a slash is matched against the path inside the folder.")

        form.install(in: root)
        view = root
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        activate()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        deactivate()
    }

    /// Starts following the index and the store. The index has one listener slot;
    /// this tab takes it while it is on screen and gives it back in `deactivate`.
    func activate() {
        source = services.indexStatus()
        source?.onChange = { [weak self] in self?.refresh() }
        if observation == nil {
            observation = services.store.observe { [weak self] _, _ in self?.refresh() }
        }
        refresh()
    }

    func deactivate() {
        source?.onChange = nil
        source = nil
        observation?.cancel()
        observation = nil
    }

    // MARK: Showing

    func refresh() {
        guard isViewLoaded else { return }
        let settings = services.store.settings
        let status = source?.indexFolders
        let enabled = source?.isEnabled ?? false
        enableCheckbox.state = enabled ? .on : .off
        enableCheckbox.isEnabled = source != nil
        folderList.setRows(IndexPaneModel.rows(folders: settings.indexedFolders, status: status, enabled: enabled,
                                               now: services.clock.now(), locale: services.locale),
                           selecting: folderList.selectedID)
        summaryLabel.stringValue = IndexPaneModel.summary(folders: settings.indexedFolders, status: status, enabled: enabled,
                                                          locale: services.locale)
        var anySuggestion = false
        for (i, s) in IndexPaneModel.suggestions.enumerated() {
            let present = IndexPaneModel.adding([s.path], to: settings.indexedFolders, home: services.home).count == settings.indexedFolders.count
            suggestionButtons[i].isHidden = present
            anySuggestion = anySuggestion || !present
        }
        suggestionRow.isHidden = !anySuggestion
        hiddenCheckbox.state = settings.exclusions.hiddenFiles ? .on : .off
        packagesCheckbox.state = settings.exclusions.packageContents ? .on : .off
        refreshRules()
        refreshButtons()
        // As tall as the form: the line under the list is one to three lines long.
        let size = NSSize(width: PaneMetrics.width, height: form.fittingHeight())
        if size != preferredContentSize { preferredContentSize = size }
    }

    /// The two rule fields, unless one is being typed in.
    private func refreshRules() {
        let rules = services.store.settings.exclusions
        if folderNamesField.currentEditor() == nil { folderNamesField.stringValue = IndexPaneModel.joinList(rules.folderNames) }
        if patternsField.currentEditor() == nil { patternsField.stringValue = IndexPaneModel.joinList(rules.patterns) }
    }

    private func refreshButtons() {
        addRemove.setEnabled(folderList.selectedID != nil, forSegment: 1)
        rescanButton.isEnabled = source?.isEnabled == true && !services.store.settings.indexedFolders.isEmpty
    }

    // MARK: Changes

    /// The switch. Turning it on is when the index first reads the folders, and so when macOS
    /// may ask about them; the note under the list says so.
    func setFileSearch(_ on: Bool) {
        source?.setEnabled(on)
        refresh()
    }

    func addFolders() {
        services.chooser.chooseFolders(attachedTo: view.window) { [weak self] urls in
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
        folderList.select(after.last, notify: false)
        refreshButtons()
    }

    func addSuggestion(_ index: Int) {
        guard IndexPaneModel.suggestions.indices.contains(index) else { return }
        add(paths: [IndexPaneModel.expand(IndexPaneModel.suggestions[index].path, home: services.home)])
    }

    /// Stops indexing a folder. Nothing on disk is touched, so there is nothing to confirm.
    func remove(_ path: String) {
        let folders = services.store.settings.indexedFolders
        guard let index = folders.firstIndex(of: path) else { return }
        services.store.update { $0.indexedFolders.removeAll { $0 == path } }
        refresh()
        let rest = services.store.settings.indexedFolders
        folderList.select(rest.isEmpty ? nil : rest[min(index, rest.count - 1)], notify: false)
        refreshButtons()
    }

    /// Asks the presenter to show Privacy & Security > Files & Folders.
    func openPrivacySettings() {
        services.openURL(IndexPaneModel.filesAndFoldersURL)
    }

    func rescan() {
        source?.rescan()
        refresh()
    }
}
