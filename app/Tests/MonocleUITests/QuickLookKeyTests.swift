import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// Space is a key for the selected item (SPEC 23): it toggles Quick Look on a file or folder and
/// types a space only where a space means something. Quick Look keeps the launcher open, follows
/// the selection, and Escape closes it first.
@MainActor
final class QuickLookKeyTests: XCTestCase {
    private func rig(_ extra: [any Provider] = []) throws -> Rig {
        let theme = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find("System Light"))
        return Rig(theme: theme, extraProviders: extra)
    }

    func testCommandYIsTheQuickLookChord() {
        XCTAssertEqual(PanelChord.chord(modifiers: .command, characters: "y"), .quickLook)
        XCTAssertEqual(PanelChord.chord(modifiers: [.command, .capsLock], characters: "Y"), .quickLook)
        XCTAssertNil(PanelChord.chord(modifiers: [.command, .shift], characters: "y"))
        XCTAssertNil(PanelChord.chord(modifiers: [], characters: "y"))
    }

    func testWhereSpaceIsText() {
        let keywords: Set<String> = ["claude", "ebay", "quit"]
        func text(_ t: String) -> Bool { LauncherController.spaceIsText(t, isKeyword: { keywords.contains($0) }) }
        XCTAssertTrue(text("claude"), "a keyword takes its space")
        XCTAssertTrue(text("ebay"))
        XCTAssertTrue(text("100"), "an amount: 100 usd in eur")
        XCTAssertTrue(text("2"))
        XCTAssertTrue(text("=sqrt"))
        XCTAssertTrue(text("100 usd"), "a space already typed: more of them")
        XCTAssertFalse(text("sa"), "anything else: Space is the item's")
        XCTAssertFalse(text("report"))
        XCTAssertFalse(text(""))
    }

    func testSpaceOnAFileTogglesQuickLookAndTheLauncherStays() throws {
        let r = try rig()
        var hidden = 0
        r.controller.onRequestHide = { hidden += 1 }
        r.controller.type("sa")
        let url = try XCTUnwrap(r.controller.selectedFileURL)
        XCTAssertTrue(r.controller.spacePressed(), "no arrowing needed")
        XCTAssertEqual(r.host.effects, [.quickLook(url)])
        XCTAssertEqual(hidden, 0, "Quick Look does not close the launcher")
        XCTAssertTrue(r.controller.spacePressed(), "Space again closes it")
        XCTAssertEqual(r.host.effects.last, .closeQuickLook)
        XCTAssertEqual(hidden, 0)
    }

    func testThePreviewFollowsTheSelection() throws {
        let r = try rig()
        r.controller.type("sa")
        XCTAssertTrue(r.controller.quickLookSelection())
        let first = try XCTUnwrap(r.host.quickLookShowing)
        r.controller.handle(.down)
        let second = try XCTUnwrap(r.host.quickLookShowing)
        XCTAssertNotEqual(first, second, "the preview shows the newly selected row")
        XCTAssertEqual(second, r.controller.selectedFileURL)
    }

    func testEscapeClosesThePreviewFirst() throws {
        let r = try rig()
        var hidden = 0
        r.controller.onRequestHide = { hidden += 1 }
        r.controller.type("sa")
        r.controller.quickLookSelection()
        r.controller.handle(.escape)
        XCTAssertFalse(r.host.isQuickLookShown)
        XCTAssertEqual(hidden, 0, "the first Escape is the preview's")
        r.controller.handle(.escape)
        XCTAssertEqual(hidden, 1)
    }

    func testHidingClosesThePreview() throws {
        let r = try rig()
        r.controller.type("sa")
        r.controller.quickLookSelection()
        r.controller.reset()
        XCTAssertFalse(r.host.isQuickLookShown)
    }

    func testNothingToPreviewInTheActionList() throws {
        let r = try rig()
        r.controller.type("sa")
        r.controller.handle(.tab)
        XCTAssertNil(r.controller.selectedFileURL)
        XCTAssertFalse(r.controller.spacePressed(), "Space in the Tab list filters it")
        XCTAssertTrue(r.host.effects.isEmpty)
    }
}

/// Tab toggles the action list: a second Tab goes back to the results as they were.
@MainActor
final class TabToggleTests: XCTestCase {
    func testTabTwiceIsBackToTheSameResults() throws {
        let theme = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find("System Light"))
        let r = Rig(theme: theme)
        r.controller.type("sa")
        r.controller.handle(.down)
        let selected = r.controller.state.results.selected
        r.controller.handle(.tab)
        XCTAssertEqual(r.controller.state.mode, .actions)
        r.controller.handle(.tab)
        XCTAssertEqual(r.controller.state.mode, .results)
        XCTAssertEqual(r.controller.state.results.selected, selected)
        XCTAssertEqual(r.controller.content.text, "sa")
    }

    func testTheReducerSaysSo() {
        var s = LauncherState(visibleRows: 9)
        s.results.reset(count: 3)
        XCTAssertEqual(s.handle(.tab), .openActions(row: 0))
        s.enterActions(count: 2)
        XCTAssertEqual(s.handle(.tab), .backToResults)
    }
}
