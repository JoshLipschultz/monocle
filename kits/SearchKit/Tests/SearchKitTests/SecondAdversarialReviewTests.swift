import Foundation
import Synchronization
import Testing
import SearchKit

// Second adversarial review of SearchKit (28 Nov 2026).
//
// Every test in this file states a defect that exists in the kit as reviewed
// and FAILS until it is fixed. Only the public API is used (no @testable).
// Nothing here opens a URL, touches the network, or writes outside memory:
// storage is `InMemorySearchStorage` or a private in-memory fake, and the XML
// documents are built in the test and contain no external identifiers.
//
// Ordered by severity: R2-1 is the one that can hang the app; the rest are
// wrong results, silent loss, or claims the code does not back.

private func engine(_ id: String, _ keyword: String, _ template: String, name: String? = nil) -> SearchEngine {
    SearchEngine(id: id, keyword: keyword, name: name ?? id, urlTemplate: template)
}

private func openSearch(_ body: String) -> Data {
    Data("<OpenSearchDescription xmlns=\"http://a9.com/-/spec/opensearch/1.1/\"><ShortName>X</ShortName>\(body)</OpenSearchDescription>".utf8)
}

// MARK: - R2-1 (major). OpenSearch: quadratic time on a hostile <Param>

@Suite struct Review2OpenSearchCostTests {
    /// `URLElement.formEncoded` scans the whole rest of the value for a "}"
    /// every time it meets a "{" (`bytes[i...].contains("}")`). A value made
    /// of "{" with no "}" is therefore O(n²). Measured here in debug:
    /// 2,000 bytes 0.06 s, 8,000 bytes 0.84 s, 32,000 bytes 13 s; in release
    /// 6,000 bytes 4.7 ms. The parser accepts documents up to 1 MB, which
    /// extrapolates to about two minutes in release and hours in debug. The
    /// bytes come from a web site, so this is an untrusted-input hang.
    @Test func paramValueOfOpenBracesIsParsedInLinearTime() {
        func doc(_ n: Int) -> Data {
            openSearch("<Url type=\"text/html\" template=\"https://example.com/s?q={searchTerms}\">"
                + "<Param name=\"a\" value=\"\(String(repeating: "{", count: n))\"/></Url>")
        }
        func seconds(_ n: Int) -> Double {
            let data = doc(n)
            let clock = ContinuousClock()
            var best = Double.infinity
            for _ in 0..<3 {
                let d = clock.measure { _ = try? OpenSearchParser.parse(data) }
                best = min(best, Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
            }
            return best
        }
        let small = seconds(1_500)
        let large = seconds(6_000)
        // Four times the input should cost about four times as long. The
        // absolute escape hatch keeps a fixed parser (a 6 KB document is
        // well under a millisecond when linear) from failing on timer
        // noise, and is low enough that the quadratic code still fails in
        // a release build.
        #expect(large < 0.002 || large / small < 8,
                "4x the input took \(large / small)x as long (\(small) s -> \(large) s): quadratic")
    }

    /// Nothing bounds a template taken from an OpenSearch document. Each
    /// `{searchTerms}` repeats the query, so a 260 KB template with 20,000
    /// placeholders passes `parse` and `SearchValidation.validate` with no
    /// issue and then builds a multi-megabyte URL on every keystroke (a
    /// 910 KB template measured 237 ms and a 14 MB URL for 200 typed
    /// characters; at the 2,048-byte input cap it would allocate ~430 MB).
    /// The input cap was added for exactly this reason; the template side
    /// has no equivalent. Refusing the document or the engine is a fine fix.
    @Test func aTemplateFromAnOpenSearchDocumentCannotMultiplyTheQueryWithoutBound() throws {
        let template = "https://example.com/?q=" + String(repeating: "{searchTerms}", count: 20_000)
        guard let description = try? OpenSearchParser.parse(openSearch("<Url type=\"text/html\" template=\"\(template)\"/>")) else {
            return   // refused at import: fixed
        }
        let bomb = description.engine(keyword: "bomb", id: "bomb")
        guard SearchValidation.validate(bomb, others: []).isEmpty else {
            return   // refused at validation: fixed
        }
        let table = SearchTable(engines: [bomb], fallbackIDs: ["bomb"])
        let rows = table.results(for: String(repeating: "x", count: 100))
        let bytes = rows.first?.url?.absoluteString.utf8.count ?? 0
        #expect(bytes < 1_000_000, "100 typed characters produced a \(bytes)-byte URL on the keystroke path")
    }
}

// MARK: - R2-2. Store: restore does nothing, and two silent-loss paths

/// A storage adapter written the obvious way: only the two required methods.
private final class MinimalStorage: SearchStorage {
    let bytes: Mutex<Data?>
    init(_ data: Data?) { bytes = Mutex(data) }
    func load() throws -> Data? { bytes.withLock { $0 } }
    func save(_ data: Data) throws { bytes.withLock { $0 = data } }
}

@Suite struct Review2StoreTests {
    let google = engine("google", "g", "https://www.google.com/search?q={searchTerms}", name: "Google")
    let shippedKagi = engine("kagi", "kg", "https://kagi.com/search?q={searchTerms}", name: "Kagi")

