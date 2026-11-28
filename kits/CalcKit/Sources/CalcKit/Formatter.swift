import Foundation

/// Turns a finished value into the strings the user sees and copies.
enum Formatter {
    /// Digits shown for values that are not exact decimals (1/3, pi, sqrt 2).
    static let inexactDigits = 10
    /// Digits shown for exact decimals with a long fraction.
    static let exactDigits = 16
    /// Significant digits kept of a decimal that had to round on the way.
    static let roundedDecimalDigits = 30

    /// Significant digits shown for a currency amount too small for its minor units.
    static let smallAmountDigits = 4

    /// True when rounding a currency amount to its minor units would change
    /// it by more than 5% (0.00625 EUR shown as 0.01, 0.003 EUR as 0.00).
    /// Such amounts are shown with `smallAmountDigits` significant digits.
    private static func needsMoreThanMinorUnits(_ value: Double, scale: Int) -> Bool {
        let m = abs(value)
        guard m > 0, m < 1e15 else { return false }
        let p = Foundation.pow(10, Double(scale))
        let rounded = (m * p).rounded(.toNearestOrAwayFromZero) / p
        return abs(rounded - m) > m * 0.05
    }

    static func result(_ n: Num, partial: Bool, trivial: Bool, format: NumberFormat) -> CalcResult {
        var unitText: String?
        var fixedFraction: Int?
        var trimTo: Int?
        switch n.unit {
        case .unit(let i)?: unitText = Units.table[i].symbol
        case .currency(let code)?:
            unitText = code
            fixedFraction = Vocab.minorUnits(code)
        case nil: break
        }

        var dec = n.dec
        if let x = dec, !n.exact, !x.isZero {
            // A rounded decimal is good to about 30 significant digits; the
            // rest is rounding residue (1/3*3 is 0.999...9, meaning 1).
            // `n.d` tracks the decimal closely enough to place the digits.
            let magnitude = n.d != 0 ? abs(n.d) : abs(DecimalMath.toDouble(x))
            if magnitude > 0, magnitude.isFinite {
                let exp10 = Int(Foundation.floor(log10(magnitude)))
                dec = DecimalMath.round(x, scale: min(Formatter.roundedDecimalDigits - 1 - exp10, 100))
            }
        }
        var value: Double = dec.map { DecimalMath.toDouble($0) } ?? n.d
        if value == 0 { value = 0 }  // no negative zero
        if let minor = fixedFraction, needsMoreThanMinorUnits(value, scale: minor) {
            // Four significant digits, but never fewer places than the minor units.
            let exp10 = Int(Foundation.floor(log10(abs(value))))
            let scale = max(minor, smallAmountDigits - 1 - exp10)
            if scale <= 12 {
                fixedFraction = scale
                trimTo = minor
            } else {
                fixedFraction = nil  // far below any coin: the generic (scientific) form
            }
        }
        var digits = plainDigits(value: value, dec: dec, exact: n.exact, fixedFraction: fixedFraction)
        if let minor = trimTo { digits = pad(trimZeros(digits), fraction: minor) }

        // Split "-1234.5" or "-1.5e21" into sign, integer part, fraction, exponent.
        var body = Substring(digits)
        var sign = ""
        if body.hasPrefix("-") {
            sign = "-"
            body = body.dropFirst()
        }
        var exponent = ""
        if let e = body.firstIndex(of: "e") {
            exponent = String(body[e...])
            body = body[..<e]
        }
        var integer = body
        var fraction: Substring = ""
        if let dot = body.firstIndex(of: ".") {
            integer = body[..<dot]
            fraction = body[body.index(after: dot)...]
        }
        let decimalPoint = String(format.decimalSeparator)
        let tail = (fraction.isEmpty ? "" : decimalPoint + fraction) + exponent
        let plain = sign + integer + tail
        var display = sign + group(integer, format: format) + tail
        if let unitText { display += " " + unitText }

        return CalcResult(
            value: value, decimalValue: dec, unit: unitText,
            display: display, plain: plain, isPartial: partial, isTrivial: trivial)
    }

