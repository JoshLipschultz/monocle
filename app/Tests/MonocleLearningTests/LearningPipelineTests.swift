import XCTest
import LearningKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleLearning

/// Learning end to end: fixture providers, the real `QueryPipeline`, the module as the app registers it.
@MainActor
final class LearningPipelineTests: XCTestCase {
    private var storage: StorageRoot!

    override func setUp() async throws { storage = TemporaryStorage.make("monocle-learning") }
    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    // MARK: The requirement

    /// "If I type 'ch' and 'chess' is the first result, but I always tap down to 'google chrome',
    /// it should learn that that's the association I want it to have."
    func testChLearnsGoogleChromeStepByStep() throws {
        let rig = Rig(storage: storage)
        let chrome = id("apps", "Google Chrome"), chess = id("apps", "Chess")

        // Before anything is learned: the text score decides. Chess starts with "ch".
        var rows = rig.pipeline.setQuery("ch")
        XCTAssertEqual(Array(rows.prefix(2)).map(\.item.title), ["Chess", "chapter one.txt"])
        let chessScore = try XCTUnwrap(rows.first { $0.item.id == chess }).score
        let chromeScore = try XCTUnwrap(rows.first { $0.item.id == chrome }).score
        XCTAssertEqual([chessScore, chromeScore], [64, 60])
        XCTAssertTrue(rows.allSatisfy { $0.pin == PinLevel.none && $0.tieBreak == 0 })
        XCTAssertFalse(rig.ranker.hasMemory(of: chrome, query: "ch"))

        // First pick: down to Google Chrome, Return. A boost of 1.5 units (12 points), no pin yet.
        let position = try XCTUnwrap(rows.firstIndex { $0.item.id == chrome })
        XCTAssertGreaterThan(position, 0)
        rig.pick("Google Chrome", for: "ch")
        rows = rig.pipeline.setQuery("ch")
        XCTAssertEqual(rows[0].item.id, chrome, "one pick already lifts it over a rival 4 points ahead")
        XCTAssertEqual(rows[0].score, chromeScore + 12)
        XCTAssertEqual(rows[0].pin, PinLevel.none, "not an override yet")
        XCTAssertEqual(rows[1].item.id, chess)
        XCTAssertEqual(rows[1].score, chessScore, "the row passed over loses nothing")
        XCTAssertTrue(rig.ranker.hasMemory(of: chrome, query: "ch"))
        XCTAssertFalse(rig.ranker.hasMemory(of: chess, query: "ch"))

        // Second pick running: the override. The boost has grown (2.25 units) and the row is pinned.
        rig.pick("Google Chrome", for: "ch")
        rows = rig.pipeline.setQuery("ch")
        XCTAssertEqual(rows[0].item.id, chrome)
        XCTAssertEqual(rows[0].pin, PinLevel.learned)
        XCTAssertEqual(rows[0].score, chromeScore + 18)
        XCTAssertEqual(rows.filter { $0.pin != PinLevel.none }.count, 1)

        // As typed: "Ch" and "ch " are the same abbreviation.
        XCTAssertEqual(rig.titles("Ch").first, "Google Chrome")
        XCTAssertEqual(rig.titles("ch ").first, "Google Chrome")

        // Neighbouring texts get a weaker boost and never the pin: half for one character away.
        let c = try XCTUnwrap(rig.row("Google Chrome", for: "c"))
        XCTAssertEqual(c.score, try XCTUnwrap(rig.baseline("Google Chrome", for: "c")).score + 9)
        XCTAssertEqual(c.pin, PinLevel.none)
        let chro = try XCTUnwrap(rig.row("Google Chrome", for: "chro"))
        XCTAssertEqual(chro.score, try XCTUnwrap(rig.baseline("Google Chrome", for: "chro")).score + 5, "a quarter, two characters away")
        let chrom = try XCTUnwrap(rig.row("Google Chrome", for: "chrom"))
        XCTAssertEqual(chrom.score, try XCTUnwrap(rig.baseline("Google Chrome", for: "chrom")).score, "nothing three characters away")
        // A text the association says nothing about is untouched: "che" is still Chess.
        XCTAssertEqual(rig.titles("che").first, "Chess")
        XCTAssertEqual(rig.titles("s").first, "Safari")

        // The other rows keep their order under the learned one.
        XCTAssertEqual(Array(rig.titles("ch").prefix(4)), ["Google Chrome", "Chess", "chapter one.txt", "church notes.md"])
    }

