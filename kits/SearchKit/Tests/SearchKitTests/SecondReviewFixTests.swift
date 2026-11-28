import Foundation
import Synchronization
import Testing
@testable import SearchKit

// Tests for the behaviour added while fixing the second adversarial review
// (`SecondAdversarialReviewTests.swift` holds the reviewer's own cases):
// template bounds, the linear `<Param>` encoder, the OpenSearch encoding
// gate and candidate choice, re-reading the storage before an edit, the
// stricter host / IPv6 / keyword rules. No document here has an external
// identifier, and storage is in memory.

private func engine(_ id: String, _ keyword: String, _ template: String, name: String? = nil) -> SearchEngine {
    SearchEngine(id: id, keyword: keyword, name: name ?? id, urlTemplate: template)
}

private let namespace = "xmlns=\"http://a9.com/-/spec/opensearch/1.1/\""

private func openSearch(_ body: String) -> Data {
    Data("<OpenSearchDescription \(namespace)><ShortName>X</ShortName>\(body)</OpenSearchDescription>".utf8)
}

// MARK: - Template bounds

@Suite struct TemplateBoundsTests {
    @Test func lengthLimitIsExact() throws {
        let head = "https://example.com/?q={searchTerms}&pad="
        let atLimit = head + String(repeating: "a", count: SearchTemplate.maxTemplateBytes - head.utf8.count)
        #expect(atLimit.utf8.count == SearchTemplate.maxTemplateBytes)
        #expect(throws: Never.self) { try SearchTemplate(atLimit) }
        #expect(throws: SearchTemplateError.tooLong) { try SearchTemplate(atLimit + "a") }
        // Multi-byte text is counted in bytes, and surrounding whitespace is not counted.
        #expect(throws: SearchTemplateError.tooLong) {
            try SearchTemplate(head + String(repeating: "é", count: SearchTemplate.maxTemplateBytes / 2))
        }
        #expect(throws: Never.self) { try SearchTemplate("  " + atLimit + "\n") }
    }

    @Test func placeholderLimitIsExact() throws {
        let base = "https://example.com/?q="
        let ok = try SearchTemplate(base + String(repeating: "{searchTerms}", count: SearchTemplate.maxPlaceholders))
        #expect(ok.contexts.count == SearchTemplate.maxPlaceholders)
        #expect(throws: SearchTemplateError.tooManyPlaceholders) {
            try SearchTemplate(base + String(repeating: "{searchTerms}", count: SearchTemplate.maxPlaceholders + 1))
        }
    }

    /// The largest URL the keystroke path can be made to build.
    @Test func worstCaseExpansionIsBounded() throws {
        let template = "https://example.com/?q=" + String(repeating: "{searchTerms}", count: SearchTemplate.maxPlaceholders)
        let table = SearchTable(engines: [engine("big", "big", template)], fallbackIDs: ["big"])
        let rows = table.results(for: String(repeating: "\u{20AC}", count: SearchTable.maxInputBytes / 3))
        let bytes = try #require(rows.first?.url?.absoluteString.utf8.count)
        #expect(bytes <= SearchTemplate.maxTemplateBytes + SearchTemplate.maxPlaceholders * SearchTable.maxInputBytes * 3)
    }

    @Test func limitsReachValidationTheTableAndTheStore() throws {
        let bomb = engine("bomb", "bomb", "https://example.com/?q=" + String(repeating: "{searchTerms}", count: 9))
        #expect(SearchValidation.validate(bomb, others: []) == [.init(field: .urlTemplate, reason: .template(.tooManyPlaceholders))])
        let table = SearchTable(engines: [bomb], fallbackIDs: ["bomb"])
        #expect(table.inactiveEngineIDs == ["bomb"])
        #expect(table.results(for: "bomb x").isEmpty)
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        #expect(throws: SearchStoreError.self) { try store.add(bomb) }
    }
}

// MARK: - OpenSearch

@Suite struct OpenSearchParamEncodingTests {
    func template(param value: String) throws -> String {
        let escaped = value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
        return try OpenSearchParser.parse(openSearch(
            "<Url type=\"text/html\" template=\"https://example.com/s?q={searchTerms}\"><Param name=\"a\" value=\"\(escaped)\"/></Url>"
        )).urlTemplate
    }

    /// The single-pass encoder gives the same answers as the scan it replaced.
    @Test func placeholdersAndStrayBraces() throws {
        #expect(try template(param: "x{startPage?}y") == "https://example.com/s?q={searchTerms}&a=xy")
        #expect(try template(param: "a b&c") == "https://example.com/s?q={searchTerms}&a=a+b%26c")
        #expect(try template(param: "a{b") == "https://example.com/s?q={searchTerms}&a=a%7Bb")       // no "}" follows
        #expect(try template(param: "{count}{") == "https://example.com/s?q={searchTerms}&a=20%7B")  // "{" after the last "}"
        #expect(try template(param: "a}b") == "https://example.com/s?q={searchTerms}&a=a%7Db")
    }

