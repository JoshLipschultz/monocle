import Foundation

/// What an OpenSearch description document says about a search engine.
public struct OpenSearchDescription: Sendable, Equatable {
    public var shortName: String
    public var longName: String?
    public var summary: String?
    /// The HTML results template with every parameter except `{searchTerms}`
    /// already resolved.
    public var urlTemplate: String
    public var suggestionsTemplate: String?
    /// The first `<Image>` URL, as written in the document (never fetched).
    public var imageURL: String?

    /// A keyword guess from the short name: its first word, lowercased,
    /// letters and digits only ("Stack Overflow" -> "stack"). May be empty or
    /// taken; validate before saving.
    public var suggestedKeyword: String {
        let first = shortName.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).first
        return first.map(String.init) ?? ""
    }

    /// The engine this document describes. The caller supplies the keyword
    /// (after validating it) and may supply an id.
    public func engine(keyword: String, id: String = UUID().uuidString) -> SearchEngine {
        SearchEngine(
            id: id, keyword: SearchValidation.normalizedKeyword(keyword), name: shortName,
            urlTemplate: urlTemplate, suggestionsTemplate: suggestionsTemplate, iconHint: imageURL)
    }
}

public enum OpenSearchError: Error, Equatable, Sendable {
    case empty
    /// Larger than `OpenSearchParser.maxDocumentBytes`.
    case tooLarge
    /// Declares a DTD or entities; refused rather than expanded.
    case containsEntityDeclarations
    case malformedXML(String)
    /// The root element is not `OpenSearchDescription`.
    case notOpenSearch
    case missingShortName
    /// No GET `text/html` results `<Url>` with a template.
    case noSearchURL
    case invalidTemplate(SearchTemplateError)
    /// A required template parameter SearchKit has no value for.
    case unsupportedParameter(String)
    /// Not UTF-8 (or an ASCII-compatible single-byte encoding) or UTF-16:
    /// the detected or declared encoding. Refused because the DTD check is
    /// only made in those encodings.
    case unsupportedEncoding(String)
}

/// Parses an OpenSearch 1.1 description document from bytes already in hand.
/// SearchKit never fetches the document, its images or anything it links to,
/// and external entities are never resolved.
public enum OpenSearchParser {
    public static let maxDocumentBytes = 1 << 20

    public static func parse(_ data: Data) throws(OpenSearchError) -> OpenSearchDescription {
        guard !data.isEmpty else { throw .empty }
        guard data.count <= maxDocumentBytes else { throw .tooLarge }
        // Only encodings the DTD check below can see through are accepted.
        try checkEncoding(data)
        // DTDs and entity declarations have no place in these documents and
        // are the vector for entity-expansion attacks: refuse outright.
        // Checked on the raw bytes in UTF-8 and both UTF-16 byte orders; the
        // parser delegate catches any declaration that still gets through.
        for marker in ["<!DOCTYPE", "<!ENTITY"] {
            for encoding in [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian] {
                if let needle = marker.data(using: encoding), data.range(of: needle) != nil {
                    throw .containsEntityDeclarations
                }
            }
        }

        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        let ok = parser.parse()
        if delegate.sawDeclaration { throw .containsEntityDeclarations }
        if delegate.wrongRoot { throw .notOpenSearch }
        guard ok else {
            throw .malformedXML(parser.parserError?.localizedDescription ?? "unknown error")
        }
        guard delegate.sawRoot else { throw .notOpenSearch }

        let shortName = collapse(delegate.shortName)
        guard !shortName.isEmpty else { throw .missingShortName }

        // The first usable candidate of each kind wins. A candidate that
        // needs a parameter SearchKit cannot supply, or whose template does
        // not compile (too long, too many placeholders, bad host …), is
        // skipped; if no results candidate is usable the first one's error
        // is reported. An unusable suggestions template is never fatal.
        var resolvedTemplate: String?
        var resolvedSuggestions: String?
        var firstError: OpenSearchError?
        for url in delegate.urls {
            guard url.method == "get", !url.template.isEmpty else { continue }
            let isResults = url.rel.isEmpty || url.rel.contains("results")
            let isSuggestions = url.rel.contains("suggestions")
            switch url.mediaType {
            case "text/html", "application/xhtml+xml":
                guard resolvedTemplate == nil, isResults else { continue }
                do {
                    resolvedTemplate = try usable(url)
                } catch {
                    if firstError == nil { firstError = error }
                }
            case "application/x-suggestions+json", "application/json":
                guard resolvedSuggestions == nil, isResults || isSuggestions else { continue }
                resolvedSuggestions = try? usable(url)
            default:
                break
            }
        }
        guard let resolved = resolvedTemplate else { throw firstError ?? .noSearchURL }

        let image = delegate.images.map(collapse).first { !$0.isEmpty }
        let longName = collapse(delegate.longName)
        let summary = collapse(delegate.summary)
        return OpenSearchDescription(
            shortName: shortName,
            longName: longName.isEmpty ? nil : longName,
            summary: summary.isEmpty ? nil : summary,
            urlTemplate: resolved,
            suggestionsTemplate: resolvedSuggestions,
            imageURL: image)
    }

