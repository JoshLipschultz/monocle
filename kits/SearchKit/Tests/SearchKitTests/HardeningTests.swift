import Foundation
import Synchronization
import Testing
@testable import SearchKit

// Tests for the behaviour added while fixing the review findings: literal
// template encoding, field-level default overrides, load safety, the stricter
// URL detection, the input cap and the OpenSearch `<Param>` handling.

private func engine(_ id: String, _ keyword: String, _ template: String, name: String? = nil) -> SearchEngine {
    SearchEngine(id: id, keyword: keyword, name: name ?? id, urlTemplate: template)
}

/// Loads fine, but cannot keep a copy of bytes it is asked to preserve.
private final class NoPreserveStorage: SearchStorage {
    struct Boom: Error {}
    let stored: Mutex<Data?>
    init(_ data: Data?) { stored = Mutex(data) }
    func load() throws -> Data? { stored.withLock { $0 } }
    func save(_ data: Data) throws { stored.withLock { $0 = data } }
    func preserveUnreadable(_ data: Data) throws { throw Boom() }
}

/// Holds bytes it cannot read back (think: a file with the wrong permissions)
/// until they are replaced by a save. The store re-reads before every edit,
/// so a storage that could never be read would rightly never be written.
private final class FlakyStorage: SearchStorage {
    struct Boom: Error {}
    let stored: Mutex<Data?>
    let readable = Mutex(false)
    init(_ data: Data?) { stored = Mutex(data) }
    func load() throws -> Data? {
        guard readable.withLock({ $0 }) else { throw Boom() }
        return stored.withLock { $0 }
    }
    func save(_ data: Data) throws { stored.withLock { $0 = data }; readable.withLock { $0 = true } }
}

@Suite struct TemplateLiteralEncodingTests {
    @Test(arguments: [
        ("https://e.com/?filter[q]={searchTerms}", "https://e.com/?filter%5Bq%5D=c%2B%2B+caf%C3%A9"),
        ("https://e.com/?q={searchTerms}&f=a|b", "https://e.com/?q=c%2B%2B+caf%C3%A9&f=a%7Cb"),
        ("https://e.com/?q={searchTerms}&lang=é", "https://e.com/?q=c%2B%2B+caf%C3%A9&lang=%C3%A9"),
        ("https://e.com/検索/{searchTerms}", "https://e.com/%E6%A4%9C%E7%B4%A2/c%2B%2B%20caf%C3%A9"),
        ("https://e.com/?q={searchTerms}&d=50%", "https://e.com/?q=c%2B%2B+caf%C3%A9&d=50%25"),
        ("https://e.com/?q={searchTerms}&d=50%zz", "https://e.com/?q=c%2B%2B+caf%C3%A9&d=50%25zz"),
        ("https://e.com/?q={searchTerms}&d=%2f%C3", "https://e.com/?q=c%2B%2B+caf%C3%A9&d=%2f%C3"),   // real escapes are kept
        ("https://e.com/a^b`c\"d<e>\\f?q={searchTerms}", "https://e.com/a%5Eb%60c%22d%3Ce%3E%5Cf?q=c%2B%2B+caf%C3%A9"),
        ("https://e.com/x#a#{searchTerms}", "https://e.com/x#a%23c%2B%2B%20caf%C3%A9"),
        ("https://[::1]:8080/?q={searchTerms}", "https://[::1]:8080/?q=c%2B%2B+caf%C3%A9"),
        ("https://user@e.com/?q={searchTerms}", "https://user@e.com/?q=c%2B%2B+caf%C3%A9"),
    ])
    func literalsAreEncodedOnceAndTheQueryExactlyOnce(_ template: String, _ expected: String) throws {
        let t = try SearchTemplate(template)
        #expect(t.expand("c++ café") == expected)
        // Foundation accepts the string as written: nothing is re-encoded.
        #expect(t.url(for: "c++ café")?.absoluteString == expected)
        #expect(t.raw == template)
    }