    func testOnePickDoesNotBuryAClearlyBetterMatch() throws {
        // "Notes" starts with "no"; "Keynote" only has it inside a word: 24 points behind.
        let apps = FixtureProvider(id: "apps", kind: .app, config: .apps, names: ["Notes", "Keynote"])
        let rig = Rig(storage: storage, providers: [apps])
        var rows = rig.pipeline.setQuery("no")
        XCTAssertEqual(rows.map(\.item.title), ["Notes", "Keynote"])
        XCTAssertEqual(rows.map(\.score), [64, 40])

        // One pick is a nudge of 12: the clearly better match stays on top.
        rig.pick("Keynote", for: "no")
        rows = rig.pipeline.setQuery("no")
        XCTAssertEqual(rows.map(\.item.title), ["Notes", "Keynote"])
        XCTAssertEqual(rows.map(\.score), [64, 52])
        // The same pick again is a habit: first, whatever the text score.
        rig.pick("Keynote", for: "no")
        rows = rig.pipeline.setQuery("no")
        XCTAssertEqual(rows.map(\.item.title), ["Keynote", "Notes"])
        XCTAssertEqual(rows.map(\.pin), [PinLevel.learned, PinLevel.none])
        XCTAssertLessThan(rows[0].score, rows[1].score, "by the pin, not by the score")
    }

    // MARK: Anti-flapping

    func testAnOverrideChangesHandsOnlyAfterTwoPicksRunning() {
        let rig = Rig(storage: storage)
        func top() -> (String, Int32) { let r = rig.pipeline.setQuery("ch")[0]; return (r.item.title, r.pin) }

        rig.pick("Google Chrome", for: "ch")
        rig.pick("Google Chrome", for: "ch")
        XCTAssertTrue(top() == ("Google Chrome", PinLevel.learned))

        // One stray pick of Chess changes nothing at the top.
        rig.pick("Chess", for: "ch")
        XCTAssertTrue(top() == ("Google Chrome", PinLevel.learned))
        // Alternating never flips it either: X X Y X Y X.
        rig.pick("Google Chrome", for: "ch")
        rig.pick("Chess", for: "ch")
        XCTAssertTrue(top() == ("Google Chrome", PinLevel.learned))
        rig.pick("Google Chrome", for: "ch")
        XCTAssertTrue(top() == ("Google Chrome", PinLevel.learned))

        // A real change of habit: Chess twice running takes the override.
        rig.pick("Chess", for: "ch")
        XCTAssertTrue(top() == ("Google Chrome", PinLevel.learned))
        rig.pick("Chess", for: "ch")
        XCTAssertTrue(top() == ("Chess", PinLevel.learned))
        let rows = rig.pipeline.setQuery("ch")
        XCTAssertEqual(rows.filter { $0.pin == PinLevel.learned }.count, 1, "one override per text")
        XCTAssertEqual(rows[1].item.title, "Google Chrome", "the old habit keeps its boost, without the pin")
    }

    func testAlternatingFromTheStartNeverPins() {
        let rig = Rig(storage: storage)
        for _ in 0..<3 {
            rig.pick("Google Chrome", for: "ch")
            rig.pick("Chess", for: "ch")
        }
        XCTAssertTrue(rig.pipeline.setQuery("ch").allSatisfy { $0.pin == PinLevel.none })
    }

    // MARK: Items that are gone, or beyond the top 50

