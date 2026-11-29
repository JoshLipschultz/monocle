import XCTest
import LearningKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleLearning

/// What the module registers, the Forget action, the settings page and the switch.
@MainActor
final class LearningModuleTests: XCTestCase {
    private var storage: StorageRoot!

    override func setUp() async throws { storage = TemporaryStorage.make("monocle-learning") }
    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    func testRegistersTheRankerTheActionAndThePage() throws {
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage), clock: TestClock())
        registrar.register(modules: [LearningModule.self])
        XCTAssertTrue(LearningModule.isImplemented)
        XCTAssertEqual(registrar.registeredModules, ["Learning"])
        XCTAssertTrue(registrar.ranker is LearnedRanker)
        XCTAssertTrue(registrar.providers.isEmpty)
        XCTAssertTrue(registrar.menuCommands.isEmpty)
        XCTAssertEqual(registrar.settingsPanes.map(\.id), ["Learning"])
        XCTAssertEqual(registrar.settingsPanes[0].title, "Learning")
        XCTAssertTrue(registrar.makePipeline().ranker === registrar.ranker)
        // Registering, starting and stopping with nothing learned writes nothing.
        registrar.startAll(host: RecordingProviderHost(storage: storage))
        registrar.stopAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [])
    }

    func testEveryCallIsSafeBeforeTheStoreIsLoaded() {
        let rig = Rig(storage: storage, start: false)
        let chrome = Item(id: id("apps", "Google Chrome"), kind: .app, title: "Google Chrome")
        XCTAssertNil(rig.ranker.store)
        rig.ranker.recordPick(PickEvent(query: "ch", item: chrome, position: 1, topItemID: nil, actionID: .open, date: rig.clock.now()))
        var rows = [MonocleCore.Candidate(item: chrome, score: 60)]
        rig.ranker.rerank(query: Query(raw: "ch"), candidates: &rows)
        XCTAssertEqual(rows, [MonocleCore.Candidate(item: chrome, score: 60)])
        XCTAssertEqual(rig.ranker.learnedItemIDs(for: Query(raw: "ch")), [])
        XCTAssertFalse(rig.ranker.hasMemory(of: chrome.id, query: "ch"))
        rig.ranker.forget(itemID: chrome.id, query: "ch")
        rig.ranker.forget(itemID: chrome.id, query: nil)
        rig.ranker.resetAll()
        rig.ranker.flush()
        XCTAssertEqual(rig.fieldIDs(), ["enabled", "none"])
        XCTAssertEqual(rig.titles("ch").first, "Chess")
    }

    // MARK: Forget Learned Pick

    func testForgetLearnedPickThroughTheActionRegistry() throws {
        let rig = Rig(storage: storage)
        // The app's own action for the kind, so the order of the Tab list can be seen.
        rig.registrar.add(actions: ClosureActionProvider { item, _ in
            [Action(id: .open, title: "Open", isDefault: true) { $0.host.open(URL(fileURLWithPath: "/fixture/x")); return .dismiss },
             Action(id: "trash", title: "Move to Trash", isDestructive: true) { _ in .dismiss }]
        }, for: [.app, .file])
        let chrome = try XCTUnwrap(rig.row("Google Chrome", for: "ch")).item
        let chess = try XCTUnwrap(rig.row("Chess", for: "ch")).item
        func actions(_ item: Item, _ query: String) -> [Action] { rig.registrar.actions.actions(for: item, query: query, host: rig.host) }

        XCTAssertEqual(actions(chrome, "ch").map(\.id), [.open, .assignAbbreviation, "trash"], "nothing learned, nothing to forget")
        rig.pick("Google Chrome", for: "ch")
        rig.pick("Google Chrome", for: "ch")

        let list = actions(chrome, "ch")
        XCTAssertEqual(list.map(\.id), [.open, .forget, .assignAbbreviation, "trash"], "under the row's own actions, above the destructive one")
        XCTAssertEqual(rig.registrar.actions.defaultAction(for: chrome, query: "ch", host: rig.host)?.id, .open)
        let forget = try XCTUnwrap(list.first { $0.id == .forget })
        XCTAssertEqual(forget.title, "Forget Learned Pick")
        XCTAssertEqual(forget.subtitle, "Stops ranking this result higher for “ch”")
        XCTAssertEqual(forget.icon, .symbol("arrow.uturn.backward"))
        XCTAssertFalse(forget.countsAsPick)
        XCTAssertFalse(forget.isDefault)
        XCTAssertFalse(forget.needsConfirmation)
        // Only on the row that was learned, only for a text it was learned or carried for.
        XCTAssertFalse(actions(chess, "ch").contains { $0.id == .forget })
        XCTAssertTrue(actions(chrome, " CH ").contains { $0.id == .forget })
        XCTAssertTrue(actions(chrome, "c").contains { $0.id == .forget }, "the boost carried to \"c\" can be undone there")
        XCTAssertFalse(actions(chrome, "go").contains { $0.id == .forget })
        // On the empty field the row is a recent item: what is offered there is Remove from Recents.
        let listed = rig.registrar.actions.actions(for: ActionContext(item: chrome, query: "", host: rig.host, listing: true))
        XCTAssertEqual(listed.first { $0.id == .forget }?.title, "Remove from Recents")
        XCTAssertFalse(actions(chrome, "").contains { $0.id == .forget }, "only in the Tab list, not in Return's lookup")

        // Run it: the panel stays open, nothing else happens, and the row is back where its text puts it.
        XCTAssertEqual(forget.perform(ActionContext(item: chrome, query: "ch", host: rig.host)), .keepOpen)
        XCTAssertEqual(rig.host.effects, [])
        XCTAssertFalse(rig.ranker.hasMemory(of: chrome.id, query: "ch"))
        XCTAssertEqual(actions(chrome, "ch").map(\.id), [.open, .assignAbbreviation, "trash"])
        let rows = rig.pipeline.refresh()
        XCTAssertEqual(Array(rows.prefix(2)).map(\.item.title), ["Chess", "chapter one.txt"])
        let row = try XCTUnwrap(rows.first { $0.item.id == chrome.id })
        XCTAssertEqual([row.score, row.pin], [60, PinLevel.none])
        XCTAssertEqual(rig.ranker.learnedPicks(), [])
        // It can be learned again.
        rig.pick("Google Chrome", for: "ch")
        XCTAssertEqual(rig.titles("ch").first, "Google Chrome")
    }

    func testForgetAlsoRemovesWhatCarriesFromNeighbouringTexts() throws {
        let rig = Rig(storage: storage)
        let chrome = id("apps", "Google Chrome")
        rig.pick("Google Chrome", for: "ch")
        rig.pick("Google Chrome", for: "chr")
        rig.pick("Google Chrome", for: "chrome")   // four characters from "ch": not a neighbour
        rig.pick("Chess", for: "ch")
        XCTAssertEqual(rig.ranker.learnedPicks().count, 4)

        rig.ranker.forget(itemID: chrome, query: "ch")
        XCTAssertFalse(rig.ranker.hasMemory(of: chrome, query: "ch"))
        XCTAssertEqual(try XCTUnwrap(rig.row("Google Chrome", for: "ch")).score, 60)
        // What does not reach "ch" is kept, and so is the other item's pick.
        XCTAssertEqual(Set(rig.ranker.learnedPicks().map { "\($0.query)>\($0.itemID!.key)" }), ["chrome>Google Chrome", "ch>Chess"])
        XCTAssertTrue(rig.ranker.hasMemory(of: id("apps", "Chess"), query: "ch"))

        // nil forgets the item everywhere, usage included.
        rig.ranker.forget(itemID: chrome, query: nil)
        XCTAssertFalse(rig.ranker.hasMemory(of: chrome, query: "chrome"))
        XCTAssertEqual(try XCTUnwrap(rig.row("Google Chrome", for: "ch")).tieBreak, 0)
        XCTAssertTrue(LearnedRanker.areNeighbours("ch", "c", distance: 2))
        XCTAssertTrue(LearnedRanker.areNeighbours("ch", "chro", distance: 2))
        XCTAssertFalse(LearnedRanker.areNeighbours("ch", "chrom", distance: 2))
        XCTAssertFalse(LearnedRanker.areNeighbours("ch", "ca", distance: 2))
    }

    // MARK: Settings > Learning

    func testThePageListsLearnedPicksWithForget() throws {
        let rig = Rig(storage: storage)
        var changes = 0
        rig.registrar.observeSettingsPanes { if $0 == "Learning" { changes += 1 } }
        XCTAssertEqual(rig.pane.symbol, "sparkles")
        XCTAssertEqual(rig.fieldIDs(), ["enabled", "none"])
        XCTAssertEqual(rig.field("enabled")?.label, "Learn from what you pick")
        XCTAssertEqual(rig.field("enabled")?.kind, .toggle)
        XCTAssertEqual(rig.field("enabled")?.get(), .bool(true))
        XCTAssertEqual(rig.field("none")?.kind, .info)

        rig.pick("Google Chrome", for: "ch")
        rig.pick("Google Chrome", for: "ch")
        rig.clock.advance(seconds: 60)
        rig.pick("church notes.md", for: "Notes")
        XCTAssertEqual(changes, 3, "the open page is told after every pick")

        let fields = rig.pane.fields()
        XCTAssertEqual(fields.map(\.label), ["Learn from what you pick", "notes → church notes.md", "ch → Google Chrome", "Forget Everything…"],
                       "the newest first")
        XCTAssertEqual(fields[1].kind, .button(title: "Forget"))
        XCTAssertEqual(fields[1].help, "Picked once, most recently today.")
        XCTAssertEqual(fields[2].help, "Picked 2 times, most recently today. Always the first result for “ch”.")
        XCTAssertEqual(fields[3].kind, .button(title: "Forget Everything…"))
        XCTAssertEqual(Set(fields.map(\.id)).count, fields.count)

        // Forget on one row forgets that row only.
        fields[2].set(.null)
        XCTAssertEqual(rig.pane.fields().map(\.label), ["Learn from what you pick", "notes → church notes.md", "Forget Everything…"])
        XCTAssertEqual(rig.titles("ch").first, "Chess")
        XCTAssertEqual(changes, 4)
    }

    func testResetAllAsksFirst() throws {
        let rig = Rig(storage: storage)
        rig.pick("Google Chrome", for: "ch")
        rig.pick("Google Chrome", for: "ch")
        let pickRow = try XCTUnwrap(rig.fieldIDs().first { $0.hasPrefix("forget:") })

        // The button asks first: the settings window shows this question as an alert and calls
        // `set` only when the user chooses Forget Everything (MonocleSettingsUI's tests cover the
        // asking; a refusal never reaches the module).
        let reset = try XCTUnwrap(rig.field("reset"))
        XCTAssertEqual(reset.kind, .button(title: "Forget Everything…"))
        let question = try XCTUnwrap(reset.confirmation)
        XCTAssertEqual(question.message, "Forget everything Monocle has learned?")
        XCTAssertEqual(question.detail, "Every learned pick, and how often each item was used, will be forgotten. Abbreviations you assigned are kept. You can’t undo this.")
        XCTAssertEqual(question.button, "Forget Everything")
        XCTAssertTrue(question.losesData, "what was learned cannot be got back: a critical alert")
        XCTAssertEqual(rig.fieldIDs(), ["enabled", pickRow, "reset"], "the question is not part of the page")
        XCTAssertEqual(rig.pipeline.setQuery("ch")[0].pin, PinLevel.learned, "nothing forgotten yet")
        // The other buttons of the page act at once and ask nothing.
        XCTAssertNil(rig.field(pickRow)?.confirmation)
        XCTAssertNil(rig.field("enabled")?.confirmation)

        // Confirmed: everything is gone, on disk too after the save.
        reset.set(.null)
        XCTAssertEqual(rig.fieldIDs(), ["enabled", "none"])
        XCTAssertEqual(rig.ranker.learnedPicks(), [])
        XCTAssertFalse(rig.ranker.hasAnything)
        let rows = rig.pipeline.setQuery("ch")
        XCTAssertEqual(rows[0].item.title, "Chess")
        XCTAssertTrue(rows.allSatisfy { $0.pin == PinLevel.none && $0.tieBreak == 0 })
        rig.registrar.stopAll()
        let again = Rig(storage: storage)
        XCTAssertEqual(again.ranker.learnedPicks(), [])
        XCTAssertEqual(again.titles("ch").first, "Chess")
    }

    func testTheSwitchTurnsLearningOffAndKeepsWhatWasLearned() throws {
        let rig = Rig(storage: storage)
        let chrome = id("apps", "Google Chrome")
        rig.pick("Google Chrome", for: "ch")
        rig.pick("Google Chrome", for: "ch")

        rig.field("enabled")?.set(.bool(false))
        XCTAssertEqual(rig.field("enabled")?.get(), .bool(false))
        XCTAssertEqual(rig.settings.settings.modules["Learning"], ["enabled": false])
        // Off is a pass-through: the rows are exactly the providers' rows.
        XCTAssertEqual(rig.pipeline.setQuery("ch"), QueryPipeline(providers: rig.registrar.providers).setQuery("ch"))
        XCTAssertEqual(rig.ranker.learnedItemIDs(for: Query(raw: "ch")), [])
        XCTAssertFalse(rig.ranker.hasMemory(of: chrome, query: "ch"))
        // Nothing is recorded while it is off.
        rig.pick("Chess", for: "ch")
        rig.pick("Chess", for: "ch")
        XCTAssertEqual(rig.ranker.learnedPicks().map(\.itemID), [chrome])
        // The page still lists what is kept, and Forget still works there.
        XCTAssertEqual(rig.pane.fields().map(\.label), ["Learn from what you pick", "ch → Google Chrome", "Forget Everything…"])

        // The setting survives a relaunch; turning it on brings the association back.
        rig.registrar.stopAll()
        let again = Rig(storage: storage)
        XCTAssertFalse(again.ranker.isEnabled)
        XCTAssertEqual(again.titles("ch").first, "Chess")
        again.field("enabled")?.set(.bool(true))
        XCTAssertEqual(again.pipeline.setQuery("ch")[0].item.id, chrome)
        XCTAssertEqual(again.pipeline.setQuery("ch")[0].pin, PinLevel.learned)

        // A change made elsewhere (the file edited by hand, another window) is heard too.
        again.settings.update { $0.modules["Learning"] = ["enabled": false, "other": 1] }
        XCTAssertFalse(again.ranker.isEnabled)
        again.field("enabled")?.set(.bool(true))
        XCTAssertEqual(again.settings.settings.modules["Learning"], ["enabled": true, "other": 1], "keys it does not know are kept")
    }

    func testTitlesAndDatesOnThePage() throws {
        let rig = Rig(storage: storage)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let page = LearningSettingsPage(ranker: rig.ranker, settings: rig.settings, clock: rig.clock) { _, _ in nil }
        page.calendar = utc
        page.locale = Locale(identifier: "en_US")
        let now = rig.clock.now()
        XCTAssertEqual(page.lastUsedText(now), "most recently today")
        XCTAssertEqual(page.lastUsedText(now - 86_400), "most recently yesterday")
        XCTAssertEqual(page.lastUsedText(Date(timeIntervalSince1970: 1_790_000_000)), "most recently on Sep 21, 2026")

        func row(_ itemID: ItemID?, stored: String = "x") -> LearnedPickRow {
            LearnedPickRow(query: "ch", storedID: stored, itemID: itemID, count: 3, lastUsed: now - 86_400, isOverride: false)
        }
        XCTAssertEqual(page.detail(for: row(nil)), "Picked 3 times, most recently yesterday.")
        // No provider can name it and it was not seen in this session: the end of its key.
        XCTAssertEqual(page.title(for: row(id("apps", "/Fixture/Applications/Google Chrome.app"))), "Google Chrome")
        XCTAssertEqual(page.title(for: row(id("files", "/fixture/notes/plan.md"))), "plan.md")
        XCTAssertEqual(page.title(for: row(id("commands", "lock"))), "lock")
        XCTAssertEqual(page.title(for: row(nil)), "Unknown item")
        // Seen in this session: the title it had when it was picked.
        let picked = try XCTUnwrap(rig.pick("Google Chrome", for: "ch"))
        XCTAssertEqual(page.title(for: row(picked.id, stored: StoredID.encode(picked.id))), "Google Chrome")

        // More picks than the page lists: the newest, and a count of the rest.
        let apps = FixtureProvider(id: "many", kind: .app, names: [])
        for i in 0..<45 {
            rig.clock.advance(seconds: 1)
            rig.ranker.recordPick(PickEvent(query: "it\(i)", item: apps.makeItem("Item \(i)"), position: 1, topItemID: nil,
                                            actionID: .open, date: rig.clock.now()))
        }
        let fields = rig.pane.fields()
        XCTAssertEqual(fields.count, 1 + 20 + 1 + 1)
        XCTAssertEqual(fields[1].label, "it44 → Item 44")
        XCTAssertEqual(fields[21].get(), .string("And 26 older picks."))
        XCTAssertEqual(fields[22].id, "reset")
    }
}
