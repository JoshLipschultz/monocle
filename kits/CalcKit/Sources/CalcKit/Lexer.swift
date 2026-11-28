import Foundation

enum Token: Sendable {
    case number(Num)
    /// A word, lower-cased, plus the spelling as typed (for "Mb" vs "MB").
    case word(lower: String, raw: String)
    /// A currency symbol, already mapped to its ISO code.
    case currency(String)
    case plus, minus, star, slash, caret, percent, bang
    case lparen, rparen, comma, semicolon
    /// "->" or "→": same as the word "to".
    case arrow
    /// A bare "°" (degrees of angle).
    case degree
}

/// Turns the query into tokens. Returns nil for anything it does not
/// recognise; it never traps.
///
/// Cost: one pass over the Unicode scalars, one array of scalars and one of
/// tokens, plus a short string per number or word.
struct Lexer {
    static let maxScalars = 256
    /// More open parentheses than the parser's nesting limit can never be
    /// evaluated, so they are refused here. Two bits of `parenBits` each.
    static let maxParenDepth = Parser.maxDepth

    /// How a comma is read inside the innermost open parenthesis.
    private enum ParenMode: UInt64 {
        /// Not a multi-argument function: commas belong to numbers, as outside.
        case plain = 0
        /// Arguments of min/max/round/log written without spaces
        /// ("max(1,2)"): every comma separates arguments.
        case args = 1
        /// Arguments separated by ", " or ";" somewhere in the list
        /// ("max(1,234, 5,678)"): a glued comma followed by exactly three
        /// digits is a thousands separator.
        case groupedArgs = 2
    }

    private let s: [Unicode.Scalar]
    private let format: NumberFormat
    private var i = 0
    private var tokens: [Token] = []
    /// Two bits (a `ParenMode`) per open parenthesis, innermost lowest.
    private var parenBits: UInt64 = 0
    private var parenDepth = 0
    private var scratch: [UInt8] = []
    /// The input ended inside a number: digits, "e" and perhaps a sign, with the exponent's
    /// digits still to come ("1e", "2.5E-"). That number is left out of the tokens.
    private var endsInsideNumber = false

    /// `forced` is true when the query began with "=". `truncated` is true when the query
    /// ended in the middle of a number in scientific notation ("3*1e", "1e-"): the tokens stop
    /// before that number, so the parser sees an operand that is still to come, never the
    /// number times Euler's number.
    static func tokenize(_ query: String, format: NumberFormat) -> (tokens: [Token], forced: Bool, truncated: Bool)? {
        guard query.utf8.count <= maxScalars * 4 else { return nil }
        var scalars = Array(query.unicodeScalars)
        guard scalars.count <= maxScalars else { return nil }
        // A leading "=" forces maths mode; a trailing "=" is how people end a sum.
        var start = 0
        while start < scalars.count, NumberFormat.isSpace(scalars[start]) { start += 1 }
        var forced = false
        if start < scalars.count, scalars[start] == "=" {
            start += 1
            forced = true
        }
        var end = scalars.count
        while end > start, NumberFormat.isSpace(scalars[end - 1]) { end -= 1 }
        if end > start, scalars[end - 1] == "=" { end -= 1 }
        if start > 0 || end < scalars.count { scalars = Array(scalars[start..<end]) }
        var lexer = Lexer(s: scalars, format: format)
        return lexer.run() ? (lexer.tokens, forced, lexer.endsInsideNumber) : nil
    }

    private init(s: [Unicode.Scalar], format: NumberFormat) {
        self.s = s
        self.format = format
        tokens.reserveCapacity(s.count / 2 + 2)
        scratch.reserveCapacity(40)
    }

    private var parenMode: ParenMode {
        parenDepth > 0 ? (ParenMode(rawValue: parenBits & 3) ?? .plain) : .plain
    }

    private var inFunctionArgs: Bool { parenMode != .plain }

    /// The mode for a parenthesis opening at `open`, given the token before it.
    private func modeForParen(at open: Int) -> ParenMode {
        guard case .word(let lower, _)? = tokens.last else { return .plain }
        switch lower {
        case "min", "max", "round", "log": break
        default: return .plain  // not a function, or one that takes a single argument
        }
        // Does this argument list use ", " or ";" between arguments?
        var k = open + 1
        var nested = 0
        while k < s.count {
            let c = s[k]
            if c == "(" {
                nested += 1
            } else if c == ")" {
                if nested == 0 { break }
                nested -= 1
            } else if nested == 0 {
                if c == ";" { return .groupedArgs }
                if c == ",", k + 1 < s.count, NumberFormat.isSpace(s[k + 1]) { return .groupedArgs }
            }
            k += 1
        }
        return .args
    }

