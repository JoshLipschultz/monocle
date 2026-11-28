import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleWebSearch

/// The settings page as data: the rows the table field hands over, exactly as the settings
/// window's table control does (all rows after each change), and what the store then holds.
@MainActor
final class WebSearchSettingsTests: XCTestCase {
    private var f: WebSearchFixture!
    static let kagi = ["kagi", "Kagi", "https://kagi.com/search?q={searchTerms}"]

    override func setUp() async throws { f = WebSearchFixture() }
    override func tearDown() async throws { f.remove() }

    /// What a second store reading the same storage finds: what was really saved.
    private func saved() -> SearchTable { SearchEngineStore(storage: f.memory).table }

    func testThePage() {
        XCTAssertEqual(f.pane.title, "Search Engines")
        XCTAssertEqual(f.pane.symbol, "magnifyingglass")
        let fields = f.pane.fields()
        // No status line while nothing needs attention.
        XCTAssertEqual(fields.map(\.id), ["engines", "fallbacks", "restoreDefaults", "history", "clearHistory", "suggestions"])
        // Restore Defaults discards edits, so it asks first (the window's alert); nothing is lost for good.
        XCTAssertEqual(fields[2].confirmation?.message, "Restore the default web searches?")
        XCTAssertEqual(fields[2].confirmation?.button, "Restore Defaults", "the alert's button has no ellipsis")
        XCTAssertEqual(fields[2].confirmation?.losesData, false)
        XCTAssertTrue(fields[2].confirmation?.detail.contains("Searches you added are kept.") ?? false)
        XCTAssertEqual(fields.map(\.kind), [.table(columns: ["Keyword", "Name", "URL"]), .text(placeholder: "None"),
                                            .button(title: "Restore Defaults…"), .toggle, .button(title: "Clear Search History…"), .info])
        XCTAssertEqual(f.tableRows().count, 19)
        XCTAssertEqual(f.tableRows()[1], ["w", "Wikipedia", "https://en.wikipedia.org/w/index.php?search={searchTerms}"])
        XCTAssertEqual(f.status, "", "no line while all is well")
        XCTAssertEqual(f.field("fallbacks").get(), .string("Google"))
        for field in fields where !field.help.isEmpty { XCTAssertTrue(field.help.hasSuffix("."), field.id) }
        XCTAssertNil(f.memory.current, "showing the page saves nothing")
    }

    // MARK: Add

    func testAddingASearchCellByCell() {
        var rows = f.tableRows()
        rows.append(["", "", ""])
        f.setTable(rows)                               // the plus button
        XCTAssertEqual(f.status, "", "an empty new row is not a mistake")
        rows[19][0] = "kagi"
        f.setTable(rows)
        XCTAssertEqual(f.status, "Row 20: Enter a name")
        rows[19][1] = "Kagi"
        f.setTable(rows)
        XCTAssertEqual(f.status, "Row 20: Enter a URL containing {searchTerms}")
        XCTAssertNil(f.memory.current, "nothing is saved until the row is whole")
        XCTAssertEqual(f.own("kagi fetch").map(\.item.title), ["Search Google for “kagi fetch”"])
        rows[19][2] = WebSearchSettingsTests.kagi[2]
        f.setTable(rows)
        XCTAssertEqual(f.status, "", "no line while all is well")
        XCTAssertEqual(f.tableRows(), rows)
        XCTAssertEqual(f.field("engines").id, "engines", "typed as stored: the page is not built again")

        XCTAssertEqual(saved().engine(forKeyword: "kagi")?.name, "Kagi")
        XCTAssertEqual(url(f.own("kagi fetch api").first), "https://kagi.com/search?q=fetch+api")
        XCTAssertEqual(f.provider.keywords.last?.prefix, "kagi")
        XCTAssertEqual(f.host.keywordChanges.last, "websearch")
    }

    func testWhatTheStoreRewritesIsShownAgain() {
        var rows = f.tableRows()
        rows.append(["KAGI ", " Kagi", "https://kagi.com/search?q=%s"])
        f.setTable(rows)
        XCTAssertEqual(f.tableRows().last, WebSearchSettingsTests.kagi, "lowercased keyword, %s as {searchTerms}")
        XCTAssertEqual(f.field("engines").id, "engines-1", "a new id: the settings window builds the table again")
        XCTAssertEqual(f.pane.fields().map(\.id), ["engines-1", "fallbacks", "restoreDefaults", "history", "clearHistory", "suggestions"])
        XCTAssertEqual(url(f.own("kagi css").first), "https://kagi.com/search?q=css")
    }