    /// Hostile brace runs of every shape finish quickly and never succeed
    /// with a broken template.
    @Test(arguments: [
        String(repeating: "{", count: 200_000),
        String(repeating: "{", count: 200_000) + "}",
        String(repeating: "{}", count: 100_000),
        String(repeating: "}", count: 200_000),
        String(repeating: "{searchTerms}", count: 20_000),
    ])
    func hugeBraceRunsAreCheap(_ value: String) {
        let data = openSearch("<Url type=\"text/html\" template=\"https://example.com/s?q={searchTerms}\">"
            + "<Param name=\"a\" value=\"\(value)\"/></Url>")
        let clock = ContinuousClock()
        var result: Result<OpenSearchDescription, OpenSearchError>?
        let elapsed = clock.measure { result = Result { () throws(OpenSearchError) in try OpenSearchParser.parse(data) } }
        print("OpenSearch hostile <Param> (\(value.utf8.count) bytes): \(elapsed)")
        #expect(elapsed < .seconds(2))          // was minutes when quadratic; milliseconds now
        if case .success(let d) = result {
            #expect((try? SearchTemplate(d.urlTemplate)) != nil)
        }
    }

    @Test func hugeTemplateAttributeIsRefusedAsACandidate() {
        let long = "https://example.com/s?q={searchTerms}&amp;x=" + String(repeating: "a", count: 100_000)
        #expect(throws: OpenSearchError.invalidTemplate(.tooLong)) {
            try OpenSearchParser.parse(openSearch("<Url type=\"text/html\" template=\"\(long)\"/>"))
        }
    }
}

@Suite struct OpenSearchCandidateTests {
    @Test func firstUsableResultsUrlWins() throws {
        let long = "https://example.com/long?q={searchTerms}&amp;x=" + String(repeating: "a", count: 3000)
        let d = try OpenSearchParser.parse(openSearch(
            "<Url type=\"text/html\" template=\"\(long)\"/>"
            + "<Url type=\"text/html\" template=\"ftp://example.com/?q={searchTerms}\"/>"
            + "<Url type=\"text/html\" template=\"https://example.com/a?q={searchTerms}&amp;k={custom:key}\"/>"
            + "<Url type=\"text/html\" template=\"https://example.com/good?q={searchTerms}\"/>"
            + "<Url type=\"text/html\" template=\"https://example.com/later?q={searchTerms}\"/>"))
        #expect(d.urlTemplate == "https://example.com/good?q={searchTerms}")
    }

    @Test func whenNoneIsUsableTheFirstErrorIsReported() {
        #expect(throws: OpenSearchError.unsupportedParameter("custom:key")) {
            try OpenSearchParser.parse(openSearch(
                "<Url type=\"text/html\" template=\"https://example.com/a?q={searchTerms}&amp;k={custom:key}\"/>"
                + "<Url type=\"text/html\" template=\"ftp://example.com/?q={searchTerms}\"/>"))
        }
        #expect(throws: OpenSearchError.noSearchURL) {
            try OpenSearchParser.parse(openSearch("<Url type=\"application/rss+xml\" template=\"https://example.com/?q={searchTerms}\"/>"))
        }
    }

    @Test func anUnusableSuggestionsUrlIsSkippedForALaterOne() throws {
        let d = try OpenSearchParser.parse(openSearch(
            "<Url type=\"text/html\" template=\"https://example.com/s?q={searchTerms}\"/>"
            + "<Url type=\"application/x-suggestions+json\" template=\"https://example.com/ac?q={searchTerms}&amp;k={custom:key}\"/>"
            + "<Url type=\"application/x-suggestions+json\" template=\"https://example.com/ac2?q={searchTerms}\"/>"))
        #expect(d.suggestionsTemplate == "https://example.com/ac2?q={searchTerms}")
    }
}

@Suite struct OpenSearchEncodingGateTests {
    static func text(label: String?, doctype: Bool) -> String {
        (label.map { "<?xml version=\"1.0\" encoding=\"\($0)\"?>" } ?? "")
            + (doctype ? "<!DOCTYPE OpenSearchDescription>" : "")
            + "<OpenSearchDescription \(namespace)><ShortName>X</ShortName>"
            + "<Url type=\"text/html\" template=\"https://example.com/s?q={searchTerms}\"/></OpenSearchDescription>"
    }

