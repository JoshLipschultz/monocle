import AppKit
import MonocleUI
import MonocleCore

/// The settings window (SPEC 4, 14): toolbar tabs in the system style, native controls, every
/// change applied at once, no Save button.
///
/// `register` only installs a `SettingsPresenter`; the window and its tabs are built the first
/// time it is asked for (the status menu's "Settings…" and "Manage Index…", Command-comma in the
/// panel), and that is also when the services are looked up:
/// - **General**: the shortcut recorder (it calls `HotkeyStatusSource.suspend()` while it listens
///   and `resume()` when it stops, makes the chord with `HotkeyChord.validated` and writes
///   `settings.hotkey`), the theme with a picture drawn by the launcher's own view, the number
///   of visible rows, launch at login. On the first launch (`showWelcome`) the line under the
///   recorder says which shortcut opens the launcher;
/// - **Index**, only when a module has published an `IndexStatusSource` (none does until file
///   search ships): `Settings.indexedFolders` joined with `IndexStatusSource.indexFolders` by
///   path, add and remove, Rescan Now, and the exclusion rules;
/// - **Features**: one page per `SettingsPane` a module registered that has fields, plus the
///   on/off switches modules added to the status menu. Left out when nothing is registered;
/// - **About** (also the status menu's About Monocle, `showAbout`).
///
/// Everything is written through `registrar.settings`; the app observes the store. The only
/// file this module writes itself is the window position, under its module folder.
public enum SettingsUIModule: MonocleModule {
    public static let moduleName = "SettingsUI"
    public static let isImplemented = true

    public static func register(in registrar: ModuleRegistrar) {
        // The real login item and open panel are constructed here and nowhere else; neither does
        // anything until the user uses its control in the window.
        registrar.setSettingsPresenter(SettingsWindowPresenter(registrar: registrar,
                                                               launchAtLogin: SystemLaunchAtLogin(),
                                                               chooser: OpenPanelFolderChooser()))
    }
}
