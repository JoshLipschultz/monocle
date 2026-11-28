import Foundation
import Synchronization
import Testing
@testable import SearchKit

/// A unique directory under the system temporary directory, removed on deinit.
final class TempDir: Sendable {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchKitTests-\(UUID().uuidString)", isDirectory: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

final class FailingStorage: SearchStorage {
    struct Boom: Error {}
    let stored: Mutex<Data?>
    let failSaves = Mutex(false)
    let failLoads: Bool
    init(_ data: Data? = nil, failLoads: Bool = false) { stored = Mutex(data); self.failLoads = failLoads }
    func load() throws -> Data? { if failLoads { throw Boom() }; return stored.withLock { $0 } }
    func save(_ data: Data) throws {
        if failSaves.withLock({ $0 }) { throw Boom() }
        stored.withLock { $0 = data }
    }
}

@Suite struct StoreTests {
    let custom = SearchEngine(id: "mdn", keyword: "mdn", name: "MDN",
                              urlTemplate: "https://developer.mozilla.org/search?q={searchTerms}")

    @Test func startsWithDefaultsAndWritesNothing() {
        let dir = TempDir()
        let store = SearchEngineStore(storage: FileSearchStorage(directory: dir.url))
        #expect(store.loadIssue == nil)
        #expect(store.table.engines == DefaultEngines.all)
        #expect(store.table.fallbackIDs == ["google"])
        #expect(!FileManager.default.fileExists(atPath: dir.url.path))
        #expect(store.results(for: "w cats").first?.engineID == "wikipedia")
    }

    @Test func editsPersistAcrossInstances() throws {
        let dir = TempDir()
        let storage = FileSearchStorage(directory: dir.url)
        let store = SearchEngineStore(storage: storage)
        let added = try store.add(SearchEngine(id: "mdn", keyword: " MDN ", name: " MDN ",
                                               urlTemplate: "https://developer.mozilla.org/search?q=%s"))
        #expect(added == custom)
        var wiki = try #require(store.table.engine(id: "wikipedia"))
        wiki.keyword = "wiki"
        wiki.urlTemplate = "https://de.wikipedia.org/w/index.php?search={searchTerms}"
        try store.update(wiki)
        try store.remove(id: "aliexpress")
        try store.setFallbackIDs(["duckduckgo", "mdn", "duckduckgo"])
        #expect(store.isModifiedDefault(id: "wikipedia"))
        #expect(!store.isModifiedDefault(id: "google"))
        #expect(!store.isModifiedDefault(id: "mdn"))

        let reloaded = SearchEngineStore(storage: storage)
        #expect(reloaded.loadIssue == nil)
        let t = reloaded.table
        #expect(t.engines == store.table.engines)
        #expect(t.engines.count == DefaultEngines.all.count)  // -1 removed, +1 added
        #expect(t.engines.last == custom)
        #expect(t.engine(id: "aliexpress") == nil)
        #expect(t.engine(forKeyword: "w") == nil)
        #expect(t.results(for: "wiki katzen").first?.url?.absoluteString == "https://de.wikipedia.org/w/index.php?search=katzen")
        #expect(t.results(for: "mdn flex box").map(\.id) == ["keyword:mdn", "fallback:duckduckgo", "fallback:mdn"])
        #expect(t.inactiveEngineIDs.isEmpty)

        // Only the changes are stored, not a copy of the default table.
        let text = try String(contentsOf: storage.fileURL, encoding: .utf8)
        #expect(!text.contains("youtube"))
        #expect(text.contains("\"removedDefaultIDs\""))
        #expect(text.contains("https://developer.mozilla.org/search?q={searchTerms}"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.path) == [FileSearchStorage.fileName])
    }

