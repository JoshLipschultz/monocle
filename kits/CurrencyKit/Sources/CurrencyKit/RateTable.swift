import Foundation

/// An immutable set of rates for one day, all quoted against one base
/// currency: `rates["USD"] == 1.08` with base EUR means 1 EUR = 1.08 USD.
/// The base itself is always present with rate 1.
public struct RateTable: Sendable, Equatable, RateProvider {
    public let base: String
    public let date: RateDate
    /// Upper-case ISO code -> units of that currency per one unit of `base`.
    public let rates: [String: Decimal]

    /// Nil when `base` is not a three-letter code, or when no entry besides
    /// the base survives validation.
    ///
    /// Dropped entries: a code that is not three ASCII letters; a rate that
    /// is NaN, zero or negative; a rate outside 1e-30...1e30 (no real currency
    /// is near either bound; a corrupt or hostile file might be).
    ///
    /// Codes are upper-cased. When several spellings collide ("usd", "Usd",
    /// "USD") the choice does not depend on dictionary order: the spelling
    /// that is already upper case wins, otherwise the spelling that sorts
    /// first.
    public init?(base: String, date: RateDate, rates: [String: Decimal]) {
        guard let base = CurrencyCode.normalise(base) else { return nil }
        var clean: [String: Decimal] = [:]
        var spelling: [String: String] = [:]
        clean.reserveCapacity(rates.count + 1)
        for (original, value) in rates {
            guard let code = CurrencyCode.normalise(original), RateTable.isUsable(value) else { continue }
            if let existing = spelling[code] {
                let existingIsUpper = existing == code, originalIsUpper = original == code
                let better = originalIsUpper != existingIsUpper ? originalIsUpper : original < existing
                guard better else { continue }
            }
            spelling[code] = original
            clean[code] = value
        }
        clean[base] = 1
        guard clean.count > 1 else { return nil }
        self.base = base
        self.date = date
        self.rates = clean
    }

    /// Cross rate through the base: `rates[to] / rates[from]`; exactly 1 when
    /// both codes name the same known currency. Nil when either code has no
    /// rate.
    ///
    /// Cost: two dictionary lookups and one `Decimal` division; no heap use
    /// expected for three-letter codes (they fit the inline string form).
    public func rate(from: String, to: String) -> Decimal? {
        guard let f = lookup(from), let t = lookup(to) else { return nil }
        if f == t { return 1 }   // same currency, or two currencies at the same rate
        return RateTable.multiplyThenDivide(1, t, f)
    }

    /// `amount * rates[to] / rates[from]`, multiplying first so that
    /// 100 EUR -> USD at 1.08 is exactly 108. Not rounded: see
    /// `CurrencyTable.rounded(_:code:)`. Inexact quotients carry more than 30
    /// significant digits (Foundation's division yields 34 to 38).
    ///
    /// - A known currency converted to itself returns `amount` unchanged.
    /// - Nil when either code has no rate, when `amount` is NaN, or when the
    ///   result's exponent does not fit in a `Decimal` (beyond roughly
    ///   1e-128...1e165). Every other amount is answered correctly: the
    ///   arithmetic is done on significands with the exponents carried
    ///   separately, because Foundation's own `Decimal` `*` wraps the
    ///   exponent on underflow and `/` silently loses the divisor's digits
    ///   when the operands' exponents are far apart.
    ///
    /// Cost: two dictionary lookups, one multiplication, one division.
    public func convert(_ amount: Decimal, from: String, to: String) -> Decimal? {
        guard !amount.isNaN, let f = lookup(from), let t = lookup(to) else { return nil }
        if f == t { return amount }   // equal rates: the exact answer is the amount itself
        return RateTable.multiplyThenDivide(amount, t, f)
    }

    /// `a * b / c` for positive `b` and `c`, or nil when the result does not
    /// fit. Works on exponent-0 significands so that neither Foundation
    /// defect described on `convert` can occur: the product of two
    /// significands has an exponent of 0...38, the quotient of two
    /// significands needs no exponent alignment, and the final exponent is
    /// range-checked in `Int` before the value is assembled.
    static func multiplyThenDivide(_ a: Decimal, _ b: Decimal, _ c: Decimal) -> Decimal? {
        if a.isZero { return a.isNaN ? nil : 0 }
        let product = a.significand * b.significand
        let quotient = product.significand / c.significand
        guard !quotient.isNaN, !quotient.isZero else { return nil }
        let shift = product.exponent + a.exponent + b.exponent - c.exponent
        let total = quotient.exponent + shift
        guard total >= -128, total <= 127 else { return nil }
        return Decimal(sign: a.sign, exponent: shift, significand: quotient)
    }

    /// True when the table has a rate for `code` (any casing).
    public func contains(_ code: String) -> Bool { lookup(code) != nil }

    private static let smallestRate = Decimal(sign: .plus, exponent: -30, significand: 1)
    private static let largestRate = Decimal(sign: .plus, exponent: 30, significand: 1)

    static func isUsable(_ value: Decimal) -> Bool {
        !value.isNaN && value >= smallestRate && value <= largestRate
    }

    @inline(__always)
    private func lookup(_ code: String) -> Decimal? {
        if let value = rates[code] { return value }
        guard let upper = CurrencyCode.normalise(code) else { return nil }
        return rates[upper]
    }
}
