import AppKit
import XCTest
import MonocleCore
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

/// Folder and project rows, for the ⌥Return rule (they are never handed Option by plain Return).
@MainActor
private final class FolderRows: Provider {
    let id: ProviderID = "folders"
    func query(_ query: Query, into results: inout [Candidate]) {
        if query.text.lowercased().hasPrefix("inv") {
            results.append(Candidate(item: Item(id: ItemID(provider: id, key: "/fixture/Invoices"), kind: .folder, title: "Invoices",
                                                payload: .file(URL(fileURLWithPath: "/fixture/Invoices", isDirectory: true))),
                                     score: 200))
        }
        if query.text.lowercased().hasPrefix("api") {
            results.append(Candidate(item: Item(id: ItemID(provider: id, key: "/fixture/api"), kind: .project, title: "api",
                                                payload: .file(URL(fileURLWithPath: "/fixture/api", isDirectory: true))),
                                     score: 200))
        }
    }
}

/// Where the five Wave 6 streams meet in the launcher (SPEC 24, "Wave 6 as merged"): ⌥Return
/// handing Option to the action (B's template switch over A's modifiers), and the one line
/// under the idle "Monocle" shared by C's recent items and E's relaunch hint and What's New.
@MainActor
final class Wave6MergeTests: XCTestCase {
    private let host = RecordingHost()
    /// The modifiers each run of a recording action was handed, in order.
    private var seen: [ActionModifiers] = []

