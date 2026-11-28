import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// The UI side of the interface additions made when the modules were put together.
@MainActor
final class IntegrationSeamUITests: XCTestCase {
    private let item = Item(id: ItemID(provider: "files", key: "/x/a.txt"), kind: .file, title: "a.txt")

    func testTheConfirmationUsesTheActionsOwnWordingWhenItHasAny() {
        let bare = Action(id: "trash", title: "Move to Trash", needsConfirmation: true) { _ in .dismiss }
        let a = PanelController.confirmationText(bare, item)
        XCTAssertEqual(a.message, "Move to Trash?")
        XCTAssertEqual(a.informative, "a.txt", "nothing of its own to say: the item's title")
        XCTAssertEqual(a.button, "Move to Trash")
        XCTAssertFalse(a.losesData)

        let full = Action(id: "trash", title: "Move to Trash", needsConfirmation: true,
                          confirmationMessage: "Move “a.txt” to the Trash?",
                          confirmationDetail: "You can put it back from the Trash in Finder.",
                          confirmationButton: "Move to Trash", isDestructive: true) { _ in .dismiss }
        let b = PanelController.confirmationText(full, item)
        XCTAssertEqual(b.message, "Move “a.txt” to the Trash?")
        XCTAssertEqual(b.informative, "You can put it back from the Trash in Finder.")
        XCTAssertEqual(b.button, "Move to Trash")
        XCTAssertFalse(b.losesData, "destructive, but it can be put back: the ordinary alert")

        let restart = Action(id: "run", title: "Restart", needsConfirmation: true, confirmationMessage: "Restart this Mac?",
                             confirmationButton: "Restart", isDestructive: true) { _ in .dismiss }
        XCTAssertEqual(PanelController.confirmationText(restart, item).button, "Restart")
        XCTAssertEqual(PanelController.alertStyle(losesData: PanelController.confirmationText(restart, item).losesData), .warning)

        // Only an action that says what it destroys is gone for good gets the critical alert.
        let force = Action(id: "forceQuit", title: "Force Quit", needsConfirmation: true, isDestructive: true, losesData: true) { _ in .dismiss }
        XCTAssertTrue(PanelController.confirmationText(force, item).losesData)
        XCTAssertEqual(PanelController.alertStyle(losesData: true), .critical)
        XCTAssertFalse(Action(id: "x", title: "X") { _ in .dismiss }.losesData, "false unless said")
    }

    @MainActor
    final class ShowCounting: Provider {
        let id: ProviderID = "counting"
        var shows = 0
        func query(_ query: Query, into results: inout [Candidate]) {}
        func launcherDidShow() { shows += 1 }
    }

    func testTheLauncherPassesTheShowCueToTheProviders() throws {
        let counting = ShowCounting()
        let theme = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes.first)
        let rig = Rig(theme: theme, extraProviders: [counting])
        XCTAssertEqual(counting.shows, 0, "building the launcher is not showing it")
        rig.controller.launcherDidShow()
        XCTAssertEqual(counting.shows, 1)
        rig.controller.type("sa")
        rig.controller.reset()
        XCTAssertEqual(counting.shows, 1, "typing and hiding are not shows")
    }

    func testGlyphIconsAreDrawnAndKnowWhetherTheyAreAMask() async throws {
        let icons = IconCache(pixelSize: 56)
        let glyphs: [ItemIcon] = [.glyph("😀"), .glyph("⌘")]
        XCTAssertFalse(icons.isTemplate(.glyph("⌘")), "not known before it is drawn (and nothing is drawn before then either)")
        icons.prewarm(glyphs)
        for _ in 0..<400 where icons.cachedCount < glyphs.count { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(icons.cachedCount, 2)
        XCTAssertNotNil(icons.image(for: .glyph("😀")))
        XCTAssertFalse(icons.isTemplate(.glyph("😀")), "a colour emoji keeps its colours")
        XCTAssertTrue(icons.isTemplate(.glyph("⌘")), "a plain character takes the row's text colour")
        XCTAssertTrue(icons.isTemplate(.symbol("folder")))
        XCTAssertFalse(icons.isTemplate(.none))
        XCTAssertEqual(IconCache.glyphImage("😀", pixels: 56)?.width, 56)
        XCTAssertNil(IconCache.glyphImage("", pixels: 56))
        // Another size is another rendering: what was known about the old one is dropped with it.
        icons.setPixelSize(40)
        XCTAssertFalse(icons.isTemplate(.glyph("⌘")))
    }

    /// SPEC 19's rows are one line: the title's capitals are centred in the row, with or without
    /// the trailing secondary text, and the secondary text sits on the same middle.
    func testTheSingleLineTitleIsCentredInTheRow() throws {
        for theme in ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes {
            let content = LauncherContentView(theme: theme, visibleRows: 3, scale: 2)
            let layout = content.layout
            content.setRows([RowModel(key: "a", title: "HHH", subtitle: "", hint: "", icon: nil),
                             RowModel(key: "b", title: "HHH", subtitle: "HHH", hint: "", icon: nil)],
                            selectedSlot: nil, indicator: nil)
            let bitmap = Bitmap(try XCTUnwrap(content.renderImage()))
            let rowTop = (CGFloat(theme.window.paddingV) + content.searchHeight + CGFloat(theme.search.spacing)) * 2
            let rowHeight = layout.height * 2
            let textX = (CGFloat(theme.window.paddingH) + layout.title.minX) * 2
            let background = bitmap.pixel(Int(textX) + 300, Int(rowTop + rowHeight / 2))
            for slot in 0..<2 {
                let top = rowTop + CGFloat(slot) * rowHeight
                let ink = bitmap.ink(in: CGRect(x: textX, y: top + 2, width: 120, height: rowHeight - 4), background: background)
                XCTAssertGreaterThan(ink.count, 30, theme.name)
                // Capitals only: as much room above them as below, within a device pixel or two.
                let above = ink.box.minY - top, below = top + rowHeight - ink.box.maxY
                XCTAssertEqual(above, below, accuracy: 3, "\(theme.name): the title is not centred (\(above) above, \(below) below)")
            }
            // The secondary text of the second row: right-aligned at the row's trailing inset, same middle.
            let right = (CGFloat(theme.window.paddingH) + layout.trailingEdge) * 2
            let sec = bitmap.ink(in: CGRect(x: right - 200, y: rowTop + rowHeight + 2, width: 200 + 4, height: rowHeight - 4),
                                 background: background)
            XCTAssertGreaterThan(sec.count, 20, theme.name)
            XCTAssertEqual(sec.box.maxX, right, accuracy: 3, "\(theme.name): the secondary text ends at the trailing inset")
            let above = sec.box.minY - (rowTop + rowHeight), below = rowTop + 2 * rowHeight - sec.box.maxY
            XCTAssertEqual(above, below, accuracy: 3, "\(theme.name): the secondary text is not centred")
        }
    }
}
