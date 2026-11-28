import Foundation

enum UnitKind: UInt8, Sendable {
    case length, mass, temperature, time, data, area, volume, speed
}

/// One unit. A value x in this unit is `(x + offset) * num / den` in the
/// kind's base unit. Keeping the factor as a ratio lets conversions such as
/// 32 °F -> 0 °C and 90 km/h -> 25 m/s come out exact in decimal arithmetic.
struct UnitDef: Sendable {
    let symbol: String
    let kind: UnitKind
    let num: Decimal
    let den: Decimal
    let offset: Decimal
    let numD: Double
    let denD: Double
    let offD: Double
}

enum Units {
    private typealias Spec = (symbol: String, kind: UnitKind, num: String, den: String, offset: String, names: [String])

    private static func u(_ symbol: String, _ kind: UnitKind, _ num: String, _ names: [String], den: String = "1", offset: String = "0") -> Spec {
        (symbol, kind, num, den, offset, names)
    }

    private static let specs: [Spec] = [
        // Length, base metre.
        u("nm", .length, "0.000000001", ["nm", "nanometer", "nanometers", "nanometre", "nanometres"]),
        u("µm", .length, "0.000001", ["µm", "um", "micron", "microns", "micrometer", "micrometers", "micrometre", "micrometres"]),
        u("mm", .length, "0.001", ["mm", "millimeter", "millimeters", "millimetre", "millimetres"]),
        u("cm", .length, "0.01", ["cm", "centimeter", "centimeters", "centimetre", "centimetres"]),
        u("m", .length, "1", ["m", "meter", "meters", "metre", "metres"]),
        u("km", .length, "1000", ["km", "kms", "kilometer", "kilometers", "kilometre", "kilometres"]),
        u("in", .length, "0.0254", ["in", "inch", "inches"]),
        u("ft", .length, "0.3048", ["ft", "foot", "feet"]),
        u("yd", .length, "0.9144", ["yd", "yds", "yard", "yards"]),
        u("mi", .length, "1609.344", ["mi", "mile", "miles"]),
        u("nmi", .length, "1852", ["nmi", "nautical mile", "nautical miles", "nautical mi"]),
        // Mass, base kilogram.
        u("µg", .mass, "0.000000001", ["µg", "ug", "microgram", "micrograms"]),
        u("mg", .mass, "0.000001", ["mg", "milligram", "milligrams"]),
        u("g", .mass, "0.001", ["g", "gram", "grams", "gramme", "grammes"]),
        u("kg", .mass, "1", ["kg", "kgs", "kilo", "kilos", "kilogram", "kilograms"]),
        u("t", .mass, "1000", ["t", "tonne", "tonnes"]),
        u("oz", .mass, "0.028349523125", ["oz", "ounce", "ounces"]),
        u("lb", .mass, "0.45359237", ["lb", "lbs", "pound", "pounds"]),
        u("st", .mass, "6.35029318", ["st", "stone", "stones"]),
        u("ton", .mass, "907.18474", ["ton", "tons"]),
        // Temperature, base kelvin.
        u("°C", .temperature, "1", ["c", "°c", "celsius", "centigrade", "degc"], offset: "273.15"),
        u("°F", .temperature, "5", ["f", "°f", "fahrenheit", "degf"], den: "9", offset: "459.67"),
        u("K", .temperature, "1", ["k", "°k", "kelvin", "kelvins"]),
        // Time, base second. Month and year are Gregorian averages.
        u("ns", .time, "0.000000001", ["ns", "nanosecond", "nanoseconds"]),
        u("µs", .time, "0.000001", ["µs", "us", "microsecond", "microseconds"]),
        u("ms", .time, "0.001", ["ms", "millisecond", "milliseconds"]),
        u("s", .time, "1", ["s", "sec", "secs", "second", "seconds"]),
        u("min", .time, "60", ["min", "mins", "minute", "minutes"]),
        u("h", .time, "3600", ["h", "hr", "hrs", "hour", "hours"]),
        u("d", .time, "86400", ["d", "day", "days"]),
        u("wk", .time, "604800", ["w", "wk", "wks", "week", "weeks"]),
        u("mo", .time, "2629746", ["mo", "mos", "month", "months"]),
        u("yr", .time, "31556952", ["y", "yr", "yrs", "year", "years"]),
        // Data, base byte. kB/MB/GB are decimal (1000); KiB/MiB/GiB are binary (1024).
        u("bit", .data, "1", ["bit", "bits"], den: "8"),
        u("B", .data, "1", ["b", "byte", "bytes"]),
        u("kB", .data, "1000", ["kb", "kilobyte", "kilobytes"]),
        u("MB", .data, "1000000", ["mb", "megabyte", "megabytes"]),
        u("GB", .data, "1000000000", ["gb", "gigabyte", "gigabytes"]),
        u("TB", .data, "1000000000000", ["tb", "terabyte", "terabytes"]),
        u("PB", .data, "1000000000000000", ["pb", "petabyte", "petabytes"]),
        u("KiB", .data, "1024", ["kib", "kibibyte", "kibibytes"]),
        u("MiB", .data, "1048576", ["mib", "mebibyte", "mebibytes"]),
        u("GiB", .data, "1073741824", ["gib", "gibibyte", "gibibytes"]),
        u("TiB", .data, "1099511627776", ["tib", "tebibyte", "tebibytes"]),
        u("kbit", .data, "125", ["kbit", "kbits", "kilobit", "kilobits"]),
        u("Mbit", .data, "125000", ["mbit", "mbits", "megabit", "megabits"]),
        u("Gbit", .data, "125000000", ["gbit", "gbits", "gigabit", "gigabits"]),
        // Area, base square metre.
        u("mm²", .area, "0.000001", ["mm2", "sqmm"]),
        u("cm²", .area, "0.0001", ["cm2", "sqcm"]),
        u("m²", .area, "1", ["m2", "sqm"]),
        u("km²", .area, "1000000", ["km2", "sqkm"]),
        u("in²", .area, "0.00064516", ["in2", "sqin"]),
        u("ft²", .area, "0.09290304", ["ft2", "sqft"]),
        u("yd²", .area, "0.83612736", ["yd2", "sqyd"]),
        u("mi²", .area, "2589988.110336", ["mi2", "sqmi"]),
        u("ha", .area, "10000", ["ha", "hectare", "hectares"]),
        u("acre", .area, "4046.8564224", ["ac", "acre", "acres"]),
        // Volume, base litre. Gallon, quart, pint, cup, fl oz, tbsp, tsp are US customary.
        u("mL", .volume, "0.001", ["ml", "milliliter", "milliliters", "millilitre", "millilitres", "cc"]),
        u("cL", .volume, "0.01", ["cl", "centiliter", "centiliters", "centilitre", "centilitres"]),
        u("dL", .volume, "0.1", ["dl", "deciliter", "deciliters", "decilitre", "decilitres"]),
        u("L", .volume, "1", ["l", "liter", "liters", "litre", "litres"]),
        u("m³", .volume, "1000", ["m3"]),
        u("cm³", .volume, "0.001", ["cm3"]),
        u("in³", .volume, "0.016387064", ["in3"]),
        u("ft³", .volume, "28.316846592", ["ft3"]),
        u("gal", .volume, "3.785411784", ["gal", "gallon", "gallons"]),
        u("qt", .volume, "0.946352946", ["qt", "quart", "quarts"]),
        u("pt", .volume, "0.473176473", ["pt", "pint", "pints"]),
        u("cup", .volume, "0.2365882365", ["cup", "cups"]),
        u("fl oz", .volume, "0.0295735295625", ["floz", "fl oz", "fluid ounce", "fluid ounces", "fl ounce", "fl ounces", "fluid oz"]),
        u("tbsp", .volume, "0.01478676478125", ["tbsp", "tablespoon", "tablespoons"]),
        u("tsp", .volume, "0.00492892159375", ["tsp", "teaspoon", "teaspoons"]),
        // Speed, base metre per second.
        u("m/s", .speed, "1", ["m/s", "mps"]),
        u("km/h", .speed, "1", ["km/h", "kmh", "kph", "kmph"], den: "3.6"),
        u("mph", .speed, "0.44704", ["mph", "mi/h"]),
        u("kn", .speed, "1852", ["kn", "kt", "kts", "knot", "knots"], den: "3600"),
        u("ft/s", .speed, "0.3048", ["ft/s", "fps"]),
    ]

