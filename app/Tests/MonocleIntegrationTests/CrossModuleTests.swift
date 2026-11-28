import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleClipboard
@testable import MonocleFiles
@testable import MonocleLearning
@testable import MonocleRunningApps
@testable import MonocleSettingsUI
@testable import MonocleUI
@testable import MonocleWebSearch

/// The four modules that came last (files, web searches, clipboard history, learning) next to
/// everything else: what a user gets for the things they type, who stays quiet, and that the
/// switches which guard the user's own things really keep the modules from reading them.
/// Everything is over the harness's fakes (a made-up home folder, a pasteboard that exists only
/// here); nothing of this Mac is read, opened or copied.
@MainActor
final class CrossModuleTests: XCTestCase {
    private var h: AppHarness!

    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil }

    private func summary(_ rows: [Candidate]) -> String {
        rows.prefix(6).map { "\($0.item.title) <\($0.item.kind.rawValue)>" }.joined(separator: ", ")
    }

    // MARK: Typical queries

    func testAFileNameFindsTheFileNewestFirst() throws {
        let rows = h.rows("budget")
        XCTAssertEqual(rows.prefix(2).map(\.item.title), ["Budget 2026.xlsx", "Budget 2025.xlsx"], summary(rows))
        XCTAssertEqual(rows.prefix(2).map(\.item.kind), [.file, .file])
        XCTAssertEqual(rows[0].item.subtitle, "Documents", "the name of the folder it is in, not its path")
        XCTAssertEqual(rows.last?.item.title, "Search Google for “budget”", "and the web search under everything")
        // Return opens it (MonocleActions owns the kind); the recording host opens nothing.
        let open = try XCTUnwrap(h.actions(for: rows[0].item, query: "budget").first)
        XCTAssertEqual(open.id, .open)
        XCTAssertEqual(open.perform(ActionContext(item: rows[0].item, query: "budget", host: h.actionHost)), .dismiss)
        XCTAssertEqual(h.actionHost.effects, [.open(URL(fileURLWithPath: h.home.canonical + "/Documents/Budget 2026.xlsx"))])

        // A folder by name, and a file in a subfolder with its folder shown.
        XCTAssertEqual(h.top("garden")?.title, "Garden Shed")
        XCTAssertEqual(h.top("garden")?.kind, .folder)
        XCTAssertEqual(h.top("garden")?.subtitle, "Projects")
        XCTAssertEqual(h.top("pancak")?.title, "Pancakes.md")
        XCTAssertEqual(h.top("pancak")?.subtitle, "Recipes")
        // An indexed folder itself is found by its name.
        XCTAssertEqual(h.rows("projects").first { $0.item.kind == .folder }?.item.title, "Projects")
    }

    /// Accents, case and the form a name is stored in do not matter (SPEC 5; the engine's search
    /// key): typed plain or accented, both find the file, also when the file system stored the
    /// name decomposed.
    func testAccentedFileNamesAreFoundHoweverTheyAreTyped() {
        for text in ["ecole", "école", "École", "e\u{301}cole", "ECOLE DE"] {
            XCTAssertEqual(h.top(text)?.title, "École de Musique.pdf", text)
        }
        let stored = "Re\u{301}sume\u{301} Draft.txt"                     // as the fixture wrote it: e + combining acute
        for text in ["resume", "résumé", "re\u{301}sume\u{301} d", "Resume Draft"] {
            XCTAssertEqual(h.top(text)?.title.precomposedStringWithCanonicalMapping, stored.precomposedStringWithCanonicalMapping, text)
        }
        // The action list of an application filters the same way (the launcher's own matcher).
        var engine = MatchEngine(config: .apps, names: ["Aperçu rapide", "Afficher dans le Finder"])
        var hits: [Hit] = []
        XCTAssertEqual(engine.query("apercu", into: &hits), 1)
    }

    /// An application still comes first when a file or folder has the same letters: the kinds
    /// tie on score at best (the files scoring is never above the apps'), and applications win ties.
    func testAnApplicationBeatsAFileOfTheSameName() async {
        let mixed = await AppHarness(makeTree: { home in
            home.file("Documents/Safari Bookmarks.html")
            home.file("Documents/Notes.txt")
            home.file("Documents/chess-openings.pdf")
            home.folder("Documents/Music")
            home.folder("Documents/Terminal Tricks")
            return ["~/Documents"]
        })
        defer { mixed.remove() }
        XCTAssertEqual(mixed.rows("saf").prefix(2).map(\.item.title), ["Safari", "Safari Bookmarks.html"])
        XCTAssertEqual(mixed.rows("notes").prefix(2).map(\.item.kind), [.app, .file])
        XCTAssertEqual(mixed.rows("chess").prefix(2).map(\.item.title), ["Chess", "chess-openings.pdf"])
        XCTAssertEqual(mixed.rows("music").prefix(2).map(\.item.kind), [.app, .folder])
        XCTAssertEqual(mixed.top("term")?.kind, .app)
        // One letter: fifty applications fill the list before any file.
        XCTAssertEqual(mixed.top("s")?.kind, .app)
        XCTAssertEqual(mixed.top("n")?.kind, .app)
    }

    func testAWebSearchByKeyword() throws {
        let rows = h.rows("w cats")
        let top = try XCTUnwrap(rows.first)
        XCTAssertEqual(top.item.title, "Search Wikipedia for “cats”", summary(rows))
        XCTAssertEqual(top.item.kind, .webSearch)
        XCTAssertEqual(top.pin, PinLevel.none, "asked for by keyword: among the real results, not under them")
        let open = try XCTUnwrap(h.actions(for: top.item, query: "w cats").first)
        XCTAssertEqual(open.title, "Open in Browser")
        XCTAssertEqual(open.perform(ActionContext(item: top.item, query: "w cats", host: h.actionHost)), .dismiss)
        guard case .openURL(let url)? = h.actionHost.effects.last else { return XCTFail("expected a link") }
        XCTAssertEqual(url.host, "en.wikipedia.org")
        XCTAssertTrue(url.absoluteString.contains("cats"), url.absoluteString)
        XCTAssertEqual(h.actionHost.effects.count, 1, "recorded only: nothing was opened")
        // The keyword does not take the field: an application whose name starts with the text wins.
        let bare = h.rows("w")
        XCTAssertEqual(bare.first?.item.kind, .app, summary(bare))
        XCTAssertEqual(bare.first?.item.title, "WhatsApp")
        // The engine whose name starts with the letter is offered under the results, in the
        // fallback tier, as a row that Tab takes into its scope (SPEC 16).
        let hint = try XCTUnwrap(bare.firstIndex { $0.item.title == "Wikipedia" }, summary(bare))
        XCTAssertEqual(bare[hint].item.subtitle, "Search Wikipedia")
        XCTAssertEqual(bare[hint].pin, PinLevel.fallback)
        XCTAssertEqual(bare[hint].item.scopeEntry?.keyword, "w")
        XCTAssertEqual(bare[hint].item.scopeEntry?.text, "")
        XCTAssertTrue(bare[..<hint].allSatisfy { $0.pin > PinLevel.fallback }, "under every real result")
        // Another engine by its keyword, with the text passed on exactly.
        XCTAssertEqual(h.top("yt lo-fi beats")?.title, "Search YouTube for “lo-fi beats”")
    }

    func testAWebAddressOpensInTheBrowser() throws {
        let rows = h.rows("example.com")
        let top = try XCTUnwrap(rows.first)
        XCTAssertEqual(top.item.title, "Open example.com", summary(rows))
        XCTAssertEqual(top.item.kind, .webSearch)
        XCTAssertEqual(top.item.payload.url?.absoluteString, "https://example.com")
        _ = try XCTUnwrap(h.actions(for: top.item, query: "example.com").first)
            .perform(ActionContext(item: top.item, query: "example.com", host: h.actionHost))
        XCTAssertEqual(h.actionHost.effects, [.openURL(URL(string: "https://example.com")!)])
        // The title names the host; the address is opened as typed.
        XCTAssertEqual(h.top("localhost:3000")?.title, "Open localhost")
        XCTAssertEqual(h.top("localhost:3000")?.payload.url?.absoluteString, "http://localhost:3000")
    }

    func testTheClipboardHistory() throws {
        // The word finds the two commands by name; the keyword lists what was copied, newest first.
        let named = h.rows("clip")
        XCTAssertEqual(named.prefix(2).map(\.item.title), ["Show Clipboard History", "Clear Clipboard History"], summary(named))
        XCTAssertEqual(named.prefix(2).map(\.item.kind), [ClipboardProvider.commandKind, ClipboardProvider.commandKind])
        let listed = h.rows("clip ")
        XCTAssertEqual(listed.filter { $0.item.kind == .clipboard }.map(\.item.title), AppHarness.clipboardCopies.reversed(), summary(listed))
        XCTAssertEqual(listed.first?.pin, PinLevel.answer, "asked for by keyword: above what else answers the text")
        // Filtered by what follows the keyword.
        let found = try XCTUnwrap(h.rows("clip meet").first)
        XCTAssertEqual(found.item.title, "Meeting moved to Thursday at 10")
        XCTAssertTrue(found.item.subtitle.contains("Fixture Browser"), "where it was copied: \(found.item.subtitle)")
        // Return puts it back on the clipboard: one write through the host, recorded here.
        let copy = try XCTUnwrap(h.actions(for: found.item, query: "clip meet").first)
        XCTAssertEqual(copy.title, "Copy Text")
        XCTAssertEqual(copy.perform(ActionContext(item: found.item, query: "clip meet", host: h.actionHost)), .dismiss)
        XCTAssertEqual(h.actionHost.effects, [.copy("Meeting moved to Thursday at 10")])
        // The long word is the same keyword.
        XCTAssertEqual(h.rows("clipboard ").filter { $0.item.kind == .clipboard }.count, 3)
    }

    /// The typical queries of the first nine modules, with the four new ones registered and
    /// switched on beside them: the first row is what it was.
    func testTheEarlierTypicalQueriesAreUndisturbed() {
        XCTAssertEqual(h.top("saf")?.title, "Safari")
        XCTAssertEqual(h.rows("2+2").map(\.item.title), ["4"], "an answer and nothing else: no web search under a sum")
        XCTAssertEqual(h.top("100 usd in eur")?.title, "50.00 EUR")
        XCTAssertEqual(h.top("bluetooth")?.title, "Bluetooth")
        XCTAssertEqual(h.rows("lock").prefix(3).map(\.item.kind), [.app, .systemCommand, .settingsPane])
        XCTAssertTrue(h.rows(":smile").allSatisfy { $0.item.kind.rawValue == "emoji" })
        XCTAssertEqual(h.top("ask why is the sky blue?")?.title, "Ask Claude: why is the sky blue?")
        XCTAssertEqual(h.top("quit")?.title, "Quit All Other Apps")
        XCTAssertEqual(h.rows("12*3").map(\.item.title), ["36"])
        XCTAssertNil(h.rows("1e").first { $0.item.kind == .calculation }, "never 2.718…")
        XCTAssertNil(h.rows("50% off").first { $0.item.kind == .calculation }, "never 0.5")
    }

    /// Text the calculator reads as maths gets no web search under it, whether or not there is
    /// an answer yet (MonocleCalc's `MathsDetecting`, asked by MonocleWebSearch): a sum, a
    /// number in scientific notation, a conversion or a percentage being typed does not flash
    /// "Search Google for …" on the keys before its answer.
    func testNoWebSearchUnderMathsBeingTyped() throws {
        XCTAssertNotNil(h.registrar.service(MathsDetecting.self), "MonocleCalc publishes the detector")
        var keys: [String] = []
        for sum in ["12*3", "1e3*2", "1e-3*2", "2.5e+4", "50% off 80", "sqrt(16)", "(2+3)*4", "5 km in miles", "72 f to c", "2^10"] {
            for n in 1...sum.count { keys.append(String(sum.prefix(n))) }
        }
        keys += ["1e", "2e", "1e-", "50% off", "20% of", "5 km", "5 km in", "100 usd", "100 usd in", "100 usd in eur", "2 e", "3 mod"]
        for typed in keys where h.registrar.service(MathsDetecting.self)!.readsAsMaths(typed.trimmingCharacters(in: .whitespaces)) {
            let rows = h.rows(typed)
            XCTAssertFalse(rows.contains { $0.item.kind == .webSearch }, "a web search under \"\(typed)\": \(summary(rows))")
        }
        // Each of these is maths to the calculator, answered or not.
        for typed in ["1e", "1e3", "1e3*", "1e3*2", "50% off", "50% off 80", "5 km", "sqrt(16", "100 usd in", "12*", "2 e"] {
            XCTAssertTrue(h.registrar.service(MathsDetecting.self)!.readsAsMaths(typed), typed)
            XCTAssertFalse(h.rows(typed).contains { $0.item.kind == .webSearch }, typed)
        }
        // Ordinary text that happens to hold numbers is still searched for, and so is anything
        // typed after a web keyword.
        for typed in ["3d printer", "10 downing street", "iphone 17", "v2", "safari 2+2"] {
            XCTAssertTrue(h.rows(typed).contains { $0.item.title == "Search Google for “\(typed)”" }, typed)
        }
        XCTAssertEqual(h.top("g 2+2")?.title, "Search Google for “2+2”")
        // With the calculator switched off nothing is maths any more: the sum is searched for.
        h.settings.update { settings in
            var calc = settings.modules["Calc"]?.objectValue ?? [:]
            calc["enabled"] = .bool(false)
            settings.modules["Calc"] = .object(calc)
        }
        XCTAssertEqual(h.rows("sqrt(16)").map(\.item.title), ["Search Google for “sqrt(16)”"])
    }

    // MARK: Staying quiet

    /// Providers behind a keyword say nothing without it, also for text that their items contain.
    func testTheNewKeywordScopedProvidersStaySilentWithoutTheirKeyword() {
        for text in ["meeting", "meeting moved", "thursday", "0xdeadbeef", "tickets", "s", "sa", "budget", "wikipedia cats", "wcats",
                     "youtube", "cats", "garden shed"] {
            let rows = h.rows(text)
            XCTAssertFalse(rows.contains { $0.item.kind == .clipboard }, "a clipboard item for \"\(text)\": \(summary(rows))")
            // Without a keyword the only web rows among the real results are the engines
            // themselves ("youtube" offers YouTube, SPEC 16); every search is in the fallback
            // tier under everything else.
            for row in rows where row.item.kind == .webSearch && !row.item.id.key.hasPrefix("engine:") {
                XCTAssertEqual(row.pin, PinLevel.fallback, "\"\(text)\": \(row.item.title) is among the real results")
            }
            for row in rows where row.item.id.key.hasPrefix("engine:") {
                XCTAssertNil(row.item.payload.url, "\"\(text)\": an engine row opens nothing by itself")
                XCTAssertNotNil(row.item.scopeEntry, "\"\(text)\": \(row.item.title)")
            }
            XCTAssertFalse(rows.contains { $0.item.title.hasPrefix("Search Wikipedia for") }, "\"\(text)\"")
        }
        // The fallback is one row, and it is last.
        let rows = h.rows("garden shed")
        XCTAssertEqual(rows.filter { $0.item.kind == .webSearch }.map(\.item.title), ["Search Google for “garden shed”"])
        XCTAssertEqual(rows.last?.item.kind, .webSearch)
        // The clipboard commands answer to their names from two letters on, never to one.
        XCTAssertFalse(h.rows("c").contains { $0.item.kind == ClipboardProvider.commandKind })
        // The folder keywords hand the field to file search alone.
        for text in ["~/", "~/Documents/", "~/Documents/bud", "/"] {
            let rows = h.rows(text)
            XCTAssertTrue(rows.allSatisfy { $0.item.id.provider == FilesProvider.providerID }, "\"\(text)\": \(summary(rows))")
        }
    }

    /// A fresh installation: file search and the clipboard history are off, and while they are
    /// off neither module reads anything, lists anything or claims a keyword.
    func testWithTheSwitchesOffNothingOfTheUsersIsReadOrListed() async throws {
        let fresh = await AppHarness(fileSearch: false, clipboardHistory: false)
        defer { fresh.remove() }
        fresh.home.makeStandardTree(now: AppHarness.now)             // files exist; nobody may look
        fresh.clipboardFakes.pasteboard.put(text: "copied while the history is off")
        fresh.clipboardFakes.scheduler.fire()
        fresh.pipeline.launcherDidShow()
        fresh.registrar.reindexAll()

        let files = try XCTUnwrap(fresh.files), index = try XCTUnwrap(fresh.registrar.service(IndexStatusSource.self))
        XCTAssertFalse(index.isEnabled)
        XCTAssertFalse(files.isActive)
        XCTAssertEqual(index.indexFolders, [])
        XCTAssertEqual(fresh.clipboardFakes.pasteboardsMade.value, 0, "no pasteboard object exists while the history is off")
        XCTAssertEqual(fresh.clipboardFakes.pasteboard.reads, 0)
        for text in ["budget", "garden", "b", "clip ", "clip", "clipboard ", "clear clip", "~/", "/"] {
            let rows = fresh.rows(text)
            XCTAssertFalse(rows.contains { [.file, .folder, .clipboard, ClipboardProvider.commandKind].contains($0.item.kind) },
                           "\"\(text)\": \(summary(rows))")
        }
        let keywords = Set(fresh.registrar.providers.flatMap(\.keywords).map(\.prefix))
        XCTAssertFalse(keywords.contains("~/") || keywords.contains("/"), "the folder keywords belong to file search only while it is on")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.storage.moduleDirectory("Files").path), "no index was written")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.storage.moduleDirectory("Clipboard").path), "no history was written")
        // Everything else works as ever.
        XCTAssertEqual(fresh.top("saf")?.title, "Safari")
        XCTAssertEqual(fresh.rows("2+2").map(\.item.title), ["4"])

        // Switched on while the app runs (the Index tab's box; the status menu's Clipboard
        // History): the rows and the keywords are there without a relaunch.
        fresh.settings.update { $0.indexedFolders = FixtureHome.standardFolders }
        index.setEnabled(true)
        await fresh.settleFiles()
        XCTAssertTrue(files.isActive)
        XCTAssertEqual(fresh.top("budget")?.title, "Budget 2026.xlsx")
        XCTAssertTrue(fresh.rows("~/Projects/").contains { $0.item.title == "Garden Shed" }, "the keyword reached the pipeline")
        XCTAssertEqual(index.indexFolders.map(\.path), FixtureHome.standardFolders)

        let menu = try XCTUnwrap(fresh.registrar.menuCommands.first { $0.title == "Clipboard History" })
        XCTAssertEqual(menu.isChecked?(), false)
        menu.run()
        XCTAssertEqual(menu.isChecked?(), true)
        XCTAssertEqual(fresh.rows("clip ").filter { $0.item.kind == .clipboard }.count, 0, "what was copied before is never recorded")
        fresh.clipboardFakes.copy("copied after switching on")
        XCTAssertEqual(fresh.rows("clip ").first?.item.title, "copied after switching on")

        // And off again: the rows go, the snapshot and the keywords with them.
        index.setEnabled(false)
        XCTAssertEqual(fresh.rows("budget").filter { $0.item.kind == .file }.count, 0)
        XCTAssertFalse(fresh.rows("~/Projects/").contains { $0.item.kind == .folder })
        XCTAssertEqual(fresh.settings.settings.indexedFolders, FixtureHome.standardFolders, "the folder list is kept for next time")
    }

    // MARK: Browse Into

    /// A folder row, Tab, Browse Into: the folder's path goes into the field and file search
    /// lists what is in it, filtered by what is typed after it. End to end through the launcher:
    /// MonocleActions' action, the launcher's `.setQuery`, the keyword router and MonocleFiles.
    func testBrowseIntoAFolderFromItsRow() throws {
        let icons = IconCache(renderer: { icon, px in fixtureTile("\(icon)", px) })
        let c = LauncherController(theme: .fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline, actions: h.registrar.actions,
                                   icons: icons, actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.type("garden")
        XCTAssertEqual(c.selectedItem?.title, "Garden Shed")
        c.handle(.tab)
        let titles = c.shownActions.map(\.title)
        XCTAssertEqual(titles.first, "Open")
        let browse = try XCTUnwrap(titles.firstIndex(of: "Browse Into"), "\(titles)")
        XCTAssertEqual(titles.last, "Move to Trash")
        for _ in 0..<browse { c.handle(.down) }
        c.handle(.returnKey)

        // Back in the results, with the folder's path in the field and its contents listed.
        XCTAssertEqual(c.mode, .results)
        XCTAssertTrue(c.content.text.hasSuffix("/Projects/Garden Shed/"), c.content.text)
        XCTAssertEqual(Set(c.results.map(\.item.title)), ["plan.txt", "timber-list.csv"])
        XCTAssertTrue(c.results.allSatisfy { $0.item.id.provider == FilesProvider.providerID }, "the folder keyword is file search's alone")
        XCTAssertEqual(h.actionHost.effects, [], "browsing opens nothing")
        // Typing on filters the folder.
        c.type(c.content.text + "tim")
        XCTAssertEqual(c.results.map(\.item.title), ["timber-list.csv"])
        // The same folder written with the home folder as "~".
        XCTAssertEqual(Set(h.titles("~/Projects/Garden Shed/")), ["plan.txt", "timber-list.csv"])
        XCTAssertEqual(Set(h.titles("~/Projects/")), ["Garden Shed", "Kitchen", "Zeppelin"])
        XCTAssertEqual(h.titles("~/Projects/zep"), ["Zeppelin"])
        // Browsing is not a pick: nothing was learned from it.
        XCTAssertEqual(h.learning?.learnedPicks().count, 0)
    }

    // MARK: Learning

    private func launcher(over harness: AppHarness) -> LauncherController {
        LauncherController(theme: .fallback, visibleRows: 9, scale: 2, pipeline: harness.pipeline, actions: harness.registrar.actions,
                           icons: IconCache(renderer: { icon, px in fixtureTile("\(icon)", px) }), actionHost: harness.actionHost,
                           clock: harness.clock, settleDelay: 0)
    }

    /// SPEC 5 and 13, with the real modules: type "ch", Chess is first; arrow down to Google
    /// Chrome and press Return; "ch" then ranks Chrome higher, and after the same pick twice
    /// running it is pinned to row 0. Forget Learned Pick (in the Tab list) takes it back.
    func testChessAndChromeTheLauncherLearnsWhatChMeans() async throws {
        let world = await AppHarness(appNames: fixtureAppNames + ["Google Chrome", "Chrome Remote Desktop", "Charts"])
        defer { world.remove() }
        let c = launcher(over: world)
        c.onRequestHide = { c.reset() }
        let ranker = try XCTUnwrap(world.learning)
        func titles(_ text: String) -> [String] { world.rows(text).prefix(4).map(\.item.title) }
        func chrome(_ text: String) -> Candidate? { world.rows(text).first { $0.item.title == "Google Chrome" } }

        XCTAssertEqual(titles("ch").first, "Chess")
        let before = try XCTUnwrap(chrome("ch"))
        XCTAssertGreaterThan(world.rows("ch").firstIndex { $0.item.title == "Google Chrome" } ?? 0, 0)

        // The first pick: found with the arrow key, opened with Return.
        c.type("ch")
        XCTAssertEqual(c.selectedItem?.title, "Chess")
        while c.selectedItem?.title != "Google Chrome" { c.handle(.down) }
        c.handle(.returnKey)
        XCTAssertEqual(world.actionHost.effects, [.open(URL(fileURLWithPath: "/Fixtures/Applications/Google Chrome.app"))],
                       "recorded only: nothing was launched")
        let once = try XCTUnwrap(chrome("ch"))
        XCTAssertGreaterThan(once.score, before.score, "one pick: a boost on the text score")
        XCTAssertEqual(once.pin, PinLevel.none, "not an override yet")
        XCTAssertEqual(titles("ch").first, "Google Chrome", "one pick already lifts it over Chess (72 against 64)")

        // The same pick again (it is on row 0 now): the override.
        c.type("ch")
        XCTAssertEqual(c.selectedItem?.title, "Google Chrome")
        c.handle(.returnKey)
        XCTAssertEqual(chrome("ch")?.pin, PinLevel.learned)
        XCTAssertEqual(titles("ch").first, "Google Chrome")
        XCTAssertEqual(titles("Ch ").first, "Google Chrome", "\"Ch \" is the same abbreviation")
        // Neighbouring texts get a weaker boost and no pin; unrelated texts get nothing.
        XCTAssertEqual(chrome("chr")?.pin, PinLevel.none)
        XCTAssertEqual(titles("che").first, "Chess")
        XCTAssertEqual(titles("saf").first, "Safari")
        // An inline answer is not displaced by it, and other providers' rows are unchanged.
        XCTAssertEqual(world.rows("2+2").map(\.item.title), ["4"])
        // The settings page lists it; the store is written by the (hand-run) debounce.
        let page = try XCTUnwrap(world.registrar.settingsPanes.first { $0.id == "Learning" })
        XCTAssertTrue(page.fields().contains { $0.label == "ch → Google Chrome" }, "\(page.fields().map(\.label))")
        XCTAssertGreaterThan(world.learningScheduler.pendingCount, 0, "a save is waiting; no timer ran in the test")
        world.learningScheduler.runAll()
        XCTAssertTrue(FileManager.default.fileExists(atPath: world.storage.moduleDirectory("Learning").appendingPathComponent("learning.json").path))

        // Forget Learned Pick is in the Tab list of that row, and only of that row.
        c.type("ch")
        c.handle(.tab)
        let list = c.shownActions.map(\.title)
        XCTAssertEqual(list.first, "Open")
        let forget = try XCTUnwrap(list.firstIndex(of: "Forget Learned Pick"), "\(list)")
        XCTAssertEqual(c.shownActions[forget].subtitle, "Stops ranking this result higher for “ch”")
        for _ in 0..<forget { c.handle(.down) }
        c.handle(.returnKey)
        XCTAssertEqual(c.mode, .results, "the launcher stays open, back in the results")
        XCTAssertEqual(titles("ch").first, "Chess", "as before the two picks")
        XCTAssertEqual(chrome("ch")?.score, before.score)
        XCTAssertFalse(ranker.hasMemory(of: before.item.id, query: "ch"))
        let chess = try XCTUnwrap(world.top("ch"))
        XCTAssertFalse(world.actions(for: chess, query: "ch").contains { $0.title == "Forget Learned Pick" }, "nothing to forget for Chess")
    }

    /// Learning applies to files, folders and web searches as to applications; answers and
    /// clipboard rows are never learned.
    func testLearningAcrossTheOtherProviders() throws {
        let ranker = try XCTUnwrap(h.learning)
        func pick(_ title: String, for text: String, file: StaticString = #filePath, line: UInt = #line) {
            let rows = h.rows(text)
            guard let i = rows.firstIndex(where: { $0.item.title == title }) else {
                return XCTFail("no row \(title) for \(text): \(summary(rows))", file: file, line: line)
            }
            h.pipeline.recordPick(item: rows[i].item, position: i, actionID: .open, queryText: text, date: h.clock.now())
        }
        func old(_ text: String) -> Candidate? { h.rows(text).first { $0.item.title == "Budget 2025.xlsx" } }
        let base = (bud: old("bud")?.score ?? 0, bu: old("bu")?.score ?? 0, bx: old("bx")?.score ?? 0)
        // The older budget, picked twice running for "bud", comes before the newer one.
        XCTAssertEqual(h.top("bud")?.title, "Budget 2026.xlsx")
        pick("Budget 2025.xlsx", for: "bud")
        pick("Budget 2025.xlsx", for: "bud")
        XCTAssertEqual(h.top("bud")?.title, "Budget 2025.xlsx")
        XCTAssertEqual(h.rows("bud").first?.pin, PinLevel.learned)
        // The text next to it gets a weaker boost and no pin (SPEC 13); a text that is not on
        // the way to "bud" gets none.
        let exact = (old("bud")?.score ?? 0) - base.bud, near = (old("bu")?.score ?? 0) - base.bu
        XCTAssertGreaterThan(near, 0)
        XCTAssertLessThan(near, exact)
        XCTAssertEqual(old("bu")?.pin, PinLevel.none)
        XCTAssertEqual((old("bx")?.score ?? 0) - base.bx, 0)
        // A web search by keyword is remembered for its text.
        pick("Search Wikipedia for “cats”", for: "w cats")
        XCTAssertTrue(ranker.learnedPicks().contains { $0.query == "w cats" })
        // An answer and a clipboard row are not something to learn.
        let count = ranker.learnedPicks().count
        pick("4", for: "2+2")
        pick("0xDEADBEEF", for: "clip ")
        XCTAssertEqual(ranker.learnedPicks().count, count)
        XCTAssertEqual(h.rows("clip ").filter { $0.item.kind == .clipboard }.map(\.item.title), AppHarness.clipboardCopies.reversed(),
                       "the history stays newest first whatever was picked")
        // Texts that have nothing to do with what was learned are as they were.
        XCTAssertEqual(h.top("saf")?.kind, .app)
        XCTAssertEqual(h.top("bl")?.kind, .app)
        XCTAssertEqual(h.top("bluetooth")?.title, "Bluetooth")
    }

    // MARK: The settings side

    /// The File Search tab, the Folders page of the Index & Keywords window and the first-run
    /// step reach file search through `IndexStatusSource` alone: the real MonocleFiles behind
    /// the real controls, over the made-up home folder. The tab and the page share one relay of
    /// the index's changes, as in the app.
    func testTheIndexTabDrivesTheRealFileSearch() async throws {
        let fresh = await AppHarness(fileSearch: false, clipboardHistory: false)
        defer { fresh.remove() }
        fresh.home.makeStandardTree(now: AppHarness.now)
        let source = try XCTUnwrap(fresh.registrar.service(IndexStatusSource.self))
        var opened: [URL] = []
        let home = fresh.home.path
        let relay = IndexChangeRelay()
        let tab = IndexPaneViewController(services: .init(
            store: fresh.settings, indexStatus: { source }, relay: relay, locale: Locale(identifier: "en_US"), manageFolders: {}))
        tab.activate()
        defer { tab.deactivate() }
        let folders = FoldersPageModel(services: FoldersPageServices(
            store: fresh.settings, indexStatus: { source }, relay: relay, chooser: NoFolders(), openURL: { opened.append($0) },
            clock: fresh.clock, home: home, locale: Locale(identifier: "en_US")))
        folders.activate()
        defer { folders.deactivate() }
        XCTAssertFalse(tab.model.isEnabled)
        XCTAssertEqual(tab.model.summary, IndexPaneModel.offMessage)

        // The first-run step: untick Desktop and Downloads' neighbours, keep Documents, Done.
        let step = FileSearchStepModel(services: .init(store: fresh.settings, index: { source }, home: home))
        XCTAssertEqual(step.ticks, [true, true, true, false, false])
        step.setTick(0, false)                                          // Desktop off
        step.setTick(2, false)                                          // Downloads off
        XCTAssertFalse(source.isEnabled, "nothing is read while the user is choosing")
        XCTAssertEqual(fresh.rows("budget").filter { $0.item.kind == .file }.count, 0)
        step.apply()                                                    // Done
        XCTAssertTrue(source.isEnabled)
        XCTAssertEqual(fresh.settings.settings.indexedFolders, ["~/Documents"])
        await fresh.settleFiles()
        XCTAssertEqual(fresh.top("budget")?.title, "Budget 2026.xlsx")
        XCTAssertNil(fresh.rows("garden").first { $0.item.kind == .folder }, "Projects was not chosen")
        // The tab and the page followed: the box is ticked and the folder has its count.
        XCTAssertTrue(tab.model.isEnabled)
        XCTAssertTrue(folders.isEnabled)
        XCTAssertEqual(folders.rows.map(\.title), ["~/Documents"])
        XCTAssertTrue(folders.rows[0].detail.hasPrefix("9 items"), folders.rows[0].detail)
        XCTAssertTrue(folders.canRescan)
        // Adding a folder on the page reaches the index; a folder that does not exist says so.
        folders.add(paths: [fresh.home.path + "/Projects", fresh.home.path + "/Nowhere"])
        await fresh.settleFiles()
        XCTAssertEqual(fresh.top("garden")?.title, "Garden Shed")
        XCTAssertEqual(folders.rows.map(\.title), ["~/Documents", "~/Projects", "~/Nowhere"])
        XCTAssertEqual(folders.rows[2].badge?.text, "Not Found")
        XCTAssertEqual(folders.rows[2].toolTip, "Folder not found")
        XCTAssertTrue(tab.model.summary.contains("in 3 folders."), "the tab's summary followed: \(tab.model.summary)")
        // The switch on the tab turns it off again; the folders stay listed.
        tab.model.setFileSearch(false)
        XCTAssertFalse(source.isEnabled)
        XCTAssertEqual(fresh.rows("budget").filter { $0.item.kind == .file }.count, 0)
        XCTAssertEqual(fresh.settings.settings.indexedFolders.count, 3)
        XCTAssertEqual(opened, [], "nothing was opened")
    }
}

/// A folder chooser that is never asked (the test adds folders by path).
@MainActor
private final class NoFolders: FolderChooser {
    func chooseFolders(attachedTo window: NSWindow?, completion: @escaping @MainActor ([URL]) -> Void) { completion([]) }
    func chooseFoldersToExclude(attachedTo window: NSWindow?, startingIn directory: URL?,
                                completion: @escaping @MainActor ([URL]) -> Void) { completion([]) }
}
