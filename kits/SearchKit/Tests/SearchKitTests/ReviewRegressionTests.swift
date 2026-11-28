import Foundation
import Testing
import SearchKit

// Regression tests from an adversarial review of SearchKit. Each test states
// a defect that the first version of the kit had; all of them pass now and
// must keep passing. Only the public API is used (no @testable). File I/O
// happens in unique directories under the system temporary directory, removed
// afterwards. Nothing here opens a URL or touches the network.

/// A unique scratch directory under the system temp directory.
private final class ReviewTempDir {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchKitReview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    /// True when any file in the directory still contains `needle`.
    func anyFileContains(_ needle: String) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        for name in names {
            let file = url.appendingPathComponent(name)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            if let text = try? String(contentsOf: file, encoding: .utf8), text.contains(needle) { return true }
        }
        return false
    }
}

private func engine(_ id: String, _ keyword: String, _ template: String, name: String? = nil) -> SearchEngine {
    SearchEngine(id: id, keyword: keyword, name: name ?? id, urlTemplate: template)
}

// MARK: - 1. Percent-encoding: the query is double-encoded for many accepted templates

@Suite struct ReviewEncodingTests {
    /// `SearchTemplate.expand` encodes correctly, but `url(for:)` hands the
    /// string to `URL(string:)`, which re-encodes a whole URL component when
    /// that component contains a character it considers invalid ("[", "]",
    /// "|", "^", a quote, a backtick, "<", ">", a stray "%", any non-ASCII
    /// letter). The "%" of the already-encoded query then becomes "%25".
    /// Validation accepts every one of these templates, so the user gets a
    /// search for the literal text "c%2B%2B" with no warning.
    @Test(arguments: [
        "https://example.com/search?filter[q]={searchTerms}",          // Rails / TYPO3 / Algolia style
        "https://example.com/?q={searchTerms}&fields=title|body",       // MediaWiki-API style pipe
        "https://example.com/?q={searchTerms}&lang=é",                  // non-ASCII literal in the same component
        "https://ja.example.org/wiki/検索/{searchTerms}",                // non-ASCII literal path + path placeholder
        "https://example.com/?q={searchTerms}&discount=50%",            // stray percent in the literal
    ])
    func acceptedTemplateDoesNotDoubleEncodeTheQuery(_ template: String) throws {
        let e = engine("x", "x", template)
        // The kit says this template is fine. (Rejecting it at validation
        // would be an acceptable fix too, so that outcome passes.)
        guard SearchValidation.validate(e, others: []).isEmpty else { return }

        let table = SearchTable(engines: [e], fallbackIDs: [])
        let url = try #require(table.results(for: "x c++ café").first?.url)
        let text = url.absoluteString
        // "c++ café" must arrive as c%2B%2B and caf%C3%A9, exactly once encoded.
        #expect(text.contains("c%2B%2B"), "query was re-encoded: \(text)")
        #expect(text.contains("caf%C3%A9"), "query was re-encoded: \(text)")
        #expect(!text.contains("%252B") && !text.contains("%25C3"), "double-encoded: \(text)")
        // The same defect through the other public entry points.
        #expect((try? SearchTemplate(template))?.url(for: "c++")?.absoluteString.contains("%252B") == false)
        #expect(table.searchURL(engineID: "x", query: "c++")?.absoluteString.contains("%252B") == false)
    }
}

// MARK: - 2..6. Store: editing, persistence and default-table updates

@Suite struct ReviewStoreTests {
    let mine = engine("mywiki", "w", "https://wiki.example/?q={searchTerms}", name: "My Wiki")

    /// The store itself creates a keyword collision (it documents that a kept
    /// user engine "holds on to its keyword" and the default goes inactive),
    /// but from then on the user's engine cannot be edited at all: every
    /// update is rejected as a duplicate of the engine it is shadowing, even
    /// when the keyword is not being changed.
    @Test func userEngineCanStillBeEditedAfterRestoreDefaultsShadowsADefault() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        try store.remove(id: "wikipedia")
        var added = try store.add(mine)
        try store.restoreDefaults()
        // Preconditions: the documented collision state.
        try #require(store.table.engine(forKeyword: "w")?.id == "mywiki")
        try #require(store.table.inactiveEngineIDs == ["wikipedia"])

