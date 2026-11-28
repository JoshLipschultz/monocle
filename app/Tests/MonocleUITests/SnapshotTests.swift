import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// One set of pictures per theme, rendered in-process into bitmaps. Nothing is
/// put on screen: no window, no panel, no application object.
@MainActor
final class SnapshotTests: XCTestCase {
    func themes() -> [Theme] { ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes }

    func testSnapshotsForEveryTheme() async throws {
        let all = themes()
        XCTAssertEqual(all.count, 6)
        for theme in all {
            let rig = Rig(theme: theme)
            await rig.warmIcons(self)
            let c = rig.controller
            let scale: CGFloat = 2

            // 1. Empty query: the placeholder, no rows.
            let empty = try XCTUnwrap(c.content.renderImage())
            try writeSnapshot(empty, "\(theme.slug)-1-empty.png")
            XCTAssertEqual(CGFloat(empty.width), CGFloat(theme.window.width) * scale)
            XCTAssertEqual(c.content.list.shownRowCount, 0)

            // 2. A query with results and a selected row (the third).
            c.type("sa")
            c.handle(.down)
            c.handle(.down)
            let results = try XCTUnwrap(c.content.renderImage())
            try writeSnapshot(results, "\(theme.slug)-2-results.png")
            XCTAssertEqual(c.content.list.shownRowCount, 9)
            XCTAssertTrue(c.content.list.isIndicatorVisible, "more results than rows: the indicator shows")
            XCTAssertEqual(CGFloat(results.height), c.content.preferredHeight(rows: 9) * scale)

            // 3. Scrolled: selection moved well past the first window.
            for _ in 0..<11 { c.handle(.down) }
            let scrolled = try XCTUnwrap(c.content.renderImage())
            try writeSnapshot(scrolled, "\(theme.slug)-3-scrolled.png")
            XCTAssertGreaterThan(c.state.results.top, 0)
            XCTAssertEqual(scrolled.height, results.height, "scrolling does not change the panel height")

            // 4. The action list for the selected item (Tab).
            c.handle(.tab)
            let actions = try XCTUnwrap(c.content.renderImage())
            try writeSnapshot(actions, "\(theme.slug)-4-actions.png")
            XCTAssertEqual(c.mode, .actions)

            // 5. No matches, and 6. rows before their icons are ready.
            c.handle(.escape)
            c.type("zzzzqq")
            let noMatch = try XCTUnwrap(c.content.renderImage())
            try writeSnapshot(noMatch, "\(theme.slug)-5-nomatch.png")
            // One line that says so, in place of a bare field: drawn, not selectable.
            XCTAssertTrue(c.results.isEmpty)
            XCTAssertTrue(c.showsNoResults)
            XCTAssertEqual(c.content.list.shownRowCount, 1)
            XCTAssertNil(c.selectedItem)
            XCTAssertGreaterThan(noMatch.height, empty.height, "\(theme.name): the line is there")
            XCTAssertLessThan(noMatch.height, results.height)

            assertThemeLooksRight(theme: theme, empty: Bitmap(empty), results: Bitmap(results), scrolled: Bitmap(scrolled),
                                  content: c.content, scale: scale)
        }
        // Rows before their icons are ready show the theme's placeholder tile.
        let cold = Rig(theme: all[0])
        cold.controller.type("sa")
        try writeSnapshot(try XCTUnwrap(cold.controller.content.renderImage()), "\(all[0].slug)-6-icons-pending.png")

        // A name and a path too long for the row: the title is cut at the end, the path in the middle
        // (so the folder and the file name both stay), and neither runs into the shortcut hint.
        let long = Rig(theme: all[1])
        await long.warmIcons(self)
        long.controller.type("a very long")
        XCTAssertEqual(long.controller.results.count, 1)
        let image = try XCTUnwrap(long.controller.content.renderImage())
        try writeSnapshot(image, "\(all[1].slug)-7-truncation.png")
        let theme = all[1], content = long.controller.content, layout = content.layout, bitmap = Bitmap(image)
        let rowTop = (CGFloat(theme.window.paddingV) + content.searchHeight + CGFloat(theme.search.spacing)) * 2
        let rowX = CGFloat(theme.window.paddingH) * 2
        // Nothing is drawn between the end of the text column and the hint.
        let gap = CGRect(x: rowX + (layout.title.maxX + 2) * 2, y: rowTop, width: (layout.hint.minX - layout.title.maxX - 4) * 2,
                         height: CGFloat(theme.row.height) * 2)
        let selected = ThemeColor.resolve(theme.row.selectedBackground, appearance: theme.nsAppearance)!
        XCTAssertEqual(bitmap.ink(in: gap, background: selected, threshold: 0.15).count, 0, "text ran into the gap before the hint")
        // And the text column is used right up to its end (the ellipsis).
        let tail = CGRect(x: rowX + (layout.title.maxX - 40) * 2, y: rowTop, width: 80, height: CGFloat(theme.row.height) * 2)
        XCTAssertGreaterThan(bitmap.ink(in: tail, background: selected, threshold: 0.3).count, 20)
    }

