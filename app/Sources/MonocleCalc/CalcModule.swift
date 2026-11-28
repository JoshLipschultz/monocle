import Foundation
import MonocleCore

/// STUB. Quick maths (SPEC 10): a small hand-written parser with units, evaluated in the same frame.
/// Not NSExpression (it is reported to crash on half-typed input).
///
/// When filled in, `register` should add a provider with id "calc" that answers from
/// `query(_:into:)` only, declares the "=" keyword (`requiresSpace: false`), and returns a
/// `.calculation` item with `pin: PinLevel.answer` when the text is a complete expression.
/// Currency conversion looks up `registrar.service(CurrencyRateSource.self)` at query time.
///
/// This file is the module's entry point: the app's composition root already lists
/// `CalcModule` and calls `register(in:)` at launch, so filling the module in needs no
/// change outside Sources/MonocleCalc and Tests/MonocleCalcTests (see docs/MODULE_GUIDE.md).
public enum CalcModule: MonocleModule {
    public static let moduleName = "Calc"
    /// false until the module is implemented. Flip it when `register` starts doing real work.
    public static let isImplemented = false

    public static func register(in registrar: ModuleRegistrar) {
        // Nothing yet.
    }
}