        added.name = "My Wiki (renamed)"   // keyword untouched
        #expect(store.validate(added).isEmpty, "validate: \(store.validate(added))")
        #expect(throws: Never.self) { try store.update(added) }
        #expect(store.table.engine(id: "mywiki")?.name == "My Wiki (renamed)")
    }

    /// Same defect in the headline scenario: a new shipped table introduces a
    /// default whose keyword the user already owns. The user keeps the
    /// keyword (good), but can no longer fix the URL of their own engine.
    @Test func userEngineCanStillBeEditedAfterADefaultTableUpdateCollides() throws {
        let storage = InMemorySearchStorage()
        let mdn = engine("mdn", "mdn", "https://developer.mozilla.org/search?q={searchTerms}", name: "MDN")
        // Table version 2 ships its own MDN; this scenario is about a table
        // that did not have one yet, so both sides leave it out.
        let v1Defaults = DefaultEngines.all.filter { $0.id != "mdn" }
        try SearchEngineStore(storage: storage, defaults: v1Defaults).add(mdn)

        let v2Defaults = v1Defaults
            + [engine("mdn-official", "mdn", "https://mdn.example/?q={searchTerms}", name: "MDN (shipped)")]
        let v2 = SearchEngineStore(storage: storage, defaults: v2Defaults)
        try #require(v2.table.engine(forKeyword: "mdn")?.id == "mdn")

        var edited = mdn
        edited.urlTemplate = "https://developer.mozilla.org/en-US/search?q={searchTerms}"
        #expect(v2.validate(edited).isEmpty, "validate: \(v2.validate(edited))")
        #expect(throws: Never.self) { try v2.update(edited) }
        #expect(v2.table.engine(id: "mdn")?.urlTemplate == edited.urlTemplate)
    }

    /// A row the decoder cannot read (here a hand-edit typo in one key of a
    /// "user-editable" JSON file) is dropped with no `loadIssue`, nothing is
    /// handed to `preserveUnreadable`, and the next unrelated edit rewrites
    /// the file without it. The user's engine is gone with no trace.
    @Test func malformedRowIsNotSilentlyErasedByTheNextSave() throws {
        let dir = try ReviewTempDir()
        let storage = FileSearchStorage(directory: dir.url)
        let json = """
            {"version":1,"custom":[
              {"id":"good","keyword":"good","name":"Good","urlTemplate":"https://good.example/?q={searchTerms}"},
              {"id":"typo","keyword":"ty","name":"Hand edited","urltemplate":"https://precious.example/?q={searchTerms}"}
            ]}
            """
        try storage.save(Data(json.utf8))

        let store = SearchEngineStore(storage: storage)
        try #require(store.table.engine(id: "good") != nil)
        // (The existing partlyMalformedFileKeepsTheGoodRows test pins
        // `loadIssue == nil` for skipped rows, so the silence is by design;
        // what is asserted here is only that the bytes are not destroyed.)

        try store.setFallbackIDs(["duckduckgo"])   // any unrelated edit
        #expect(dir.anyFileContains("precious.example"),
                "the dropped row was erased from disk by the next save and no copy was kept")
    }

    /// When `load()` throws (permissions, a transient I/O error) the store
    /// knows it never read the file (`loadIssue == .unreadable`) yet the first
    /// edit atomically replaces that file with a table built from defaults.
    /// Nothing is preserved, contrary to the README's "the bytes are copied
    /// ... before any later save overwrites the original".
    @Test func editAfterAFailedLoadDoesNotDestroyTheFileItCouldNotRead() throws {
        let dir = try ReviewTempDir()
        let storage = FileSearchStorage(directory: dir.url)
        try SearchEngineStore(storage: storage)
            .add(engine("precious", "pr", "https://precious.example/?q={searchTerms}"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: storage.fileURL.path)

        let second = SearchEngineStore(storage: storage)
        guard case .unreadable = second.loadIssue else {
            // Running as root, or the file was readable anyway: scenario not reproducible here.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storage.fileURL.path)
            return
        }
        _ = try? second.add(engine("other", "ot", "https://other.example/?q={searchTerms}"))
        #expect(dir.anyFileContains("precious.example"),
                "the user's table was overwritten after a failed read; no copy exists")
    }

    /// Overrides are whole-engine. Changing only a default's keyword freezes
    /// its URL template for ever, so a corrected shipped template never
    /// reaches that user. The README itself predicts the eBay / AliExpress
    /// templates will need correcting. (Design gap rather than a coding slip.)
    @Test func keywordOnlyEditStillFollowsACorrectedDefaultTemplate() throws {
        let storage = InMemorySearchStorage()
        let v1 = SearchEngineStore(storage: storage)
        var ali = try #require(v1.table.engine(id: "aliexpress"))
        ali.keyword = "ax"
        try v1.update(ali)

        let fixed = "https://www.aliexpress.com/w/wholesale-{searchTerms}.html"
        var v2Defaults = DefaultEngines.all
        v2Defaults[try #require(v2Defaults.firstIndex { $0.id == "aliexpress" })].urlTemplate = fixed
        let v2 = SearchEngineStore(storage: storage, defaults: v2Defaults)

        #expect(v2.table.engine(id: "aliexpress")?.keyword == "ax")          // the edit survives (passes)
        #expect(v2.table.engine(id: "aliexpress")?.urlTemplate == fixed,
                "the untouched field did not follow the default-table update")
    }

    /// `removedDefaultIDs` is never pruned. Once the shipped table drops an
    /// engine the user had removed, adding an engine under that id succeeds,
    /// is written to disk, and is filtered out of the table again.
    @Test func addAfterAStaleRemovalIsVisible() throws {
        let storage = InMemorySearchStorage()
        try SearchEngineStore(storage: storage).remove(id: "imdb")

        let v2 = SearchEngineStore(storage: storage, defaults: DefaultEngines.all.filter { $0.id != "imdb" })
        let added = try v2.add(engine("imdb", "film", "https://films.example/?q={searchTerms}", name: "My films"))
        #expect(v2.table.engine(id: "imdb") == added, "add() returned success but the engine is not in the table")
        #expect(v2.table.engine(forKeyword: "film")?.id == "imdb")
    }
}