    /// Pixel checks on the rendered pictures: backgrounds are the theme's colours,
    /// the selected row is where it should be and is filled, the indicator moved.
    func assertThemeLooksRight(theme: Theme, empty: Bitmap, results: Bitmap, scrolled: Bitmap,
                               content: LauncherContentView, scale: CGFloat) {
        let look = theme.nsAppearance
        func colour(_ token: String) -> RGBA { ThemeColor.resolve(token, appearance: look)! }
        let window = theme.resolvedWindowBackground
        let searchBG = colour(theme.search.background).over(window)
        let selected = colour(theme.row.selectedBackground).over(window)
        func close(_ a: RGBA, _ b: RGBA, _ tol: Double = 0.02) -> Bool {
            abs(a.r - b.r) < tol && abs(a.g - b.g) < tol && abs(a.b - b.b) < tol
        }
        let w = theme.window
        // Window background between the search box and the first row.
        let gapY = Int((CGFloat(w.paddingV) + content.searchHeight + CGFloat(theme.search.spacing) / 2) * scale)
        XCTAssertTrue(close(results.pixel(results.width / 2, gapY), window), "\(theme.name): window background")
        // Search box background at its right end (no text there).
        let boxY = Int((CGFloat(w.paddingV) + content.searchHeight / 2) * scale)
        let boxX = Int((CGFloat(w.width) - CGFloat(w.paddingH) - CGFloat(theme.search.paddingH) / 2) * scale)
        XCTAssertTrue(close(results.pixel(boxX, boxY), searchBG), "\(theme.name): search box background")
        // Corners are clipped (transparent).
        XCTAssertEqual(results.pixel(0, 0).a, 0, accuracy: 0.01)
        XCTAssertEqual(results.pixel(results.width - 1, results.height - 1).a, 0, accuracy: 0.01)

        // Row geometry: the third row is selected in `results`.
        let listTop = CGFloat(w.paddingV) + content.searchHeight + CGFloat(theme.search.spacing)
        let rowH = CGFloat(theme.row.height)
        func rowPoint(_ slot: Int, in bitmap: Bitmap) -> RGBA {
            // Between the title text and the shortcut hint, near the top of the row: fill only.
            let x = Int((CGFloat(w.paddingH) + CGFloat(w.width - 2 * w.paddingH) * 0.75) * scale)
            let y = Int((listTop + CGFloat(slot) * rowH + 3) * scale)
            return bitmap.pixel(x, y)
        }
        XCTAssertTrue(close(rowPoint(2, in: results), selected), "\(theme.name): the selected row is filled with the selection colour")
        XCTAssertTrue(close(rowPoint(0, in: results), window), "\(theme.name): unselected rows have no fill")
        XCTAssertTrue(close(rowPoint(3, in: results), window))
        XCTAssertGreaterThan(RGBA.contrast(selected, window), 1.5, "\(theme.name): the selection fill is visible against the window")

        // The typed text is drawn in the search box.
        let field = content.field.frame
        let fieldRect = CGRect(x: field.minX * scale, y: field.minY * scale, width: 200 * scale, height: field.height * scale)
        XCTAssertGreaterThan(results.ink(in: fieldRect, background: searchBG).count, 50, "\(theme.name): typed text")
        XCTAssertGreaterThan(empty.ink(in: fieldRect, background: searchBG, threshold: 0.15).count, 50, "\(theme.name): placeholder")

        // The indicator sits in the right gutter and moves down when scrolled.
        let gutter = CGRect(x: (CGFloat(w.width - w.paddingH) - 6) * scale, y: listTop * scale, width: 5 * scale,
                            height: 9 * rowH * scale)
        func indicatorBox(_ b: Bitmap) -> CGRect {
            // Sample the gutter column where no row fill is: compare against the row's own background per pixel.
            var minY = Int.max, maxY = -1
            let x = Int(gutter.midX)
            for y in Int(gutter.minY)..<Int(gutter.maxY) {
                let p = b.pixel(x, y), ref = b.pixel(x - Int(8 * scale), y)
                if max(abs(p.r - ref.r), abs(p.g - ref.g), abs(p.b - ref.b)) > 0.06 { minY = min(minY, y); maxY = max(maxY, y) }
            }
            return maxY < 0 ? .null : CGRect(x: CGFloat(x), y: CGFloat(minY), width: 1, height: CGFloat(maxY - minY + 1))
        }
        let before = indicatorBox(results), after = indicatorBox(scrolled)
        XCTAssertFalse(before.isNull, "\(theme.name): indicator not found in the results picture")
        XCTAssertFalse(after.isNull, "\(theme.name): indicator not found in the scrolled picture")
        if !before.isNull && !after.isNull {
            XCTAssertGreaterThan(after.minY, before.minY, "\(theme.name): the indicator moved down")
            XCTAssertLessThan(before.height, 9 * rowH * scale * 0.6, "\(theme.name): the thumb is a fraction of the track")
        }
    }

