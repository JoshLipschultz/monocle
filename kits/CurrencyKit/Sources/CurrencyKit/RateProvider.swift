import Foundation

/// The one seam a calculator needs in order to convert currencies.
///
/// `rate(from:to:)` returns the multiplier that turns an amount of `from` into
/// an amount of `to`: `amountInTo = amountInFrom * rate`. Codes are ISO 4217
/// three-letter codes; upper case is the fast path, other casing is accepted.
///
/// Contract for conformers in this kit:
/// - Synchronous, no I/O, never throws, never blocks on a refresh. Safe to
///   call on every keystroke from any thread.
/// - `nil` means "cannot convert": no rates are loaded yet, or one of the two
///   codes has no rate. It is never an error the caller has to handle.
/// - A known currency converted to itself is exactly `1`.
/// - Rates are daily reference rates, not live market rates.
///
/// Using it from a calculator: resolve each piece of user text ("$", "quid",
/// "eur") to a code with `CurrencyParser.code(for:)`, then either multiply by
/// `rate(from:to:)` or, better, call `RateStore.convert(_:from:to:)`, which
/// multiplies before dividing and so keeps results such as 100 EUR -> 108 USD
/// exact. Round for display with `CurrencyTable.rounded(_:code:)`.
/// `RateStore` and `RateTable` both conform.
public protocol RateProvider: Sendable {
    func rate(from: String, to: String) -> Decimal?
}

enum CurrencyCode {
    /// Returns the upper-cased code when `text` is exactly three ASCII
    /// letters, otherwise nil. Three-byte strings stay in Swift's inline
    /// small-string form, so this does not touch the heap.
    static func normalise(_ text: String) -> String? {
        let utf8 = text.utf8
        guard utf8.count == 3 else { return nil }
        var needsUpper = false
        for byte in utf8 {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): continue
            case UInt8(ascii: "a")...UInt8(ascii: "z"): needsUpper = true
            default: return nil
            }
        }
        return needsUpper ? text.uppercased() : text
    }
}

enum StrictDecimal {
    /// Parses a JSON-grammar number literal (`-?int[.frac][e[+-]exp]`) into a
    /// `Decimal` without passing through `Double`, so "1.08" is exactly 1.08.
    /// Anything else (empty, "1.", ".5", "0x10", "1,08", "NaN") is nil, as is
    /// a literal longer than 64 bytes, an exponent beyond 100, or a value
    /// whose scaled exponent leaves `Decimal`'s range (-128...127).
    static func parse(_ text: String) -> Decimal? {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty, bytes.count <= 64 else { return nil }
        var i = 0
        func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }
        if bytes[i] == UInt8(ascii: "-") { i += 1 }
        guard i < bytes.count, isDigit(bytes[i]) else { return nil }
        if bytes[i] == UInt8(ascii: "0") {
            i += 1
        } else {
            while i < bytes.count, isDigit(bytes[i]) { i += 1 }
        }
        if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
            i += 1
            guard i < bytes.count, isDigit(bytes[i]) else { return nil }
            while i < bytes.count, isDigit(bytes[i]) { i += 1 }
        }
        let mantissaEnd = i
        var exponent = 0
        if i < bytes.count, bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E") {
            i += 1
            var negative = false
            if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") {
                negative = bytes[i] == UInt8(ascii: "-")
                i += 1
            }
            guard i < bytes.count, isDigit(bytes[i]) else { return nil }
            while i < bytes.count, isDigit(bytes[i]) {
                exponent = exponent * 10 + Int(bytes[i] - 48)
                guard exponent <= 100 else { return nil }
                i += 1
            }
            if negative { exponent = -exponent }
        }
        guard i == bytes.count else { return nil }
        let mantissaText = String(decoding: bytes[0..<mantissaEnd], as: UTF8.self)
        guard let mantissa = Decimal(string: mantissaText, locale: nil), !mantissa.isNaN else { return nil }
        guard exponent != 0, !mantissa.isZero else { return mantissa }
        // `Decimal *` wraps the exponent on underflow instead of reporting it
        // (1e-29 * 1e-100 comes back as 1e127), so the scaled exponent is
        // range-checked here and the value is rebuilt without multiplying.
        let total = mantissa.exponent + exponent
        guard total >= -128, total <= 127 else { return nil }
        let scaled = Decimal(sign: mantissa.sign, exponent: total, significand: mantissa.significand)
        return scaled.isNaN ? nil : scaled
    }
}