    /// Replaces every OpenSearch template parameter except `{searchTerms}`
    /// with a fixed value: encodings are UTF-8, paging starts at 1, `count`
    /// is 20, `language` is `*`; optional parameters (`{name?}`) that are
    /// not known become empty. An unknown required parameter is an error.
    public static func resolveParameters(_ template: String) throws(OpenSearchError) -> String {
        var out = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else {
                throw .invalidTemplate(.unbalancedBrace)
            }
            var name = String(rest[rest.index(after: open)..<close])
            let optional = name.hasSuffix("?")
            if optional { name.removeLast() }
            switch name {
            case "searchTerms": out += SearchTemplate.placeholder
            case "inputEncoding", "outputEncoding": out += "UTF-8"
            case "startPage", "startIndex": out += optional ? "" : "1"
            case "count": out += optional ? "" : "20"
            case "language": out += optional ? "" : "*"
            default:
                guard optional else { throw .unsupportedParameter(name) }
            }
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        return out
    }

    /// Encoding labels accepted in the XML declaration, by what the first
    /// bytes look like. Every "ASCII" one keeps ASCII bytes as themselves,
    /// so `<!DOCTYPE` cannot hide from the byte scan.
    private static let asciiLabels: Set<String> = [
        "utf-8", "utf8", "us-ascii", "ascii", "iso-8859-1", "latin1", "windows-1252",
    ]
    private static let utf16Labels: Set<String> = ["utf-16", "utf-16le", "utf-16be"]