    /// ASCII digits with "." as the decimal point: "1234.5", "-0.25", "1.5e21".
    private static func plainDigits(value: Double, dec: Decimal?, exact: Bool, fixedFraction: Int?) -> String {
        let m = abs(value)
        if m == 0 {
            return fixedFraction.map { fixed(0, $0) } ?? "0"
        }
        let exp10 = Int(Foundation.floor(log10(m)))
        if let x = dec {
            if m >= 1e21 || m < 1e-9 { return scientific(value) }
            let scale: Int
            if let fixedFraction {
                scale = fixedFraction
            } else {
                // Exact decimals keep their fraction (at least 4 places, about
                // 16 significant digits); rounded ones show 10 significant digits.
                scale = exact
                    ? min(max(exactDigits - 1 - exp10, 4), 25)
                    : min(max(inexactDigits - 1 - exp10, 0), 25)
            }
            let rounded = DecimalMath.roundHalfAway(x, scale: scale)
            var text = rounded.description
            if text.contains("e") || text.contains("E") || text == "NaN" { return scientific(value) }
            if let fixedFraction {
                text = pad(text, fraction: fixedFraction)
            }
            return text == "-0" ? "0" : text
        }
        if m >= 1e15 || m < 1e-9 { return scientific(value) }
        if let fixedFraction { return fixed(value, fixedFraction) }
        let scale = min(max(inexactDigits - 1 - exp10, 0), 15)
        return trimZeros(fixed(value, scale))
    }

    private static func fixed(_ value: Double, _ scale: Int) -> String {
        let text = String(format: "%.*f", scale, value)
        // "-0.00" is zero.
        if text.hasPrefix("-"), !text.contains(where: { $0 >= "1" && $0 <= "9" }) {
            return String(text.dropFirst())
        }
        return text
    }

    private static func trimZeros(_ text: String) -> String {
        guard text.contains(".") else { return text }
        var t = Substring(text)
        while t.hasSuffix("0") { t = t.dropLast() }
        if t.hasSuffix(".") { t = t.dropLast() }
        return t == "-0" ? "0" : String(t)
    }

    /// Makes a decimal's description carry at least `fraction` digits.
    private static func pad(_ text: String, fraction: Int) -> String {
        guard fraction > 0, !text.contains("e") else { return text }
        var t = text
        let have: Int
        if let dot = t.firstIndex(of: ".") {
            have = t.distance(from: dot, to: t.endIndex) - 1
        } else {
            t += "."
            have = 0
        }
        if have < fraction { t += String(repeating: "0", count: fraction - have) }
        return t
    }

    /// "1.5e21", "-3.333333333e-19": at most ten significant digits.
    ///
    /// The digits come from the C library's correctly rounded "%e" (no
    /// arithmetic on the value, so nothing to go wrong near the ends of the
    /// range). Where the shortest text that reads back as the same Double
    /// is shorter still, that is used: a subnormal such as 7.1e-319 holds
    /// only a few digits, and ten would show its binary rounding.
    private static func scientific(_ value: Double) -> String {
        var best = split(String(format: "%.*e", inexactDigits - 1, value))
        if let shortest = split("\(value)"), let b = best, shortest.mantissa.utf8.count < b.mantissa.utf8.count {
            best = shortest
        }
        guard let (mantissa, exponent) = best else { return "0" }
        return "\(mantissa)e\(exponent)"
    }

    /// Splits "7.100000000e-319" or "1.5e+21" into a trimmed mantissa and
    /// an exponent; nil when the text is not in exponent form.
    private static func split(_ text: String) -> (mantissa: String, exponent: Int)? {
        guard let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }),
              let exponent = Int(text[text.index(after: e)...]) else { return nil }
        return (trimZeros(String(text[..<e])), exponent)
    }

    private static func group(_ integer: Substring, format: NumberFormat) -> String {
        let separator = format.groupingSeparator
        guard !separator.isEmpty, integer.utf8.count > 3 else { return String(integer) }
        var out = ""
        out.reserveCapacity(integer.utf8.count + integer.utf8.count / 2 * separator.utf8.count)
        let count = integer.utf8.count
        for (k, ch) in integer.enumerated() {
            let left = count - k  // digits still to write, this one included
            if k > 0 {
                // Indian: the last three digits, then pairs ("12,34,567").
                let boundary = format.usesIndianGrouping
                    ? (left == 3 || (left > 3 && (left - 3) % 2 == 0))
                    : left % 3 == 0
                if boundary { out += separator }
            }
            out.append(ch)
        }
        return out
    }
}