    func testALearnedItemThatNoLongerExistsLeavesNoTrace() throws {
        var rig = Rig(storage: storage)
        rig.pick("Google Chrome", for: "ch")
        rig.pick("Google Chrome", for: "ch")
        rig.pick("church notes.md", for: "chu")
        rig.registrar.stopAll()

        // Relaunch: Chrome was uninstalled, and the files provider is not there at all.
        let apps = FixtureProvider(id: "apps", kind: .app, config: .apps, names: fixtureApps.filter { $0 != "Google Chrome" })
        rig = Rig(storage: storage, providers: [apps])
        XCTAssertEqual(rig.ranker.learnedItemIDs(for: Query(raw: "ch")).first, id("apps", "Google Chrome"), "still remembered")
        let rows = rig.pipeline.setQuery("ch")
        XCTAssertEqual(rows.map(\.item.title), ["Chess"])
        XCTAssertEqual(rows[0].pin, PinLevel.none)
        XCTAssertEqual(rig.titles("chu"), [])
        // Nothing is pruned because an item is missing now (an index may only be loading):
        // installing Chrome again brings the association back.
        rig.registrar.stopAll()
        rig = Rig(storage: storage)
        XCTAssertEqual(rig.titles("ch").first, "Google Chrome")
        XCTAssertEqual(rig.titles("chu").first, "church notes.md")
    }

    func testALearnedItemCutOffByTheTopFiftyComesBackWithItsRealScore() throws {
        let names = (0..<60).map { "C\($0)" } + ["Zed Catalog"]
        let apps = FixtureProvider(id: "apps", kind: .app, config: .apps, names: names)
        let rig = Rig(storage: storage, providers: [apps])
        XCTAssertFalse(rig.titles("c").contains("Zed Catalog"), "sixty better matches: cut off")

        rig.pick("Zed Catalog", for: "ca")
        rig.pick("Zed Catalog", for: "ca")
        let rows = rig.pipeline.setQuery("c")
        XCTAssertEqual(rows.count, 50)
        XCTAssertEqual(Set(rows.map(\.item.id)).count, 50)
        let row = try XCTUnwrap(rows.first { $0.item.title == "Zed Catalog" })
        // 36 is what the engine gives "c" at the start of a later word; 9 is half of the boost for "ca".
        XCTAssertEqual(row.score, 36 + 9)
        XCTAssertEqual(rows[0].item.title, "Zed Catalog")
        XCTAssertEqual(row.pin, PinLevel.none, "the override is for \"ca\" only")
        XCTAssertEqual(rig.pipeline.setQuery("ca")[0].pin, PinLevel.learned)
        // It does not match "q", whatever is remembered.
        XCTAssertEqual(rig.titles("q"), [])
    }

    // MARK: Kinds

    func testFilesAndAppsAreBothLearnable() throws {
        let rig = Rig(storage: storage)
        XCTAssertEqual(Array(rig.titles("ch").prefix(4)), ["Chess", "chapter one.txt", "church notes.md", "Google Chrome"])

        // A file learned over an application: apps only win on EQUAL scores.
        rig.pick("church notes.md", for: "ch")
        XCTAssertEqual(rig.titles("ch").first, "church notes.md")
        rig.pick("church notes.md", for: "ch")
        var rows = rig.pipeline.setQuery("ch")
        XCTAssertEqual(rows[0].item.kind, .file)
        XCTAssertEqual(rows[0].pin, PinLevel.learned)
        XCTAssertEqual(rows[1].item.title, "Chess")

        // An application learned for another text, at the same time.
        rig.pick("Calculator", for: "c")
        rig.pick("Calculator", for: "c")
        rows = rig.pipeline.setQuery("c")
        XCTAssertEqual(rows[0].item.title, "Calculator")
        XCTAssertEqual(rows[0].item.kind, .app)
        XCTAssertEqual(rows[0].pin, PinLevel.learned)
        // Two providers using the same key are two items.
        XCTAssertNotEqual(StoredID.encode(id("apps", "Chess")), StoredID.encode(id("files", "Chess")))
        XCTAssertEqual(StoredID.decode(StoredID.encode(id("files", "a/b: c.txt"))), id("files", "a/b: c.txt"))
        XCTAssertNil(StoredID.decode("no separator"))
    }