    /// A user engine whose id a later default table also ships is treated as
    /// an override of that default (`resolve` says so in a comment), and the
    /// store reports it as a modified default. But `restoreDefault(id:)`
    /// only clears `overrides` and `removedDefaultIDs`; the engine lives in
    /// `custom`, so the call succeeds, saves nothing and changes nothing.
    /// "Restores one shipped default (edited or removed) to its shipped
    /// values" is not what happens, and no error says so.
    @Test func restoreDefaultRestoresADefaultShadowedByAUserEngineWithTheSameID() throws {
        let storage = InMemorySearchStorage()
        try SearchEngineStore(storage: storage, defaults: [google], defaultFallbackIDs: [])
            .add(engine("kagi", "k", "https://my-kagi.example/?q={searchTerms}", name: "My Kagi"))

        let store = SearchEngineStore(storage: storage, defaults: [google, shippedKagi], defaultFallbackIDs: [])
        #expect(store.isDefault(id: "kagi"))
        #expect(store.isModifiedDefault(id: "kagi"))    // the store itself calls it a modified default

        try store.restoreDefault(id: "kagi")
        #expect(store.table.engine(id: "kagi") == shippedKagi)
        #expect(!store.isModifiedDefault(id: "kagi"))
    }

    /// The only way to get the shipped engine back one at a time today is
    /// to remove it and then restore it: `remove` clears the user engine
    /// and marks the default removed, and `restoreDefault` then un-removes
    /// it. Shown here so the fix can be checked against the working path.
    @Test func restoreDefaultAgreesWithRemoveThenRestore() throws {
        let storage = InMemorySearchStorage()
        try SearchEngineStore(storage: storage, defaults: [google], defaultFallbackIDs: [])
            .add(engine("kagi", "k", "https://my-kagi.example/?q={searchTerms}", name: "My Kagi"))
        let direct = SearchEngineStore(storage: storage, defaults: [google, shippedKagi], defaultFallbackIDs: [])
        try direct.restoreDefault(id: "kagi")
        let viaRestore = direct.table.engine(id: "kagi")

        try direct.remove(id: "kagi")
        try direct.restoreDefault(id: "kagi")
        #expect(direct.table.engine(id: "kagi") == shippedKagi)   // this path works today
        #expect(viaRestore == shippedKagi)                          // this one does not
    }

    /// `SearchStorage.preserveUnreadable` has a default implementation that
    /// does nothing and reports success. A storage that implements only
    /// `load` and `save` (as the kit's own `FailingStorage` test double
    /// does) therefore "preserves" unusable bytes nowhere, the store leaves
    /// editing enabled, and the first edit overwrites them. The README's
    /// promise ("the bytes are handed to `preserveUnreadable` before
    /// anything overwrites them ... so the file is never overwritten
    /// unseen") holds only for the two storages the kit ships.
    @Test func unusableBytesSurviveAnEditWhenTheStorageHasNoPreserveStep() throws {
        let precious = Data("{\"version\":2,\"engines\":[\"written by a newer build\"]}".utf8)
        let storage = MinimalStorage(precious)
        let store = SearchEngineStore(storage: storage)
        #expect(store.loadIssue == .unsupportedVersion(2))

        // Either the store refuses to edit, or the bytes are still there
        // afterwards. Today neither holds.
        let refused = store.isEditingBlocked
        _ = try? store.remove(id: "reddit")
        let survived = storage.bytes.withLock { $0 } == precious
        #expect(refused || survived, "bytes the store could not read were overwritten with nothing kept")
    }

