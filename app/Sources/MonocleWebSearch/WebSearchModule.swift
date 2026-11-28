import Foundation
import MonocleCore

/// STUB. Custom search keywords (SPEC 10): a keyword plus URL-template table ("w cats" opens Wikipedia).
///
/// When filled in, `register` should add a provider with id "websearch" that declares one
/// `ProviderKeyword(requiresSpace: true)` per table entry and returns `.webSearch` items with a
/// `.url` payload, plus an action provider for `.webSearch` that calls `ActionContext.host.openURL`.
/// A generic "search the web for ..." row uses `pin: PinLevel.fallback` so it stays below real
/// matches. The table is a JSON file under `registrar.storage.moduleDirectory("WebSearch")`.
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
