import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleClipboard
@testable import MonocleCurrency
@testable import MonocleEmoji
@testable import MonocleFiles
@testable import MonocleRunningApps
@testable import MonocleSettingsUI
@testable import MonocleSystemCommands
@testable import MonocleUI

/// Pictures of the launcher with every module registered: lists that mix kinds, the action
/// lists, and the settings pages the modules contributed. Written to build/snapshots/ as
/// `mixed-*.png` and `settings-module-*.png`, rendered in-process (no window is created).
///
/// SF Symbols and glyphs are drawn by the real icon renderer; application icons are made-up
/// coloured tiles, so no picture shows what is installed on this Mac.
@MainActor
final class MixedSnapshotTests: XCTestCase {
    private var h: AppHarness!
    private var icons: IconCache!
    private var controller: LauncherController!

    override func setUp() async throws {
        h = await AppHarness()
    }
    override func tearDown() async throws { h.remove(); h = nil; controller = nil; icons = nil }

    private func theme(_ slug: String) throws -> Theme {
        try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes.first { $0.slug == slug })
    }

    /// A launcher over the harness's pipeline and action registry.
    private func makeLauncher(_ slug: String = "monocle") throws {
        let system = IconCache.systemRenderer
        icons = IconCache(renderer: { icon, px in
            if case .fileIcon(let path) = icon { return fixtureTile(path, px) }
            return system(icon, px)
        })
        // The pictures show the settled state: "No Results" is drawn at once, not after the delay.
        controller = LauncherController(theme: try theme(slug), visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                        actions: h.registrar.actions, icons: icons, actionHost: h.actionHost,
                                        clock: FixedClock(date: AppHarness.now), settleDelay: 0)
    }

    /// Waits until the icons the visible rows asked for have been drawn and the list redrawn.
    private func settle() async {
        for _ in 0..<600 {
            try? await Task.sleep(nanoseconds: 3_000_000)
            if icons.pendingCount == 0 { break }
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }

    @discardableResult
    private func shot(_ name: String) async throws -> CGImage {
        await settle()
        let image = try XCTUnwrap(controller.content.renderImage())
        try writeSnapshot(image, "mixed-\(name).png")
        XCTAssertEqual(icons.pendingCount, 0, "icons still rendering for \(name)")
        return image
    }

    // MARK: Result lists

    func testMixedResultLists() async throws {
        try makeLauncher()
        let c = controller!

        // An application, commands and settings panes for the same letters.
        c.type("lo")
        try await shot("1-apps-commands-panes")
        XCTAssertEqual(c.results.prefix(4).map(\.item.kind), [.app, .systemCommand, .systemCommand, .settingsPane])

        c.type("blue")
        c.handle(.down)
        try await shot("2-app-and-panes")

        // An inline answer with the ask rows under it.
        c.type("100 usd in eur")
        try await shot("3-currency")
        XCTAssertEqual(c.results.first?.item.title, "50.00 EUR")
        c.type("2+2")
        try await shot("4-calculation")

        // Emoji: the glyph is the icon.
        c.type(":smile")
        c.handle(.down)
        try await shot("5-emoji")
        XCTAssertEqual(c.content.list.shownRowCount, 9)
        XCTAssertTrue(c.content.list.hasIndicator)

        // Plain symbol characters are drawn in the text colour, also on the selected row.
        c.type(":arrow")
        try await shot("6-symbol-characters")

        c.type("ask why is the sky blue?")
        try await shot("7-ask")

        c.type("quit ")
        try await shot("8-running-apps")
        XCTAssertEqual(c.results.prefix(4).map(\.item.id.provider.rawValue), Array(repeating: "runningApps", count: 4))

        c.type("restart")
        try await shot("9-system-commands")

        c.type("sound")
        try await shot("10-panes-and-commands")

        // "switch" is not exclusive: the running apps first, then what else answers the text.
        c.type("switch s")
        try await shot("18-switch-keyword")
        XCTAssertEqual(c.results.first?.item.kind, RunningAppsProvider.appKind)

        // Text that finds nothing at all still ends with the web search: Return is never dead.
        // Under it, once the text has stood, Claude's Ask row (SPEC 24; file search is on and
        // indexed here, so there is no reason row).
        c.type("zzzzqq")
        try await shot("19-web-search-fallback")
        XCTAssertFalse(c.showsNoResults)
        XCTAssertEqual(c.results.map(\.item.title), ["Search Google for “zzzzqq”", "Ask Claude: zzzzqq"])
        // Short numbers and a number with a unit are not searched for (a sum or a conversion
        // being typed must not flash a web search), so they are what still finds nothing: the
        // header says so (SPEC 19), with no rows. ("90210", four digits or more, is searched.)
        c.type("5 km")
        try await shot("19-no-results")
        XCTAssertTrue(c.showsNoResults)
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        if case .item(let header) = c.content.header { XCTAssertEqual(header.name, LauncherController.noResultsTitle) }
        else { XCTFail("the item header says No Results") }
        // A keyword with nothing after it is not a search that failed; text after an exclusive
        // keyword that its provider cannot answer is.
        c.type("=")
        XCTAssertFalse(c.showsNoResults)
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        c.type("=zzzzqq")
        XCTAssertTrue(c.showsNoResults)

        // The commands whose names are the app's own (the kit's stay as other names).
        c.type("hid")
        try await shot("20-hide-and-hidden-files")
        XCTAssertEqual(c.results.prefix(2).map(\.item.title), ["Hide Others", "Show or Hide Hidden Files"])
        c.type("dark")
        try await shot("21-dark-mode")
        XCTAssertEqual(c.results.first?.item.title, "Turn Dark Mode On or Off")
    }

    /// The rows of the four modules that came last: files and folders, web searches, the
    /// clipboard history, and what learning does to a list.
    func testFilesWebSearchesAndTheClipboard() async throws {
        try makeLauncher()
        let c = controller!

        // Files by name, newest first, with the web search under them.
        c.type("budget")
        try await shot("22-files")
        XCTAssertEqual(c.results.prefix(2).map(\.item.kind), [.file, .file])
        // A file whose name starts with the text, an application with the word in its name, a
        // file with it inside a word: one list, ordered by how well each matches.
        c.type("plan")
        c.handle(.down)
        try await shot("23-files-and-apps")
        XCTAssertEqual(c.results.prefix(3).map(\.item.title), ["plan.txt", "Savings Planner", "floorplan.png"])
        c.type("ecole")
        try await shot("24-accented-name")
        XCTAssertEqual(c.results.first?.item.title, "École de Musique.pdf")

        // A folder's actions, then Browse Into.
        c.type("garden")
        c.handle(.tab)
        try await shot("25-actions-folder")
        XCTAssertEqual(c.shownActions.last?.title, "Move to Trash")
        c.handle(.escape)
        c.type("~/Projects/")
        try await shot("26-browse-into")
        XCTAssertTrue(c.results.allSatisfy { $0.item.id.provider == FilesProvider.providerID })

        // Web searches: by keyword, a typed address, and the keyword on its own under an application.
        c.type("w cats")
        try await shot("27-web-search-keyword")
        XCTAssertEqual(c.results.first?.item.title, "Search Wikipedia for “cats”")
        XCTAssertEqual(c.scope?.token.title, "Wikipedia", "“w c” entered the scope")
        c.handle(.tab)
        try await shot("28-actions-web-search")
        c.handle(.escape)
        XCTAssertNotNil(c.scope, "Escape closes the action list first")
        c.handle(.escape)
        XCTAssertNil(c.scope, "then leaves the scope")
        c.type("example.com")
        try await shot("29-web-address")
        c.type("w")
        try await shot("30-keyword-alone")

        // The clipboard history, its commands and an item's actions.
        c.type("clip ")
        try await shot("31-clipboard-history")
        XCTAssertEqual(c.results.first?.item.kind, .clipboard)
        c.handle(.tab)
        try await shot("32-actions-clipboard")
        XCTAssertEqual(c.shownActions.first?.title, "Copy Text")
        c.handle(.escape)
        c.type("clip")
        try await shot("33-clipboard-commands")
        XCTAssertEqual(c.results.first?.item.kind, ClipboardProvider.commandKind)

        // A question: the web search, then the assistants.
        c.type("how tall is the eiffel tower")
        try await shot("34-question")
    }

    /// What learning does to a list, in a light theme: the pick for "ch" on row 0 above Chess,
    /// and Forget Learned Pick in its Tab list.
    func testALearnedPick() async throws {
        // This test's world has Google Chrome in it; it takes the place of the usual harness
        // (and is removed in its place by tearDown).
        let world = await AppHarness(appNames: fixtureAppNames + ["Google Chrome", "Charts"])
        h.remove()
        h = world
        try makeLauncher("claude-light")
        let c = controller!
        c.onRequestHide = { [weak c] in c?.reset() }
        for _ in 0..<2 {
            c.type("ch")
            while c.selectedItem?.title != "Google Chrome" { c.handle(.down) }
            c.handle(.returnKey)
        }
        c.type("ch")
        try await shot("35-learned-pick")
        XCTAssertEqual(c.results.prefix(2).map(\.item.title), ["Google Chrome", "Chess"])
        c.handle(.tab)
        try await shot("36-actions-forget")
        XCTAssertTrue(c.shownActions.contains { $0.title == "Forget Learned Pick" })
        // The Learning page with something on it.
        let panes = CommandsModel.panes(settingsPanes: world.registrar.settingsPanes, menuCommands: world.registrar.menuCommands)
        let vc = CommandsPaneViewController(panes: panes)
        _ = vc.view
        vc.sidebar.select("Learning")
        try writeSnapshot(try renderTab(vc), "settings-module-learning-with-picks.png")
        assertNothingClipped(vc.view, "Learning")
    }

    func testMixedResultListsInALightTheme() async throws {
        try makeLauncher("claude-light")
        let c = controller!
        c.type("lo")
        c.handle(.down)
        try await shot("11-light-apps-commands-panes")
        c.type(":heart")
        try await shot("12-light-emoji")
        c.type(":command")
        try await shot("13-light-symbol-characters")
    }

    // MARK: Glyph icons

    /// A colour emoji is drawn as it is; a plain character is a mask that takes the row's text colour.
    func testGlyphIconsAreColourOrMaskAsTheCharacterIs() async throws {
        try makeLauncher()
        let glyphs: [ItemIcon] = [.glyph("😀"), .glyph("👍🏽"), .glyph("⌘"), .glyph("→"), .glyph("🇫🇷")]
        icons.prewarm(glyphs)
        await settle()
        XCTAssertEqual(icons.cachedCount, glyphs.count)
        XCTAssertFalse(icons.isTemplate(.glyph("😀")))
        XCTAssertFalse(icons.isTemplate(.glyph("👍🏽")))
        XCTAssertFalse(icons.isTemplate(.glyph("🇫🇷")))
        XCTAssertTrue(icons.isTemplate(.glyph("⌘")))
        XCTAssertTrue(icons.isTemplate(.glyph("→")))
        XCTAssertTrue(icons.isTemplate(.symbol("folder")))
        XCTAssertFalse(icons.isTemplate(.fileIcon(path: "/Fixtures/Applications/Safari.app")))
        // Each glyph is drawn inside the square with nothing touching the edge.
        for icon in glyphs {
            let image = try XCTUnwrap(icons.image(for: icon))
            let (inked, touchesEdge) = inkBounds(image)
            XCTAssertGreaterThan(inked, 200, "\(icon) drew almost nothing")
            XCTAssertFalse(touchesEdge, "\(icon) is cut off at the edge of its square")
        }
    }

    // MARK: Action lists

    func testActionListsAcrossModules() async throws {
        try makeLauncher()
        let c = controller!

        // A running app under "quit": Quit first (it was asked for), Force Quit last.
        c.type("quit sl")
        c.handle(.tab)
        try await shot("14-actions-running-app")
        XCTAssertEqual(c.shownActions.map(\.title), ["Quit", "Switch To", "Hide", "Show in Finder", "Assign Abbreviation\u{2026}", "Force Quit"])
        c.handle(.escape)

        // Emoji: the skin tones as a further list, each tone drawn.
        c.type(":thumbs up")
        c.handle(.tab)
        try await shot("15-actions-emoji")
        c.handle(.down)
        c.handle(.returnKey)
        try await shot("16-actions-skin-tones")
        XCTAssertEqual(c.actionDepth, 2)
        XCTAssertEqual(c.shownActions.count, 6)
        c.handle(.escape)
        c.handle(.escape)

        c.type("bluetooth")
        c.handle(.tab)
        try await shot("17-actions-settings-pane")
        c.handle(.escape)

        // A command that asks first: without a confirmer installed it is refused, never run.
        c.type("restart")
        c.handle(.returnKey)
        XCTAssertEqual(h.systemControl.actions, [], "no confirmer in the test: the command did not run")
        var asked: [(String, String, String, Bool)] = []
        c.confirm = { action, item in
            let text = PanelController.confirmationText(action, item)
            asked.append((text.message, text.informative, text.button, text.losesData))
            return false                 // the user presses Cancel
        }
        c.handle(.returnKey)
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?.0, "Restart this Mac?")
        XCTAssertEqual(asked.first?.2, "Restart")
        XCTAssertEqual(asked.first?.3, false, "Restart loses nothing for good: the ordinary alert, as the system's own")
        XCTAssertFalse(asked.first?.1.isEmpty ?? true)
        XCTAssertEqual(h.systemControl.actions, [], "cancelled: nothing ran")
        XCTAssertEqual(c.mode, .results, "after Cancel the list is as it was")
    }

    // MARK: Settings pages

    /// The pages the modules registered, drawn by the settings window's Commands tab.
    func testModuleSettingsPages() throws {
        let panes = CommandsModel.panes(settingsPanes: h.registrar.settingsPanes, menuCommands: h.registrar.menuCommands)
        // In the order of use, not of registration; no separate page for the menu's switches.
        XCTAssertEqual(panes.map(\.title), ["Calculator", "Currency", "Search Engines", "Clipboard History", "Emoji", "Assistants",
                                            "Running Apps", "System Commands", "System Settings", "Open in Terminal", "Learning",
                                            "Projects"])
        // The pages are drawn over made-up applications (no application of this Mac is looked
        // up), and a button that asks first has nobody to ask.
        h.settings.update { settings in
            var running = settings.modules["RunningApps"]?.objectValue ?? [:]
            running["keepRunning"] = .array([.string("fixture.slack"), .string("fixture.notes"), .string("com.fixture.gone")])
            settings.modules["RunningApps"] = .object(running)
        }
        let services = ModuleFieldServices(applications: PictureApplications(), confirmer: RefusingConfirmer())
        let vc = CommandsPaneViewController(panes: panes, services: services)
        _ = vc.view
        for pane in panes {
            vc.sidebar.select(pane.id)
            XCTAssertEqual(vc.selectedPaneID, pane.id)
            let image = try renderTab(vc)
            try writeSnapshot(image, "settings-module-\(pane.id.lowercased()).png")
            assertNothingClipped(vc.view, "\(pane.title)")
            let fields = try XCTUnwrap(vc.fieldsView)
            XCTAssertFalse(fields.currentFields.isEmpty, "\(pane.title) has no settings")
            XCTAssertEqual(Set(fields.currentFields.map(\.id)).count, fields.currentFields.count, "\(pane.title): a field id twice")
            // A page taller than the tab scrolls: the whole of it, for looking at.
            let whole = fields.wholePageView(title: pane.title)
            if whole.frame.height > CommandsPaneViewController.height - 40 {
                try writeSnapshot(try renderWhole(whole), "settings-module-\(pane.id.lowercased())-whole.png")
            }
        }
        // Dark appearance, the page with the most rows.
        vc.sidebar.select("SystemCommands")
        try writeSnapshot(try renderTab(vc, dark: true), "settings-module-systemcommands-dark.png")
    }

    /// A page whose content changes by itself tells the settings window, and the page that is
    /// showing takes the new values without being rebuilt: after Update Now the Currency page
    /// does not stay on "Updating…".
    func testAPageThatChangesByItselfIsReadAgainWhileItShows() async throws {
        let panes = CommandsModel.panes(settingsPanes: h.registrar.settingsPanes, menuCommands: h.registrar.menuCommands)
        let vc = CommandsPaneViewController(panes: panes)
        _ = vc.view
        var heard: [String] = []
        let token = h.registrar.observeSettingsPanes { id in
            heard.append(id)
            vc.paneDidChange(id)
        }
        defer { h.registrar.removeSettingsPaneObserver(token) }

        vc.sidebar.select("Currency")
        let fields = try XCTUnwrap(vc.fieldsView)
        func lastUpdate() -> String? { fields.values["lastUpdate"]?.stringValue }
        let before = try XCTUnwrap(lastUpdate())
        XCTAssertFalse(before.isEmpty)
        let button = try XCTUnwrap(fields.currentFields.first { if case .button = $0.kind { return true } else { return false } })
        let requests = h.transport.requests
        button.set(.null)                                     // Update Now
        _ = await h.currency?.lastScheduledRefresh?.value
        XCTAssertEqual(h.transport.requests, requests + 1, "an explicit update asks once (the fake transport)")
        XCTAssertGreaterThanOrEqual(heard.filter { $0 == "Currency" }.count, 2, "the page is told as the update starts and as it ends")
        // The line shows how the update ended; without the notification it stayed on "Updating…".
        XCTAssertEqual(lastUpdate(), "Already up to date")
        XCTAssertNotEqual(lastUpdate(), before)

        // A page that is not showing is not touched by another module's news.
        let reads = fields.reads
        vc.paneDidChange("SystemCommands")
        XCTAssertEqual(fields.reads, reads)
    }

    // MARK: Symbols

    /// Every SF Symbol a row, an action or a settings page names exists on this macOS; a
    /// missing one would show as an empty square.
    func testEverySymbolNameResolves() throws {
        var names = Set<String>()
        func note(_ icon: ItemIcon) { if case .symbol(let name) = icon { names.insert(name) } }
        let texts = ["s", "lo", "blue", "2+2", ":smile", ":command", "ask why is the sky blue?", "quit ", "running ", "restart",
                     "eject", "sound", "dis", "new gem", "hide", "mute", "dark", "empty", "show desktop", "screen saver",
                     "shut down", "relaunch", "log out", "switch ", "budget", "garden", "~/Projects/", "w cats", "example.com", "zzzzqq",
                     "clip ", "clip", "clear clip", "école",
                     "a", "e", "i", "o", "u", "n", "t", "r", "p", "w", "f", "g", "k", "m", "b", "c", "d", "h", "v"]
        for text in texts {
            for row in h.rows(text) {
                note(row.item.icon)
                for action in h.actions(for: row.item, query: text) { note(action.icon) }
            }
        }
        for pane in h.registrar.settingsPanes { names.insert(pane.symbol) }
        XCTAssertGreaterThan(names.count, 40)
        let missing = names.sorted().filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
        XCTAssertEqual(missing, [], "symbol names this macOS does not have")
    }
}