// MARK: - 7..10. URL detection

@Suite struct ReviewURLDetectionTests {
    /// `app`, `pub` and `mobi` are in the known-TLD list but missing from the
    /// file-extension list, so in a macOS app/file launcher typing an app
    /// bundle name produces an "Open safari.app" web row ahead of fallbacks.
    /// Trade-off: `.app` is also a real TLD (cash.app); going green here means
    /// treating it like the kit already treats `.sh`/`.rs`/`.md` (a bare
    /// two-label name needs `www.`, a port or a path to count as a URL).
    @Test(arguments: ["Safari.app", "Xcode.app", "key.pub", "book.mobi"])
    func bundleAndFileNamesAreNotOfferedAsWebAddresses(_ input: String) {
        #expect(URLDetector.detect(input) == nil, "\(input) -> \(URLDetector.detect(input)?.absoluteString ?? "")")
        let kinds = SearchTable(engines: DefaultEngines.all).results(for: input).map(\.kind)
        #expect(!kinds.contains(.openURL), "\(input): \(kinds)")
    }

    /// The README documents "three or more labels" as a strong signal (and
    /// the kit's own tests accept `a.b.sh`), but in a file launcher that turns
    /// ordinary multi-dot file names into URLs. Same heuristic trade-off as
    /// the test above; reported together as one minor finding.
    @Test(arguments: ["archive.tar.gz", "jquery.min.js", "index.d.ts", "app.config.js"])
    func multiDotFileNamesAreNotOfferedAsWebAddresses(_ input: String) {
        #expect(URLDetector.detect(input) == nil, "\(input) -> \(URLDetector.detect(input)?.absoluteString ?? "")")
    }

    /// The scheme test looks for the first "://" anywhere in the text, so a
    /// scheme-less address whose path or query contains another URL is
    /// rejected outright (text before "://" is not "http").
    @Test(arguments: [
        ("example.com/login?next=https://x.com", "https://example.com/login?next=https://x.com"),
        ("web.archive.org/web/2020/https://example.com", "https://web.archive.org/web/2020/https://example.com"),
        ("localhost:3000/cb?next=http://x.y", "http://localhost:3000/cb?next=http://x.y"),
    ])
    func schemeLessAddressContainingANestedURLIsDetected(_ input: String, _ expected: String) {
        #expect(URLDetector.detect(input)?.absoluteString == expected)
    }

    /// With an explicit scheme every host and port check is skipped: whatever
    /// `URL(string:)` tolerates becomes an open-URL row, although the same
    /// text without the scheme is (correctly) rejected.
    @Test(arguments: ["https://example.com:99999", "http://256.256.256.256", "https://."])
    func explicitSchemeDoesNotBypassHostAndPortChecks(_ input: String) {
        #expect(URLDetector.detect(input) == nil, "\(input) -> \(URLDetector.detect(input)?.absoluteString ?? "")")
    }
}

// MARK: - 11. Keystroke path: unbounded input

