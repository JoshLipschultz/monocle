import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleUI

/// A clock the test moves by hand.
private final class MovingClock: MonocleClock, @unchecked Sendable {
    var date = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func now() -> Date { date }
    func advance(_ seconds: TimeInterval) { date = date.addingTimeInterval(seconds) }
}

/// The last input kept for a while (SPEC 24, "retain-last-input"), Up-arrow recall, and Tab
/// toggling back out of every list and every scope Tab entered (SPEC 23).
@MainActor
final class KeptInputTests: XCTestCase {
    private let clock = MovingClock()
    private var expiries: [(delay: TimeInterval, work: @MainActor () -> Void, cancelled: Bool)] = []

    private func rig(keep: KeepInputSetting, visibleRows: Int = 9, extraProviders: [any Provider] = []) -> Rig {
        let rig = Rig(theme: .fallback, visibleRows: visibleRows, extraProviders: extraProviders)
        let c = rig.controller
        c.clock = clock
        c.keepInput = keep
        c.scheduleKeptInputExpiry = { [unowned self] delay, work in
            let i = expiries.count
            expiries.append((delay, work, false))
            return { [unowned self] in expiries[i].cancelled = true }
        }
        c.onRequestHide = { [unowned c] in c.reset() }
        return rig
    }

    /// Hides, waits `seconds` on the clock and shows again as `PanelController.show` does.
    private func hideAndShow(_ c: LauncherController, after seconds: TimeInterval) {
        c.reset()
        clock.advance(seconds)
        c.willShow()
        c.launcherDidShow()
    }

    // MARK: Kept for a while

    func testWithinTheWindowTheTextSelectionAndScrollComeBackSelected() throws {
        let rig = rig(keep: .thirtySeconds, visibleRows: 3)
        let c = rig.controller
        c.type("sa")
        for _ in 0..<4 { c.handle(.down) }
        let selected = try XCTUnwrap(c.selectedItem)
        let viewport = c.state.results
        XCTAssertGreaterThan(viewport.top, 0, "scrolled")
        let setQueries = c.textChangeCount

        hideAndShow(c, after: 10)
        XCTAssertEqual(c.content.text, "sa")
        XCTAssertEqual(c.itemQuery, "sa")
        XCTAssertTrue(c.showsKeptInput, "all of it selected, so typing replaces it")
        XCTAssertEqual(c.selectedItem?.id, selected.id, "the same row, by item")
        XCTAssertEqual(c.state.results.top, viewport.top, "the same scroll position")
        XCTAssertEqual(c.textChangeCount, setQueries, "nothing was searched again")
        XCTAssertEqual(expiries.last?.delay, 30)
        XCTAssertTrue(expiries.last?.cancelled ?? false, "the expiry is called off once shown")

        // Return runs the selected row again; typing replaces the text.
        c.handle(.returnKey)
        XCTAssertEqual(rig.host.effects.last, .open(selected.payload.fileURL!))
        c.willShow()
        c.type("w")
        XCTAssertFalse(c.showsKeptInput)
        XCTAssertEqual(c.results.first?.item.title, "WhatsApp")
    }

    func testPastTheWindowTheFieldIsEmpty() {
        let rig = rig(keep: .thirtySeconds)
        let c = rig.controller
        c.type("sa")
        hideAndShow(c, after: 31)
        XCTAssertEqual(c.content.text, "")
        XCTAssertTrue(c.results.isEmpty)
        XCTAssertFalse(c.showsKeptInput)
    }

    func testTheExpiryWhileHiddenEmptiesTheFieldBeforeTheNextShow() {
        let rig = rig(keep: .twoMinutes)
        let c = rig.controller
        c.type("sa")
        c.reset()
        XCTAssertEqual(c.content.text, "sa", "kept while hidden")
        XCTAssertEqual(expiries.last?.delay, 120)
        expiries.last?.work()
        XCTAssertEqual(c.content.text, "", "done at hide time, so the show has nothing to do")
        c.willShow()
        XCTAssertEqual(c.content.text, "")
    }

    func testAlwaysKeepsItAfterADayAndNeverNeverDoes() {
        let always = rig(keep: .always).controller
        always.type("sa")
        hideAndShow(always, after: 86_400)
        XCTAssertEqual(always.content.text, "sa")
        XCTAssertTrue(expiries.isEmpty, "no timer for ever")

        let never = rig(keep: .never).controller
        never.type("sa")
        hideAndShow(never, after: 1)
        XCTAssertEqual(never.content.text, "")
    }