    @inline(__always)
    private func isDigit(_ c: Unicode.Scalar) -> Bool { c.value >= 0x30 && c.value <= 0x39 }

    @inline(__always)
    private func isASCIILetter(_ c: Unicode.Scalar) -> Bool {
        (c.value >= 0x41 && c.value <= 0x5A) || (c.value >= 0x61 && c.value <= 0x7A)
    }

    @inline(__always)
    private func isMicro(_ c: Unicode.Scalar) -> Bool { c.value == 0xB5 || c.value == 0x3BC }

    private func digitAt(_ k: Int) -> Bool { k < s.count && isDigit(s[k]) }

    private mutating func run() -> Bool {
        let n = s.count
        while i < n {
            let c = s[i]
            if NumberFormat.isSpace(c) { i += 1; continue }
            if isDigit(c) || (c == "." && digitAt(i + 1)) {
                // A number the input ends inside of is not a failure: the tokens so far stand.
                guard let num = lexNumber() else { return endsInsideNumber }
                tokens.append(.number(num))
                continue
            }
            if c == "," {
                if !inFunctionArgs, format.decimalByte == 0x2C, digitAt(i + 1) {
                    guard let num = lexNumber() else { return endsInsideNumber }
                    tokens.append(.number(num))
                } else if i == n - 1, !inFunctionArgs {
                    i += 1  // a comma just typed, digits still to come: "2+3,"
                } else {
                    tokens.append(.comma)
                    i += 1
                }
                continue
            }
            if isASCIILetter(c) || isMicro(c) {
                guard lexWord() else { return false }
                continue
            }
            if let code = Vocab.currencyCode(forSymbol: c) {
                tokens.append(.currency(code))
                i += 1
                continue
            }
            switch c {
            case "+": tokens.append(.plus)
            case "-", "\u{2212}", "\u{2013}":
                if c == "-", i + 1 < n, s[i + 1] == ">" {
                    tokens.append(.arrow)
                    i += 1
                } else {
                    tokens.append(.minus)
                }
            case "\u{2192}": tokens.append(.arrow)
            case "*":
                if i + 1 < n, s[i + 1] == "*" {
                    tokens.append(.caret)
                    i += 1
                } else {
                    tokens.append(.star)
                }
            case "\u{D7}", "\u{B7}", "\u{22C5}", "\u{2219}": tokens.append(.star)
            case "/", "\u{F7}", "\u{2215}": tokens.append(.slash)
            case "^": tokens.append(.caret)
            case "%": tokens.append(.percent)
            case "!": tokens.append(.bang)
            case ";": tokens.append(.semicolon)
            case "(":
                guard parenDepth < Lexer.maxParenDepth else { return false }
                parenBits = (parenBits << 2) | modeForParen(at: i).rawValue
                parenDepth += 1
                tokens.append(.lparen)
            case ")":
                if parenDepth > 0 {
                    parenBits >>= 2
                    parenDepth -= 1
                }
                tokens.append(.rparen)
            case "\u{3C0}":
                tokens.append(.word(lower: "pi", raw: "pi"))
            case "\u{221A}":
                tokens.append(.word(lower: "sqrt", raw: "sqrt"))
            case "\u{B0}":
                // "°c" / "°f" / "°k" are temperature units; a bare "°" is an angle.
                if i + 1 < n, isASCIILetter(s[i + 1]) {
                    guard lexWord() else { return false }
                    continue
                }
                tokens.append(.degree)
            default:
                return false
            }
            i += 1
        }
        return true
    }

    // MARK: Words

    /// Lower-cased ASCII (plus "°" and "µ") text of `s[from..<to]`.
    private mutating func text(_ from: Int, _ to: Int, lowercased: Bool) -> String {
        scratch.removeAll(keepingCapacity: true)
        for k in from..<to {
            let v = s[k].value
            if v < 0x80 {
                let b = UInt8(v)
                scratch.append(lowercased && b >= 0x41 && b <= 0x5A ? b | 0x20 : b)
            } else if v == 0xB0 {
                scratch.append(0xC2); scratch.append(0xB0)
            } else if v == 0xB5 || v == 0x3BC {
                scratch.append(0xC2); scratch.append(0xB5)
            } else if v == 0xB2 {
                scratch.append(0x32)
            } else if v == 0xB3 {
                scratch.append(0x33)
            }
        }
        return String(decoding: scratch, as: UTF8.self)
    }