    static let table: [UnitDef] = specs.map { s in
        UnitDef(
            symbol: s.symbol, kind: s.kind,
            num: Decimal(string: s.num) ?? 1, den: Decimal(string: s.den) ?? 1,
            offset: Decimal(string: s.offset) ?? 0,
            numD: Double(s.num) ?? 1, denD: Double(s.den) ?? 1, offD: Double(s.offset) ?? 0)
    }

    /// Lower-case name -> index into `table`.
    static let byName: [String: Int] = {
        var map: [String: Int] = [:]
        for (i, s) in specs.enumerated() {
            for name in s.names where map[name] == nil { map[name] = i }
        }
        return map
    }()

    /// Spellings where capitals matter: "Mb" is megabits, "MB"/"mb" megabytes.
    private static let byExactCase: [String: Int] = {
        var map: [String: Int] = [:]
        for (exact, name) in [("Kb", "kbit"), ("Mb", "mbit"), ("Gb", "gbit")] {
            if let i = byName[name] { map[exact] = i }
        }
        return map
    }()

    static func lookup(lower: String, raw: String) -> Int? {
        if raw.utf8.count == 2, let i = byExactCase[raw] { return i }
        return byName[lower]
    }

    /// "square"/"sq" + a length unit -> the area unit; "cubic" -> the volume unit.
    static func derived(fromLength index: Int, power: Int) -> Int? {
        let def = table[index]
        guard def.kind == .length else { return nil }
        return byName[def.symbol + (power == 2 ? "2" : "3")]
    }
}

