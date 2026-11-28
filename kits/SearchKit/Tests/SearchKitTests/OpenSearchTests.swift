import Foundation
import Testing
@testable import SearchKit

@Suite struct OpenSearchTests {
    func doc(_ body: String, root: String = "OpenSearchDescription",
             ns: String = "xmlns=\"http://a9.com/-/spec/opensearch/1.1/\"") -> Data {
        Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<\(root) \(ns)>\(body)</\(root)>".utf8)
    }

    @Test func typicalDocument() throws {
        let d = try OpenSearchParser.parse(doc("""
            <ShortName>  Web
               Search </ShortName>
            <LongName>Example Web Search</LongName>
            <Description>Use Example.com to search the Web.</Description>
            <Tags>example web</Tags>
            <Image height="16" width="16" type="image/x-icon">https://example.com/favicon.ico</Image>
            <Image height="64" width="64" type="image/png">https://example.com/big.png</Image>
            <Url type="application/atom+xml" template="https://example.com/?q={searchTerms}&amp;format=atom"/>
            <Url type="application/x-suggestions+json" template="https://example.com/suggest?q={searchTerms}"/>
            <Url type="text/html" rel="self" template="https://example.com/self?q={searchTerms}"/>
            <Url type="text/html" template="https://example.com/search?q={searchTerms}&amp;pw={startPage?}&amp;ie={inputEncoding}&amp;l={language?}&amp;x={custom:thing?}"/>
            <InputEncoding>UTF-8</InputEncoding>
            """))
        #expect(d.shortName == "Web Search")
        #expect(d.longName == "Example Web Search")
        #expect(d.summary == "Use Example.com to search the Web.")
        #expect(d.urlTemplate == "https://example.com/search?q={searchTerms}&pw=&ie=UTF-8&l=&x=")
        #expect(d.suggestionsTemplate == "https://example.com/suggest?q={searchTerms}")
        #expect(d.imageURL == "https://example.com/favicon.ico")
        #expect(d.suggestedKeyword == "web")

        let engine = d.engine(keyword: " WS ", id: "ws")
        #expect(engine == SearchEngine(
            id: "ws", keyword: "ws", name: "Web Search",
            urlTemplate: "https://example.com/search?q={searchTerms}&pw=&ie=UTF-8&l=&x=",
            suggestionsTemplate: "https://example.com/suggest?q={searchTerms}",
            iconHint: "https://example.com/favicon.ico"))
        #expect(SearchValidation.validate(engine, others: DefaultEngines.all).isEmpty)
        let t = SearchTable(engines: [engine], fallbackIDs: [])
        #expect(t.results(for: "ws a b").first?.url?.absoluteString == "https://example.com/search?q=a+b&pw=&ie=UTF-8&l=&x=")
    }

    @Test func prefixedNamespaceAndParamChildren() throws {
        let d = try OpenSearchParser.parse(doc("""
            <os:ShortName>Moz</os:ShortName>
            <os:Url type="text/html" method="GET" template="https://moz.example/search">
              <os:Param name="q" value="{searchTerms}"/>
              <os:Param name="src" value="plugin"/>
            </os:Url>
            """, root: "os:OpenSearchDescription", ns: "xmlns:os=\"http://a9.com/-/spec/opensearch/1.1/\""))
        #expect(d.urlTemplate == "https://moz.example/search?q={searchTerms}&src=plugin")
        #expect(d.suggestionsTemplate == nil && d.imageURL == nil && d.longName == nil)
    }

    @Test func requiredParametersGetValues() throws {
        #expect(try OpenSearchParser.resolveParameters("https://a.b/?q={searchTerms}&p={startPage}&i={startIndex}&c={count}&l={language}&o={outputEncoding?}")
            == "https://a.b/?q={searchTerms}&p=1&i=1&c=20&l=*&o=UTF-8")
        #expect(throws: OpenSearchError.unsupportedParameter("geo:box")) {
            try OpenSearchParser.resolveParameters("https://a.b/?q={searchTerms}&b={geo:box}")
        }
        #expect(throws: OpenSearchError.invalidTemplate(.unbalancedBrace)) {
            try OpenSearchParser.resolveParameters("https://a.b/?q={searchTerms")
        }
    }

    @Test func brokenSuggestionsAreDropped() throws {
        let d = try OpenSearchParser.parse(doc("""
            <ShortName>S</ShortName>
            <Url type="application/x-suggestions+json" template="ftp://example.com/s?q={searchTerms}"/>
            <Url type="text/html" template="https://example.com/?q={searchTerms}"/>
            """))
        #expect(d.suggestionsTemplate == nil)
        #expect(d.suggestedKeyword == "s")
    }

    @Test func utf16Document() throws {
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-16\"?><OpenSearchDescription xmlns=\"http://a9.com/-/spec/opensearch/1.1/\"><ShortName>Ünï</ShortName><Url type=\"text/html\" template=\"https://example.com/?q={searchTerms}\"/></OpenSearchDescription>"
        let d = try OpenSearchParser.parse(xml.data(using: .utf16)!)
        #expect(d.shortName == "Ünï")
        #expect(d.suggestedKeyword == "ünï")
    }

    @Test func errors() {
        #expect(throws: OpenSearchError.empty) { try OpenSearchParser.parse(Data()) }
        #expect(throws: OpenSearchError.tooLarge) {
            try OpenSearchParser.parse(Data(count: OpenSearchParser.maxDocumentBytes + 1))
        }
        #expect(throws: OpenSearchError.notOpenSearch) {
            try OpenSearchParser.parse(Data("<html><body>404</body></html>".utf8))
        }
        #expect(throws: OpenSearchError.notOpenSearch) {
            try OpenSearchParser.parse(Data("<rss><ShortName>x</ShortName></rss>".utf8))
        }
        #expect(throws: OpenSearchError.missingShortName) {
            try OpenSearchParser.parse(doc("<Url type=\"text/html\" template=\"https://e.com/?q={searchTerms}\"/>"))
        }
        #expect(throws: OpenSearchError.missingShortName) {
            try OpenSearchParser.parse(doc("<ShortName>   </ShortName><Url type=\"text/html\" template=\"https://e.com/?q={searchTerms}\"/>"))
        }
        #expect(throws: OpenSearchError.noSearchURL) {
            try OpenSearchParser.parse(doc("<ShortName>x</ShortName>"))
        }
        #expect(throws: OpenSearchError.noSearchURL) {  // POST only
            try OpenSearchParser.parse(doc("<ShortName>x</ShortName><Url type=\"text/html\" method=\"post\" template=\"https://e.com/?q={searchTerms}\"/>"))
        }
        #expect(throws: OpenSearchError.noSearchURL) {  // wrong type / no template
            try OpenSearchParser.parse(doc("<ShortName>x</ShortName><Url type=\"application/rss+xml\" template=\"https://e.com/?q={searchTerms}\"/><Url type=\"text/html\"/>"))
        }
        #expect(throws: OpenSearchError.invalidTemplate(.missingPlaceholder)) {
            try OpenSearchParser.parse(doc("<ShortName>x</ShortName><Url type=\"text/html\" template=\"https://e.com/\"/>"))
        }
        #expect(throws: OpenSearchError.invalidTemplate(.unsupportedScheme("javascript"))) {
            try OpenSearchParser.parse(doc("<ShortName>x</ShortName><Url type=\"text/html\" template=\"javascript:alert('{searchTerms}')\"/>"))
        }
        #expect(throws: OpenSearchError.unsupportedParameter("mystery")) {
            try OpenSearchParser.parse(doc("<ShortName>x</ShortName><Url type=\"text/html\" template=\"https://e.com/?q={searchTerms}&amp;m={mystery}\"/>"))
        }
    }

    @Test func malformedXML() {
        for bad in ["<OpenSearchDescription><ShortName>x</OpenSearchDescription>", "not xml at all", "<", "\u{0}\u{1}\u{2}",
                    "<OpenSearchDescription><ShortName>x</ShortName>"] {
            do {
                _ = try OpenSearchParser.parse(Data(bad.utf8))
                Issue.record("expected failure for \(bad.debugDescription)")
            } catch {
                switch error {
                case .malformedXML, .notOpenSearch: break
                default: Issue.record("unexpected \(error) for \(bad.debugDescription)")
                }
            }
        }
    }

    @Test func entityDeclarationsAreRefused() {
        let bomb = """
            <?xml version="1.0"?>
            <!DOCTYPE lolz [<!ENTITY lol "lol"><!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">
            <!ENTITY xxe SYSTEM "file:///etc/passwd">]>
            <OpenSearchDescription><ShortName>&lol2;&xxe;</ShortName>
            <Url type="text/html" template="https://e.com/?q={searchTerms}"/></OpenSearchDescription>
            """
        #expect(throws: OpenSearchError.containsEntityDeclarations) { try OpenSearchParser.parse(Data(bomb.utf8)) }
        // Same in UTF-16, where the byte pre-check cannot see the markers.
        let wide = bomb.replacingOccurrences(of: "<?xml version=\"1.0\"?>", with: "<?xml version=\"1.0\" encoding=\"UTF-16\"?>")
        do {
            let d = try OpenSearchParser.parse(wide.data(using: .utf16)!)
            Issue.record("UTF-16 DTD document was accepted: \(d)")
        } catch {
            #expect(error == .containsEntityDeclarations, "\(error)")
        }
    }

    @Test func hugeTextIsBounded() throws {
        let d = try OpenSearchParser.parse(doc("<ShortName>\(String(repeating: "ab ", count: 100_000))</ShortName><Url type=\"text/html\" template=\"https://e.com/?q={searchTerms}\"/>"))
        #expect(d.shortName.utf8.count < 8192)
    }
}
