import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleUI
@testable import MonocleWebSearch

/// Made-up search engines declared the way MonocleWebSearch is to declare them (SPEC 16): a
/// non-exclusive keyword per engine that opens a scope; the engine itself as a row while its
/// name is typed (Tab enters it); a submit row and recent searches inside the scope; and the
/// "Search Google for …" fallback under everything, which Tab takes into Google's scope with
/// the typed text. Nothing is fetched or opened.
@MainActor
final class FakeEngines: Provider {
    struct Engine {
        var name, keyword, host: String
        var tile: MonogramTile
        var entersWhenTyped = true

        /// A shipped engine exactly as the app draws it: SearchKit's name, keyword and colour, the
        /// monogram as `WebSearchModel` shows it, and the bare host of its search address.
        static func shipped(_ id: String, entersWhenTyped: Bool = true) -> Engine {
            let e = DefaultEngines.all.first { $0.id == id }!
            let host = URL(string: e.urlTemplate.replacingOccurrences(of: "{searchTerms}", with: "x"))?.host ?? ""
            return Engine(name: e.name, keyword: e.keyword, host: WebSearchModel.bareHost(host), tile: WebSearchModel.tile(of: e),
                          entersWhenTyped: entersWhenTyped)
        }
    }
    let id: ProviderID = "engines"
    var engines: [Engine] = [
        .shipped("ebay"),
        .shipped("wikipedia"),
        .shipped("google", entersWhenTyped: false),
        .shipped("youtube"),
        // The lightest and the darkest of SearchKit's shipped tiles.
        .shipped("imdb"),
        .shipped("mdn"),
    ]
    var recent: [String: [String]] = ["ebay": ["lego technic", "lego castle"]]
    /// The "Search Google for …" row under every text (off for the mockup states, which leave it out).
    var offersFallback = true
    private(set) var queries: [Query] = []

    var keywords: [ProviderKeyword] {
        engines.map { e in
            ProviderKeyword(prefix: e.keyword, requiresSpace: true, exclusive: false, title: "Search \(e.name)",
                            scope: ScopeToken(title: e.name, tile: e.tile, entersWhenTyped: e.entersWhenTyped))
        }
    }

    func engine(_ keyword: String) -> Engine? { engines.first { $0.keyword == keyword } }

    func query(_ query: Query, into results: inout [Candidate]) {
        queries.append(query)
        if let k = query.keyword, let e = engine(k.prefix) {
            if !query.text.isEmpty {
                // As the real submit row: it names its own scope (the launcher shows "↩" on it there).
                results.append(Candidate(item: Item(id: ItemID(provider: id, key: e.keyword + ":" + query.text), kind: .webSearch,
                                                    title: "Search \(e.name) for “\(query.text)”", subtitle: e.host,
                                                    icon: .tile(e.tile), payload: .url(URL(string: "https://\(e.host)/s")!),
                                                    scopeEntry: ScopeEntry(provider: id, keyword: e.keyword, text: query.text)),
                                         score: ScoreScale.prefixMatch(queryLength: 20), pin: PinLevel.answer))
            }
            for (i, r) in (recent[e.keyword] ?? []).enumerated() where query.text.isEmpty || r.hasPrefix(query.text.lowercased()) {
                // As the real recent rows: the query alone, no subtitle (SPEC 19).
                results.append(Candidate(item: Item(id: ItemID(provider: id, key: "recent:" + r), kind: .webSearch, title: r,
                                                    icon: .symbol("clock.arrow.circlepath"),
                                                    payload: .url(URL(string: "https://\(e.host)/r")!)),
                                         score: ScoreScale.prefixMatch(queryLength: 10) - Int32(i)))
            }
            return
        }
        let typed = query.text.lowercased()
        guard !typed.isEmpty else { return }
        for e in engines where e.name.lowercased().hasPrefix(typed) {
            results.append(Candidate(item: Item(id: ItemID(provider: id, key: "engine:" + e.keyword), kind: "engine", title: e.name,
                                                subtitle: "Search \(e.name)", icon: .tile(e.tile),
                                                scopeEntry: ScopeEntry(provider: id, keyword: e.keyword)),
                                     score: ScoreScale.prefixMatch(queryLength: typed.count)))
        }
        guard offersFallback else { return }
        let google = engine("g")!
        results.append(Candidate(item: Item(id: ItemID(provider: id, key: "fallback"), kind: .webSearch,
                                            title: "Search Google for “\(query.text)”", subtitle: google.host, icon: .tile(google.tile),
                                            payload: .url(URL(string: "https://google.com/s")!),
                                            scopeEntry: ScopeEntry(provider: id, keyword: "g", text: query.text)),
                                 score: 0, pin: PinLevel.fallback))
    }