    static let encodings: [(String.Encoding, [String?])] = [
        (.utf8, [nil, "UTF-8", "utf-8", "UTF-16", "UTF-32", "UTF-7", "IBM037", "Shift_JIS", "ISO-8859-1", "windows-1252", "US-ASCII"]),
        (.ascii, [nil, "US-ASCII"]),
        (.isoLatin1, [nil, "ISO-8859-1"]),
        (.windowsCP1252, ["windows-1252"]),
        (.utf16, [nil, "UTF-16", "UTF-8", "UTF-32"]),               // with BOM
        (.utf16LittleEndian, [nil, "UTF-16", "UTF-16LE", "UTF-8"]),
        (.utf16BigEndian, [nil, "UTF-16", "UTF-16BE", "UTF-8"]),
        (.utf32, [nil, "UTF-32", "UTF-8", "UTF-16"]),               // with BOM
        (.utf32LittleEndian, [nil, "UTF-32", "UTF-32LE", "UTF-8"]),
        (.utf32BigEndian, [nil, "UTF-32", "UTF-32BE", "UTF-8"]),
        (.shiftJIS, [nil, "Shift_JIS"]),
        (.japaneseEUC, [nil, "EUC-JP"]),
        (.iso2022JP, [nil, "ISO-2022-JP"]),
        (.macOSRoman, [nil, "macintosh"]),
        (.isoLatin2, [nil, "ISO-8859-2"]),
        (.windowsCP1251, [nil, "windows-1251"]),
    ]

    /// The claim the README makes: whatever the encoding and whatever the
    /// declaration says, a document with a DOCTYPE is never returned.
    @Test func aDoctypeIsRefusedInEveryEncodingAndUnderEveryLabel() throws {
        var accepted: [String] = []
        for (encoding, labels) in Self.encodings {
            for label in labels {
                let name = "\(encoding) label=\(label ?? "none")"
                let hostile = try #require(Self.text(label: label, doctype: true).data(using: encoding))
                #expect(throws: OpenSearchError.self, "\(name)") { try OpenSearchParser.parse(hostile) }
                let benign = try #require(Self.text(label: label, doctype: false).data(using: encoding))
                if (try? OpenSearchParser.parse(benign)) != nil { accepted.append(name) }
            }
        }
        print("OpenSearch encodings accepted without a DOCTYPE:", accepted)
        // The ones the kit promises to read.
        for expected in ["Unicode (UTF-8) label=none", "Unicode (UTF-8) label=UTF-8", "Unicode (UTF-16) label=UTF-16"] {
            #expect(accepted.contains(expected), "\(expected) not in \(accepted)")
        }
    }

    /// The two UCS-4 byte orders `String.Encoding` cannot produce ("2143"
    /// and "3412"), without a BOM: each character is four bytes with the
    /// ASCII value in the second or third. Neither is UTF-16, and a DOCTYPE
    /// in them is invisible to a UTF-8 or UTF-16 byte scan, so they must be
    /// refused before the parser.
    @Test func unusualUCS4ByteOrdersAreRefused() {
        for doctype in [true, false] {
            let ascii = Array(Self.text(label: nil, doctype: doctype).utf8)
            let order3412 = Data(ascii.flatMap { [0, $0, 0, 0] })
            let order2143 = Data(ascii.flatMap { [0, 0, $0, 0] })
            #expect(throws: OpenSearchError.self) { try OpenSearchParser.parse(order3412) }
            #expect(throws: OpenSearchError.self) { try OpenSearchParser.parse(order2143) }
            // With the BOMs those orders would carry.
            #expect(throws: OpenSearchError.self) { try OpenSearchParser.parse(Data([0xFE, 0xFF, 0, 0]) + order3412) }
            #expect(throws: OpenSearchError.self) { try OpenSearchParser.parse(Data([0, 0, 0xFF, 0xFE]) + order2143) }
        }
        // A UTF-16 BOM followed by something that is not UTF-16 markup.
        #expect(throws: OpenSearchError.self) { try OpenSearchParser.parse(Data([0xFF, 0xFE, 0x3C, 0x3C, 0x00, 0x00])) }
        #expect(throws: OpenSearchError.self) { try OpenSearchParser.parse(Data([0xFE, 0xFF, 0x00])) }
    }

    @Test func utf32IsRefusedOutrightAndNamed() throws {
        for encoding in [String.Encoding.utf32, .utf32LittleEndian, .utf32BigEndian] {
            let data = try #require(Self.text(label: nil, doctype: false).data(using: encoding))
            #expect(throws: OpenSearchError.unsupportedEncoding("UTF-32")) { try OpenSearchParser.parse(data) }
        }
    }

