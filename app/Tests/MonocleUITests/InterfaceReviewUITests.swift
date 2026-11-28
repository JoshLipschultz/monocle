import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

// Acceptance tests for the interface review, driven through the controller the way keys
// drive it. Nothing is put on screen: no window, no hotkey, no alert, no pasteboard.

@MainActor
final class InterfaceReviewUITests: XCTestCase {
    func controller(_ registry: ActionRegistry, host: RecordingHost, ranker: any Ranker = RecordingRanker(),
                    providers: [any Provider] = [SampleProvider()]) -> LauncherController {
        LauncherController(theme: .fallback, visibleRows: 9, scale: 2, pipeline: QueryPipeline(providers: providers, ranker: ranker),
                           actions: registry, icons: IconCache(renderer: { i, p in syntheticIcon(i, p) }), actionHost: host)
    }

    /// A destructive action is refused while no confirmer is installed (it used to just run).
    func testAnActionThatNeedsConfirmationIsRefusedWithoutAConfirmer() {
        let registry = ActionRegistry()
        registry.register(ClosureActionProvider { _, _ in
            [Action(id: "trash", title: "Move to Trash", needsConfirmation: true) { ctx in ctx.host.copyToPasteboard("trashed"); return .dismiss }]
        }, for: [.app])
        let host = RecordingHost()
        let c = controller(registry, host: host)
        var hides = 0
        c.onRequestHide = { hides += 1 }
        c.type("sa")
        c.handle(.returnKey)
        XCTAssertEqual(host.effects, [], "nothing runs unasked")
        XCTAssertEqual(hides, 0)
        c.confirm = { _, _ in true }
        c.handle(.returnKey)
        XCTAssertEqual(host.effects, [.copy("trashed")])
    }

    /// Open With...: an action opens a second list; Escape goes back ONE level; the pick is the
    /// application chosen, not the "Open With..." row; a failure is shown as one row.
    func testAnActionCanOpenASecondListAndReportAFailure() {
        let viewer = URL(fileURLWithPath: "/fixture/Viewer.app"), editor = URL(fileURLWithPath: "/fixture/Editor.app")
        let registry = sampleActions()
        registry.register(ClosureActionProvider(context: { ctx in
            guard let url = ctx.item.payload.fileURL else { return [] }
            return [
                Action(id: "openWith", title: "Open With…", icon: .symbol("folder")) { c in
                    let apps = c.host.applications(toOpen: url)
                    guard !apps.isEmpty else { return .failed("No application can open \(c.item.title)") }
                    return .showActions(title: "Open \(c.item.title) with", actions: apps.map { app in
                        Action(id: ActionID(rawValue: "openWith:" + app.lastPathComponent),
                               title: app.deletingPathExtension().lastPathComponent, icon: .symbol("folder")) { c2 in
                            c2.host.open(url, withApplicationAt: app)
                            return .dismiss
                        }
                    })
                },
                Action(id: "trash", title: "Move to Trash", icon: .symbol("folder"), needsConfirmation: true,
                       confirmationMessage: "Move it to the Trash?") { c in
                    c.host.moveToTrash(url) ? .dismiss : .failed("\(c.item.title) could not be moved to the Trash")
                },
            ]
        }), for: [.app])
        let host = RecordingHost(), ranker = RecordingRanker()
        let c = controller(registry, host: host, ranker: ranker)
        var hides = 0
        var asked: [String] = []
        c.onRequestHide = { hides += 1; c.reset() }
        c.confirm = { action, item in asked.append(PanelController.confirmationText(action, item).message); return true }

        // No application: a one-row notice; Return goes back to the action list.
        c.type("sa")
        c.handle(.down)
        let chosen = c.selectedItem!
        c.handle(.tab)
        XCTAssertEqual(c.shownActions.map(\.id.rawValue), ["open", "showInFinder", "copyPath", "openWith", "trash"])
        c.handle(.commandDigit(4))
        XCTAssertEqual(c.actionDepth, 2)
        XCTAssertEqual(c.shownActions.map(\.title), ["No application can open \(chosen.title)"])
        XCTAssertEqual(c.content.list.shownRowCount, 1)
        c.handle(.returnKey)
        XCTAssertEqual(c.actionDepth, 1)
        XCTAssertEqual(c.shownActions.count, 5)
        XCTAssertEqual(c.state.actions.selected, 3, "back on the row that was run")
        XCTAssertTrue(ranker.events.isEmpty)

        // Two applications: a second list, searchable like the first.
        host.applicationsToOpen = [viewer, editor]
        c.handle(.returnKey)
        XCTAssertEqual(c.actionDepth, 2)
        XCTAssertEqual(c.content.placeholderText, "Open \(chosen.title) with")
        XCTAssertEqual(c.shownActions.map(\.title), ["Viewer", "Editor"])
        XCTAssertTrue(ranker.events.isEmpty, "opening the list is not a pick")
        c.type("ed")
        XCTAssertEqual(c.shownActions.map(\.title), ["Editor"])
        // Escape: one level back, to the item's own actions; again: the results, as they were.
        c.handle(.escape)
        XCTAssertEqual(c.mode, .actions)
        XCTAssertEqual(c.actionDepth, 1)
        XCTAssertEqual(c.shownActions.count, 5)
        c.handle(.backTab)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.selectedItem, chosen)
        XCTAssertEqual(c.content.text, "sa")
        XCTAssertEqual(hides, 0)

