import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleUI
@testable import MonocleLearning

/// Recent items on the empty field (SPEC 24, "empty-state-recents"), over every module and the
/// real learning store on a fake clock.
@MainActor
final class RecentsIntegrationTests: XCTestCase {
    private var harnesses: [AppHarness] = []
    private var hides = 0

    override func tearDown() async throws {
        for h in harnesses { h.remove() }
        harnesses = []
    }

    private func harness() async -> AppHarness {
        let h = await AppHarness()
        harnesses.append(h)
        return h
    }

    private func launcher(_ h: AppHarness, recents: Bool = true) -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: h.clock, settleDelay: 0)
        c.ask.handoff = h.registrar.service(AskHandoff.self)
        c.onRequestHide = { [unowned self, unowned c] in hides += 1; c.reset() }
        c.showsRecentItems = recents
        return c
    }

    /// Types `text`, selects the row titled `title` and presses Return; the panel hides.
    private func pick(_ c: LauncherController, _ text: String, _ title: String, _ h: AppHarness) throws {
        c.type(text)
        let row = try XCTUnwrap(c.results.firstIndex { $0.item.title == title }, "\(c.results.map(\.item.title))")
        for _ in 0..<row { c.handle(.down) }
        c.handle(.returnKey)
        h.clock.advance(by: 60)
    }

    func testTheLastPicksShowNewestFirstWithNothingSelected() async throws {
        let h = await harness()
        let c = launcher(h)
        try pick(c, "Safari", "Safari", h)
        try pick(c, "Zeppelin", "Zeppelin", h)
        try pick(c, "Pancakes", "Pancakes.md", h)

        XCTAssertTrue(c.showsRecents)
        XCTAssertEqual(c.results.map(\.item.title), ["Pancakes.md", "Zeppelin", "Safari"])
        XCTAssertFalse(c.state.results.hasSelection)
        XCTAssertNil(c.selectedItem)
        XCTAssertNil(c.content.list.shownSelectedSlot, "no row drawn as selected")
        XCTAssertTrue(c.content.list.shownModels.allSatisfy(\.isDimmed), "dimmed")
        guard case .item(let header) = c.content.header else { return XCTFail("an item header") }
        XCTAssertEqual(header.name, LauncherController.idleTitle)
        XCTAssertEqual(header.notice?.message, LauncherController.recentsTitle)

        // Return with nothing selected does nothing and teaches nothing.
        let effects = h.actionHost.effects.count
        let learned = try XCTUnwrap(h.learning).learnedPicks().count
        c.handle(.returnKey)
        c.handle(.tab)
        XCTAssertEqual(h.actionHost.effects.count, effects)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(try XCTUnwrap(h.learning).learnedPicks().count, learned)

        // Down selects the first row; Return opens it, and learns no bare query.
        c.handle(.down)
        let pancakes = try XCTUnwrap(c.selectedItem)
        XCTAssertEqual(pancakes.title, "Pancakes.md")
        guard case .item(let selectedHeader) = c.content.header else { return XCTFail("an item header") }
        XCTAssertEqual(selectedHeader.name, "Pancakes.md", "the header follows the selection")
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects.last, .open(try XCTUnwrap(pancakes.payload.fileURL)))
        XCTAssertFalse(try XCTUnwrap(h.learning).hasMemory(of: pancakes.id, query: ""))
        XCTAssertFalse(try XCTUnwrap(h.learning).learnedPicks().contains { $0.query.isEmpty })
    }

    func testTypingReplacesThemAndBackspaceToEmptyBringsThemBack() async throws {
        let h = await harness()
        let c = launcher(h)
        try pick(c, "Safari", "Safari", h)
        XCTAssertEqual(c.results.map(\.item.title), ["Safari"])
        c.type("a")
        XCTAssertFalse(c.showsRecents)
        XCTAssertNotEqual(c.results.map(\.item.title), ["Safari"])
        XCTAssertFalse(c.content.list.shownModels.contains(where: \.isDimmed))
        c.type("")
        XCTAssertTrue(c.showsRecents)
        XCTAssertEqual(c.results.map(\.item.title), ["Safari"])
    }

    func testAFileThatIsGoneIsNotListed() async throws {
        let h = await harness()
        let c = launcher(h)
        try pick(c, "Safari", "Safari", h)
        try pick(c, "Pancakes", "Pancakes.md", h)
        XCTAssertEqual(c.results.first?.item.title, "Pancakes.md")
        try FileManager.default.removeItem(atPath: h.home.canonical + "/Documents/Recipes/Pancakes.md")
        c.reset()
        XCTAssertEqual(c.results.map(\.item.title), ["Safari"])
    }

    func testWithTheSettingOffTheEmptyFieldIsAsBefore() async throws {
        let h = await harness()
        let c = launcher(h, recents: false)
        try pick(c, "Safari", "Safari", h)
        XCTAssertTrue(c.results.isEmpty, "placeholder only, zero rows")
        XCTAssertFalse(c.showsRecents)
        XCTAssertEqual(c.content.list.shownRowCount, 0)
    }

    func testClipboardEntriesAndPromptsNeverShowAndAWebSearchShowsAsItsEngine() async throws {
        let h = await harness()
        let c = launcher(h)
        try pick(c, "Safari", "Safari", h)
        // A clipboard entry.
        c.type("clip ")
        c.handle(.returnKey)
        h.clock.advance(by: 60)
        // An Ask row.
        c.type("why is the sky blue")
        let ask = try XCTUnwrap(c.results.firstIndex { $0.item.kind == ItemKind("ai.prompt") })
        for _ in 0..<ask { c.handle(.down) }
        c.handle(.returnKey)
        h.clock.advance(by: 60)
        // A fallback web search.
        c.type("zeppelin airships")
        let search = try XCTUnwrap(c.results.firstIndex { $0.item.title.hasPrefix("Search Google for") })
        for _ in 0..<search { c.handle(.down) }
        c.handle(.returnKey)
        c.reset()

        let kinds = c.results.map(\.item.kind)
        XCTAssertFalse(kinds.contains(.clipboard))
        XCTAssertFalse(kinds.contains(ItemKind("ai.prompt")))
        XCTAssertEqual(c.results.first?.item.title, "Google", "the engine, never the terms: \(c.results.map(\.item.title))")
        XCTAssertFalse(c.results.contains { $0.item.title.contains("zeppelin") || $0.item.title.contains("sky") })
        XCTAssertTrue(c.results.contains { $0.item.title == "Safari" })
    }

    func testRemoveFromRecentsForgetsTheUse() async throws {
        let h = await harness()
        let c = launcher(h)
        try pick(c, "Safari", "Safari", h)
        try pick(c, "Zeppelin", "Zeppelin", h)
        c.handle(.down)
        c.handle(.down)
        XCTAssertEqual(c.selectedItem?.title, "Safari")
        c.handle(.tab)
        let remove = try XCTUnwrap(c.shownActions.firstIndex { $0.title == "Remove from Recents" })
        for _ in 0..<remove { c.handle(.down) }
        c.handle(.returnKey)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.results.map(\.item.title), ["Zeppelin"])
    }

    /// Removing a recent item forgets its use only: what was typed to find it still finds it.
    func testRemoveFromRecentsKeepsTheLearnedPicks() async throws {
        let h = await harness()
        let c = launcher(h)
        try pick(c, "saf", "Safari", h)
        let learning = try XCTUnwrap(h.learning)
        let safari = try XCTUnwrap(c.results.first { $0.item.title == "Safari" }).item
        XCTAssertTrue(learning.hasMemory(of: safari.id, query: "saf"))
        c.handle(.down)
        c.handle(.tab)
        let remove = try XCTUnwrap(c.shownActions.firstIndex { $0.title == "Remove from Recents" })
        for _ in 0..<remove { c.handle(.down) }
        c.handle(.returnKey)
        XCTAssertFalse(learning.recentItemIDs(limit: 6).contains(safari.id), "gone from the recent items")
        XCTAssertTrue(learning.hasMemory(of: safari.id, query: "saf"), "\"saf\" still means Safari")
    }

    func testKeptInputWinsOverTheRecentItems() async throws {
        let h = await harness()
        let c = launcher(h)
        c.keepInput = .thirtySeconds
        try pick(c, "Safari", "Safari", h)
        XCTAssertEqual(c.content.text, "Safari", "kept, not the recents")
        XCTAssertFalse(c.showsRecents)
        h.clock.advance(by: 31)
        c.willShow()
        XCTAssertTrue(c.showsRecents, "the window passed: the recent items")
        XCTAssertEqual(c.results.map(\.item.title), ["Safari"])
    }

    /// Building the recent items is part of hiding: with 500 items in the store it stays cheap.
    func testResetWithFiveHundredUsageRecordsStaysUnderAMillisecond() async throws {
        let h = await harness()
        let c = launcher(h)
        let ranker = try XCTUnwrap(h.learning)
        for i in 0..<500 {
            let item = Item(id: ItemID(provider: "apps", key: "/Fixtures/Applications/Bench \(i).app"), kind: .app, title: "Bench \(i)")
            ranker.recordPick(PickEvent(query: "b\(i % 7)", item: item, position: 0, topItemID: nil, actionID: .open,
                                        date: h.clock.now()))
            h.clock.advance(by: 1)
        }
        try pick(c, "Safari", "Safari", h)
        var times: [Double] = []
        for _ in 0..<15 {
            let t0 = CACurrentMediaTime()
            c.reset()
            times.append((CACurrentMediaTime() - t0) * 1000)
        }
        let median = times.sorted()[times.count / 2]
        print("reset with 500 usage records: \(median) ms")
        #if DEBUG
        XCTAssertLessThan(median, 5, "a debug build; the release build is held to 1 ms")
        #else
        XCTAssertLessThan(median, 1)
        #endif
    }
}
