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
}

/// Parses an OpenSearch 1.1 description document from bytes already in hand.
/// SearchKit never fetches the document, its images or anything it links to,
/// and external entities are never resolved.
public enum OpenSearchParser {
    public static let maxDocumentBytes = 1 << 20

    public static func parse(_ data: Data) throws(OpenSearchError) -> OpenSearchDescription {
        guard !data.isEmpty else { throw .empty }
        guard data.count <= maxDocumentBytes else { throw .tooLarge }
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

        var searchTemplate: String?
        var suggestions: String?
        for url in delegate.urls {
            guard url.method == "get", !url.template.isEmpty else { continue }
            let isResults = url.rel.isEmpty || url.rel.contains("results")
            let isSuggestions = url.rel.contains("suggestions")
            switch url.mediaType {
            case "text/html", "application/xhtml+xml":
                if searchTemplate == nil && isResults { searchTemplate = url.fullTemplate }
            case "application/x-suggestions+json", "application/json":
                if suggestions == nil && (isResults || isSuggestions) { suggestions = url.fullTemplate }
            default:
                break
            }
        }
        guard let rawTemplate = searchTemplate else { throw .noSearchURL }
        let resolved = try resolveParameters(rawTemplate)
        do { _ = try SearchTemplate(resolved) } catch { throw .invalidTemplate(error) }

        // A broken suggestions template is dropped, not fatal.
        var resolvedSuggestions: String?
        if let s = suggestions, let r = try? resolveParameters(s), (try? SearchTemplate(r)) != nil {
            resolvedSuggestions = r
        }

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
            for (i, b) in bytes.enumerated() {
                if keepingPlaceholders {
                    if !inPlaceholder, b == UInt8(ascii: "{"), bytes[i...].contains(UInt8(ascii: "}")) {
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
