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

    // MARK: Material

    /// Liquid Glass holds the panel's content as its `contentView` (P1); vibrancy puts an effect
    /// view under it; a brand theme has neither.
    func testThePanelMaterialChoice() throws {
        let system = try theme("System Light")
        let content = LauncherContentView(theme: system, visibleRows: 3, scale: 2)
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
