import AppKit
import MonocleUI
import MonocleCore

/// STUB. The settings and index management window (SPEC 4, 9, 14): hotkey, theme, visible rows, indexed
/// folders, exclusion rules, per-folder entry counts, folders macOS denied, rescan, and one tab
/// per module that registered a `SettingsPane`.
///
/// When filled in, `register` should call `registrar.setSettingsPresenter(...)`. The app calls
/// `showSettings()` from the status menu's "Settings..." and from Command-comma in the panel,
/// and `showIndexManagement()` from the status menu's "Manage Index..." (shown once a presenter
/// is registered). The window:
/// - reads and writes through `registrar.settings` (the app observes the store and re-registers
///   the hotkey, switches theme and resizes the list by itself; changes apply immediately);
/// - reads `registrar.service(ThemeCatalog.self)`, `registrar.service(HotkeyStatusSource.self)`
///   and `registrar.service(IndexStatusSource.self)` when it opens, never inside `register`;
/// - **hotkey recorder**: there is no recorder control in MonocleUI; build one here. Call
///   `HotkeyStatusSource.suspend()` while it listens (otherwise pressing the current chord toggles
///   the launcher) and `resume()` when it stops; make the chord with `HotkeyChord.validated` and
///   write it to `settings.hotkey`. If it cannot be registered the app keeps the previous chord,
///   writes that back to settings and `lastFailure` says why;
/// - **index tab**: join `IndexStatusSource.indexFolders` with `Settings.indexedFolders` by the
///   `path` string (they are the same strings), set `onChange` while the window is open instead
///   of polling, clear it on close;
/// - **module tabs**: render `registrar.settingsPanes` with native controls, one tab each; ask
///   `fields()` again after every `set`. Read `registrar.settingsPanes` when the window opens
///   (modules registered after this one are in it by then).
/// Until this module registers a presenter the status menu's "Settings..." reveals settings.json
/// in Finder; hand edits to that file are picked up while the app runs.
///
/// This file is the module's entry point: the app's composition root already lists
/// `SettingsUIModule` and calls `register(in:)` at launch, so filling the module in needs no
/// change outside Sources/MonocleSettingsUI and Tests/MonocleSettingsUITests (see docs/MODULE_GUIDE.md).
public enum SettingsUIModule: MonocleModule {
    public static let moduleName = "SettingsUI"
    /// false until the module is implemented. Flip it when `register` starts doing real work.
    public static let isImplemented = false

    public static func register(in registrar: ModuleRegistrar) {
        // Nothing yet.
    }
}
