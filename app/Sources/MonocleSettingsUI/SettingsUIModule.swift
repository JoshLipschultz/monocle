import AppKit
import MonocleUI
import MonocleCore

/// STUB. The settings and index management window (SPEC 4, 9): hotkey, theme, visible rows, indexed
/// folders, exclusion rules, per-folder entry counts, folders macOS denied, rescan.
///
/// When filled in, `register` should call `registrar.setSettingsPresenter(...)`. The window reads
/// and writes through `registrar.settings` (the app observes the store and re-registers the
/// hotkey, switches theme and resizes the list by itself) and reads
/// `registrar.service(ThemeCatalog.self)`, `registrar.service(HotkeyStatusSource.self)` and
/// `registrar.service(IndexStatusSource.self)` when it opens. Until then the status menu's
/// "Settings..." reveals settings.json in Finder.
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
