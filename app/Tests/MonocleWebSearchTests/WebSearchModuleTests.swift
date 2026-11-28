import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleWebSearch

/// The module's public entry point, as the app calls it, over a temporary storage root.
@MainActor
final class WebSearchModuleTests: XCTestCase {
    private var storage: StorageRoot!
    private var registrar: ModuleRegistrar!

    override func setUp() async throws {
        storage = TemporaryStorage.make("monocle-websearch-module")
        registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                    clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
    }
    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    private var file: URL { storage.moduleDirectory("WebSearch").appendingPathComponent("search-engines.json") }

    func testRegistersAProviderItsActionsAndAPage() throws {
        registrar.register(modules: [WebSearchModule.self])
        XCTAssertTrue(WebSearchModule.isImplemented)
        XCTAssertEqual(registrar.registeredModules, ["WebSearch"])
        XCTAssertEqual(registrar.providers.map(\.id), ["websearch"])
        XCTAssertEqual(registrar.settingsPanes.map(\.id), ["WebSearch"])
        XCTAssertNil(registrar.ranker)
        XCTAssertTrue(registrar.menuCommands.isEmpty)
        XCTAssertNil(registrar.kindRanks[.webSearch], "the built-in rank of the kind stands")
        XCTAssertEqual(QueryPipeline.standardKindRank[.webSearch], 6)
    }

    func testRegisteringStartingAndSearchingWriteNothing() throws {
        registrar.register(modules: [WebSearchModule.self])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [])
        let pipeline = registrar.makePipeline()
        registrar.startAll(host: RecordingProviderHost(storage: storage))
        XCTAssertEqual(pipeline.setQuery("w cats").first?.item.payload.url?.absoluteString,
                       "https://en.wikipedia.org/w/index.php?search=cats")
        _ = registrar.settingsPanes[0].fields().map { $0.get() }
        registrar.reindexAll()
        registrar.stopAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [],
                       "only the user's changes are stored, and there are none")
    }

    func testAnEditIsSavedUnderTheModulesFolderAndReadAtTheNextLaunch() throws {
        registrar.register(modules: [WebSearchModule.self])
        registrar.startAll(host: RecordingProviderHost(storage: storage))
        let table = try XCTUnwrap(registrar.settingsPanes[0].fields().first)
        var rows = table.get().arrayValue ?? []
        rows.append(.array(["mdn", "MDN", "https://developer.mozilla.org/search?q={searchTerms}"]))
        table.set(.array(rows))
        registrar.stopAll()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), ["Modules"])

        // The next launch.
        let again = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        again.register(modules: [WebSearchModule.self])
        let pipeline = again.makePipeline()
        let host = RecordingProviderHost(storage: storage)
        again.startAll(host: host)
        XCTAssertEqual(host.keywordChanges, ["websearch"])
        pipeline.reloadKeywords()
        XCTAssertEqual(pipeline.setQuery("mdn grid").first?.item.payload.url?.absoluteString,
                       "https://developer.mozilla.org/search?q=grid")
        again.stopAll()
    }

    /// The real calculator is found by its provider id; this pins the id the module looks for.
    func testTheCalculatorIsLookedUpByItsProviderID() {
        XCTAssertEqual(WebSearchModule.calculatorProviderID, "calc")
        let calculator = FixtureProvider(id: "calc", kind: .calculation, names: ["2+2"])
        let probe = CalculatorProbe()
        XCTAssertTrue(probe.answers(Query(raw: " 2+2 ", text: "ignored"), calculator))
        XCTAssertEqual(calculator.queries.last, Query(raw: " 2+2 ", text: "2+2"), "asked as the router would ask it")
        XCTAssertFalse(probe.answers(Query(raw: "cats"), calculator))
    }
}
