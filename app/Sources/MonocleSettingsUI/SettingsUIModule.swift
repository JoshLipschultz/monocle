import AppKit
import MonocleUI
import MonocleCore

/// The settings window (SPEC 4, 14, 18): classic toolbar tabs, each a SwiftUI `Form` in the
/// grouped style hosted in AppKit, native controls, every change applied at once, no Save
/// button. The window takes each tab's size and remembers the tab shown last.
///
/// `register` only installs a `SettingsPresenter`; the windows are built the first time they are
/// asked for (the status menu's "Settings…", Command-comma in the panel, Option-Command-I), and
/// that is also when the services are looked up:
/// - **General**: the shortcut recorder (it calls `HotkeyStatusSource.suspend()` while it listens
///   and `resume()` when it stops, and writes `settings.hotkey`), open at login, the theme as a
///   grid of thumbnails drawn by the launcher's own view, the panel material for the System
///   themes, visible rows, the ⌘-number hints, and Instant Send's switch for reading selected
///   text (see `ExtraSettings` for the three top-level keys these write);
/// - **Features**: one page per `SettingsPane` a module registered that has fields, listed on the
///   left. Left out when nothing is registered;
/// - **File Search**, only when a module has published an `IndexStatusSource`: the switch, what
///   is found, and Manage Folders…, which opens the Folders page of the Index & Keywords window;
/// - **About** (also the status menu's About Monocle, `showAbout`).
///
/// The first launch (`showWelcome`) is a window of its own with three steps: the shortcut, the
/// folders to search (only with file search) and the theme. Done writes `indexedFolders` and
/// switches file search on through the `IndexStatusSource` (or leaves both as they are).
///
/// Everything is written through `registrar.settings`; the app observes the store. The only
/// files this module writes itself are the windows' places, under its module folder.
public enum SettingsUIModule: MonocleModule {
    public static let moduleName = "SettingsUI"
    public static let isImplemented = true

    public static func register(in registrar: ModuleRegistrar) {
        // The real login item, open panels, application lookup, confirmation alert and URL opener
        // are constructed here and nowhere else; none does anything until the user uses its
        // control in the window.
        registrar.setSettingsPresenter(SettingsWindowPresenter(
            registrar: registrar,
            launchAtLogin: SystemLaunchAtLogin(),
            chooser: OpenPanelFolderChooser(),
            openURL: { NSWorkspace.shared.open($0) },
            fieldServices: ModuleFieldServices(applications: WorkspaceApplicationCatalog(), confirmer: AlertConfirmer())))
    }
}
