import Foundation

/// What a value is measured in.
enum UnitRef: Equatable, Sendable {
    /// Index into `Units.table`.
    case unit(Int)
    /// ISO 4217 code, upper case.
    case currency(String)
}

/// A value during evaluation. Two representations travel together:
/// `d` (binary floating point, always present) and `dec` (decimal, present
/// while every step so far could be done in decimal arithmetic). The decimal
/// path is what makes 0.1 + 0.2 come out as exactly 0.3.
struct Num: Sendable {
    var d: Double
    var dec: Decimal?
    /// False once a decimal step had to round (1/3). Only meaningful with `dec`.
    var exact: Bool
    var unit: UnitRef?
    /// Set by a postfix "%": the value is already divided by 100.
    var isPercent: Bool

    init(d: Double, dec: Decimal?, exact: Bool, unit: UnitRef? = nil, isPercent: Bool = false) {
        self.d = d
        self.dec = dec
        self.exact = exact
        self.unit = unit
        self.isPercent = isPercent
    }

    /// A value known only as a Double. Whole numbers below 1e15 regain an
    /// exact decimal form (so sqrt(16) * 0.1 is exactly 0.4). Nil if not finite.
    static func fromDouble(_ v: Double) -> Num? {
        guard v.isFinite else { return nil }
        if v == v.rounded(), abs(v) < 1e15 {
            return Num(d: v, dec: Decimal(Int64(v)), exact: true)
        }
        return Num(d: v, dec: nil, exact: false)
    }

    /// With `d` re-derived from the decimal form. The two drift apart by
    /// binary rounding (0.1*3/0.3 is 1.0000000000000002 as a Double but
    /// exactly 1 as a Decimal); anything that reads `d` to decide a domain
    /// or compute a function calls this first.
    func synced() -> Num {
        guard let x = dec else { return self }
        var r = self
        r.d = DecimalMath.toDouble(x)
        return r
    }

    /// Drops the decimal form when it cannot be trusted (NaN, or a magnitude
    /// where `Decimal`'s exponent could have wrapped), and rejects non-finite
    /// values altogether.
    func checked() -> Num? {
        guard d.isFinite else { return nil }
        var r = self
        if let x = dec {
            let m = abs(d)
            if x.isNaN || !(m == 0 || (m > 1e-60 && m < 1e60)) {
                r.dec = nil
                r.exact = false
            }
        } else {
            r.exact = false
        }
        return r
    }
}

enum DecimalMath {
    static func toDouble(_ x: Decimal) -> Double {
        Double(x.description) ?? NSDecimalNumber(decimal: x).doubleValue
    }

    static func round(_ x: Decimal, scale: Int, mode: NSDecimalNumber.RoundingMode = .plain) -> Decimal {
        var result = Decimal()
        var value = x
        NSDecimalRound(&result, &value, scale, mode)
        return result
    }

    /// Rounds half away from zero at `scale` fraction digits.
    static func roundHalfAway(_ x: Decimal, scale: Int) -> Decimal {
        let m = round(x.magnitude, scale: scale, mode: .plain)
        return x < 0 ? -m : m
    }

    /// Toward zero.
    static func truncate(_ x: Decimal) -> Decimal {
        let m = round(x.magnitude, scale: 0, mode: .down)
        return x < 0 ? -m : m
    }

    static func floor(_ x: Decimal) -> Decimal {
        let t = truncate(x)
        return (x < 0 && t != x) ? t - 1 : t
    }

    static func ceil(_ x: Decimal) -> Decimal {
        let t = truncate(x)
        return (x > 0 && t != x) ? t + 1 : t
    }
}

/// Arithmetic on `Num`. Every operation returns nil instead of trapping or
/// producing NaN/infinity: division by zero, domain errors, overflow and
/// unit mismatches all end the evaluation with "no answer".
struct Evaluator: Sendable {
    let rates: (any RateProvider)?

    /// Relative size below which a difference of rounded decimals is residue.
    static let decimalResidue = Decimal(sign: .plus, exponent: -33, significand: 1)