    @Test(arguments: [
        ("<?xml version=\"1.0\" encoding=\"UTF-7\"?>", OpenSearchError.unsupportedEncoding("utf-7")),
        ("<?xml version='1.0' encoding = 'IBM037' ?>", .unsupportedEncoding("ibm037")),
        ("<?xml version=\"1.0\" encoding=\"UTF-8\" encoding=\"UTF-7\"?>", .unsupportedEncoding("utf-7")),
        ("<?xml version=\"1.0\" ENCODING=\"UTF-7\"?>", .unsupportedEncoding("utf-7")),
        ("<?xml version=\"1.0\" encoding=UTF-8?>", .unsupportedEncoding("unreadable declaration")),
        ("<?xml version=\"1.0\" encoding=\"UTF-16\"?>", .unsupportedEncoding("utf-16")),   // ASCII bytes claiming UTF-16
    ])
    func declarationsOutsideTheAllowListAreRefused(_ declaration: String, _ expected: OpenSearchError) {
        let data = Data((declaration + Self.text(label: nil, doctype: false)).utf8)
        #expect(throws: expected) { try OpenSearchParser.parse(data) }
    }

    @Test func nonMarkupIsMalformedNotACrash() {
        for bytes in [Data("hello".utf8), Data([0x4C, 0x6F, 0xA7, 0x94]), Data([0x20, 0x0A]), Data([0xEF, 0xBB, 0xBF]),
                      Data([0xFF, 0xFE]), Data([0x00]), Data([0x3C]), Data("<?xml version=\"1.0\"".utf8)] {
            #expect(throws: OpenSearchError.self) { try OpenSearchParser.parse(bytes) }
        }
    }

    @Test func latin1DocumentWithAnAccentIsRead() throws {
        let text = "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><OpenSearchDescription \(namespace)>"
            + "<ShortName>Caf\u{E9}</ShortName><Url type=\"text/html\" template=\"https://example.com/s?q={searchTerms}\"/>"
            + "</OpenSearchDescription>"
        let data = try #require(text.data(using: .isoLatin1))
        let d = try OpenSearchParser.parse(data)
        #expect(d.shortName == "Caf\u{E9}")
    }

    @Test func utf8BOMAndLeadingWhitespaceAreFine() throws {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(Self.text(label: "UTF-8", doctype: false).utf8))
        #expect(try OpenSearchParser.parse(data).shortName == "X")
        #expect(try OpenSearchParser.parse(Data(("\n  " + Self.text(label: nil, doctype: false)).utf8)).shortName == "X")
    }
}

// MARK: - Store

/// Only the two required methods, as an adapter might first be written.
private final class TwoMethodStorage: SearchStorage {
    let bytes: Mutex<Data?>
    init(_ data: Data?) { bytes = Mutex(data) }
    func load() throws -> Data? { bytes.withLock { $0 } }
    func save(_ data: Data) throws { bytes.withLock { $0 = data } }
}

/// In-memory storage whose loads can be made to fail, and which counts them.
private final class SwitchableStorage: SearchStorage {
    struct Boom: Error {}
    let bytes = Mutex<Data?>(nil)
    let kept = Mutex<[Data]>([])
    let failLoads = Mutex(false)
    let failPreserve = Mutex(false)
    let loads = Mutex(0)
    func load() throws -> Data? {
        loads.withLock { $0 += 1 }
        if failLoads.withLock({ $0 }) { throw Boom() }
        return bytes.withLock { $0 }
    }
    func save(_ data: Data) throws { bytes.withLock { $0 = data } }
    func preserveUnreadable(_ data: Data) throws {
        if failPreserve.withLock({ $0 }) { throw Boom() }
        kept.withLock { $0.append(data) }
    }
}

@Suite struct ForeignChangeTests {
    let one = engine("one", "one", "https://one.example/?q={searchTerms}")
    let two = engine("two", "two", "https://two.example/?q={searchTerms}")
    let three = engine("three", "three", "https://three.example/?q={searchTerms}")

    @Test func twoStoresOnOneStorageKeepEachOthersEdits() throws {
        let storage = InMemorySearchStorage()
        let a = SearchEngineStore(storage: storage)
        let b = SearchEngineStore(storage: storage)
        try a.add(one)
        try b.add(two)
        try a.remove(id: "reddit")
        try b.setFallbackIDs(["duckduckgo"])
        try a.add(three)
        for store in [a, SearchEngineStore(storage: storage)] {
            #expect(["one", "two", "three"].allSatisfy { store.table.engine(id: $0) != nil })
            #expect(store.table.engine(id: "reddit") == nil)
            #expect(store.table.fallbackIDs == ["duckduckgo"])
        }
        #expect(storage.preserved == nil)        // nothing had to be set aside
        // b has not edited since: it catches up when asked, and only once.
        #expect(b.table.engine(id: "three") == nil)
        #expect(try b.reloadIfChanged())
        #expect(b.table.engine(id: "three") != nil)
        #expect(try !b.reloadIfChanged())
    }

