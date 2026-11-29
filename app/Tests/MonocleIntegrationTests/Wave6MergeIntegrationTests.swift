import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleSelection
@testable import MonocleShortcuts
@testable import MonocleUI

/// A ranker whose only memory is which items were used last (the recent items).
@MainActor
private final class LastUsedRanker: Ranker {
    var recent: [ItemID] = []
    func learnedItemIDs(for query: Query) -> [ItemID] { [] }
    func rerank(query: Query, candidates: inout [Candidate]) {}
    func recordPick(_ event: PickEvent) {}
    func forget(itemID: ItemID, query: String?) {}
    func hasMemory(of itemID: ItemID, query: String) -> Bool { false }
    func recentItemIDs(limit: Int) -> [ItemID] { Array(recent.prefix(limit)) }
}

/// Where the five Wave 6 streams meet with every module registered (SPEC 24, "Wave 6 as
/// merged"): no action list shows a row twice now that A (filing), B (held text), C (search
/// words, abbreviations) and D (projects, Shortcuts) all add to the same lists, and the new
/// keywords ("cc", "sc") cannot also become abbreviations.
@MainActor
final class Wave6MergeIntegrationTests: XCTestCase {
    private var h: AppHarness!

    override func setUp() async throws {
        h = await AppHarness(makeTree: { home in
            home.file("Work/Report.pdf")
            home.folder("Work/Invoices")
            home.file("Work/api/.git/HEAD")
            home.file("Work/api/Package.swift")
            return ["~/Work"]
        })
        await h.settleFiles()
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    override func tearDown() async throws { h.remove(); h = nil }

    private func assertNoRowTwice(_ list: [Action], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let titles = list.map(\.title)
        XCTAssertFalse(list.isEmpty, "\(what): no actions", file: file, line: line)
        XCTAssertEqual(titles.count, Set(titles).count, "\(what): a title twice in \(titles)", file: file, line: line)
        XCTAssertEqual(list.count, Set(list.map(\.id)).count, "\(what): an id twice in \(list.map(\.id.rawValue))",
                       file: file, line: line)
    }

    private func list(for item: Item, query: String) -> [Action] {
        h.registrar.actions.actions(for: ActionContext(item: item, query: query, host: h.actionHost, listing: true))
    }

    func testTheTabListsOfAFileAFolderAndAProjectShowEachRowOnce() throws {
        let file = try XCTUnwrap(h.rows("report").first { $0.item.kind == .file }?.item)
        let folder = try XCTUnwrap(h.rows("invoices").first { $0.item.kind == .folder }?.item)
        let project = try XCTUnwrap(h.rows("api").first { $0.item.kind == .project }?.item)
        let fileList = list(for: file, query: "report")
        assertNoRowTwice(fileList, "file")
        XCTAssertTrue(fileList.contains { $0.title == "Move to\u{2026}" }, "A's filing rows: \(fileList.map(\.title))")
        assertNoRowTwice(list(for: folder, query: "invoices"), "folder")
        let projectList = list(for: project, query: "api")
        assertNoRowTwice(projectList, "project")
        XCTAssertEqual(projectList.filter { $0.title.localizedCaseInsensitiveContains("Claude Code") }.count, 1,
                       "one Claude Code row: \(projectList.map(\.title))")
        XCTAssertEqual(projectList.filter { $0.title.hasPrefix("Quick Look") }.count, 1)
        XCTAssertLessThanOrEqual(projectList.filter { $0.title.hasPrefix("Open With") }.count, 1)
    }

    private func launcher() -> LauncherController {
        LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                           actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                           actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
    }

    func testTheHeldTextAndHeldFilesTabListsShowEachRowOnce() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher()
        send.session.liveSubject = { [weak c] in c?.subject }
        c.present(subject: InstantSendFixture.pickUp(text: "hello world", in: send))
        c.handle(.tab)
        assertNoRowTwice(c.shownActions, "held text")

        let files = [URL(fileURLWithPath: h.home.canonical + "/Work/Report.pdf"),
                     URL(fileURLWithPath: h.home.canonical + "/Work/Invoices", isDirectory: true)]
        let d = launcher()
        d.present(subject: InstantSendFixture.pickUp(files, in: send))
        d.handle(.tab)
        assertNoRowTwice(d.shownActions, "held files")
    }

    func testTheNewKeywordsCannotBeAbbreviations() throws {
        let file = try XCTUnwrap(h.rows("report").first { $0.item.kind == .file }?.item)
        let catalog = h.registrar.keywordCatalog
        XCTAssertNotNil(catalog.validateAbbreviation("cc", for: file.id), "\"cc\" is the Claude Code scope's keyword")
        XCTAssertNotNil(catalog.validateAbbreviation("sc", for: file.id), "\"sc\" is the Shortcuts scope's keyword")
    }

    // MARK: Shortcuts' rows on the empty field (D) and the recent items (C)

    /// A launcher over every registered provider, with recent items on, as the app has them.
    private func recentsLauncher() throws -> (LauncherController, ShortcutsProvider) {
        let shortcuts = try XCTUnwrap(h.shortcuts)
        let safari = try XCTUnwrap(h.rows("safari").first?.item)
        let ranker = LastUsedRanker()
        ranker.recent = [safari.id]
        let pipeline = QueryPipeline(providers: h.registrar.providers, ranker: ranker)
        for (kind, rank) in h.registrar.kindRanks { pipeline.kindRank[kind] = rank }
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.onRequestHide = { [unowned c] in c.reset() }
        c.showsRecentItems = true
        XCTAssertTrue(c.showsRecents)
        return (c, shortcuts)
    }

    /// The panel shows as the app shows it: `willShow`, then the providers' cue, whose index
    /// change (`ShortcutsProvider.launcherDidShow`) the app's provider host hands the launcher.
    private func show(_ c: LauncherController) {
        c.willShow()
        c.launcherDidShow()
        c.indexChanged(ShortcutsProvider.providerID)
    }

    private let resize = ShortcutEntry(name: "Resize Images", identifier: "6F9C1A2B-3D4E-4F50-8A61-7B8C9D0E1F23")

    func testAShortcutFailureWinsOverTheRecentItemsForItsShowThenTheyComeBack() throws {
        let (c, shortcuts) = try recentsLauncher()
        shortcuts.notices.postFailure(resize, reason: "Timed out after 60 seconds", runStartedAtShow: shortcuts.notices.showCount)
        c.reset()                                   // the panel hid when Return started the run
        show(c)
        XCTAssertFalse(c.showsRecents, "the failure is the empty field's own row")
        XCTAssertEqual(c.results.first?.item.kind, .shortcutFailure, "\(c.results.map(\.item.title))")
        XCTAssertEqual(c.results.first?.item.title, "\u{201C}Resize Images\u{201D} failed")
        c.reset()
        show(c)
        XCTAssertTrue(c.showsRecents, "gone on the show after: the recent items again")
        XCTAssertNil(c.selectedItem)
    }

    func testAShortcutResultPostedWhileThePanelIsUpReplacesTheRecentItems() throws {
        let (c, shortcuts) = try recentsLauncher()
        let started = shortcuts.notices.showCount
        show(c)                                     // opened again while the run goes on
        XCTAssertTrue(c.showsRecents)
        shortcuts.notices.postResult(resize, output: "3 images resized", runStartedAtShow: started)
        c.indexChanged(ShortcutsProvider.providerID)
        XCTAssertFalse(c.showsRecents)
        XCTAssertEqual(c.results.first?.item.kind, .shortcutResult, "\(c.results.map(\.item.title))")
    }
}
