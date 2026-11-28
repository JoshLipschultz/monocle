import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

// REVIEW (correctness lens): adversarial tests added by an independent reviewer.
// Same rules as the rest of this target: the controller and its content view are
// driven directly, nothing is put on screen, no hotkey, no pasteboard, no launch.
// The defects these tests documented with XCTExpectFailure are fixed; each is now asserted outright.

@MainActor
final class ReviewCorrectnessUITests: XCTestCase {
    /// A provider reports an index change (FSEvents: an app was installed, a file was saved)
    /// while the user has arrowed down. The row under the selection must not change.
    func testAnIndexChangeDoesNotMoveTheSelection() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        c.onRequestHide = {}
        c.type("sa")
        for _ in 0..<4 { c.handle(.down) }
        let chosen = c.selectedItem
        XCTAssertEqual(c.state.results.selected, 4)
        c.indexChanged()   // an index change with no provider named; the fixture index is in fact unchanged
        XCTAssertEqual(c.selectedItem, chosen)
        XCTAssertEqual(c.state.results.selected, 4)
        c.handle(.returnKey)
        XCTAssertEqual(rig.host.effects.last, .open(chosen!.payload.fileURL!))
    }

    /// The same, scrolled: the window jumps back to the top as well.
    func testAnIndexChangeDoesNotScrollTheListBack() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        c.type("s")
        for _ in 0..<14 { c.handle(.down) }
        XCTAssertGreaterThan(c.state.results.top, 0)
        let top = c.state.results.top
        c.indexChanged()
        XCTAssertEqual(c.state.results.top, top)
        XCTAssertEqual(c.state.results.selected, 14)
        c.indexChanged("sample")   // as AppDelegate calls it, naming the provider
        XCTAssertEqual(c.state.results.top, top)
    }

    /// Copy Path keeps the panel open "back to the results". The selection the action was run on is lost.
    func testAKeepOpenActionReturnsToTheSameRow() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        c.onRequestHide = {}
        c.type("sa")
        for _ in 0..<5 { c.handle(.down) }
        let chosen = c.selectedItem
        c.handle(.tab)
        c.handle(.commandDigit(3))   // Copy Path: .keepOpen
        XCTAssertEqual(rig.host.effects, [.copy(chosen!.payload.fileURL!.path)])
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.selectedItem, chosen)
        XCTAssertEqual(c.state.results.selected, 5)
    }

    /// Return on a keepOpen action happens inside a real key-down (keyOrigin is set), and run()
    /// re-types the query: that is recorded as a "key" sample although no character was typed.
    func testRunningAnActionIsNotRecordedAsAKeystroke() {
        let recorder = LatencyRecorder()
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        c.recorder = recorder
        c.onRequestHide = {}
        c.type("sa")
        c.handle(.tab)
        XCTAssertTrue(recorder.allSamples.isEmpty)
        let now = CACurrentMediaTime()
        c.keyOrigin = (now - 0.001, now)          // what the panel sets around the Return key-down
        c.handle(.down)
        c.handle(.down)
        c.handle(.returnKey)                      // Copy Path
        c.keyOrigin = nil
        XCTAssertEqual(rig.host.effects, [.copy("/fixture/Safari.app")])
        XCTAssertEqual(recorder.samples["key"]?.count ?? 0, 0, "an action's own re-query is not a keystroke")
    }

    /// With a cold icon cache every visible row asks for its icon separately, and each icon that
    /// lands triggers its own full redraw and transaction flush on the main thread.
    func testIconsForOneKeystrokeLandInOneRedraw() async {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        var updates = 0
        let previous = rig.icons.onUpdate
        rig.icons.onUpdate = { updates += 1; previous?() }
        c.type("sa")
        // Nine rows and the header's larger icon of the selected row (SPEC 19).
        XCTAssertEqual(rig.icons.pendingCount, 10, "one request per visible row and the header, nothing rendered on the keystroke")
        for _ in 0..<400 where rig.icons.pendingCount > 0 { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(rig.icons.cachedCount, 10)
        print("REVIEW icons: \(updates) separate redraws for the 9 icons of one keystroke")
        for _ in 0..<100 where updates == 0 { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(updates, 1, "the nine icons of one keystroke are one request and one redraw")
    }

    /// Late results arriving while the action list is open must not disturb the item the list is for.
    func testLateResultsWhileTheActionListIsOpenKeepTheActionTarget() async {
        let late = LateProvider()
        let rig = Rig(theme: .fallback, extraProviders: [late])
        let c = rig.controller
        c.onRequestHide = {}
        c.type("sa")
        c.handle(.down)
        c.handle(.down)
        let chosen = c.selectedItem!
        c.handle(.tab)
        let merged = expectation(description: "merged")
        let previous = c.pipeline.onAsyncUpdate
        c.pipeline.onAsyncUpdate = { rows in previous?(rows); merged.fulfill() }
        late.continuations["sa"]!.yield([Candidate(item: Item(id: ItemID(provider: "late", key: "x"), kind: .file, title: "sa-late"),
                                                   score: 9999)])
        await fulfillment(of: [merged], timeout: 5)
        XCTAssertEqual(c.mode, .actions)
        XCTAssertEqual(c.content.list.shownRowCount, 3, "the action list is still what is on screen")
        c.handle(.returnKey)
        XCTAssertEqual(rig.host.effects, [.open(chosen.payload.fileURL!)])
        c.pipeline.cancelStreams()
    }

    /// The result list shrinking under the selection (late results cannot shrink it, but a
    /// re-query can): selection and Command-digit stay on real rows.
    func testShrinkingResultsUnderTheSelection() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        c.onRequestHide = {}
        c.type("s")
        c.handle(.end)
        XCTAssertEqual(c.state.results.selected, c.results.count - 1)
        c.type("slack")
        XCTAssertEqual(c.results.count, 1)
        XCTAssertEqual(c.state.results.selected, 0)
        XCTAssertEqual(c.state.results.top, 0)
        c.handle(.commandDigit(2))
        XCTAssertTrue(rig.host.effects.isEmpty, "Command-2 with one row does nothing")
        c.handle(.commandDigit(1))
        XCTAssertEqual(rig.host.effects.count, 1)
    }

    /// Placeholder and typed text in every theme: same ink box, and clear of the search box edges.
    func testPlaceholderAndTypedTextShareABaselineInsideTheBox() throws {
        for theme in ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes {
            let rig = Rig(theme: theme)
            let c = rig.controller
            let scale: CGFloat = 2
            c.content.placeholderText = "Hxgjpqy"
            let placeholder = Bitmap(try XCTUnwrap(c.content.renderImage()))
            c.type("zzzzqq")                                // no rows: the same picture size
            c.content.field.stringValue = "Hxgjpqy"
            c.content.textDidChange()
            let typed = Bitmap(try XCTUnwrap(c.content.renderImage()))
            let box = c.content.searchBoxFrame
            let area = CGRect(x: box.minX * scale, y: box.minY * scale, width: box.width * scale, height: box.height * scale)
            let bg = ThemeColor.resolve(theme.search.background, appearance: theme.nsAppearance)!.over(theme.resolvedWindowBackground)
            let a = placeholder.ink(in: area, background: bg, threshold: 0.12), b = typed.ink(in: area, background: bg, threshold: 0.12)
            XCTAssertGreaterThan(a.count, 200, theme.name)
            XCTAssertEqual(a.box.minY, b.box.minY, accuracy: 1, "\(theme.name): top of ink, placeholder vs typed")
            XCTAssertEqual(a.box.maxY, b.box.maxY, accuracy: 1, "\(theme.name): bottom of ink, placeholder vs typed")
            let above = a.box.minY - area.minY, below = area.maxY - a.box.maxY
            print(String(format: "REVIEW search text %@: %.1f pt above the ink, %.1f pt below (box %.0f pt)",
                         theme.name, above / scale, below / scale, box.height))
            XCTAssertGreaterThanOrEqual(above, 2 * scale, "\(theme.name): ascenders touch the top of the box")
            XCTAssertGreaterThanOrEqual(below, 2 * scale, "\(theme.name): descenders touch the bottom of the box")
            XCTAssertLessThan(abs(above - below), 8 * scale, "\(theme.name): text is far from centred in the box")
        }
    }

    /// Every contrast pair of the six themes as computed on this Mac, printed for the review.
    func testPrintContrastOfEveryTheme() {
        for theme in ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes {
            for pair in theme.contrastReport() {
                print(String(format: "REVIEW contrast %@ | %@ | %.2f (needs %.1f)%@%@", theme.name, pair.pair, pair.ratio, pair.required,
                             pair.dependsOnSystemColours ? " [system colours]" : "", pair.passes ? "" : "  BELOW"))
            }
            // Pairs the report leaves out: the position indicator and the icon placeholder against the window.
            let window = theme.resolvedWindowBackground
            for (label, token) in [("indicator / window", theme.list.indicatorColor), ("icon placeholder / window", theme.row.iconPlaceholder),
                                   ("window border / window", theme.window.borderColor)] {
                if let c = ThemeColor.resolve(token, appearance: theme.nsAppearance) {
                    print(String(format: "REVIEW contrast %@ | %@ | %.2f (not in the report)", theme.name, label,
                                 RGBA.contrast(c.over(window), window)))
                }
            }
        }
    }

    /// The indicator thumb is drawn inside the row area, on top of the selected row's fill.
    func testTheIndicatorDoesNotOverlapTheSelectedRowFill() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        c.type("s")
        let list = c.content.list
        XCTAssertTrue(list.isIndicatorVisible)
        XCTAssertGreaterThanOrEqual(list.indicatorFrame.minX, list.bounds.width, "the thumb is in the window's padding, not on the rows")
        let padding = CGFloat(Theme.fallback.window.paddingH)
        XCTAssertLessThanOrEqual(list.indicatorFrame.maxX, list.bounds.width + padding - CGFloat(Theme.fallback.window.borderWidth),
                                 "and inside the window's border")
    }
}