    @Test func internationalHostBecomesPunycode() throws {
        let t = try SearchTemplate("https://日本.example/検索?q={searchTerms}")
        let url = try #require(t.url(for: "猫 c++"))
        #expect(url.host == "xn--wgv71a.example")
        #expect(url.absoluteString == "https://xn--wgv71a.example/%E6%A4%9C%E7%B4%A2?q=%E7%8C%AB+c%2B%2B")
    }

    @Test func everyByteValueInAQueryGivesAStrictlyValidURL() throws {
        let templates = try [
            "https://e.com/?filter[q]={searchTerms}&x=|", "https://e.com/p/{searchTerms}/é", "https://e.com/#{searchTerms}",
        ].map { try SearchTemplate($0) }
        for scalar in (0x00...0x24F).compactMap(Unicode.Scalar.init) {
            let query = "a\(scalar)b"
            for t in templates {
                let text = t.expand(query)
                let url = URL(string: text, encodingInvalidCharacters: false)
                #expect(url?.absoluteString == text, "U+\(String(scalar.value, radix: 16)) in \(t.raw)")
            }
        }
    }

    @Test func placeholderInAnInternationalHostIsStillRejected() {
        #expect(throws: SearchTemplateError.placeholderInHost) { try SearchTemplate("https://日本.{searchTerms}.example/") }
    }
}

@Suite struct OverrideMergeTests {
    func v2(_ change: (inout SearchEngine) -> Void, id: String = "aliexpress") -> [SearchEngine] {
        var d = DefaultEngines.all
        change(&d[d.firstIndex { $0.id == id }!])
        return d
    }

    @Test func untouchedFieldsFollowTheDefaultAndEditedFieldsStay() throws {
        let storage = InMemorySearchStorage()
        let v1 = SearchEngineStore(storage: storage)
        var ali = try #require(v1.table.engine(id: "aliexpress"))
        ali.keyword = "ax"
        ali.name = "Ali"
        try v1.update(ali)
        #expect(v1.isModifiedDefault(id: "aliexpress"))

        let defaults = v2 {
            $0.urlTemplate = "https://www.aliexpress.com/w/wholesale-{searchTerms}.html"
            $0.name = "AliExpress (new)"
            $0.keyword = "aliex"
            $0.iconHint = "aliexpress.us"
        }
        let store = SearchEngineStore(storage: storage, defaults: defaults)
        let merged = try #require(store.table.engine(id: "aliexpress"))
        #expect(merged.keyword == "ax")                                            // user's
        #expect(merged.name == "Ali")                                              // user's
        #expect(merged.urlTemplate == "https://www.aliexpress.com/w/wholesale-{searchTerms}.html")   // follows
        #expect(merged.iconHint == "aliexpress.us")                                // follows
        #expect(store.table.engine(forKeyword: "ax")?.id == "aliexpress")
        #expect(store.table.engine(forKeyword: "aliex") == nil)

        // A later edit is recorded against the *new* default, and still merges.
        var again = merged
        again.name = "Ali 2"
        try store.update(again)
        let reloaded = SearchEngineStore(storage: storage, defaults: defaults)
        #expect(reloaded.table.engine(id: "aliexpress") == again)

        // Setting every field back to the shipped values drops the override.
        try reloaded.update(defaults.first { $0.id == "aliexpress" }!)
        #expect(!reloaded.isModifiedDefault(id: "aliexpress"))
        #expect(try SearchEngineStore.decode(storage.current!).user.overrides.isEmpty)
    }

    @Test func aClearedOptionalFieldStaysCleared() throws {
        let storage = InMemorySearchStorage()
        let v1 = SearchEngineStore(storage: storage)
        var google = try #require(v1.table.engine(id: "google"))
        #expect(google.suggestionsTemplate != nil)
        google.suggestionsTemplate = nil
        try v1.update(google)

        let defaults = v2({
            $0.suggestionsTemplate = "https://suggest.example/?q={searchTerms}"
            $0.urlTemplate = "https://www.google.com/search?hl=en&q={searchTerms}"
        }, id: "google")
        let merged = try #require(SearchEngineStore(storage: storage, defaults: defaults).table.engine(id: "google"))
        #expect(merged.suggestionsTemplate == nil)
        #expect(merged.urlTemplate == "https://www.google.com/search?hl=en&q={searchTerms}")
    }