    @Test func userEditsSurviveADefaultTableUpdate() throws {
        let storage = InMemorySearchStorage()
        let v1 = SearchEngineStore(storage: storage)
        var wiki = try #require(v1.table.engine(id: "wikipedia"))
        wiki.name = "Wikipedia DE"
        try v1.update(wiki)
        try v1.remove(id: "ebay")
        try v1.add(custom)
        var imdb = try #require(v1.table.engine(id: "imdb"))
        imdb.keyword = "film"
        try v1.update(imdb)

        // "Version 2" of the shipped table: Google's URL fixed, eBay's changed,
        // IMDb dropped, a new engine whose keyword the user already uses, another new one.
        var v2Defaults = DefaultEngines.all.filter { $0.id != "imdb" }
        v2Defaults[0].urlTemplate = "https://www.google.com/search?udm=14&q={searchTerms}"
        v2Defaults[v2Defaults.firstIndex { $0.id == "ebay" }!].urlTemplate = "https://www.ebay.com/new?q={searchTerms}"
        v2Defaults.append(SearchEngine(id: "mdn-official", keyword: "mdn", name: "MDN (shipped)",
                                       urlTemplate: "https://mdn.example/?q={searchTerms}"))
        v2Defaults.append(SearchEngine(id: "npm", keyword: "npm", name: "npm",
                                       urlTemplate: "https://www.npmjs.com/search?q={searchTerms}"))

        let v2 = SearchEngineStore(storage: storage, defaults: v2Defaults)
        let t = v2.table
        #expect(t.engine(id: "google")?.urlTemplate == "https://www.google.com/search?udm=14&q={searchTerms}")  // untouched default follows the update
        #expect(t.engine(id: "wikipedia")?.name == "Wikipedia DE")   // edit kept
        #expect(t.engine(id: "ebay") == nil)                          // removal kept
        #expect(t.engine(id: "mdn") == custom)                        // addition kept
        #expect(t.engine(forKeyword: "mdn")?.id == "mdn")             // and keeps its keyword
        #expect(t.inactiveEngineIDs == ["mdn-official"])
        #expect(t.engine(forKeyword: "npm")?.id == "npm")             // new default appears
        #expect(t.engine(forKeyword: "film")?.id == "imdb")           // edited default survives being dropped
        #expect(t.engines.map(\.id).suffix(2) == ["imdb", "mdn"])

        // Restoring brings back the v2 values.
        try v2.restoreDefaults()
        let r = v2.table
        #expect(r.engine(id: "wikipedia") == v2Defaults.first { $0.id == "wikipedia" })
        #expect(r.engine(id: "ebay")?.urlTemplate == "https://www.ebay.com/new?q={searchTerms}")
        #expect(r.engine(id: "mdn") == custom)
        #expect(r.engine(id: "imdb") != nil)  // orphaned edit is user data: kept
        try v2.restoreDefaults(removingCustom: true)
        #expect(v2.table.engines == v2Defaults)
        #expect(v2.table.inactiveEngineIDs.isEmpty)
    }

    @Test func restoreSingleDefault() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        var g = try #require(store.table.engine(id: "google"))
        g.keyword = "goo"
        try store.update(g)
        try store.remove(id: "reddit")
        try store.restoreDefault(id: "google")
        try store.restoreDefault(id: "reddit")
        #expect(store.table.engines == DefaultEngines.all)
        #expect(throws: SearchStoreError.unknownEngine("mdn")) { try store.restoreDefault(id: "mdn") }
        // Setting a default back to its shipped values by hand also clears the override.
        try store.update(g)
        try store.update(DefaultEngines.all[0])
        #expect(!store.isModifiedDefault(id: "google"))
    }