    /// The setting changed while input is kept (the panel hidden, Settings open) applies to
    /// what is kept now: Never ends it at once, a shorter window counts from the hide.
    func testChangingTheSettingWhileHiddenAppliesToWhatIsKept() {
        let never = rig(keep: .always).controller
        never.type("sa")
        never.reset()
        XCTAssertEqual(never.content.text, "sa")
        never.keepInput = .never
        XCTAssertEqual(never.content.text, "", "Never keeps nothing, from now")
        never.willShow()
        XCTAssertEqual(never.content.text, "")

        let shorter = rig(keep: .always).controller
        shorter.type("sa")
        shorter.reset()
        clock.advance(10)
        shorter.keepInput = .thirtySeconds
        XCTAssertEqual(expiries.last?.delay, 20, "30 seconds from the hide, 10 of them gone")
        XCTAssertEqual(shorter.content.text, "sa")
        clock.advance(25)
        shorter.willShow()
        XCTAssertEqual(shorter.content.text, "", "past the new window")

        let past = rig(keep: .twoMinutes).controller
        past.type("sa")
        past.reset()
        clock.advance(60)
        past.keepInput = .thirtySeconds
        XCTAssertEqual(past.content.text, "", "already past the new window: ended now")
    }

    func testAScopeIsKeptWithItsToken() throws {
        let engines = FakeEngines()
        let rig = rig(keep: .thirtySeconds, extraProviders: [engines])
        let c = rig.controller
        c.type("ebay lego")
        XCTAssertEqual(c.scope?.token.title, "eBay")
        hideAndShow(c, after: 5)
        XCTAssertEqual(c.scope?.token.title, "eBay")
        XCTAssertEqual(c.content.scopeToken?.title, "eBay")
        XCTAssertEqual(c.content.text, "lego")
    }

    func testHidingFromAnActionListOrWithASubjectOrInAskModeKeepsNothing() throws {
        let rig = rig(keep: .always)
        let c = rig.controller
        c.type("sa")
        c.handle(.tab)
        XCTAssertEqual(c.mode, .actions)
        hideAndShow(c, after: 1)
        XCTAssertEqual(c.content.text, "", "an action list resets as it always did")
        XCTAssertEqual(c.mode, .results)

        c.present(subject: LauncherSubject(item: Item(id: ItemID(provider: "instantSend", key: "1"), kind: .text, title: "hello",
                                                      payload: .text("hello")), title: "hello"))
        c.type("sa")
        hideAndShow(c, after: 1)
        XCTAssertNil(c.subject)
        XCTAssertEqual(c.content.text, "", "nothing of a hold is kept")

        let storage = TemporaryStorage.make("monocle-kept-ask")
        defer { TemporaryStorage.remove(storage) }
        let asking = self.rig(keep: .always, extraProviders: [KeystrokeUICostTests.AskKeywordsOnly()]).controller
        asking.ask.handoff = FakeAskHandoff(recents: AskRecentsStore(file: AskRecentsStore.file(in: storage)))
        asking.type("claude why is the sky blue")
        XCTAssertTrue(asking.ask.isActive)
        hideAndShow(asking, after: 1)
        XCTAssertFalse(asking.ask.isActive)
        XCTAssertEqual(asking.content.text, "", "ask mode resets as it always did")
    }

    func testAHoldAfterAShowWithKeptInputStartsFromTheEmptyField() {
        let rig = rig(keep: .always)
        let c = rig.controller
        c.type("sa")
        hideAndShow(c, after: 1)
        XCTAssertEqual(c.content.text, "sa")
        c.present(subject: LauncherSubject(item: Item(id: ItemID(provider: "instantSend", key: "1"), kind: .text, title: "hello",
                                                      payload: .text("hello")), title: "hello"))
        XCTAssertEqual(c.content.text, "", "the subject's state, not the kept text")
        XCTAssertFalse(c.showsKeptInput)
    }

    // MARK: Up-arrow recall

    func testUpInTheEmptyFieldWalksBackThroughWhatWasPickedAndDownForward() {
        let rig = rig(keep: .never)
        let c = rig.controller
        c.type("saf")
        c.handle(.returnKey)
        c.type("sol")
        c.handle(.returnKey)
        XCTAssertEqual(c.content.text, "")
        XCTAssertEqual(c.history, ["sol", "saf"], "newest first, in memory only")

        c.handle(.up)
        XCTAssertEqual(c.content.text, "sol")
        XCTAssertEqual(c.results.first?.item.title, "Solar")
        c.handle(.up)
        XCTAssertEqual(c.content.text, "saf")
        c.handle(.up)
        XCTAssertEqual(c.content.text, "saf", "the oldest stays")
        c.handle(.down)
        XCTAssertEqual(c.content.text, "sol")
        // Down on the newest leaves the walk: the arrows are the list's again.
        c.type("s")
        c.handle(.down)
        XCTAssertEqual(c.state.results.selected, 1)
        c.handle(.up)
        XCTAssertEqual(c.state.results.selected, 0, "Up moves the selection in a typed text")
        XCTAssertEqual(c.content.text, "s")
    }

    func testTheHistoryHoldsTenAndNeverTheSubjectsText() {
        let rig = rig(keep: .never)
        let c = rig.controller
        for name in ["sa", "sl", "so", "st", "sw", "sh", "sk", "si", "sc", "se", "sp"] {
            c.type(name)
            c.handle(.returnKey)
        }
        XCTAssertEqual(c.history.count, LauncherController.historyLimit)
        XCTAssertEqual(c.history.first, "sp")
        XCTAssertFalse(c.history.contains("sa"), "the oldest went")

        c.type("sa")
        c.handle(.returnKey)
        XCTAssertEqual(c.history.first, "sa")
        XCTAssertEqual(c.history.filter { $0 == "sa" }.count, 1, "once, at the front")
    }

