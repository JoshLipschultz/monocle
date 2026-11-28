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
    /// Longer than `SearchTemplate.maxTemplateBytes`.
    case tooLong
    /// More than `SearchTemplate.maxPlaceholders` occurrences of `{searchTerms}`.
    case tooManyPlaceholders
    /// The host or port can never work (`example..com`, `:99999`,
    /// `999.999.999.999`, `[zz]`): the same rules `URLDetector` applies to a
    /// typed `http(s)://` address.
    case invalidHost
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
///
/// Literal template text is made URL-safe at compile time: characters that
/// are not legal in a URL (`[ ] | ^ " < > \ `` ` ``, non-ASCII, a `%` that
/// does not start an escape) are percent-encoded, and a non-ASCII host is
/// converted to punycode. The expansion is therefore always a strictly valid
/// URL and the query is encoded exactly once.
public struct SearchTemplate: Sendable, Equatable {
    public static let placeholder = "{searchTerms}"

    /// Longest template accepted, in UTF-8 bytes (after trimming).
    public static let maxTemplateBytes = 2048
    /// Most `{searchTerms}` occurrences accepted. Each one repeats the query,
    /// so together with `maxTemplateBytes` and `SearchTable.maxInputBytes`
    /// this bounds an expansion at about 55 KB (8 x 2048 x 3 for the query
    /// copies plus up to 2048 x 3 for literal text that needed encoding).
    public static let maxPlaceholders = 8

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
        // Checked before any other work: templates can come from a web
        // site's OpenSearch document.
        guard raw.utf8.count <= Self.maxTemplateBytes else { throw .tooLong }
        var bytes = Array(raw.utf8)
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

        // An internationalised host is converted to its ASCII (punycode) form
        // once, here, so expansion never has to.
        let authorityEnd = bytes[schemeLength...].firstIndex(where: {
            $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "?") || $0 == UInt8(ascii: "#")
        }) ?? bytes.count
        let authority = bytes[schemeLength..<authorityEnd]
        if authority.contains(where: { $0 >= 0x80 }), !authority.contains(UInt8(ascii: "{")) {
            guard let url = URL(string: String(decoding: bytes[..<authorityEnd], as: UTF8.self)),
                  url.absoluteString.utf8.allSatisfy({ $0 < 0x80 }) else { throw .invalidURL }
            bytes = Array(url.absoluteString.utf8) + bytes[authorityEnd...]
        }

        // Segments.
        var segments: [Segment] = []
        var literal: [UInt8] = []
        var context = Context.path
        var inAuthority = true
        var authorityLength = 0
        var termCount = 0
        var sawFragment = false
        var literalCount = 0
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
                if !literal.isEmpty { literalCount += literal.count; segments.append(.literal(literal)); literal = [] }
                segments.append(.terms(context))
                termCount += 1
                if termCount > Self.maxPlaceholders { throw .tooManyPlaceholders }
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
            // Literal characters that are not legal in a URL are percent-
            // encoded now. Otherwise `URL(string:)` would re-encode the whole
            // component at expansion time, including the "%" of the already
            // encoded query ("c%2B%2B" -> "c%252B%252B").
            var mustEncode = false
            if !inAuthority {
                switch b {
                case 0x80...,
                     UInt8(ascii: "["), UInt8(ascii: "]"), UInt8(ascii: "|"), UInt8(ascii: "^"),
                     UInt8(ascii: "\""), UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "\\"),
                     UInt8(ascii: "`"):
                    mustEncode = true
                case UInt8(ascii: "%"):
                    mustEncode = !(i + 2 < bytes.count && Self.isHex(bytes[i + 1]) && Self.isHex(bytes[i + 2]))
                case UInt8(ascii: "#"):
                    mustEncode = sawFragment   // a second "#" inside the fragment
                    sawFragment = true
                default:
                    break
                }
            }
            if mustEncode {
                literal.append(UInt8(ascii: "%"))
                literal.append(Self.hex[Int(b >> 4)])
                literal.append(Self.hex[Int(b & 0x0F)])
            } else {
                literal.append(b)
            }
            i += 1
        }
        if !literal.isEmpty { literalCount += literal.count; segments.append(.literal(literal)) }
        guard authorityLength > 0 else { throw .missingHost }
        guard termCount > 0 else { throw .missingPlaceholder }

        // The authority must pass the detector's explicit-scheme checks, so
        // validation and URL detection agree about what a host is.
        let hostEnd = bytes[schemeLength...].firstIndex(where: {
            $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "?") || $0 == UInt8(ascii: "#")
        }) ?? bytes.count
        guard URLDetector.detect(String(decoding: bytes[..<hostEnd], as: UTF8.self)) != nil else {
            throw .invalidHost
        }

        self.raw = raw
        self.segments = segments
        self.termCount = termCount
        self.literalBytes = literalCount

        // Self-check with an awkward query: Foundation must accept the
        // expansion exactly as written (nothing left for it to re-encode).
        let probe = expand("c++ \u{E9}&#%/?=")
        guard let url = URL(string: probe, encodingInvalidCharacters: false),
              url.absoluteString == probe, let host = url.host, !host.isEmpty else {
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
        URL(string: expand(query), encodingInvalidCharacters: false)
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
    private static func isHex(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
    }

    @inline(__always)
    private static func isUnreserved(_ b: UInt8) -> Bool {
        (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A) || (b >= 0x30 && b <= 0x39)
            || b == 0x2D || b == 0x2E || b == 0x5F || b == 0x7E
    }
}
