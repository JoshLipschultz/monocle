import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// A ranker that remembers only which items were used last.
@MainActor
private final class RecentRanker: Ranker {
    var recent: [ItemID] = []
    private(set) var events: [PickEvent] = []
    func learnedItemIDs(for query: Query) -> [ItemID] { [] }
    func rerank(query: Query, candidates: inout [Candidate]) {}
    func recordPick(_ event: PickEvent) { events.append(event) }
    func forget(itemID: ItemID, query: String?) {}
    func hasMemory(of itemID: ItemID, query: String) -> Bool { false }
    func recentItemIDs(limit: Int) -> [ItemID] { Array(recent.prefix(limit)) }
}

/// A row on the empty field of its own, as Instant Send's permission explainer is.
@MainActor
private final class EmptyFieldRow: Provider {
    let id: ProviderID = "explainer"
    var shows = false
    func query(_ query: Query, into results: inout [Candidate]) {
        guard shows, query.text.isEmpty else { return }
        results.append(Candidate(item: Item(id: ItemID(provider: id, key: "row"), kind: .text, title: "Allow…"), score: 1))
    }
}

/// A provider whose items exist only once its index has loaded, as a file's row does.
@MainActor
private final class LoadingIndex: Provider {
    let id: ProviderID = "files"
    var loaded = false
    func query(_ query: Query, into results: inout [Candidate]) {}
    func item(for id: ItemID) -> Item? {
        loaded && id.key == "notes" ? Item(id: id, kind: .app, title: "Notes index") : nil
    }
}

