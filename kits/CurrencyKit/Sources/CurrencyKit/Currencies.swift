import Foundation

/// Static facts about the currencies the kit knows by name: code, English
/// name, usual symbol and number of minor-unit digits.
///
/// The set is the currencies published as daily reference rates plus a few
/// other common ones. A `RateTable` may carry codes that are not listed
/// here; those still convert by code, they just have no name or symbol.
public enum CurrencyTable {

    public struct Info: Sendable, Equatable {
        /// ISO 4217 code, upper case.
        public let code: String
        /// English name, singular: "US dollar".
        public let name: String
        /// Usual symbol for display: "$", "€", "kr", "CHF".
        public let symbol: String
        /// Digits after the decimal point in everyday amounts (0 for JPY).
        public let minorUnits: Int
        /// Lower-case words and symbols that `CurrencyParser` accepts for
        /// this currency, in addition to its code and its name.
        public let aliases: [String]
    }

    /// Every known currency, sorted by code.
    public static let all: [Info] = entries.sorted { $0.code < $1.code }

    /// Facts for `code` (any casing), nil when the code is not listed.
    public static func info(for code: String) -> Info? {
        if let hit = byCode[code] { return hit }
        guard let upper = CurrencyCode.normalise(code) else { return nil }
        return byCode[upper]
    }

    /// Rounds `amount` to the currency's minor units, half away from zero:
    /// 2 places for most, 0 for JPY/KRW and similar, 2 for unlisted codes.
    /// For display only; keep unrounded values for further arithmetic.
    public static func rounded(_ amount: Decimal, code: String) -> Decimal {
        guard !amount.isNaN else { return amount }
        var input = amount
        var output = Decimal()
        NSDecimalRound(&output, &input, info(for: code)?.minorUnits ?? 2, .plain)
        return output
    }

    private static let byCode: [String: Info] = Dictionary(uniqueKeysWithValues: entries.map { ($0.code, $0) })

    private static func c(_ code: String, _ name: String, _ symbol: String, _ minorUnits: Int = 2,
                          _ aliases: [String]) -> Info {
        Info(code: code, name: name, symbol: symbol, minorUnits: minorUnits, aliases: aliases)
    }

    /// Order matters only for documentation; an alias may belong to exactly
    /// one currency (a test enforces this).
    ///
    /// Choices for ambiguous words and symbols, all deliberate:
    /// "$", "dollar", "buck" -> USD; "¥" and "yen" -> JPY (the yuan is "cn¥",
    /// "yuan", "rmb" or "元"); "£", "pound", "quid" -> GBP; "franc" -> CHF;
    /// "peso" -> MXN; "rupee" -> INR; "real" -> BRL; "lira" -> TRY;
    /// "won" -> KRW; "crown"/"krona" -> SEK. The bare symbol "kr" and the
    /// bare word "krone" are NOT accepted because Danish, Norwegian, Swedish
    /// and Icelandic currencies all share them.
    private static let entries: [Info] = [
        c("USD", "US dollar", "$", 2, ["$", "us$", "dollar", "us dollar", "american dollar", "buck"]),
        c("EUR", "euro", "€", 2, ["€", "euro"]),
        c("GBP", "pound sterling", "£", 2, ["£", "pound", "pound sterling", "british pound", "sterling", "quid"]),
        c("JPY", "Japanese yen", "¥", 0, ["¥", "円", "yen", "japanese yen"]),
        c("CHF", "Swiss franc", "CHF", 2, ["franc", "swiss franc", "sfr"]),
        c("AUD", "Australian dollar", "A$", 2, ["a$", "au$", "australian dollar", "aussie dollar"]),
        c("CAD", "Canadian dollar", "C$", 2, ["c$", "ca$", "canadian dollar", "loonie"]),
        c("NZD", "New Zealand dollar", "NZ$", 2, ["nz$", "new zealand dollar", "kiwi dollar"]),
        c("HKD", "Hong Kong dollar", "HK$", 2, ["hk$", "hong kong dollar"]),
        c("SGD", "Singapore dollar", "S$", 2, ["s$", "sg$", "singapore dollar"]),
        c("CNY", "Chinese yuan", "CN¥", 2, ["cn¥", "元", "yuan", "chinese yuan", "renminbi", "rmb"]),
        c("INR", "Indian rupee", "₹", 2, ["₹", "rupee", "indian rupee"]),
        c("KRW", "South Korean won", "₩", 0, ["₩", "won", "korean won", "south korean won"]),
        c("SEK", "Swedish krona", "kr", 2, ["krona", "kronor", "swedish krona", "swedish crown", "crown"]),
        c("NOK", "Norwegian krone", "kr", 2, ["norwegian krone", "norwegian kroner", "norwegian crown"]),
        c("DKK", "Danish krone", "kr", 2, ["danish krone", "danish kroner", "danish crown"]),
        c("ISK", "Icelandic króna", "kr", 0, ["icelandic krona", "icelandic króna", "icelandic crown"]),
        c("PLN", "Polish złoty", "zł", 2, ["zł", "zloty", "złoty", "polish zloty"]),
        c("CZK", "Czech koruna", "Kč", 2, ["kč", "koruna", "czech koruna", "czech crown"]),
        c("HUF", "Hungarian forint", "Ft", 2, ["ft", "forint", "hungarian forint"]),
        c("RON", "Romanian leu", "lei", 2, ["leu", "lei", "romanian leu"]),
        c("BGN", "Bulgarian lev", "лв", 2, ["лв", "lev", "leva", "bulgarian lev"]),
        c("TRY", "Turkish lira", "₺", 2, ["₺", "lira", "turkish lira"]),
        c("ILS", "Israeli new shekel", "₪", 2, ["₪", "shekel", "sheqel", "israeli shekel", "nis"]),
        c("BRL", "Brazilian real", "R$", 2, ["r$", "real", "reais", "brazilian real"]),
        c("MXN", "Mexican peso", "MX$", 2, ["mx$", "peso", "mexican peso"]),
        c("ZAR", "South African rand", "R", 2, ["rand", "south african rand"]),
        c("THB", "Thai baht", "฿", 2, ["฿", "baht", "thai baht"]),
        c("IDR", "Indonesian rupiah", "Rp", 2, ["rp", "rupiah", "indonesian rupiah"]),
        c("MYR", "Malaysian ringgit", "RM", 2, ["rm", "ringgit", "malaysian ringgit"]),
        c("PHP", "Philippine peso", "₱", 2, ["₱", "philippine peso", "piso"]),
        c("RUB", "Russian rouble", "₽", 2, ["₽", "ruble", "rouble", "russian ruble", "russian rouble"]),
        c("UAH", "Ukrainian hryvnia", "₴", 2, ["₴", "hryvnia", "ukrainian hryvnia"]),
        c("AED", "UAE dirham", "AED", 2, ["dirham", "uae dirham", "emirati dirham"]),
        c("SAR", "Saudi riyal", "SAR", 2, ["riyal", "saudi riyal"]),
        c("TWD", "New Taiwan dollar", "NT$", 2, ["nt$", "taiwan dollar", "new taiwan dollar"]),
        c("VND", "Vietnamese dong", "₫", 0, ["₫", "dong", "vietnamese dong"]),
        c("EGP", "Egyptian pound", "E£", 2, ["e£", "egyptian pound"]),
        c("ARS", "Argentine peso", "AR$", 2, ["ar$", "argentine peso"]),
        c("CLP", "Chilean peso", "CL$", 0, ["cl$", "chilean peso"]),
        c("COP", "Colombian peso", "CO$", 2, ["co$", "colombian peso"]),
        c("NGN", "Nigerian naira", "₦", 2, ["₦", "naira", "nigerian naira"]),
        c("PKR", "Pakistani rupee", "₨", 2, ["₨", "pakistani rupee"]),
    ]

