import Foundation
import MonocleCore

/// STUB. Contextual actions (SPEC 4). Files and folders: Open, Show in Finder, Open With..., Quick Look,
/// Copy Path, Copy, Move to Trash (`needsConfirmation: true`); folders also Browse Into
/// (`.setQuery`) and Open in Terminal. Apps: Quit (only while running) and Show Info, in addition
/// to the Open and Show in Finder that MonocleApps already registers.
///
/// When filled in, `register` should call `registrar.add(actions:for:priority:)` for `.file`,
/// `.folder` and `.app`. All side effects go through `ActionContext.host`, which has a verb for each
/// of these (`quickLook`, `copyFile`, `moveToTrash`, `isApplicationRunning`, `quitApplication`,
/// `showInfo`, `open(_:withApplicationAt:)`); tests use `RecordingActionHost` and assert its `effects`.
///
/// This file is the module's entry point: the app's composition root already lists
/// `ActionsModule` and calls `register(in:)` at launch, so filling the module in needs no
/// change outside Sources/MonocleActions and Tests/MonocleActionsTests (see docs/MODULE_GUIDE.md).
public enum ActionsModule: MonocleModule {
    public static let moduleName = "Actions"
    /// false until the module is implemented. Flip it when `register` starts doing real work.
    public static let isImplemented = false

    public static func register(in registrar: ModuleRegistrar) {
        // Nothing yet.
    }
}
