import Foundation
import MonocleCore

/// STUB. Claude and Gemini hand-off (SPEC 10): open a new chat with the typed text, or hand over a
/// selected file or folder.
///
/// When filled in, `register` should add actions (and, for typed text, a keyword provider) whose
/// only side effect is `ActionContext.host.openURL(...)`. Tests must assert the URL value and
/// never open it. Answers inside the launcher (API keys) are held for the user's say-so.
///
/// This file is the module's entry point: the app's composition root already lists
/// `AIModule` and calls `register(in:)` at launch, so filling the module in needs no
/// change outside Sources/MonocleAI and Tests/MonocleAITests (see docs/MODULE_GUIDE.md).
public enum AIModule: MonocleModule {
    public static let moduleName = "AI"
    /// false until the module is implemented. Flip it when `register` starts doing real work.
    public static let isImplemented = false

    public static func register(in registrar: ModuleRegistrar) {
        // Nothing yet.
    }
}