        // Choose an application: that is the pick, with the item query.
        c.handle(.tab)
        c.handle(.commandDigit(4))
        c.handle(.down)
        c.handle(.returnKey)
        XCTAssertEqual(host.effects, [.openWith(chosen.payload.fileURL!, application: editor)])
        XCTAssertEqual(ranker.events.map(\.actionID.rawValue), ["openWith:Editor.app"])
        XCTAssertEqual(ranker.events.first?.query, "sa")
        XCTAssertEqual(ranker.events.first?.position, 1)
        XCTAssertEqual(hides, 1)

        // Trash fails: asked with the action's own question, then told in one row; not a pick.
        host.trashSucceeds = false
        c.type("sa")
        c.handle(.tab)
        c.handle(.end)
        c.handle(.returnKey)
        XCTAssertEqual(asked, ["Move it to the Trash?"])
        XCTAssertEqual(c.shownActions.map(\.title), ["Safari could not be moved to the Trash"])
        XCTAssertEqual(ranker.events.count, 1)
        c.handle(.escape)
        XCTAssertEqual(c.actionDepth, 1)
        c.handle(.escape)
        XCTAssertEqual(c.mode, .results)
        c.handle(.escape)
        XCTAssertEqual(hides, 2, "Escape on the results hides")
        XCTAssertEqual(PanelController.confirmationText(Action(id: "x", title: "Move to Trash") { _ in .dismiss },
                                                        Item(id: ItemID(provider: "p", key: "k"), kind: .file, title: "report.pdf")).message,
                       "Move to Trash?")
    }

    /// A default action may open a list straight from the results (Return on a row).
    func testADefaultActionMayOpenAListFromTheResults() {
        let registry = ActionRegistry()
        registry.register(ClosureActionProvider { _, _ in
            [Action(id: "choose", title: "Choose", isDefault: true) { _ in
                .showActions(title: "Pick one", actions: [Action(id: "a", title: "First") { c in c.host.copyToPasteboard("first"); return .keepOpen }])
            }]
        }, for: [.app])
        let host = RecordingHost(), ranker = RecordingRanker()
        let c = controller(registry, host: host, ranker: ranker)
        c.type("sa")
        c.handle(.down); c.handle(.down)
        let chosen = c.selectedItem
        c.handle(.returnKey)
        XCTAssertEqual(c.mode, .actions)
        XCTAssertEqual(c.actionItem, chosen)
        XCTAssertEqual(c.shownActions.map(\.title), ["First"])
        c.handle(.returnKey)
        XCTAssertEqual(host.effects, [.copy("first")])
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.selectedItem, chosen, "keepOpen comes back to the row it was run on")
        XCTAssertEqual(ranker.events.map(\.position), [2])
    }

    /// An index change that arrives while the action list is open is applied when it closes,
    /// and the action still runs on the item the list was opened for.
    func testAnIndexChangeWhileTheActionListIsOpenIsAppliedOnTheWayBack() {
        @MainActor final class Growing: Provider {
            let id: ProviderID = "growing"
            var names = ["Sable"]
            func query(_ query: Query, into results: inout [Candidate]) {
                for n in names where n.lowercased().hasPrefix(query.text.lowercased()) && !query.isEmpty {
                    results.append(Candidate(item: Item(id: ItemID(provider: id, key: n), kind: .file, title: n), score: 1))
                }
            }
        }
        let growing = Growing()
        let host = RecordingHost()
        let c = controller(sampleActions(), host: host, providers: [SampleProvider(), growing])
        c.onRequestHide = {}
        c.type("sa")
        c.handle(.down)
        let chosen = c.selectedItem!
        let count = c.results.count
        c.handle(.tab)
        growing.names.append("Sabre")
        c.indexChanged("growing")
        XCTAssertEqual(c.results.count, count, "nothing moves under the action list")
        c.handle(.escape)
        XCTAssertEqual(c.results.count, count + 1, "the new row is there once the list is closed")
        XCTAssertEqual(c.selectedItem, chosen)
        XCTAssertEqual(c.state.results.selected, 1)
        XCTAssertTrue(c.results.contains { $0.item.title == "Sabre" })
        c.handle(.returnKey)
        XCTAssertEqual(host.effects, [.open(chosen.payload.fileURL!)])
    }

    /// This was a documented limit: a provider that answers ONLY by stream left the list empty
    /// (and saying "No Results") on every keystroke until its batch arrived. Now the rows of the
    /// previous text stay on screen, as a picture nothing can be run on, until the new answer
    /// is known. (The file index still answers from the synchronous path: a streamed row can
    /// never be what Return runs on row 0 of rows that are already there.)
    func testAStreamOnlyProviderNoLongerEmptiesTheListOnEveryKeystroke() async {
        let late = LateProvider()
        let pipeline = QueryPipeline(providers: [late])
        let c = LauncherController(theme: .fallback, visibleRows: 9, scale: 2, pipeline: pipeline, actions: sampleActions(),
                                   icons: IconCache(renderer: { i, p in syntheticIcon(i, p) }), actionHost: RecordingHost())
        func rows(_ n: Int) -> [Candidate] {
            (0..<n).map { Candidate(item: Item(id: ItemID(provider: "late", key: "\($0)"), kind: .file, title: "re-\($0).txt"), score: 100) }
        }
        let merged = expectation(description: "merged")
        let previous = pipeline.onAsyncUpdate
        pipeline.onAsyncUpdate = { r in previous?(r); merged.fulfill() }
        c.type("r")
        late.continuations["r"]!.yield(rows(9))
        await fulfillment(of: [merged], timeout: 5)
        XCTAssertEqual(c.content.list.shownRowCount, 9)
        pipeline.onAsyncUpdate = previous
        c.type("re")
        // The model is the new text's (empty until the stream answers), so nothing can be run;
        // the nine rows of "r" stay drawn meanwhile, and nothing claims "No Results".
        XCTAssertTrue(c.results.isEmpty)
        XCTAssertNil(c.selectedItem)
        XCTAssertTrue(c.isHoldingPreviousRows)
        XCTAssertFalse(c.isNoResultsLineShown)
        XCTAssertEqual(c.content.list.shownRowCount, 9)
        pipeline.cancelStreams()
    }

    /// Pictures of the two new list states, for looking at: a list opened by an action, and a failure notice.
    func testSnapshotsOfANestedListAndAFailureNotice() async throws {
        let theme = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes.first { $0.name == "Claude Light" })
        let registry = ActionRegistry()
        registry.register(ClosureActionProvider { item, _ in
            [Action(id: "openWith", title: "Open With…", icon: .symbol("folder"), isDefault: true) { _ in
                .showActions(title: "Open \(item.title) with", actions: ["Preview Fixture", "Editor Fixture", "Viewer Fixture"].map { name in
                    Action(id: ActionID(rawValue: name), title: name, subtitle: "/Applications/Fixtures/\(name).app", icon: .symbol("folder")) { _ in .dismiss }
                })
            },
            Action(id: "trash", title: "Move to Trash", icon: .symbol("folder")) { _ in .failed("“\(item.title)” could not be moved to the Trash") }]
        }, for: [.app])
        let icons = IconCache(renderer: { i, p in syntheticIcon(i, p) })
        let c = LauncherController(theme: theme, visibleRows: 9, scale: 2, pipeline: QueryPipeline(providers: [SampleProvider()]),
                                   actions: registry, icons: icons, actionHost: RecordingHost())
        icons.prewarm([.symbol("folder"), .symbol("exclamationmark.triangle")])
        for _ in 0..<400 where icons.cachedCount < 2 { try? await Task.sleep(nanoseconds: 5_000_000) }
        c.type("sa")
        c.handle(.returnKey)
        c.handle(.down)
        XCTAssertEqual(c.content.list.shownRowCount, 3)
        try writeSnapshot(try XCTUnwrap(c.content.renderImage()), "claude-light-8-nested-actions.png")
        c.handle(.escape)
        XCTAssertEqual(c.mode, .results, "the list was opened straight from the results, so one Escape is back there")
        c.handle(.tab)
        c.handle(.down)
        c.handle(.returnKey)
        XCTAssertEqual(c.content.list.shownRowCount, 1)
        try writeSnapshot(try XCTUnwrap(c.content.renderImage()), "claude-light-9-failure-notice.png")
    }

    // MARK: The user's request, end to end with a learning double

    @MainActor final class Learner: Ranker {
        var streak: [String: (id: ItemID, n: Int)] = [:]
        var events: [PickEvent] = []
        func learnedItemIDs(for query: Query) -> [ItemID] { streak[Query.key(for: query.raw)].map { [$0.id] } ?? [] }
        func rerank(query: Query, candidates: inout [Candidate]) {
            guard let s = streak[Query.key(for: query.raw)], let i = candidates.firstIndex(where: { $0.item.id == s.id }) else { return }
            candidates[i].score += 4
            if s.n >= 2 { candidates[i].pin = PinLevel.learned }
        }
        func recordPick(_ e: PickEvent) {
            events.append(e)
            let key = Query.key(for: e.query)
            if let s = streak[key], s.id == e.item.id { streak[key] = (s.id, s.n + 1) } else { streak[key] = (e.item.id, 1) }
        }
        func forget(itemID: ItemID, query: String?) { if let query { streak[Query.key(for: query)] = nil } else { streak = [:] } }
        func hasMemory(of itemID: ItemID, query: String) -> Bool { streak[Query.key(for: query)]?.id == itemID }
    }

    /// "If I type ch and chess is the first result, but I always go down to Google Chrome, it
    /// should learn that": typed and picked through the controller, learned, and forgotten again.
    func testChLearnsChromeThroughKeysAndForgetUndoesIt() {
        let provider = SampleProvider(names: ["Chess", "Google Chrome", "Mail", "Calendar"])
        let learner = Learner()
        let registry = sampleActions()
        registry.registerForAllKinds(ClosureActionProvider(context: { ctx in
            guard ctx.host.ranker.hasMemory(of: ctx.item.id, query: ctx.query) else { return [] }
            return [Action(id: .forget, title: "Forget", countsAsPick: false) { c in
                c.host.ranker.forget(itemID: c.item.id, query: c.query); return .keepOpen
            }]
        }))
        let host = RecordingHost(ranker: learner)
        let c = controller(registry, host: host, ranker: learner, providers: [provider])
        c.type("ch")
        XCTAssertEqual(Array(c.results.prefix(2).map(\.item.title)), ["Chess", "Google Chrome"])
        for typed in ["ch", "Ch "] {   // the second time with a capital and a stray space: the same abbreviation
            c.type(typed)
            let row = c.results.firstIndex { $0.item.title == "Google Chrome" }!
            for _ in 0..<row { c.handle(.down) }
            c.handle(.returnKey)   // hides -> reset
        }
        XCTAssertEqual(learner.events.map(\.position), [1, 1])
        XCTAssertEqual(learner.events.map(\.topItemID?.key), ["Chess", "Chess"])
        XCTAssertEqual(learner.events.map(\.query), ["ch", "Ch "])
        c.type("ch")
        XCTAssertEqual(c.results.first?.item.title, "Google Chrome", "learned: now on row 0")
        XCTAssertEqual(c.results.first?.pin, PinLevel.learned)
        c.handle(.returnKey)
        XCTAssertEqual(host.effects.last, .open(URL(fileURLWithPath: "/fixture/Google Chrome.app")), "Return now opens Chrome")
        c.type("che")
        XCTAssertEqual(c.results.first?.item.title, "Chess", "other queries untouched")

        // Tab -> Forget on the learned row.
        c.type("ch")
        c.handle(.tab)
        XCTAssertEqual(c.shownActions.map(\.id), [.open, .showInFinder, "copyPath", .forget])
        c.handle(.end)
        c.handle(.returnKey)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.content.text, "ch")
        XCTAssertEqual(c.results.first?.item.title, "Chess", "forgotten: text order is back")
        XCTAssertEqual(c.selectedItem?.title, "Google Chrome", "and the selection is still on the item the action was run on")
        XCTAssertEqual(learner.events.count, 3, "Forget is not a pick")
        // The Forget action is gone once nothing is remembered.
        c.handle(.tab)
        XCTAssertFalse(c.shownActions.contains { $0.id == .forget })
    }

    // MARK: Panel, hotkey and menu values (nothing is registered, shown or installed)

    func testSettingsChordAndConfirmationText() {
        XCTAssertTrue(PanelController.isSettingsChord(modifiers: [.command], characters: ","))
        XCTAssertTrue(PanelController.isSettingsChord(modifiers: [.command, .capsLock], characters: ","))
        XCTAssertFalse(PanelController.isSettingsChord(modifiers: [.command, .shift], characters: ","))
        XCTAssertFalse(PanelController.isSettingsChord(modifiers: [], characters: ","))
        XCTAssertFalse(PanelController.isSettingsChord(modifiers: [.command], characters: "."))
        XCTAssertNil(PanelController.editAction(modifiers: [.command], characters: ","), "the chord is not an edit command")
        let item = Item(id: ItemID(provider: "files", key: "/fixture/a"), kind: .file, title: "a.txt")
        let custom = Action(id: "trash", title: "Move to Trash", needsConfirmation: true, confirmationMessage: "Move “a.txt” to the Trash?") { _ in .dismiss }
        XCTAssertEqual(PanelController.confirmationText(custom, item).message, "Move “a.txt” to the Trash?")
        XCTAssertEqual(PanelController.confirmationText(custom, item).informative, "a.txt")
    }

    /// A failed change never costs the working hotkey: the previous chord is tried before the built-in fallback.
    func testAFailedHotkeyChangeFallsBackToThePreviousChordFirst() throws {
        let wanted = try HotkeyChord.validated(keyCode: 40, modifiers: Int(HotkeyChord.control | HotkeyChord.option)).get()
        XCTAssertEqual(HotkeyCenter.fallbackOrder(requested: wanted, previous: .optionSpace, fallback: .optionCommandSpace),
                       [.optionSpace, .optionCommandSpace])
        XCTAssertEqual(HotkeyCenter.fallbackOrder(requested: wanted, previous: nil, fallback: .optionCommandSpace), [.optionCommandSpace])
        XCTAssertEqual(HotkeyCenter.fallbackOrder(requested: .optionSpace, previous: .optionSpace, fallback: .optionSpace), [])
        XCTAssertEqual(HotkeyCenter.fallbackOrder(requested: wanted, previous: .optionCommandSpace, fallback: .optionCommandSpace),
                       [.optionCommandSpace])

        XCTAssertNil(HotkeyCenter.failureLine(.init(requested: wanted, requestedStatus: 0, active: wanted)))
        XCTAssertEqual(HotkeyCenter.failureLine(.init(requested: wanted, requestedStatus: -9878, fallback: .optionSpace, fallbackStatus: 0,
                                                      active: .optionSpace)),
                       "Control-Option-key 40 could not be registered (OSStatus -9878); still using Option-Space")
        XCTAssertEqual(HotkeyCenter.failureLine(.init(requested: wanted, requestedStatus: -9878)),
                       "Control-Option-key 40 could not be registered (OSStatus -9878); no hotkey is active")
        XCTAssertEqual(HotkeyCenter.failureLine(.init(requested: wanted, requestedStatus: 0, handlerStatus: -50, active: wanted)),
                       "the hotkey handler could not be installed (OSStatus -50)")
        // A handler that did not install is not reported as "has not arrived yet".
        XCTAssertEqual(HotkeyCenter.statusLine(active: .optionSpace, pressCount: 0, handlerStatus: -50),
                       "Hotkey handler could not be installed (OSStatus -50): use Show Launcher")
        XCTAssertEqual(HotkeyCenter.statusLine(active: nil, pressCount: 3, suspended: true), "Hotkey paused while a new one is recorded")

        // suspend/resume without anything registered: nothing happens, nothing is registered.
        let center = HotkeyCenter()
        center.suspend()
        center.resume()
        XCTAssertNil(center.activeChord)
        XCTAssertNil(center.lastFailure)
        XCTAssertNil(center.registration)
    }

    func testMenuShowsModuleSwitchStatesAndIndexManagement() {
        var log: [String] = []
        let controller = StatusMenuController {
            StatusMenuModel(themeNames: ["Monocle"], currentTheme: "Monocle",
                            moduleCommands: ["Clipboard History", "Clear Clipboard History", "Learning"],
                            moduleCommandStates: [true, nil, false], hasIndexManagement: true)
        }
        controller.onManageIndex = { log.append("index") }
        controller.onSettings = { log.append("settings") }
        let menu = NSMenu()
        controller.populate(menu)
        let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        XCTAssertEqual(titles, ["About Monocle", "-", "Show Launcher", "-", "Clipboard History", "Clear Clipboard History", "Learning",
                                "-", "Theme", "Settings…", "Index & Keywords…", "Rescan Apps and Files", "Show Timing Summary",
                                "-", "Quit Monocle"])
        XCTAssertEqual(menu.items[2].keyEquivalent, "", "no shortcut is active: none is shown")
        XCTAssertEqual(menu.items[4...6].map(\.state), [.on, .off, .off])
        XCTAssertEqual(menu.items[9].keyEquivalent, ",")
        // Index & Keywords… shows Option-Command-I beside it, the chord the panel also takes.
        XCTAssertEqual(menu.items[10].keyEquivalent, "i")
        XCTAssertEqual(menu.items[10].keyEquivalentModifierMask, [.option, .command])
        func press(_ item: NSMenuItem) { _ = (item.target as? NSObject)?.perform(item.action, with: item) }
        press(menu.items[9]); press(menu.items[10])
        XCTAssertEqual(log, ["settings", "index"])
    }
}