    /// The settings window reads a page again after its other controls changed, but not after a
    /// table did: the module says so itself, or the status line would stay as it was.
    func testATableChangeAnnouncesThePage() {
        var announced: [String] = []
        let token = f.registrar.observeSettingsPanes { announced.append($0) }
        defer { f.registrar.removeSettingsPaneObserver(token) }
        var rows = f.tableRows()
        rows[1][0] = "g"
        f.setTable(rows)
        XCTAssertEqual(announced, ["WebSearch"])
        // Not a table at all: ignored, nothing removed.
        f.field("engines").set(.null)
        f.field("engines").set(.string("x"))
        XCTAssertEqual(f.provider.model.table.engines.count, 19)
        XCTAssertEqual(announced, ["WebSearch"])
        f.setTable([])
        XCTAssertEqual(f.provider.model.table.engines.count, 0, "an empty table is one: every row was removed")
        f.field("restoreDefaults").set(.null)
        XCTAssertEqual(f.provider.model.table.engines.count, 19)
    }

    // MARK: Edit

    func testEditingAShippedSearch() {
        var rows = f.tableRows()
        rows[1] = ["wiki", "Wikipedia (DE)", "https://de.wikipedia.org/w/index.php?search={searchTerms}"]
        f.setTable(rows)
        XCTAssertEqual(f.status, "", "no line while all is well")
        XCTAssertEqual(url(f.own("wiki katzen").first), "https://de.wikipedia.org/w/index.php?search=katzen")
        XCTAssertEqual(f.own("wiki katzen").first?.item.title, "Search Wikipedia (DE) for “katzen”")
        XCTAssertEqual(f.own("wiki katzen").first?.item.id.key, "keyword:wikipedia", "the same engine, so the same id")
        XCTAssertEqual(f.own("w katzen").map(\.item.title), ["Search Google for “w katzen”"], "the old keyword is free")
        XCTAssertEqual(saved().engine(id: "wikipedia")?.keyword, "wiki")
        // What the table does not show is kept.
        XCTAssertEqual(saved().engine(id: "wikipedia")?.suggestionsTemplate, DefaultEngines.all[1].suggestionsTemplate)
    }

    func testValidationMessages() {
        let cases: [([String], String)] = [
            (["g", "Mine", "https://example.org/?q={searchTerms}"], "The keyword “g” already belongs to Google"),
            (["ask", "Mine", "https://example.org/?q={searchTerms}"], "The keyword “ask” is used by Monocle itself"),
            (["=x", "Mine", "https://example.org/?q={searchTerms}"], "The keyword “=x” is used by Monocle itself"),
            (["quit", "Mine", "https://example.org/?q={searchTerms}"], "The keyword “quit” is used by Monocle itself"),
            (["my key", "Mine", "https://example.org/?q={searchTerms}"], "A keyword cannot contain spaces"),
            (["a.com", "Mine", "https://example.org/?q={searchTerms}"], "The keyword “a.com” would be read as a web address"),
            ([String(repeating: "k", count: 25), "Mine", "https://example.org/?q={searchTerms}"], "A keyword can have at most 24 characters"),
            (["", "Mine", "https://example.org/?q={searchTerms}"], "Enter a keyword"),
            (["mine", "", "https://example.org/?q={searchTerms}"], "Enter a name"),
            (["mine", "Mine", "https://example.org/search"], "The URL needs {searchTerms} where the typed text goes"),
            (["mine", "Mine", "example.org/?q={searchTerms}"], "The URL must start with https:// or http://"),
            (["mine", "Mine", "claude://x?q={searchTerms}"], "The URL must start with https:// or http://"),
            (["mine", "Mine", "https://example.org/?q={query2}"], "The only placeholder a URL can contain is {searchTerms}"),
            (["mine", "Mine", "https://{searchTerms}.example.org/"], "{searchTerms} cannot be part of the site’s name"),
            (["mine", "Mine", "https://example.org/?q={searchTerms"], "The URL has a brace without its partner"),
            (["mine", "Mine", "https://example.org:99999/?q={searchTerms}"], "The site in the URL is not a valid name"),
        ]
        let shipped = f.tableRows()
        for (row, message) in cases {
            f.setTable(shipped + [["", "", ""]])
            f.setTable(shipped + [row])
            XCTAssertEqual(f.status, "Row 20: \(message)", "\(row)")
            XCTAssertEqual(f.tableRows().last, row, "what was typed stays on screen")
            f.setTable(shipped)                        // the minus button on the draft
            XCTAssertEqual(f.status, "", "no line while all is well")
        }
        XCTAssertNil(f.memory.current, "nothing the store refused was saved")
        XCTAssertEqual(f.provider.keywords.count, 19)
    }

