import AppKit
import SwiftUI
import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleSettingsUI
@testable import MonocleUI
@testable import MonocleWebSearch

/// Wave 3 with every real module registered over fakes (SPEC 16, 17 stage 2): the search-engine
/// scope driven through the launcher controller as keys arrive, a keyword renamed and put back
/// through the catalog the Keywords page uses, the Search Engines page over the web-search
/// module's real table, and Command-comma and Option-Command-I through the launcher panel's
/// `sendEvent`, with synthetic key-downs and the panel never put on screen.
///
/// Nothing is opened: every link lands in the harness's `RecordingActionHost`.
@MainActor
final class WaveThreeIntegrationTests: XCTestCase {
    private var h: AppHarness!
    private var icons: IconCache!

    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil; icons = nil }

    private func theme(_ slug: String = "system-light") throws -> Theme {
        try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes.first { $0.slug == slug })
    }

    /// A launcher over the harness's pipeline and actions. File icons are fixture tiles, so
    /// nothing of this Mac's is read.
    private func launcher() throws -> LauncherController {
        let system = IconCache.systemRenderer
        icons = IconCache(renderer: { icon, px in
            if case .fileIcon(let path) = icon { return fixtureTile(path, px) }
            return system(icon, px)
        })
        return LauncherController(theme: try theme(), visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                  actions: h.registrar.actions, icons: icons, actionHost: h.actionHost,
                                  clock: FixedClock(date: AppHarness.now), settleDelay: 0)
    }

    private var web: WebSearchModel { h.webSearch!.model }

    /// The address SearchKit's own table gives for a search, so the test does not restate a template.
    private func searchURL(_ engineID: String, _ terms: String) throws -> URL {
        try XCTUnwrap(web.active.searchURL(engineID: engineID, query: terms), "\(engineID) \(terms)")
    }

    private func titles(_ c: LauncherController) -> [String] { c.results.map(\.item.title) }

    private func select(_ title: String, in c: LauncherController, file: StaticString = #filePath, line: UInt = #line) throws {
        let index = try XCTUnwrap(c.results.firstIndex { $0.item.title == title }, "\(title) in \(titles(c))", file: file, line: line)
        while c.selectedItem?.title != title, c.selectedItem != nil { c.handle(.down) }
        XCTAssertEqual(c.selectedItem?.title, title, file: file, line: line)
        _ = index
    }

    // MARK: The scope

    func testEbayLegoSubmitsTheScopedSearch() throws {
        let c = try launcher()
        c.type("ebay lego")
        XCTAssertEqual(c.scope?.token.title, "eBay", "keyword and space entered the scope")
        XCTAssertEqual(c.content.scopeToken?.title, "eBay")
        XCTAssertEqual(c.content.text, "lego")
        XCTAssertEqual(c.effectiveQuery, "ebay lego")
        XCTAssertEqual(c.results.first?.item.title, "Search eBay for “lego”")
        XCTAssertTrue(c.results.allSatisfy { $0.item.id.provider == WebSearchProvider.providerID },
                      "only the engine answers in its scope: \(titles(c))")
        let expected = try searchURL("ebay", "lego")
        XCTAssertEqual(c.results.first?.item.payload.url, expected)
        XCTAssertTrue(expected.absoluteString.hasPrefix("https://www.ebay.com/"), expected.absoluteString)

        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects.last, .openURL(expected), "Return opens the search (recorded, not opened)")
        XCTAssertEqual(web.recent(engineID: "ebay", prefix: "").map(\.query), ["lego"], "and remembers it")

        // The empty scope lists it.
        c.reset()
        c.type("ebay ")
        XCTAssertEqual(c.scope?.token.title, "eBay")
        XCTAssertEqual(c.content.placeholderText, "Search eBay")
        XCTAssertEqual(titles(c), ["lego"])
        XCTAssertFalse(c.isNoResultsLineShown)
    }

    func testTheStartOfAnEngineNameOffersTheEngineWithATabHint() throws {
        let c = try launcher()
        c.type("eba")
        XCTAssertNil(c.scope)
        let row = try XCTUnwrap(c.results.first { $0.item.title == "eBay" }, "\(titles(c))")
        XCTAssertEqual(row.item.subtitle, "Search eBay")
        XCTAssertEqual(row.item.scopeEntry?.keyword, "ebay")
        XCTAssertEqual(row.pin, PinLevel.none, "among the real results")
        guard case .tile(let tile) = row.item.icon else { return XCTFail("an engine row draws its tile: \(row.item.icon)") }
        XCTAssertEqual(tile.monogram, "eB")
        let shown = try XCTUnwrap(c.content.list.shownRows.first { $0.title == "eBay" })
        XCTAssertEqual(shown.hint, RowLayout.scopeHintText, "Tab ⇥ where the Command-digit would be")

        try select("eBay", in: c)
        c.handle(.tab)
        XCTAssertEqual(c.scope?.token.title, "eBay")
        XCTAssertEqual(c.content.text, "", "an engine row carries no text")
        XCTAssertEqual(c.mode, .results)
    }

    func testTabOnTheFallbackEntersGoogleWithTheText() throws {
        let c = try launcher()
        c.type("cats")
        let fallback = try XCTUnwrap(c.results.first { $0.item.title == "Search Google for “cats”" }, "\(titles(c))")
        XCTAssertEqual(fallback.pin, PinLevel.fallback)
        try select("Search Google for “cats”", in: c)
        c.handle(.tab)
        XCTAssertEqual(c.scope?.token.title, "Google")
        XCTAssertEqual(c.content.text, "cats", "the fallback row carries what was typed")
        XCTAssertEqual(c.effectiveQuery, "g cats")
        XCTAssertEqual(c.results.first?.item.title, "Search Google for “cats”")
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects.last, .openURL(try searchURL("google", "cats")))
    }

    func testBackspaceRemovesTheTokenAndEscapeBacksOutOneLevelAtATime() throws {
        let c = try launcher()
        var hides = 0
        c.onRequestHide = { hides += 1 }

        // Backspace in the empty scoped field: the token goes, the keyword comes back without its space.
        c.type("ebay ")
        XCTAssertNotNil(c.scope)
        let editor = NSTextView()
        XCTAssertTrue(c.control(c.content.field, textView: editor, doCommandBy: #selector(NSResponder.deleteBackward(_:))))
        XCTAssertNil(c.scope)
        XCTAssertNil(c.content.scopeToken)
        XCTAssertEqual(c.content.text, "ebay")
        XCTAssertEqual(c.content.placeholderText, LauncherController.searchPlaceholder)

        // Escape: the action list, then the scope, then the panel.
        c.reset()
        c.type("ebay lego")
        c.handle(.tab)
        XCTAssertEqual(c.mode, .actions, "inside its own scope Tab opens the submit row's actions")
        XCTAssertEqual(c.shownActions.first?.title, "Open in Browser")
        c.handle(.escape)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.scope?.token.title, "eBay", "the action list closes first")
        c.handle(.escape)
        XCTAssertNil(c.scope)
        XCTAssertEqual(c.content.text, "lego", "the query stays, as ordinary text")
        XCTAssertTrue(titles(c).contains("Search Google for “lego”"), "\(titles(c))")
        XCTAssertEqual(hides, 0)
        c.handle(.escape)
        XCTAssertEqual(hides, 1)
        XCTAssertTrue(h.actionHost.effects.isEmpty, "nothing was opened: \(h.actionHost.effects)")
    }

    /// The scope over the real web-search module, in the default theme (System): the eBay
    /// token with the recent search under the empty field, the submit row, the engine row with
    /// its Tab hint, and Google's scope entered from the fallback row.
    func testPicturesOfTheRealScope() async throws {
        let c = try launcher()
        func shot(_ name: String) async throws {
            for _ in 0..<600 {
                try? await Task.sleep(nanoseconds: 3_000_000)
                if icons.pendingCount == 0 { break }
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
            XCTAssertEqual(icons.pendingCount, 0, name)
            try writeSnapshot(try XCTUnwrap(c.content.renderImage()), "wave3-\(name).png")
        }
        c.type("ebay lego technic")
        c.handle(.returnKey)
        c.reset()
        c.type("ebay ")
        try await shot("1-ebay-empty-recent")
        c.type("lego")              // inside the scope the field holds the query alone
        XCTAssertEqual(c.effectiveQuery, "ebay lego")
        try await shot("2-ebay-submit")
        c.reset()
        c.type("eba")
        try await shot("3-engine-row-tab-hint")
        c.reset()
        c.type("garden shed")
        try select("Search Google for “garden shed”", in: c)
        c.handle(.tab)
        try await shot("4-google-from-fallback")
        XCTAssertEqual(c.scope?.token.title, "Google")
    }

    // MARK: Keywords

    func testRenamingTheEmojiKeywordAndPuttingItBack() throws {
        let catalog = h.registrar.keywordCatalog
        func emoji(_ text: String) -> [String] { h.rows(text).filter { $0.item.kind == "emoji" }.map(\.item.title) }
        let before = emoji(":smile")
        XCTAssertFalse(before.isEmpty)
        XCTAssertTrue(emoji(";;smile").isEmpty)

        let entry = try XCTUnwrap(catalog.entry(provider: "emoji", keyword: ":"))
        XCTAssertNil(catalog.validate(";;", for: entry))
        XCTAssertNil(catalog.setPrefix(";;", for: entry))
        XCTAssertEqual(catalog.entry(provider: "emoji", keyword: ":")?.currentPrefix, ";;")
        XCTAssertEqual(emoji(";;smile"), before, "the next keystroke routes by the new keyword")
        XCTAssertTrue(emoji(":smile").isEmpty, "the old one no longer reaches Emoji")
        XCTAssertFalse(h.settings.settings.keywordOverrides.isEmpty)

        let renamed = try XCTUnwrap(catalog.entry(provider: "emoji", keyword: ":"))
        XCTAssertNil(catalog.restoreDefault(for: renamed))
        XCTAssertEqual(emoji(":smile"), before)
        XCTAssertTrue(emoji(";;smile").isEmpty)
        XCTAssertEqual(h.settings.settings.keywordOverrides, [], "the default removes the override")
    }

    // MARK: The Search Engines page over the real table

    private func enginesPage() -> SearchEnginesPageModel {
        SearchEnginesPageModel(services: SearchEnginesPageServices(
            source: { [registrar = h.registrar] in registrar.service(SearchEngineSettingsSource.self) },
            confirmer: RefusingConfirmer()))
    }

    func testTheSearchEnginesPageEditsTheTableTheLauncherSearches() throws {
        let page = enginesPage()
        XCTAssertTrue(page.hasSource, "the web-search module publishes the table")
        XCTAssertEqual(page.engines.count, DefaultEngines.all.count)
        XCTAssertEqual(page.engines.map(\.id), DefaultEngines.all.map(\.id))
        XCTAssertEqual(page.fallbackID, "google")
        let ebay = try XCTUnwrap(page.engines.first { $0.id == "ebay" })
        XCTAssertEqual(ebay.keyword, "ebay")
        XCTAssertEqual(ebay.tile.monogram, "eB")
        XCTAssertTrue(ebay.isEnabled)
        XCTAssertTrue(ebay.remembersSearches)
        XCTAssertFalse(ebay.showsSuggestions)
        XCTAssertTrue(ebay.isBuiltIn)

        // A rename on the Keywords page is written into the engine table: both pages agree.
        let catalog = h.registrar.keywordCatalog
        let entry = try XCTUnwrap(catalog.entry(provider: WebSearchProvider.providerID, keyword: "ebay"))
        XCTAssertTrue(entry.isManagedByProvider)
        XCTAssertTrue(entry.opensScope)
        XCTAssertNil(catalog.setPrefix("eb", for: entry))
        XCTAssertEqual(page.engines.first { $0.id == "ebay" }?.keyword, "eb", "the open page heard the change")
        XCTAssertEqual(h.top("eb lego")?.title, "Search eBay for “lego”")
        XCTAssertEqual(h.settings.settings.keywordOverrides, [], "kept in the engine table, not as an override")

        // And an edit in the sheet shows on the Keywords page and routes at once.
        page.selection = "ebay"
        page.editSelected()
        let editor = try XCTUnwrap(page.editor)
        editor.draft.keyword = "ebay"
        XCTAssertEqual(editor.problems, [])
        page.commitEditor()
        XCTAssertNil(page.editor, "the sheet closed")
        XCTAssertEqual(catalog.entry(provider: WebSearchProvider.providerID, keyword: "ebay")?.currentPrefix, "ebay")
        XCTAssertEqual(h.top("ebay lego")?.title, "Search eBay for “lego”")
        XCTAssertNil(h.rows("eb lego").first { $0.item.title == "Search eBay for “lego”" })
    }

    func testSwitchingAnEngineOffTakesItOutOfTheLauncherOnly() throws {
        let page = enginesPage()
        page.setEnabled(false, for: "ebay")
        XCTAssertNil(page.notice)
        XCTAssertEqual(page.engines.first { $0.id == "ebay" }?.isEnabled, false, "still in the table")
        XCTAssertFalse(h.rows("ebay lego").contains { $0.item.title.hasPrefix("Search eBay") }, "no keyword")
        XCTAssertFalse(h.rows("eba").contains { $0.item.title == "eBay" }, "no discovery row")
        XCTAssertNil(h.registrar.keywordCatalog.entry(provider: WebSearchProvider.providerID, keyword: "ebay"))
        XCTAssertEqual(WebSearchModule.disabledEngines(in: h.settings.settings), ["ebay"], "kept in settings")
        // Search With… does not offer it either.
        let search = try XCTUnwrap(h.rows("w cats").first { $0.item.title == "Search Wikipedia for “cats”" })
        let with = try XCTUnwrap(h.actions(for: search.item, query: "w cats").first { $0.title.hasPrefix("Search With") })
        guard case .showActions(_, let others) = with.perform(ActionContext(item: search.item, query: "w cats", host: h.actionHost))
        else { return XCTFail("Search With… lists the other engines") }
        XCTAssertFalse(others.contains { $0.title == "eBay" }, others.map(\.title).description)
        XCTAssertTrue(others.contains { $0.title == "Google" })

        page.setEnabled(true, for: "ebay")
        XCTAssertEqual(h.top("ebay lego")?.title, "Search eBay for “lego”")
        XCTAssertEqual(WebSearchModule.disabledEngines(in: h.settings.settings), [])

        // The fallback search cannot be switched off; another fallback first.
        page.setEnabled(false, for: "google")
        XCTAssertNotNil(page.notice)
        XCTAssertEqual(page.engines.first { $0.id == "google" }?.isEnabled, true)
        page.setFallback("duckduckgo")
        XCTAssertNil(page.notice)
        XCTAssertEqual(page.fallbackID, "duckduckgo")
        XCTAssertTrue(h.titles("garden shed").contains("Search DuckDuckGo for “garden shed”"))
        page.setEnabled(false, for: "google")
        XCTAssertNil(page.notice)
        XCTAssertNil(h.rows("g cats").first { $0.item.title == "Search Google for “cats”" })

        // Suggestions are not fetched, so the switch refuses with a sentence.
        page.setShowsSuggestions(true, for: "wikipedia")
        XCTAssertEqual(page.notice, WebSearchEngineSource.suggestionsUnavailable)
        XCTAssertFalse(page.engines.contains { $0.offersSuggestions || $0.showsSuggestions })
    }

    func testAddingAnEngineInTheSheet() throws {
        let page = enginesPage()
        page.addEngine()
        let editor = try XCTUnwrap(page.editor)
        editor.draft = SearchEngineDraft(name: "Kagi", keyword: "clip", urlTemplate: "https://kagi.com/search?q={searchTerms}",
                                         colorHex: "#FFB319", monogram: "")
        XCTAssertEqual(editor.problems.map(\.field), [.keyword])
        XCTAssertTrue(editor.problems.first?.message.contains("Clipboard History") == true, "\(editor.problems)")
        editor.draft.keyword = "kagi"
        editor.draft.urlTemplate = "kagi.com/search"
        XCTAssertEqual(editor.problems.map(\.field), [.urlTemplate])
        XCTAssertNil(editor.previewURL)
        editor.draft.urlTemplate = "https://kagi.com/search?q={searchTerms}"
        XCTAssertEqual(editor.problems, [])
        XCTAssertEqual(editor.previewURL, "https://kagi.com/search?q=lego+bricks")
        XCTAssertEqual(editor.tile.monogram, "K", "derived from the name")
        XCTAssertEqual(editor.tile.colorHex, "#FFB319")
        page.commitEditor()
        XCTAssertNil(page.editor)
        XCTAssertEqual(page.engines.count, DefaultEngines.all.count + 1)
        XCTAssertEqual(page.engines.last?.name, "Kagi")
        XCTAssertEqual(page.engines.last?.isBuiltIn, false)
        XCTAssertEqual(h.top("kagi cats")?.title, "Search Kagi for “cats”")
        XCTAssertNotNil(h.registrar.keywordCatalog.entry(provider: WebSearchProvider.providerID, keyword: "kagi"))

        page.selection = page.engines.last?.id
        page.removeSelected()
        XCTAssertEqual(page.engines.count, DefaultEngines.all.count)
        XCTAssertNil(h.rows("kagi cats").first { $0.item.title == "Search Kagi for “cats”" })
    }

    /// The two pages over the real modules, drawn off-screen for looking at: all 19 shipped
    /// engines with their SearchKit tiles (eBay switched off, so its row shows it), the Edit
    /// sheet for eBay, and every keyword the real modules declare.
    func testPicturesOfTheLivePages() throws {
        let page = enginesPage()
        page.setEnabled(false, for: "ebay")
        page.selection = "wikipedia"
        page.refresh()
        let rows = page.engines.count
        for dark in [false, true] {
            let image = try renderLivePage(SearchEnginesPageView(model: page), size: CGSize(width: 680, height: 900 + rows * 36),
                                           dark: dark)
            try writeSnapshot(image, "index-search-engines-live-\(dark ? "dark" : "light").png")
        }
        page.setEnabled(true, for: "ebay")
        page.selection = "ebay"
        page.editSelected()
        let editor = try XCTUnwrap(page.editor)
        try writeSnapshot(try renderLivePage(EngineEditorView(model: editor, commit: {}, cancel: {}),
                                             size: CGSize(width: EngineEditorView.width, height: EngineEditorView.height), dark: false),
                          "index-engine-edit-live.png")
        page.cancelEditor()

        let keywords = KeywordsPageModel(services: KeywordsPageServices(catalog: h.registrar.keywordCatalog, confirmer: RefusingConfirmer()))
        let count = keywords.entries.count
        for dark in [false, true] {
            let image = try renderLivePage(KeywordsPageView(model: keywords), size: CGSize(width: 680, height: 560 + count * 36),
                                           dark: dark)
            try writeSnapshot(image, "index-keywords-live-\(dark ? "dark" : "light").png")
        }
    }

    /// Draws a SwiftUI page into a bitmap at 2x. No window is made.
    private func renderLivePage<V: View>(_ view: V, size: CGSize, dark: Bool) throws -> CGImage {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))   // SwiftUI settles over a turn of the run loop
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.cgImage)
    }

    // MARK: Command chords through the panel

    /// A key-down as the window server would deliver it to the panel.
    private func keyDown(_ characters: String, ignoring: String, _ modifiers: NSEvent.ModifierFlags, keyCode: UInt16,
                         window: Int) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window, context: nil,
                                       characters: characters, charactersIgnoringModifiers: ignoring, isARepeat: false,
                                       keyCode: keyCode))
    }

    func testCommandChordsGoThroughThePanelsSendEvent() throws {
        _ = NSApplication.shared
        let c = try launcher()
        // The panel is made as the app makes it, and never ordered front.
        let panelController = PanelController(launcher: c, theme: try theme(), recorder: nil)
        let panel = panelController.panel
        XCTAssertFalse(panelController.isVisible)
        var settings = 0, index = 0
        panelController.onShowSettings = { settings += 1 }
        panelController.onShowIndexAndKeywords = { index += 1 }
        let w = panel.windowNumber

        panel.sendEvent(try keyDown(",", ignoring: ",", .command, keyCode: 43, window: w))
        XCTAssertEqual([settings, index], [1, 0], "Command-comma opens Settings")
        panel.sendEvent(try keyDown(",", ignoring: ",", [.command, .capsLock], keyCode: 43, window: w))
        XCTAssertEqual([settings, index], [2, 0], "whatever Caps Lock is doing")
        // Option-I types a dead key; the chord is read from the key without modifiers.
        panel.sendEvent(try keyDown("ˆ", ignoring: "i", [.command, .option], keyCode: 34, window: w))
        XCTAssertEqual([settings, index], [2, 1], "Option-Command-I opens Index & Keywords")
        panel.sendEvent(try keyDown("ˆ", ignoring: "I", [.command, .option, .capsLock], keyCode: 34, window: w))
        XCTAssertEqual([settings, index], [2, 2])
        XCTAssertNil(c.keyOrigin, "the keystroke interval is closed after each dispatch")

        // Command-1 runs the first row, here the scoped eBay search.
        c.type("ebay lego")
        panel.sendEvent(try keyDown("1", ignoring: "1", .command, keyCode: 18, window: w))
        XCTAssertEqual(h.actionHost.effects.last, .openURL(try searchURL("ebay", "lego")))

        // What is not a panel chord goes on to the window (not dispatched here: with no field
        // editor in an off-screen panel the key would only beep).
        let handler = try XCTUnwrap(panel.keyEquivalentHandler)
        XCTAssertFalse(handler(try keyDown("i", ignoring: "i", .command, keyCode: 34, window: w)), "Command-I alone")
        XCTAssertFalse(handler(try keyDown("m", ignoring: "m", .command, keyCode: 46, window: w)), "no minimising")
        XCTAssertFalse(handler(try keyDown("a", ignoring: "a", [], keyCode: 0, window: w)), "a letter")
        XCTAssertFalse(PanelChord.mayBeChord([]), "and a key without Command is not looked up first")

        XCTAssertEqual([settings, index], [2, 2])
        XCTAssertFalse(panelController.isVisible, "nothing was put on screen")
    }
}