    // MARK: Binary operators

    func add(_ a: Num, _ b: Num, subtract: Bool) -> Num? {
        var a = a
        var b = b
        if b.isPercent && !a.isPercent {
            // "150 + 20%": the percentage is taken of the left operand.
            guard b.unit == nil else { return nil }
            b.isPercent = false
            guard let delta = mul(a, b) else { return nil }
            var r = rawAdd(a, delta, subtract: subtract)
            r?.unit = a.unit
            return r
        }
        switch (a.unit, b.unit) {
        case (nil, nil): break
        case (let u?, nil): b.unit = u
        case (nil, let u?): a.unit = u
        case (let u?, let v?):
            if u != v {
                guard let c = convert(b, to: u) else { return nil }
                b = c
            }
        }
        var r = rawAdd(a, b, subtract: subtract)
        r?.unit = a.unit
        r?.isPercent = a.isPercent && b.isPercent
        return r
    }

    private func rawAdd(_ a: Num, _ b: Num, subtract: Bool) -> Num? {
        var r = Num(d: subtract ? a.d - b.d : a.d + b.d, dec: nil, exact: false)
        if let x = a.dec, let y = b.dec {
            var sum = subtract ? x - y : x + y
            r.exact = a.exact && b.exact
            // Rounded decimals carry an error near the 38th digit; a result
            // that small against its operands is residue (1/3*3 - 1).
            if !r.exact, !sum.isNaN, sum.magnitude < max(x.magnitude, y.magnitude) * Evaluator.decimalResidue {
                sum = 0
            }
            r.dec = sum
            // Where the Double sum is mostly cancellation, take it from the
            // decimal: 0.1 + 0.2 - 0.3 is 0, not 5.5e-17.
            if !sum.isNaN, abs(r.d) < max(abs(a.d), abs(b.d)) * 1e-9 {
                r.d = sum.isZero ? 0 : DecimalMath.toDouble(sum)
            }
        } else {
            // Binary floating point only: a result within a few units in the
            // last place of the larger operand is rounding noise
            // (sqrt(2)^2 - 2), not an answer. Anything bigger is kept:
            // 1 - cos(0.000001) really is 5e-13.
            let m = max(abs(a.d), abs(b.d))
            if abs(r.d) <= m * (8 * Double.ulpOfOne) { r.d = 0 }
        }
        return r.checked()
    }

    func mul(_ a: Num, _ b: Num) -> Num? {
        if a.unit != nil && b.unit != nil { return nil }
        var r = Num(d: a.d * b.d, dec: nil, exact: false, unit: a.unit ?? b.unit)
        if let x = a.dec, let y = b.dec {
            r.dec = x * y
            r.exact = a.exact && b.exact
        }
        return r.checked()
    }

    func div(_ a: Num, _ b: Num) -> Num? {
        var b = b
        var unit = a.unit
        if let bu = b.unit {
            guard let au = a.unit else { return nil }
            if au != bu {
                guard let c = convert(b, to: au) else { return nil }
                b = c
            }
            unit = nil
        }
        guard b.d != 0 else { return nil }
        if let y = b.dec, y.isZero { return nil }
        var r = Num(d: a.d / b.d, dec: nil, exact: false, unit: unit)
        if let x = a.dec, let y = b.dec {
            let q = x / y
            r.dec = q
            r.exact = a.exact && b.exact && !q.isNaN && (q * y == x)
        }
        return r.checked()
    }

    /// Remainder with the sign of the dividend (truncated division).
    func mod(_ a: Num, _ b: Num) -> Num? {
        guard b.unit == nil, b.d != 0 else { return nil }
        if let y = b.dec, y.isZero { return nil }
        // The quotient must be a whole number that is held exactly: up to
        // 34 digits in decimal, 2^53 in binary. Beyond that the remainder
        // would be made of digits that were never stored ("1e39 mod 7").
        let quotient = abs(a.d / b.d)
        let decimalPath = a.dec != nil && b.dec != nil
        guard quotient < (decimalPath ? 1e34 : 9_007_199_254_740_992) else { return nil }
        var r = Num(d: fmod(a.d, b.d), dec: nil, exact: false, unit: a.unit)
        if let x = a.dec, let y = b.dec {
            let q = x / y
            if !q.isNaN {
                r.dec = x - y * DecimalMath.truncate(q)
                r.exact = a.exact && b.exact
            }
        }
        return r.checked()
    }