    func testARefusedEditLeavesTheEngineAsItWas() {
        var rows = f.tableRows()
        rows[1][0] = "g"                               // Wikipedia asks for Google's keyword
        f.setTable(rows)
        XCTAssertEqual(f.status, "Row 2: The keyword “g” already belongs to Google")
        XCTAssertEqual(f.tableRows()[1][0], "g", "the draft stays on screen")
        XCTAssertEqual(url(f.own("w cats").first), "https://en.wikipedia.org/w/index.php?search=cats", "still under w")
        XCTAssertEqual(f.own("g cats").first?.item.title, "Search Google for “cats”")
        // Freeing the keyword elsewhere settles the waiting row too.
        rows[0][0] = "goo"
        f.setTable(rows)
        XCTAssertEqual(f.status, "", "no line while all is well")
        XCTAssertEqual(f.own("g cats").first?.item.title, "Search Wikipedia for “cats”")
        XCTAssertEqual(f.own("goo cats").first?.item.title, "Search Google for “cats”")
    }

    func testTwoProblemsAreCounted() {
        var rows = f.tableRows()
        rows[1][0] = "g"
        f.setTable(rows)
        rows[2][1] = ""
        f.setTable(rows)
        XCTAssertEqual(f.status, "Row 2: The keyword “g” already belongs to Google (and 1 more)")
        rows[3] = ["", "", ""]
        f.setTable(rows)
        rows[1][0] = "w"
        f.setTable(rows)
        rows[2][1] = "YouTube"
        f.setTable(rows)
        XCTAssertEqual(f.status, "Row 4: Use the minus button to remove Google Maps", "blanking a row removes nothing")
        XCTAssertNotNil(f.provider.model.table.engine(id: "google-maps"))
    }

    // MARK: Remove

    func testRemovingASearch() {
        var rows = f.tableRows()
        rows.remove(at: 5)                             // Amazon
        f.setTable(rows)
        XCTAssertEqual(f.status, "", "no line while all is well")
        XCTAssertEqual(f.tableRows(), rows)
        XCTAssertNil(f.provider.model.table.engine(id: "amazon"))
        XCTAssertFalse(f.provider.keywords.contains { $0.prefix == "a" })
        XCTAssertEqual(f.own("a cable").map(\.item.title), ["Search Google for “a cable”"])
        XCTAssertNil(saved().engine(id: "amazon"))
        XCTAssertEqual(saved().engines.count, 18)
    }

    func testRemovingTheFallbackEngineLeavesNoFallback() {
        var rows = f.tableRows()
        rows.remove(at: 0)                             // Google
        f.setTable(rows)
        XCTAssertEqual(f.field("fallbacks").get(), .string(""))
        XCTAssertEqual(f.own("cats"), [])
    }

    // MARK: Restore Defaults

    func testRestoreDefaults() {
        var rows = f.tableRows()
        rows.remove(at: 5)
        f.setTable(rows)
        rows[1][0] = "wiki"
        f.setTable(rows)
        rows.append(WebSearchSettingsTests.kagi)
        f.setTable(rows)
        rows.append(["g", "Draft", ""])
        f.setTable(rows)
        f.field("fallbacks").set(.string("ddg"))
        XCTAssertEqual(f.own("cats").map(\.item.title), ["Search DuckDuckGo for “cats”"])

        f.field("restoreDefaults").set(.null)
        XCTAssertEqual(f.tableRows(), DefaultEngines.all.map { [$0.keyword, $0.name, $0.urlTemplate] } + [WebSearchSettingsTests.kagi],
                       "the shipped table again, the added search kept, the unfinished row gone")
        XCTAssertEqual(f.status, "", "no line while all is well")
        XCTAssertNotEqual(f.field("engines").id, "engines", "the table is built again")
        XCTAssertEqual(f.field("fallbacks").get(), .string("Google"))
        XCTAssertEqual(url(f.own("w cats").first), "https://en.wikipedia.org/w/index.php?search=cats")
        XCTAssertEqual(url(f.own("a cable").first), "https://www.amazon.com/s?k=cable")
        XCTAssertEqual(saved().engines.count, 20)
    }

    // MARK: Fallbacks

