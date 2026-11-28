import Foundation

/// How numbers are written: used both to read what the user typed and to
/// write the answer. Inject one (do not rely on `Locale.current` in tests).
public struct NumberFormat: Sendable, Equatable {
    /// "." or ",". Anything else is treated as ".".
    public let decimalSeparator: Character
    /// Thousands separator used in `CalcResult.display`; "" for none.
    public let groupingSeparator: String
    /// Indian digit grouping ("12,34,567"): the last three digits, then
    /// groups of two. Such numbers are read, and answers are written that way.
    public let usesIndianGrouping: Bool

    let decimalByte: UInt8
    let groupingIsSpace: Bool
    let groupingIsApostrophe: Bool

    public init(decimalSeparator: Character = ".", groupingSeparator: String = ",", usesIndianGrouping: Bool = false) {
        let dec: Character = decimalSeparator == "," ? "," : "."
        var group = groupingSeparator
        if group == String(dec) { group = "" }
        self.decimalSeparator = dec
        self.groupingSeparator = group
        self.usesIndianGrouping = usesIndianGrouping && !group.isEmpty
        self.decimalByte = dec == "," ? 0x2C : 0x2E
        let first = group.unicodeScalars.first
        self.groupingIsSpace = first.map { NumberFormat.isSpace($0) } ?? false
        self.groupingIsApostrophe = first.map { $0 == "'" || $0 == "\u{2019}" } ?? false
    }

    /// Takes the decimal separator, grouping separator and grouping style
    /// from a locale. A locale whose decimal separator is neither "." nor
    /// "," (Arabic-script locales) gets `standard`, so that what is
    /// displayed can always be typed back in.
    public init(locale: Locale) {
        let dec = locale.decimalSeparator ?? "."
        guard dec == "." || dec == "," else {
            self = .standard
            return
        }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        self.init(
            decimalSeparator: dec == "," ? "," : ".",
            groupingSeparator: locale.groupingSeparator ?? "",
            usesIndianGrouping: formatter.groupingSize == 3 && formatter.secondaryGroupingSize == 2)
    }

    /// "1,234.5": the form used when nothing else is specified.
    public static let standard = NumberFormat()

    @inline(__always)
    static func isSpace(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x20, 0x09, 0xA0, 0x202F, 0x2009: return true
        default: return false
        }
    }
}

/// Source of currency exchange rates. CalcKit contains no rates; the host
/// injects an implementation backed by its own cached table.
///
/// Both methods are called synchronously while a query is evaluated (on the
/// keystroke path), so they must answer from memory: no I/O, no network.
public protocol RateProvider: Sendable {
    /// Whether `code` is a currency this provider can convert. `code` is
    /// always exactly three upper-case ASCII letters ("EUR"); whether those
    /// letters are a real ISO 4217 code is for the provider to say.
    func isCurrency(_ code: String) -> Bool
    /// How many units of `to` one unit of `from` buys, or nil when unknown.
    func rate(from: String, to: String) -> Decimal?
}

/// A `RateProvider` over an in-memory table the host supplies: how many
/// units of each currency one unit of `base` buys.
public struct FixedRates: RateProvider {
    public let base: String
    public let perBase: [String: Decimal]

    public init(base: String, perBase: [String: Decimal]) {
        let base = base.uppercased()
        var table: [String: Decimal] = [:]
        for (code, value) in perBase where !value.isNaN && value > 0 {
            table[code.uppercased()] = value
        }
        table[base] = 1
        self.base = base
        self.perBase = table
    }

    public func isCurrency(_ code: String) -> Bool { perBase[code] != nil }

    public func rate(from: String, to: String) -> Decimal? {
        guard let f = perBase[from], let t = perBase[to] else { return nil }
        let r = t / f
        return r.isNaN ? nil : r
    }
}

/// The answer to a query.
public struct CalcResult: Sendable, Equatable {
    /// The numeric value, in `unit` when there is one.
    public let value: Double
    /// The same value as a `Decimal` when the whole calculation stayed in
    /// decimal arithmetic (ordinary sums, products, quotients); nil when a
    /// function or irrational constant forced binary floating point.
    public let decimalValue: Decimal?
    /// Unit symbol ("km", "°C", "MB") or currency code ("EUR"); nil for a plain number.
    public let unit: String?
    /// For showing: thousands separators, sensible precision, unit appended.
    /// Example: "1,234.5", "3.106855961 mi", "92.35 EUR".
    public let display: String
    /// For copying: the number only, no thousands separators and no unit,
    /// using the format's decimal separator. Example: "1234.5".
    public let plain: String
    /// True when the input was incomplete ("2+3*", "(3*4", "5 km in") and
    /// this is the value of the part that could be evaluated.
    public let isPartial: Bool
    /// True when nothing was computed: the answer is just the number,
    /// quantity or constant that was typed ("42", "5 km", "2+", "e-",
    /// "max 3"). Hosts normally hide these.
    public let isTrivial: Bool
}
