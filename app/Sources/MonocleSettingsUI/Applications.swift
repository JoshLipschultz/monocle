import AppKit
import MonocleCore
import UniformTypeIdentifiers

/// An application as a settings page shows it.
struct ApplicationInfo: Equatable {
    var name: String
    /// nil for a bundle without an identifier (it cannot go into a list kept by identifier).
    var bundleID: String?
    var path: String
    var icon: NSImage?
}

/// What the module pages ask about applications: which one an identifier or a path names, and
/// an open panel to choose from. The real one (`WorkspaceApplicationCatalog`) is constructed in
/// `SettingsUIModule.register` and nowhere else; pages drawn in tests get `NoApplications` or a fake.
@MainActor
protocol ApplicationCatalog: AnyObject {
    func application(bundleID: String) -> ApplicationInfo?
    func application(path: String) -> ApplicationInfo?
    /// Calls `completion` with the chosen applications, or with none when the user cancels.
    func chooseApplications(attachedTo window: NSWindow?, allowsMultiple: Bool,
                            completion: @escaping @MainActor ([ApplicationInfo]) -> Void)
}

/// Knows no application and chooses none: identifiers and paths are shown as they are written.
@MainActor
final class NoApplications: ApplicationCatalog {
    func application(bundleID: String) -> ApplicationInfo? { nil }
    func application(path: String) -> ApplicationInfo? { nil }
    func chooseApplications(attachedTo window: NSWindow?, allowsMultiple: Bool,
                            completion: @escaping @MainActor ([ApplicationInfo]) -> Void) { completion([]) }
}