    @Test func validationOnEdit() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage(), reservedKeywords: ["=", "clip"])
        #expect(throws: SearchStoreError.validation([.init(field: .keyword, reason: .duplicate(of: "wikipedia"))])) {
            try store.add(SearchEngine(id: "x", keyword: "W", name: "X", urlTemplate: "https://x.com/?q={searchTerms}"))
        }
        #expect(throws: SearchStoreError.validation([.init(field: .keyword, reason: .reserved)])) {
            try store.add(SearchEngine(id: "x", keyword: "clip", name: "X", urlTemplate: "https://x.com/?q={searchTerms}"))
        }
        #expect(throws: SearchStoreError.validation([.init(field: .urlTemplate, reason: .template(.missingPlaceholder))])) {
            try store.add(SearchEngine(id: "x", keyword: "x", name: "X", urlTemplate: "https://x.com/"))
        }
        #expect(throws: SearchStoreError.validation([.init(field: .id, reason: .duplicate(of: "google"))])) {
            try store.add(SearchEngine(id: "google", keyword: "gg", name: "G2", urlTemplate: "https://x.com/?q={searchTerms}"))
        }
        #expect(throws: SearchStoreError.unknownEngine("nope")) {
            try store.update(SearchEngine(id: "nope", keyword: "n", name: "N", urlTemplate: "https://x.com/?q={searchTerms}"))
        }
        #expect(throws: SearchStoreError.unknownEngine("nope")) { try store.remove(id: "nope") }
        #expect(throws: SearchStoreError.unknownEngine("nope")) { try store.setFallbackIDs(["google", "nope"]) }
        var g = DefaultEngines.all[0]
        g.keyword = "yt"
        #expect(throws: SearchStoreError.validation([.init(field: .keyword, reason: .duplicate(of: "youtube"))])) {
            try store.update(g)
        }
        #expect(store.validate(g) == [.init(field: .keyword, reason: .duplicate(of: "youtube"))])
        #expect(store.validate(DefaultEngines.all[0]).isEmpty)
        #expect(store.table.engines == DefaultEngines.all)

        // Swapping keywords works through a free intermediate keyword.
        try store.remove(id: "amazon")
        var r = try #require(store.table.engine(id: "reddit"))
        r.keyword = "a"
        try store.update(r)
        #expect(store.table.engine(forKeyword: "a")?.id == "reddit")
        // A removed default can be added back under its id.
        try store.add(SearchEngine(id: "amazon", keyword: "amz", name: "Amazon UK", urlTemplate: "https://www.amazon.co.uk/s?k={searchTerms}"))
        #expect(store.table.engine(forKeyword: "amz")?.id == "amazon")
        #expect(store.isModifiedDefault(id: "amazon"))
    }

    @Test func removingAnEngineDropsItFromFallbacks() throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        try store.setFallbackIDs(["wikipedia", "google"])
        try store.remove(id: "wikipedia")
        #expect(store.table.fallbackIDs == ["google"])
        try store.setFallbackIDs([])
        #expect(store.table.results(for: "cats").isEmpty)
        try store.restoreDefaults()
        #expect(store.table.fallbackIDs == ["google"])
    }

    @Test func failedSaveLeavesTableUnchanged() throws {
        let storage = FailingStorage()
        let store = SearchEngineStore(storage: storage)
        storage.failSaves.withLock { $0 = true }
        #expect(throws: FailingStorage.Boom.self) { try store.add(custom) }
        #expect(store.table.engine(id: "mdn") == nil)
        storage.failSaves.withLock { $0 = false }
        try store.add(custom)
        #expect(store.table.engine(id: "mdn") != nil)
    }

    @Test func unreadableStorage() {
        let store = SearchEngineStore(storage: FailingStorage(failLoads: true))
        if case .unreadable = store.loadIssue {} else { Issue.record("expected .unreadable, got \(String(describing: store.loadIssue))") }
        #expect(store.table.engines == DefaultEngines.all)
    }

    @Test(arguments: ["", "not json", "[]", "{}", "{\"version\":\"1\"}", "{\"version\":1,\"custom\":7}", "null", "\u{0}\u{1}"])
    func corruptFileFallsBackToDefaultsAndIsPreserved(_ contents: String) throws {
        let dir = TempDir()
        let storage = FileSearchStorage(directory: dir.url)
        try storage.save(Data(contents.utf8))
        let store = SearchEngineStore(storage: storage)
        if case .corrupt = store.loadIssue {} else { Issue.record("expected .corrupt, got \(String(describing: store.loadIssue))") }
        #expect(store.table.engines == DefaultEngines.all)
        let kept = try Data(contentsOf: dir.url.appendingPathComponent(FileSearchStorage.unreadableFileName))
        #expect(kept == Data(contents.utf8))
        // Editing afterwards writes a good file.
        try store.add(custom)
        #expect(SearchEngineStore(storage: storage).loadIssue == nil)
        #expect(SearchEngineStore(storage: storage).table.engine(id: "mdn") == custom)
    }

    @Test func newerFormatVersionIsNotUsed() throws {
        let storage = InMemorySearchStorage(Data("{\"version\":99,\"custom\":[]}".utf8))
        #expect(SearchEngineStore(storage: storage).loadIssue == .unsupportedVersion(99))
        #expect(SearchEngineStore(storage: InMemorySearchStorage(Data("{\"version\":0}".utf8))).loadIssue == .unsupportedVersion(0))
    }

    @Test func partlyMalformedFileKeepsTheGoodRows() throws {
        let json = """
        {"version":1,
         "custom":[
           {"id":"ok","keyword":"OK","name":"Fine","urlTemplate":"https://ok.example/?q=%s","extraField":true},
           {"id":"ok","keyword":"dup","name":"Duplicate id","urlTemplate":"https://dup.example/?q={searchTerms}"},
           {"id":"broken","keyword":"br","name":"No placeholder","urlTemplate":"https://broken.example/"},
           {"id":"","keyword":"e","name":"Empty id","urlTemplate":"https://e.example/?q={searchTerms}"},
           {"keyword":"missing-id"},
           42, null, "string",
           {"id":"steal","keyword":"w","name":"Takes w","urlTemplate":"https://steal.example/?q={searchTerms}"}
         ],
         "overrides":[{"id":"google","keyword":"goo","name":"Google","urlTemplate":"https://www.google.com/search?q={searchTerms}"}],
         "removedDefaultIDs":["reddit", 5, "", "never-existed"],
         "fallbackIDs":["ok", 3, "ghost", "google"],
         "futureKey":{"anything":1}}
        """
        let storage = InMemorySearchStorage(Data(json.utf8))
        let store = SearchEngineStore(storage: storage)
        // Eight rows are unusable (six in "custom", one each in the two id
        // lists). The good rows are used, and the original bytes are kept.
        #expect(store.loadIssue == .skippedRows(8))
        #expect(storage.preserved == Data(json.utf8))
        #expect(!store.isEditingBlocked)
        let t = store.table
        #expect(t.engine(id: "ok") == SearchEngine(id: "ok", keyword: "ok", name: "Fine", urlTemplate: "https://ok.example/?q={searchTerms}"))
        #expect(t.engine(id: "broken") != nil)                 // shown so the user can fix it…
        #expect(t.inactiveEngineIDs == ["broken", "wikipedia"])  // …but not routable; the user's "w" beats the default
        #expect(t.engine(forKeyword: "w")?.id == "steal")
        #expect(t.engine(forKeyword: "goo")?.id == "google")
        #expect(t.engine(id: "reddit") == nil)
        #expect(t.fallbackIDs == ["ok", "google"])
        #expect(t.engines.count == DefaultEngines.all.count - 1 + 3)
    }

    @Test func fileStorageRoundTrip() throws {
        let dir = TempDir()
        let nested = dir.url.appendingPathComponent("a/b", isDirectory: true)
        let storage = FileSearchStorage(directory: nested)
        #expect(try storage.load() == nil)
        try storage.save(Data("one".utf8))
        try storage.save(Data("two".utf8))
        #expect(try storage.load() == Data("two".utf8))
        try storage.preserveUnreadable(Data("bad".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: nested.path).sorted()
            == [FileSearchStorage.fileName, FileSearchStorage.unreadableFileName])
        // A directory where the file should be is an error, not "nothing saved".
        let odd = dir.url.appendingPathComponent("odd", isDirectory: true)
        try FileManager.default.createDirectory(at: odd.appendingPathComponent(FileSearchStorage.fileName), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try FileSearchStorage(directory: odd).load() }
        if case .unreadable = SearchEngineStore(storage: FileSearchStorage(directory: odd)).loadIssue {} else {
            Issue.record("expected .unreadable")
        }
    }

    @Test func concurrentEditsAndReads() async throws {
        let store = SearchEngineStore(storage: InMemorySearchStorage())
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 {
                group.addTask {
                    _ = try? store.add(SearchEngine(id: "e\(i)", keyword: "kw\(i)", name: "E\(i)",
                                                    urlTemplate: "https://e\(i).example/?q={searchTerms}"))
                }
                group.addTask { _ = store.table.results(for: "kw\(i) x") }
            }
        }
        #expect(store.table.engines.count == DefaultEngines.all.count + 40)
        #expect(store.table.inactiveEngineIDs.isEmpty)
    }
}
