import Foundation
import MonocleCore
import CalcKit

/// Hands the app's `CurrencyRateSource` (a main-actor service) to CalcKit as its `RateProvider`
/// (a `Sendable` protocol whose methods are called synchronously inside `evaluate`).
///
/// One bridge lives for one evaluation, made and used inside `CalcProvider.query` on the main
/// actor. It is `@unchecked Sendable` only because the kit's protocol asks for `Sendable`; it is
/// never handed to another thread, and should it ever be called off the main thread it answers
/// "no currency, no rate" instead of touching the source.
final class RateBridge: RateProvider, @unchecked Sendable {
    private let source: any CurrencyRateSource
    /// The source's currency codes, fetched at the first question of this evaluation, so a query
    /// without a three-letter word never asks for them.
    private var known: Set<String>?
    /// true once a rate was handed out: the answer is a currency conversion.
    private(set) var suppliedRate = false

    init(source: any CurrencyRateSource) { self.source = source }

    func isCurrency(_ code: String) -> Bool {
        guard Thread.isMainThread else { return false }
        if let known { return known.contains(code) }
        let codes = MainActor.assumeIsolated { Set(source.knownCurrencies.map { $0.uppercased() }) }
        known = codes
        return codes.contains(code)
    }

    func rate(from: String, to: String) -> Decimal? {
        guard Thread.isMainThread else { return nil }
        let value = MainActor.assumeIsolated { source.rate(from: from, to: to) }
        guard let value, value.isFinite, value > 0 else { return nil }
        suppliedRate = true
        return RateBridge.decimal(value)
    }

    /// The decimal a person would write for this `Double`: 0.9235, not 0.92349999999999998757.
    /// (`Decimal(Double)` keeps the binary noise, which would then show in the answer.)
    static func decimal(_ value: Double) -> Decimal {
        Decimal(string: "\(value)", locale: Locale(identifier: "en_US_POSIX")) ?? Decimal(value)
    }
}
