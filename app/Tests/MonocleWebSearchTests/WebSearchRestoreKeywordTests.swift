import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleWebSearch

/// Restore Defaults never leaves a shipped engine without a keyword in silence (SPEC 16): its own
/// keyword if free, else the one it had, else a free variant, and one line saying which.
@MainActor
final class WebSearchRestoreKeywordTests: XCTestCase {
    // MARK: The rule, on its own

    private func engine(_ id: String, _ keyword: String, _ name: String) -> SearchEngine {
        SearchEngine(id: id, keyword: keyword, name: name, urlTemplate: "https://example.org/?q={searchTerms}")
    }
    private let wikipedia = SearchEngine(id: "wikipedia", keyword: "w", name: "Wikipedia",
                                         urlTemplate: "https://en.wikipedia.org/?search={searchTerms}")
    private let google = SearchEngine(id: "google", keyword: "g", name: "Google",
                                      urlTemplate: "https://www.google.com/search?q={searchTerms}")

    func testAFreeDefaultIsTakenAndNothingIsReported() {
        let out = RestoredKeyword.resolve(restored: [google, wikipedia], previous: ["wikipedia": "wiki"], others: [],
                                          features: [], reserved: WebSearchModel.launcherKeywords)
        XCTAssertEqual(out, [])
        XCTAssertNil(RestoredKeyword.summary(out))
    }

    func testATakenDefaultKeepsTheKeywordItHad() {
        let out = RestoredKeyword.resolve(restored: [wikipedia], previous: ["wikipedia": "wiki"],
                                          others: [engine("mine", "w", "My Wiki")], features: [], reserved: [])
        XCTAssertEqual(out, [RestoredKeyword(engineID: "wikipedia", name: "Wikipedia", wanted: "w", takenBy: "My Wiki",
                                             given: "wiki", outcome: .kept)])
        XCTAssertEqual(RestoredKeyword.summary(out), "“w” is used by My Wiki, so Wikipedia keeps “wiki”.")
    }

    func testWithoutAFreeKeywordOfItsOwnItGetsAVariant() {
        // It had the shipped word (shadowed), or one a feature holds now: neither is free.
        for previous in ["w", "clip"] {
            let out = RestoredKeyword.resolve(restored: [wikipedia], previous: ["wikipedia": previous],
                                              others: [engine("mine", "w", "My Wiki"), engine("w2", "w2", "Two")],
                                              features: [ReservedKeyword(keyword: "clip", owner: "Clipboard History")], reserved: [])
            XCTAssertEqual(out.map(\.given), ["w3"], "the first free one, after “w2”: \(previous)")
            XCTAssertEqual(out.map(\.outcome), [.variant])
        }
        let byFeature = RestoredKeyword.resolve(restored: [wikipedia], previous: [:], others: [],
                                                features: [ReservedKeyword(keyword: "w", owner: "Clipboard History")], reserved: [])
        XCTAssertEqual(RestoredKeyword.summary(byFeature), "“w” is used by Clipboard History, so Wikipedia’s keyword is now “w2”.")
    }

    /// Defaults are given first: Wikipedia, renamed to "g" before, does not keep Google from "g".
    func testEveryFreeDefaultIsGivenBeforeAnyoneKeepsAnOldKeyword() {
        let out = RestoredKeyword.resolve(restored: [wikipedia, google], previous: ["wikipedia": "g", "google": "g"],
                                          others: [engine("mine", "w", "My Wiki")], features: [], reserved: [])
        XCTAssertEqual(out.map(\.engineID), ["wikipedia"])
        XCTAssertEqual(out.first?.given, "w2", "“g” is Google’s again")
    }

    func testAFeatureThatTakesEveryTextAfterTheWordLeavesNoVariantAndSaysSo() {
        let out = RestoredKeyword.resolve(restored: [wikipedia], previous: [:], others: [],
                                          features: [ReservedKeyword(keyword: "w", owner: "Words", matchesAsPrefix: true)],
                                          reserved: [])
        XCTAssertEqual(out.map(\.outcome), [.none])
        XCTAssertEqual(RestoredKeyword.summary(out), "“w” is used by Words, so Wikipedia has no keyword. Edit it to give it one.")
    }

    func testSeveralAreSaidInOneLine() {
        let list = [
            RestoredKeyword(engineID: "wikipedia", name: "Wikipedia", wanted: "w", takenBy: "A", given: "wiki", outcome: .kept),
            RestoredKeyword(engineID: "ebay", name: "eBay", wanted: "ebay", takenBy: "B", given: "ebay2", outcome: .variant),
            RestoredKeyword(engineID: "github", name: "GitHub", wanted: "gh", takenBy: "C", given: "gh", outcome: .none),
        ]
        XCTAssertEqual(RestoredKeyword.summary(list),
                       "3 default keywords are in use, so Wikipedia keeps “wiki”, eBay is now “ebay2” and GitHub has none.")
    }

    // MARK: Through the module

    private var f: WebSearchFixture!
    override func tearDown() async throws { f?.remove(); f = nil }