// MARK: Support

/// Made-up applications for the pictures of the settings pages: an identifier that starts with
/// "fixture." is "installed" under a name made from it, with a coloured tile for an icon.
/// Everything else is not installed. Nothing of this Mac is looked up.
@MainActor
final class PictureApplications: ApplicationCatalog {
    func application(bundleID: String) -> ApplicationInfo? {
        guard bundleID.hasPrefix("fixture.") else { return nil }
        let name = bundleID.dropFirst("fixture.".count).capitalized
        let path = "/Fixtures/Applications/\(name).app"
        return ApplicationInfo(name: name, bundleID: bundleID, path: path, icon: fixtureTile(path, 36).map { NSImage(cgImage: $0, size: NSSize(width: 18, height: 18)) })
    }
    func application(path: String) -> ApplicationInfo? { nil }
    func chooseApplications(attachedTo window: NSWindow?, allowsMultiple: Bool, completion: @escaping @MainActor ([ApplicationInfo]) -> Void) {
        completion([])
    }
}

/// Draws a whole view (a page that scrolls inside its tab) into a bitmap at 2x, on the window background.
@MainActor
func renderWhole(_ view: NSView, dark: Bool = false) throws -> CGImage {
    let size = view.bounds.size
    let superview = view.superview
    let host = TabBackdrop(frame: NSRect(origin: .zero, size: size))
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let frame = view.frame
    view.frame = host.bounds
    host.addSubview(view)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))   // SwiftUI settles over a turn of the run loop
    host.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    view.removeFromSuperview()
    view.frame = frame
    if let scroll = superview?.enclosingScrollView ?? (superview as? NSClipView)?.enclosingScrollView { scroll.documentView = view }
    return try XCTUnwrap(rep.cgImage)
}

