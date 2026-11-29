import CryptoKit
import Foundation

/// One way to rewrite a piece of held text (design/WAVE6.md, "text-actions"). The set is kept
/// deliberately small: each one is something people reach for weekly, and each says by
/// returning nil when it has nothing to offer, so the Tab list only shows rows that would change
/// the text.
///
/// Everything is pure and local: Foundation and CryptoKit, no AppKit, no pasteboard, nothing stored.
public enum TextTransform: String, CaseIterable, Sendable {
    case uppercase, lowercase, titleCase
    case camelCase, snakeCase, kebabCase
    case trimWhitespace
    case sortLines, removeDuplicateLines
    case urlEncode, urlDecode
    case base64Encode, base64Decode
    case prettyJSON, minifyJSON
    case count
    case sha256

    /// The row's title. The titles carry the words people type to find them ("upper", "json",
    /// "b64" for Base64, "hash"): the action list's matcher is a subsequence match on titles.
    public var title: String {
        switch self {
        case .uppercase: return "UPPERCASE"
        case .lowercase: return "lowercase"
        case .titleCase: return "Title Case"
        case .camelCase: return "camelCase"
        case .snakeCase: return "snake_case"
        case .kebabCase: return "kebab-case"
        case .trimWhitespace: return "Trim Whitespace"
        case .sortLines: return "Sort Lines"
        case .removeDuplicateLines: return "Remove Duplicate Lines"
        case .urlEncode: return "URL Encode"
        case .urlDecode: return "URL Decode"
        case .base64Encode: return "Base64 Encode"
        case .base64Decode: return "Base64 Decode"
        case .prettyJSON: return "Pretty-Print JSON"
        case .minifyJSON: return "Minify JSON"
        case .count: return "Count"
        case .sha256: return "SHA-256 Hash"
        }
    }

    /// An SF Symbol for the row.
    public var symbol: String {
        switch self {
        case .uppercase, .lowercase, .titleCase: return "textformat"
        case .camelCase, .snakeCase, .kebabCase: return "character.cursor.ibeam"
        case .trimWhitespace: return "scissors"
        case .sortLines: return "arrow.up.arrow.down"
        case .removeDuplicateLines: return "line.3.horizontal.decrease"
        case .urlEncode, .urlDecode: return "link"
        case .base64Encode, .base64Decode: return "lock.doc"
        case .prettyJSON, .minifyJSON: return "curlybraces"
        case .count: return "number"
        case .sha256: return "number.square"
        }
    }

    /// Whether the row can only be shown once its result is known: a decode that may fail, JSON
    /// that may not parse, a case change that may change nothing. Those are worked out when the
    /// list is built (each is one linear pass over text the app caps at 10,000 characters), so a
    /// row that would do nothing never shows. The rest wait until the row is drawn or run: their
    /// `mayApply` is exact, and Sort Lines in particular is decided by an in-order check (n
    /// comparisons, stopping at the first pair out of order) instead of the n log n sort.
    public var needsResultToDecide: Bool {
        switch self {
        case .uppercase, .lowercase, .titleCase, .camelCase, .snakeCase, .kebabCase, .urlDecode, .base64Decode,
             .prettyJSON, .minifyJSON, .trimWhitespace, .removeDuplicateLines:
            return true
        case .sortLines, .urlEncode, .base64Encode, .count, .sha256:
            return false
        }
    }