    private mutating func lexWord() -> Bool {
        let n = s.count
        let start = i
        var j = i
        if s[j] == "\u{B0}" || isMicro(s[j]) { j += 1 }
        while j < n, isASCIILetter(s[j]) { j += 1 }
        guard j > start else { return false }
        var end = j
        var lower = text(start, j, lowercased: true)

        // "m2", "m²", "log2", "log10": digits belong to the word only when
        // the whole thing is a known name ("v2" stays an unknown "v").
        if j < n {
            var candidateEnd = j
            if s[j].value == 0xB2 || s[j].value == 0xB3 {
                candidateEnd = j + 1
            } else if isDigit(s[j]) {
                candidateEnd = j + 1
                if digitAt(j + 1), !digitAt(j + 2) { candidateEnd = j + 2 }
            }
            // Only when no further digit follows: "log20" is log 20, not
            // log2 of 0, and "log100" is log 100.
            while candidateEnd > j {
                if digitAt(candidateEnd) {
                    candidateEnd -= 1
                    continue
                }
                let candidate = text(start, candidateEnd, lowercased: true)
                if Vocab.functions[candidate] != nil || Units.byName[candidate] != nil {
                    lower = candidate
                    end = candidateEnd
                    break
                }
                candidateEnd -= 1
            }
        }
        // "km/h", "m/s", "ft/s", "mi/h".
        if end == j, j + 1 < n, s[j] == "/", isASCIILetter(s[j + 1]) {
            var k = j + 1
            while k < n, isASCIILetter(s[k]) { k += 1 }
            let candidate = text(start, k, lowercased: true)
            if Units.byName[candidate] != nil {
                lower = candidate
                end = k
            }
        }
        let raw = text(start, end, lowercased: false)
        tokens.append(.word(lower: lower, raw: raw))
        i = end
        return true
    }

    // MARK: Numbers

    /// Reads a number starting at `i`: digits with "." and "," (and, for
    /// formats that group with spaces or apostrophes, those between digit
    /// groups), then an optional exponent.
    ///
    /// Which separator is the decimal point:
    /// - both "." and "," present: the one that comes last ("1,234.5", "1.234,5");
    /// - one kind, once: the format's decimal separator is a decimal point;
    ///   the other one is a thousands separator when exactly three digits
    ///   follow ("1,234" is 1234), otherwise a decimal point ("1,5" is 1.5);
    /// - one kind, several times: thousands separators ("1,234,567").
    /// Inside the parentheses of min/max/round/log a comma separates
    /// arguments, unless the list is spaced (see `ParenMode`).
    private mutating func lexNumber() -> Num? {
        let n = s.count
        scratch.removeAll(keepingCapacity: true)
        var j = i
        var sawSeparator = false
        let mode = parenMode
        scan: while j < n {
            let c = s[j]
            if isDigit(c) {
                scratch.append(UInt8(c.value))
                j += 1
                continue
            }
            let prevDigit = (scratch.last.map { $0 >= 0x30 && $0 <= 0x39 }) ?? false
            if c == "." || c == "," {
                let nextDigit = digitAt(j + 1)
                if c == ",", mode != .plain {
                    if format.decimalByte == 0x2C {
                        if !(prevDigit && nextDigit) { break scan }
                    } else if mode == .args {
                        break scan
                    } else {
                        // Thousands group only: "1,234" / "12,345,678", never "1,2" or "0,500".
                        let firstGroupOK = sawSeparator
                            ? !scratch.contains(0x2E)
                            : (scratch.count >= 1 && scratch.count <= 3 && scratch[0] != 0x30)
                        guard firstGroupOK, digitAt(j + 1), digitAt(j + 2), digitAt(j + 3), !digitAt(j + 4) else {
                            break scan
                        }
                    }
                }
                if nextDigit {
                    scratch.append(UInt8(c.value))
                    sawSeparator = true
                    j += 1
                    continue
                }
                if prevDigit, c == "." || (format.decimalByte == 0x2C && !inFunctionArgs) {
                    scratch.append(UInt8(c.value))  // trailing separator: "2."
                    j += 1
                }
                break scan
            }
            if prevDigit, !sawSeparator, isGroupingGap(c),
               digitAt(j + 1), digitAt(j + 2), digitAt(j + 3), !digitAt(j + 4) {
                j += 1  // "1 234" / "1'234" in formats that group that way
                continue
            }
            break scan
        }
        guard var text = cleanedNumber() else { return nil }
        var digits = 0
        for b in scratch where b >= 0x30 && b <= 0x39 { digits += 1 }

        // Exponent: only when "e" is glued to the digits and followed by digits.
        var exponent = 0
        if j < n, s[j] == "e" || s[j] == "E" {
            var k = j + 1
            var negative = false
            if k < n, s[k] == "+" || s[k] == "-" || s[k] == "\u{2212}" {
                negative = s[k] != "+"
                k += 1
            }
            if digitAt(k) {
                var count = 0
                while digitAt(k) {
                    if count < 4 { exponent = exponent * 10 + Int(s[k].value - 0x30) }
                    count += 1
                    k += 1
                }
                guard count <= 4 else { return nil }
                if negative { exponent = -exponent }
                text += "e\(exponent)"
                j = k
            } else if k == n {
                // "1e", "2e", "1e-": the digits, a glued "e" (and a sign) and then the end of
                // the input. This is scientific notation being typed, on its way to "1e3" or
                // "1e-3", not the number times Euler's number: reading it that way would
                // flash 2.718… for one keystroke. The number is incomplete, so it is left out
                // and the rest of the input stands as it would without it. ("2 e", with a
                // space, and "2e" followed by anything else still mean 2 × e, as "2pi" does.)
                endsInsideNumber = true
                i = n
                return nil
            }
        }
        i = j
        guard let d = Double(text), d.isFinite else { return nil }
        var dec: Decimal?
        if digits <= 38, abs(exponent) <= 60 {
            dec = Decimal(string: text)
        }
        return Num(d: d, dec: dec, exact: true).checked()
    }

