import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

@MainActor
final class RowRenderingTests: XCTestCase {
    func context(_ w: CGFloat, _ h: CGFloat, scale: CGFloat) -> CGContext {
        let ctx = CGContext(data: nil, width: Int(w * scale), height: Int(h * scale), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.scaleBy(x: scale, y: scale)
        return ctx
    }

    /// The finding against the prototype: layer text was thinner than AppKit labels. Here a row
    /// layer's title, secondary text and hint are compared with an NSTextFieldCell drawing the same
    /// string in the same font into the same kind of context, its baseline put where the layout
    /// puts the layer's (capitals centred in the row, SPEC 19): the ink must cover the same rows of
    /// pixels and be the same amount (weight).
    func testLayerRowTextMatchesAnAppKitLabelInWeightAndBaseline() throws {
        let scale: CGFloat = 2
        for var theme in ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes {
            theme.list.showsShortcuts = true   // so the hint is drawn
            let style = ThemeStyle(theme)
            let layout = RowLayout(style: style, width: CGFloat(theme.window.width - 2 * theme.window.paddingH), scale: scale)
            // Measured to the right of the icon (the placeholder tile is not text), on the alpha channel.
            let textArea = CGRect(x: (layout.title.minX - 3) * scale, y: 0, width: layout.width * scale, height: layout.height * scale)
            let cases: [(String, ThemeStyle.Text, CGFloat, RowModel)] = [
                ("title", style.title, layout.titleBaseline, RowModel(key: "k", title: "Hxgjp Åbd", subtitle: "", hint: "", icon: nil)),
                ("subtitle", style.subtitle, layout.secondaryBaseline, RowModel(key: "k", title: "", subtitle: "Hxgjp Åbd", hint: "", icon: nil)),
                ("hint", style.shortcut, layout.hintBaseline, RowModel(key: "k", title: "", subtitle: "", hint: "\u{2318}8", icon: nil)),
            ]
            for (label, text, baseline, model) in cases {
                // The layer row.
                let row = RowLayer()
                row.rowStyle = style
                row.rowLayout = layout
                row.contentsScale = scale
                row.frame = CGRect(x: 0, y: 0, width: layout.width, height: layout.height)
                row.model = model
                let a = context(layout.width, layout.height, scale: scale)
                row.draw(in: a)
                let layerInk = Bitmap(try XCTUnwrap(a.makeImage())).alphaInk(in: textArea)

                // The AppKit label: a cell drawn in a control-sized frame whose baseline is the layout's.
                let string = label == "title" ? model.title : label == "subtitle" ? model.subtitle : model.hint
                let cell = NSTextFieldCell(textCell: string)
                cell.alignment = label == "title" ? .left : .right
                cell.isBordered = false
                cell.drawsBackground = false
                cell.font = text.font
                cell.textColor = NSColor(cgColor: text.color)
                cell.lineBreakMode = .byClipping
                let metrics = ThemeStyle.labelMetrics(text.font)
                let rect = CGRect(x: label == "title" ? layout.title.minX - 2 : 0, y: baseline - metrics.baselineFromTop,
                                  width: label == "title" ? layout.title.width : layout.trailingEdge + 2, height: metrics.lineHeight)
                let b = context(layout.width, layout.height, scale: scale)
                b.translateBy(x: 0, y: layout.height)
                b.scaleBy(x: 1, y: -1)
                b.translateBy(x: rect.minX, y: rect.minY)
                let gc = NSGraphicsContext(cgContext: b, flipped: true)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = gc
                cell.draw(withFrame: CGRect(x: 0, y: 0, width: rect.width, height: rect.height), in: NSView())
                NSGraphicsContext.restoreGraphicsState()
                let cellInk = Bitmap(try XCTUnwrap(b.makeImage())).alphaInk(in: textArea)

                let name = "\(theme.name) \(label)"
                XCTAssertGreaterThan(layerInk.count, label == "hint" ? 40 : 100, name)
                XCTAssertEqual(layerInk.box.minY, cellInk.box.minY, accuracy: 1, "\(name): top of the ink (ascender line)")
                XCTAssertEqual(layerInk.box.maxY, cellInk.box.maxY, accuracy: 1, "\(name): bottom of the ink (baseline and descenders)")
                // Weight: the same amount of ink, within 2% (a cell's baseline may sit half a pixel off).
                XCTAssertEqual(layerInk.sum, cellInk.sum, accuracy: cellInk.sum * 0.02, "\(name): ink coverage")
                // Text stays inside its row.
                XCTAssertGreaterThanOrEqual(layerInk.box.minY, 0)
                XCTAssertLessThanOrEqual(layerInk.box.maxY, layout.height * scale)
            }
        }
    }

    func testRowLayoutFollowsTheMockupMetrics() {
        for theme in ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes {
            for scale in [1.0, 2.0] as [CGFloat] {
                let style = ThemeStyle(theme)
                let l = RowLayout(style: style, width: CGFloat(theme.window.width - 2 * theme.window.paddingH), scale: scale)
                let x0 = CGFloat(theme.window.paddingH)
                // README "Rows": 44 tall, a 32 pt icon at x = 16, the title at x = 56, 12 pt trailing inset.
                XCTAssertEqual(l.height, 44, theme.name)
                XCTAssertEqual(l.icon.size, CGSize(width: 32, height: 32), theme.name)
                XCTAssertEqual(x0 + l.icon.minX, 16, theme.name)
                XCTAssertEqual(l.icon.midY, 22, theme.name)
                XCTAssertEqual(x0 + l.title.minX, 56, theme.name)
                XCTAssertEqual(l.trailingEdge, l.width - 12, theme.name)
                // Separators from x = 56 to W − 20.
                XCTAssertEqual(x0 + l.separatorStart, 56, theme.name)
                XCTAssertEqual(x0 + l.separatorEnd, CGFloat(theme.window.width) - 20, theme.name)
                XCTAssertLessThan(l.hint.maxX, l.width - CGFloat(theme.list.indicatorWidth) - 2, "\(theme.name): the hint clears the indicator")
                for b in [l.titleBaseline, l.secondaryBaseline, l.hintBaseline] {
                    XCTAssertEqual(b * scale, (b * scale).rounded(), accuracy: 0.0001, "\(theme.name): baseline on a device pixel")
                    XCTAssertGreaterThan(b, l.height / 2, theme.name)
                    XCTAssertLessThan(b, l.height * 0.75, theme.name)
                }
            }
        }
    }

    func testOnlyVisibleRowsAreDrawnHoweverManyResultsThereAre() async {
        let rig = Rig(theme: .fallback)
        await rig.warmIcons(self)
        let c = rig.controller
        let list = c.content.list
        c.type("s")
        list.flushDisplay()
        XCTAssertGreaterThan(c.results.count, 20, "the fixture should give far more results than rows")
        let afterFirst = list.drawCount
        XCTAssertLessThanOrEqual(afterFirst, 9, "a query draws at most the visible rows")

        c.type("sa")
        list.flushDisplay()
        XCTAssertLessThanOrEqual(list.drawCount - afterFirst, 9)

        // Moving the selection inside the window redraws two rows.
        var before = list.drawCount
        c.handle(.down)
        list.flushDisplay()
        XCTAssertEqual(list.drawCount - before, 2)

        // Scrolling by a row redraws the window, never more.
        c.handle(.end)
        list.flushDisplay()
        before = list.drawCount
        c.handle(.up)
        c.handle(.up)
        c.handle(.up)
        list.flushDisplay()
        XCTAssertLessThanOrEqual(list.drawCount - before, 9)

        // The same rows again: nothing is redrawn.
        before = list.drawCount
        c.scroll(byRows: 0)
        list.flushDisplay()
        XCTAssertEqual(list.drawCount, before)
        XCTAssertEqual(list.visibleRows, 9)
        XCTAssertEqual(list.shownRowCount, 9)
    }

    func testScrollAccumulatorTurnsDeltasIntoRows() {
        var a = ScrollAccumulator()
        // A classic wheel: one event, at least one row; positive delta = towards earlier results.
        XCTAssertEqual(a.rows(deltaY: -1, precise: false, rowHeight: 50), 1)
        XCTAssertEqual(a.rows(deltaY: 3, precise: false, rowHeight: 50), -3)
        XCTAssertEqual(a.rows(deltaY: 0.1, precise: false, rowHeight: 50), -1)
        // A trackpad: pixels add up to rows.
        XCTAssertEqual(a.rows(deltaY: -20, precise: true, rowHeight: 50), 0)
        XCTAssertEqual(a.rows(deltaY: -20, precise: true, rowHeight: 50), 0)
        XCTAssertEqual(a.rows(deltaY: -20, precise: true, rowHeight: 50), 1)
        XCTAssertEqual(a.rows(deltaY: -140, precise: true, rowHeight: 50), 3)
        // Turning round drops the remainder.
        XCTAssertEqual(a.rows(deltaY: 49, precise: true, rowHeight: 50), 0)
        XCTAssertEqual(a.rows(deltaY: 2, precise: true, rowHeight: 50), -1)
        // The gesture ending drops it too.
        XCTAssertEqual(a.rows(deltaY: -30, precise: true, rowHeight: 50, ended: true), 0)
        XCTAssertEqual(a.rows(deltaY: -30, precise: true, rowHeight: 50), 0)
        XCTAssertEqual(a.rows(deltaY: 0, precise: true, rowHeight: 50), 0)
        XCTAssertEqual(a.rows(deltaY: -30, precise: true, rowHeight: 0), 0)
    }

    func testIndicatorOnlyWhenThereIsMoreThanFits() async {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        let list = c.content.list
        XCTAssertFalse(list.isIndicatorVisible)
        c.type("slack")
        XCTAssertEqual(c.results.count, 1)
        XCTAssertFalse(list.isIndicatorVisible, "everything fits: no indicator")
        c.type("s")
        XCTAssertTrue(list.isIndicatorVisible)
        let top = list.indicatorFrame
        XCTAssertLessThanOrEqual(top.width, 4, "slim")
        XCTAssertLessThan(top.height, list.bounds.height * 0.6)
        XCTAssertEqual(top.maxY, list.bounds.height - 4, accuracy: 0.5, "starts at the top of the track")
        c.handle(.end)
        let bottom = list.indicatorFrame
        XCTAssertEqual(bottom.minY, 4, accuracy: 0.5, "ends at the bottom of the track")
        XCTAssertEqual(bottom.height, top.height)
        c.type("zzzz")
        XCTAssertFalse(list.isIndicatorVisible)
    }
}