    /// Whether the transform may apply. Exact (true only when `apply` returns a result) for the
    /// transforms that do not `needsResultToDecide`; for the others a cheap pass that only rules
    /// text out. `locale` is the one `apply` will be given (Sort Lines' order depends on it).
    public func mayApply(to text: String, locale: Locale = .current) -> Bool {
        guard !text.isEmpty else { return false }
        switch self {
        case .uppercase:
            return TextTransform.containsScalar(text, ascii: { (0x61...0x7A).contains($0) }) { $0.properties.changesWhenUppercased }
        case .lowercase:
            return TextTransform.containsScalar(text, ascii: { (0x41...0x5A).contains($0) }) { $0.properties.changesWhenLowercased }
        case .titleCase:
            return TextTransform.containsScalar(text, ascii: { (0x41...0x5A).contains($0 & 0xDF) }) { $0.properties.isAlphabetic }
        case .camelCase, .snakeCase, .kebabCase:
            // A phrase of words: letters, digits, spaces and the separators the cases use. JSON,
            // a path or a sentence with punctuation is not a name to turn into code.
            guard text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "_" }) else { return false }
            return (2...8).contains(TextTransform.words(text).count)
        case .trimWhitespace:
            return text.first.map { $0.isWhitespace } == true || text.last.map { $0.isWhitespace } == true
        case .sortLines: return !TextTransform.linesAreInOrder(text, locale: locale)
        case .removeDuplicateLines: return TextTransform.lines(text).count >= 2
        case .urlEncode: return text.unicodeScalars.contains { !TextTransform.unreserved.contains($0) }
        case .urlDecode: return text.utf8.contains(UInt8(ascii: "%"))
        case .base64Encode: return true
        case .base64Decode:
            let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return s.count >= 4 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+/=-_".contains($0)) }
        case .prettyJSON, .minifyJSON:
            let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return (s.first == "{" && s.last == "}") || (s.first == "[" && s.last == "]")
        case .count, .sha256: return true
        }
    }

    /// The transformed text, or nil when the transform does not apply or would change nothing.
    /// `locale` drives case mapping (Turkish dotted I), line sorting and the Count summary.
    public func apply(to text: String, locale: Locale = .current) -> String? {
        guard mayApply(to: text, locale: locale) else { return nil }
        let out: String?
        switch self {
        case .uppercase: out = text.uppercased(with: locale)
        case .lowercase: out = text.lowercased(with: locale)
        case .titleCase: out = text.capitalized(with: locale)
        case .camelCase:
            let w = TextTransform.words(text)
            out = w.enumerated().map { i, word in
                let lower = word.lowercased(with: locale)
                return i == 0 ? lower : lower.prefix(1).uppercased(with: locale) + lower.dropFirst()
            }.joined()
        case .snakeCase: out = TextTransform.words(text).map { $0.lowercased(with: locale) }.joined(separator: "_")
        case .kebabCase: out = TextTransform.words(text).map { $0.lowercased(with: locale) }.joined(separator: "-")
        case .trimWhitespace: out = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .sortLines: out = TextTransform.sortedLines(text, locale: locale)
        case .removeDuplicateLines: out = TextTransform.withoutDuplicateLines(text)
        case .urlEncode: out = text.addingPercentEncoding(withAllowedCharacters: TextTransform.unreserved)
        case .urlDecode: out = text.removingPercentEncoding
        case .base64Encode: out = Data(text.utf8).base64EncodedString()
        case .base64Decode: out = TextTransform.base64Decoded(text)
        case .prettyJSON: out = JSONText.isJSON(text) ? JSONText.pretty(text) : nil
        case .minifyJSON: out = JSONText.isJSON(text) ? JSONText.minified(text) : nil
        case .count: return TextTransform.countSummary(text, locale: locale)
        case .sha256: return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        guard let out, out != text, !out.isEmpty else { return nil }
        return out
    }

    // MARK: Helpers

    /// RFC 3986's unreserved characters: everything else is percent-encoded, so the result is
    /// safe in a query value and a path segment alike.
    static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Whether `text` has a scalar passing `test`, read as bytes while it is ASCII (`ascii` is the
    /// same test for one byte). Case checks run on every Tab over up to 10,000 characters, and
    /// `Character`'s properties (grapheme breaking) cost about a millisecond there; this costs
    /// a few microseconds for ASCII text and one scalar pass otherwise.
    static func containsScalar(_ text: String, ascii: (UInt8) -> Bool, _ test: (Unicode.Scalar) -> Bool) -> Bool {
        for byte in text.utf8 {
            if byte >= 0x80 { return text.unicodeScalars.contains(where: test) }
            if ascii(byte) { return true }
        }
        return false
    }

    /// The words of a phrase for the programmer's cases: runs of letters and digits, split at
    /// spaces and punctuation ("hello-big world" is three words).
    static func words(_ text: String) -> [Substring] {
        text.split { !($0.isLetter || $0.isNumber) }
    }

    /// The lines of a text, without a final empty line after a trailing line break.
    static func lines(_ text: String) -> [Substring] {
        var parts = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if parts.count > 1, parts.last?.isEmpty == true { parts.removeLast() }
        return parts
    }

    /// The order Sort Lines uses: Finder's (`localizedStandardCompare`'s rules: numbers by
    /// value, case-insensitive), for `locale`.
    static func order(_ a: Substring, _ b: Substring, locale: Locale) -> ComparisonResult {
        a.compare(b, options: [.caseInsensitive, .numeric, .widthInsensitive, .forcedOrdering], range: nil, locale: locale)
    }

    /// Whether Sort Lines would leave the lines as they are: fewer than two, or each in order
    /// with the next. Stops at the first pair out of order, so unsorted text costs a few comparisons.
    static func linesAreInOrder(_ text: String, locale: Locale) -> Bool {
        var previous: Substring?
        for line in lines(text) {
            if let previous, order(previous, line, locale: locale) == .orderedDescending { return false }
            previous = line
        }
        return true
    }

    /// Lines sorted the way Finder sorts names (`localizedStandardCompare`'s rules: numbers by
    /// value, case-insensitive, for `locale`), equal lines keeping their order. A trailing line
    /// break is kept.
    static func sortedLines(_ text: String, locale: Locale) -> String {
        let parts = lines(text)
        let sorted = parts.enumerated().sorted { a, b in
            let order = order(a.element, b.element, locale: locale)
            return order == .orderedSame ? a.offset < b.offset : order == .orderedAscending
        }.map(\.element)
        return sorted.joined(separator: "\n") + (text.last?.isNewline == true ? "\n" : "")
    }

    /// The first occurrence of each line, in order. A trailing line break is kept.
    static func withoutDuplicateLines(_ text: String) -> String {
        var seen = Set<Substring>()
        let kept = lines(text).filter { seen.insert($0).inserted }
        return kept.joined(separator: "\n") + (text.last?.isNewline == true ? "\n" : "")
    }

    /// Base64 (standard or URL-safe alphabet) that decodes to text: valid UTF-8 with no control
    /// characters other than tabs and line breaks, so "test" (which decodes to bytes) is not offered.
    static func base64Decoded(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        if s.count % 4 != 0 { s += String(repeating: "=", count: 4 - s.count % 4) }
        guard let data = Data(base64Encoded: s), let decoded = String(data: data, encoding: .utf8), !decoded.isEmpty,
              !decoded.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && !"\n\r\t".unicodeScalars.contains($0) })
        else { return nil }
        return decoded
    }

    /// "24 words · 142 characters · 3 lines", numbers written for `locale`.
    public static func countSummary(_ text: String, locale: Locale = .current) -> String {
        var words = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in words += 1 }
        let characters = text.count
        let lineCount = text.isEmpty ? 0 : lines(text).count
        func part(_ n: Int, _ one: String, _ many: String) -> String {
            n.formatted(.number.locale(locale)) + " " + (n == 1 ? one : many)
        }
        return [part(words, "word", "words"), part(characters, "character", "characters"), part(lineCount, "line", "lines")]
            .joined(separator: " \u{00B7} ")
    }
}
