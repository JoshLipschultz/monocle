import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleWebSearch

/// Actions through the real registry, against `RecordingActionHost`: nothing is opened or copied.
@MainActor
final class WebSearchActionsTests: XCTestCase {
    private var f: WebSearchFixture!

    override func setUp() async throws { f = WebSearchFixture() }
    override func tearDown() async throws { f.remove() }

    func testReturnOpensTheSearchInTheBrowser() throws {
        let row = try XCTUnwrap(f.own("w cats").first).item
        let actions = f.actions(for: row, query: "w cats")
        XCTAssertEqual(actions.map(\.title), ["Open in Browser", "Copy Link", "Search With…"])
        XCTAssertEqual(actions.map(\.isDefault), [true, false, false])
        XCTAssertEqual(Set(actions.map(\.id)).count, 3)
        XCTAssertEqual(actions[0].id, .open)
        XCTAssertEqual(actions[0].subtitle, "Searches en.wikipedia.org for “cats”")
        XCTAssertFalse(actions.contains { $0.needsConfirmation || $0.isDestructive })

        let chosen = try XCTUnwrap(f.registrar.actions.defaultAction(for: row, query: "w cats", host: f.actionHost))
        XCTAssertEqual(f.run(chosen, on: row, query: "w cats"), .dismiss)
        XCTAssertEqual(f.actionHost.effects, [.openURL(URL(string: "https://en.wikipedia.org/w/index.php?search=cats")!)])
    }

    func testCopyLinkCopiesWhatItsSubtitleShows() throws {
        let row = try XCTUnwrap(f.own("g c++ tips").first).item
        let copy = try XCTUnwrap(f.actions(for: row, query: "g c++ tips").first { $0.title == "Copy Link" })
        XCTAssertEqual(copy.subtitle, "https://www.google.com/search?q=c%2B%2B+tips")
        XCTAssertEqual(copy.icon, .symbol("link"), "every Copy Link row shows the link symbol")
        XCTAssertEqual(f.run(copy, on: row, query: "g c++ tips"), .dismiss, "the panel closing is the acknowledgement")
        XCTAssertEqual(f.actionHost.effects, [.copy("https://www.google.com/search?q=c%2B%2B+tips")])
    }

    func testSearchWithListsTheOtherEngines() throws {
        let row = try XCTUnwrap(f.own("w cats").first).item
        let with = try XCTUnwrap(f.actions(for: row, query: "w cats").first { $0.title == "Search With…" })
        guard case .showActions(let title, let list) = f.run(with, on: row, query: "w cats") else { return XCTFail("no list") }
        XCTAssertEqual(title, "Search for “cats” with")
        XCTAssertEqual(list.map(\.title), DefaultEngines.all.map(\.name).filter { $0 != "Wikipedia" })
        XCTAssertEqual(Set(list.map(\.id)).count, 18)
        XCTAssertEqual(list.first { $0.title == "DuckDuckGo" }?.subtitle, "duckduckgo.com")
        XCTAssertEqual(f.actionHost.effects, [], "opening the list does nothing yet")

        let duck = try XCTUnwrap(list.first { $0.title == "DuckDuckGo" })
        XCTAssertEqual(f.run(duck, on: row, query: "w cats"), .dismiss)
        let tube = try XCTUnwrap(list.first { $0.title == "YouTube" })
        _ = f.run(tube, on: row, query: "w cats")
        XCTAssertEqual(f.actionHost.effects, [.openURL(URL(string: "https://duckduckgo.com/?q=cats")!),
                                              .openURL(URL(string: "https://www.youtube.com/results?search_query=cats")!)])
    }

