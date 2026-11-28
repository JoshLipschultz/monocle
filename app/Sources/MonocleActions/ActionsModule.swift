import Foundation
import MonocleCore

/// STUB. Contextual actions (SPEC 4). Files and folders: Open, Show in Finder, Open With..., Quick Look,
/// Copy Path, Copy, Move to Trash (asks first); folders also Browse Into and Open in Terminal.
/// Apps: Quit (only while running) and Show Info, in addition to the Open and Show in Finder
/// that MonocleApps already registers.
///
/// When filled in, `register` should call `registrar.add(actions:for:)` for `.file`, `.folder`
/// and `.app`, at the default priority. Rules:
/// - **The default action.** This module owns the `.file` and `.folder` kinds' actions: mark its
///   Open with `isDefault: true` (that is what Return runs). For `.app` it only ADDS actions:
///   never mark one as default there. Priority does not decide what Return runs.
/// - **The host, at list time too.** `actions(for context:)` gets the same `ActionContext` as
///   `perform`: offer Quit only when `context.host.isApplicationRunning(at:)`, and never ask
///   NSWorkspace directly (tests use `RecordingActionHost` and set `runningApplications`).
/// - **Open With...** returns `.showActions(title:actions:)` with one action per URL from
///   `context.host.applications(toOpen:)` (the default application first), each calling
///   `host.open(_:withApplicationAt:)`; `.failed("...")` when there is none.
/// - **Move to Trash**: `needsConfirmation: true`, a `confirmationMessage` naming the file, and
///   `.failed("...")` when `host.moveToTrash` returns false.
/// - **Browse Into** (folders): `countsAsPick: false`, outcome
///   `.setQuery(BrowseQuery.text(forFolder: path))`. MonocleFiles reads that text back with
///   `BrowseQuery.parse`; nothing else needs agreeing between the two modules.
/// - **Copy Path, Copy**: `.keepOpen` (the launcher returns to the row the action was run on).
/// All side effects go through the host (`quickLook`, `copyFile`, `moveToTrash`,
/// `quitApplication`, `showInfo`, `open(_:withApplicationAt:)`); tests assert `host.effects`.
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
