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

    /// A row without a second line has its title in the middle of the row, between the two
    /// baselines a two-line row uses.
    func testATitleWithoutASubtitleIsCentredInTheRow() throws {
        for theme in ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes {
            let content = LauncherContentView(theme: theme, visibleRows: 3, scale: 2)
            let layout = content.layout
            XCTAssertGreaterThan(layout.soloTitleBaseline, layout.titleBaseline, theme.name)
            XCTAssertLessThan(layout.soloTitleBaseline, layout.subtitleBaseline, theme.name)

            content.setRows([RowModel(key: "a", title: "Hxg", subtitle: "", hint: "", icon: nil),
                             RowModel(key: "b", title: "Hxg", subtitle: "Second line", hint: "", icon: nil)],
                            selectedSlot: nil, indicator: nil)
            let bitmap = Bitmap(try XCTUnwrap(content.renderImage()))
            let rowTop = (CGFloat(theme.window.paddingV) + content.searchHeight + CGFloat(theme.search.spacing)) * 2
            let rowHeight = layout.height * 2
            let textX = (CGFloat(theme.window.paddingH) + layout.title.minX) * 2
            let background = bitmap.pixel(Int(textX) + 300, Int(rowTop + rowHeight / 2))
            let solo = bitmap.ink(in: CGRect(x: textX, y: rowTop, width: 120, height: rowHeight), background: background)
            XCTAssertGreaterThan(solo.count, 30, theme.name)
            // The ink of the lone title is centred: as much room above it as below, within a few pixels
            // (the text has a descender, "g", and a cap height, "H").
            let above = solo.box.minY - rowTop, below = rowTop + rowHeight - solo.box.maxY
            XCTAssertEqual(above, below, accuracy: 8, "\(theme.name): the lone title is not centred (\(above) above, \(below) below)")
        }
    }
}
