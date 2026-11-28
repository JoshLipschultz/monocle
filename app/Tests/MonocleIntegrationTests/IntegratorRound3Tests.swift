import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleAI
@testable import MonocleLearning
@testable import MonocleRunningApps
@testable import MonocleUI
@testable import MonocleWebSearch

/// What the integrator changed for the round-3 review, checked with every module registered over
/// the harness's fakes (a made-up home folder, made-up applications, a recording host).
@MainActor
final class IntegratorRound3Tests: XCTestCase {
    private var h: AppHarness!

    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil }

    private func summary(_ rows: [Candidate]) -> String {
        rows.prefix(6).map { "\($0.item.title) <\($0.item.kind.rawValue)>" }.joined(separator: ", ")
    }

    private func pick(_ title: String, for text: String, file: StaticString = #filePath, line: UInt = #line) {
        let rows = h.rows(text)
        guard let i = rows.firstIndex(where: { $0.item.title == title }) else {
            return XCTFail("no row \(title) for \"\(text)\": \(summary(rows))", file: file, line: line)
        }
        h.pipeline.recordPick(item: rows[i].item, position: i, actionID: .open, queryText: text, date: h.clock.now())
    }

    private func launcher() -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.confirm = { _, _ in true }
        return c
    }

    // MARK: Return that asks first

    /// The launcher draws "…" after a row whose Return asks first, and asks only the kinds that
    /// can (`kindsWhoseDefaultMayAsk`), so as not to build every row's action list per key. Every
    /// other kind's default action must therefore never ask.
    func testOnlyTheCommandKindsHaveADefaultThatAsks() {
        var texts = (UInt8(ascii: "a")...UInt8(ascii: "z")).map { String(UnicodeScalar($0)) }
        texts += ["sa", "re", "sh", "lo", "em", "ej", "cl", "qu", "quit", "quit ", "running ", "switch ", "clip", "clip ",
                  "w cats", "2+2", "100 usd in eur", ":smile", "emoji smile", "bluetooth", "ask why is the sky blue?",
                  "~/Documents/", "budget", "restart", "empty", "eject", "log out", "relaunch", "dark", "hidden"]
        var asking: Set<String> = []
        for text in texts {
            for row in h.rows(text) {
                guard let action = h.actions(for: row.item, query: text).first, action.needsConfirmation else { continue }
                asking.insert(row.item.title)
                XCTAssertTrue(LauncherController.kindsWhoseDefaultMayAsk.contains(row.item.kind),
                              "\"\(text)\": Return on \(row.item.title) <\(row.item.kind.rawValue)> asks, but its row is drawn without “…”")
            }
        }
        XCTAssertTrue(asking.isSuperset(of: ["Restart", "Shut Down", "Log Out", "Empty Trash", "Quit All Other Apps"]), "\(asking)")
    }

    func testRowsThatAskFirstAreDrawnWithAnEllipsisAndNoticesHaveNoShortcut() throws {
        let c = launcher()
        c.type("restart")
        let restart = try XCTUnwrap(c.content.list.shownRows.first)
        XCTAssertEqual(restart.title, "Restart…")
        XCTAssertEqual(c.results.first?.item.title, "Restart", "the item and so the alert keep their own words")
        XCTAssertEqual(h.actions(for: try XCTUnwrap(c.results.first).item, query: "restart").first?.title, "Restart")
        c.type("lock")
        XCTAssertFalse(c.content.list.shownRows.contains { $0.title.hasSuffix("…") && $0.title.hasPrefix("Lock") },
                       "Lock Screen runs at once: \(c.content.list.shownRows.map(\.title))")
        // In the Tab list an action that asks is drawn the same way.
        c.type("budget 2026")
        XCTAssertEqual(c.results.first?.item.kind, .file)
        c.handle(.tab)
        XCTAssertTrue(c.content.list.shownRows.contains { $0.title == "Open" })
        c.type("move to trash")
        XCTAssertEqual(c.content.list.shownRows.first?.title, "Move to Trash…", "\(c.content.list.shownRows.map(\.title))")
        // A notice is one line to read, with no Command-digit beside it.
        h.actionHost.trashSucceeds = false
        c.handle(.returnKey)
        let notice = try XCTUnwrap(c.content.list.shownRows.first)
        XCTAssertTrue(notice.title.contains("could not be moved to the Trash"), notice.title)
        XCTAssertEqual(notice.hint, "")
    }

    func testTheActionListOfARowNamedByTheTextIsHeadedActions() throws {
        let search = try XCTUnwrap(h.rows("w cats").first { $0.item.kind == .webSearch }).item
        XCTAssertEqual(LauncherController.actionsTitle(for: search), "Actions")
        let app = try XCTUnwrap(h.top("safari"))
        XCTAssertEqual(LauncherController.actionsTitle(for: app), "Actions for Safari")
    }

    // MARK: Word keywords and learning

    /// "quit " is not exclusive any more. A pick under it with nothing after the keyword is
    /// usage only: Safari picked twice under "quit " is not pinned to row 0 of "quit " (where
    /// Return quits), nor of the plain word.
    func testAPickUnderABareWordKeywordIsNotLearnedForIt() throws {
        pick("Safari", for: "quit ")
        pick("Safari", for: "quit ")
        XCTAssertNotEqual(h.rows("quit ").first?.pin, PinLevel.learned, summary(h.rows("quit ")))
        XCTAssertNotEqual(h.rows("quit").first?.pin, PinLevel.learned, summary(h.rows("quit")))
        let page = try XCTUnwrap(h.registrar.settingsPanes.first { $0.id == "Learning" })
        XCTAssertFalse(page.fields().contains { $0.label.hasPrefix("quit → ") }, "\(page.fields().map(\.label))")
        // With text after it, a pick is learned as usual.
        pick("Slack", for: "quit sl")
        pick("Slack", for: "quit sl")
        XCTAssertEqual(h.rows("quit sl").first?.pin, PinLevel.learned)
    }

    /// Forget Learned Pick is offered only on a row the memory lifts: a command picked under "sl"
    /// gains nothing on "s" (`neighbourBoostedKinds`), so nothing is there to forget.
    func testForgetIsNotOfferedWhereNothingLiftsTheRow() throws {
        pick("Sleep", for: "sl")
        let sleep = try XCTUnwrap(h.rows("sl").first { $0.item.title == "Sleep" }).item
        XCTAssertTrue(h.actions(for: sleep, query: "sl").contains { $0.id == .forget })
        XCTAssertFalse(h.actions(for: sleep, query: "s").contains { $0.id == .forget })
    }

    func testFallbackSearchesAndAskRowsAreNotLearned() throws {
        pick("Search Google for “cats”", for: "cats")
        pick("Ask Claude: why is the sky blue?", for: "why is the sky blue?")
        let page = try XCTUnwrap(h.registrar.settingsPanes.first { $0.id == "Learning" })
        let labels = page.fields().map(\.label)
        XCTAssertFalse(labels.contains { $0.hasPrefix("cats → ") || $0.hasPrefix("why is the sky blue? → ") }, "\(labels)")
    }

    // MARK: Fallbacks

    func testTheFallbacksSayTheRightThing() {
        // A number long enough to look up is searched; a short one or a sum is not.
        XCTAssertTrue(h.titles("90210").contains("Search Google for “90210”"), "\(h.titles("90210"))")
        XCTAssertFalse(h.titles("42").contains { $0.hasPrefix("Search Google") })
        XCTAssertEqual(h.top("12+3")?.kind, .calculation)
        XCTAssertFalse(h.titles("12+3").contains { $0.hasPrefix("Search Google") })
        // No Ask rows under a sum or a conversion.
        XCTAssertFalse(h.rows("100 usd in eur").contains { $0.item.kind == .aiPrompt }, "\(h.titles("100 usd in eur"))")
        XCTAssertTrue(h.rows("why is the sky blue?").contains { $0.item.kind == .aiPrompt })
        // A keyword search is not repeated as a Google search of the keyword and the text.
        XCTAssertFalse(h.titles("w cats").contains("Search Google for “w cats”"))
        // After "ask" the question is searched, not the keyword.
        XCTAssertEqual(h.rows("ask why is the sky blue?").last?.item.title, "Search Google for “why is the sky blue?”")
        // A word keyword alone: no search for the keyword itself.
        XCTAssertFalse(h.titles("quit ").contains { $0.hasPrefix("Search Google") })
        XCTAssertTrue(h.titles("quit smoking").contains("Search Google for “quit smoking”"))
    }

    /// What the "…" costs on a keystroke: one default-action lookup per visible row of a kind
    /// that may ask, once per text. Printed, not asserted (a debug build is far slower).
    func testTheCostOfAskingWhetherReturnAsks() {
        let keys = ["s", "re", "sh", "em", "lo", "restart", "quit", "clear"]
        let runs = 200
        var lines: [String] = []
        for key in keys {
            let rows = h.rows(key).prefix(9).filter { LauncherController.kindsWhoseDefaultMayAsk.contains($0.item.kind) }
            var samples: [Double] = []
            for _ in 0..<runs {
                let t0 = CACurrentMediaTime()
                for row in rows { _ = h.registrar.actions.defaultAction(for: row.item, query: key, host: h.actionHost)?.needsConfirmation }
                samples.append((CACurrentMediaTime() - t0) * 1_000_000)
            }
            samples.sort()
            lines.append(String(format: "%@ %d rows %.1f µs", "\"\(key)\"" as NSString, rows.count, samples[runs / 2]))
        }
        print("ELLIPSIS COST (median per keystroke, \(runs) runs): " + lines.joined(separator: "; "))
    }

    /// A one-letter keyword is also how names start: "g chrome" means Google Chrome first.
    func testAnApplicationSpelledByAOneLetterKeywordAndItsWordIsFirst() async {
        let h = await AppHarness(appNames: ["Google Chrome", "Affinity Photo", "A Better Finder", "Safari"])
        defer { h.remove() }
        XCTAssertEqual(h.titles("g chrome").prefix(2), ["Google Chrome", "Search Google for “chrome”"])
        XCTAssertEqual(h.titles("a photo").prefix(2), ["Affinity Photo", "Search Amazon for “photo”"])
        XCTAssertEqual(h.titles("a better").first, "A Better Finder")
        XCTAssertEqual(h.titles("g cats").first, "Search Google for “cats”")
    }
}