    @Test func overrideOfAVanishedDefaultIsKeptWhole() throws {
        let storage = InMemorySearchStorage()
        let v1 = SearchEngineStore(storage: storage)
        var imdb = try #require(v1.table.engine(id: "imdb"))
        imdb.keyword = "film"
        try v1.update(imdb)

        let store = SearchEngineStore(storage: storage, defaults: DefaultEngines.all.filter { $0.id != "imdb" })
        #expect(store.table.engine(id: "imdb") == imdb)
        #expect(store.table.engine(forKeyword: "film")?.id == "imdb")
        #expect(store.table.engines.last?.id == "imdb")       // after the shipped ones
        #expect(!store.isDefault(id: "imdb"))
        // It can still be edited and removed like a user engine.
        imdb.name = "Films"
        try store.update(imdb)
        #expect(store.table.engine(id: "imdb")?.name == "Films")
        try store.remove(id: "imdb")
        #expect(store.table.engine(id: "imdb") == nil)
    }

    @Test func overrideWithoutABaseIsUsedWhole() throws {
        // The flat shape (no "base"): every field is the user's, except the
        // tile parts that shape could not hold, which come from the shipped
        // default (ModeReview finding 3).
        let json = """
        {"version":1,"overrides":[{"id":"ebay","keyword":"e","name":"eBay UK","urlTemplate":"https://www.ebay.co.uk/sch/i.html?_nkw={searchTerms}"}]}
        """
        let defaults = v2({ $0.urlTemplate = "https://www.ebay.com/new?q={searchTerms}"; $0.iconHint = "x" }, id: "ebay")
        let store = SearchEngineStore(storage: InMemorySearchStorage(Data(json.utf8)), defaults: defaults)
        #expect(store.loadIssue == nil)
        let shipped = try #require(defaults.first { $0.id == "ebay" })
        var expected = SearchEngine(
            id: "ebay", keyword: "e", name: "eBay UK", urlTemplate: "https://www.ebay.co.uk/sch/i.html?_nkw={searchTerms}")
        expected.colorHex = shipped.colorHex
        expected.monogram = shipped.monogram
        expected.symbolName = shipped.symbolName
        #expect(store.table.engine(id: "ebay") == expected)
    }

    @Test func aMalformedBaseDoesNotLoseTheOverride() throws {
        let json = """
        {"version":1,"overrides":[{"id":"ebay","keyword":"e","name":"eBay","urlTemplate":"https://www.ebay.com/sch/i.html?_nkw={searchTerms}","base":17}]}
        """
        let store = SearchEngineStore(storage: InMemorySearchStorage(Data(json.utf8)))
        #expect(store.table.engine(forKeyword: "e")?.id == "ebay")
    }

    @Test func aDefaultThatLaterAcquiresAUsersKeywordDoesNotStealIt() throws {
        let storage = InMemorySearchStorage()
        let v1 = SearchEngineStore(storage: storage)
        var reddit = try #require(v1.table.engine(id: "reddit"))
        reddit.keyword = "red"
        try v1.update(reddit)
        // The new table gives an earlier default the keyword "red".
        let store = SearchEngineStore(storage: storage, defaults: v2({ $0.keyword = "red" }, id: "google"))
        #expect(store.table.engine(forKeyword: "red")?.id == "reddit")
        #expect(store.table.inactiveEngineIDs == ["google"])
        // …and the user can edit either: reddit keeps "red", google needs a new one.
        reddit.name = "Reddit!"
        try store.update(reddit)
        var google = try #require(store.table.engine(id: "google"))
        #expect(store.validate(google) == [.init(field: .keyword, reason: .duplicate(of: "reddit"))])
        google.keyword = "goo"
        try store.update(google)
        #expect(store.table.inactiveEngineIDs.isEmpty)
    }
}

