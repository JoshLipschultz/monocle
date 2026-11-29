import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// Quick Look from the keyboard: Command-Y on a file row, and Space once the row was reached
/// with the arrow keys (LaunchBar's behaviour). Typing keeps Space a space.
@MainActor
final class QuickLookKeyTests: XCTestCase {
    private func rig() throws -> Rig {
        let theme = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find("System Light"))
        return Rig(theme: theme)
    }

    func testCommandYIsTheQuickLookChord() {
        XCTAssertEqual(PanelChord.chord(modifiers: .command, characters: "y"), .quickLook)
        XCTAssertEqual(PanelChord.chord(modifiers: [.command, .capsLock], characters: "Y"), .quickLook)
        XCTAssertNil(PanelChord.chord(modifiers: [.command, .shift], characters: "y"))
        XCTAssertNil(PanelChord.chord(modifiers: [], characters: "y"))
    }

    func testSpaceAfterTypingIsASpace() throws {
        let r = try rig()
        r.controller.type("sa")
        XCTAssertFalse(r.controller.selectionMovedByKey)
        XCTAssertFalse(r.controller.spacePressed(), "a space typed after text stays text")
        XCTAssertTrue(r.host.effects.isEmpty)
    }

    func testSpaceAfterArrowingPreviewsTheSelectedFile() throws {
        let r = try rig()
        r.controller.type("sa")
        r.controller.handle(.down)
        XCTAssertTrue(r.controller.selectionMovedByKey)
        let url = try XCTUnwrap(r.controller.selectedFileURL)
        XCTAssertTrue(r.controller.spacePressed())
        XCTAssertEqual(r.host.effects, [.quickLook(url)])
    }

    func testTypingAgainAfterArrowingMakesSpaceTextAgain() throws {
        let r = try rig()
        r.controller.type("sa")
        r.controller.handle(.down)
        r.controller.type("sal")
        XCTAssertFalse(r.controller.spacePressed())
        XCTAssertTrue(r.host.effects.isEmpty)
    }

    func testCommandYWorksWithoutArrowing() throws {
        let r = try rig()
        r.controller.type("sa")
        XCTAssertTrue(r.controller.quickLookSelection())
        XCTAssertEqual(r.host.effects.count, 1)
    }

    func testNothingToPreviewInTheActionList() throws {
        let r = try rig()
        r.controller.type("sa")
        r.controller.handle(.tab)
        r.controller.handle(.down)
        XCTAssertNil(r.controller.selectedFileURL)
        XCTAssertFalse(r.controller.spacePressed(), "Space in the Tab list filters it")
        XCTAssertTrue(r.host.effects.isEmpty)
    }
}