    private func controller(ranker: any Ranker = PassthroughRanker()) -> LauncherController {
        let registry = sampleActions()
        registry.register(ClosureActionProvider(context: { [unowned self] _ in
            [Action(id: "act", title: "Act", isDefault: true) { ctx in self.seen.append(ctx.modifiers); return .keepOpen },
             Action(id: "list", title: "Folder Target", opensList: true) { ctx in
                 self.seen.append(ctx.modifiers); return .keepOpen }]
        }), for: [.app, .folder, .project])
        let c = LauncherController(theme: .fallback, visibleRows: 9, scale: 2,
                                   pipeline: QueryPipeline(providers: [SampleProvider(), FolderRows()], ranker: ranker),
                                   actions: registry, icons: IconCache(renderer: { i, p in syntheticIcon(i, p) }),
                                   actionHost: host, clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)),
                                   settleDelay: 0)
        c.onRequestHide = { [unowned c] in c.reset() }
        return c
    }

    // MARK: ⌥Return

    func testOptionReturnHandsOptionToTheActionAndPlainReturnDoesNot() {
        let c = controller()
        c.type("sa")
        c.optionReturn()
        c.handle(.returnKey)
        XCTAssertEqual(seen, [.option, []], "Option only for the ⌥Return, and it does not stick")
    }

    func testOptionReturnInAnActionListReachesTheSelectedAction() {
        let c = controller()
        c.type("sa")
        c.handle(.tab)
        XCTAssertEqual(c.mode, .actions)
        let i = try? XCTUnwrap(c.shownActions.firstIndex { $0.id == "act" })
        for _ in 0..<(i ?? 0) { c.handle(.down) }
        c.optionReturn()
        XCTAssertEqual(seen, [.option])
    }

    /// Only `sendSelection` files at once with Option; elsewhere a folder row or an action that
    /// opens a list (a held subject's folder target) gets a plain Return.
    func testOptionReturnOnAFolderRowOrAListOpeningActionIsAPlainReturn() {
        let c = controller()
        c.type("inv")
        XCTAssertEqual(c.selectedItem?.kind, .folder)
        c.optionReturn()
        XCTAssertEqual(seen, [[]], "a folder row: no Option")
        c.handle(.tab)
        let i = c.shownActions.firstIndex { $0.id == "list" } ?? 0
        for _ in 0..<i { c.handle(.down) }
        c.optionReturn()
        XCTAssertEqual(seen, [[], []], "an action that opens a list: no Option")
        c.reset()
        c.type("api")
        XCTAssertEqual(c.selectedItem?.kind, .project)
        c.optionReturn()
        XCTAssertEqual(seen, [[], [], []], "a project is a folder too: no Option")
    }

    // MARK: A failure that arrived while hidden (A) on a show with kept input or recent items (C)

    private var report: NoticeUpdate?

    /// A launcher whose rows' default starts background work and keeps its reporter (A's filing).
    private func backgroundController(ranker: any Ranker = PassthroughRanker()) -> LauncherController {
        let registry = ActionRegistry()
        registry.register(ClosureActionProvider(context: { [unowned self] _ in
            [Action(id: "copy", title: "Copy", isDefault: true) { ctx in
                self.report = ctx.updateNotice
                return .notice(.success("Copying to Invoices"))
            }]
        }), for: [.app])
        let c = LauncherController(theme: .fallback, visibleRows: 9, scale: 2,
                                   pipeline: QueryPipeline(providers: [SampleProvider()], ranker: ranker),
                                   actions: registry, icons: IconCache(renderer: { i, p in syntheticIcon(i, p) }),
                                   actionHost: host, clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)),
                                   settleDelay: 0)
        c.onRequestHide = { [unowned c] in c.reset() }
        c.scheduleUndoExpiry = { _, _ in {} }
        return c
    }

    func testAMissedFailureShowsOverTheRecentItemsAndEscapeGoesBackToThem() throws {
        let ranker = LastUsedRanker()
        ranker.recent = [ItemID(provider: "sample", key: "Safari")]
        let c = backgroundController(ranker: ranker)
        c.showsRecentItems = true
        c.type("sa")
        c.handle(.returnKey)
        XCTAssertEqual(c.notice?.message, "Copying to Invoices")
        c.reset()                                   // hidden: the empty field, the recent items
        try XCTUnwrap(report)(.failure("Not enough space"))
        XCTAssertNil(c.notice)
        c.willShow()
        XCTAssertTrue(c.showsRecents)
        c.launcherDidShow()
        XCTAssertEqual(c.notice, .failure("Not enough space"), "the failure the panel missed")
        c.handle(.escape)
        XCTAssertEqual(c.mode, .results)
        XCTAssertTrue(c.showsRecents, "back to the recent items, nothing selected")
        XCTAssertNil(c.selectedItem)
    }

    func testAMissedFailureShowsOverKeptInputAndEscapeGoesBackToIt() throws {
        let c = backgroundController()
        c.keepInput = .always
        c.type("sa")
        c.handle(.returnKey)
        c.reset()                                   // hidden with the input kept
        try XCTUnwrap(report)(.failure("Not enough space"))
        c.willShow()
        c.launcherDidShow()
        XCTAssertEqual(c.notice, .failure("Not enough space"))
        c.handle(.escape)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.content.text, "sa", "the kept input is still there")
    }

    // MARK: The idle header's one line

    private func recentsController() -> LauncherController {
        let ranker = LastUsedRanker()
        ranker.recent = [ItemID(provider: "sample", key: "Safari"), ItemID(provider: "sample", key: "Slack")]
        let c = controller(ranker: ranker)
        c.showsRecentItems = true
        return c
    }

    private func headerLine(_ c: LauncherController) -> String? {
        guard case .item(let h) = c.content.header, h.name == LauncherController.idleTitle else { return nil }
        return h.notice?.message
    }

    func testTheRelaunchHintTakesTheRecentLineAndNothingIsSelected() {
        let c = recentsController()
        XCTAssertTrue(c.showsRecents)
        XCTAssertEqual(headerLine(c), LauncherController.recentsTitle)
        c.announce("Build 12 is ready. Choose Relaunch to Update in the menu bar.")
        XCTAssertEqual(headerLine(c), "Build 12 is ready. Choose Relaunch to Update in the menu bar.",
                       "one line under Monocle: the announcement, not a second line")
        XCTAssertTrue(c.showsRecents, "the recent rows stay")
        XCTAssertNil(c.selectedItem, "no initial selection")
        XCTAssertNil(c.content.list.shownSelectedSlot)
        c.handle(.returnKey)
        XCTAssertTrue(host.effects.isEmpty, "Return on the empty field still does nothing: the hint is a line, not a row")
        XCTAssertTrue(seen.isEmpty)
        c.handle(.down)
        XCTAssertEqual(c.selectedItem?.title, "Safari", "Down picks the first recent row, as before")
        c.handle(.up)
        c.announce(nil)
        c.reset()
        XCTAssertEqual(headerLine(c), LauncherController.recentsTitle, "without an announcement: Recent")
    }

    func testWhatsNewOverTheRecentItemsCountsAsSeen() {
        let c = recentsController()
        var shown: [String] = []
        c.onAnnouncementShown = { shown.append($0) }
        c.announce("New: Move to…")
        XCTAssertEqual(headerLine(c), "New: Move to…")
        c.reset()
        XCTAssertEqual(shown, ["New: Move to…"], "drawn over the recent items, so seen")
    }

    func testAnAnnouncementSeenBeforeTypingCountsAsSeenWhenTheInputIsKept() {
        let c = controller()
        c.keepInput = .always
        var shown: [String] = []
        c.onAnnouncementShown = { shown.append($0) }
        c.announce("New: Move to…")
        c.type("sa")
        c.reset()
        XCTAssertEqual(shown, ["New: Move to…"], "the hide keeps the text, and the line was seen")
        c.reset()
        XCTAssertEqual(shown.count, 1, "once")
    }

    func testANoticeFromOutsideDoesNotCountTheAnnouncementAsSeen() {
        let c = recentsController()
        var shown: [String] = []
        c.onAnnouncementShown = { shown.append($0) }
        c.announce("New: Move to…")
        XCTAssertEqual(headerLine(c), "New: Move to…", "drawn for a moment")
        c.present(notice: .failure("Monocle can\u{2019}t read Finder\u{2019}s selection"))
        XCTAssertTrue(shown.isEmpty, "the notice took over the show: What's New comes again next time")
        c.reset()
        XCTAssertTrue(shown.isEmpty)
    }
}