    /// Throws unless the document is UTF-8/ASCII-compatible or UTF-16, judged
    /// by its first bytes and by every `encoding` label in its XML
    /// declaration. What the XML parser would do with any other encoding is
    /// not something SearchKit relies on.
    private static func checkEncoding(_ data: Data) throws(OpenSearchError) {
        let head = [UInt8](data.prefix(1024))
        func starts(_ prefix: [UInt8]) -> Bool { head.starts(with: prefix) }
        // UTF-32 first: its little-endian BOM begins with the UTF-16 one.
        if starts([0x00, 0x00, 0xFE, 0xFF]) || starts([0xFF, 0xFE, 0x00, 0x00])
            || starts([0x00, 0x00, 0xFF, 0xFE]) || starts([0xFE, 0xFF, 0x00, 0x00])
            || starts([0x00, 0x00, 0x00]) || (head.count >= 4 && head[1] == 0 && head[2] == 0 && head[3] == 0) {
            throw .unsupportedEncoding("UTF-32")
        }
        let utf16 = starts([0xFE, 0xFF]) || starts([0xFF, 0xFE])
            || (head.count >= 2 && (head[0] == 0) != (head[1] == 0))
        // The declaration is ASCII in every accepted encoding: drop the BOM
        // and, for UTF-16, the zero bytes, and read it as ASCII.
        var ascii = head[...]
        if utf16 {
            if starts([0xFE, 0xFF]) || starts([0xFF, 0xFE]) { ascii = ascii.dropFirst(2) }
            // Markup in UTF-16 starts with ASCII characters, so zero and
            // non-zero bytes strictly alternate. Anything else (the unusual
            // UCS-4 byte orders, `00 3C 00 00`) is not UTF-16.
            let lead = Array(ascii.prefix(4))
            guard lead.count == 4, (lead[0] == 0) != (lead[1] == 0), (lead[0] == 0) == (lead[2] == 0),
                  (lead[1] == 0) == (lead[3] == 0) else {
                throw .malformedXML("not UTF-8 or UTF-16 markup")
            }
            ascii = ArraySlice(ascii.filter { $0 != 0 })
        } else if starts([0xEF, 0xBB, 0xBF]) {
            ascii = ascii.dropFirst(3)
        }
        let isSpace: (UInt8) -> Bool = { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
        guard let first = ascii.first(where: { !isSpace($0) }) else { throw .malformedXML("no element") }
        guard first == UInt8(ascii: "<") else {
            // Not markup in any accepted encoding (plain text, EBCDIC, …).
            throw .malformedXML("document does not start with \"<\"")
        }
        guard ascii.starts(with: Array("<?xml".utf8)) else { return }   // no declaration: UTF-8 or UTF-16
        let text = String(decoding: ascii, as: UTF8.self)
        guard let end = text.range(of: "?>") else { throw .malformedXML("unterminated XML declaration") }
        let lowered = text[..<end.lowerBound].lowercased()
        var declaration = Substring(lowered)
        let allowed = utf16 ? utf16Labels : asciiLabels
        while let r = declaration.range(of: "encoding") {
            var rest = declaration[r.upperBound...].drop(while: { $0.isWhitespace })
            guard rest.first == "=" else { throw .unsupportedEncoding("unreadable declaration") }
            rest = rest.dropFirst().drop(while: { $0.isWhitespace })
            guard let quote = rest.first, quote == "\"" || quote == "'",
                  let close = rest.dropFirst().firstIndex(of: quote) else {
                throw .unsupportedEncoding("unreadable declaration")
            }
            let label = String(rest[rest.index(after: rest.startIndex)..<close])
            guard allowed.contains(label) else { throw .unsupportedEncoding(label) }
            declaration = rest[rest.index(after: close)...]
        }
    }

    /// The candidate's template with parameters resolved, if it compiles.
    private static func usable(_ url: URLElement) throws(OpenSearchError) -> String {
        // Nothing this long can compile; refuse before building anything.
        guard url.template.utf8.count <= SearchTemplate.maxTemplateBytes * 4 else {
            throw .invalidTemplate(.tooLong)
        }
        let resolved = try resolveParameters(url.fullTemplate)
        do { _ = try SearchTemplate(resolved) } catch { throw .invalidTemplate(error) }
        return resolved
    }

    private static func collapse(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private struct URLElement {
        var type = ""
        var template = ""
        var method = "get"
        var rel = ""
        var params: [(name: String, value: String)] = []

        /// The media type without parameters ("text/html; charset=UTF-8").
        var mediaType: String {
            let base = type.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            return base.trimmingCharacters(in: .whitespaces)
        }

        /// The template with any `<Param>` children appended to the query
        /// (before a `#fragment`, if there is one). Names and the literal
        /// parts of values are form-encoded, so a value cannot add query
        /// items or a fragment; `{placeholders}` are kept as written.
        var fullTemplate: String {
            guard !params.isEmpty else { return template }
            var head = Substring(template)
            var fragment = Substring()
            if let hash = template.firstIndex(of: "#") {
                head = template[..<hash]
                fragment = template[hash...]
            }
            var t = String(head)
            var separator: Character? = t.contains("?") ? (t.hasSuffix("?") || t.hasSuffix("&") ? nil : "&") : "?"
            for p in params {
                if let separator { t.append(separator) }
                t += Self.formEncoded(p.name, keepingPlaceholders: false) + "="
                    + Self.formEncoded(p.value, keepingPlaceholders: true)
                separator = "&"
            }
            return t + fragment
        }

        private static func formEncoded(_ text: String, keepingPlaceholders: Bool) -> String {
            let hex = Array("0123456789ABCDEF".utf8)
            var out: [UInt8] = []
            var inPlaceholder = false
            let bytes = Array(text.utf8)
            // Found once, so the pass stays linear: a "{" opens a placeholder
            // only if some "}" follows it.
            let lastClose = keepingPlaceholders ? (bytes.lastIndex(of: UInt8(ascii: "}")) ?? -1) : -1
            for (i, b) in bytes.enumerated() {
                if keepingPlaceholders {
                    if !inPlaceholder, b == UInt8(ascii: "{"), i < lastClose {
                        inPlaceholder = true
                    }
                    if inPlaceholder {
                        out.append(b)
                        if b == UInt8(ascii: "}") { inPlaceholder = false }
                        continue
                    }
                }
                let unreserved = (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A) || (b >= 0x30 && b <= 0x39)
                    || b == 0x2D || b == 0x2E || b == 0x5F || b == 0x7E
                if unreserved {
                    out.append(b)
                } else if b == 0x20 {
                    out.append(UInt8(ascii: "+"))
                } else {
                    out += [UInt8(ascii: "%"), hex[Int(b >> 4)], hex[Int(b & 0x0F)]]
                }
            }
            return String(decoding: out, as: UTF8.self)
        }
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var depth = 0
        var sawRoot = false
        var wrongRoot = false
        var sawDeclaration = false
        var shortName = ""
        var longName = ""
        var summary = ""
        var images: [String] = []
        var urls: [URLElement] = []
        private var current: String?
        private var text = ""

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?, attributes: [String: String]
        ) {
            depth += 1
            if depth == 1 {
                if elementName == "OpenSearchDescription" {
                    sawRoot = true
                } else {
                    wrongRoot = true
                    parser.abortParsing()
                }
                return
            }
            if depth == 2 {
                switch elementName {
                case "ShortName", "LongName", "Description", "Image":
                    current = elementName
                    text = ""
                case "Url":
                    var url = URLElement()
                    url.type = (attributes["type"] ?? "").trimmingCharacters(in: .whitespaces).lowercased()
                    url.template = (attributes["template"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    url.method = (attributes["method"] ?? "get").trimmingCharacters(in: .whitespaces).lowercased()
                    url.rel = (attributes["rel"] ?? "").lowercased()
                    urls.append(url)
                default:
                    break
                }
            } else if depth == 3, elementName == "Param", !urls.isEmpty,
                      let name = attributes["name"], !name.isEmpty {
                urls[urls.count - 1].params.append((name, attributes["value"] ?? ""))
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            // Names and descriptions are short: runaway text is cut at 4096
            // bytes. An `<Image>` is kept whole (inline `data:` icons run to
            // kilobytes; the document itself is capped at 1 MB), since a
            // prefix of an image URL would be a corrupt icon hint.
            guard let current else { return }
            if current == "Image" {
                text += string
            } else if text.utf8.count < 4096 {
                text += string.prefix(4096)
            }
        }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            if depth == 2, let c = current, c == elementName {
                switch c {
                case "ShortName": if shortName.isEmpty { shortName = text }
                case "LongName": if longName.isEmpty { longName = text }
                case "Description": if summary.isEmpty { summary = text }
                case "Image": images.append(text)
                default: break
                }
                current = nil
            }
            depth -= 1
        }

        // Any DTD content that slipped past the byte pre-check (e.g. UTF-16).
        func parser(
            _ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?
        ) {
            sawDeclaration = true
            parser.abortParsing()
        }

        func parser(
            _ parser: XMLParser, foundExternalEntityDeclarationWithName name: String,
            publicID: String?, systemID: String?
        ) {
            sawDeclaration = true
            parser.abortParsing()
        }

        func parser(
            _ parser: XMLParser, foundElementDeclarationWithName elementName: String, model: String
        ) {
            sawDeclaration = true
            parser.abortParsing()
        }

        func parser(
            _ parser: XMLParser, foundAttributeDeclarationWithName attributeName: String,
            forElement elementName: String, type: String?, defaultValue: String?
        ) {
            sawDeclaration = true
            parser.abortParsing()
        }

        func parser(
            _ parser: XMLParser, foundNotationDeclarationWithName name: String,
            publicID: String?, systemID: String?
        ) {
            sawDeclaration = true
            parser.abortParsing()
        }

        func parser(
            _ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String,
            publicID: String?, systemID: String?, notationName: String?
        ) {
            sawDeclaration = true
            parser.abortParsing()
        }

        func parser(
            _ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?
        ) -> Data? {
            sawDeclaration = true
            parser.abortParsing()
            return Data()
        }
    }
}
