import Foundation
import MonocleCore

/// STUB. Custom search keywords (SPEC 10): a keyword plus URL-template table ("w cats" opens Wikipedia).
///
/// When filled in, `register` should add a provider with id "websearch" that declares one
/// `ProviderKeyword(requiresSpace: true)` per table entry and returns `.webSearch` items with a
/// `.url` payload, plus the actions for `.webSearch` (this module owns the kind): Open in Browser
/// marked `isDefault: true`, calling `context.host.openURL`. A generic "search the web for ..."
/// row uses `pin: PinLevel.fallback` so it stays below real matches.
///
/// The table is the module's setting: keep it under `Settings.modules["WebSearch"]`
/// (`settings.moduleSettings("WebSearch", as:)`, written with
/// `registrar.settings.update { $0.setModuleSettings("WebSearch", table) }`) and offer it for
/// editing with `registrar.add(settingsPane:)` and a `.table(columns: ["Keyword", "Name", "URL"])`
/// field. After the table changes call `host.keywordsDidChange(id)` so the keywords are read
/// again. A keyword another provider already claims exclusively is reported in the log and the
/// provider registered first keeps it.
///
/// This file is the module's entry point: the app's composition root already lists
/// `WebSearchModule` and calls `register(in:)` at launch, so filling the module in needs no
/// change outside Sources/MonocleWebSearch and Tests/MonocleWebSearchTests (see docs/MODULE_GUIDE.md).
public enum WebSearchModule: MonocleModule {
    public static let moduleName = "WebSearch"
    /// false until the module is implemented. Flip it when `register` starts doing real work.
    public static let isImplemented = false

    public static func register(in registrar: ModuleRegistrar) {
        // Nothing yet.
    }
}
