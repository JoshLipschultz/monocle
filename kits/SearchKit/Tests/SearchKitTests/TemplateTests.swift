import Foundation
import Testing
@testable import SearchKit

@Suite struct TemplateTests {
    let query = try! SearchTemplate("https://example.com/search?q={searchTerms}")
    let path = try! SearchTemplate("https://example.com/wiki/{searchTerms}")

    @Test func plainQuery() {
        #expect(query.expand("cats") == "https://example.com/search?q=cats")
        #expect(query.url(for: "cats")?.absoluteString == "https://example.com/search?q=cats")
    }

    @Test func spaces() {
        #expect(query.expand("black cats") == "https://example.com/search?q=black+cats")
        #expect(path.expand("black cats") == "https://example.com/wiki/black%20cats")
    }

    @Test func reservedCharacters() {
        #expect(query.expand("c++ & c# = 100%?") == "https://example.com/search?q=c%2B%2B+%26+c%23+%3D+100%25%3F")
        #expect(path.expand("AC/DC + c#?") == "https://example.com/wiki/AC%2FDC%20%2B%20c%23%3F")
        #expect(query.expand("a-b_c.d~e") == "https://example.com/search?q=a-b_c.d~e")
        #expect(query.expand("\"quoted\" <x> {y} |z| \\") == "https://example.com/search?q=%22quoted%22+%3Cx%3E+%7By%7D+%7Cz%7C+%5C")
    }

    @Test func unicode() {
        #expect(query.expand("café") == "https://example.com/search?q=caf%C3%A9")
        // Decomposed input (e + combining acute) is normalised to NFC.
        #expect(query.expand("cafe\u{301}") == "https://example.com/search?q=caf%C3%A9")
        #expect(query.expand("日本語") == "https://example.com/search?q=%E6%97%A5%E6%9C%AC%E8%AA%9E")
        #expect(path.expand("🐈 cat") == "https://example.com/wiki/%F0%9F%90%88%20cat")
    }

    @Test func roundTripsThroughURLComponents() throws {
        let nasty = "a+b & c=d #e 100% é 日本 🐈 \"q\" /p?x"
        let url = try #require(query.url(for: nasty))
        let comps = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        // Form decoding: '+' is a space, then percent-decoding.
        let raw = try #require(comps.percentEncodedQueryItems?.first?.value)
        let decoded = raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        #expect(decoded == nasty.precomposedStringWithCanonicalMapping)
        #expect(comps.fragment == nil)
        #expect(comps.queryItems?.count == 1)

        let purl = try #require(path.url(for: nasty))
        #expect(purl.pathComponents.count == 3)  // "/", "wiki", one segment
        #expect(purl.query == nil && purl.fragment == nil)
        #expect(purl.lastPathComponent.precomposedStringWithCanonicalMapping.isEmpty == false)
    }

    @Test func emptyQueryAndControlCharacters() {
        #expect(query.expand("") == "https://example.com/search?q=")
        #expect(query.expand("a\tb\nc\u{0}") == "https://example.com/search?q=a%09b%0Ac%00")
        #expect(query.url(for: "a\tb\nc\u{0}") != nil)
    }

    @Test func multiplePlaceholdersAndContexts() throws {
        let t = try SearchTemplate("https://example.com/{searchTerms}/x?q={searchTerms}&r=1#{searchTerms}")
        #expect(t.contexts == [.path, .query, .fragment])
        #expect(t.expand("a b") == "https://example.com/a%20b/x?q=a+b&r=1#a%20b")
        // A '?' inside the fragment does not switch back to query encoding.
        let f = try SearchTemplate("https://example.com/#sl=auto?text={searchTerms}")
        #expect(f.contexts == [.fragment])
    }

    @Test func literalPartsAreKept() throws {
        let t = try SearchTemplate("  HTTPS://Example.com/a%20b?x=1&q={searchTerms}&y=%E2%9C%93  ")
        #expect(t.raw == "HTTPS://Example.com/a%20b?x=1&q={searchTerms}&y=%E2%9C%93")
        #expect(t.expand("z") == "HTTPS://Example.com/a%20b?x=1&q=z&y=%E2%9C%93")
    }

    @Test(arguments: [
        ("", SearchTemplateError.empty),
        ("   ", .empty),
        ("https://example.com/search?q=cats", .missingPlaceholder),
        ("https://example.com/?q={searchterms}", .unknownPlaceholder("searchterms")),
        ("https://example.com/?q={searchTerms}&l={language}", .unknownPlaceholder("language")),
        ("https://example.com/?q={searchTerms", .unbalancedBrace),
        ("https://example.com/?q=searchTerms}", .unbalancedBrace),
        ("https://example.com/?q={{searchTerms}}", .unbalancedBrace),
        ("example.com/?q={searchTerms}", .unsupportedScheme(nil)),
        ("ftp://example.com/?q={searchTerms}", .unsupportedScheme("ftp")),
        ("claude://x?q={searchTerms}", .unsupportedScheme("claude")),
        ("javascript:alert('{searchTerms}')", .unsupportedScheme("javascript")),
        ("file:///tmp/{searchTerms}", .unsupportedScheme("file")),
        ("https://{searchTerms}.example.com/", .placeholderInHost),
        ("https://{searchTerms}", .placeholderInHost),
        ("https://example.com{searchTerms}", .placeholderInHost),
        ("https://user:{searchTerms}@example.com/", .placeholderInHost),
        ("https:///path?q={searchTerms}", .missingHost),
        ("https://?q={searchTerms}", .missingHost),
        ("https://exa mple.com/?q={searchTerms}", .invalidURL),
        ("https://example.com/?q={searchTerms}\u{7}", .invalidURL),
    ])
    func rejects(_ template: String, _ expected: SearchTemplateError) {
        #expect(throws: expected) { try SearchTemplate(template) }
    }

    @Test func canonicalize() {
        #expect(SearchTemplate.canonicalize(" https://a.com/?q=%s ") == "https://a.com/?q={searchTerms}")
        #expect(SearchTemplate.canonicalize("https://a.com/?q={query}") == "https://a.com/?q={searchTerms}")
        // Left alone when the real placeholder is present (a literal %s may be data).
        #expect(SearchTemplate.canonicalize("https://a.com/?q={searchTerms}&f=%s") == "https://a.com/?q={searchTerms}&f=%s")
        #expect(SearchTemplate.canonicalize("https://a.com/") == "https://a.com/")
    }

    @Test func longQueryDoesNotOverflow() {
        let long = String(repeating: "é ", count: 5000)
        let s = query.expand(long)
        #expect(s.hasPrefix("https://example.com/search?q=%C3%A9+%C3%A9+"))
        #expect(s.utf8.count == "https://example.com/search?q=".utf8.count + 5000 * 7)
    }
}