    private func source() throws -> any SearchEngineSettingsSource {
        try XCTUnwrap(f.registrar.service(SearchEngineSettingsSource.self))
    }
    private func draft(_ name: String, _ keyword: String) -> SearchEngineDraft {
        SearchEngineDraft(name: name, keyword: keyword, urlTemplate: "https://example.org/?q={searchTerms}", colorHex: "#336699", monogram: "")
    }

    /// The invariant: after Restore Defaults every shipped engine that is on is reachable by a keyword.
    private func assertEveryShippedEngineHasAKeyword(file: StaticString = #filePath, line: UInt = #line) {
        let model = f.provider.model
        for engine in DefaultEngines.all {
            XCTAssertNotNil(model.keywordByEngine[engine.id], "\(engine.name) has no keyword", file: file, line: line)
        }
        XCTAssertEqual(model.blockedEngineIDs, [], file: file, line: line)
        XCTAssertEqual(model.table.inactiveEngineIDs, [], file: file, line: line)
    }

    func testAnEngineTheUserAddedKeepsItsKeywordAndTheShippedOneKeepsItsOwnRename() throws {
        f = WebSearchFixture()
        let s = try source()
        XCTAssertEqual(s.save(draft("Wikipedia", "wiki"), editing: "wikipedia"), [])
        XCTAssertEqual(s.save(draft("My Wiki", "w"), editing: nil), [])
        let result = s.restoreDefaults()
        XCTAssertNil(result.problem)
        XCTAssertEqual(result.note, "“w” is used by My Wiki, so Wikipedia keeps “wiki”.")
        XCTAssertEqual(f.provider.model.table.engine(id: "wikipedia")?.name, "Wikipedia")
        XCTAssertEqual(f.provider.model.keywordByEngine["wikipedia"], "wiki")
        assertEveryShippedEngineHasAKeyword()
    }

    func testARemovedEngineComesBackUnderAVariant() throws {
        f = WebSearchFixture()
        let s = try source()
        XCTAssertNil(s.remove("wikipedia"))
        XCTAssertEqual(s.save(draft("My Wiki", "w"), editing: nil), [])
        let result = s.restoreDefaults()
        XCTAssertEqual(result.note, "“w” is used by My Wiki, so Wikipedia’s keyword is now “w2”.")
        XCTAssertEqual(f.provider.model.keywordByEngine["wikipedia"], "w2")
        XCTAssertTrue(f.provider.model.keywordByEngine.values.contains("w"), "My Wiki keeps “w”")
        assertEveryShippedEngineHasAKeyword()
    }

    func testAFeatureRenamedToAShippedKeyword() throws {
        let clipboard = FixtureProvider(id: "clipboard", kind: .clipboard, names: [])
        clipboard.keywords = [ProviderKeyword(prefix: "clip", requiresSpace: true, exclusive: false, title: "Clipboard History")]
        f = WebSearchFixture(neighbours: [clipboard])
        let s = try source()
        XCTAssertEqual(s.save(draft("eBay", "eb"), editing: "ebay"), [])
        let catalog = f.registrar.keywordCatalog
        XCTAssertNil(catalog.setPrefix("ebay", for: try XCTUnwrap(catalog.entry(provider: "clipboard", keyword: "clip"))))
        XCTAssertEqual(s.restoreDefaults().note, "“ebay” is used by Clipboard History, so eBay keeps “eb”.")
        assertEveryShippedEngineHasAKeyword()
    }

    /// An engine the user added and switched off still holds its keyword in the table (it is
    /// one switch away from being used), so the shipped engine is given another, not shadowed.
    func testASwitchedOffEngineStillHoldsItsKeyword() throws {
        f = WebSearchFixture()
        let s = try source()
        XCTAssertNil(s.remove("wikipedia"))
        XCTAssertEqual(s.save(draft("My Wiki", "w"), editing: nil), [])
        let mine = try XCTUnwrap(f.provider.model.table.engines.first { $0.name == "My Wiki" })
        XCTAssertNil(s.setEnabled(false, for: mine.id))
        XCTAssertEqual(s.restoreDefaults().note, "“w” is used by My Wiki, so Wikipedia’s keyword is now “w2”.")
        assertEveryShippedEngineHasAKeyword()
        XCTAssertNil(s.setEnabled(true, for: mine.id), "and My Wiki can be switched on again")
        XCTAssertEqual(f.provider.model.keywordByEngine[mine.id], "w")
    }

    func testNothingTakenSaysNothing() throws {
        f = WebSearchFixture()
        let s = try source()
        XCTAssertEqual(s.save(draft("eBay", "eb"), editing: "ebay"), [])
        XCTAssertEqual(s.restoreDefaults(), SearchEngineRestoreResult())
        XCTAssertEqual(f.provider.model.keywordByEngine["ebay"], "ebay")
    }

    /// The old Settings pane's Restore Defaults goes by the same rule and says the same line.
    func testTheSettingsPaneRestoresTheSameWay() throws {
        f = WebSearchFixture()
        XCTAssertNil(try source().remove("wikipedia"))
        XCTAssertEqual(try source().save(draft("My Wiki", "w"), editing: nil), [])
        f.field("restoreDefaults").set(.null)
        XCTAssertEqual(f.status, "“w” is used by My Wiki, so Wikipedia’s keyword is now “w2”.")
        assertEveryShippedEngineHasAKeyword()
    }
}