@Suite struct LoadSafetyTests {
    let extra = engine("x", "x", "https://x.example/?q={searchTerms}")

    @Test func editsAreRefusedAfterAFailedLoadUntilTheUserAcceptsTheLoss() throws {
        let precious = Data("precious".utf8)
        let storage = FlakyStorage(precious)
        let store = SearchEngineStore(storage: storage)
        #expect(store.isEditingBlocked)
        #expect(store.table.engines == DefaultEngines.all)     // still usable for searching
        #expect(throws: SearchStoreError.storageNotLoaded) { try store.add(extra) }
        #expect(throws: SearchStoreError.storageNotLoaded) { try store.remove(id: "google") }
        #expect(throws: SearchStoreError.storageNotLoaded) { try store.restoreDefaults() }
        #expect(throws: SearchStoreError.storageNotLoaded) { try store.setFallbackIDs([]) }
        #expect(storage.stored.withLock { $0 } == precious)
        #expect(store.table.engine(id: "x") == nil)

        try store.overwriteUnreadableStorage()
        #expect(!store.isEditingBlocked)
        try store.add(extra)
        #expect(store.table.engine(id: "x") != nil)
        #expect(storage.stored.withLock { $0 } != precious)
    }

    @Test func editsAreRefusedWhenUnusableBytesCouldNotBeKept() throws {
        for bytes in ["not json", "{\"version\":99}", "{\"version\":1,\"custom\":[42]}"] {
            let storage = NoPreserveStorage(Data(bytes.utf8))
            let store = SearchEngineStore(storage: storage)
            #expect(store.loadIssue != nil)
            #expect(store.isEditingBlocked, "\(bytes)")
            #expect(throws: SearchStoreError.storageNotLoaded) { try store.add(extra) }
            #expect(storage.stored.withLock { $0 } == Data(bytes.utf8))
        }
    }

    @Test func aCleanFileNeverBlocksOrPreserves() throws {
        let storage = InMemorySearchStorage()
        try SearchEngineStore(storage: storage).add(extra)
        let store = SearchEngineStore(storage: storage)
        #expect(store.loadIssue == nil)
        #expect(!store.isEditingBlocked)
        #expect(storage.preserved == nil)
    }

    @Test func aFileWithoutReadPermissionIsLeftAlone() throws {
        try #require(getuid() != 0, "permissions do not bind root")
        let dir = TempDir()
        let storage = FileSearchStorage(directory: dir.url)
        try SearchEngineStore(storage: storage).add(extra)
        let before = try Data(contentsOf: storage.fileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: storage.fileURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storage.fileURL.path) }

        let store = SearchEngineStore(storage: storage)
        guard case .unreadable = store.loadIssue else {
            Issue.record("expected .unreadable, got \(String(describing: store.loadIssue))")
            return
        }
        #expect(throws: SearchStoreError.storageNotLoaded) { try store.remove(id: "google") }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storage.fileURL.path)
        #expect(try Data(contentsOf: storage.fileURL) == before)
        // Readable again: a fresh store sees the user's engine.
        #expect(SearchEngineStore(storage: storage).table.engine(id: "x") != nil)
    }

    @Test func skippedRowsAreCopiedAsideOnDisk() throws {
        let dir = TempDir()
        let storage = FileSearchStorage(directory: dir.url)
        let json = "{\"version\":1,\"custom\":[{\"id\":\"typo\",\"keyword\":\"ty\",\"name\":\"T\",\"urltemplate\":\"https://p.example/?q={searchTerms}\"}]}"
        try storage.save(Data(json.utf8))
        let store = SearchEngineStore(storage: storage)
        #expect(store.loadIssue == .skippedRows(1))
        try store.add(extra)
        let kept = try Data(contentsOf: dir.url.appendingPathComponent(FileSearchStorage.unreadableFileName))
        #expect(kept == Data(json.utf8))
    }
}