    /// The edit is validated against the adopted state, not the stale one.
    @Test func anEditThatClashesWithAForeignChangeIsRejected() throws {
        let storage = InMemorySearchStorage()
        let a = SearchEngineStore(storage: storage)
        let b = SearchEngineStore(storage: storage)
        try a.add(one)
        #expect(throws: SearchStoreError.self) { try b.add(engine("other", "one", "https://o.example/?q={searchTerms}")) }
        #expect(throws: SearchStoreError.self) { try b.add(one) }                 // same id
        #expect(b.table.engine(id: "one") == one)                                 // adopted even though the edit failed
        #expect(SearchEngineStore(storage: storage).table.engine(id: "one") == one)
    }

    @Test func aHandEditOfTheFileIsPickedUp() throws {
        let storage = InMemorySearchStorage()
        let store = SearchEngineStore(storage: storage)
        try store.add(one)
        let current = try #require(storage.current)
        let edited = String(decoding: current, as: UTF8.self)
            .replacingOccurrences(of: "\"keyword\" : \"one\"", with: "\"keyword\" : \"uno\"")
        #expect(edited.contains("uno"))
        try storage.save(Data(edited.utf8))
        try store.add(two)
        #expect(store.table.engine(forKeyword: "uno")?.id == "one")
        #expect(store.table.engine(id: "two") != nil)
        #expect(store.loadIssue == nil)
    }

    @Test func foreignBytesThatCannotBeUsedAreKeptAsideBeforeTheSave() throws {
        let storage = SwitchableStorage()
        let store = SearchEngineStore(storage: storage)
        try store.add(one)
        let garbage = Data("{ not json".utf8)
        try storage.save(garbage)
        try store.add(two)
        #expect(storage.kept.withLock { $0 } == [garbage])
        #expect(store.loadIssue == .corrupt("not a SearchKit engine file"))
        #expect(store.table.engine(id: "one") != nil)       // the table in memory was kept
        #expect(SearchEngineStore(storage: storage).table.engine(id: "two") != nil)

        // A newer format version, and this time nothing can be kept: refuse.
        let newer = Data("{\"version\":99}".utf8)
        try storage.save(newer)
        storage.failPreserve.withLock { $0 = true }
        #expect(throws: SearchStoreError.storageNotLoaded) { try store.add(three) }
        #expect(throws: SearchStoreError.storageNotLoaded) { try store.reloadIfChanged() }
        #expect(storage.bytes.withLock { $0 } == newer)
        #expect(store.table.engine(id: "three") == nil)
        storage.failPreserve.withLock { $0 = false }
        try store.add(three)
        #expect(storage.kept.withLock { $0 } == [garbage, newer])
        #expect(store.loadIssue == .unsupportedVersion(99))
    }

    @Test func aForeignFileWithABadRowIsAdoptedMinusThatRowAndKeptAside() throws {
        let storage = SwitchableStorage()
        let store = SearchEngineStore(storage: storage)
        let partly = Data("""
            {"version":1,"custom":[{"id":"ok","keyword":"ok","name":"OK","urlTemplate":"https://ok.example/?q={searchTerms}"},{"id":7}]}
            """.utf8)
        try storage.save(partly)
        #expect(try store.reloadIfChanged())
        #expect(store.loadIssue == .skippedRows(1))
        #expect(store.table.engine(id: "ok") != nil)
        #expect(storage.kept.withLock { $0 } == [partly])
    }

    @Test func anEditIsRefusedWhileTheStorageCannotBeReRead() throws {
        let storage = SwitchableStorage()
        let store = SearchEngineStore(storage: storage)
        try store.add(one)
        let before = storage.bytes.withLock { $0 }
        storage.failLoads.withLock { $0 = true }
        #expect(throws: SwitchableStorage.Boom.self) { try store.add(two) }
        #expect(storage.bytes.withLock { $0 } == before)
        #expect(store.table.engine(id: "two") == nil)
        #expect(!store.isEditingBlocked)                    // a passing failure, not a blocked store
        storage.failLoads.withLock { $0 = false }
        try store.add(two)
        #expect(store.table.engine(id: "two") != nil)
    }

