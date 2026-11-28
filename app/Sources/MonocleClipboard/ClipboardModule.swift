import Foundation
import MonocleCore

/// STUB. Clipboard history (SPEC 10): polls the pasteboard change count, skips concealed
/// (password-manager) entries, and offers past entries as `.clipboard` items.
///
/// When filled in, `register` should add a provider with id "clipboard" (a non-exclusive keyword
/// is a good fit) and the actions for `.clipboard` (this module owns the kind): Copy marked
/// `isDefault: true`, through `context.host.copyToPasteboard` for text and `copyFile` for a file.
/// v1 keeps text and file entries only: `ItemPayload` has no image or rich-text case and that is
/// a decision, not an oversight. Order entries by recency through `Candidate.tieBreak` (0...65535).
///
/// **Off until enabled (SPEC 14).** The switch is a module setting,
/// `Settings.modules["Clipboard"]` (`{"enabled": false}` by default): nothing is polled or stored
/// until it is true. Offer it as a `.toggle` in `registrar.add(settingsPane:)` and as a status-menu
/// switch, `MenuCommand(title: "Clipboard History", isChecked: { enabled }) { toggle }`; start
/// and stop polling from `registrar.settings.observe`. New entries: `host.indexDidChange(id)`
/// (it never moves the selected row). Auto-paste needs an Accessibility-class permission and is
/// held for the user's say-so. Tests inject a pasteboard double and never read the real one.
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