    var allIcons: [ItemIcon] { engines.map { .tile($0.tile) } + [.symbol("clock.arrow.circlepath"), .symbol("link")] }
}

@MainActor
func registerWebActions(_ registry: ActionRegistry) {
    registry.register(ClosureActionProvider { item, _ in
        guard let url = item.payload.url else { return [] }
        return [
            Action(id: "openInBrowser", title: "Open in Browser", icon: .symbol("safari"), isDefault: true) { ctx in
                ctx.host.openURL(url); return .dismiss
            },
            Action(id: "copyLink", title: "Copy Link", icon: .symbol("link")) { ctx in
                ctx.host.copyToPasteboard(url.absoluteString); return .dismiss
            },
        ]
    }, for: [.webSearch])
}

@MainActor
final class ScopeModeTests: XCTestCase {
    func rig(theme: Theme = Theme.fallback) -> (Rig, FakeEngines) {
        let engines = FakeEngines()
        let rig = Rig(theme: theme, extraProviders: [engines])
        registerWebActions(rig.controller.actions)
        return (rig, engines)
    }

    func titles(_ c: LauncherController) -> [String] { c.content.list.shownRows.map(\.title) }

    func testKeywordAndSpaceEnterTheScope() throws {
        let (rig, engines) = rig()
        let c = rig.controller
        c.type("ebay")
        XCTAssertNil(c.scope)
        c.type("ebay ")
        let scope = try XCTUnwrap(c.scope)
        XCTAssertEqual(scope.token.title, "eBay")
        XCTAssertEqual(c.content.scopeToken?.title, "eBay", "the token is in the field")
        XCTAssertEqual(c.content.text, "", "the keyword became the token")
        XCTAssertEqual(c.content.placeholderText, "Search eBay")
        XCTAssertFalse(c.content.placeholderLabel.isHidden)
        XCTAssertEqual(engines.queries.last?.raw, "ebay ")
        XCTAssertEqual(engines.queries.last?.keyword?.prefix, "ebay")
        XCTAssertEqual(titles(c), ["lego technic", "lego castle"], "recent searches while the field is empty")
        XCTAssertFalse(c.isNoResultsLineShown)

        c.type("lego")
        XCTAssertEqual(c.itemQuery, "lego")
        XCTAssertEqual(c.effectiveQuery, "ebay lego")
        XCTAssertEqual(engines.queries.last?.raw, "ebay lego")
        XCTAssertEqual(engines.queries.last?.text, "lego")
        XCTAssertEqual(titles(c).first, "Search eBay for “lego”")
        XCTAssertEqual(rig.provider.names.filter { _ in false }, [])
        XCTAssertFalse(titles(c).contains("Sea Salt"), "only the engine answers in its scope")

        // Return runs the first row's default; the pick is learned under "ebay lego", as typed without a token.
        c.handle(.returnKey)
        XCTAssertEqual(rig.host.effects, [.openURL(URL(string: "https://ebay.com/s")!)])
        XCTAssertEqual(rig.ranker.events.last?.query, "ebay lego")
    }