    func pow(_ a: Num, _ b: Num) -> Num? {
        guard a.unit == nil, b.unit == nil else { return nil }
        let a = a.synced()
        let b = b.synced()
        let d = Foundation.pow(a.d, b.d)
        guard d.isFinite else { return nil }
        var r = Num(d: d, dec: nil, exact: false)
        let m = abs(d)
        if let x = a.dec, b.d == b.d.rounded(), abs(b.d) <= 128, m == 0 || (m > 1e-60 && m < 1e60) {
            let n = Int(abs(b.d))
            let p = Foundation.pow(x, n)
            if !p.isNaN {
                if b.d < 0 {
                    if !p.isZero {
                        let q = Decimal(1) / p
                        if !q.isNaN {
                            r.dec = q
                            r.exact = a.exact && (q * p == 1)
                        }
                    }
                } else {
                    r.dec = p
                    r.exact = a.exact
                }
            }
        }
        if r.dec == nil { return Num.fromDouble(d) }
        return r.checked()
    }

    func negate(_ a: Num) -> Num {
        var r = a
        r.d = -a.d
        if let x = a.dec { r.dec = -x }
        return r
    }

    // MARK: Postfix operators

    func factorial(_ a: Num) -> Num? {
        let a = a.synced()
        guard a.unit == nil, !a.isPercent, a.d >= 0, a.d <= 170 else { return nil }
        if a.d == a.d.rounded() {
            let n = Int(a.d)
            var d = 1.0
            var dec = Decimal(1)
            let keepDecimal = n <= 33  // 33! still fits Decimal's 38 digits
            if n >= 2 {
                for i in 2...n {
                    d *= Double(i)
                    if keepDecimal { dec *= Decimal(i) }
                }
            }
            return Num(d: d, dec: keepDecimal ? dec : nil, exact: keepDecimal).checked()
        }
        return Num.fromDouble(tgamma(a.d + 1))
    }

    func percent(_ a: Num) -> Num? {
        guard a.unit == nil, !a.isPercent else { return nil }
        var r = Num(d: a.d / 100, dec: nil, exact: false, isPercent: true)
        if let x = a.dec {
            r.dec = x / 100
            r.exact = a.exact
        }
        return r.checked()
    }

    func degrees(_ a: Num) -> Num? {
        guard a.unit == nil else { return nil }
        return Num.fromDouble(a.d * Double.pi / 180)
    }

    // MARK: Functions