    func testTheFallbackRowSearchesTheWholeText() throws {
        let row = try XCTUnwrap(f.own("best coffee grinder").first).item
        XCTAssertEqual(row.title, "Search Google for “best coffee grinder”")
        let actions = f.actions(for: row, query: "best coffee grinder")
        XCTAssertEqual(f.run(actions[0], on: row, query: "best coffee grinder"), .dismiss)
        XCTAssertEqual(f.actionHost.effects, [.openURL(URL(string: "https://www.google.com/search?q=best+coffee+grinder")!)])
        guard case .showActions(_, let list) = f.run(actions[2], on: row, query: "") else { return XCTFail("no list") }
        XCTAssertFalse(list.contains { $0.title == "Google" })
        _ = f.run(try XCTUnwrap(list.first { $0.title == "Wikipedia" }), on: row, query: "")
        XCTAssertEqual(f.actionHost.effects.last, .openURL(URL(string: "https://en.wikipedia.org/w/index.php?search=best+coffee+grinder")!))
    }

    func testATypedAddressOpensAsItIs() throws {
        let row = try XCTUnwrap(f.rows("localhost:3000").first).item
        let actions = f.actions(for: row, query: "localhost:3000")
        XCTAssertEqual(actions.map(\.title), ["Open in Browser", "Copy Link", "Search With…"])
        XCTAssertEqual(actions[0].subtitle, "http://localhost:3000")
        XCTAssertEqual(f.run(actions[0], on: row, query: "localhost:3000"), .dismiss)
        XCTAssertEqual(f.run(actions[1], on: row, query: "localhost:3000"), .dismiss)
        XCTAssertEqual(f.actionHost.effects, [.openURL(URL(string: "http://localhost:3000")!), .copy("http://localhost:3000")])
        // The typed text can still be searched for.
        guard case .showActions(_, let list) = f.run(actions[2], on: row, query: "") else { return XCTFail("no list") }
        _ = f.run(try XCTUnwrap(list.first { $0.title == "Google" }), on: row, query: "")
        XCTAssertEqual(f.actionHost.effects.last, .openURL(URL(string: "https://www.google.com/search?q=localhost%3A3000")!))
    }

    /// Return on an engine row puts its keyword and a space in the field, which the launcher
    /// reads as typing and enters the scope (Tab enters it directly).
    func testReturnOnAnEngineRowCompletesTheKeyword() throws {
        let engine = try XCTUnwrap(f.own("yt").first).item
        XCTAssertEqual(engine.title, "YouTube")
        XCTAssertEqual(engine.subtitle, "Search YouTube")
        let actions = f.actions(for: engine, query: "yt")
        XCTAssertEqual(actions.map(\.title), ["Search YouTube"])
        XCTAssertEqual(actions[0].subtitle, "Puts “yt” and a space in the search field")
        XCTAssertTrue(actions[0].isDefault)
        XCTAssertTrue(actions[0].countsAsPick, "learning: “eba” comes to mean eBay")
        XCTAssertEqual(f.run(actions[0], on: engine, query: "yt"), .setQuery("yt "))
        XCTAssertEqual(f.actionHost.effects, [])
        XCTAssertEqual(f.provider.model.history?.entries, [], "nothing was searched for")
    }

    func testOnlyThisModulesRowsGetTheseActions() {
        let foreign = Item(id: ItemID(provider: "other", key: "x"), kind: .webSearch, title: "Other",
                           payload: .url(URL(string: "https://example.org")!))
        XCTAssertEqual(f.actions(for: foreign, query: "").map(\.title), [])
    }

    /// A row from an earlier query (the learning store resolving an id) still opens and copies;
    /// it only cannot offer Search With…, because the search terms are no longer known.
    func testAnOlderRowKeepsOpenAndCopy() throws {
        let old = try XCTUnwrap(f.own("w cats").first).item
        _ = f.own("w dogs")
        let actions = f.actions(for: old, query: "w cats")
        XCTAssertEqual(actions.map(\.title), ["Open in Browser", "Copy Link"])
        _ = f.run(actions[0], on: old, query: "w cats")
        XCTAssertEqual(f.actionHost.effects, [.openURL(URL(string: "https://en.wikipedia.org/w/index.php?search=cats")!)])
    }
}
