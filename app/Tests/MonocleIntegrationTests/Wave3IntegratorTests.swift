import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleLearning
@testable import MonocleSettingsUI
@testable import MonocleUI
@testable import MonocleWebSearch

/// The integrator's checks around the wave 3 review fixes, over every real module on fakes
/// (`AppHarness`). Nothing is opened, shown or written outside the harness's temporary storage.
@MainActor
final class Wave3IntegratorTests: XCTestCase {
    private var h: AppHarness!

    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil }

    private func launcher() -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.confirm = { _, _ in true }
        return c
    }

    private var web: WebSearchModel { h.webSearch!.model }

    private func enginesPage() -> SearchEnginesPageModel {
        SearchEnginesPageModel(services: SearchEnginesPageServices(
            source: { [registrar = h.registrar] in registrar.service(SearchEngineSettingsSource.self) },
            confirmer: RefusingConfirmer()))
    }

    /// A recent search's id is its query: picking one teaches the learning store nothing, so
    /// clearing the history leaves no copy of it there.
    func testARecentSearchIsNeverLearned() throws {
        let learning = try XCTUnwrap(h.learning)
        let c = launcher()
        c.type("ebay lego technic")
        c.handle(.returnKey)
        XCTAssertEqual(web.recent(engineID: "ebay", prefix: "").map(\.query), ["lego technic"])
        let again = launcher()
        again.type("ebay lego")
        let recent = try XCTUnwrap(again.results.firstIndex { $0.item.title == "lego technic" })
        for _ in 0..<recent { again.handle(.down) }
        XCTAssertEqual(again.selectedItem?.title, "lego technic")
        again.handle(.returnKey)
        h.learningScheduler.runAll()
        learning.flush()
        XCTAssertFalse(learning.learnedPicks().contains { $0.storedID.contains("recent") },
                       "\(learning.learnedPicks().map(\.storedID))")
    }

    /// Switching an engine's Remember searches off forgets what the learning store kept of its searches.
    func testTurningRememberSearchesOffForgetsTheLearnedSearches() throws {
        let learning = try XCTUnwrap(h.learning)
        let c = launcher()
        c.type("ebay rare stamps")
        c.handle(.returnKey)
        XCTAssertTrue(learning.learnedPicks().contains { $0.query.contains("stamps") }, "learned while history is on")
        enginesPage().setRemembersSearches(false, for: "ebay")
        XCTAssertFalse(learning.learnedPicks().contains { $0.query.contains("stamps") })
    }

    /// Engine subtitles name the bare host; a typed address is left as typed.
    func testSubtitlesShowTheBareHost() {
        XCTAssertEqual(WebSearchModel.bareHost("www.ebay.com"), "ebay.com")
        XCTAssertEqual(WebSearchModel.bareHost("en.wikipedia.org"), "en.wikipedia.org")
        XCTAssertEqual(WebSearchModel.bareHost("www."), "www.")
        let c = launcher()
        c.type("ebay lego")
        XCTAssertEqual(c.results.first?.item.subtitle, "ebay.com")
    }

    /// The submit row's hint is Return; Command-1 still runs it, and the row under it keeps ⌘2,
    /// so every hint names the chord that runs its row.
    func testTheSubmitRowSaysReturnAndTheHintsMatchTheirChords() throws {
        let c = launcher()
        c.type("ebay lego")
        c.handle(.returnKey)                         // one recent search to show under the submit row
        let d = launcher()
        d.type("ebay lego")
        let hints = d.content.list.shownRows.map(\.hint)
        XCTAssertEqual(hints.first, RowLayout.returnHintText)
        XCTAssertEqual(Array(hints.dropFirst()), (2..<(hints.count + 1)).map { "\u{2318}\($0)" })
        d.handle(.commandDigit(1))
        XCTAssertEqual(h.actionHost.effects.last, .openURL(URL(string: "https://www.ebay.com/sch/i.html?_nkw=lego")!))
    }

    /// Shipped monograms are one or two letters; one the user typed is kept as typed (to two).
    func testMonogramsAreOneOrTwoLetters() {
        for engine in DefaultEngines.all {
            let m = WebSearchModel.tile(of: engine).monogram
            XCTAssertTrue((1...2).contains(m.count), "\(engine.name): \(m)")
        }
        var maps = DefaultEngines.all.first { $0.id == "google-maps" }!
        XCTAssertEqual(WebSearchModel.tile(of: maps).monogram, "M")
        maps.monogram = "GM"
        XCTAssertEqual(WebSearchModel.tile(of: maps).monogram, "GM", "the user's own monogram wins")
    }

    /// The chord lookup leaves Latin keys and keys without Command alone.
    func testChordCharactersPassLatinKeysThrough() throws {
        func key(_ chars: String, _ ignoring: String, _ mods: NSEvent.ModifierFlags, _ code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
                                           context: nil, characters: chars, charactersIgnoringModifiers: ignoring,
                                           isARepeat: false, keyCode: code))
        }
        XCTAssertEqual(ChordCharacters.of(try key(",", ",", .command, 43)), ",")
        XCTAssertEqual(ChordCharacters.of(try key("б", "б", [], 43)), "б", "no Command: typed text, untouched")
        XCTAssertEqual(ChordCharacters.of(try key("\u{F702}", "\u{F702}", .command, 123)), "\u{F702}", "arrows are not translated")
    }
}
