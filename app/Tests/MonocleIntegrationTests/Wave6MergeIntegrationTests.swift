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
        // A's filing rows on a project too (a repository is a folder), together and in A's order.
        let titles = projectList.map(\.title)
        let move = try XCTUnwrap(titles.firstIndex(of: "Move to\u{2026}"), "\(titles)")
        XCTAssertEqual(Array(titles[move...].prefix(3)), ["Move to\u{2026}", "Copy to\u{2026}", "Make Alias in\u{2026}"],
                       "\(titles)")
        XCTAssertEqual(projectList.first { $0.title == "Show in Finder" }?.icon, .symbol("folder"),
                       "the same icon as on a folder row")
    }

    func testMoveToOnAProjectFilesItsFolderNeverIntoItself() throws {
        let project = try XCTUnwrap(h.rows("api").first { $0.item.kind == .project }?.item)
        let source = try XCTUnwrap(project.payload.fileURL)
        let move = try XCTUnwrap(list(for: project, query: "api").first { $0.title == "Move to\u{2026}" })
        guard case .showActions(_, let destinations) = move.perform(ActionContext(item: project, query: "api", host: h.actionHost)) else {
            return XCTFail("Move to… opens the destination list")
        }
        let titles = destinations.map(\.title)
        XCTAssertTrue(titles.contains("Invoices"), "\(titles)")
        XCTAssertFalse(titles.contains("api") || titles.contains(".git"), "never the project or a folder inside it: \(titles)")
        let invoices = try XCTUnwrap(destinations.first { $0.title == "Invoices" })
        h.actionHost.effects.removeAll()
        _ = invoices.perform(ActionContext(item: project, query: "api", host: h.actionHost))
        guard case .file(let operation, let items, let folder)? = h.actionHost.effects.first else {
            return XCTFail("a filing: \(h.actionHost.effects)")
        }
        XCTAssertEqual(operation, .move)
        XCTAssertEqual(items.map(\.source.path), [source.path])
        XCTAssertEqual(folder.lastPathComponent, "Invoices")
    }

    func testMovingTheProjectWithinMonocleMovesItsRowAtOnce() async throws {
        let files = try XCTUnwrap(h.files)
        let project = try XCTUnwrap(h.rows("api").first { $0.item.kind == .project }?.item)
        let source = try XCTUnwrap(project.payload.fileURL)
        let destination = source.deletingLastPathComponent().appendingPathComponent("Invoices/api", isDirectory: true)
        // The catalogue only (as Move to… does it, before the file-system report arrives).
        files.applyMove(from: source, to: destination)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        let moved = h.rows("api").filter { $0.item.kind == .project }.map(\.item.id.key)
        XCTAssertEqual(moved, [destination.path], "the project row is at its new place, not the old")
        XCTAssertFalse(h.rows("api").contains { $0.item.kind == .folder }, "and its folder row stays hidden")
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

    // MARK: A repository in the recent items (C x D)

    private func apiRows() throws -> (project: Item, folderID: ItemID) {
        let project = try XCTUnwrap(h.rows("api").first { $0.item.kind == .project }?.item)
        XCTAssertFalse(h.rows("api").contains { $0.item.kind == .folder }, "search lists the repository as a project only")
        return (project, ItemID(provider: "files", key: project.id.key))
    }

    private func recentTitles(_ ranker: LastUsedRanker) -> [String] {
        let pipeline = QueryPipeline(providers: h.registrar.providers, ranker: ranker)
        return pipeline.recentItems(limit: 8).map { "\($0.id.provider.rawValue) \($0.kind.rawValue) \($0.title)" }
    }

    func testARepositoryUsedAsAFolderIsItsProjectRowInTheRecentItems() throws {
        let (_, folderID) = try apiRows()
        let ranker = LastUsedRanker()
        ranker.recent = [folderID]
        XCTAssertEqual(recentTitles(ranker), ["projects project api"], "not the folder row search hides, and not dropped")
    }

    func testARepositoryUsedAsBothRowsIsListedOnceWhereItsNewerUseIs() throws {
        let (project, folderID) = try apiRows()
        let safari = try XCTUnwrap(h.rows("safari").first?.item)
        let ranker = LastUsedRanker()
        ranker.recent = [folderID, safari.id, project.id]
        XCTAssertEqual(recentTitles(ranker), ["projects project api", "apps app Safari"])
        ranker.recent = [safari.id, project.id, folderID]
        XCTAssertEqual(recentTitles(ranker), ["apps app Safari", "projects project api"])
    }

    func testWithProjectsOffTheRepositoryIsAFolderInTheRecentItemsAgain() throws {
        let (_, folderID) = try apiRows()
        let files = try XCTUnwrap(h.files)
        files.hidesRepositoryFolderRows = false
        let ranker = LastUsedRanker()
        ranker.recent = [folderID]
        XCTAssertEqual(recentTitles(ranker), ["files folder api"])
    }

    func testRemoveFromRecentsOnTheProjectForgetsTheFoldersUseToo() throws {
        let (project, folderID) = try apiRows()
        let learning = try XCTUnwrap(h.learning)
        let folder = Item(id: folderID, kind: .folder, title: "api")
        // Filed into as a folder ('monocle.dest'), then picked as the project.
        learning.recordPick(PickEvent(query: "api", item: folder, position: 0, topItemID: nil, actionID: .open, date: h.clock.now()))
        h.clock.advance(by: 5)
        XCTAssertEqual(h.pipeline.recentItems(limit: 8).map(\.id), [project.id], "only the folder's use: shown as the project")
        XCTAssertTrue(list(for: project, query: "").contains { $0.title == "Remove from Recents" },
                      "offered on the project row the folder's use lists")
        learning.recordPick(PickEvent(query: "api", item: project, position: 0, topItemID: nil, actionID: .open, date: h.clock.now()))
        XCTAssertEqual(h.pipeline.recentItems(limit: 8).map(\.id), [project.id], "both uses: one row")
        let remove = try XCTUnwrap(list(for: project, query: "").first { $0.title == "Remove from Recents" })
        _ = remove.perform(ActionContext(item: project, query: "", host: h.actionHost, listing: true))
        XCTAssertEqual(h.pipeline.recentItems(limit: 8).map(\.id), [], "neither use is left to list it")
    }

    // MARK: A shortcut's background failure over kept input (C x D)

    func testAShortcutThatFailsAfterThePanelHidWithKeptInputShowsOnTheNextShowOverIt() async throws {
        let (c, shortcuts) = try recentsLauncher()
        let send = try XCTUnwrap(h.registrar.service(SubjectInputTarget.self) as? ShortcutsSendTarget)
        c.keepInput = .standard
        shortcuts.install([resize])
        h.shortcutsRunner.result = .failure("Timed out after 60 seconds")
        c.type("resize")
        XCTAssertEqual(c.selectedItem?.kind, .shortcut, "\(c.results.map(\.item.title))")
        c.handle(.returnKey)                        // runs it; the panel hides, the input is kept
        await send.runs.lastRun?.value
        XCTAssertTrue(shortcuts.notices.notices.isEmpty, "the failure went to the launcher, not to an empty-field row")
        show(c)
        XCTAssertEqual(c.notice?.message, "\u{201C}Resize Images\u{201D} failed: Timed out after 60 seconds",
                       "the failure shows over the kept input")
        XCTAssertEqual(c.shownActions.map(\.title), ["Open in Shortcuts"], "its fix is the one row")
        c.handle(.escape)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.content.text, "resize", "Escape goes back to the kept input")
        c.reset()
        show(c)
        XCTAssertNil(c.notice, "shown once")
    }

    func testAShortcutsFailureFixOpensItInShortcuts() async throws {
        let (c, shortcuts) = try recentsLauncher()
        let send = try XCTUnwrap(h.registrar.service(SubjectInputTarget.self) as? ShortcutsSendTarget)
        shortcuts.install([resize])
        h.shortcutsRunner.result = .failure("It ended with an error")
        c.type("resize")
        c.handle(.returnKey)
        await send.runs.lastRun?.value
        show(c)                                     // the empty field: over the recent items
        XCTAssertEqual(c.notice?.message, "\u{201C}Resize Images\u{201D} failed: It ended with an error")
        h.actionHost.effects.removeAll()
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects.compactMap { if case .openURL(let u) = $0 { return u.scheme } else { return nil } },
                       ["shortcuts"], "\(h.actionHost.effects)")
    }
}