    /// The same, through the real file storage in a temporary directory:
    /// two stores taking turns, then the JSON rewritten by hand between edits.
    @Test func foreignChangesThroughTheFileStorage() throws {
        let dir = TempDir()
        let storage = FileSearchStorage(directory: dir.url)
        let a = SearchEngineStore(storage: storage)
        let b = SearchEngineStore(storage: storage)
        try a.add(one)
        try b.add(two)
        try a.remove(id: "reddit")
        #expect(a.table.engine(id: "two") != nil)

        let text = try String(contentsOf: storage.fileURL, encoding: .utf8)
        let edited = text.replacingOccurrences(of: "\"keyword\" : \"one\"", with: "\"keyword\" : \"uno\"")
        #expect(edited != text)
        try Data(edited.utf8).write(to: storage.fileURL, options: .atomic)
        #expect(try b.reloadIfChanged())
        try a.add(three)

        for store in [a, b, SearchEngineStore(storage: storage)] {
            _ = try store.reloadIfChanged()
            #expect(store.table.engine(forKeyword: "uno")?.id == "one")
            #expect(["two", "three"].allSatisfy { store.table.engine(id: $0) != nil })
            #expect(store.table.engine(id: "reddit") == nil)
            #expect(store.loadIssue == nil)
        }
        #expect(!FileManager.default.fileExists(atPath: dir.url.appendingPathComponent(FileSearchStorage.unreadableFileName).path))

        // A hand edit that breaks the file is copied aside before the next save.
        try Data("{ oops".utf8).write(to: storage.fileURL, options: .atomic)
        try a.setFallbackIDs(["duckduckgo"])
        let aside = try Data(contentsOf: dir.url.appendingPathComponent(FileSearchStorage.unreadableFileName))
        #expect(aside == Data("{ oops".utf8))
        #expect(SearchEngineStore(storage: storage).table.engine(id: "three") != nil)
    }

    @Test func aRemovedFileIsWrittenAgainFromMemory() throws {
        let storage = SwitchableStorage()
        let store = SearchEngineStore(storage: storage)
        try store.add(one)
        storage.bytes.withLock { $0 = nil }
        #expect(try !store.reloadIfChanged())
        try store.add(two)
        let reloaded = SearchEngineStore(storage: storage)
        #expect(reloaded.table.engine(id: "one") != nil && reloaded.table.engine(id: "two") != nil)
    }

    @Test func eachEditReadsTheStorageOnceAndTheTableNever() throws {
        let storage = SwitchableStorage()
        let store = SearchEngineStore(storage: storage)
        let afterInit = storage.loads.withLock { $0 }
        try store.add(one)
        #expect(storage.loads.withLock { $0 } == afterInit + 1)
        for _ in 0..<100 { _ = store.table.results(for: "one cats") }
        #expect(storage.loads.withLock { $0 } == afterInit + 1)
    }
}

@Suite struct StorageWithoutPreserveTests {
    @Test func defaultPreserveThrowsSoUnreadBytesBlockEditing() throws {
        #expect(throws: SearchStorageError.preserveNotImplemented) {
            try TwoMethodStorage(nil).preserveUnreadable(Data())
        }
        let precious = Data("not json".utf8)
        let storage = TwoMethodStorage(precious)
        let store = SearchEngineStore(storage: storage)
        #expect(store.loadIssue == .corrupt("not a SearchKit engine file"))
        #expect(store.isEditingBlocked)
        #expect(throws: SearchStoreError.storageNotLoaded) { try store.remove(id: "reddit") }
        #expect(storage.bytes.withLock { $0 } == precious)
        #expect(store.results(for: "w cats").first?.engineID == "wikipedia")   // searching still works

        try store.overwriteUnreadableStorage()
        try store.remove(id: "reddit")
        #expect(SearchEngineStore(storage: storage).table.engine(id: "reddit") == nil)
    }

    @Test func aStorageWithoutPreserveWorksNormallyOnGoodData() throws {
        let storage = TwoMethodStorage(nil)
        let store = SearchEngineStore(storage: storage)
        #expect(!store.isEditingBlocked)
        try store.remove(id: "reddit")
        let again = SearchEngineStore(storage: storage)
        #expect(again.loadIssue == nil && !again.isEditingBlocked)
        #expect(again.table.engine(id: "reddit") == nil)
    }
}

@Suite struct RestoreShadowedDefaultTests {
    let google = engine("google", "g", "https://www.google.com/search?q={searchTerms}", name: "Google")
    let shippedKagi = engine("kagi", "kg", "https://kagi.com/search?q={searchTerms}", name: "Kagi")
    let mine = engine("mine", "m", "https://mine.example/?q={searchTerms}")

