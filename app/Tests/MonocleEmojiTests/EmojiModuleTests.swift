import XCTest
import MonocleCore
import MonocleTestSupport
import EmojiKit
@testable import MonocleEmoji

/// Everything runs against in-memory or temporary storage, a fixed clock and
/// `RecordingActionHost`: nothing is copied to the real pasteboard.
@MainActor
final class EmojiModuleTests: XCTestCase {
    private let clock = FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000))

    private struct Fixture {
        let store: EmojiStore
        let provider: EmojiProvider
        let registry: ActionRegistry
        let pipeline: QueryPipeline
        let apps: FixtureProvider
        let host: RecordingActionHost
        let providerHost: RecordingProviderHost
        let storage: StorageRoot
    }

    private func makeFixture() -> Fixture {
        let storage = TemporaryStorage.make("monocle-emoji")
        let memory = InMemoryEmojiStorage()
        let kitClock = EmojiClockAdapter(clock: clock)
        let store = EmojiStore { EmojiSearcher(storage: memory, clock: kitClock) }
        let provider = EmojiProvider(store: store)
        let registry = ActionRegistry()
        registry.register(EmojiActions(store: store), for: [EmojiProvider.kind])
        let apps = FixtureProvider(id: "apps", kind: .app, names: ["Emoji Maker", "Rocket Typist", "Heartbeat"])
        let providerHost = RecordingProviderHost(storage: storage)
        provider.start(host: providerHost)
        return Fixture(store: store, provider: provider, registry: registry,
                       pipeline: QueryPipeline(providers: [apps, provider]), apps: apps,
                       host: RecordingActionHost(), providerHost: providerHost, storage: storage)
    }

    private func run(_ id: ActionID, on item: Item, query: String, _ f: Fixture) throws -> ActionOutcome {
        let context = ActionContext(item: item, query: query, host: f.host)
        let action = try XCTUnwrap(f.registry.actions(for: context).first { $0.id == id }, "no action \(id)")
        return action.perform(context)
    }

    // MARK: Routing

    func testPlainTextNeverShowsEmoji() {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        for text in ["rocket", "heart", "emoji", "emojis", ""] {
            XCTAssertFalse(f.pipeline.setQuery(text).contains { $0.item.providerID == "emoji" }, text)
        }
        XCTAssertTrue(f.pipeline.setQuery("rocket").contains { $0.item.title == "Rocket Typist" })
    }

    func testBothKeywordsAreExclusiveAndGiveTheSameRows() throws {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        let colon = f.pipeline.setQuery(":rocket")
        let word = f.pipeline.setQuery("emoji rocket")
        let upper = f.pipeline.setQuery("Emoji Rocket ")
        XCTAssertFalse(colon.isEmpty)
        XCTAssertEqual(colon.map(\.item), word.map(\.item))
        XCTAssertEqual(colon.map(\.item), upper.map(\.item))
        XCTAssertTrue(colon.allSatisfy { $0.item.providerID == "emoji" && $0.item.kind == EmojiProvider.kind })
        XCTAssertEqual(f.pipeline.keywordConflicts, [])
        let first = try XCTUnwrap(colon.first).item
        XCTAssertEqual(first.id, ItemID(provider: "emoji", key: "🚀"))
        XCTAssertEqual(first.title, "Rocket")
        XCTAssertEqual(first.subtitle, "Travel & Places")
        XCTAssertEqual(first.icon, .glyph("🚀"), "the emoji is the row's icon")
        XCTAssertEqual(first.payload, .text("🚀"))
    }

    func testShortcodeAndSymbolRows() throws {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        XCTAssertEqual(f.pipeline.setQuery(":thumbs_up:").first?.item.id.key, "👍")
        let command = try XCTUnwrap(f.pipeline.setQuery(":command key").first).item
        XCTAssertEqual(command.payload, .text("⌘"))
        XCTAssertEqual(command.icon, .glyph("⌘"))
        XCTAssertEqual(command.title.first?.isUppercase, true)
        XCTAssertFalse(command.title.contains("⌘"))
        XCTAssertEqual(command.subtitle, "Keyboard", "the category alone: what Return does is not repeated on every row")
        XCTAssertEqual(f.pipeline.setQuery(":zzzzqq"), [])
    }

    /// The pipeline re-sorts by score and tie-break; what it shows must still be the kit's order.
    func testPipelineKeepsTheKitsOrder() throws {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        let searcher = try XCTUnwrap(f.store.searcher)
        for text in ["heart", "h", "e", "flag", "smiling face with", "arrow", "a b"] {
            let rows = f.pipeline.setQuery(":" + text)
            XCTAssertEqual(rows.map(\.item.id.key), searcher.search(text, limit: 50).map(\.entry.string), text)
            XCTAssertLessThanOrEqual(rows.count, 50)
        }
    }

    func testItemIdsAreStableAndResolvable() throws {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        let row = try XCTUnwrap(f.pipeline.setQuery(":thumbs up").first).item
        XCTAssertEqual(f.provider.item(for: row.id), row)
        XCTAssertNil(f.provider.item(for: ItemID(provider: "emoji", key: "not an emoji")))
        XCTAssertNil(f.provider.item(for: ItemID(provider: "apps", key: "👍")))
        XCTAssertNil(f.provider.item(for: ItemID(provider: "emoji", key: "👍🏽")), "the key is the base form only")
    }

    func testCandidateBringsBackARowBeyondTheCut() throws {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        let searcher = try XCTUnwrap(f.store.searcher)
        let all = searcher.search("e", limit: 5000)
        XCTAssertGreaterThan(all.count, 50)
        let late = try XCTUnwrap(all.last)
        let keyword = f.provider.keywords[0]
        let query = Query(raw: ":e", text: "e", keyword: keyword)
        let id = ItemID(provider: "emoji", key: late.entry.string)
        let candidate = try XCTUnwrap(f.provider.candidate(for: id, query: query))
        XCTAssertEqual(candidate.item.id, id)
        XCTAssertEqual(candidate.score, Int32(late.score))
        XCTAssertNil(f.provider.candidate(for: id, query: Query(raw: "e")), "no keyword, no row")
        XCTAssertNil(f.provider.candidate(for: id, query: Query(raw: ":zzzzqq", text: "zzzzqq", keyword: keyword)))
    }

    // MARK: The bare keyword

    func testBareKeywordShowsPopularThenRecentsFirst() throws {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        let popular = f.pipeline.setQuery(":")
        XCTAssertEqual(popular.count, 50)
        // The word keyword lets others answer, so it lists fewer, pinned above them.
        let word = f.pipeline.setQuery("emoji ")
        XCTAssertEqual(Array(popular.prefix(EmojiProvider.wordKeywordLimit).map(\.item)),
                       word.filter { $0.item.kind == EmojiProvider.kind }.map(\.item))
        XCTAssertTrue(word.filter { $0.item.kind == EmojiProvider.kind }.allSatisfy { $0.pin == PinLevel.answer })
        XCTAssertFalse(popular.contains { $0.item.subtitle.hasPrefix("Recently Used") })
        XCTAssertFalse(popular.prefix(10).contains { $0.item.id.key == "🦖" })

        // Pick two through Return; the newest leads.
        for text in [":t-rex", ":rocket"] {
            let item = try XCTUnwrap(f.pipeline.setQuery(text).first).item
            XCTAssertEqual(try run(EmojiActions.copyID, on: item, query: text, f), .dismiss)
        }
        XCTAssertEqual(f.host.effects, [.copy("🦖"), .copy("🚀")])
        let rows = f.pipeline.setQuery(":")
        XCTAssertEqual(rows.prefix(2).map(\.item.id.key), ["🚀", "🦖"])
        XCTAssertEqual(rows[0].item.subtitle, "Recently Used")
        XCTAssertEqual(rows[1].item.subtitle, "Recently Used")
        XCTAssertFalse(rows[2].item.subtitle.hasPrefix("Recently Used"))
        XCTAssertEqual(rows.count, 50)
        XCTAssertEqual(Set(rows.map(\.item.id)).count, 50, "no duplicates")
        // The rest is the popular list, in order, without the two recents.
        XCTAssertEqual(rows.dropFirst(2).map(\.item.id.key),
                       Array(popular.map(\.item.id.key).filter { $0 != "🚀" && $0 != "🦖" }.prefix(48)))
    }

    // MARK: Actions

    func testReturnCopiesTheShownStringAndRecordsIt() throws {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        let item = try XCTUnwrap(f.pipeline.setQuery(":rocket").first).item
        let context = ActionContext(item: item, query: ":rocket", host: f.host)
        let actions = f.registry.actions(for: context)
        XCTAssertEqual(actions.map(\.id), [EmojiActions.copyID, EmojiActions.copyNameID], "no tones, not recent")
        let copy = try XCTUnwrap(f.registry.defaultAction(for: context))
        XCTAssertEqual(copy.id, EmojiActions.copyID)
        XCTAssertTrue(copy.isDefault)
        XCTAssertEqual(copy.title, "Copy Emoji")
        XCTAssertFalse(copy.needsConfirmation)
        XCTAssertTrue(actions.allSatisfy { $0.icon != .none })
        XCTAssertEqual(copy.perform(context), .dismiss)
        XCTAssertEqual(f.host.effects, [.copy("🚀")])
        XCTAssertEqual(f.store.searcher?.recents().map(\.entry.string), ["🚀"])
        // Now it is recent, so it can be removed again.
        XCTAssertEqual(f.registry.actions(for: context).map(\.id),
                       [EmojiActions.copyID, EmojiActions.copyNameID, EmojiActions.forgetUseID])
    }

    func testCopyNameCopiesTheNameAndDoesNotCountAsUse() throws {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        let item = try XCTUnwrap(f.pipeline.setQuery(":rocket").first).item
        XCTAssertEqual(try run(EmojiActions.copyNameID, on: item, query: ":rocket", f), .dismiss)
        XCTAssertEqual(f.host.effects, [.copy("Rocket")], "the name as the row and the action's subtitle show it")
        XCTAssertEqual(f.store.searcher?.recents().count, 0)
    }

    func testRemoveFromRecentlyUsedStaysOpenAndIsNotAPick() throws {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        let item = try XCTUnwrap(f.pipeline.setQuery(":rocket").first).item
        _ = try run(EmojiActions.copyID, on: item, query: ":rocket", f)
        let context = ActionContext(item: item, query: ":", host: f.host)
        let forget = try XCTUnwrap(f.registry.actions(for: context).first { $0.id == EmojiActions.forgetUseID })
        XCTAssertFalse(forget.countsAsPick)
        XCTAssertEqual(forget.perform(context), .keepOpen)
        XCTAssertEqual(f.store.searcher?.recents().count, 0)
        XCTAssertEqual(f.host.effects, [.copy("🚀")], "forgetting copies nothing")
        XCTAssertFalse(f.pipeline.setQuery(":").contains { $0.item.subtitle.hasPrefix("Recently Used") })
    }

    func testSkinToneListCopiesAndRemembersTheChoice() throws {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        let item = try XCTUnwrap(f.pipeline.setQuery(":thumbs up").first).item
        XCTAssertEqual(item.title, "Thumbs up")
        XCTAssertEqual(item.icon, .glyph("👍"))
        let context = ActionContext(item: item, query: ":thumbs up", host: f.host)
        XCTAssertEqual(f.registry.actions(for: context).map(\.id),
                       [EmojiActions.copyID, EmojiActions.skinToneID, EmojiActions.copyNameID])
        XCTAssertEqual(f.registry.defaultAction(for: context)?.id, EmojiActions.copyID)
        XCTAssertEqual(f.registry.actions(for: context).filter(\.opensList).map(\.id), [EmojiActions.skinToneID],
                       "Choose Skin Tone… opens a list: its row ends in a chevron")

        guard case .showActions(let title, let tones) = try run(EmojiActions.skinToneID, on: item, query: ":thumbs up", f) else {
            return XCTFail("expected a further list")
        }
        XCTAssertEqual(title, "Skin Tone for “thumbs up”", "the emoji’s name in sentence case, quoted")
        XCTAssertEqual(tones.map(\.title), ["Default", "Light", "Medium-Light", "Medium", "Medium-Dark", "Dark"])
        XCTAssertEqual(tones.map(\.icon), ["👍", "👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"].map { .glyph($0) })
        XCTAssertEqual(tones.map(\.subtitle), ["Current"] + Array(repeating: "", count: 5))
        XCTAssertEqual(Set(tones.map(\.id)).count, 6)
        XCTAssertEqual(f.host.effects, [], "opening the list copies nothing")
        XCTAssertEqual(f.store.searcher?.recents().count, 0)

        XCTAssertEqual(tones[5].perform(context), .dismiss)
        XCTAssertEqual(f.host.effects, [.copy("👍🏿")])
        XCTAssertEqual(f.store.searcher?.recents().map(\.string), ["👍🏿"])

        // The row now shows, and Return copies, the remembered tone; its id has not changed.
        let again = try XCTUnwrap(f.pipeline.setQuery(":thumbs up").first).item
        XCTAssertEqual(again.id, item.id)
        XCTAssertEqual(again.title, "Thumbs up")
        XCTAssertEqual(again.icon, .glyph("👍🏿"))
        XCTAssertEqual(again.payload, .text("👍🏿"))
        XCTAssertEqual(f.provider.item(for: item.id), again)
        _ = try run(EmojiActions.copyID, on: again, query: ":thumbs up", f)
        XCTAssertEqual(f.host.effects, [.copy("👍🏿"), .copy("👍🏿")])
        guard case .showActions(_, let second) = try run(EmojiActions.skinToneID, on: again, query: ":thumbs up", f) else {
            return XCTFail("expected a further list")
        }
        XCTAssertEqual(second.map(\.subtitle).firstIndex(of: "Current"), 5)
        // Other emoji are not affected by a per-emoji choice.
        XCTAssertEqual(f.pipeline.setQuery(":waving hand").first?.item.payload, .text("👋"))
    }

    func testActionsIgnoreOtherKinds() {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        let foreign = Item(id: ItemID(provider: "apps", key: "x"), kind: .app, title: "x", payload: .text("🚀"))
        XCTAssertTrue(EmojiActions(store: f.store).actions(for: ActionContext(item: foreign, query: "", host: f.host)).isEmpty)
    }

    // MARK: Settings page

    func testSettingsPageSetsTheDefaultToneAndClearsRecents() throws {
        let f = makeFixture(); defer { TemporaryStorage.remove(f.storage) }
        let pane = EmojiSettings.pane(store: f.store)
        XCTAssertEqual(pane.title, "Emoji")
        let fields = pane.fields()
        XCTAssertEqual(fields.map(\.id), ["usage", "defaultSkinTone", "clearRecents"])
        let tone = fields[1]
        XCTAssertEqual(tone.kind, .choice(["Default", "Light", "Medium-Light", "Medium", "Medium-Dark", "Dark"]))
        XCTAssertEqual(tone.get(), .string("Default"))
        tone.set(.string("Medium"))
        XCTAssertEqual(tone.get(), .string("Medium"))
        XCTAssertEqual(f.providerHost.indexChanges, ["emoji"])
        XCTAssertEqual(f.pipeline.setQuery(":thumbs up").first?.item.payload, .text("👍🏽"))
        tone.set(.string("Nonsense"))
        tone.set(.number(3))
        XCTAssertEqual(tone.get(), .string("Medium"))

        let item = try XCTUnwrap(f.pipeline.setQuery(":rocket").first).item
        _ = try run(EmojiActions.copyID, on: item, query: ":rocket", f)
        fields[2].set(.null)
        XCTAssertEqual(f.store.searcher?.recents().count, 0)
        XCTAssertEqual(f.store.searcher?.defaultSkinTone, .medium, "tones survive clearing")
        XCTAssertEqual(f.providerHost.indexChanges, ["emoji", "emoji"])
    }

    // MARK: The module, on a temporary storage root

    func testModuleRegistersAndPersistsUnderItsOwnFolder() throws {
        let storage = TemporaryStorage.make("monocle-emoji-module")
        defer { TemporaryStorage.remove(storage) }
        func boot() -> (ModuleRegistrar, QueryPipeline) {
            let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage), clock: clock)
            registrar.register(modules: [EmojiModule.self])
            XCTAssertEqual(try? FileManager.default.contentsOfDirectory(atPath: storage.url.path), existing,
                           "register reads and writes nothing")
            registrar.startAll(host: RecordingProviderHost(storage: storage))
            return (registrar, QueryPipeline(providers: registrar.providers))
        }
        var existing: [String] = []
        let (registrar, pipeline) = boot()
        XCTAssertTrue(EmojiModule.isImplemented)
        XCTAssertEqual(registrar.registeredModules, ["Emoji"])
        XCTAssertEqual(registrar.providers.map(\.id), ["emoji"])
        XCTAssertEqual(registrar.settingsPanes.map(\.id), ["Emoji"])
        XCTAssertNil(registrar.ranker)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [], "starting writes nothing")
        XCTAssertGreaterThan(registrar.providers[0].status.itemCount, 2000)
        XCTAssertNil(registrar.providers[0].status.message)

        let host = RecordingActionHost()
        let item = try XCTUnwrap(pipeline.setQuery("emoji rocket").first).item
        let action = try XCTUnwrap(registrar.actions.defaultAction(for: item, query: "emoji rocket", host: host))
        XCTAssertEqual(action.perform(ActionContext(item: item, query: "emoji rocket", host: host)), .dismiss)
        XCTAssertEqual(host.effects, [.copy("🚀")])
        registrar.stopAll()

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), ["Modules"])
        let folder = storage.moduleDirectory("Emoji")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["emoji-usage.json"])

        // A relaunch finds the pick again.
        existing = ["Modules"]
        let (_, second) = boot()
        XCTAssertEqual(second.setQuery(":").first?.item.id.key, "🚀")
    }

    func testNothingIsAnsweredBeforeStart() {
        let store = EmojiStore { EmojiSearcher(storage: InMemoryEmojiStorage()) }
        let provider = EmojiProvider(store: store)
        var rows: [Candidate] = []
        provider.query(Query(raw: ":rocket", text: "rocket", keyword: provider.keywords[0]), into: &rows)
        XCTAssertTrue(rows.isEmpty)
        XCTAssertEqual(provider.status.itemCount, 0)
        let host = RecordingActionHost()
        let item = EmojiProvider.item(for: EmojiEntry(string: "🚀", name: "rocket", category: .travelAndPlaces), shown: "🚀", recent: false)
        let actions = EmojiActions(store: store).actions(for: ActionContext(item: item, query: "", host: host))
        XCTAssertEqual(actions.map(\.id), [EmojiActions.copyID])
        XCTAssertEqual(actions[0].perform(ActionContext(item: item, query: "", host: host)), .dismiss)
        XCTAssertEqual(host.effects, [.copy("🚀")])
    }
}