/// The words the calculator understands, shared by the lexer, the parser and
/// the detector.
enum Vocab {
    enum Fn: UInt8, Sendable {
        case sqrt, sin, cos, tan, asin, acos, atan, ln, log, log2, abs, round, floor, ceil, min, max
    }

    static let functions: [String: Fn] = [
        "sqrt": .sqrt, "sin": .sin, "cos": .cos, "tan": .tan,
        "asin": .asin, "acos": .acos, "atan": .atan,
        "ln": .ln, "log": .log, "log10": .log, "log2": .log2,
        "abs": .abs, "round": .round, "floor": .floor, "ceil": .ceil,
        "min": .min, "max": .max,
    ]

    static func constant(_ word: String) -> Double? {
        switch word {
        case "pi": return Double.pi
        case "e": return M_E
        default: return nil
        }
    }

    /// Words that introduce a conversion target.
    static func isConversionKeyword(_ word: String) -> Bool {
        word == "in" || word == "to" || word == "as"
    }

    /// Words that only make sense in front of another unit word.
    static func isUnitPrefixWord(_ word: String) -> Bool {
        switch word {
        case "sq", "square", "cubic", "fl", "fluid", "nautical": return true
        default: return false
        }
    }

    static func isAngleWord(_ word: String) -> Bool {
        word == "deg" || word == "degree" || word == "degrees"
    }

    /// Everyday currency names. The provider still decides whether the code
    /// can be converted.
    static let currencyNames: [String: String] = [
        "dollar": "USD", "dollars": "USD", "euro": "EUR", "euros": "EUR",
        "yen": "JPY", "sterling": "GBP", "quid": "GBP",
        "rupee": "INR", "rupees": "INR", "franc": "CHF", "francs": "CHF",
    ]

    static func currencyCode(forSymbol s: Unicode.Scalar) -> String? {
        switch s {
        case "$": return "USD"
        case "€": return "EUR"
        case "£": return "GBP"
        case "¥": return "JPY"
        case "₹": return "INR"
        case "₩": return "KRW"
        case "₽": return "RUB"
        case "₺": return "TRY"
        case "₪": return "ILS"
        case "₴": return "UAH"
        case "₫": return "VND"
        case "฿": return "THB"
        case "₱": return "PHP"
        case "₦": return "NGN"
        case "₿": return "BTC"
        default: return nil
        }
    }

    /// Fraction digits shown for a currency amount.
    static func minorUnits(_ code: String) -> Int {
        switch code {
        case "JPY", "KRW", "VND", "CLP", "ISK", "PYG", "UGX", "RWF", "XAF", "XOF", "XPF": return 0
        case "BHD", "KWD", "OMR", "JOD", "TND": return 3
        case "BTC": return 8
        default: return 2
        }
    }

    /// For the detector: could this lower-case ASCII word appear in a
    /// calculation? Three-letter words pass because they may be currency
    /// codes; `evaluate` settles that with the rate provider.
    static func isKnownWord(_ word: String) -> Bool {
        if functions[word] != nil || constant(word) != nil { return true }
        if isConversionKeyword(word) || word == "of" || word == "off" || word == "mod" { return true }
        if Units.byName[word] != nil || isUnitPrefixWord(word) || isAngleWord(word) { return true }
        if currencyNames[word] != nil { return true }
        return word.utf8.count == 3
    }
}