    /// The placeholder and typed text share a baseline and neither is clipped, in every theme
    /// (Claude Light's Georgia is the one that used to ride high).
    func testPlaceholderSharesTheTypedTextBaselineAndIsNotClipped() throws {
        for theme in themes() {
            let rig = Rig(theme: theme)
            let c = rig.controller
            let scale: CGFloat = 2
            let look = theme.nsAppearance
            let searchBG = ThemeColor.resolve(theme.search.background, appearance: look)!.over(theme.resolvedWindowBackground)
            let box = c.content.searchBoxFrame
            let boxRect = CGRect(x: box.minX * scale, y: box.minY * scale, width: box.width * scale, height: box.height * scale)

            // Same string as placeholder and as typed text: descenders and tall letters included.
            let probe = "Search fjord gypsy Ålbh"
            c.content.placeholderText = probe
            let asPlaceholder = Bitmap(try XCTUnwrap(c.content.renderImage()))
            c.content.text = probe
            XCTAssertTrue(c.content.placeholderLabel.isHidden)
            let asTyped = Bitmap(try XCTUnwrap(c.content.renderImage()))

            let p = asPlaceholder.ink(in: boxRect, background: searchBG, threshold: 0.12)
            let t = asTyped.ink(in: boxRect, background: searchBG, threshold: 0.12)
            XCTAssertGreaterThan(p.count, 400, "\(theme.name): placeholder not drawn")
            XCTAssertGreaterThan(t.count, 400, "\(theme.name): typed text not drawn")
            XCTAssertEqual(p.box.minY, t.box.minY, accuracy: 1, "\(theme.name): placeholder top differs from typed text")
            XCTAssertEqual(p.box.maxY, t.box.maxY, accuracy: 1, "\(theme.name): placeholder baseline differs from typed text")
            XCTAssertEqual(p.box.minX, t.box.minX, accuracy: 1, "\(theme.name): placeholder starts elsewhere")
            // Not clipped: ink stays inside the search box with room to spare on every side.
            for (label, b) in [("placeholder", p.box), ("typed", t.box)] {
                XCTAssertGreaterThan(b.minY, boxRect.minY + 2, "\(theme.name): \(label) touches the top of the search box")
                XCTAssertLessThan(b.maxY, boxRect.maxY - 2, "\(theme.name): \(label) touches the bottom of the search box")
            }
            // And inside the field's own frame, which is what would clip it on screen.
            let f = c.content.field.frame
            // One device pixel of slack: the ring of a capital A-ring in Menlo reaches half a point above the line box.
            XCTAssertGreaterThanOrEqual(p.box.minY, f.minY * scale - 1, "\(theme.name): placeholder above the field frame")
            XCTAssertLessThanOrEqual(p.box.maxY, f.maxY * scale, "\(theme.name): placeholder below the field frame")
        }
    }
}