    func testTheFallbackList() {
        let fallbacks = f.field("fallbacks")
        fallbacks.set(.string("Google, ddg ,Wikipedia"))
        XCTAssertEqual(fallbacks.get(), .string("Google, DuckDuckGo, Wikipedia"))
        let rows = f.own("red panda")
        XCTAssertEqual(rows.map(\.item.title), ["Search Google for “red panda”", "Search DuckDuckGo for “red panda”",
                                                "Search Wikipedia for “red panda”"])
        XCTAssertEqual(rows.map { url($0) }, ["https://www.google.com/search?q=red+panda", "https://duckduckgo.com/?q=red+panda",
                                              "https://en.wikipedia.org/w/index.php?search=red+panda"])
        XCTAssertTrue(rows.allSatisfy { $0.pin == PinLevel.fallback })
        XCTAssertEqual(rows.map(\.score), rows.map(\.score).sorted(by: >), "in the order given")
        XCTAssertEqual(Set(rows.map(\.score)).count, 3)
        XCTAssertEqual(saved().fallbackIDs, ["google", "duckduckgo", "wikipedia"])

        fallbacks.set(.string("Google, Kagi"))
        XCTAssertEqual(f.status, "Fallback searches: no search is called “Kagi”")
        XCTAssertEqual(fallbacks.get(), .string("Google, DuckDuckGo, Wikipedia"), "left as it was")

        fallbacks.set(.string("  "))
        XCTAssertEqual(f.status, "", "no line while all is well")
        XCTAssertEqual(fallbacks.get(), .string(""))
        XCTAssertEqual(f.own("red panda"), [], "no fallback at all")
        XCTAssertEqual(f.own("w red panda").map(\.item.title), ["Search Wikipedia for “red panda”"])
    }

    // MARK: Storage in trouble

    func testAnUnusableFileIsKeptAndSaid() throws {
        f.remove()
        f = WebSearchFixture(memory: InMemorySearchStorage(Data("not json".utf8)))
        XCTAssertEqual(f.status, "The saved searches could not be used. A copy was kept as search-engines.unreadable.json")
        XCTAssertEqual(f.memory.preserved, Data("not json".utf8))
        XCTAssertEqual(url(f.own("w cats").first), "https://en.wikipedia.org/w/index.php?search=cats", "the shipped table answers")
    }

    func testAStorageThatCannotBeReadIsNeverWritten() {
        f.remove()
        let broken = BrokenStorage()
        let storage = TemporaryStorage.make("monocle-websearch-broken")
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        WebSearchModule.register(in: registrar, makeStorage: { broken })
        let pane = registrar.settingsPanes[0]
        func field(_ id: String) -> SettingsField { pane.fields().first { $0.id.hasPrefix(id) }! }
        XCTAssertEqual(field("status").get(), .string("The saved searches could not be read, so changes are not kept"))
        var rows = (field("engines").get().arrayValue ?? []).map { ($0.arrayValue ?? []).map { $0.stringValue ?? "" } }
        rows[0][1] = "Goggle"
        field("engines").set(.array(rows.map { .array($0.map { .string($0) }) }))
        XCTAssertEqual(field("status").get(), .string("The saved searches could not be read, so changes are not kept"), "said once, not per row")
        rows.remove(at: 3)
        field("engines").set(.array(rows.map { .array($0.map { .string($0) }) }))
        XCTAssertEqual(field("engines").get().arrayValue?.count, 19, "the search that could not be removed is back on screen")
        field("restoreDefaults").set(.null)
        XCTAssertEqual(field("status").get(), .string("The saved searches could not be read, so changes are not kept"))
        XCTAssertEqual(broken.saves.withLock { $0 }, 0)
        f = WebSearchFixture()
    }

    // MARK: Messages

    func testEveryTemplateErrorHasItsOwnSentence() {
        let errors: [SearchTemplateError] = [.empty, .missingPlaceholder, .unknownPlaceholder("x"), .unbalancedBrace,
                                             .unsupportedScheme("ftp"), .missingHost, .placeholderInHost, .invalidURL,
                                             .tooLong, .tooManyPlaceholders, .invalidHost]
        let messages = errors.map { WebSearchSettings.message(for: $0) }
        XCTAssertEqual(Set(messages).count, errors.count)
        for m in messages { XCTAssertFalse(m.hasSuffix("."), m) }
    }
}

import Synchronization

/// A storage whose file cannot be read: the store must refuse every edit rather than overwrite it.
final class BrokenStorage: SearchStorage {
    struct Failure: Error {}
    let saves = Mutex(0)
    func load() throws -> Data? { throw Failure() }
    func save(_ data: Data) throws { saves.withLock { $0 += 1 } }
    func preserveUnreadable(_ data: Data) throws { throw Failure() }
}