/// A generated tile whose hue depends on the path. Never a real application icon.
func fixtureTile(_ path: String, _ px: Int) -> CGImage? {
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    let p = CGFloat(px)
    var h: UInt32 = 2166136261
    for b in path.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
    let c = NSColor(hue: CGFloat(h % 360) / 360, saturation: 0.55, brightness: 0.85, alpha: 1).usingColorSpace(.sRGB)!
    ctx.setFillColor(CGColor(srgbRed: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: 1))
    ctx.addPath(CGPath(roundedRect: CGRect(x: p * 0.08, y: p * 0.08, width: p * 0.84, height: p * 0.84),
                       cornerWidth: p * 0.2, cornerHeight: p * 0.2, transform: nil))
    ctx.fillPath()
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
    ctx.fillEllipse(in: CGRect(x: p * 0.32, y: p * 0.32, width: p * 0.36, height: p * 0.36))
    return ctx.makeImage()
}

/// How many pixels of the image are visibly inked, and whether any of them lies on its border.
func inkBounds(_ image: CGImage) -> (inked: Int, touchesEdge: Bool) {
    let w = image.width, h = image.height
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    pixels.withUnsafeMutableBytes { raw in
        let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    var inked = 0, edge = false
    for y in 0..<h {
        for x in 0..<w where pixels[(y * w + x) * 4 + 3] > 40 {
            inked += 1
            if x == 0 || y == 0 || x == w - 1 || y == h - 1 { edge = true }
        }
    }
    return (inked, edge)
}

func writeSnapshot(_ image: CGImage, _ name: String) throws {
    try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
    let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    try data.write(to: snapshotDirectory.appendingPathComponent(name))
}

/// A view that paints the window background, standing in for the window a tab would be in.
final class TabBackdrop: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

/// Lays a settings tab out at its own size and draws it into a bitmap at 2x. No window is created.
@MainActor
func renderTab(_ controller: NSViewController, dark: Bool = false) throws -> CGImage {
    let view = controller.view
    let size = controller.preferredContentSize
    XCTAssertGreaterThan(size.width, 0)
    let host = TabBackdrop(frame: NSRect(origin: .zero, size: size))
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view.frame = host.bounds
    host.addSubview(view)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))   // SwiftUI settles over a turn of the run loop
    host.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    view.removeFromSuperview()
    return try XCTUnwrap(rep.cgImage)
}

