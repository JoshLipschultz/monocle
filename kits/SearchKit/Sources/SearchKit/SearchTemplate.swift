import Foundation

/// Why a URL template was rejected.
public enum SearchTemplateError: Error, Equatable, Sendable {
    case empty
    /// No `{searchTerms}` in the template.
    case missingPlaceholder
    /// A `{name}` other than `{searchTerms}`.
    case unknownPlaceholder(String)
    /// A `{` without `}` or the reverse.
    case unbalancedBrace
    /// Not `http://` or `https://` (the offending scheme, if one was found).
    case unsupportedScheme(String?)
    case missingHost
    /// `{searchTerms}` inside the scheme or host part.
    case placeholderInHost
    /// Whitespace/control characters, or the expanded template is not a URL.
    case invalidURL
}

/// A compiled URL template with one or more `{searchTerms}` placeholders.
///
/// Compilation validates the template once; `expand` is then a single
/// allocation (the output string) with no parsing, which is what makes it
/// usable per keystroke.
///
/// Encoding depends on where the placeholder sits:
/// - in the query string (after `?`): RFC 3986 unreserved characters are kept,
///   a space becomes `+`, everything else is `%XX` of its UTF-8 bytes
///   (so `+` -> `%2B`, `&` -> `%26`, `#` -> `%23`, `=` -> `%3D`);
/// - in the path or fragment: the same, except a space becomes `%20`
///   (and `/` becomes `%2F`, so a query never adds path segments).
/// Non-ASCII input is normalised to NFC before encoding.
public struct SearchTemplate: Sendable, Equatable {
    public static let placeholder = "{searchTerms}"

    public enum Context: Sendable, Equatable {
        case path, query, fragment
    }

    enum Segment: Sendable, Equatable {
        case literal([UInt8])
        case terms(Context)
    }

    /// The template text as validated (trimmed).
    public let raw: String
    let segments: [Segment]
    private let literalBytes: Int
    private let termCount: Int

    /// Where each `{searchTerms}` occurrence sits, in order.
    public var contexts: [Context] {
        segments.compactMap { if case .terms(let c) = $0 { c } else { nil } }
    }

    public init(_ template: String) throws(SearchTemplateError) {
        let raw = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw .empty }
        let bytes = Array(raw.utf8)
        for b in bytes where b <= 0x20 || b == 0x7F { throw .invalidURL }

        // Scheme.
        let lower = raw.lowercased()
        let schemeLength: Int
        if lower.hasPrefix("https://") {
            schemeLength = 8
        } else if lower.hasPrefix("http://") {
            schemeLength = 7
        } else if let r = raw.range(of: ":") {
            let scheme = String(raw[..<r.lowerBound])
            let looksLikeScheme = !scheme.isEmpty && scheme.utf8.allSatisfy {
                ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39)
                    || $0 == 0x2B || $0 == 0x2D || $0 == 0x2E
            }
            throw .unsupportedScheme(looksLikeScheme ? scheme.lowercased() : nil)
        } else {
            throw .unsupportedScheme(nil)
        }

        // Segments.
        var segments: [Segment] = []
        var literal: [UInt8] = []
        var context = Context.path
        var inAuthority = true
        var authorityLength = 0
        var termCount = 0
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == UInt8(ascii: "{") {
                guard let close = bytes[i...].firstIndex(of: UInt8(ascii: "}")) else { throw .unbalancedBrace }
                let name = String(decoding: bytes[(i + 1)..<close], as: UTF8.self)
                guard name == "searchTerms" else {
                    if name.contains("{") { throw .unbalancedBrace }
                    throw .unknownPlaceholder(name)
                }
                if inAuthority { throw .placeholderInHost }
                if !literal.isEmpty { segments.append(.literal(literal)); literal = [] }
                segments.append(.terms(context))
                termCount += 1
                i = close + 1
                continue
            }
            if b == UInt8(ascii: "}") { throw .unbalancedBrace }
            if i >= schemeLength {
                if b == UInt8(ascii: "#") {
                    context = .fragment
                    inAuthority = false
                } else if b == UInt8(ascii: "?") {
                    if context == .path { context = .query }
                    inAuthority = false
                } else if b == UInt8(ascii: "/") {
                    inAuthority = false
                } else if inAuthority {
                    authorityLength += 1
                }
            }
            literal.append(b)
            i += 1
        }
        if !literal.isEmpty { segments.append(.literal(literal)) }
        guard authorityLength > 0 else { throw .missingHost }
        guard termCount > 0 else { throw .missingPlaceholder }

        self.raw = raw
        self.segments = segments
        self.termCount = termCount
        self.literalBytes = bytes.count - termCount * Self.placeholder.utf8.count

        guard let url = URL(string: expand("test")), let host = url.host, !host.isEmpty else {
            throw .invalidURL
        }
    }

    /// The URL string for `query`. One allocation; O(template + query bytes).
    public func expand(_ query: String) -> String {
        var query = query
        var ascii = true
        for b in query.utf8 where b >= 0x80 { ascii = false; break }
        if !ascii { query = query.precomposedStringWithCanonicalMapping }
        let capacity = literalBytes + termCount * query.utf8.count * 3
        return String(unsafeUninitializedCapacity: capacity) { buffer in
            var n = 0
            for segment in segments {
                switch segment {
                case .literal(let bytes):
                    for b in bytes { buffer[n] = b; n += 1 }
                case .terms(let context):
                    let plusForSpace = context == .query
                    for b in query.utf8 {
                        if Self.isUnreserved(b) {
                            buffer[n] = b; n += 1
                        } else if b == 0x20 && plusForSpace {
                            buffer[n] = UInt8(ascii: "+"); n += 1
                        } else {
                            buffer[n] = UInt8(ascii: "%")
                            buffer[n + 1] = Self.hex[Int(b >> 4)]
                            buffer[n + 2] = Self.hex[Int(b & 0x0F)]
                            n += 3
                        }
                    }
                }
            }
            return n
        }
    }

    /// The URL for `query`, or nil if Foundation rejects the expansion (not
    /// expected for a template that compiled).
    public func url(for query: String) -> URL? {
        URL(string: expand(query))
    }

    /// Rewrites the placeholder spellings other tools use (`%s`, `{query}`)
    /// to `{searchTerms}` and trims whitespace, so a pasted template works.
    /// Only applied when the template has no `{searchTerms}` already.
    public static func canonicalize(_ template: String) -> String {
        let t = template.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.contains(placeholder) { return t }
        if t.contains("{query}") { return t.replacingOccurrences(of: "{query}", with: placeholder) }
        if t.contains("%s") { return t.replacingOccurrences(of: "%s", with: placeholder) }
        return t
    }

    private static let hex: [UInt8] = Array("0123456789ABCDEF".utf8)

    @inline(__always)
    private static func isUnreserved(_ b: UInt8) -> Bool {
        (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A) || (b >= 0x30 && b <= 0x39)
            || b == 0x2D || b == 0x2E || b == 0x5F || b == 0x7E
    }
}