    func testCalculatorAndAnswerRowsAreNeverLearned() throws {
        let calc = AnswerProvider(id: "calc", kind: .calculation, trigger: "2+2")
        let text = AnswerProvider(id: "currency", kind: .text, trigger: "5 usd")
        let apps = FixtureProvider(id: "apps", kind: .app, config: .apps, names: fixtureApps)
        let rig = Rig(storage: storage, providers: [apps, calc, text])

        for _ in 0..<3 {
            rig.pick("4", for: "2+2")
            rig.pick("4", for: "5 usd")
        }
        for kind in [MonocleCore.ItemKind.action, .clipboard] {
            let item = Item(id: id("x", "row"), kind: kind, title: "Row")
            rig.ranker.recordPick(PickEvent(query: "ro", item: item, position: 0, topItemID: nil, actionID: .open, date: rig.clock.now()))
        }
        XCTAssertEqual(rig.ranker.learnedPicks(), [])
        XCTAssertFalse(rig.ranker.hasAnything)
        XCTAssertFalse(rig.ranker.hasMemory(of: calc.answer.id, query: "2+2"))
        XCTAssertEqual(rig.ranker.learnedItemIDs(for: Query(raw: "2+2")), [])
        let row = try XCTUnwrap(rig.pipeline.setQuery("2+2").first)
        XCTAssertEqual([row.score, row.pin, row.tieBreak], [100, PinLevel.answer, 0], "the answer row is exactly as its provider made it")
        XCTAssertEqual(rig.registrar.actions.actions(for: calc.answer, query: "2+2", host: rig.host).map(\.id), [])
        // Nothing to save, so nothing was written.
        XCTAssertEqual(rig.scheduler.pendingCount, 0)
        rig.registrar.stopAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.learningFile.path))
    }

    // MARK: Persistence

    func testLearningSurvivesARelaunch() throws {
        var rig = Rig(storage: storage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.moduleDirectory("Learning").path), "nothing on disk before a pick")
        rig.pick("Google Chrome", for: "ch")
        rig.pick("Google Chrome", for: "ch")
        rig.pick("chapter one.txt", for: "one")
        // Three picks, one debounced save scheduled, nothing written yet.
        XCTAssertEqual(rig.scheduler.pendingCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.learningFile.path))
        // Quit: onStop flushes.
        rig.registrar.stopAll()
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.learningFile.path))
        let onDisk = try FileManager.default.contentsOfDirectory(atPath: storage.url.appendingPathComponent("Modules").path)
        XCTAssertEqual(onDisk, ["Learning"], "everything persistent is under the module's own folder")

        // Relaunch: a new registrar, a new ranker, the same storage.
        rig = Rig(storage: storage)
        let rows = rig.pipeline.setQuery("ch")
        XCTAssertEqual(rows[0].item.title, "Google Chrome")
        XCTAssertEqual(rows[0].pin, PinLevel.learned)
        XCTAssertEqual(rows[0].score, 60 + 18)
        XCTAssertEqual(rig.ranker.learnedPicks().map(\.query), ["ch", "one"])
        XCTAssertTrue(rig.ranker.hasMemory(of: id("files", "chapter one.txt"), query: "one"))
        // The run survives too: one stray pick still does not take the override.
        rig.pick("Chess", for: "ch")
        XCTAssertEqual(rig.pipeline.setQuery("ch")[0].item.title, "Google Chrome")
    }

    func testTheDebouncedSaveWritesWithoutQuitting() {
        var rig = Rig(storage: storage)
        rig.pick("Google Chrome", for: "ch")
        rig.pick("Google Chrome", for: "ch")
        rig.scheduler.runAll()  // the two seconds passed
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.learningFile.path))
        // A crash now loses nothing: a second launch without stopAll() reads it.
        rig = Rig(storage: storage)
        XCTAssertEqual(rig.pipeline.setQuery("ch")[0].pin, PinLevel.learned)
    }

    func testADamagedStoreIsMovedAsideAndLearningStartsEmpty() throws {
        let directory = storage.moduleDirectory("Learning")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("learning.json"))
        let rig = Rig(storage: storage)
        XCTAssertEqual(rig.ranker.store?.loadStatus, .corruptMovedAside)
        XCTAssertEqual(rig.titles("ch").first, "Chess")
        rig.pick("Google Chrome", for: "ch")
        rig.registrar.stopAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), ["learning.corrupt.json", "learning.json"])
    }

    // MARK: Usage as a tie-break

    func testUsageBreaksTiesInWholeStepsAndFades() throws {
        let files = FixtureProvider(id: "files", kind: .file, config: .files, names: fixtureFiles, priorities: [200, 100, 0])
        let apps = FixtureProvider(id: "apps", kind: .app, config: .apps, names: fixtureApps)
        let rig = Rig(storage: storage, providers: [apps, files])
        // Equal scores; the provider's own value (a date, say) puts "chapter one.txt" first.
        XCTAssertEqual(Array(rig.titles("ch").prefix(3)), ["Chess", "chapter one.txt", "church notes.md"])

        // Use "church notes.md" under an unrelated text: nothing is learned for "ch", only usage.
        rig.pick("church notes.md", for: "notes")
        var rows = rig.pipeline.setQuery("ch")
        XCTAssertEqual(Array(rows.prefix(3)).map(\.item.title), ["Chess", "church notes.md", "chapter one.txt"])
        let used = rows[1]
        XCTAssertEqual(used.score, 62, "usage is never added to the score")
        XCTAssertEqual(used.pin, PinLevel.none)
        XCTAssertEqual(used.tieBreak & 0xFFFF, 100, "the provider's low 16 bits are left alone")
        let steps = used.tieBreak >> 16
        XCTAssertTrue((1...TieBreak.maxUsageSteps).contains(steps))
        XCTAssertEqual(rows[2].tieBreak, 200)
        XCTAssertFalse(rig.ranker.hasMemory(of: used.item.id, query: "ch"), "usage alone is not a learned pick")
        XCTAssertEqual(rows[0].item.title, "Chess", "usage never beats a better text match")

        // More use, more steps.
        for _ in 0..<5 { rig.pick("church notes.md", for: "notes") }
        let more = try XCTUnwrap(rig.row("church notes.md", for: "ch")).tieBreak >> 16
        XCTAssertGreaterThan(more, steps)

        // 30-day half-life: after a year it is nearly gone, but any usage still outranks a date.
        rig.clock.advance(days: 365)
        rows = rig.pipeline.setQuery("ch")
        let faded = try XCTUnwrap(rows.first { $0.item.title == "church notes.md" })
        XCTAssertLessThan(faded.tieBreak >> 16, more / 100)
        XCTAssertGreaterThanOrEqual(faded.tieBreak >> 16, 1)
        XCTAssertEqual(faded.tieBreak & 0xFFFF, 100)
        XCTAssertEqual(Array(rows.prefix(3)).map(\.item.title), ["Chess", "church notes.md", "chapter one.txt"])
    }

    func testTheTieBreakAddIsClamped() throws {
        let rig = Rig(storage: storage)
        let item = try XCTUnwrap(rig.pick("Notes", for: "no"))
        for start in [Int32.max, Int32.max - 10, Int32.max - 70_000, 65_535, 0, -5, Int32.min] {
            var rows = [MonocleCore.Candidate(item: item, score: Int32.max - 3, tieBreak: start)]
            rig.ranker.rerank(query: Query(raw: "no"), candidates: &rows)
            XCTAssertGreaterThanOrEqual(rows[0].tieBreak, start)
            XCTAssertEqual((rows[0].tieBreak - start) % TieBreak.usageStep, 0, "whole steps only, from \(start)")
            XCTAssertEqual(rows[0].score, Int32.max, "the boost saturates instead of wrapping")
        }
    }

    // MARK: Subsets

    func testWhatARowGetsDoesNotDependOnTheOtherRows() throws {
        let rig = Rig(storage: storage)
        rig.pick("Google Chrome", for: "ch")
        rig.pick("Google Chrome", for: "ch")
        rig.pick("church notes.md", for: "ch")
        rig.pick("chapter one.txt", for: "cha")
        rig.pick("Chess", for: "che")

        for text in ["ch", "c", "cha", "che"] {
            let query = Query(raw: text)
            var all: [MonocleCore.Candidate] = []
            for p in rig.registrar.providers { p.query(query, into: &all) }
            let plain = all
            rig.ranker.rerank(query: query, candidates: &all)
            XCTAssertEqual(all.map(\.item.id), plain.map(\.item.id), "rows are never added, removed or moved")
            XCTAssertNotEqual(all, plain)
            // Each row alone.
            for (i, row) in plain.enumerated() {
                var one = [row]
                rig.ranker.rerank(query: query, candidates: &one)
                XCTAssertEqual(one[0], all[i], "\(row.item.title) for \(text)")
            }
            // One provider's rows, and the rows in reverse.
            var filesOnly = plain.filter { $0.item.id.provider == "files" }
            rig.ranker.rerank(query: query, candidates: &filesOnly)
            XCTAssertEqual(filesOnly, all.filter { $0.item.id.provider == "files" })
            var reversed = Array(plain.reversed())
            rig.ranker.rerank(query: query, candidates: &reversed)
            XCTAssertEqual(reversed, Array(all.reversed()))
        }
    }

    func testMoreRowsThanOneRunOfTheKit() throws {
        // 150 known rows: three runs of at most 64 through the kit, each row still gets its own numbers.
        let names = (0..<150).map { "Cab \($0)" }
        let apps = FixtureProvider(id: "apps", kind: .app, config: .apps, names: names)
        let rig = Rig(storage: storage, providers: [apps])
        for name in names { rig.ranker.recordPick(PickEvent(query: "", item: apps.makeItem(name), position: 0, topItemID: nil, actionID: .open, date: rig.clock.now())) }
        XCTAssertEqual(rig.ranker.learnedPicks(), [], "an empty text teaches usage only")
        let target = apps.makeItem("Cab 140")
        for _ in 0..<2 { rig.ranker.recordPick(PickEvent(query: "cab", item: target, position: 3, topItemID: nil, actionID: .open, date: rig.clock.now())) }
        var rows = names.map { MonocleCore.Candidate(item: apps.makeItem($0), score: 10) }
        rig.ranker.rerank(query: Query(raw: "cab"), candidates: &rows)
        XCTAssertEqual(rows.map(\.item.title), names)
        XCTAssertTrue(rows.allSatisfy { $0.tieBreak >= TieBreak.usageStep })
        XCTAssertEqual(rows.filter { $0.pin == PinLevel.learned }.map(\.item.title), ["Cab 140"])
        XCTAssertEqual(rows.filter { $0.score != 10 }.map(\.item.title), ["Cab 140"])
        // The pipeline brings it back although the provider's top 50 does not hold it.
        XCTAssertEqual(rig.pipeline.setQuery("cab")[0].item.title, "Cab 140")
    }

    // MARK: Keywords

    func testNothingLearnedWithoutAKeywordCarriesOverToIt() throws {
        // Rows of a kind that takes neighbouring texts' boosts into its score (files): what is
        // tested here is the keyword's boundary, not which kinds carry boosts.
        let web = FixtureProvider(id: "web", kind: .file, config: .apps, names: ["Web Cats", "Cat Videos", "World Clock"])
        web.keywords = [ProviderKeyword(prefix: "w", requiresSpace: true, exclusive: true)]
        let apps = FixtureProvider(id: "apps", kind: .app, config: .apps, names: fixtureApps)
        let rig = Rig(storage: storage, providers: [apps, web])
        let cats = id("web", "Web Cats")

        // Learned for the plain text "w" (no space: the keyword is not active).
        rig.pick("Web Cats", for: "w")
        rig.pick("Web Cats", for: "w")
        XCTAssertEqual(rig.pipeline.setQuery("w")[0].pin, PinLevel.learned)
        XCTAssertNil(rig.pipeline.query.keyword)

        // "w c": the keyword is active. "w" is two characters away, but it is not this keyword's memory.
        var row = try XCTUnwrap(rig.row("Web Cats", for: "w c"))
        XCTAssertNotNil(rig.pipeline.query.keyword)
        let plain = try XCTUnwrap(rig.baseline("Web Cats", for: "w c"))
        XCTAssertEqual(row.score, plain.score, "no boost carried from the keyword-less text")
        XCTAssertEqual(row.pin, PinLevel.none)
        XCTAssertEqual(rig.ranker.learnedItemIDs(for: rig.pipeline.query), [])
        XCTAssertFalse(rig.ranker.hasMemory(of: cats, query: "w c"))
        XCTAssertEqual(rig.registrar.actions.actions(for: row.item, query: "w c", host: rig.host).map(\.id), [.assignAbbreviation],
                       "no Forget; an abbreviation can still be assigned")
        XCTAssertGreaterThanOrEqual(row.tieBreak, TieBreak.usageStep, "usage is about the item, not the text")

        // A pick made under the keyword is remembered under its own text like any other.
        rig.pick("Web Cats", for: "w c")
        row = try XCTUnwrap(rig.row("Web Cats", for: "w c"))
        XCTAssertEqual(row.score, plain.score + 12)
        XCTAssertEqual(rig.ranker.learnedItemIDs(for: rig.pipeline.query), [cats])
        XCTAssertTrue(rig.ranker.hasMemory(of: cats, query: "w c"))
        rig.pick("Web Cats", for: "w c")
        XCTAssertEqual(try XCTUnwrap(rig.row("Web Cats", for: "w c")).pin, PinLevel.learned)
        // And carries to its neighbours under the same keyword ("w cat" is two characters on).
        let further = try XCTUnwrap(rig.row("Web Cats", for: "w cat"))
        XCTAssertEqual(further.score, try XCTUnwrap(rig.baseline("Web Cats", for: "w cat")).score + 5)

        // The keyword with nothing after it has the plain text's key ("w "): nothing is learned
        // for it and nothing learned for the plain "w" applies to it, only usage.
        let bare = Query(raw: "w ", text: "", keyword: web.keywords[0])
        var alone = [try XCTUnwrap(rig.baseline("Web Cats", for: "w c"))]
        let before = alone[0]
        rig.ranker.rerank(query: bare, candidates: &alone)
        XCTAssertEqual([alone[0].score, alone[0].pin], [before.score, PinLevel.none])
        XCTAssertEqual(rig.ranker.learnedItemIDs(for: bare), [])
        XCTAssertFalse(rig.ranker.hasMemory(of: cats, query: "w "))
        let countBefore = rig.ranker.learnedPicks().first { $0.query == "w" }?.count
        rig.ranker.recordPick(PickEvent(query: "w ", item: before.item, position: 0, topItemID: nil, actionID: .open, date: rig.clock.now()))
        XCTAssertEqual(rig.ranker.learnedPicks().first { $0.query == "w" }?.count, countBefore)

        // Forgetting it under the keyword leaves what was learned for the plain "w".
        rig.ranker.forget(itemID: cats, query: "w c")
        XCTAssertFalse(rig.ranker.hasMemory(of: cats, query: "w c"))
        XCTAssertEqual(try XCTUnwrap(rig.row("Web Cats", for: "w c")).score, plain.score)
        XCTAssertTrue(rig.ranker.hasMemory(of: cats, query: "w"))
        XCTAssertEqual(rig.pipeline.setQuery("w")[0].pin, PinLevel.learned)
    }

    // MARK: Cost

    /// Fifty candidates, all known to the store, a text with an override, boosts and neighbours.
    /// The kit's own numbers (9 us, no allocation) are for a release build; this checks that the
    /// adapter adds nothing of another order and prints what it measured.
    func testPerKeystrokeCostWithFiftyCandidates() throws {
        let names = (0..<50).map { "Cargo \($0)" } + (0..<300).map { "Other \($0)" }
        let apps = FixtureProvider(id: "apps", kind: .app, config: .apps, names: names)
        let rig = Rig(storage: storage, providers: [apps])
        let now = rig.clock.now()
        // A store with some history: 350 items used, 300 learned texts, several under "c...".
        for (i, name) in names.enumerated() {
            let text = i < 50 ? "ca\(i % 7)" : "o\(i)"
            rig.ranker.recordPick(PickEvent(query: text, item: apps.makeItem(name), position: 1, topItemID: nil, actionID: .open, date: now))
        }
        for text in ["c", "ca", "car"] {
            for _ in 0..<2 {
                rig.ranker.recordPick(PickEvent(query: text, item: apps.makeItem("Cargo 7"), position: 1, topItemID: nil, actionID: .open, date: now))
            }
        }
        let query = Query(raw: "ca")
        var plain: [MonocleCore.Candidate] = []
        apps.query(query, into: &plain)
        XCTAssertEqual(plain.count, 50)

        func median(_ xs: [Double]) -> Double { xs.sorted()[xs.count / 2] }
        let rounds = 400
        var arrays = (0..<rounds).map { _ in plain.map { $0 } }  // each uniquely referenced
        for i in 0..<20 { rig.ranker.rerank(query: query, candidates: &arrays[i]) }  // warm up
        arrays = (0..<rounds).map { _ in plain.map { $0 } }
        var rerank: [Double] = [], ids: [Double] = [], whole: [Double] = []
        for i in 0..<rounds {
            var t = DispatchTime.now().uptimeNanoseconds
            rig.ranker.rerank(query: query, candidates: &arrays[i])
            rerank.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000)
            t = DispatchTime.now().uptimeNanoseconds
            _ = rig.ranker.learnedItemIDs(for: query)
            ids.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000)
            t = DispatchTime.now().uptimeNanoseconds
            _ = rig.pipeline.setQuery("ca")
            whole.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000)
        }
        XCTAssertEqual(arrays[0].filter { $0.pin == PinLevel.learned }.map(\.item.title), ["Cargo 7"])
        XCTAssertTrue(arrays[0].allSatisfy { $0.tieBreak >= TieBreak.usageStep })

        var passthrough: [Double] = []
        let bare = QueryPipeline(providers: [apps])
        for _ in 0..<rounds {
            let t = DispatchTime.now().uptimeNanoseconds
            _ = bare.setQuery("ca")
            passthrough.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000)
        }
        #if DEBUG
        let build = "debug", limit = 2_000.0
        #else
        let build = "release", limit = 100.0
        #endif
        print(String(format: "[learning bench, %@] rerank K=50: median %.1f us, p99 %.1f us; learnedItemIDs: median %.1f us; setQuery with learning: median %.1f us, without: %.1f us",
                     build, median(rerank), rerank.sorted()[rounds * 99 / 100], median(ids), median(whole), median(passthrough)))
        XCTAssertLessThan(median(rerank), limit, "rerank of 50 known candidates (\(build) build)")
        XCTAssertLessThan(median(ids), limit)
    }
}