/// The applications installed on this Mac, through NSWorkspace, and an open panel on the
/// Applications folder. Never constructed in a test.
@MainActor
final class WorkspaceApplicationCatalog: ApplicationCatalog {
    func application(bundleID: String) -> ApplicationInfo? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return describe(url, knownID: bundleID)
    }

    func application(path: String) -> ApplicationInfo? {
        let expanded = (path as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: expanded) else { return nil }
        return describe(URL(fileURLWithPath: expanded), knownID: nil)
    }

    private func describe(_ url: URL, knownID: String?) -> ApplicationInfo {
        var name = FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") { name.removeLast(4) }
        return ApplicationInfo(name: name, bundleID: knownID ?? Bundle(url: url)?.bundleIdentifier, path: url.path,
                               icon: NSWorkspace.shared.icon(forFile: url.path))
    }

    func chooseApplications(attachedTo window: NSWindow?, allowsMultiple: Bool,
                            completion: @escaping @MainActor ([ApplicationInfo]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = allowsMultiple
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = allowsMultiple ? "Add" : "Choose"
        panel.message = allowsMultiple ? "Choose one or more applications." : "Choose an application."
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            let urls = response == .OK ? panel.urls : []
            MainActor.assumeIsolated { completion(urls.compactMap { self?.describe($0, knownID: nil) }) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
    }
}

/// Asks before a settings button that deletes or resets something acts (`SettingsField.confirmation`).
@MainActor
protocol SettingsConfirmer: AnyObject {
    func confirm(_ confirmation: SettingsConfirmation, attachedTo window: NSWindow?, completion: @escaping @MainActor (Bool) -> Void)
}

/// Answers no. For a page that is drawn without a window (tests, pictures): a button that
/// must ask first does nothing when nobody can be asked, as in the launcher.
@MainActor
final class RefusingConfirmer: SettingsConfirmer {
    func confirm(_ confirmation: SettingsConfirmation, attachedTo window: NSWindow?, completion: @escaping @MainActor (Bool) -> Void) {
        completion(false)
    }
}

/// The alert, as a sheet on the settings window: the question, what is lost, the button that
/// goes ahead (first, so Return presses it) and Cancel (Escape). Critical when the field says
/// that what goes cannot be got back. Never constructed in a test.
@MainActor
final class AlertConfirmer: SettingsConfirmer {
    func confirm(_ confirmation: SettingsConfirmation, attachedTo window: NSWindow?, completion: @escaping @MainActor (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = confirmation.losesData ? .critical : .warning
        alert.messageText = confirmation.message
        alert.informativeText = confirmation.detail
        alert.addButton(withTitle: confirmation.button)
        alert.addButton(withTitle: "Cancel")
        if let window {
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated { completion(response == .alertFirstButtonReturn) }
            }
        } else {
            completion(alert.runModal() == .alertFirstButtonReturn)
        }
    }
}

/// What a module page needs from outside the page itself.
@MainActor
struct ModuleFieldServices {
    var applications: any ApplicationCatalog
    var confirmer: any SettingsConfirmer

    /// Touches nothing on the machine: no application is looked up, nothing can be chosen, and a
    /// button that asks first is refused. What tests and off-screen pictures get by default.
    static var inert: ModuleFieldServices { ModuleFieldServices(applications: NoApplications(), confirmer: RefusingConfirmer()) }
}

/// The pure parts of the two application controls.
enum ApplicationFields {
    static let notInstalledToolTip = "This app is not installed on this Mac. It stays on the list in case it is installed later."

    /// The names of the apps Monocle's own lists ship with (the password managers the clipboard
    /// history skips), for when they are not installed: a fresh list reads as names, not as
    /// reverse-DNS strings. Compared without case.
    static let knownNames: [String: String] = [
        "com.1password.1password": "1Password",
        "com.agilebits.onepassword7": "1Password 7",
        "com.apple.passwords": "Passwords",
        "com.apple.keychainaccess": "Keychain Access",
        "com.bitwarden.desktop": "Bitwarden",
        "org.keepassxc.keepassxc": "KeePassXC",
        "com.lastpass.lastpass": "LastPass",
        "com.dashlane.dashlanephonefinal": "Dashlane",
        "in.sinew.enpass-desktop": "Enpass",
    ]

    /// What a row for an app that is not installed says under its name.
    static let notInstalled = "Not installed"

    /// One row per identifier: the application's name and icon when it is installed; when it is
    /// not, its name if Monocle knows it, else the identifier itself, whole (it is all there is
    /// to recognise the app by), with an outlined icon, "Not installed" beside it, and the
    /// identifier and a sentence in the tooltip.
    @MainActor
    static func rows(bundleIDs: [String], catalog: any ApplicationCatalog) -> [ListRow] {
        bundleIDs.map { id in
            guard let app = catalog.application(bundleID: id) else {
                let name = knownNames[id.lowercased()] ?? id
                return ListRow(id: id, symbol: "app.dashed", title: name, detail: notInstalled,
                               toolTip: "\(id). \(notInstalledToolTip)")
            }
            return ListRow(id: id, symbol: "app", image: app.icon, title: app.name, toolTip: id)
        }
    }

    /// `ids` plus the identifiers of `added`, each once (compared without case), in order.
    static func adding(_ added: [ApplicationInfo], to ids: [String]) -> [String] {
        var out = ids
        var seen = Set(ids.map { $0.lowercased() })
        for app in added {
            guard let id = app.bundleID, !id.isEmpty, seen.insert(id.lowercased()).inserted else { continue }
            out.append(id)
        }
        return out
    }
}

/// A list of applications with plus and minus under it, as on the Index tab and in System
/// Settings' own lists. The value is the bundle identifiers, in order.
@MainActor
final class ApplicationListEditor: NSView {
    static let listHeight: CGFloat = 124

    private let catalog: any ApplicationCatalog
    private(set) var bundleIDs: [String]
    let list = SimpleListView()
    let addRemove = NSSegmentedControl(images: [], trackingMode: .momentary, target: nil, action: nil)
    private var trampoline: ActionTrampoline?
    var onChange: (([String]) -> Void)?

    init(bundleIDs: [String], catalog: any ApplicationCatalog, width: CGFloat) {
        self.bundleIDs = bundleIDs
        self.catalog = catalog
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        list.emptyText = "No apps. Click + to add one."
        list.onSelectionChange = { [weak self] _ in self?.refreshButtons() }
        list.onDelete = { [weak self] id in self?.remove(id) }
        list.wantsLayer = true
        list.layer?.borderWidth = 1
        list.layer?.cornerRadius = 6
        addSubview(list)

        addRemove.segmentCount = 2
        addRemove.segmentStyle = .smallSquare
        addRemove.setImage(NSImage(systemSymbolName: "plus", accessibilityDescription: "Add App"), forSegment: 0)
        addRemove.setImage(NSImage(systemSymbolName: "minus", accessibilityDescription: "Remove App"), forSegment: 1)
        addRemove.setWidth(28, forSegment: 0)
        addRemove.setWidth(28, forSegment: 1)
        addRemove.setToolTip("Add an app", forSegment: 0)
        addRemove.setToolTip("Remove the selected app from the list", forSegment: 1)
        addRemove.translatesAutoresizingMaskIntoConstraints = false
        let t = ActionTrampoline { [weak self] control in
            guard let self, let seg = control as? NSSegmentedControl else { return }
            if seg.selectedSegment == 0 { self.choose() } else if let id = self.list.selectedID { self.remove(id) }
        }
        trampoline = t
        addRemove.target = t
        addRemove.action = #selector(ActionTrampoline.fire(_:))
        addSubview(addRemove)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            list.topAnchor.constraint(equalTo: topAnchor), list.leadingAnchor.constraint(equalTo: leadingAnchor),
            list.trailingAnchor.constraint(equalTo: trailingAnchor),
            list.heightAnchor.constraint(equalToConstant: ApplicationListEditor.listHeight),
            addRemove.topAnchor.constraint(equalTo: list.bottomAnchor, constant: 6),
            addRemove.leadingAnchor.constraint(equalTo: leadingAnchor),
            addRemove.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        reload(selecting: nil)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { list.layer?.borderColor = NSColor.separatorColor.cgColor }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        effectiveAppearance.performAsCurrentDrawingAppearance { list.layer?.borderColor = NSColor.separatorColor.cgColor }
    }

    private func reload(selecting id: String?) {
        list.setRows(ApplicationFields.rows(bundleIDs: bundleIDs, catalog: catalog), selecting: id)
        refreshButtons()
    }

    private func refreshButtons() { addRemove.setEnabled(list.selectedID != nil, forSegment: 1) }

    /// Shows what the module holds now (another window, a hand edit), keeping the selection.
    func setBundleIDs(_ ids: [String]) {
        guard ids != bundleIDs else { return }
        bundleIDs = ids
        reload(selecting: list.selectedID)
    }

    func choose() {
        catalog.chooseApplications(attachedTo: window, allowsMultiple: true) { [weak self] apps in self?.add(apps) }
    }

    func add(_ apps: [ApplicationInfo]) {
        let new = ApplicationFields.adding(apps, to: bundleIDs)
        guard new != bundleIDs else { return }
        bundleIDs = new
        reload(selecting: new.last)
        onChange?(new)
    }

    /// Takes an app off the list. Nothing is done to the app itself, so there is nothing to confirm.
    func remove(_ id: String) {
        guard let index = bundleIDs.firstIndex(of: id) else { return }
        bundleIDs.remove(at: index)
        reload(selecting: bundleIDs.isEmpty ? nil : bundleIDs[min(index, bundleIDs.count - 1)])
        onChange?(bundleIDs)
    }
}

/// One application: its icon and name, a Choose… button, and Use Default once another one is set.
@MainActor
final class ApplicationPicker: NSView {
    /// How far below the picker's top edge a form label sits to share the line of the name.
    static let labelOffset: CGFloat = 4
    private let catalog: any ApplicationCatalog
    private let placeholder: String
    private(set) var path: String
    let icon = NSImageView()
    let nameLabel = NSTextField(labelWithString: "")
    let chooseButton = NSButton(title: "Choose…", target: nil, action: nil)
    let resetButton = NSButton(title: "Use Default", target: nil, action: nil)
    private var trampolines: [ActionTrampoline] = []
    var onChange: ((String) -> Void)?

    init(path: String, placeholder: String, catalog: any ApplicationCatalog, width: CGFloat) {
        self.path = path
        self.placeholder = placeholder
        self.catalog = catalog
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for (button, handler) in [(chooseButton, { [weak self] in self?.choose() } as () -> Void),
                                  (resetButton, { [weak self] in self?.set(path: "") })] {
            let t = ActionTrampoline { _ in handler() }
            trampolines.append(t)
            button.target = t
            button.action = #selector(ActionTrampoline.fire(_:))
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        let stack = NSStackView(views: [icon, nameLabel, chooseButton, resetButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.setCustomSpacing(6, after: icon)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 20), icon.heightAnchor.constraint(equalToConstant: 20),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            widthAnchor.constraint(lessThanOrEqualToConstant: width),
        ])
        refresh()
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The name shown: the application's, or the last part of a path nothing is installed at,
    /// or the placeholder when none is set.
    var shownName: String { nameLabel.stringValue }

    private func refresh() {
        if path.isEmpty {
            // None chosen: the default application, drawn as itself. A placeholder that is a
            // path names it; never the bare outline of an app next to a word (it read as a checkbox).
            if placeholder.contains("/"), let app = catalog.application(path: placeholder) {
                nameLabel.stringValue = app.name
                icon.image = app.icon ?? NSWorkspace.shared.icon(for: .applicationBundle)
                toolTip = placeholder
            } else {
                var name = (placeholder as NSString).lastPathComponent
                if name.hasSuffix(".app") { name.removeLast(4) }
                nameLabel.stringValue = name.isEmpty ? placeholder : name
                icon.image = NSWorkspace.shared.icon(for: .applicationBundle)
                toolTip = placeholder.contains("/") ? placeholder : nil
            }
            icon.contentTintColor = nil
        } else if let app = catalog.application(path: path) {
            nameLabel.stringValue = app.name
            icon.image = app.icon ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)
            icon.contentTintColor = app.icon == nil ? .secondaryLabelColor : nil
            toolTip = path
        } else {
            var name = (path as NSString).lastPathComponent
            if name.hasSuffix(".app") { name.removeLast(4) }
            nameLabel.stringValue = name.isEmpty ? path : name
            icon.image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
            icon.contentTintColor = .secondaryLabelColor
            toolTip = path
        }
        resetButton.isHidden = path.isEmpty
    }

    func setPath(_ new: String) {
        guard new != path else { return }
        path = new
        refresh()
    }

    func choose() {
        catalog.chooseApplications(attachedTo: window, allowsMultiple: false) { [weak self] apps in
            if let app = apps.first { self?.set(path: app.path) }
        }
    }

    func set(path new: String) {
        guard new != path else { return }
        path = new
        refresh()
        onChange?(new)
    }
}