/// The menu-bar glyph, drawn off-screen for looking at (`build/snapshots/status-glyph.png`).
@MainActor
final class StatusGlyphPictureTests: XCTestCase {
    func testTheMenuBarGlyphIsAMonocleTemplate() throws {
        let glyph = StatusMenuController.glyph()
        XCTAssertTrue(glyph.isTemplate)
        XCTAssertEqual(glyph.size, NSSize(width: 18, height: 18))
        let px = 72
        let ctx = try XCTUnwrap(CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(gray: 0.92, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        glyph.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        let image = try XCTUnwrap(ctx.makeImage())
        try writeSnapshot(image, "status-glyph.png")
        // Ink where the ring is, none in its middle.
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        func alphaDark(_ x: Int, _ y: Int) -> Bool { data[(y * image.bytesPerRow) + x * 4] < 128 }
        XCTAssertFalse(alphaDark(28, 28 - 0), "the glass is empty")
        XCTAssertTrue((0..<px).contains { alphaDark($0, 72 - 1 - Int(11.0 * 4)) }, "the ring has ink on its middle line")
    }

    /// The glyph the app bundle carries (`Resources/MonocleTemplate.pdf`, concept A's bead chain,
    /// SPEC 18), loaded as the status item loads it, and the application icon beside it.
    func testTheBundledGlyphAndIconAreTheDesignsFiles() throws {
        let resources = packageRoot.appendingPathComponent("Resources")
        let glyph = try XCTUnwrap(StatusMenuController.glyph(contentsOf: resources.appendingPathComponent("MonocleTemplate.pdf")))
        XCTAssertTrue(glyph.isTemplate, "the menu bar colours it")
        XCTAssertEqual(glyph.size, NSSize(width: 18, height: 18))
        XCTAssertEqual(glyph.accessibilityDescription, "Monocle")
        XCTAssertNil(StatusMenuController.glyph(contentsOf: resources.appendingPathComponent("Nothing.pdf")))
        // A bundle without the file (this test runner) gets the glyph drawn in code.
        XCTAssertTrue(StatusMenuController.glyph(in: Bundle(for: StatusGlyphPictureTests.self)).isTemplate)

        for (name, dark) in [("status-glyph-bundled.png", false), ("status-glyph-bundled-dark.png", true)] {
            let px = 72
            let ctx = try XCTUnwrap(CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            glyph.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
            NSGraphicsContext.restoreGraphicsState()
            let ink = try XCTUnwrap(ctx.makeImage())
            let (inked, touchesEdge) = inkBounds(ink)
            XCTAssertGreaterThan(inked, 300, "the ring and the beads")
            XCTAssertFalse(touchesEdge, "inside its 18 pt box")
            // On a menu bar's colour, as the bar tints a template: black on light, white on dark.
            let bar = try XCTUnwrap(CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            bar.setFillColor(CGColor(gray: dark ? 0.16 : 0.92, alpha: 1))
            bar.fill(CGRect(x: 0, y: 0, width: px, height: px))
            bar.saveGState()
            bar.clip(to: CGRect(x: 0, y: 0, width: px, height: px), mask: ink)
            bar.setFillColor(CGColor(gray: dark ? 1 : 0, alpha: 0.85))
            bar.fill(CGRect(x: 0, y: 0, width: px, height: px))
            bar.restoreGState()
            try writeSnapshot(try XCTUnwrap(bar.makeImage()), name)
        }

        let icon = try XCTUnwrap(NSImage(contentsOf: resources.appendingPathComponent("Monocle.icns")))
        let sizes = Set(icon.representations.map { "\($0.pixelsWide)" })
        XCTAssertEqual(sizes, ["16", "32", "64", "128", "256", "512", "1024"], "16 to 512 pt at 1x and 2x")
        XCTAssertGreaterThanOrEqual(icon.representations.count, 10)
    }
}