@Suite struct StricterURLDetectionTests {
    @Test(arguments: [
        ("http://intranet", "http://intranet"),
        ("http://intranet:8080/x", "http://intranet:8080/x"),
        ("https://example.com:443", "https://example.com:443"),
        ("https://1.2.3.4/x", "https://1.2.3.4/x"),
        ("https://[::1]:8080/", "https://[::1]:8080/"),
        ("https://user@example.com/x", "https://user@example.com/x"),
        ("https://cash.app", "https://cash.app"),
        ("https://example.com/?next=http://x.y", "https://example.com/?next=http://x.y"),
        ("www.cash.app", "https://www.cash.app"),
        ("cash.app/", "https://cash.app/"),
        ("cash.app:443", "https://cash.app:443"),
        ("example.com/a://b", "https://example.com/a://b"),
        ("localhost/x?u=ftp://y", "http://localhost/x?u=ftp://y"),
    ])
    func accepts(_ input: String, _ expected: String) {
        #expect(URLDetector.detect(input)?.absoluteString == expected)
    }

    @Test(arguments: [
        "cash.app", "Monocle.app", "id_ed25519.pub", "a.b.c.app", "min.d.ts",
        "https://example.com:0", "https://example.com:65536", "https://example.com:", "https://example.com:8o",
        "http://1.2.3", "http://1.2.3.4.5", "http://999.1.1.1", "http://example.123",
        "https://a..b", "https://-a.com", "exa_mple.com", "my_file.py", "https://.", "https://..", "https://@", "https://user@",
        "https://[::1", "https://[::1]x", "https://a:b:c",
        "example.com://x", "ftp.example.com://x", "next=https://x.com",
    ])
    func rejects(_ input: String) {
        #expect(URLDetector.detect(input) == nil, "\(input) -> \(URLDetector.detect(input)?.absoluteString ?? "")")
    }
}

@Suite struct InputCapTests {
    let table = SearchTable(engines: DefaultEngines.all)

    @Test func inputAtTheCapStillSearchesAndRowsAreBounded() {
        let atCap = "w " + String(repeating: "a", count: SearchTable.maxInputBytes - 2)
        let rows = table.results(for: atCap)
        #expect(rows.map(\.kind) == [.keywordSearch, .fallbackSearch])
        for row in rows {
            #expect(row.title.utf8.count <= SearchTable.maxInputBytes + 64)
            #expect(row.url != nil)
        }
        #expect(table.results(for: atCap + "a").isEmpty)
    }

    @Test func theCapCountsBytesNotCharacters() {
        let wide = String(repeating: "猫", count: SearchTable.maxInputBytes / 3)      // 2046 bytes
        #expect(table.results(for: wide).count == 1)
        #expect(table.results(for: wide + "猫").isEmpty)
        var buffer = table.results(for: "w cats")
        table.results(for: wide + "猫", into: &buffer)
        #expect(buffer.isEmpty)                                                        // cleared, not left stale
    }
}

