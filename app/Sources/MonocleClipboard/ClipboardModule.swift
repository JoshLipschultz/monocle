import Foundation
import MonocleCore

/// STUB. Clipboard history (SPEC 10): polls the pasteboard change count, skips concealed
/// (password-manager) entries, and offers past entries as `.clipboard` items.
///
/// When filled in, `register` should add a provider with id "clipboard" (a non-exclusive keyword
/// is a good fit) and actions for `.clipboard` that put the entry back through
/// `ActionContext.host.copyToPasteboard`. Auto-paste needs an Accessibility-class permission and
/// is held for the user's say-so. Tests inject a pasteboard double and never read the real one.
///
/// This file is the module's entry point: the app's composition root already lists
/// `ClipboardModule` and calls `register(in:)` at launch, so filling the module in needs no
/// change outside Sources/MonocleClipboard and Tests/MonocleClipboardTests (see docs/MODULE_GUIDE.md).
public enum ClipboardModule: MonocleModule {
    public static let moduleName = "Clipboard"
    /// false until the module is implemented. Flip it when `register` starts doing real work.
    public static let isImplemented = false

    public static func register(in registrar: ModuleRegistrar) {
        // Nothing yet.
    }
}