    /// The store reads the file once, at init, and every later save writes
    /// its own in-memory state over whatever is there. A second store on the
    /// same storage (or a hand edit of the JSON while the app runs, which
    /// the README otherwise goes out of its way to protect) is silently
    /// undone by the next edit: no merge, no `preserveUnreadable`, no error.
    @Test func anEditDoesNotSilentlyDiscardChangesWrittenSinceTheStoreLoaded() throws {
        let storage = InMemorySearchStorage()
        let launcher = SearchEngineStore(storage: storage)
        let settings = SearchEngineStore(storage: storage)

        try launcher.add(engine("one", "one", "https://one.example/?q={searchTerms}"))
        let afterFirst = try #require(storage.current)
        try settings.add(engine("two", "two", "https://two.example/?q={searchTerms}"))

        let reloaded = SearchEngineStore(storage: storage)
        let kept = reloaded.table.engine(id: "one") != nil
        let setAside = storage.preserved == afterFirst
        #expect(kept || setAside, "engine \"one\" was erased by an edit made through another store, with no copy kept")
    }
}

// MARK: - R2-3. URL detection: explicit URLs refused, garbage accepted

@Suite struct Review2URLDetectionTests {
    /// The brief asks for an open-URL item for "https://…". A host label
    /// with an underscore is refused even with an explicit scheme, although
    /// such hosts are real (older S3 bucket names, Docker Compose service
    /// names, many intranet hosts) and `SearchTemplate` accepts the very
    /// same host in a template. The row is silently missing; the user only
    /// gets "Search Google for “https://…”".
    @Test(arguments: [
        "https://my_bucket.s3.amazonaws.com/report.pdf",
        "http://my_service:8080/health",
        "https://api_v2.example.com",
    ])
    func explicitURLWithAnUnderscoreInTheHostIsOffered(_ input: String) {
        #expect(URLDetector.detect(input)?.absoluteString == input)
        let rows = SearchTable(engines: DefaultEngines.all).results(for: input)
        #expect(rows.contains { $0.kind == .openURL }, "no open-URL row for \(input)")
        // Control (passes today): the validator accepts an engine on an
        // underscore host, so the kit is not consistently strict about it.
        let e = engine("x", "x", "https://my_bucket.s3.amazonaws.com/?q={searchTerms}")
        #expect(SearchValidation.validate(e, others: []).isEmpty)
    }

    /// "localhost" is special-cased by exact, case-sensitive comparison and
    /// only together with "/" as a suffix. So "localhost:3000", "localhost"
    /// and "localhost/x" work, "Localhost:3000" works, but "Localhost",
    /// "localhost?debug=1" and "localhost#top" are not addresses.
    @Test(arguments: ["Localhost", "LOCALHOST", "localhost?debug=1", "localhost#top"])
    func localhostIsDetectedHoweverItIsWritten(_ input: String) {
        let url = URLDetector.detect(input)
        #expect(url?.host?.lowercased() == "localhost", "\(input) -> \(url?.absoluteString ?? "nil")")
        #expect(url?.scheme?.lowercased() == "http")
    }

    /// The bracketed-IPv6 branch accepts anything made of hex digits, ":"
    /// and "." that contains one ":". These are offered as "Open …" rows.
    @Test(arguments: ["[:::::::::]", "[..:]", "[:.:.:]", "http://[.:.]/", "[1:2:3:4:5:6:7:8:9:a:b:c]"])
    func nonsenseInBracketsIsNotAnIPv6Address(_ input: String) {
        #expect(URLDetector.detect(input) == nil, "offered \(URLDetector.detect(input)?.absoluteString ?? "")")
    }

    /// A nit, kept because it exposes a weak existing test. An explicit
    /// scheme is passed through as typed, so the URL's scheme is "HTTPS" or
    /// "hTTp". The kit's own `neverCrashesOnGarbage` asserts
    /// `url.scheme == "http" || url.scheme == "https"` for every detected
    /// URL, but its alphabet has no "h", "t", "p" or "s", so it can never
    /// reach the explicit-scheme branch and does not notice. An adapter
    /// that makes the same check before opening would drop these.
    @Test(arguments: ["HTTPS://example.com/Path", "Http://example.com", "hTTp://localhost:3000"])
    func detectedURLHasALowercaseScheme(_ input: String) {
        let scheme = URLDetector.detect(input)?.scheme
        #expect(scheme == "http" || scheme == "https", "scheme is \(scheme ?? "nil")")
    }
}

// MARK: - R2-4. Validation lets through what cannot work

@Suite struct Review2ValidationTests {
    /// Template validation checks the host only as far as Foundation does,
    /// so authorities that can never resolve are saved as valid engines:
    /// an out-of-range port, an empty or dot-only host, an out-of-range
    /// IPv4 address. `URLDetector` refuses every one of these same
    /// authorities when typed (asserted first), so the two halves of the kit
    /// disagree about what a host is.
    @Test(arguments: [
        "https://example.com:99999/",
        "https://./",
        "https://.com/",
        "https://example..com/",
        "https://-/",
        "https://999.999.999.999/",
        "https://[zz]/",
    ])
    func templateWithAnImpossibleAuthorityIsFlagged(_ prefix: String) {
        #expect(URLDetector.detect(prefix) == nil)                 // the detector knows it is not an address
        let e = engine("x", "x", prefix + "?q={searchTerms}")
        let issues = SearchValidation.validate(e, others: [])
        #expect(issues.contains { $0.field == .urlTemplate }, "accepted as a valid engine: \(prefix)")
    }

