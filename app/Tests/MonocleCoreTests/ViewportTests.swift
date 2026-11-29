import XCTest
@testable import MonocleCore

final class ViewportTests: XCTestCase {
    func make(_ count: Int, rows: Int = 9) -> ListViewport {
        var v = ListViewport(visibleRows: rows)
        v.reset(count: count)
        return v
    }

    func testFewerResultsThanRowsNeverScrolls() {
        var v = make(4)
        XCTAssertEqual(v.shownRows, 4)
        XCTAssertFalse(v.needsIndicator)
        XCTAssertNil(v.indicator)
        for _ in 0..<10 { v.move(by: 1) }
        XCTAssertEqual(v.selected, 3)
        XCTAssertEqual(v.top, 0)
        XCTAssertEqual(v.visibleRange, 0..<4)
    }

    func testDownScrollsWithOneRowOfContextAndDoesNotWrap() {
        var v = make(50)
        XCTAssertTrue(v.needsIndicator)
        // Rows 0...7: the window stays put while a row of context remains below.
        for i in 1...7 {
            XCTAssertTrue(v.move(by: 1))
            XCTAssertEqual(v.selected, i)
            XCTAssertEqual(v.top, 0, "selected \(i)")
        }
        // Row 8 would be the last visible row: scroll by one so row 9 shows below it.
        v.move(by: 1)
        XCTAssertEqual(v.selected, 8)
        XCTAssertEqual(v.top, 1)
        XCTAssertEqual(v.visibleRange, 1..<10)
        while v.selected < 49 {
            v.move(by: 1)
            XCTAssertTrue(v.visibleRange.contains(v.selected))
            if v.selected < 49 { XCTAssertTrue(v.visibleRange.contains(v.selected + 1), "no context below \(v.selected)") }
        }
        XCTAssertEqual(v.top, 41)
        XCTAssertFalse(v.move(by: 1), "Down on the last row must not wrap")
        XCTAssertEqual(v.selected, 49)
        // And back up: context above.
        v.move(by: -1)
        XCTAssertEqual(v.top, 41)
        while v.selected > 0 {
            v.move(by: -1)
            if v.selected > 0 { XCTAssertTrue(v.visibleRange.contains(v.selected - 1), "no context above \(v.selected)") }
        }
        XCTAssertEqual(v.top, 0)
        XCTAssertFalse(v.move(by: -1), "Up on the first row must not wrap")
    }

    func testPagingHomeAndEnd() {
        var v = make(50)
        v.page(by: 1)
        XCTAssertEqual(v.selected, 8)
        XCTAssertEqual(v.top, 1)
        v.page(by: 1)
        XCTAssertEqual(v.selected, 16)
        XCTAssertEqual(v.top, 9)
        v.moveToEnd()
        XCTAssertEqual(v.selected, 49)
        XCTAssertEqual(v.top, 41)
        XCTAssertFalse(v.page(by: 1))
        v.page(by: -1)
        XCTAssertEqual(v.selected, 41)
        XCTAssertEqual(v.top, 40)
        v.moveToStart()
        XCTAssertEqual((v.selected, v.top).0, 0)
        XCTAssertEqual(v.top, 0)
    }

    func testWheelScrollMovesTheWindowAndKeepsTheSelectionVisible() {
        var v = make(50)
        XCTAssertTrue(v.scroll(byRows: 5))
        XCTAssertEqual(v.top, 5)
        XCTAssertEqual(v.selected, 5, "the selection is dragged into view")
        v.select(9)
        v.scroll(byRows: -3)
        XCTAssertEqual(v.top, 2)
        XCTAssertEqual(v.selected, 9)
        v.scroll(byRows: -100)
        XCTAssertEqual(v.top, 0)
        XCTAssertEqual(v.selected, 8, "clamped to the last visible row")
        v.scroll(byRows: 1000)
        XCTAssertEqual(v.top, 41)
        XCTAssertEqual(v.selected, 41)
        XCTAssertFalse(v.scroll(byRows: 1))
        var small = make(3)
        XCTAssertFalse(small.scroll(byRows: 2))
    }

    func testSlotsAndIndicator() {
        var v = make(50)
        v.scroll(byRows: 10)
        XCTAssertEqual(v.index(forSlot: 0), 10)
        XCTAssertEqual(v.index(forSlot: 8), 18)
        XCTAssertNil(v.index(forSlot: 9))
        XCTAssertEqual(v.slot(for: 12), 2)
        XCTAssertNil(v.slot(for: 9))
        let ind = v.indicator!
        XCTAssertEqual(ind.start, 0.2, accuracy: 1e-9)
        XCTAssertEqual(ind.length, 0.18, accuracy: 1e-9)
        v.moveToEnd()
        XCTAssertEqual(v.indicator!.start + v.indicator!.length, 1, accuracy: 1e-9)
        let few = make(2)
        XCTAssertEqual(few.index(forSlot: 1), 1)
        XCTAssertNil(few.index(forSlot: 2))
    }

