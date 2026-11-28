import Foundation
import MonocleCore

/// STUB. Claude and Gemini hand-off (SPEC 10): open a new chat with the typed text, or hand over a
/// selected file or folder.
///
/// When filled in, `register` should add:
/// - actions for `.file` and `.folder` ("Ask Claude about this") with
///   `registrar.add(actions:for:)`, never marked `isDefault` (MonocleActions owns those kinds, so
///   Return keeps opening the file whatever this module registers);
/// - for typed text, a provider with a keyword and/or a `PinLevel.fallback` row ("Ask Claude:
///   <text>") issuing its own kind (`ItemKind("ai.prompt")`, ranked with
///   `registrar.setKindRank`), plus that kind's default action. Command-Return as a way into an
///   "ask mode" (SPEC 15) is NOT part of v1: the launcher's key set is closed.
/// The only side effect is `context.host.openURL(...)`. Tests must assert the URL value and
/// never open it. Answers inside the launcher (API keys) are held for the user's say-so. The
/// default assistant is a module setting (`Settings.modules["AI"]`, a `.choice` field in a
/// `SettingsPane`).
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