    @Test func restoreDefaultsDropsAUserEngineStandingInForADefaultButKeepsTheRest() throws {
        let storage = InMemorySearchStorage()
        let old = SearchEngineStore(storage: storage, defaults: [google], defaultFallbackIDs: [])
        try old.add(engine("kagi", "k", "https://my-kagi.example/?q={searchTerms}", name: "My Kagi"))
        try old.add(mine)

        let store = SearchEngineStore(storage: storage, defaults: [google, shippedKagi], defaultFallbackIDs: [])
        #expect(store.isModifiedDefault(id: "kagi"))
        try store.restoreDefaults()
        #expect(store.table.engine(id: "kagi") == shippedKagi)
        #expect(!store.isModifiedDefault(id: "kagi"))
        #expect(store.table.engine(id: "mine") == mine)
        let reloaded = SearchEngineStore(storage: storage, defaults: [google, shippedKagi], defaultFallbackIDs: [])
        #expect(reloaded.table.engine(id: "kagi") == shippedKagi)
    }

    @Test func restoreDefaultLeavesOtherUserEnginesAlone() throws {
        let storage = InMemorySearchStorage()
        let store = SearchEngineStore(storage: storage, defaults: [google, shippedKagi], defaultFallbackIDs: [])
        try store.add(mine)
        try store.restoreDefault(id: "kagi")              // nothing to restore: no change
        #expect(store.table.engine(id: "mine") == mine)
        #expect(throws: SearchStoreError.unknownEngine("mine")) { try store.restoreDefault(id: "mine") }
    }
}

// MARK: - URL detection and validation

@Suite struct HostRuleTests {
    @Test(arguments: [
        ("[::]", "http://[::]"), ("[::1]", "http://[::1]"), ("[::1]:8080/x", "http://[::1]:8080/x"),
        ("[1::]", "http://[1::]"), ("[2001:db8::1]", "http://[2001:db8::1]"),
        ("[1:2:3:4:5:6:7:8]", "http://[1:2:3:4:5:6:7:8]"), ("[1:2:3:4:5:6:7::]", "http://[1:2:3:4:5:6:7::]"),
        ("[::ffff:192.168.0.1]", "http://[::ffff:192.168.0.1]"), ("[1:2:3:4:5:6:1.2.3.4]", "http://[1:2:3:4:5:6:1.2.3.4]"),
        ("https://[FE80::ABCD]/p", "https://[FE80::ABCD]/p"),
    ])
    func realIPv6IsAccepted(_ input: String, _ expected: String) {
        #expect(URLDetector.detect(input)?.absoluteString == expected)
    }

    @Test(arguments: [
        "[]", "[:]", "[1]", "[1:2]", "[1:2:3:4:5:6:7]", "[1:2:3:4:5:6:7:8:9]", "[1::2::3]", "[:1::2]", "[1:2:3:4:5:6:7:8::]",
        "[12345::]", "[g::1]", "[1:]", "[::1:]", "[1.2.3.4]", "[::1.2.3]", "[::1.2.3.256]", "[::1.2.3.4:5]", "[1.2.3.4::]",
        "[1:2:3:4:5:6:7:1.2.3.4]", "[::%eth0]", "[::1", "[::1]]", "[::1]:99999", "[::1]:",
    ])
    func malformedIPv6IsRefused(_ input: String) {
        #expect(URLDetector.detect(input) == nil, "\(input)")
        #expect(URLDetector.detect("http://" + input + "/") == nil, "http://\(input)/")
    }

    @Test func underscoresNeedAScheme() {
        #expect(URLDetector.detect("http://_dmarc.example.com")?.host == "_dmarc.example.com")
        #expect(URLDetector.detect("https://a_b") != nil)
        for bare in ["my_bucket.s3.amazonaws.com", "api_v2.example.com", "my_file.py", "snake_case.com", "my_service:8080", "www.a_b.com"] {
            #expect(URLDetector.detect(bare) == nil, "\(bare)")
        }
    }

    @Test func localhostForms() {
        for (input, expected) in [
            ("LocalHost", "http://LocalHost"), ("LOCALHOST/x", "http://LOCALHOST/x"), ("localhost?a=1#b", "http://localhost?a=1#b"),
            ("localhost#", "http://localhost#"), ("Localhost:3000", "http://Localhost:3000"),
            ("HTTPS://LocalHost:3000/A", "https://LocalHost:3000/A"),
        ] {
            #expect(URLDetector.detect(input)?.absoluteString == expected, "\(input)")
        }
        for input in ["localhostx", "localhos", "localhost@", "xlocalhost", "local host", "localhost\u{E9}", "LOCALHOSTS/x", "l", ""] {
            #expect(URLDetector.detect(input) == nil, "\(input)")
        }
    }