@Suite struct ReviewKeystrokeTests {
    /// Originally nothing bounded the input on the keystroke path: a 1 MB
    /// paste was encoded, parsed and copied into every row title (tens of
    /// milliseconds). Input over `SearchTable.maxInputBytes` now gives no
    /// rows; HardeningTests checks the rows produced right at the cap.
    @Test func hugePastedInputProducesBoundedRows() {
        let table = SearchTable(engines: DefaultEngines.all)
        let big = "w " + String(repeating: "lorem ipsum dolor ", count: 60_000)   // ~1 MB
        var rows: [SearchResult] = []
        let elapsed = ContinuousClock().measure { table.results(for: big, into: &rows) }
        print("REVIEW 1 MB input: \(elapsed) for \(rows.count) rows, title bytes \(rows.map { $0.title.utf8.count })")
        for row in rows {
            #expect(row.title.utf8.count <= 4096, "\(row.kind) title is \(row.title.utf8.count) bytes")
        }
    }
}

// MARK: - 12..15. OpenSearch

@Suite struct ReviewOpenSearchTests {
    func doc(_ body: String) -> Data {
        Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
            + "<OpenSearchDescription xmlns=\"http://a9.com/-/spec/opensearch/1.1/\">\(body)</OpenSearchDescription>").utf8)
    }

    /// A media type with a parameter is still text/html.
    @Test func typeAttributeWithCharsetParameterIsRecognised() throws {
        let d = try OpenSearchParser.parse(doc("""
            <ShortName>x</ShortName>
            <Url type="text/html; charset=UTF-8" template="https://e.com/?q={searchTerms}"/>
            """))
        #expect(d.urlTemplate == "https://e.com/?q={searchTerms}")
    }

    /// Element text is cut at 4096 characters, so an inline `data:` icon
    /// (common in search-plugin documents) comes back as a corrupt, non-nil
    /// `imageURL` that then becomes the engine's `iconHint`.
    @Test func inlineDataImageIsNotTruncated() throws {
        let dataURI = "data:image/png;base64," + String(repeating: "QUJD", count: 3000)   // 12 KB
        let d = try OpenSearchParser.parse(doc("""
            <ShortName>x</ShortName><Image>\(dataURI)</Image>
            <Url type="text/html" template="https://e.com/?q={searchTerms}"/>
            """))
        #expect(d.imageURL == nil || d.imageURL == dataURI,
                "imageURL is a \(d.imageURL?.count ?? 0)-character prefix of a \(dataURI.count)-character data URI")
    }

    /// `<Param>` names and values are appended raw. A space rejects the whole
    /// document; "&" and "#" rewrite the URL's structure; and with a template
    /// that has a fragment the parameters land inside the fragment.
    @Test func paramChildrenArePercentEncodedAndPlacedInTheQuery() throws {
        let spaced = try? OpenSearchParser.parse(doc("""
            <ShortName>x</ShortName>
            <Url type="text/html" template="https://e.com/s">
              <Param name="q" value="{searchTerms}"/><Param name="src" value="my plugin"/>
            </Url>
            """))
        #expect(spaced != nil, "a space in a Param value rejects the whole document")

        let injected = try OpenSearchParser.parse(doc("""
            <ShortName>x</ShortName>
            <Url type="text/html" template="https://e.com/s">
              <Param name="q" value="{searchTerms}"/><Param name="src" value="a&amp;b=c#frag"/>
            </Url>
            """))
        let url = try #require(try SearchTemplate(injected.urlTemplate).url(for: "cats"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.map(\.name) == ["q", "src"], "Param value changed the query structure: \(url.absoluteString)")
        #expect(url.fragment == nil, "Param value created a fragment: \(url.absoluteString)")

        let fragment = try OpenSearchParser.parse(doc("""
            <ShortName>x</ShortName>
            <Url type="text/html" template="https://e.com/s#top"><Param name="q" value="{searchTerms}"/></Url>
            """))
        let furl = try #require(try SearchTemplate(fragment.urlTemplate).url(for: "cats"))
        #expect(furl.query == "q=cats", "the search terms ended up in the fragment: \(furl.absoluteString)")
    }

    /// README: "any document with a DTD or entity declaration [is] refused".
    /// The DOCTYPE pre-check only sees ASCII-compatible encodings; a UTF-16
    /// document with a DTD (internal subset, no entities) is accepted.
    @Test func utf16DocumentWithADoctypeIsRefusedAsTheReadmeSays() {
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-16\"?>"
            + "<!DOCTYPE OpenSearchDescription [<!ELEMENT ShortName (#PCDATA)>]>"
            + "<OpenSearchDescription xmlns=\"http://a9.com/-/spec/opensearch/1.1/\"><ShortName>x</ShortName>"
            + "<Url type=\"text/html\" template=\"https://e.com/?q={searchTerms}\"/></OpenSearchDescription>"
        #expect(throws: OpenSearchError.containsEntityDeclarations) {
            try OpenSearchParser.parse(xml.data(using: .utf16)!)
        }
    }
}