    func testPastedTextEntersWithTheRestAndOneLetterKeywordsWaitForALetter() {
        let (rig, _) = rig()
        let c = rig.controller
        c.type("ebay  lego")
        XCTAssertEqual(c.scope?.token.title, "eBay")
        XCTAssertEqual(c.content.text, "lego")
        c.reset()
        XCTAssertNil(c.scope, "hiding leaves the scope")
        XCTAssertNil(c.content.scopeToken)
        XCTAssertEqual(c.content.placeholderText, LauncherController.searchPlaceholder)
        c.type("w ")
        XCTAssertNil(c.scope, "a one-letter keyword needs one more character")
        c.type("w c")
        XCTAssertEqual(c.scope?.token.title, "Wikipedia")
        XCTAssertEqual(c.content.text, "c")
        c.reset()
        c.type("g chrome")
        XCTAssertNil(c.scope, "a scope that only Tab enters")
    }

    func testBackspaceInTheEmptyFieldPutsTheKeywordBack() {
        let (rig, _) = rig()
        let c = rig.controller
        c.type("ebay ")
        let editor = NSTextView()
        XCTAssertTrue(c.control(c.content.field, textView: editor, doCommandBy: #selector(NSResponder.deleteBackward(_:))))
        XCTAssertNil(c.scope)
        XCTAssertNil(c.content.scopeToken)
        XCTAssertEqual(c.content.text, "ebay", "one Backspace undoes the space that made the token")
        XCTAssertEqual(c.content.placeholderText, LauncherController.searchPlaceholder)
        // Typing the space again now types it: a phrase starting with the keyword can be written.
        c.type("ebay ")
        XCTAssertNil(c.scope)
        c.type("ebay is")
        XCTAssertNil(c.scope)
        // Once the field no longer starts with it, the keyword enters again.
        c.type("")
        c.type("ebay ")
        XCTAssertNotNil(c.scope)
        // Outside a scope, or with text to delete, Backspace is the field's.
        c.type("x")
        editor.string = "x"
        XCTAssertFalse(c.control(c.content.field, textView: editor, doCommandBy: #selector(NSResponder.deleteBackward(_:))))
        c.reset()
        editor.string = ""
        XCTAssertFalse(c.control(c.content.field, textView: editor, doCommandBy: #selector(NSResponder.deleteBackward(_:))))
    }

    func testEscapeLeavesTheScopeBeforeHiding() {
        let (rig, _) = rig()
        let c = rig.controller
        var hides = 0
        c.onRequestHide = { hides += 1 }
        c.type("ebay lego")
        c.handle(.tab)                       // the submit row has no scope of its own: its actions
        XCTAssertEqual(c.mode, .actions)
        XCTAssertEqual(c.content.list.shownRows.map(\.title), ["Open in Browser", "Copy Link"])
        c.handle(.escape)
        XCTAssertEqual(c.mode, .results)
        XCTAssertNotNil(c.scope, "the action list closes first")
        XCTAssertEqual(c.content.placeholderText, "Search eBay")
        XCTAssertEqual(c.content.text, "lego")
        c.handle(.escape)
        XCTAssertNil(c.scope)
        XCTAssertEqual(c.content.text, "lego", "the query stays, as ordinary text")
        XCTAssertEqual(hides, 0)
        XCTAssertTrue(titles(c).contains("Search Google for “lego”"))
        c.handle(.escape)
        XCTAssertEqual(hides, 1)
    }

    func testTabOnAnEngineRowOrTheFallbackEntersItsScope() throws {
        let (rig, engines) = rig()
        let c = rig.controller
        c.type("wiki")
        XCTAssertEqual(titles(c), ["Wikipedia", "Search Google for “wiki”"])
        XCTAssertEqual(c.content.list.shownRows.map(\.hint), [RowLayout.scopeHintText, RowLayout.scopeHintText],
                       "Tab ⇥ where the Command-digit would be")
        c.handle(.tab)
        XCTAssertEqual(c.scope?.token.title, "Wikipedia")
        XCTAssertEqual(c.content.text, "", "an engine row carries no text")
        XCTAssertEqual(c.mode, .results)

        c.reset()
        c.type("cats")
        let fallback = try XCTUnwrap(c.results.firstIndex { $0.item.title == "Search Google for “cats”" })
        for _ in 0..<fallback { c.handle(.down) }
        c.handle(.tab)
        XCTAssertEqual(c.scope?.token.title, "Google")
        XCTAssertEqual(c.content.text, "cats", "the fallback row carries what was typed")
        XCTAssertEqual(engines.queries.last?.raw, "g cats")
        XCTAssertEqual(titles(c), ["Search Google for “cats”"])
        XCTAssertEqual(c.content.list.shownRows.map(\.hint), [RowLayout.returnHintText], "in its own scope the submit row says Return (SPEC 16)")
        c.handle(.tab)
        XCTAssertNil(c.scope, "Tab again before anything is typed goes back out (Tab toggles, SPEC 23)")
        XCTAssertEqual(c.content.text, "cats")
        XCTAssertEqual(c.results[c.state.results.selected].item.title, "Search Google for “cats”", "on the row Tab was pressed on")
        c.handle(.tab)
        XCTAssertEqual(c.scope?.token.title, "Google")
        c.type("cats!")
        c.handle(.tab)
        XCTAssertEqual(c.mode, .actions, "once something is typed in the scope, Tab opens the actions")
    }

    func testLeavingAScopeNeverEntersAnother() {
        let (rig, _) = rig()
        let c = rig.controller
        c.type("ebay yt cats")
        XCTAssertEqual(c.scope?.token.title, "eBay")
        XCTAssertEqual(c.content.text, "yt cats")
        c.handle(.escape)
        XCTAssertNil(c.scope, "the query that starts with another engine's keyword stays text")
        XCTAssertEqual(c.content.text, "yt cats")
        c.type("yt cats ")                    // typing again is typing: it may enter
        XCTAssertEqual(c.scope?.token.title, "YouTube")
    }

    func testTheAccentKeepsThreeToOneOnTheField() throws {
        for theme in ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes {
            for colour in ["#F5C518", "#15141A", "#0064D2", "#3A3A3C", "#FF9900"] {
                let tile = MonogramTile(colorHex: colour, monogram: "x")
                let accent = ScopeTokenLayout.accent(tile, on: theme.resolvedSearchBackground, dark: theme.isDark)
                XCTAssertGreaterThanOrEqual(RGBA.contrast(accent, theme.resolvedSearchBackground), 3,
                                            "\(colour) in \(theme.name)")
                if RGBA.contrast(TileDrawing.color(tile), theme.resolvedSearchBackground) >= 3 {
                    XCTAssertEqual(accent, TileDrawing.color(tile), "a colour that stands out already is kept")
                }
            }
        }
        let (rig, _) = rig(theme: try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find("Claude Code")))
        rig.controller.type("mdn css")
        let accent = try XCTUnwrap(rig.controller.content.scopeAccent)
        XCTAssertEqual(rig.controller.content.scopeCaret, accent.nsColor, "the caret takes the accent")
        XCTAssertGreaterThan(accent.luminance, TileDrawing.color(MonogramTile(colorHex: "#15141A", monogram: "M")).luminance,
                             "MDN's near-black is lifted on a dark field")
    }

    func testOrdinaryRowsKeepTheirCommandDigits() {
        let (rig, _) = rig()
        let c = rig.controller
        c.type("salt")
        let hints = c.content.list.shownRows.map(\.hint)
        XCTAssertGreaterThan(hints.count, 2)
        XCTAssertEqual(hints.last, RowLayout.scopeHintText)
        XCTAssertEqual(Array(hints.dropLast()), (1..<hints.count).map { "\u{2318}\($0)" })
    }

    func testAnActionThatSetsTheQueryLeavesTheScope() {
        let (rig, _) = rig()
        let c = rig.controller
        c.actions.register(ClosureActionProvider { _, _ in
            [Action(id: "again", title: "Search Again", icon: .symbol("magnifyingglass")) { _ in .setQuery("w cats") }]
        }, for: [.webSearch])
        c.type("ebay lego")
        c.handle(.tab)
        let index = c.shownActions.firstIndex { $0.title == "Search Again" }!
        for _ in 0..<index { c.handle(.down) }
        c.handle(.returnKey)
        XCTAssertEqual(c.scope?.token.title, "Wikipedia", "the new text entered its own scope")
        XCTAssertEqual(c.content.text, "cats")
    }

    func testARenamedKeywordEntersTheSameScope() {
        let (rig, engines) = rig()
        rig.controller.pipeline.keywordOverrides = [KeywordOverride(provider: "engines", keyword: "ebay", change: .rename("eb"))]
        let c = rig.controller
        c.type("eb lego")
        XCTAssertEqual(c.scope?.token.title, "eBay")
        XCTAssertEqual(engines.queries.last?.raw, "ebay lego", "the provider sees its own keyword")
    }

    func testTheTokenLayout() throws {
        let (rig, _) = rig()
        let c = rig.controller
        let fieldX = c.content.field.frame.minX
        c.type("ebay lego")
        let token = try XCTUnwrap(c.content.scopeTokenFrame)
        let box = c.content.searchBoxFrame
        XCTAssertEqual(token.minX, box.minX + ScopeTokenLayout.inset)
        XCTAssertEqual(token.height, ScopeTokenLayout.height)
        XCTAssertEqual(token.midY, box.midY, accuracy: 0.5, "centred in the field box")
        XCTAssertEqual(c.content.field.frame.minX, token.maxX + ScopeTokenLayout.textGap, "the query starts 8 pt after the token")
        XCTAssertEqual(c.content.placeholderLabel.frame, c.content.field.frame)
        c.handle(.escape)
        XCTAssertNil(c.content.scopeTokenFrame)
        XCTAssertEqual(c.content.field.frame.minX, fieldX, "the field is back where it was")
        // The radius: a capsule (DESIGN 2.5), whatever the field box's radius.
        for box: CGFloat in [4, 8, 20, 40] { XCTAssertEqual(ScopeTokenLayout.radius(fieldRadius: box, gap: 8), 14) }
    }

    func testTilesAreDrawnLocally() throws {
        let tile = MonogramTile(colorHex: "#0064D2", monogram: "eB")
        let image = try XCTUnwrap(TileDrawing.rowImage(tile, pixels: 64))
        let b = Bitmap(image)
        XCTAssertEqual(b.pixel(2, 2).a, 0, "the corner of the box is empty: the tile sits on the app-icon grid")
        let centreLeft = b.pixel(12, 32)
        XCTAssertEqual(centreLeft.b, 0xD2 / 255, accuracy: 0.02, "filled with the engine's colour")
        XCTAssertFalse(IconCache(renderer: { _, _ in nil }).isTemplate(.tile(tile)), "a tile keeps its colours")
        XCTAssertEqual(TileDrawing.color(MonogramTile(colorHex: "#F00", monogram: "x")), RGBA(r: 1, g: 0, b: 0))
        XCTAssertEqual(TileDrawing.color(MonogramTile(colorHex: "nonsense", monogram: "x")), RGBA(r: 0.56, g: 0.56, b: 0.58))
        XCTAssertEqual(TileDrawing.monogram(MonogramTile(colorHex: "#000", monogram: "ABCD")), "AB", "one or two letters")
    }
}

/// The search-engine mode in every theme, rendered off-screen (never on screen).
@MainActor
final class ScopeSnapshotTests: XCTestCase {
    func themes() -> [Theme] { ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes }

    func warm(_ rig: Rig, _ engines: FakeEngines) async {
        let icons = rig.provider.names.map { rig.provider.item($0).icon } + engines.allIcons
            + [.symbol("arrow.up.forward.app"), .symbol("folder"), .symbol("doc.on.doc"), .symbol("safari")]
        rig.icons.prewarm(icons)
        for _ in 0..<400 where rig.icons.cachedCount < icons.count { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    func testScopeModeInEveryTheme() async throws {
        let all = themes()
        XCTAssertEqual(all.count, 6)
        for theme in all {
            let engines = FakeEngines()
            let rig = Rig(theme: theme, extraProviders: [engines])
            registerWebActions(rig.controller.actions)
            await warm(rig, engines)
            let c = rig.controller

            // The empty scoped field: the token, the placeholder, the recent searches.
            c.type("ebay ")
            let empty = try XCTUnwrap(c.content.renderImage())
            try writeSnapshot(empty, "\(theme.slug)-scope-1-empty.png")
            try assertToken(in: Bitmap(empty), content: c.content, theme: theme)

            // A query in the scope: the submit row first.
            c.type("lego")
            let query = try XCTUnwrap(c.content.renderImage())
            try writeSnapshot(query, "\(theme.slug)-scope-2-query.png")
            XCTAssertEqual(c.content.list.shownRows.first?.title, "Search eBay for “lego”")

            // Rows that Tab takes into a scope, among ordinary rows.
            c.reset()
            c.type("salt")
            try writeSnapshot(try XCTUnwrap(c.content.renderImage()), "\(theme.slug)-scope-3-tab-hint.png")
            c.reset()
            c.type("wiki")
            try writeSnapshot(try XCTUnwrap(c.content.renderImage()), "\(theme.slug)-scope-4-engine-row.png")
            XCTAssertEqual(c.content.list.shownRows.map(\.hint), [RowLayout.scopeHintText, RowLayout.scopeHintText])
        }
        // The lightest tile in a light theme and the darkest in a dark one: the accent is lifted.
        for (name, text, file) in [("Claude Light", "imdb dune", "claude-light-scope-5-light-tile.png"),
                                   ("System Light", "imdb dune", "system-light-scope-5-light-tile.png"),
                                   ("Claude Code", "mdn grid", "claude-code-scope-5-dark-tile.png"),
                                   ("Claude Dark", "mdn grid", "claude-dark-scope-5-dark-tile.png")] {
            let engines = FakeEngines()
            let rig = Rig(theme: try XCTUnwrap(all.first { $0.name == name }), extraProviders: [engines])
            await warm(rig, engines)
            rig.controller.type(text)
            try writeSnapshot(try XCTUnwrap(rig.controller.content.renderImage()), file)
        }
        // A glass theme has no field box: the accent goes on the panel's edge instead.
        var glass = try XCTUnwrap(all.first { $0.name == "System Dark" })
        glass.material = "glass"
        let engines = FakeEngines()
        let rig = Rig(theme: glass, extraProviders: [engines])
        await warm(rig, engines)
        rig.controller.type("ebay lego")
        try writeSnapshot(try XCTUnwrap(rig.controller.content.renderImage()), "system-dark-glass-scope.png")
    }

    /// The token is drawn where the layout says, in the engine's tint, and its name is not clipped.
    func assertToken(in bitmap: Bitmap, content: LauncherContentView, theme: Theme) throws {
        let s: CGFloat = 2
        let token = try XCTUnwrap(content.scopeTokenFrame)
        let px = CGRect(x: token.minX * s, y: token.minY * s, width: token.width * s, height: token.height * s)
        // The tile's centre is the engine's blue.
        // (Just inside the tile's upper left, clear of the monogram and of the rounded corner.)
        let tileCentre = bitmap.pixel(Int(px.minX + (ScopeTokenLayout.leftPadding + 4) * s), Int(px.midY - 6 * s))
        XCTAssertGreaterThan(tileCentre.b, 0.6, "\(theme.name): the tile is in the engine's colour")
        XCTAssertLessThan(tileCentre.r, 0.2, "\(theme.name)")
        // Something is drawn right of the tile (the name) and nothing of the token spills past its frame.
        let nameArea = CGRect(x: px.minX + (ScopeTokenLayout.leftPadding + ScopeTokenLayout.tileSide + 4) * s, y: px.minY + 4 * s,
                              width: px.width - (ScopeTokenLayout.leftPadding + ScopeTokenLayout.tileSide + 8) * s,
                              height: px.height - 8 * s)
        let background = bitmap.pixel(Int(px.maxX - 3 * s), Int(px.minY + 3 * s))
        XCTAssertGreaterThan(bitmap.ink(in: nameArea, background: background, threshold: 0.2).count, 40, "\(theme.name): the name is drawn")
    }
}

/// The chord table of the launcher panel: one pure function for both of the panel's paths.
final class PanelChordTests: XCTestCase {
    func chord(_ m: NSEvent.ModifierFlags, _ c: String?) -> PanelChord? { PanelChord.chord(modifiers: m, characters: c) }

    func testTheChordsThePanelActsOn() {
        XCTAssertEqual(chord(.command, ","), .settings)
        XCTAssertEqual(chord([.command, .capsLock], ","), .settings)
        XCTAssertNil(chord([.command, .shift], ","))
        XCTAssertEqual(chord([.command, .option], "i"), .indexAndKeywords)
        XCTAssertEqual(chord([.command, .option, .capsLock], "I"), .indexAndKeywords)
        XCTAssertNil(chord(.command, "i"), "Command-I alone is not it")
        XCTAssertNil(chord([.command, .option, .shift], "i"))
        XCTAssertNil(chord([.command, .control], "i"))
        for d in 1...9 { XCTAssertEqual(chord(.command, "\(d)"), .commandDigit(d)) }
        XCTAssertEqual(chord([.command, .numericPad], "3"), .commandDigit(3))
        XCTAssertNil(chord(.command, "0"))
        XCTAssertNil(chord([.command, .option], "1"))
        XCTAssertEqual(chord([.command, .option], "\r"), .commandOptionReturn, "an alias into a held folder row")
        XCTAssertNil(chord([.command, .option, .shift], "\r"))
        XCTAssertEqual(chord(.command, "w"), .closePanel)
        XCTAssertEqual(chord([.command, .capsLock], "Q"), .closePanel)
        XCTAssertNil(chord(.command, "m"), "the panel cannot be minimised")
        XCTAssertEqual(chord([.command, .control], " "), .characterPalette)
        XCTAssertEqual(chord(.command, "v"), .edit(#selector(NSText.paste(_:))))
        XCTAssertEqual(chord([.command, .shift], "z"), .edit(Selector(("redo:"))))
        XCTAssertNil(chord([.command, .option], "c"))
        XCTAssertNil(chord([], ","), "no Command, no chord")
        XCTAssertNil(chord(.option, "i"))
        XCTAssertNil(chord(.command, nil))
        XCTAssertNil(chord(.command, ""))
    }

    func testOnlyKeyDownsWithCommandAreLookedUpFirst() {
        XCTAssertTrue(PanelChord.mayBeChord(.command))
        XCTAssertTrue(PanelChord.mayBeChord([.command, .option]))
        XCTAssertFalse(PanelChord.mayBeChord([]))
        XCTAssertFalse(PanelChord.mayBeChord([.option, .shift]))
        XCTAssertFalse(PanelChord.mayBeChord(.control))
    }

    @MainActor
    func testTheStatusMenuShowsTheSameChord() {
        XCTAssertEqual(StatusMenuController.indexAndKeywordsTitle, "Index & Keywords…")
        let key = StatusMenuController.indexAndKeywordsKey
        XCTAssertEqual(PanelChord.chord(modifiers: key.modifiers, characters: key.key), .indexAndKeywords)
    }
}