    @Test func onlyTheSchemeIsRewritten() {
        #expect(URLDetector.detect("HtTpS://User@Example.COM:8443/Path?Q=1#Frag")?.absoluteString
            == "https://User@Example.COM:8443/Path?Q=1#Frag")
        #expect(URLDetector.detect("HTTP://[::1]/X")?.absoluteString == "http://[::1]/X")
    }

    /// Whatever host the validator accepts in a template, the detector
    /// accepts when typed with a scheme, and the reverse.
    @Test(arguments: [
        "example.com", "example.com.", "my_bucket.s3.amazonaws.com", "intranet", "localhost:3000", "127.0.0.1:8080",
        "[::1]:8080", "user:pw@example.com", "b\u{FC}cher.de", "xn--bcher-kva.de", "EXAMPLE.com",
        "example.com:0", "example.com:65536", "example.com:", "1.2.3", "256.1.1.1", "a..b", "-a.com", "a-.com", ".", "[::1",
        "[1:2]", "exa mple.com", "user@", String(repeating: "a", count: 64) + ".com",
    ])
    func validatorAndDetectorAgreeAboutAuthorities(_ authority: String) {
        let typed = URLDetector.detect("https://" + authority + "/") != nil
        let template: Bool
        var failure: SearchTemplateError?
        do { _ = try SearchTemplate("https://" + authority + "/?q={searchTerms}"); template = true } catch {
            template = false
            failure = error
        }
        #expect(typed == template, "\(authority): detector \(typed), template \(template) \(String(describing: failure))")
    }

    @Test func impossibleHostHasItsOwnError() {
        #expect(throws: SearchTemplateError.invalidHost) { try SearchTemplate("https://example.com:99999/?q={searchTerms}") }
        #expect(throws: SearchTemplateError.invalidHost) { try SearchTemplate("https://example..com/?q={searchTerms}") }
        // Earlier, more specific errors are unchanged.
        #expect(throws: SearchTemplateError.missingHost) { try SearchTemplate("https:///?q={searchTerms}") }
        #expect(throws: SearchTemplateError.placeholderInHost) { try SearchTemplate("https://{searchTerms}.example.com/") }
    }

    @Test func everyDefaultStillCompiles() {
        for e in DefaultEngines.all {
            #expect(SearchValidation.validate(e, others: []).isEmpty, "\(e.id)")
        }
    }
}

@Suite struct KeywordCharacterTests {
    @Test(arguments: ["w\u{200D}", "a\u{200B}b", "\u{FEFF}x", "\u{202E}x", "x\u{00AD}y", "x\u{2060}", "\u{0301}", "\u{0301}a", "\u{20DD}"])
    func invisibleCharactersHaveTheirOwnReason(_ keyword: String) {
        #expect(SearchValidation.validateKeyword(keyword, engineID: nil, others: []).contains(.invisibleCharacters))
    }

    @Test(arguments: ["w", "é", "e\u{0301}", "日本", "вики", "c++", "\u{2764}\u{FE0F}", "\u{1F50D}", "ñ1"])
    func ordinaryKeywordsInAnyScriptAreFine(_ keyword: String) {
        #expect(SearchValidation.validateKeyword(keyword, engineID: nil, others: []) == [], "\(keyword.debugDescription)")
    }

    @Test func aZeroWidthLookalikeCannotSitNextToAShippedKeyword() {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        #expect(throws: SearchStoreError.self) {
            try store.add(engine("fake", "w\u{200D}", "https://fake.example/?q={searchTerms}"))
        }
    }
}

@Suite struct UnreachableKeywordTests {
    @Test func aKeywordWithWhitespaceIsInactiveAndTakesNothingFromOthers() {
        let table = SearchTable(engines: [
            engine("sp", "my key", "https://sp.example/?q={searchTerms}"),
            engine("tab", "a\tb", "https://tab.example/?q={searchTerms}"),
            engine("nbsp", "a\u{00A0}b", "https://nbsp.example/?q={searchTerms}"),
            engine("my", "my", "https://my.example/?q={searchTerms}"),
        ], fallbackIDs: ["sp"])
        #expect(table.inactiveEngineIDs == ["sp", "tab", "nbsp"])
        #expect(table.results(for: "my key").first?.engineID == "my")
        // Still listed, still usable as a fallback and by id.
        #expect(table.engines.count == 4)
        #expect(table.fallbackIDs == ["sp"])
        #expect(table.searchURL(engineID: "sp", query: "x") != nil)
    }
}
