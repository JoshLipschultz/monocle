import Foundation
import MonocleCore

/// STUB. Cached daily reference rates (SPEC 10), so conversion is local and instant.
///
/// When filled in, `register` should `registrar.provide(CurrencyRateSource.self, ...)`. `rate`
/// answers from the cache only; refreshing happens in the background, never on the keystroke
/// path, and the cache lives under `registrar.storage.moduleDirectory("Currency")`. This module
/// has no provider, so its lifecycle is `registrar.onStart { load the cache, schedule the daily
/// refresh }` and `registrar.onStop { cancel it }`: do not read the disk or start timers inside
/// `register`. Tests inject the fetch; no test touches the network.
///
/// This file is the module's entry point: the app's composition root already lists
/// `CurrencyModule` and calls `register(in:)` at launch, so filling the module in needs no
/// change outside Sources/MonocleCurrency and Tests/MonocleCurrencyTests (see docs/MODULE_GUIDE.md).
public enum CurrencyModule: MonocleModule {
    public static let moduleName = "Currency"
    /// false until the module is implemented. Flip it when `register` starts doing real work.
    public static let isImplemented = false

    public static func register(in registrar: ModuleRegistrar) {
        // Nothing yet.
    }
}