    // MARK: Tab toggles (SPEC 23)

    func testTabInANestedActionListGoesStraightBackToTheResults() throws {
        let rig = rig(keep: .never, visibleRows: 3)
        let c = rig.controller
        c.actions.register(ClosureActionProvider { _, _ in
            [Action(id: "openWith", title: "Open With…", opensList: true) { _ in
                .showActions(title: "Open With", actions: [
                    Action(id: "more", title: "More…", opensList: true) { _ in
                        .showActions(title: "More", actions: [Action(id: "a", title: "Some App") { _ in .dismiss }])
                    },
                ])
            }]
        }, for: [.app])
        c.type("sa")
        for _ in 0..<4 { c.handle(.down) }
        let before = c.state.results
        c.handle(.tab)
        let openWith = try XCTUnwrap(c.shownActions.firstIndex { $0.title == "Open With…" })
        for _ in 0..<openWith { c.handle(.down) }
        c.handle(.returnKey)
        c.handle(.returnKey)
        XCTAssertEqual(c.actionDepth, 3)
        c.handle(.tab)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.actionDepth, 0)
        XCTAssertEqual(c.content.text, "sa")
        XCTAssertEqual(c.state.results, before, "the same selection and scroll")
    }

    func testTabInTheSubjectsActionListReturnsToTheSubjectsResults() {
        let rig = rig(keep: .never)
        let c = rig.controller
        c.actions.registerForAllKinds(ClosureActionProvider { _, _ in
            [Action(id: .assignAbbreviation, title: "Assign Abbreviation…") { _ in .keepOpen }]
        })
        let held = Item(id: ItemID(provider: "instantSend", key: "1"), kind: .app, title: "Held.app",
                        payload: .file(URL(fileURLWithPath: "/fixture/Held.app")))
        c.present(subject: LauncherSubject(item: held, title: "Held.app"))
        c.type("sa")
        c.handle(.tab)
        XCTAssertEqual(c.mode, .actions)
        XCTAssertEqual(c.actionItem, held, "the subject's own actions")
        XCTAssertFalse(c.shownActions.contains { $0.id == .assignAbbreviation }, "nothing of a hold is kept")
        c.handle(.tab)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.subject?.item, held, "still held")
        XCTAssertEqual(c.content.text, "sa")
    }

    func testTabOnAFailureNoticeReturnsToTheResults() {
        let rig = rig(keep: .never)
        let c = rig.controller
        c.actions.register(ClosureActionProvider(context: { _ in
            [Action(id: "act", title: "Act", isDefault: true) { _ in
                .notice(.failure("Couldn’t do it", fix: Action(id: "fix", title: "Fix It") { _ in .dismiss }))
            }]
        }), for: [.app])
        c.type("sa")
        c.handle(.returnKey)
        XCTAssertEqual(c.mode, .actions)
        XCTAssertNotNil(c.notice)
        c.handle(.tab)
        XCTAssertEqual(c.mode, .results)
        XCTAssertNil(c.notice)
        XCTAssertEqual(c.content.text, "sa")
    }

    func testTabOnAnEngineRowEntersItsScopeAndAnImmediateTabComesBack() throws {
        let engines = FakeEngines()
        let rig = rig(keep: .never, visibleRows: 3, extraProviders: [engines])
        registerWebActions(rig.controller.actions)
        let c = rig.controller
        c.type("wiki")
        let row = try XCTUnwrap(c.results.firstIndex { $0.item.title == "Wikipedia" })
        for _ in 0..<row { c.handle(.down) }
        let before = c.state.results
        c.handle(.tab)
        XCTAssertEqual(c.scope?.token.title, "Wikipedia")
        c.handle(.tab)
        XCTAssertNil(c.scope)
        XCTAssertNil(c.content.scopeToken)
        XCTAssertEqual(c.content.text, "wiki")
        XCTAssertEqual(c.state.results, before, "same text, selection and top row")
        XCTAssertEqual(c.mode, .results)
    }

    // MARK: Cost (SPEC 14)

    /// Showing with the kept input draws what is already there: no slower than an empty show.
    func testShowingWithKeptInputIsNoSlowerThanAnEmptyShow() {
        let kept = rig(keep: .always).controller
        let empty = rig(keep: .never).controller
        func show(_ c: LauncherController) -> Double {
            c.type("sa")
            c.reset()
            let t0 = CACurrentMediaTime()
            c.willShow()
            c.content.displayNow()
            return (CACurrentMediaTime() - t0) * 1000
        }
        _ = show(kept); _ = show(empty)
        var a: [Double] = [], b: [Double] = []
        for _ in 0..<30 { a.append(show(kept)); b.append(show(empty)) }
        let median = { (v: [Double]) in v.sorted()[v.count / 2] }
        print("show with kept input \(median(a)) ms, empty show \(median(b)) ms")
        XCTAssertLessThan(median(a), median(b) + 0.5)
    }
}