    /// Alias -> code, with any alias claimed by more than one currency
    /// listed in `conflicts` (first claim wins). Built once on first use.
    static let aliasIndex: (map: [String: String], conflicts: [String]) = {
        var map: [String: String] = [:]
        var conflicts: [String] = []
        map.reserveCapacity(entries.count * 12)
        func add(_ alias: String, _ code: String) {
            if let existing = map[alias] {
                if existing != code { conflicts.append(alias) }
            } else {
                map[alias] = code
            }
        }
        for entry in entries {
            add(entry.code, entry.code)                 // "USD": fast path, no case folding
            add(entry.code.lowercased(), entry.code)    // "usd"
            for alias in entry.aliases + [entry.name.lowercased()] {
                add(alias, entry.code)
                // Plural of a word alias: "dollars", "euros", "pounds", "quids".
                if alias.utf8.count >= 4, let last = alias.unicodeScalars.last,
                   last.properties.isAlphabetic, last.isASCII, last != "s" {
                    add(alias + "s", entry.code)
                }
            }
        }
        return (map, conflicts)
    }()
}

/// Turns a piece of user text into an ISO currency code.
///
/// Accepts codes ("usd", "USD"), symbols ("$", "€", "£", "¥", "A$", "zł")
/// and common English names with plurals ("dollar", "dollars", "euros",
/// "quid", "yen", "swiss francs"), in any letter case and with surrounding
/// white space. See `CurrencyTable` for how ambiguous words are resolved.
public enum CurrencyParser {

    /// The code for `text`, or nil when it does not name a known currency.
    /// The text must be the currency alone ("usd", not "100 usd").
    ///
    /// Cost: one dictionary lookup when `text` is already trimmed and lower
    /// case (or an upper-case code); otherwise one trim and one lower-casing
    /// first. Inputs up to 15 UTF-8 bytes stay in Swift's inline string
    /// form, so the common case does not touch the heap. Input longer than
    /// 40 bytes is rejected without further work.
    public static func code(for text: String) -> String? {
        let map = CurrencyTable.aliasIndex.map
        if let hit = map[text] { return hit }
        guard !text.isEmpty, text.utf8.count <= 40 else { return nil }
        var folded = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let hit = map[folded] { return hit }
        // Collapse inner runs of white space: "swiss   francs".
        guard folded.contains(where: \.isWhitespace) else { return nil }
        folded = folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return map[folded]
    }
}