/// The recent items' keys and states on the empty field (SPEC 24), over a fake ranker.
@MainActor
final class RecentItemsTests: XCTestCase {
    private func controller(_ ranker: RecentRanker, extra: [any Provider] = []) -> (LauncherController, RecordingHost) {
        let host = RecordingHost()
        let c = LauncherController(theme: .fallback, visibleRows: 9, scale: 2,
                                   pipeline: QueryPipeline(providers: [SampleProvider()] + extra, ranker: ranker),
                                   actions: sampleActions(), icons: IconCache(renderer: { i, p in syntheticIcon(i, p) }),
                                   actionHost: host, clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)),
                                   settleDelay: 0)
        c.onRequestHide = { [unowned c] in c.reset() }
        return (c, host)
    }

    private func sample(_ name: String) -> ItemID { ItemID(provider: "sample", key: name) }

    func testUpToSixDistinctRowsAndTheSettingSwitchesThemOnAndOff() {
        let ranker = RecentRanker()
        ranker.recent = ["Safari", "Slack", "Safari", "Solar", "Sonata", "Stanza", "Spectra", "Sesame", "Gone"].map(sample)
        let (c, _) = controller(ranker)
        XCTAssertTrue(c.results.isEmpty, "off by default here: today's empty field")
        c.showsRecentItems = true
        XCTAssertEqual(c.results.map(\.item.title), ["Safari", "Slack", "Solar", "Sonata", "Stanza", "Spectra"])
        c.showsRecentItems = false
        XCTAssertTrue(c.results.isEmpty)
        XCTAssertFalse(c.showsRecents)
    }

    func testNothingSelectedMeansReturnTabSpaceAndRightDoNothingUntilDown() throws {
        let ranker = RecentRanker()
        ranker.recent = ["Safari", "Slack"].map(sample)
        let (c, host) = controller(ranker)
        c.showsRecentItems = true
        c.handle(.returnKey)
        c.handle(.tab)
        XCTAssertFalse(c.spacePressed() && host.isQuickLookShown, "no Quick Look without a row")
        XCTAssertFalse(c.browseIntoSelection())
        XCTAssertTrue(host.effects.isEmpty)
        XCTAssertEqual(c.mode, .results)
        c.handle(.up)
        XCTAssertNil(c.selectedItem, "Up with nothing to recall leaves it as it is")
        c.handle(.down)
        XCTAssertEqual(c.selectedItem?.title, "Safari", "Down selects the first row")
        XCTAssertEqual(c.content.list.shownSelectedSlot, 0)
        c.handle(.returnKey)
        XCTAssertEqual(host.effects, [.open(URL(fileURLWithPath: "/fixture/Safari.app"))])
        XCTAssertEqual(ranker.events.last?.fromRecents, true, "use only: nothing was typed")
        XCTAssertEqual(ranker.events.last?.query, "")
    }

    func testTheDigitAClickAndThePointerPickARow() {
        let ranker = RecentRanker()
        ranker.recent = ["Safari", "Slack"].map(sample)
        let (c, host) = controller(ranker)
        c.showsRecentItems = true
        c.hover(slot: 1)
        XCTAssertEqual(c.selectedItem?.title, "Slack")
        c.reset()
        c.handle(.commandDigit(2))
        XCTAssertEqual(host.effects.last, .open(URL(fileURLWithPath: "/fixture/Slack.app")))
        c.click(slot: 0)
        XCTAssertEqual(host.effects.last, .open(URL(fileURLWithPath: "/fixture/Safari.app")))
    }

    func testDimmedRowsAndTheRecentLine() throws {
        let ranker = RecentRanker()
        ranker.recent = ["Safari"].map(sample)
        let (c, _) = controller(ranker)
        c.showsRecentItems = true
        XCTAssertEqual(c.content.list.shownModels.map(\.isDimmed), [true])
        XCTAssertNil(c.content.list.shownSelectedSlot)
        guard case .item(let header) = c.content.header else { return XCTFail("an item header") }
        XCTAssertTrue(header.isPlaceholder)
        XCTAssertEqual(header.notice, HeaderNotice(message: "Recent", isFailure: false))
        XCTAssertEqual(RowModel.dimmedIconAlpha, 0.85)
    }

    func testARowOfTheEmptyFieldsOwnWinsAndASubjectShowsNone() {
        let ranker = RecentRanker()
        ranker.recent = ["Safari"].map(sample)
        let explainer = EmptyFieldRow()
        let (c, _) = controller(ranker, extra: [explainer])
        c.showsRecentItems = true
        XCTAssertTrue(c.showsRecents)
        explainer.shows = true
        c.indexChanged("explainer")
        XCTAssertFalse(c.showsRecents)
        XCTAssertEqual(c.results.map(\.item.title), ["Allow…"])
        XCTAssertNotNil(c.selectedItem, "an ordinary row: selected")

        explainer.shows = false
        c.reset()
        c.present(subject: LauncherSubject(item: Item(id: ItemID(provider: "instantSend", key: "1"), kind: .text, title: "hi",
                                                      payload: .text("hi")), title: "hi"))
        XCTAssertFalse(c.showsRecents)
        XCTAssertTrue(c.results.isEmpty, "not with a subject held, this wave")
    }

    func testAnIndexChangeLeavesTheRecentItemsInPlace() {
        let ranker = RecentRanker()
        ranker.recent = ["Safari", "Slack"].map(sample)
        let (c, _) = controller(ranker)
        c.showsRecentItems = true
        c.indexChanged()
        XCTAssertTrue(c.showsRecents)
        XCTAssertEqual(c.results.map(\.item.title), ["Safari", "Slack"])
        XCTAssertNil(c.selectedItem)
    }

    /// The recent items made before a provider's index loaded leave out its rows; its index
    /// change makes them again, so the first show after launch lists them too.
    func testAnIndexThatLoadsLaterBringsItsRecentRows() {
        let ranker = RecentRanker()
        let index = LoadingIndex()
        ranker.recent = [ItemID(provider: "files", key: "notes"), sample("Safari")]
        let (c, _) = controller(ranker, extra: [index])
        c.showsRecentItems = true
        XCTAssertEqual(c.results.map(\.item.title), ["Safari"], "the index has not loaded")
        index.loaded = true
        c.indexChanged("files")
        XCTAssertTrue(c.showsRecents)
        XCTAssertEqual(c.results.map(\.item.title), ["Notes index", "Safari"])
        XCTAssertNil(c.selectedItem)

        // With a row picked, an index change leaves the list as it is.
        c.handle(.down)
        ranker.recent = [sample("Slack")]
        c.indexChanged("files")
        XCTAssertEqual(c.results.map(\.item.title), ["Notes index", "Safari"])
        XCTAssertEqual(c.selectedItem?.title, "Notes index")
    }

    /// Kept input whose time ran out while the wall-clock timer was late (the Mac slept): the
    /// show puts up the recent items made at the hide, working nothing out before the first frame.
    func testAShowPastTheKeptWindowUsesTheRecentItemsMadeAtTheHide() {
        final class Clock: MonocleClock, @unchecked Sendable {
            var date = Date(timeIntervalSince1970: 1_800_000_000)
            func now() -> Date { date }
        }
        let ranker = RecentRanker()
        ranker.recent = [sample("Safari")]
        let (c, _) = controller(ranker)
        let clock = Clock()
        c.clock = clock
        c.scheduleKeptInputExpiry = { _, _ in {} }      // the late timer: never fires here
        c.keepInput = .thirtySeconds
        c.showsRecentItems = true
        c.type("sl")
        c.reset()
        XCTAssertEqual(c.content.text, "sl", "kept")
        ranker.recent = [sample("Slack")]               // asked again at the show, this would show
        clock.date = clock.date.addingTimeInterval(31)
        c.willShow()
        XCTAssertEqual(c.content.text, "")
        XCTAssertEqual(c.results.map(\.item.title), ["Safari"], "the list made at the hide")

        // An index change while the input is kept makes that list again.
        c.type("sl")
        c.reset()
        ranker.recent = [sample("Slack")]
        c.indexChanged("sample")
        clock.date = clock.date.addingTimeInterval(31)
        c.willShow()
        XCTAssertEqual(c.results.map(\.item.title), ["Slack"])
    }

    /// Before any recent item exists (the store of what was used not loaded yet) the field is
    /// empty; `refreshRecentItems`, called once it has loaded, lists them.
    func testTheStoreLoadingAfterTheFirstEmptyFieldListsThem() {
        let ranker = RecentRanker()
        let (c, _) = controller(ranker)
        c.showsRecentItems = true
        XCTAssertTrue(c.results.isEmpty)
        ranker.recent = [sample("Slack")]
        c.refreshRecentItems()
        XCTAssertTrue(c.showsRecents)
        XCTAssertEqual(c.results.map(\.item.title), ["Slack"])
        XCTAssertNil(c.selectedItem)
    }
}