    func call(_ fn: Vocab.Fn, _ a: Num, _ b: Num?) -> Num? {
        let a = a.synced()
        let b = b?.synced()
        switch fn {
        case .abs:
            var r = a
            r.d = abs(a.d)
            if let x = a.dec { r.dec = x.magnitude }
            return r
        case .round:
            var places = 0
            if let b {
                guard b.unit == nil, b.d == b.d.rounded(), b.d >= 0, b.d <= 15 else { return nil }
                places = Int(b.d)
            }
            return rounded(a, places: places)
        case .floor, .ceil:
            guard b == nil else { return nil }
            if let x = a.dec {
                var r = a
                r.dec = fn == .floor ? DecimalMath.floor(x) : DecimalMath.ceil(x)
                r.d = fn == .floor ? Foundation.floor(a.d) : Foundation.ceil(a.d)
                r.exact = true
                return r.checked()
            }
            var r = Num.fromDouble(fn == .floor ? Foundation.floor(a.d) : Foundation.ceil(a.d))
            r?.unit = a.unit
            return r
        case .min, .max:
            return a  // folded by the parser through `extreme`
        case .log:
            guard a.unit == nil, a.d > 0 else { return nil }
            if let b {
                guard b.unit == nil, b.d > 0, b.d != 1 else { return nil }
                return Num.fromDouble(snap(Foundation.log(a.d) / Foundation.log(b.d)))
            }
            return Num.fromDouble(log10(a.d))
        default:
            break
        }
        guard b == nil, a.unit == nil else { return nil }
        let x = a.d
        let y: Double
        switch fn {
        case .sqrt:
            guard x >= 0 else { return nil }
            y = x.squareRoot()
        case .sin: y = clean(Foundation.sin(x))
        case .cos: y = clean(Foundation.cos(x))
        case .tan:
            guard abs(Foundation.cos(x)) > 1e-15 else { return nil }
            y = clean(Foundation.tan(x))
        case .asin:
            guard x >= -1, x <= 1 else { return nil }
            y = Foundation.asin(x)
        case .acos:
            guard x >= -1, x <= 1 else { return nil }
            y = Foundation.acos(x)
        case .atan: y = Foundation.atan(x)
        case .ln:
            guard x > 0 else { return nil }
            y = Foundation.log(x)
        case .log2:
            guard x > 0 else { return nil }
            y = Foundation.log2(x)
        default:
            return nil
        }
        return Num.fromDouble(y)
    }

    /// sin(pi) is 1.2e-16 in binary floating point; show 0.
    private func clean(_ y: Double) -> Double { abs(y) < 1e-15 ? 0 : y }

    /// Pulls a quotient of logarithms that is a whisker off a whole number onto it.
    private func snap(_ y: Double) -> Double {
        let r = y.rounded()
        return abs(y - r) < 1e-12 * max(1, abs(r)) ? r : y
    }

    private func rounded(_ a: Num, places: Int) -> Num? {
        var r = a
        if let x = a.dec {
            let v = DecimalMath.roundHalfAway(x, scale: places)
            r.dec = v
            r.d = DecimalMath.toDouble(v)
            r.exact = true
            return r.checked()
        }
        let p = Foundation.pow(10, Double(places))
        var n = Num.fromDouble((a.d * p).rounded(.toNearestOrAwayFromZero) / p)
        n?.unit = a.unit
        return n
    }

    /// The smaller or larger of two values; quantities are compared in the
    /// first one's unit, and a quantity cannot be compared with a plain number.
    func extreme(_ a: Num, _ b: Num, wantMax: Bool) -> Num? {
        var b = b
        switch (a.unit, b.unit) {
        case (nil, nil): break
        case (let u?, let v?):
            if u != v {
                guard let c = convert(b, to: u) else { return nil }
                b = c
            }
        default: return nil
        }
        if wantMax { return b.d > a.d ? b : a }
        return b.d < a.d ? b : a
    }

    // MARK: Conversion

    func convert(_ a: Num, to target: UnitRef) -> Num? {
        guard let from = a.unit else { return nil }
        if from == target { return a }
        switch (from, target) {
        case (.unit(let i), .unit(let j)):
            let u = Units.table[i]
            let v = Units.table[j]
            guard u.kind == v.kind else { return nil }
            let d = (a.d + u.offD) * u.numD * v.denD / (u.denD * v.numD) - v.offD
            var r = Num(d: d, dec: nil, exact: false, unit: target)
            if let x = a.dec {
                let top = (x + u.offset) * u.num * v.den
                let bottom = u.den * v.num
                let q = top / bottom
                r.dec = q - v.offset
                r.exact = a.exact && !q.isNaN && (q * bottom == top)
            }
            return r.checked()
        case (.currency(let f), .currency(let t)):
            guard let rate = rates?.rate(from: f, to: t), !rate.isNaN, rate > 0 else { return nil }
            var r = Num(d: a.d * DecimalMath.toDouble(rate), dec: nil, exact: false, unit: target)
            if let x = a.dec {
                r.dec = x * rate
                r.exact = a.exact
            }
            return r.checked()
        default:
            return nil
        }
    }
}