    /// Keyword validation rejects whitespace and control characters but not
    /// the other invisible ones. "w" followed by a zero-width joiner is
    /// accepted next to the shipped "w" (not a duplicate), is displayed
    /// identically, and can never be typed, so the engine is unreachable
    /// with nothing reported. The same goes for a zero-width space inside
    /// the keyword, a byte-order mark, a bidi override, a soft hyphen, or a
    /// keyword that is only a combining mark.
    @Test(arguments: ["w\u{200D}", "a\u{200B}b", "\u{FEFF}x", "\u{202E}x", "\u{0301}", "x\u{00AD}y"])
    func keywordWithInvisibleCharactersIsRejected(_ keyword: String) {
        let reasons = SearchValidation.validateKeyword(keyword, engineID: nil, others: DefaultEngines.all)
        #expect(!reasons.isEmpty, "accepted keyword \(keyword.debugDescription)")
    }

    /// `SearchTable.inactiveEngineIDs` is documented as "engines that cannot
    /// be reached by keyword". A keyword containing whitespace (from a
    /// hand-edited file; the store's validation is not applied on load) can
    /// never equal the first whitespace-delimited token, yet the engine is
    /// reported as active.
    @Test func engineWhoseKeywordCanNeverMatchIsReportedInactive() {
        let table = SearchTable(engines: [
            engine("sp", "my key", "https://sp.example/?q={searchTerms}"),
        ], fallbackIDs: [])
        #expect(table.results(for: "my key cats").isEmpty)        // unreachable, as expected
        #expect(table.inactiveEngineIDs == ["sp"])
    }
}

// MARK: - R2-5. OpenSearch: README claims and a needless refusal

@Suite struct Review2OpenSearchTests {
    /// README: "any document with a DTD or entity declaration [is] refused".
    /// The byte pre-check looks for "<!DOCTYPE" in UTF-8 and UTF-16 only.
    /// XMLParser also reads UTF-32, so the same document in UTF-32BE gets
    /// past the pre-check and, having no entity declarations for the
    /// delegate to catch, is parsed and returned. (No external identifier is
    /// used here; that case was deliberately not tried.)
    @Test func utf32DocumentWithADoctypeIsRefused() throws {
        let text = "<?xml version=\"1.0\" encoding=\"UTF-32\"?><!DOCTYPE OpenSearchDescription>"
            + "<OpenSearchDescription xmlns=\"http://a9.com/-/spec/opensearch/1.1/\"><ShortName>X</ShortName>"
            + "<Url type=\"text/html\" template=\"https://example.com/s?q={searchTerms}\"/></OpenSearchDescription>"
        let data = try #require(text.data(using: .utf32BigEndian))
        // Control: the identical document is refused in UTF-8.
        #expect(throws: OpenSearchError.containsEntityDeclarations) { try OpenSearchParser.parse(Data(text.replacingOccurrences(of: "UTF-32", with: "UTF-8").utf8)) }
        #expect(throws: OpenSearchError.self) { try OpenSearchParser.parse(data) }
    }

    /// The parser commits to the first GET text/html `<Url>` and fails the
    /// whole document if that one needs a parameter it does not know, even
    /// when the next `<Url>` is perfectly usable. OpenSearch 1.1 says a
    /// client that cannot supply a required parameter should not use *that
    /// template*, not that it should give up.
    @Test func aUrlWithAnUnknownRequiredParameterIsSkippedInFavourOfAUsableOne() throws {
        let data = openSearch(
            "<Url type=\"text/html\" template=\"https://example.com/s?q={searchTerms}&amp;key={custom:apiKey}\"/>"
            + "<Url type=\"text/html\" template=\"https://example.com/plain?q={searchTerms}\"/>")
        let description = try OpenSearchParser.parse(data)
        #expect(description.urlTemplate == "https://example.com/plain?q={searchTerms}")
    }
}
