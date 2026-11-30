import AppKit
import MonocleCore
import MonocleUI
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
    /// The app's shortcuts, paused while a `.hotkey` field records. nil (tests): nothing to pause.
    var hotkey: @MainActor () -> (any HotkeyStatusSource)? = { nil }
    /// A key's name on the current layout, for a `.hotkey` field.
    var keyName: @MainActor (Int) -> String = { KeyNames.currentLayout($0) }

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