    private func isGroupingGap(_ c: Unicode.Scalar) -> Bool {
        if format.groupingIsSpace { return NumberFormat.isSpace(c) }
        if format.groupingIsApostrophe { return c == "'" || c == "\u{2019}" }
        return false
    }

    /// Interprets the digits and separators collected in `scratch` and
    /// returns plain "1234.5" text, or nil when the separators make no sense
    /// ("1.2.3.4").
    private func cleanedNumber() -> String? {
        let buf = scratch
        var dots = 0, commas = 0, lastDot = -1, lastComma = -1
        for (k, b) in buf.enumerated() {
            if b == 0x2E { dots += 1; lastDot = k }
            if b == 0x2C { commas += 1; lastComma = k }
        }
        var decimalIndex = -1
        if dots > 0 && commas > 0 {
            let decimalIsDot = lastDot > lastComma
            guard (decimalIsDot ? dots : commas) == 1 else { return nil }
            decimalIndex = decimalIsDot ? lastDot : lastComma
            guard validGrouping(buf[0..<decimalIndex], separator: decimalIsDot ? 0x2C : 0x2E) else { return nil }
        } else if dots + commas > 0 {
            let sep: UInt8 = dots > 0 ? 0x2E : 0x2C
            let count = dots + commas
            let last = dots > 0 ? lastDot : lastComma
            if count == 1 {
                if sep == format.decimalByte || !validGrouping(buf[...], separator: sep) {
                    decimalIndex = last
                }
            } else {
                guard validGrouping(buf[...], separator: sep) else { return nil }
            }
        }
        var out: [UInt8] = []
        out.reserveCapacity(buf.count + 2)
        for (k, b) in buf.enumerated() {
            if b >= 0x30 && b <= 0x39 {
                out.append(b)
            } else if k == decimalIndex {
                if out.isEmpty { out.append(0x30) }
                if k + 1 < buf.count { out.append(0x2E) }
            }
        }
        guard !out.isEmpty else { return nil }
        return String(decoding: out, as: UTF8.self)
    }

    /// Thousands grouping: one to three digits not starting with 0, then
    /// groups of exactly three ("0,125" is a decimal, not 125). A format
    /// with Indian grouping also accepts "12,34,567": groups of two, then a
    /// final group of three.
    private func validGrouping(_ part: ArraySlice<UInt8>, separator: UInt8) -> Bool {
        var groupLength = 0
        var groups = 0          // groups closed by a separator so far
        var western = true      // every group after the first has three digits
        var indian = format.usesIndianGrouping  // first 1-2 digits, then twos
        if part.first == 0x30 { return false }
        for b in part {
            if b == separator {
                if groups == 0 {
                    guard groupLength >= 1 && groupLength <= 3 else { return false }
                    if groupLength > 2 { indian = false }
                } else {
                    if groupLength != 3 { western = false }
                    if groupLength != 2 { indian = false }
                }
                guard western || indian else { return false }
                groups += 1
                groupLength = 0
            } else if b >= 0x30 && b <= 0x39 {
                groupLength += 1
            } else {
                return false
            }
        }
        if groups == 0 { return true }
        return groupLength == 3 && (western || indian)
    }
}
