import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleUI

/// SPEC 19's header and rows, and SPEC 20's Instant Send state, driven without a window.
@MainActor
final class LaunchBarBehaviourTests: XCTestCase {
    func theme(_ name: String) throws -> Theme {
        try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find(name))
    }

    func mockupRig(_ theme: Theme = .fallback, actions: ActionRegistry = mockupFileActions())
        -> (LauncherController, MockupProvider, RecordingHost) {
        let mockup = MockupProvider()
        mockup.items = MockupProvider.standard
        let host = RecordingHost()
        let c = LauncherController(theme: theme, visibleRows: 9, scale: 2, pipeline: QueryPipeline(providers: [mockup]),
                                   actions: actions, icons: IconCache(renderer: { icon, px in syntheticIcon(icon, px) }),
                                   actionHost: host, clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)),
                                   settleDelay: 0)
        return (c, mockup, host)
    }

    // MARK: Which header

    /// The header is the field in the text modes, decided from the query and never from the selection.
    func testWhenTheHeaderIsTheField() {
        func f(scoped: Bool = false, exclusive: Bool = false, top: ItemKind? = nil, composing: Bool = false,
               was: Bool = false, text: Bool = true) -> Bool {
            LauncherController.showsField(scoped: scoped, exclusiveKeyword: exclusive, topKind: top, composing: composing,
                                          wasField: was, hasText: text)
        }
        XCTAssertFalse(f(text: false), "nothing typed: the idle header")
        XCTAssertTrue(f(scoped: true, text: false), "a scope's empty field shows its placeholder")
        XCTAssertTrue(f(composing: true, text: false), "an input method's composition must be seen")
        XCTAssertTrue(f(exclusive: true), "=, ~/, /, :")
        XCTAssertTrue(f(top: .calculation), "maths")
        XCTAssertTrue(f(top: .clipboard), "the clipboard filter")
        XCTAssertFalse(f(top: ItemKind("ai.prompt")), "an Ask row keeps the item header; ask mode has its own field (ask mockup 1)")
        XCTAssertFalse(f(top: .app))
        XCTAssertFalse(f(top: .file))
        XCTAssertFalse(f(top: .webSearch))
        XCTAssertTrue(LauncherController.showsField(scoped: false, exclusiveKeyword: false, topKind: .webSearch, topSearchesTheText: true,
                                                    composing: false, wasField: false, hasText: true),
                      "only the web search of the text itself answered: the text is the point")
        XCTAssertFalse(f(), "nothing found, and it was not the field: No Results in the item header")
        XCTAssertTrue(f(was: true), "text on its way to an answer keeps the field")
        XCTAssertFalse(f(top: .app, was: true), "a real item on top takes the item header back")
    }

    func testTheHeaderFollowsTheSelectionAndTheTyping() throws {
        let (c, _, _) = mockupRig()
        XCTAssertEqual(c.headerName, LauncherController.idleTitle)
        c.type("ch")
        guard case .item(let first) = c.content.header else { return XCTFail("item header expected") }
        XCTAssertEqual(first.name, "Chess")
        XCTAssertEqual(first.typed, "ch")
        XCTAssertFalse(first.isPlaceholder)
        c.handle(.down)
        XCTAssertEqual(c.headerName, "Chronicle", "arrowing updates the header at once")
        c.hover(slot: 3)
        XCTAssertEqual(c.selectedItem?.title, "Chart Studio", "the pointer moving onto a row selects it (R9)")
        XCTAssertEqual(c.headerName, "Chart Studio")
        c.type("12*7+3")
        XCTAssertEqual(c.content.header, .field)
        XCTAssertTrue(c.content.isFieldShown)
        XCTAssertEqual(c.content.field.alphaValue, 1)
        c.handle(.down)
        XCTAssertEqual(c.content.header, .field, "arrowing never flips the mode")
        c.type("12*7+")
        XCTAssertEqual(c.content.header, .field, "on its way to an answer, the field stays")
        c.type("")
        XCTAssertEqual(c.headerName, LauncherController.idleTitle)
        XCTAssertEqual(c.content.field.alphaValue, 0, "the field is unseen, never hidden: it keeps the keyboard")
        XCTAssertFalse(c.content.field.isHidden)
    }

    /// A keystroke that leaves the selected item as it was redraws the typed text and nothing else
    /// of the header; an arrow redraws the icon and the name, not the typed text.
    func testTheHeaderRedrawsOnlyWhatChanged() throws {
        let (c, _, _) = mockupRig()
        c.type("c")
        c.content.displayNow()
        let a = c.content.headerDrawCount
        c.type("ch")                       // Chess stays on top
        c.content.displayNow()
        let b = c.content.headerDrawCount
        XCTAssertEqual(b.icon, a.icon)
        XCTAssertEqual(b.name, a.name)
        XCTAssertEqual(b.typed, a.typed + 1)
        c.handle(.down)
        c.content.displayNow()
        let d = c.content.headerDrawCount
        XCTAssertEqual(d.typed, b.typed)
        XCTAssertEqual(d.name, b.name + 1)
    }

    // MARK: Rows

    func testRowsSayOnlyWhatTheTitleDoesNot() throws {
        let (c, _, _) = mockupRig()
        c.type("ch")
        XCTAssertTrue(c.content.list.shownDetails.allSatisfy { $0.subtitle.isEmpty && !$0.browsable },
                      "applications: title alone, no path")
        c.type("report")
        XCTAssertEqual(c.content.list.shownDetails.map(\.subtitle), ["Taxes 2026", "Garden Shed", "", "Templates", "Work", "Notes"])
        XCTAssertEqual(c.content.list.shownDetails.map(\.browsable), [false, false, true, false, false, false])
        c.type("12*7+3")
        XCTAssertEqual(c.content.list.shownDetails.map(\.subtitle), ["12 × 7 + 3", ""], "the answer's expression")
        // An engine's own row says what it searches.
        let engine = Item(id: ItemID(provider: "e", key: "ebay"), kind: "engine", title: "eBay", subtitle: "Search eBay",
                          scopeEntry: ScopeEntry(provider: "e", keyword: "ebay"))
        XCTAssertEqual(LauncherController.secondaryText(for: engine), "Search eBay")
        let fallback = Item(id: ItemID(provider: "e", key: "f"), kind: .webSearch, title: "Search Google for “x”", subtitle: "google.com",
                            scopeEntry: ScopeEntry(provider: "e", keyword: "g", text: "x"))
        XCTAssertEqual(LauncherController.secondaryText(for: fallback), "")
    }

    func testTwoApplicationsWithOneNameAreToldApartByTheirFolders() throws {
        let (c, mockup, _) = mockupRig()
        mockup.items = [
            Item(id: ItemID(provider: "mockup", key: "a"), kind: .app, title: "Twin", payload: .file(URL(fileURLWithPath: "/Applications/Twin.app"))),
            Item(id: ItemID(provider: "mockup", key: "b"), kind: .app, title: "Twin", payload: .file(URL(fileURLWithPath: "/Users/x/Apps/Twin.app"))),
            Item(id: ItemID(provider: "mockup", key: "c"), kind: .app, title: "Twine", payload: .file(URL(fileURLWithPath: "/Applications/Twine.app"))),
        ]
        c.type("twin")
        XCTAssertEqual(c.content.list.shownDetails.map(\.subtitle), ["Applications", "Apps", ""])
    }

    /// Two repositories named "api", both on "main": the branch alone would draw them alike, so
    /// each gets its folder in front of it. A project with a name of its own keeps the branch alone.
    func testTwoProjectsWithOneNameOnOneBranchAreToldApartByTheirFolders() throws {
        let (c, mockup, _) = mockupRig()
        func project(_ key: String, _ path: String) -> Item {
            Item(id: ItemID(provider: "mockup", key: key), kind: .project, title: (path as NSString).lastPathComponent,
                 payload: .file(URL(fileURLWithPath: path, isDirectory: true)))
        }
        mockup.items = [project("a", "/Users/x/dev/work/api"), project("b", "/Users/x/dev/personal/api"),
                        project("c", "/Users/x/dev/apiary")]
        c.pipeline.rowDetails[.project] = { _ in "main" }
        c.type("api")
        XCTAssertEqual(c.content.list.shownDetails.map(\.subtitle), ["work \u{00B7} main", "personal \u{00B7} main", "main"])
    }

    func testSeparatorsStayClearOfTheSelectionAndTheLastRow() throws {
        let (c, _, _) = mockupRig()
        c.type("ch")                                       // 7 rows, the first selected
        XCTAssertEqual(c.content.list.shownRowCount, 7)
        XCTAssertEqual(c.content.list.shownSeparators, [1, 2, 3, 4, 5], "none under the selected first row, none after the last")
        c.handle(.down)
        c.handle(.down)                                    // the third row
        XCTAssertEqual(c.content.list.shownSeparators, [0, 3, 4, 5])
    }

    func testCommandDigitHintsAreAThemeChoice() throws {
        var t = Theme.fallback
        XCTAssertFalse(t.list.showsShortcuts)
        let (c, _, _) = mockupRig(t)
        c.type("ch")
        let hidden = Bitmap(try XCTUnwrap(c.content.renderImage()))
        // The chords work either way.
        c.handle(.commandDigit(2))
        t.list.showsShortcuts = true
        let (d, _, _) = mockupRig(t)
        d.type("ch")
        let shown = Bitmap(try XCTUnwrap(d.content.renderImage()))
        XCTAssertEqual(d.content.list.shownRows.first?.hint, "\u{2318}1")
        // The hint column of the second row (unselected), right of the titles.
        let layout = d.content.layout, listTop = d.content.searchBoxFrame.maxY + 8
        let x0 = (8 + layout.trailingEdge - 30) * 2
        let rect = CGRect(x: x0, y: (listTop + 44) * 2 + 8, width: 60, height: 44 * 2 - 16)
        let bg = hidden.pixel(Int(x0) - 100, Int(rect.midY))
        XCTAssertEqual(hidden.ink(in: rect, background: bg, threshold: 0.2).count, 0, "no hint by default")
        XCTAssertGreaterThan(shown.ink(in: rect, background: bg, threshold: 0.2).count, 20, "the hint when the theme asks")
    }

    // MARK: Orientation and shapes (wave 4 review)

    /// A picture that is red in its top half and blue in its bottom half, upright when drawn into a y-up context.
    nonisolated static func topRedImage(_ px: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: px, height: px / 2))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: px / 2, width: px, height: px - px / 2))
        return ctx.makeImage()
    }

    /// The header draws a picture the right way up, as the rows do: the idle icon (it hung upside
    /// down when the bitmap was the layer's contents) and an item's icon, beside the same picture in a row.
    func testHeaderAndRowPicturesAreUpright() async throws {
        let mockup = MockupProvider()
        mockup.items = MockupProvider.standard
        let icons = IconCache(renderer: { icon, px in
            if case .fileIcon = icon { return LaunchBarBehaviourTests.topRedImage(px) }
            return syntheticIcon(icon, px)
        })
        let c = LauncherController(theme: try theme("System Light"), visibleRows: 9, scale: 2,
                                   pipeline: QueryPipeline(providers: [mockup]), actions: mockupFileActions(), icons: icons,
                                   actionHost: RecordingHost(), clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)),
                                   settleDelay: 0)
        c.content.idleIcon = LaunchBarBehaviourTests.topRedImage(80)
        c.reset()
        func isRed(_ p: RGBA) -> Bool { p.r > 0.8 && p.b < 0.3 }
        func isBlue(_ p: RGBA) -> Bool { p.b > 0.8 && p.r < 0.3 }
        // The header icon: 40 pt centred on x = 32 in the band 8...64 (README "Header"), at 2x.
        let idle = Bitmap(try XCTUnwrap(c.content.renderImage()))
        XCTAssertTrue(isRed(idle.pixel(64, 40)), "the idle icon's top is its top: \(idle.pixel(64, 40))")
        XCTAssertTrue(isBlue(idle.pixel(64, 104)), "\(idle.pixel(64, 104))")

        c.type("ch")
        let item = try XCTUnwrap(c.selectedItem)
        icons.prewarm([item.icon] + c.results.map(\.item.icon))
        icons.prewarmHeader([item.icon])
        for _ in 0..<400 where icons.image(for: item.icon) == nil || icons.headerImage(for: item.icon) == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        c.type("ch")
        let typed = try XCTUnwrap(c.content.renderImage())
        try writeSnapshot(typed, "lb-orientation-header-and-row.png")
        let shot = Bitmap(typed)
        if case .fileIcon = item.icon {
            XCTAssertTrue(isRed(shot.pixel(64, 40)), "the item's icon in the header: \(shot.pixel(64, 40))")
            XCTAssertTrue(isBlue(shot.pixel(64, 104)), "\(shot.pixel(64, 104))")
            // The first row's icon: 32 pt at x = 16, in the row 72...116 (y from the top), at 2x.
            XCTAssertTrue(isRed(shot.pixel(64, 164)), "the row's icon: \(shot.pixel(64, 164))")
            XCTAssertTrue(isBlue(shot.pixel(64, 212)), "\(shot.pixel(64, 212))")
        } else {
            XCTFail("the mockup's apps have file icons")
        }
    }

    /// A radius of half the height draws a capsule with circular ends (the token, the Send badge):
    /// a point just inside the corner's bounding square, outside the circle, is not filled.
    func testAFullRadiusIsACapsule() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 28)
        let capsule = continuousRoundedPath(rect, radius: 14)
        XCTAssertFalse(capsule.contains(CGPoint(x: 2.5, y: 2.5)), "circular ends, not squircle corners")
        XCTAssertTrue(capsule.contains(CGPoint(x: 14, y: 14)))
        XCTAssertTrue(capsule.contains(CGPoint(x: 50, y: 0.5)))
        // A smaller radius keeps the continuous corner.
        let squircle = continuousRoundedPath(CGRect(x: 0, y: 0, width: 100, height: 100), radius: 12)
        XCTAssertFalse(squircle.contains(CGPoint(x: 0.5, y: 0.5)))
        XCTAssertTrue(squircle.contains(CGPoint(x: 50, y: 50)))
    }

    // MARK: Instant Send (SPEC 20)

    func testInstantSend() throws {
        let (c, _, host) = mockupRig()
        var hides = 0
        c.onRequestHide = { hides += 1; c.reset() }
        let file = MockupProvider.file("Report.pdf", in: "Taxes 2026")
        let subject = LauncherSubject(item: file, title: "Report.pdf")
        c.type("ch")
        c.present(subject: subject)
        XCTAssertEqual(c.subject, subject)
        XCTAssertEqual(c.content.text, "", "whatever was typed before goes")
        guard case .item(let header) = c.content.header else { return XCTFail("item header expected") }
        XCTAssertEqual(header.name, "Report.pdf")
        XCTAssertTrue(header.sends)

        // Tab lists the subject's own actions at once, with nothing typed and nothing selected.
        c.handle(.tab)
        XCTAssertEqual(c.mode, .actions)
        XCTAssertEqual(c.actionItem, file)
        XCTAssertEqual(c.shownActions.first?.title, "Open")
        XCTAssertEqual(c.headerName, "Report.pdf")
        c.handle(.escape)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.subject, subject, "leaving the action list keeps the subject")

        // Typing searches for where to send it; the header keeps the subject.
        c.type("p")
        XCTAssertEqual(c.selectedItem?.title, "Patch Notes")
        guard case .item(let typing) = c.content.header else { return XCTFail("item header expected") }
        XCTAssertEqual(typing.name, "Report.pdf")
        XCTAssertEqual(typing.typed, "p")
        XCTAssertTrue(typing.sends)
        c.handle(.tab)
        XCTAssertEqual(c.actionItem, file, "Tab is the subject's actions, not the selected target's")
        c.handle(.escape)

        // Escape drops the subject first; the launcher stays, empty; Escape again hides.
        c.handle(.escape)
        XCTAssertNil(c.subject)
        XCTAssertEqual(hides, 0)
        XCTAssertEqual(c.content.text, "")
        XCTAssertEqual(c.headerName, LauncherController.idleTitle)
        c.handle(.escape)
        XCTAssertEqual(hides, 1)
        XCTAssertEqual(host.effects, [], "nothing was sent anywhere")

        // Never kept after the panel closes; clearSubject without one does nothing.
        c.present(subject: subject)
        c.reset()
        XCTAssertNil(c.subject)
        c.clearSubject()
        XCTAssertNil(c.subject)
        c.present(subject: subject)
        c.clearSubject()
        XCTAssertNil(c.subject)
        XCTAssertEqual(c.headerName, LauncherController.idleTitle)
    }

    // MARK: Settings > General

    /// `showRowShortcuts` switches the hints on over any theme, and leaves the theme value alone.
    func testRowShortcutsSettingDrawsTheHints() throws {
        let system = try theme("System Light")
        XCTAssertFalse(system.list.showsShortcuts)
        XCTAssertTrue(PanelController.shown(system, rowShortcuts: true).list.showsShortcuts)
        XCTAssertEqual(PanelController.shown(system, rowShortcuts: false), system)
        XCTAssertEqual(PanelMaterial(PanelMaterialSetting.vibrancy), .vibrancy)
        XCTAssertEqual(PanelMaterial(Settings().panelMaterial), .vibrancy, "vibrancy by default (SPEC 18)")
    }

    // MARK: Material

    /// Liquid Glass holds the panel's content as its `contentView` (P1); vibrancy puts an effect
    /// view under it; a brand theme has neither.
    func testThePanelMaterialChoice() throws {
        let system = try theme("System Light")
        let content = LauncherContentView(theme: system, visibleRows: 3, scale: 2, material: .glass)
        func glass() -> NSGlassEffectView? { content.subviews.compactMap { $0 as? NSGlassEffectView }.first }
        func effect() -> NSVisualEffectView? { content.subviews.compactMap { $0 as? NSVisualEffectView }.first }
        XCTAssertEqual(content.material, .glass)
        XCTAssertNotNil(glass()?.contentView, "the body is the glass's content view")
        XCTAssertTrue(glass()?.contentView?.subviews.contains(content.list) ?? false)
        XCTAssertNil(glass()?.tintColor)
        XCTAssertNil(effect())
        content.setMaterial(.vibrancy)
        XCTAssertNil(glass())
        XCTAssertEqual(effect()?.material, PanelMaterial.vibrancyMaterial)
        XCTAssertTrue(content.subviews.contains { $0.subviews.contains(content.list) }, "the body is back in the view")
        XCTAssertNotNil(content.renderImage())
        content.setMaterial(.glass)
        XCTAssertNotNil(glass()?.contentView)
        XCTAssertNil(effect())
        content.apply(theme: try theme("Claude Dark"), scale: 2)
        XCTAssertNil(glass())
        XCTAssertNil(effect())
        XCTAssertEqual(content.material, .glass, "the choice is kept for the next System theme")
    }
}