    func testLateResultsKeepSelectionAndWindow() {
        var v = make(12)
        v.select(10)
        let top = v.top
        v.setCount(30)
        XCTAssertEqual(v.selected, 10)
        XCTAssertEqual(v.top, top)
        v.setCount(5)
        XCTAssertEqual(v.selected, 4)
        XCTAssertEqual(v.top, 0)
        v.setCount(0)
        XCTAssertEqual(v.selected, 0)
        XCTAssertFalse(v.move(by: 1))
        v.setVisibleRows(3)
        v.reset(count: 10)
        v.select(5)
        XCTAssertEqual(v.visibleRange, 4..<7)
    }
}

final class LauncherStateTests: XCTestCase {
    func make(results: Int) -> LauncherState {
        var s = LauncherState(visibleRows: 9)
        s.results.reset(count: results)
        return s
    }

    func testArrowsReturnAndEscapeOnResults() {
        var s = make(results: 20)
        XCTAssertEqual(s.handle(.down), .redraw)
        XCTAssertEqual(s.handle(.down), .redraw)
        XCTAssertEqual(s.handle(.returnKey), .runDefault(row: 2))
        XCTAssertEqual(s.handle(.up), .redraw)
        XCTAssertEqual(s.handle(.home), .redraw)
        XCTAssertEqual(s.handle(.up), .none)
        XCTAssertEqual(s.handle(.end), .redraw)
        XCTAssertEqual(s.results.selected, 19)
        XCTAssertEqual(s.handle(.down), .none)
        XCTAssertEqual(s.handle(.pageUp), .redraw)
        XCTAssertEqual(s.handle(.backTab), .none)
        XCTAssertEqual(s.handle(.escape), .hide)
    }

    func testNothingRunsOnAnEmptyList() {
        var s = make(results: 0)
        XCTAssertEqual(s.handle(.returnKey), .none)
        XCTAssertEqual(s.handle(.tab), .none)
        XCTAssertEqual(s.handle(.commandDigit(1)), .none)
        XCTAssertEqual(s.handle(.down), .none)
        XCTAssertEqual(s.handle(.escape), .hide)
    }

    func testCommandDigitPicksTheVisibleRowAfterScrolling() {
        var s = make(results: 50)
        XCTAssertEqual(s.handle(.commandDigit(3)), .runDefault(row: 2))
        XCTAssertEqual(s.results.selected, 2)
        s.results.scroll(byRows: 20)
        XCTAssertEqual(s.handle(.commandDigit(1)), .runDefault(row: 20))
        XCTAssertEqual(s.results.top, 20, "picking a visible row does not scroll")
        XCTAssertEqual(s.handle(.commandDigit(9)), .runDefault(row: 28))
        XCTAssertEqual(s.handle(.commandDigit(0)), .none)
        var few = make(results: 3)
        XCTAssertEqual(few.handle(.commandDigit(4)), .none, "no row in that slot")
        XCTAssertEqual(few.handle(.commandDigit(3)), .runDefault(row: 2))
    }

    func testTabOpensActionsAndShiftTabOrEscapeGoBackThenEscapeHides() {
        var s = make(results: 30)
        s.results.select(12)
        let top = s.results.top
        XCTAssertEqual(s.handle(.tab), .openActions(row: 12))
        XCTAssertEqual(s.mode, .results, "the controller enters the mode once it has actions")
        s.enterActions(count: 4)
        XCTAssertEqual(s.mode, .actions)
        XCTAssertEqual(s.active.count, 4)
        XCTAssertEqual(s.handle(.tab), .backToResults, "Tab toggles back (SPEC 23)")
        XCTAssertEqual(s.handle(.down), .redraw)
        XCTAssertEqual(s.handle(.returnKey), .runAction(index: 1))
        XCTAssertEqual(s.handle(.commandDigit(4)), .runAction(index: 3))
        XCTAssertEqual(s.handle(.commandDigit(5)), .none)
        XCTAssertEqual(s.results.selected, 12, "the results underneath are untouched")

        XCTAssertEqual(s.handle(.backTab), .closeActions)
        s.leaveActions()
        XCTAssertEqual(s.mode, .results)
        XCTAssertEqual(s.results.selected, 12)
        XCTAssertEqual(s.results.top, top)

        XCTAssertEqual(s.handle(.tab), .openActions(row: 12))
        s.enterActions(count: 2)
        XCTAssertEqual(s.handle(.escape), .closeActions, "first Escape leaves the action list")
        s.leaveActions()
        XCTAssertEqual(s.handle(.escape), .hide, "second Escape hides the panel")
        s.resetAll()
        XCTAssertEqual(s.results.count, 0)
    }
}
