import XCTest
import MonocleCore
import MonocleTestSupport
import ClipboardKit
@testable import MonocleClipboard

@MainActor
final class ClipboardModuleTests: XCTestCase {
    // MARK: Off by default

    /// Registered, started, queried, shown and stopped with the default settings: no pasteboard
    /// was made, none was read, and nothing was written.
    func testOffByDefaultNeverTouchesThePasteboardOrTheDisk() throws {
        let f = Fixture()
        defer { f.remove() }
        XCTAssertTrue(ClipboardModule.isImplemented)
        XCTAssertEqual(f.registrar.providers.map(\.id), ["clipboard"])
        XCTAssertFalse(ClipboardOptions.read(f.settings.settings).enabled)

        f.pasteboard.put(text: "copied before anything was asked")
        for text in ["clip ", "clipboard ", "clip copied", "clipboard history", "clear clipboard history", "show cl", "copied"] {
            XCTAssertEqual(f.titles(text), [], text)
        }
        f.pipeline.launcherDidShow()
        f.scheduler.fire()
        f.registrar.reindexAll()
        _ = try f.pane()
        f.registrar.stopAll()

        XCTAssertEqual(f.pasteboardsMade.value, 0, "no pasteboard object exists while the history is off")
        XCTAssertEqual(f.schedulersMade.value, 0)
        XCTAssertEqual(f.sourceAppAsked.value, 0)
        XCTAssertEqual(f.pasteboard.totalReads, 0, "not even the change count")
        XCTAssertEqual(f.scheduler.pending, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.storage.url.path), [], "nothing written while off")
    }

    /// The app's own entry point (the one that names the real pasteboard) only registers.
    func testThePublicEntryPointOnlyRegisters() throws {
        let storage = TemporaryStorage.make("monocle-clipboard-public")
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                        clock: FixedClock(date: Fixture.start))
        registrar.register(modules: [ClipboardModule.self])
        XCTAssertEqual(registrar.registeredModules, ["Clipboard"])
        XCTAssertEqual(registrar.providers.map(\.id), ["clipboard"])
        XCTAssertEqual(registrar.settingsPanes.map(\.title), ["Clipboard History"])
        XCTAssertEqual(registrar.menuCommands.map(\.title), ["Clipboard History"])
        XCTAssertEqual(registrar.menuCommands.first?.isChecked?(), false)
        XCTAssertEqual(registrar.kindRanks, [ClipboardProvider.commandKind: 3])
        XCTAssertNil(registrar.ranker)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [])
        // Not started: with the default (off) a start would make nothing either, but the real
        // pasteboard is kept out of reach of the tests altogether.
    }

    func testKeywordsAreTheTwoWordsAndNotExclusive() {
        let f = Fixture()
        defer { f.remove() }
        XCTAssertEqual(f.provider.keywords.map(\.prefix), ["clip", "clipboard"])
        XCTAssertTrue(f.provider.keywords.allSatisfy { $0.requiresSpace && !$0.exclusive })
        XCTAssertEqual(f.pipeline.keywordConflicts, [])
        for command in ClipboardProvider.Command.allCases {
            XCTAssertFalse(command.title.lowercased().hasPrefix("clip "))
            XCTAssertFalse(command.title.lowercased().hasPrefix("clipboard "))
        }
    }

    // MARK: Turning it on

    func testTurningOnRecordsOnlyWhatIsCopiedAfterwards() throws {
        let f = Fixture()
        defer { f.remove() }
        f.pasteboard.put(text: "on the clipboard before the switch")
        f.turnOn()
        XCTAssertEqual(f.pasteboardsMade.value, 1)
        XCTAssertEqual(f.pasteboard.typeReads + f.pasteboard.dataReads, 0, "the baseline is the change count alone")
        f.scheduler.fire()
        XCTAssertEqual(f.titles("clip "), [], "what was there before is never read")
        XCTAssertEqual(f.pasteboard.typeReads + f.pasteboard.dataReads, 0)

        f.copy("first thing")
        f.copy("second thing", from: Fixture.notes)
        XCTAssertEqual(f.titles("clip "), ["second thing", "first thing"], "most recent first")
        XCTAssertEqual(f.titles("clipboard "), ["second thing", "first thing"])
        XCTAssertEqual(f.providerHost.indexChanges.suffix(2), ["clipboard", "clipboard"], "one index change per copy")
        XCTAssertEqual(f.sourceAppAsked.value, 2, "the frontmost app is asked once per copy")
    }

    func testTheSwitchInTheStatusMenuIsTheSameSetting() throws {
        let f = Fixture()
        defer { f.remove() }
        let command = try XCTUnwrap(f.registrar.menuCommands.first { $0.title == "Clipboard History" })
        XCTAssertEqual(command.isChecked?(), false)
        command.run()
        XCTAssertEqual(command.isChecked?(), true)
        XCTAssertEqual(try f.field("enabled").get(), .bool(true))
        f.copy("kept")
        XCTAssertEqual(f.titles("clip "), ["kept"])
        command.run()
        XCTAssertEqual(command.isChecked?(), false)
    }

    func testTurningOffStopsReadingAndKeepsWhatWasKept() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("kept from before")
        f.turnOff()
        XCTAssertEqual(f.scheduler.pending, 0, "no timer while off")
        let reads = f.pasteboard.totalReads
        f.pasteboard.put(text: "copied while off")
        f.scheduler.fire()
        f.pipeline.launcherDidShow()
        XCTAssertEqual(f.pasteboard.totalReads, reads, "nothing reads the pasteboard once it is off")
        XCTAssertEqual(f.titles("clip "), ["kept from before"])

        // On again: a new pasteboard object, and what was copied meanwhile is not picked up.
        f.turnOn()
        XCTAssertEqual(f.pasteboardsMade.value, 2)
        f.scheduler.fire()
        XCTAssertEqual(f.titles("clip "), ["kept from before"])
        f.copy("after turning on again")
        XCTAssertEqual(f.titles("clip "), ["after turning on again", "kept from before"])
    }

    func testAHistoryFromAnEarlierRunIsShownWhileOffWithoutAPasteboard() throws {
        let storage = TemporaryStorage.make("monocle-clipboard-relaunch")
        let first = Fixture(storage: storage)
        first.turnOn()
        first.copy("survives a relaunch")
        let id = try first.row("survives a relaunch").id
        first.turnOff()
        first.registrar.stopAll()

        let second = Fixture(storage: storage)
        defer { second.remove() }
        XCTAssertFalse(ClipboardOptions.read(second.settings.settings).enabled)
        XCTAssertEqual(second.titles("clip "), ["survives a relaunch"])
        XCTAssertEqual(try second.row("survives a relaunch").id, id, "ids are stable across a relaunch")
        XCTAssertEqual(second.pasteboardsMade.value, 0)
        XCTAssertEqual(second.pasteboard.totalReads, 0)
    }

    func testTheNewestCopyIsThereWhenTheLauncherShows() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.pasteboard.put(text: "copied a moment ago")       // no tick yet
        XCTAssertEqual(f.titles("clip "), [])
        f.pipeline.launcherDidShow()
        XCTAssertEqual(f.titles("clip "), ["copied a moment ago"])
    }

    // MARK: Storage

    func testTheHistoryLivesUnderTheStorageRootWithTheKitsModes() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("mode check")
        f.copy(String(repeating: "long text ", count: 1000))          // over the inline limit: a blob
        XCTAssertEqual(f.directory.path, f.storage.url.appendingPathComponent("Modules/Clipboard").path)
        XCTAssertEqual(try f.mode(f.directory), 0o700)
        XCTAssertEqual(try f.mode(f.directory.appendingPathComponent("index.json")), 0o600)
        let blobs = f.directory.appendingPathComponent("blobs")
        XCTAssertEqual(try f.mode(blobs), 0o700)
        let files = try FileManager.default.contentsOfDirectory(atPath: blobs.path)
        XCTAssertEqual(files.count, 1)
        for name in files { XCTAssertEqual(try f.mode(blobs.appendingPathComponent(name)), 0o600) }
        // Nothing of the module's is anywhere else under the root.
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: f.storage.url.path)), ["Modules", "settings.json"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.storage.url.appendingPathComponent("Modules").path), ["Clipboard"])
    }

    // MARK: Capture rules

    func testConcealedAndTransientCopiesAreSkippedWithoutReadingThem() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("hunter2", markers: [PasteboardType.concealed])
        XCTAssertEqual(f.pasteboard.dataReads, 0, "a concealed item's data is never read")
        f.copy("one-time code", markers: [PasteboardType.transient])
        f.copy("generated", markers: [PasteboardType.autoGenerated])
        f.copy("from a manager", markers: ["com.agilebits.onepassword"])
        XCTAssertEqual(f.pasteboard.dataReads, 0)
        XCTAssertEqual(f.titles("clip "), [])
        XCTAssertEqual(f.titles("clip hunter"), [])
        XCTAssertTrue(try XCTUnwrap(f.field("status").get().stringValue).contains("The last copy was skipped: it was marked as a secret"))

        f.copy("ordinary text")
        XCTAssertEqual(f.titles("clip "), ["ordinary text"])
        XCTAssertFalse(try XCTUnwrap(f.field("status").get().stringValue).contains("skipped"))
        // Nothing of the skipped copies reached the disk.
        let index = try String(contentsOf: f.directory.appendingPathComponent("index.json"), encoding: .utf8)
        for secret in ["hunter2", "one-time code", "generated", "from a manager"] { XCTAssertFalse(index.contains(secret)) }
    }

    func testCopiesFromExcludedAppsAreSkippedAndTheListIsTheUsers() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        // The kit's password managers are excluded from the start.
        f.copy("a password", from: SourceApp(bundleID: "com.apple.Passwords", name: "Passwords"))
        XCTAssertEqual(f.pasteboard.dataReads, 0, "an excluded app's copy is never read")
        XCTAssertEqual(f.titles("clip "), [])
        XCTAssertTrue(try XCTUnwrap(f.field("status").get().stringValue).contains("it came from an app under Never record from"))

        // The user adds an app through the settings page.
        let table = try f.field("excludedApps")
        XCTAssertEqual(table.kind, .applicationList, "chosen from the applications, kept by bundle identifier")
        let shown = try XCTUnwrap(table.get().arrayValue).compactMap(\.stringValue)
        XCTAssertEqual(shown, ClipboardConfiguration.defaultExcludedBundleIDs.sorted())
        table.set(.array((shown + [" Fixture.Notes ", "", "fixture.notes"]).map { .string($0) }))
        XCTAssertEqual(ClipboardOptions.read(f.settings.settings).excludedApps.last, "Fixture.Notes", "trimmed, once")
        f.copy("from the notes app", from: Fixture.notes)
        f.copy("from the browser", from: Fixture.safari)
        XCTAssertEqual(f.titles("clip "), ["from the browser"])

        // And takes one away again.
        try f.field("excludedApps").set(.array([]))
        f.copy("notes again", from: Fixture.notes)
        f.copy("passwords again", from: SourceApp(bundleID: "com.apple.Passwords"))
        XCTAssertEqual(f.titles("clip "), ["passwords again", "notes again", "from the browser"])
    }

    func testBlankCopiesAndImagesAreNotKeptAndFormattedTextIsKeptAsText() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("   \n\t ")
        f.clock.advance(60)
        f.pasteboard.put([(PasteboardType.png, Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3]))])
        f.scheduler.fire()
        XCTAssertEqual(f.titles("clip "), [])
        XCTAssertTrue(try XCTUnwrap(f.field("status").get().stringValue).contains("it was not text or a file"))

        f.clock.advance(60)
        f.pasteboard.put([(PasteboardType.plainText, Data("bold words".utf8)), (PasteboardType.rtf, Data("{\\rtf1 \\b bold words}".utf8))])
        f.scheduler.fire()
        let row = try f.row("bold words")
        XCTAssertTrue(row.subtitle.hasPrefix("Just now · "), row.subtitle)
        let id = row.id.key
        XCTAssertEqual(f.provider.storeForTests.history?.pasteboardRepresentations(for: id).map(\.type), [PasteboardType.plainText],
                       "what cannot be given back is not stored")
    }

    func testDuplicatesMoveToTheTopWithTheSameID() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("alpha")
        f.copy("beta")
        let id = try f.row("alpha").id
        f.copy("alpha")
        XCTAssertEqual(f.titles("clip "), ["alpha", "beta"])
        XCTAssertEqual(try f.row("alpha").id, id)
    }

    // MARK: Rows

    func testRowsShowAOneLinePreviewAndKindTimeAndApp() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("  first line\n\tsecond   line  ", from: Fixture.safari)
        f.copy(files: ["/Fixtures/Folder/report.txt"], from: Fixture.notes)
        f.copy(files: ["/Fixtures/Folder/a.txt", "/Fixtures/Folder/b.txt", "/Fixtures/Folder/c.txt"], from: nil)
        f.clock.advance(3 * 3600)

        let rows = f.rows("clip ")
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0.item.kind == .clipboard && $0.pin == PinLevel.answer })
        let text = try f.row("first line second line")
        XCTAssertEqual(text.subtitle, "3 hours ago · Fixture Browser", "the icon says it is text")
        XCTAssertEqual(text.icon, .symbol("doc.plaintext"))
        XCTAssertEqual(text.payload, .none)
        XCTAssertFalse(text.title.contains("\n"))

        XCTAssertEqual(rows[1].item.subtitle, "3 hours ago · Fixture Notes", "the file’s icon says it is a file")
        XCTAssertEqual(rows[1].item.icon, .fileIcon(path: "/Fixtures/Folder/report.txt"))
        XCTAssertTrue(rows[1].item.title.contains("report.txt"))
        XCTAssertEqual(rows[0].item.subtitle, "3 files · 3 hours ago", "no app known: none named")
        for row in rows { XCTAssertFalse(row.item.subtitle.hasSuffix("."), "a fragment, no full stop") }
        // The provider finds each of its rows again by id.
        for row in rows { XCTAssertEqual(f.provider.item(for: row.item.id), row.item) }
        XCTAssertNil(f.provider.item(for: ItemID(provider: "clipboard", key: "no-such-id")))
    }

    func testAgesReadInWholeUnits() {
        let now = Fixture.start
        func age(_ seconds: TimeInterval) -> String { ClipboardText.age(of: now.addingTimeInterval(-seconds), now: now) }
        XCTAssertEqual(age(0), "Just now")
        XCTAssertEqual(age(-500), "Just now", "a clock that stepped back")
        XCTAssertEqual(age(59), "Just now")
        XCTAssertEqual(age(60), "1 minute ago")
        XCTAssertEqual(age(59 * 60), "59 minutes ago")
        XCTAssertEqual(age(3600), "1 hour ago")
        XCTAssertEqual(age(23 * 3600), "23 hours ago")
        XCTAssertEqual(age(30 * 3600), "Yesterday")
        XCTAssertEqual(age(3 * 86_400), "3 days ago")
        XCTAssertEqual(age(90 * 86_400), "3 months ago")
        XCTAssertEqual(age(800 * 86_400), "2 years ago")
        XCTAssertEqual(ClipboardText.abbreviated("/Users/someone/Library/X", home: "/Users/someone"), "~/Library/X")
        XCTAssertEqual(ClipboardText.abbreviated("/tmp/elsewhere", home: "/Users/someone"), "/tmp/elsewhere")
    }

    func testTextAfterTheKeywordFilters() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("Invoice 2026-114 for the garden work")
        f.copy("the Garden gate code is not a secret")
        f.copy("meeting notes: budget, GARDEN, roof", from: Fixture.notes)
        f.copy("https://example.com/unrelated")
        f.copy("an email body\nwhose second paragraph mentions the garden far beyond the title "
               + String(repeating: "filler ", count: 30) + "hidden-word")

        XCTAssertEqual(f.titles("clip unrelated"), ["https://example.com/unrelated"])
        XCTAssertEqual(f.titles("clip nothing-like-this"), [])
        XCTAssertEqual(f.titles("clip GARDEN").count, 4, "case does not matter")
        // A title that starts with the text, then one where it starts a word, then newer first.
        XCTAssertEqual(f.titles("clip the garden").first, "the Garden gate code is not a secret")
        XCTAssertEqual(f.titles("clip invoice"), ["Invoice 2026-114 for the garden work"])
        // Found only in the text beyond the title: still found, under the rows whose title shows it.
        XCTAssertEqual(f.titles("clip hidden-word").count, 1)
        // Every word must be there; their order does not matter.
        XCTAssertEqual(f.titles("clip roof budget"), ["meeting notes: budget, GARDEN, roof"])
        XCTAssertEqual(f.titles("clip roof invoice"), [])
        // The app it was copied from finds it too.
        XCTAssertEqual(f.titles("clip fixture notes"), ["meeting notes: budget, GARDEN, roof"])
        // Without the keyword the items say nothing.
        XCTAssertEqual(f.titles("garden"), [])
        XCTAssertEqual(f.titles("invoice"), [])
        XCTAssertEqual(f.titles("clipgarden"), [])
    }

    func testTitleMatchesRankAboveMatchesInTheRestOfTheText() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("zebra crossing rules")                                              // starts the title
        f.copy("the zebra enclosure")                                               // starts a word
        f.copy("unzebraed text")                                                    // inside a word
        f.copy(String(repeating: "padding ", count: 20) + "and a zebra at the end") // beyond the title
        let rows = f.rows("clip zebra")
        XCTAssertEqual(rows.map(\.item.title).prefix(3), ["zebra crossing rules", "the zebra enclosure", "unzebraed text"])
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows[0].score, ScoreScale.prefixMatch(queryLength: 5))
        XCTAssertEqual(rows[1].score, ScoreScale.wordStartMatch(queryLength: 5))
        XCTAssertGreaterThan(rows[2].score, rows[3].score)
        XCTAssertLessThan(rows[2].score, rows[1].score)
    }

    func testOnlyFiftyRowsAreOfferedAndTheRestComeBackByID() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        for i in 1...70 { f.copy("entry number \(i) of many", after: 1) }
        var all: [Candidate] = []
        f.provider.query(Query(raw: "clip ", text: "", keyword: f.provider.keywords[0]), into: &all)
        XCTAssertEqual(all.count, 50)
        XCTAssertEqual(all.first?.item.title, "entry number 70 of many")
        XCTAssertEqual(all.map(\.tieBreak), all.map(\.tieBreak).sorted(by: >), "recency through the tie-break")
        XCTAssertTrue(all.allSatisfy { (0...TieBreak.providerMax).contains($0.tieBreak) })

        var filtered: [Candidate] = []
        let query = Query(raw: "clip many", text: "many", keyword: f.provider.keywords[0])
        f.provider.query(query, into: &filtered)
        XCTAssertEqual(filtered.count, 50)
        XCTAssertEqual(filtered.first?.item.title, "entry number 70 of many")

        // An old one, beyond the cut, comes back for a learned pick with the score it would have had.
        let old = try XCTUnwrap(f.provider.storeForTests.history?.items.last)
        XCTAssertEqual(old.title, "entry number 1 of many")
        let oldID = ItemID(provider: "clipboard", key: old.id)
        XCTAssertFalse(filtered.contains { $0.item.id == oldID })
        let back = try XCTUnwrap(f.provider.candidate(for: oldID, query: query))
        XCTAssertEqual(back.score, filtered[0].score)
        XCTAssertLessThan(back.tieBreak, filtered[49].tieBreak)
        XCTAssertNil(f.provider.candidate(for: oldID, query: Query(raw: "clip zzz", text: "zzz", keyword: f.provider.keywords[0])))
        XCTAssertNil(f.provider.candidate(for: oldID, query: Query(raw: "many")), "no keyword, no item")
    }

    func testRowsAreAboveANeighboursRowsUnderTheKeyword() throws {
        // A neighbour that answers the same text: the keyword is not exclusive, so it still answers.
        let storage = TemporaryStorage.make("monocle-clipboard-neighbour")
        defer { TemporaryStorage.remove(storage) }
        let f = Fixture(storage: storage)
        f.turnOn()
        f.copy("clip art licence")
        let neighbour = FixtureProvider(id: "apps", kind: .app, names: ["Clip Art Studio", "Clipboard Viewer"])
        let pipeline = QueryPipeline(providers: [neighbour, f.provider], ranker: PassthroughRanker())
        XCTAssertEqual(pipeline.setQuery("clip").map(\.item.title).prefix(1), ["Clip Art Studio"], "the application is found by its name")
        let rows = pipeline.setQuery("clip art")
        XCTAssertEqual(rows.first?.item.title, "clip art licence", "the history row is pinned above")
        XCTAssertTrue(rows.contains { $0.item.title == "Clip Art Studio" }, "and the application is still there")
        f.registrar.stopAll()
    }

    // MARK: Learning

    /// A ranker that boosts what it is told to, the way learned usage does (ARCHITECTURE 6).
    @MainActor
    final class BoostingRanker: Ranker {
        var boosts: [ItemID: Int32] = [:]
        var picks: [PickEvent] = []
        func learnedItemIDs(for query: Query) -> [ItemID] { Array(boosts.keys) }
        func rerank(query: Query, candidates: inout [Candidate]) {
            for i in candidates.indices {
                guard let boost = boosts[candidates[i].item.id] else { continue }
                candidates[i].score += boost
                candidates[i].tieBreak += TieBreak.usageStep
            }
        }
        func recordPick(_ event: PickEvent) { picks.append(event) }
        func forget(itemID: ItemID, query: String?) { boosts[itemID] = nil }
        func hasMemory(of itemID: ItemID, query: String) -> Bool { boosts[itemID] != nil }
    }

    /// The plain list stays in order of time whatever was picked from it or near it.
    func testUsageNeverReordersThePlainListAndPicksFromItDoNotCount() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        for i in 1...60 { f.copy("copy \(i) of the report", after: 1) }
        let ranker = BoostingRanker()
        let pipeline = QueryPipeline(providers: [f.provider], ranker: ranker)
        let plain = pipeline.setQuery("clip ").map(\.item.title)
        XCTAssertEqual(plain.first, "copy 60 of the report")

        // A habit from a neighbouring text, at the size a ranker adds (a few steps of the text
        // scale), on an old row and on one beyond the first fifty: the order does not change.
        let history = try XCTUnwrap(f.provider.storeForTests.history)
        let old = ItemID(provider: "clipboard", key: history.items[40].id)
        let beyond = ItemID(provider: "clipboard", key: history.items[58].id)
        ranker.boosts = [old: 3 * ScoreScale.prefixMatch(queryLength: 8), beyond: 3 * ScoreScale.prefixMatch(queryLength: 8)]
        XCTAssertEqual(pipeline.setQuery("clip ").map(\.item.title), plain)

        // Return on the plain list is not a pick; after a filter text it is.
        let row = try f.row("copy 60 of the report")
        XCTAssertFalse(try XCTUnwrap(f.actions(for: row, query: "clip ").first).countsAsPick)
        XCTAssertFalse(try XCTUnwrap(f.actions(for: row, query: "Clipboard   ").first).countsAsPick)
        XCTAssertTrue(try XCTUnwrap(f.actions(for: row, query: "clip 60").first).countsAsPick)
        XCTAssertTrue(try XCTUnwrap(f.actions(for: row, query: "clipboard report").first).countsAsPick)
        // And there a learned row does move up, as anywhere else in the launcher.
        XCTAssertEqual(pipeline.setQuery("clip report").first?.item.id, old)
        XCTAssertEqual(ClipboardProvider.filterText(in: "clip inv "), "inv")
        XCTAssertEqual(ClipboardProvider.filterText(in: "clip "), "")
        XCTAssertNil(ClipboardProvider.filterText(in: "clip"))
        XCTAssertNil(ClipboardProvider.filterText(in: "invoice"))
    }

    // MARK: Putting an item back

    func testReturnWritesExactlyWhatTheKitGivesBackForText() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        let long = "line one\n  line two with\ttabs\n" + String(repeating: "x", count: 6000)   // over the inline limit
        f.copy("short text")
        f.copy(long)
        for (title, full) in [("short text", "short text"), (try XCTUnwrap(f.titles("clip ").first), long)] {
            let item = try f.row(title)
            let representations = try XCTUnwrap(f.provider.storeForTests.history?.pasteboardRepresentations(for: item.id.key))
            XCTAssertEqual(representations, [PasteboardRepresentation(type: PasteboardType.plainText, data: Data(full.utf8))])
            let action = try XCTUnwrap(f.registrar.actions.defaultAction(for: item, query: "clip ", host: f.actionHost))
            XCTAssertEqual(action.id, ClipboardActions.copyID)
            XCTAssertEqual(action.title, "Copy Text")
            XCTAssertEqual(action.subtitle, "Ready to paste with ⌘V")
            XCTAssertEqual(action.icon, .symbol("doc.on.doc"))
            XCTAssertFalse(action.needsConfirmation)
            f.actionHost.effects = []
            XCTAssertEqual(action.perform(ActionContext(item: item, query: "clip ", host: f.actionHost)), .dismiss)
            // One write, and it is the kit's (type, data) list: the plain-text type with these bytes.
            XCTAssertEqual(f.actionHost.effects, [.copy(String(decoding: representations[0].data, as: UTF8.self))])
            XCTAssertEqual(f.actionHost.effects, [.copy(full)])
        }
    }

    func testReturnPutsOneFileBackAsAFileAndSeveralAsTheirPaths() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        let one = "/Fixtures/Folder/report final.txt"
        let many = ["/Fixtures/Folder/a.txt", "/Fixtures/Folder/b.txt"]
        f.copy(files: [one])
        f.copy(files: many)
        let rows = f.rows("clip ")
        let history = try XCTUnwrap(f.provider.storeForTests.history)

        // One file: the kit's list names it under the file-URL type; it goes back as that file.
        let single = rows[1].item
        let singleList = history.pasteboardRepresentations(for: single.id.key)
        XCTAssertEqual(singleList.last, PasteboardRepresentation(type: PasteboardType.fileURL,
                                                                 data: Data(URL(fileURLWithPath: one).absoluteString.utf8)))
        XCTAssertEqual(ClipboardRestore.plan(for: singleList), .file(URL(fileURLWithPath: one)))
        let copyFile = try XCTUnwrap(f.actions(for: single).first)
        XCTAssertEqual(copyFile.title, "Copy File")
        XCTAssertEqual(copyFile.perform(ActionContext(item: single, query: "clip ", host: f.actionHost)), .dismiss)
        XCTAssertEqual(f.actionHost.effects, [.copyFile(URL(fileURLWithPath: one))])

        // Copy Path copies what its subtitle shows.
        let copyPath = try XCTUnwrap(f.actions(for: single).first { $0.id == ClipboardActions.copyPathID })
        XCTAssertEqual(copyPath.title, "Copy Path")
        XCTAssertEqual(copyPath.subtitle, one)
        f.actionHost.effects = []
        XCTAssertEqual(copyPath.perform(ActionContext(item: single, query: "clip ", host: f.actionHost)), .dismiss)
        XCTAssertEqual(f.actionHost.effects, [.copy(copyPath.subtitle)])

        // Several files: the host can write one file or a string, so the kit's plain-text
        // representation (the paths, one per line) goes back, and the action says so.
        let several = rows[0].item
        let severalList = history.pasteboardRepresentations(for: several.id.key)
        let text = try XCTUnwrap(severalList.first { $0.type == PasteboardType.plainText })
        XCTAssertEqual(text.data, Data(many.joined(separator: "\n").utf8))
        let copyPaths = try XCTUnwrap(f.actions(for: several).first)
        XCTAssertEqual(copyPaths.title, "Copy Paths")
        XCTAssertEqual(copyPaths.subtitle, "Copies the 2 paths as text")
        XCTAssertNil(f.actions(for: several).first { $0.id == ClipboardActions.copyPathID }, "it would repeat the default")
        f.actionHost.effects = []
        XCTAssertEqual(copyPaths.perform(ActionContext(item: several, query: "clip ", host: f.actionHost)), .dismiss)
        XCTAssertEqual(f.actionHost.effects, [.copy(String(decoding: text.data, as: UTF8.self))])
    }

    func testRestorePlanReadsTheKitsListAndNothingElse() {
        XCTAssertNil(ClipboardRestore.plan(for: []))
        XCTAssertNil(ClipboardRestore.plan(for: [PasteboardRepresentation(type: PasteboardType.png, data: Data([1, 2, 3]))]),
                     "image data has no way through the host")
        XCTAssertEqual(ClipboardRestore.plan(for: [
            PasteboardRepresentation(type: PasteboardType.plainText, data: Data("plain".utf8)),
            PasteboardRepresentation(type: PasteboardType.rtf, data: Data("{\\rtf1 plain}".utf8)),
        ]), .text("plain"))
    }

    /// The launcher's own write is not a new copy: the item stays where it was, once.
    func testPuttingAnItemBackIsNotRecordedAsANewCopy() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("older", from: Fixture.notes)
        f.copy("newer")
        let host = WritingActionHost(pasteboard: f.pasteboard)       // the write lands on the fake pasteboard
        let older = try f.row("older")
        XCTAssertEqual(try f.run(ClipboardActions.copyID, on: older, host: host), .dismiss)
        XCTAssertEqual(host.recorder.effects, [.copy("older")])
        f.frontmost.set(SourceApp(bundleID: "app.monocle.personal", name: "Monocle"))
        f.scheduler.fire()
        XCTAssertEqual(f.titles("clip "), ["newer", "older"], "not moved, not duplicated")
        XCTAssertTrue(try f.row("older").subtitle.hasSuffix("Fixture Notes"), "still attributed to where it was copied")
        // The next real copy is recorded as usual.
        f.copy("after that")
        XCTAssertEqual(f.titles("clip "), ["after that", "newer", "older"])
    }

    func testAnItemThatIsGoneSaysSoInsteadOfCopying() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("here and gone")
        let item = try f.row("here and gone")
        let actions = f.actions(for: item)
        XCTAssertTrue(f.provider.storeForTests.delete(id: item.id.key))
        for action in actions {
            XCTAssertEqual(action.perform(ActionContext(item: item, query: "clip ", host: f.actionHost)),
                           .failed("This item is no longer in the clipboard history"), action.title)
        }
        XCTAssertEqual(f.actionHost.effects, [])
        XCTAssertEqual(f.actions(for: item).count, 0)
    }

    // MARK: The other actions

    func testTheActionListIsWellFormed() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("some text")
        f.copy(files: ["/Fixtures/Folder/one.txt"])
        for item in f.rows("clip ").map(\.item) {
            let actions = f.actions(for: item)
            XCTAssertEqual(actions.filter(\.isDefault).count, 1)
            XCTAssertTrue(actions[0].isDefault)
            XCTAssertEqual(Set(actions.map(\.id)).count, actions.count)
            XCTAssertEqual(actions.last?.id, ClipboardActions.deleteID, "the destructive one is last")
            XCTAssertEqual(actions.filter(\.isDestructive).map(\.title), ["Delete from Clipboard History"])
            for action in actions {
                XCTAssertFalse(action.subtitle.isEmpty, action.title)
                XCTAssertFalse(action.subtitle.hasSuffix("."), action.title)
                XCTAssertNotEqual(action.title, "Copy to Clipboard")
                if action.title.hasPrefix("Copy") { XCTAssertEqual(action.icon, .symbol("doc.on.doc")) }
            }
        }
        XCTAssertEqual(f.actions(for: try f.row("some text")).map(\.title), ["Copy Text", "Pin", "Delete from Clipboard History"])
    }

    func testPinKeepsAnItemFirstAndThroughTheLimits() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("keep me")
        f.copy("newer one")
        let changes = f.providerHost.indexChanges.count
        XCTAssertEqual(try f.run(ClipboardActions.pinID, on: try f.row("keep me")), .keepOpen)
        XCTAssertEqual(f.providerHost.indexChanges.count, changes + 1)
        XCTAssertEqual(f.titles("clip "), ["keep me", "newer one"], "pinned first")
        let pinned = try f.row("keep me")
        XCTAssertTrue(pinned.subtitle.hasPrefix("Pinned · ") && !pinned.subtitle.contains("Text"), pinned.subtitle)
        let actions = f.actions(for: pinned)
        XCTAssertEqual(actions.map(\.title), ["Copy Text", "Unpin", "Delete from Clipboard History"])
        XCTAssertFalse(try XCTUnwrap(actions.first { $0.id == ClipboardActions.pinID }).countsAsPick)

        // Older than the age limit: the unpinned item goes at the next tick, the pinned one stays.
        f.clock.advance(31 * 86_400)
        f.scheduler.fire()
        XCTAssertEqual(f.titles("clip "), ["keep me"])
        XCTAssertEqual(try f.run(ClipboardActions.pinID, on: try f.row("keep me")), .keepOpen)
        XCTAssertEqual(f.titles("clip "), [], "unpinned, it is under the age limit again")
    }

    func testDeleteRemovesOneItemAtOnce() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("stays")
        f.copy("goes away")
        let item = try f.row("goes away")
        let delete = try XCTUnwrap(f.actions(for: item).first { $0.id == ClipboardActions.deleteID })
        XCTAssertTrue(delete.isDestructive)
        XCTAssertFalse(delete.needsConfirmation)
        XCTAssertFalse(delete.countsAsPick)
        XCTAssertEqual(delete.perform(ActionContext(item: item, query: "clip ", host: f.actionHost)), .keepOpen)
        XCTAssertEqual(f.titles("clip "), ["stays"])
        XCTAssertNil(f.provider.item(for: item.id))
        XCTAssertFalse(try String(contentsOf: f.directory.appendingPathComponent("index.json"), encoding: .utf8).contains("goes away"))
        XCTAssertEqual(f.actionHost.effects, [])
    }

    // MARK: The commands

    func testCommandsAnswerToTheirNamesOnlyWhileThereIsAHistory() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        XCTAssertEqual(f.titles("clear clipboard history"), [], "nothing to clear yet")
        XCTAssertEqual(f.titles("clipboard"), [])
        f.copy("something")
        XCTAssertEqual(f.titles("clear clipboard history"), ["Clear Clipboard History"])
        XCTAssertEqual(f.titles("cl"), ["Clear Clipboard History", "Show Clipboard History"])
        XCTAssertEqual(f.titles("clip"), ["Clear Clipboard History", "Show Clipboard History"].sorted { $0.count < $1.count })
        XCTAssertEqual(f.titles("show"), ["Show Clipboard History"])
        XCTAssertEqual(f.titles("history"), ["Clear Clipboard History", "Show Clipboard History"].sorted { $0.count < $1.count })
        XCTAssertEqual(f.titles("c"), [], "from two letters on")
        XCTAssertEqual(f.titles("lear"), [], "never the middle of a word")
        XCTAssertEqual(f.titles("chy"), [], "never scattered letters")
        // Under the keyword the commands are found by name too, below the items.
        f.copy("how to clear a cache")
        XCTAssertEqual(f.titles("clip clear"), ["how to clear a cache", "Clear Clipboard History"])
        let rows = f.rows("clear")
        XCTAssertEqual(rows.first?.item.kind, ClipboardProvider.commandKind)
        XCTAssertEqual(rows.first?.score, ScoreScale.prefixMatch(queryLength: 5))
        XCTAssertEqual(rows.first?.pin, PinLevel.none)
        XCTAssertEqual(f.rows("history").first?.score, ScoreScale.wordStartMatch(queryLength: 7))
        for row in f.rows("cl") {
            XCTAssertEqual(f.provider.item(for: row.item.id), row.item)
            XCTAssertEqual(f.provider.candidate(for: row.item.id, query: Query(raw: "cl")), row)
        }
    }

    func testShowClipboardHistoryPutsTheKeywordInTheField() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("something")
        let show = try f.row("Show Clipboard History", in: "show clip")
        let action = try XCTUnwrap(f.actions(for: show, query: "show clip").first)
        XCTAssertTrue(action.isDefault)
        XCTAssertEqual(action.perform(ActionContext(item: show, query: "show clip", host: f.actionHost)), .setQuery("clip "))
        XCTAssertEqual(f.titles("clip "), ["something"])
        XCTAssertEqual(f.actionHost.effects, [])
    }

    func testClearClipboardHistoryAsksAndThenDeletesEverything() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        f.copy("one")
        f.copy("two")
        f.copy(String(repeating: "blob ", count: 2000))
        XCTAssertTrue(f.provider.storeForTests.setPinned(true, id: try f.row("one").id.key))
        let clear = try f.row("Clear Clipboard History", in: "clear clip")
        XCTAssertEqual(clear.subtitle, "Deletes every item, pinned ones included")
        let actions = f.actions(for: clear, query: "clear clip")
        XCTAssertEqual(actions.count, 1)
        let action = actions[0]
        XCTAssertTrue(action.isDefault)
        XCTAssertTrue(action.needsConfirmation, "the launcher asks first")
        XCTAssertTrue(action.isDestructive)
        XCTAssertFalse(action.countsAsPick)
        XCTAssertEqual(action.confirmationMessage, "Clear the clipboard history?")
        XCTAssertEqual(action.confirmationDetail, "All 3 items will be deleted, pinned ones included. You can’t undo this.")
        XCTAssertEqual(action.confirmationButton, "Clear History")
        XCTAssertTrue(action.losesData, "the history cannot be got back: a critical alert")
        // The settings page offers the same thing with the same question, as a button that asks first.
        let button = try f.field("clear")
        XCTAssertEqual(button.kind, .button(title: "Clear Clipboard History…"))
        XCTAssertEqual(button.confirmation, SettingsConfirmation(
            message: "Clear the clipboard history?", detail: "All 3 items will be deleted, pinned ones included. You can’t undo this.",
            button: "Clear History", losesData: true))
        // Building the list changed nothing.
        XCTAssertEqual(f.titles("clip ").count, 3)

        XCTAssertEqual(action.perform(ActionContext(item: clear, query: "clear clip", host: f.actionHost)), .dismiss)
        XCTAssertEqual(f.titles("clip "), [])
        XCTAssertEqual(f.titles("clear clip"), [], "nothing left to clear")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.directory.appendingPathComponent("blobs").path), [])
        // The kit deletes the index with the items; whatever is left names none of them.
        let index = (try? String(contentsOf: f.directory.appendingPathComponent("index.json"), encoding: .utf8)) ?? ""
        XCTAssertFalse(index.contains("one") || index.contains("two"))
        XCTAssertEqual(f.actionHost.effects, [])
        // Still recording afterwards.
        f.copy("a fresh start")
        XCTAssertEqual(f.titles("clip "), ["a fresh start"])
        // And the page's button, once the window has asked: gone again, and the button with it.
        XCTAssertEqual(try f.field("clear").confirmation?.detail, "The one item in it will be deleted. You can’t undo this.")
        try f.field("clear").set(.null)
        XCTAssertEqual(f.titles("clip "), [])
        XCTAssertFalse(try f.pane().contains { $0.id == "clear" }, "nothing to clear: no button")
    }

    // MARK: Settings

    func testThePageSaysWhatIsKeptWhereWhatIsSkippedAndHowToClearIt() throws {
        let f = Fixture()
        defer { f.remove() }
        let pane = try XCTUnwrap(f.registrar.settingsPanes.first)
        XCTAssertEqual(pane.id, "Clipboard")
        XCTAssertEqual(pane.title, "Clipboard History")
        let fields = pane.fields()
        // Round 3: one switch whose help says it all, one status line, the limits, the apps;
        // no button to clear while nothing is kept.
        XCTAssertEqual(fields.map(\.id), ["enabled", "status", "historySize", "retentionDays", "excludedApps"])
        XCTAssertEqual(fields[0].kind, .toggle)
        XCTAssertEqual(fields[0].get(), .bool(false), "off by default")
        XCTAssertTrue(fields[0].help.contains("on this Mac only"))
        XCTAssertTrue(fields[0].help.contains("password managers"))
        XCTAssertTrue(fields[0].help.contains("“clip”"))
        func text(_ id: String) throws -> String { try XCTUnwrap(f.field(id).get().stringValue) }
        XCTAssertEqual(try text("status"), "Off · Nothing kept")
        XCTAssertEqual(try f.field("historySize").get(), .number(200))
        XCTAssertEqual(try f.field("retentionDays").get(), .number(30))
        for field in fields where !field.help.isEmpty { XCTAssertTrue(field.help.hasSuffix("."), field.id) }
        // Reading the page made nothing.
        XCTAssertEqual(f.pasteboardsMade.value, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.storage.url.path), [])
    }

    func testTheSwitchOnThePageTurnsRecordingOnAndThePageFollows() throws {
        let f = Fixture()
        defer { f.remove() }
        var reread: [String] = []
        f.registrar.observeSettingsPanes { reread.append($0) }
        try f.field("enabled").set(.bool(true))
        XCTAssertTrue(ClipboardOptions.read(f.settings.settings).enabled)
        XCTAssertEqual(f.pasteboardsMade.value, 1)
        XCTAssertEqual(try f.field("status").get().stringValue, "Recording · Nothing kept yet")
        reread = []
        f.copy("one")
        XCTAssertEqual(reread, ["Clipboard"], "a copy makes the open page read its numbers again")
        f.copy("two")
        XCTAssertTrue(f.provider.storeForTests.setPinned(true, id: try f.row("one").id.key))
        XCTAssertEqual(try f.field("status").get().stringValue, "Recording · 2 items, 1 pinned")
        try f.field("enabled").set(.bool(false))
        XCTAssertEqual(try f.field("status").get().stringValue, "Off · 2 items, 1 pinned")
        // The setting is in settings.json under modules.Clipboard and survives a reload.
        let saved = SettingsStore(storage: f.storage)
        XCTAssertEqual(saved.settings.modules["Clipboard"]?["enabled"], .bool(false))
    }

    func testSizeAndAgeLimitsApplyAtOnce() throws {
        let f = Fixture()
        defer { f.remove() }
        f.turnOn()
        for i in 1...15 { f.copy("item \(i)", after: 3600) }
        XCTAssertEqual(f.titles("clip ").count, 15)
        try f.field("historySize").set(.number(10))
        XCTAssertEqual(f.titles("clip ").count, 10, "the oldest beyond the size are deleted")
        XCTAssertEqual(f.titles("clip ").first, "item 15")
        try f.field("historySize").set(.number(3))
        XCTAssertEqual(ClipboardOptions.read(f.settings.settings).historySize, 10, "clamped to the range of the control")
        try f.field("historySize").set(.number(99_999))
        XCTAssertEqual(ClipboardOptions.read(f.settings.settings).historySize, 1000)

        f.clock.advance(40 * 3600)
        try f.field("retentionDays").set(.number(2))
        XCTAssertEqual(f.titles("clip "), ["item 15", "item 14", "item 13", "item 12", "item 11", "item 10", "item 9", "item 8", "item 7"],
                       "copied no more than two days ago")
        XCTAssertEqual(try f.field("retentionDays").get(), .number(2))
    }

    func testOptionsDecodeTolerantly() throws {
        func decode(_ json: String) throws -> ClipboardOptions {
            try JSONDecoder().decode(ClipboardOptions.self, from: Data(json.utf8))
        }
        XCTAssertEqual(try decode("{}"), ClipboardOptions())
        XCTAssertFalse(try decode(#"{"enabled": "yes"}"#).enabled, "a mistyped switch is off")
        XCTAssertTrue(try decode(#"{"enabled": true}"#).enabled)
        let odd = try decode(#"{"historySize": 5, "retentionDays": 9000, "excludedApps": [" a.b ", "A.B", ""], "storeImages": true}"#)
        XCTAssertEqual(odd.historySize, 10)
        XCTAssertEqual(odd.retentionDays, 365)
        XCTAssertEqual(odd.excludedApps, ["a.b"])
        let defaults = ClipboardOptions()
        XCTAssertEqual(defaults.historySize, 200)
        XCTAssertEqual(defaults.retentionDays, 30)
        XCTAssertEqual(Set(defaults.excludedApps), ClipboardConfiguration.defaultExcludedBundleIDs)
        let configuration = defaults.configuration
        XCTAssertEqual(configuration.maxItems, 200)
        XCTAssertEqual(configuration.maxAge, 30 * 86_400)
        XCTAssertFalse(configuration.captureImages)
        XCTAssertFalse(configuration.captureRichText)
        XCTAssertTrue(configuration.captureFiles)
    }

    func testAnUnreadableHistoryIsReportedAndCanBeCleared() throws {
        let storage = TemporaryStorage.make("monocle-clipboard-newer")
        let directory = storage.moduleDirectory("Clipboard")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"schemaVersion": 99, "items": []}"#.utf8).write(to: directory.appendingPathComponent("index.json"))
        let f = Fixture(storage: storage)
        defer { f.remove() }
        XCTAssertEqual(f.titles("clip "), [])
        XCTAssertTrue(try XCTUnwrap(f.field("problem").get().stringValue).contains("newer version of Monocle"))
        let clear = try f.row("Clear Clipboard History", in: "clear clipboard")
        let action = try XCTUnwrap(f.actions(for: clear, query: "clear clipboard").first)
        XCTAssertEqual(action.confirmationDetail, "The saved history will be deleted. You can’t undo this.")
        XCTAssertEqual(action.perform(ActionContext(item: clear, query: "clear clipboard", host: f.actionHost)), .dismiss)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("index.json").path))
    }
}