@MainActor
private func allSubviews(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + allSubviews($0) } }

@MainActor
private func isInsideScrollView(_ view: NSView) -> Bool {
    var v = view.superview
    while let s = v { if s is NSScrollView { return true }; v = s.superview }
    return false
}

/// Nothing is cut off: every label and button is at least as large as its text needs, and
/// every visible view lies inside the tab (views inside a scroll view may scroll out of it,
/// but their text must still fit the width they were given).
@MainActor
func assertNothingClipped(_ root: NSView, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    for v in allSubviews(root) where !v.isHiddenOrHasHiddenAncestor {
        if !isInsideScrollView(v), v.bounds.width > 0 {
            let r = v.convert(v.bounds, to: root)
            XCTAssertTrue(root.bounds.insetBy(dx: -0.5, dy: -0.5).contains(r), "\(what): \(type(of: v)) at \(r) is outside the tab",
                          file: file, line: line)
        }
        if let label = v as? NSTextField, !label.isEditable, !label.stringValue.isEmpty {
            let truncates = [.byTruncatingTail, .byTruncatingMiddle, .byTruncatingHead].contains(label.lineBreakMode)
            if label.cell?.wraps == true {
                let need = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width, height: 10_000)).height ?? 0
                XCTAssertLessThanOrEqual(need, label.bounds.height + 1, "\(what): wrapped text cut off: \(label.stringValue)", file: file, line: line)
            } else if !truncates {
                XCTAssertLessThanOrEqual(label.intrinsicContentSize.width, label.bounds.width + 1,
                                         "\(what): label cut off: \(label.stringValue)", file: file, line: line)
            }
        }
        if let button = v as? NSButton, !button.title.isEmpty {
            if button.cell?.wraps == true {
                let need = button.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: button.bounds.width, height: 10_000)) ?? .zero
                XCTAssertLessThanOrEqual(need.height, button.bounds.height + 1, "\(what): wrapped title cut off: \(button.title)", file: file, line: line)
            } else {
                XCTAssertLessThanOrEqual(button.intrinsicContentSize.width, button.bounds.width + 1,
                                         "\(what): button cut off: \(button.title)", file: file, line: line)
            }
        }
    }
}