@Suite struct OpenSearchParamTests {
    func doc(_ body: String) -> Data {
        Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
            + "<OpenSearchDescription xmlns=\"http://a9.com/-/spec/opensearch/1.1/\"><ShortName>x</ShortName>\(body)</OpenSearchDescription>").utf8)
    }

    @Test(arguments: [
        ("https://e.com/s", "https://e.com/s?q={searchTerms}&my+src=a%26b%3Dc%23d+%C3%A9"),
        ("https://e.com/s?", "https://e.com/s?q={searchTerms}&my+src=a%26b%3Dc%23d+%C3%A9"),
        ("https://e.com/s?a=1", "https://e.com/s?a=1&q={searchTerms}&my+src=a%26b%3Dc%23d+%C3%A9"),
        ("https://e.com/s?a=1&", "https://e.com/s?a=1&q={searchTerms}&my+src=a%26b%3Dc%23d+%C3%A9"),
        ("https://e.com/s#top", "https://e.com/s?q={searchTerms}&my+src=a%26b%3Dc%23d+%C3%A9#top"),
    ])
    func paramsAreEncodedAndJoined(_ template: String, _ expected: String) throws {
        let d = try OpenSearchParser.parse(doc("""
            <Url type="text/html" template="\(template.replacingOccurrences(of: "&", with: "&amp;"))">
              <Param name="q" value="{searchTerms}"/><Param name="my src" value="a&amp;b=c#d é"/>
            </Url>
            """))
        #expect(d.urlTemplate == expected)
        #expect(try SearchTemplate(d.urlTemplate).contexts == [.query])
    }

    @Test func paramPlaceholdersAreResolvedAndStrayBracesEncoded() throws {
        let d = try OpenSearchParser.parse(doc("""
            <Url type="text/html" template="https://e.com/s">
              <Param name="q" value="pre {searchTerms} post"/><Param name="ie" value="{inputEncoding}"/>
              <Param name="p" value="{startPage?}"/><Param name="odd" value="a{b"/><Param name="" value="ignored"/>
            </Url>
            """))
        #expect(d.urlTemplate == "https://e.com/s?q=pre+{searchTerms}+post&ie=UTF-8&p=&odd=a%7Bb")
    }

    @Test func mediaTypeParametersAndCaseAreIgnored() throws {
        let d = try OpenSearchParser.parse(doc("""
            <Url type=" Application/X-Suggestions+JSON ;charset=utf-8" template="https://e.com/ac?q={searchTerms}"/>
            <Url type="TEXT/HTML;q=1" template="https://e.com/?q={searchTerms}"/>
            """))
        #expect(d.urlTemplate == "https://e.com/?q={searchTerms}")
        #expect(d.suggestionsTemplate == "https://e.com/ac?q={searchTerms}")
        #expect(throws: OpenSearchError.noSearchURL) {
            try OpenSearchParser.parse(doc("<Url type=\"text/htmlx\" template=\"https://e.com/?q={searchTerms}\"/>"))
        }
    }

    @Test func longImageIsWholeButOtherTextIsStillCut() throws {
        let uri = "data:image/png;base64," + String(repeating: "QUJD", count: 20_000)
        let d = try OpenSearchParser.parse(doc("""
            <LongName>\(String(repeating: "n", count: 10_000))</LongName><Image>\(uri)</Image>
            <Url type="text/html" template="https://e.com/?q={searchTerms}"/>
            """))
        #expect(d.imageURL == uri)
        #expect((d.longName?.utf8.count ?? 0) <= 8192)
        #expect(d.engine(keyword: "x").iconHint == uri)
    }

    @Test(arguments: [String.Encoding.utf16, .utf16LittleEndian, .utf16BigEndian, .utf8])
    func declarationsAreRefusedInEveryEncoding(_ encoding: String.Encoding) {
        let name = encoding == .utf8 ? "UTF-8" : "UTF-16"
        for dtd in ["<!DOCTYPE OpenSearchDescription [<!ELEMENT ShortName (#PCDATA)>]>",
                    "<!DOCTYPE x [<!ENTITY a \"aaaa\">]>",
                    "<!DOCTYPE x SYSTEM \"file:///etc/passwd\">"] {
            let xml = "<?xml version=\"1.0\" encoding=\"\(name)\"?>" + dtd
                + "<OpenSearchDescription xmlns=\"http://a9.com/-/spec/opensearch/1.1/\"><ShortName>x</ShortName>"
                + "<Url type=\"text/html\" template=\"https://e.com/?q={searchTerms}\"/></OpenSearchDescription>"
            #expect(throws: OpenSearchError.containsEntityDeclarations) {
                try OpenSearchParser.parse(xml.data(using: encoding)!)
            }
        }
    }
}
