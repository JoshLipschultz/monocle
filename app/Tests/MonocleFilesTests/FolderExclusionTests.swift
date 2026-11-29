import XCTest
import FileIndexKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleFiles

/// Excluded folders (SPEC 22) over a real `FileIndex`, on folders this file creates in the
/// temporary directory. No other folder is read.
@MainActor
final class FolderExclusionTests: XCTestCase {
    private var fixtures: [FilesFixture] = []
    private var extraFolders: [String] = []

    override func tearDown() async throws {
        for f in fixtures { f.cleanUp() }
        fixtures = []
        for p in extraFolders { try? FileManager.default.removeItem(atPath: p) }
        extraFolders = []
    }

    private func fixture(folders: [String] = ["~/Documents"], events: FilesFixture.Events = .fake,
                         countDelay: DispatchTimeInterval = .milliseconds(0), build: (TempHome) -> Void) async -> FilesFixture {
        let home = TempHome("monocle-exclude")
        build(home)
        let f = FilesFixture(home: home, folders: folders, events: events, exclusionCountDelay: countDelay)
        fixtures.append(f)
        await f.start()
        return f
    }

    private func exclude(_ f: FilesFixture, _ folders: [String]) async {
        f.store.update { $0.exclusions.excludedFolders = folders }
        await f.provider.settle()
        await f.provider.countsSettled()
        await f.provider.lifecycleSettled()
    }

    private func keys(_ f: FilesFixture, _ text: String) -> [String] { f.rows(text).map(\.item.id.key).sorted() }

    // MARK: Mapping onto the kit

    func testPlanEscapesGlobCharactersAndAnchorsAtTheRoot() {
        var settings = Settings()
        settings.indexedFolders = ["~/Documents", "/Volumes/Work", "~/Documents/Inner"]
        settings.exclusions.excludedFolders = ["~/Documents/a*b [old]?/x\\y", "~/Documents/Inner/Drafts", "/Elsewhere", "/Volumes"]
        let plan = FolderExclusions.plan(for: settings, home: "/Users/fixture") { $0 }
        XCTAssertEqual(plan.excludedRoots, [1], "/Volumes contains /Volumes/Work: exclusion beats inclusion")
        XCTAssertEqual(plan.patterns[0], ["/a\\*b \\[old]\\?/x\\\\y", "/Inner/Drafts"])
        XCTAssertEqual(plan.patterns[2], ["/Drafts"], "a nested root gets its own pattern")
        XCTAssertNil(plan.patterns[1])
        XCTAssertEqual(plan.exclusions.map(\.isOutside), [false, false, true, false])
        XCTAssertEqual(plan.exclusions[3].containsRoots, ["/Volumes/Work"])
        let config = FilesRules.configuration(for: settings, home: "/Users/fixture", plan: plan)
        XCTAssertEqual(config.roots.map(\.path), ["/Users/fixture/Documents", "/Users/fixture/Documents/Inner"])
        // The escaped pattern matches exactly the folder's own path and nothing like it.
        let glob = GlobPattern(plan.patterns[0]![0])
        func matches(_ s: String) -> Bool { Array(s.utf8).withUnsafeBufferPointer { glob.matches($0) } }
        XCTAssertTrue(matches("a*b [old]?/x\\y"))
        XCTAssertFalse(matches("aXXb [old]?/x\\y"))
        XCTAssertFalse(matches("a*b o?/x\\y"))
    }

    func testNoExclusionsLeavesTheConfigurationAsItWas() {
        var settings = Settings()
        settings.indexedFolders = ["~/Documents"]
        let config = FilesRules.configuration(for: settings, home: "/Users/fixture")
        XCTAssertEqual(config.roots, [RootConfiguration(path: "/Users/fixture/Documents")])
    }

    // MARK: The index

    func testExcludingAnIndexedFolderTakesItOutAtOnceAndKeepsItOut() async throws {
        let f = await fixture { home in
            home.file("Documents/keep-report.txt")
            home.file("Documents/Old Projects/old-report.txt")
            home.file("Documents/Old Projects/2019/deep-report.txt")
        }
        let docs = f.home.canonical + "/Documents"
        XCTAssertEqual(f.titles("report").sorted(), ["deep-report.txt", "keep-report.txt", "old-report.txt"])
        let keptID = f.provider.item(for: ItemID(provider: "files", key: docs + "/keep-report.txt"))?.id

        await exclude(f, ["~/Documents/Old Projects"])
        XCTAssertEqual(f.titles("report"), ["keep-report.txt"], "the folder and everything beneath it leave at once")
        XCTAssertEqual(f.titles("old projects"), [])
        XCTAssertEqual(f.provider.item(for: ItemID(provider: "files", key: docs + "/keep-report.txt"))?.id, keptID)
        XCTAssertEqual(f.provider.excludedFolders,
                       [ExcludedFolderStatus(path: "~/Documents/Old Projects", hiddenCount: 4)],
                       "the folder, its file, its subfolder and the file in that")

        // Events inside it are ignored.
        let late = f.home.file("Documents/Old Projects/late-report.txt")
        await f.send([(late, [.itemCreated, .itemIsFile])])
        XCTAssertEqual(f.titles("report"), ["keep-report.txt"])

        // Relaunch: still out, and the settings file says so.
        await f.relaunch()
        XCTAssertEqual(f.titles("report"), ["keep-report.txt"])
        XCTAssertEqual(f.provider.excludedFolders.first?.hiddenCount, 4, "the count is kept next to the snapshot")
        let reread = SettingsStore(storage: f.storage)
        XCTAssertEqual(reread.settings.exclusions.excludedFolders, ["~/Documents/Old Projects"])

        // Removed from the list: everything comes back, including what arrived meanwhile.
        await exclude(f, [])
        XCTAssertEqual(f.titles("report").sorted(), ["deep-report.txt", "keep-report.txt", "late-report.txt", "old-report.txt"])
        XCTAssertEqual(f.provider.excludedFolders, [])
    }

    func testNestedExclusionsAndTheResolvedSpelling() async throws {
        let f = await fixture { home in
            home.file("Documents/A/a-note.txt")
            home.file("Documents/A/B/b-note.txt")
            home.file("Documents/C/c-note.txt")
        }
        // The inner one written as the index spells it (/private/var/...), the outer through "~".
        let inner = f.home.canonical + "/Documents/A/B"
        await exclude(f, ["~/Documents/A", inner])
        XCTAssertEqual(f.titles("note"), ["c-note.txt"])
        XCTAssertEqual(f.provider.excludedFolders.map(\.hiddenCount), [4, 2])

        // Only the inner one left: A comes back without B.
        await exclude(f, [inner])
        XCTAssertEqual(f.titles("note").sorted(), ["a-note.txt", "c-note.txt"])
        XCTAssertEqual(f.titles("b-note"), [])
    }

    func testExcludingAnIndexedFolderItselfOrOneAroundIt() async throws {
        let f = await fixture(folders: ["~/Documents", "~/Desktop"]) { home in
            home.file("Documents/doc-item.txt")
            home.file("Desktop/desk-item.txt")
            home.file("Desktop/Sub/desk-sub-item.txt")
        }
        XCTAssertEqual(f.titles("item").count, 3)

        await exclude(f, ["~/Desktop"])
        XCTAssertEqual(f.titles("item"), ["doc-item.txt"])
        let states = f.provider.indexFolders
        XCTAssertEqual(states.map(\.path), ["~/Documents", "~/Desktop"])
        XCTAssertEqual(states[1].problem, FilesText.excluded)
        XCTAssertFalse(states[1].isScanning)
        XCTAssertNil(states[0].problem)
        XCTAssertEqual(f.provider.excludedFolders, [ExcludedFolderStatus(path: "~/Desktop", hiddenCount: 4)])

        // The home folder around both: everything goes. Its count is what it took out when it took
        // effect, from the index: Documents (2); Desktop had already left with its own exclusion.
        await exclude(f, ["~/Desktop", "~"])
        XCTAssertEqual(f.titles("item"), [])
        XCTAssertEqual(f.provider.indexFolders.map(\.problem), [FilesText.excluded, FilesText.excluded])
        XCTAssertEqual(f.provider.indexFolders.map(\.isExcluded), [true, true])
        XCTAssertEqual(f.provider.excludedFolders, [ExcludedFolderStatus(path: "~/Desktop", hiddenCount: 4),
                                                    ExcludedFolderStatus(path: "~", hiddenCount: 2)])

        // Both at once from nothing: the indexed folders it holds, each counted once.
        await exclude(f, [])
        XCTAssertEqual(f.titles("item").count, 3)
        await exclude(f, ["~"])
        XCTAssertEqual(f.provider.excludedFolders, [ExcludedFolderStatus(path: "~", hiddenCount: 6)])

        await exclude(f, [])
        XCTAssertEqual(f.titles("item").count, 3)
        XCTAssertEqual(f.provider.indexFolders.map(\.problem), [nil, nil])
    }

    func testAFolderOutsideEveryIndexedFolderIsKeptAndMarked() async throws {
        let f = await fixture { home in
            home.file("Documents/inside.txt")
            home.file("Elsewhere/outside.txt")
        }
        await exclude(f, ["~/Elsewhere", "~/Documents/Not There Yet"])
        XCTAssertEqual(f.titles("inside"), ["inside.txt"])
        XCTAssertEqual(f.provider.excludedFolders, [
            ExcludedFolderStatus(path: "~/Elsewhere", isOutsideIndexedFolders: true),
            ExcludedFolderStatus(path: "~/Documents/Not There Yet"),
        ], "the index held nothing there, so nothing is counted (and the disk is not asked)")
        XCTAssertEqual(f.store.settings.exclusions.excludedFolders, ["~/Elsewhere", "~/Documents/Not There Yet"], "both kept")

        // Adding the home folder as an indexed folder: the outside one now takes effect.
        f.store.update { $0.indexedFolders.append("~") }
        await f.provider.settle()
        XCTAssertEqual(f.titles("outside"), [])
        XCTAssertEqual(f.provider.excludedFolders.first, ExcludedFolderStatus(path: "~/Elsewhere"),
                       "never in the index, so never counted: nothing in it is read")

        // A folder created later inside an excluded path never shows.
        let created = f.home.file("Documents/Not There Yet/new-file.txt")
        await f.send([(f.home.canonical + "/Documents/Not There Yet", [.itemCreated, .itemIsDir]), (created, [.itemCreated, .itemIsFile])])
        XCTAssertEqual(f.titles("new-file"), [])
    }

    // MARK: Unicode form and case (the kit's globs compare bytes)

    /// Makes a folder whose name has exactly these bytes, as Finder would (decomposed).
    private func mkdirBytes(_ path: String) {
        XCTAssertEqual(mkdir(path, 0o755), 0, String(cString: strerror(errno)))
        extraFolders.append(path)
    }

    func testAPrecomposedSettingsPathExcludesADecomposedFolder() async throws {
        let nfd = "Cafe\u{301}", nfc = "Caf\u{E9}"
        XCTAssertNotEqual(Array(nfd.utf8), Array(nfc.utf8))
        let f = await fixture { home in home.file("Documents/keep-note.txt") }
        let docs = f.home.canonical + "/Documents"
        mkdirBytes(docs + "/" + nfd)
        FileManager.default.createFile(atPath: docs + "/" + nfd + "/menu-note.txt", contents: Data("x".utf8))
        f.provider.reindex()
        await f.provider.settle()
        XCTAssertEqual(f.titles("menu-note"), ["menu-note.txt"])

        await exclude(f, ["~/Documents/" + nfc])
        XCTAssertEqual(Array(f.store.settings.exclusions.excludedFolders[0].utf8), Array(("~/Documents/" + nfc).utf8),
                       "written as typed")
        XCTAssertEqual(f.titles("menu-note"), [], "the folder on disk is decomposed; the exclusion still applies")
        XCTAssertEqual(f.titles("note"), ["keep-note.txt"])
        XCTAssertEqual(f.provider.excludedFolders.first?.hiddenCount, 2)
    }

    func testAFolderNameThatDiffersInNonASCIICaseIsExcluded() async throws {
        let f = await fixture { home in
            home.file("Documents/\u{C9}coles/ecole-note.txt")
            home.file("Documents/keep-note.txt")
        }
        await exclude(f, ["~/Documents/\u{E9}COLES"])
        XCTAssertEqual(f.titles("ecole-note"), [], "matched as the disk spells it, É and all")
        XCTAssertEqual(f.titles("note"), ["keep-note.txt"])
        XCTAssertEqual(f.provider.excludedFolders.first?.hiddenCount, 2)
    }

    func testAPathThatDoesNotExistYetGetsBothUnicodeForms() {
        var settings = Settings()
        settings.indexedFolders = ["~/Documents"]
        settings.exclusions.excludedFolders = ["~/Documents/Caf\u{E9}"]
        let plan = FolderExclusions.plan(for: settings, home: "/Users/fixture") { $0 }
        XCTAssertEqual(plan.patterns[0]?.map { Array($0.utf8) }, [Array("/Caf\u{E9}".utf8), Array("/Cafe\u{301}".utf8)])
    }

    // MARK: Counts made off the main thread

    func testTheCountIsMadeAfterTheWaitFromTheListAsItWasAndAnnounced() async throws {
        let f = await fixture(countDelay: .never) { home in
            home.file("Documents/keep.txt")
            home.file("Documents/Old/a.txt")
            home.file("Documents/Old/Sub/b.txt")
        }
        var announced = 0
        f.provider.onChange = { announced += 1 }
        f.store.update { $0.exclusions.excludedFolders = ["~/Documents/Old"] }
        XCTAssertEqual(f.provider.excludedFolders, [ExcludedFolderStatus(path: "~/Documents/Old", isCounting: true)],
                       "nothing is walked while the settings change: the page shows a placeholder")
        // The kit's removals reach the catalogue before the wait is over.
        await f.provider.settle()
        XCTAssertEqual(f.titles("b.txt"), [])
        XCTAssertTrue(f.provider.excludedFolders[0].isCounting)
        let before = announced
        f.provider.startCounts()
        await f.provider.countsSettled()
        XCTAssertEqual(f.provider.excludedFolders, [ExcludedFolderStatus(path: "~/Documents/Old", hiddenCount: 4)],
                       "counted in the links frozen before the entries left")
        XCTAssertEqual(announced, before + 1, "the result is announced once")
        XCTAssertEqual(f.provider.countPasses, 1)
    }

    func testAQuitDuringTheWaitStillKeepsTheCount() async throws {
        let f = await fixture(countDelay: .never) { home in
            home.file("Documents/Old/a.txt")
            home.file("Documents/Old/Sub/b.txt")
        }
        f.store.update { $0.exclusions.excludedFolders = ["~/Documents/Old"] }
        await f.provider.settle()
        XCTAssertTrue(f.provider.excludedFolders[0].isCounting)
        f.quit()
        await f.launch()
        XCTAssertEqual(f.provider.excludedFolders, [ExcludedFolderStatus(path: "~/Documents/Old", hiddenCount: 4)],
                       "finished at quit: after the relaunch the index holds nothing there to count")
    }

    func testABurstOfExclusionsIsCountedInOnePass() async throws {
        let f = await fixture(countDelay: .milliseconds(200)) { home in
            home.file("Documents/A/a.txt")
            home.file("Documents/B/b.txt")
            home.file("Documents/C/c.txt")
        }
        f.store.update { $0.exclusions.excludedFolders = ["~/Documents/A"] }
        f.store.update { $0.exclusions.excludedFolders.append("~/Documents/B") }
        f.store.update { $0.exclusions.excludedFolders.append("~/Documents/C") }
        await f.provider.settle()
        await f.provider.countsSettled()
        XCTAssertEqual(f.provider.excludedFolders.map(\.hiddenCount), [2, 2, 2])
        XCTAssertEqual(f.provider.countPasses, 1, "each change restarted the wait")
    }

    func testAnExclusionRemovedWhileItIsCountedLeavesNoCount() async throws {
        let f = await fixture(countDelay: .milliseconds(100)) { home in
            home.file("Documents/Old/a.txt")
            home.file("Documents/Other/b.txt")
        }
        f.store.update { $0.exclusions.excludedFolders = ["~/Documents/Old", "~/Documents/Other"] }
        f.store.update { $0.exclusions.excludedFolders = ["~/Documents/Other"] }
        await f.provider.settle()
        await f.provider.countsSettled()
        XCTAssertEqual(f.provider.excludedFolders, [ExcludedFolderStatus(path: "~/Documents/Other", hiddenCount: 2)])
        await f.provider.lifecycleSettled()
        let saved = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: f.provider.snapshotDirectory
            .appendingPathComponent(FilesProvider.hiddenCountsFileName)))
        XCTAssertEqual(saved, ["~/Documents/Other": 2], "a late result does not bring the removed one back")
    }

    /// The result of a pass already walking is dropped for an exclusion removed meanwhile.
    /// "Other" shares the pass, so once it is counted the whole result has come back.
    func testAResultInFlightIsDroppedForAnExclusionRemovedMeanwhile() async throws {
        let f = await fixture(countDelay: .never) { home in
            home.file("Documents/Old/a.txt")
            home.file("Documents/Other/b.txt")
        }
        f.store.update { $0.exclusions.excludedFolders = ["~/Documents/Old", "~/Documents/Other"] }
        await f.provider.settle()
        f.provider.startCounts()
        f.store.update { $0.exclusions.excludedFolders = ["~/Documents/Other"] }
        await f.provider.countsSettled()
        XCTAssertEqual(f.provider.excludedFolders, [ExcludedFolderStatus(path: "~/Documents/Other", hiddenCount: 2)])
        XCTAssertEqual(f.provider.countPasses, 1)
        await f.provider.lifecycleSettled()
        let saved = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: f.provider.snapshotDirectory
            .appendingPathComponent(FilesProvider.hiddenCountsFileName)))
        XCTAssertEqual(saved, ["~/Documents/Other": 2])
    }

    /// Removed and added again while its first count is walking: that count belongs to the
    /// old exclusion and is not taken. The folder has already left the index, so the new one
    /// has nothing to count and shows no number rather than a stale one.
    func testAResultInFlightIsNotTakenByTheSameFolderExcludedAgain() async throws {
        let f = await fixture(countDelay: .never) { home in
            home.file("Documents/Old/a.txt")
            home.file("Documents/Other/b.txt")
        }
        f.store.update { $0.exclusions.excludedFolders = ["~/Documents/Old", "~/Documents/Other"] }
        await f.provider.settle()
        f.provider.startCounts()
        f.store.update { $0.exclusions.excludedFolders = ["~/Documents/Other"] }
        f.store.update { $0.exclusions.excludedFolders = ["~/Documents/Other", "~/Documents/Old"] }
        await f.provider.countsSettled()
        XCTAssertEqual(f.provider.excludedFolders, [
            ExcludedFolderStatus(path: "~/Documents/Other", hiddenCount: 2),
            ExcludedFolderStatus(path: "~/Documents/Old"),
        ])
    }

    func testSwitchingFileSearchOffDropsACountInProgress() async throws {
        let f = await fixture(countDelay: .milliseconds(50)) { home in home.file("Documents/Old/a.txt") }
        f.store.update { $0.exclusions.excludedFolders = ["~/Documents/Old"] }
        f.provider.setEnabled(false)
        try await Task.sleep(nanoseconds: 150_000_000)
        await f.provider.countsSettled()
        XCTAssertEqual(f.provider.excludedFolders, [])
        XCTAssertEqual(f.provider.countPasses, 0, "nothing is walked once the index is gone")
    }

    // MARK: Nothing inside an excluded folder is read

    func testNothingInsideAnExcludedFolderIsReadNotEvenToCountIt() async throws {
        let f = await fixture(folders: ["~/Documents", "~/Desktop"]) { home in
            home.file("Documents/Old/old-a.txt")
            home.file("Documents/keep-a.txt")
            home.file("Desktop/desk-a.txt")
        }
        let old = f.home.canonical + "/Documents/Old", desk = f.home.canonical + "/Desktop"
        await exclude(f, ["~/Documents/Old", "~/Desktop"])
        XCTAssertEqual(f.provider.excludedFolders.map(\.hiddenCount), [2, 2])
        // Unreadable from now on: any read of them would show as a problem or a different count.
        f.home.file("Documents/Old/later.txt")
        f.home.file("Desktop/later-desk.txt")
        XCTAssertEqual(chmod(old, 0), 0)
        XCTAssertEqual(chmod(desk, 0), 0)
        defer { chmod(old, 0o755); chmod(desk, 0o755) }

        f.provider.reindex()
        await f.provider.settle()
        await f.provider.lifecycleSettled()
        func check(_ when: String) {
            XCTAssertEqual(f.provider.excludedFolders, [ExcludedFolderStatus(path: "~/Documents/Old", hiddenCount: 2),
                                                        ExcludedFolderStatus(path: "~/Desktop", hiddenCount: 2)], when)
            XCTAssertEqual(f.provider.indexFolders.map(\.problem), [nil, FilesText.excluded], when)
            XCTAssertEqual(f.provider.indexFolders.map(\.accessDenied), [false, false], when)
            XCTAssertEqual(f.titles("a.txt"), ["keep-a.txt"], when)
            XCTAssertEqual(f.titles("later"), [], when)
        }
        check("after Rescan Now")
        await f.relaunch()
        await f.provider.lifecycleSettled()
        check("after a relaunch")
    }

    func testCountsAreNotMadeWhileFileSearchIsOff() async throws {
        let f = await fixture { home in home.file("Documents/Old/x.txt") }
        await exclude(f, ["~/Documents/Old"])
        XCTAssertEqual(f.provider.excludedFolders.count, 1)
        f.provider.setEnabled(false)
        await f.provider.lifecycleSettled()
        XCTAssertEqual(f.provider.excludedFolders, [], "nothing is known, or read, while it is off")
    }

    /// FSEvents itself: a file moved into an excluded folder leaves, one moved out comes back.
    func testRenamesIntoAndOutOfAnExcludedFolderWithRealEvents() async throws {
        let f = await fixture(events: .real) { home in
            home.file("Documents/moving-in.txt")
            home.file("Documents/Hidden/moving-out.txt")
            home.file("Documents/Hidden/staying.txt")
        }
        await exclude(f, ["~/Documents/Hidden"])
        XCTAssertEqual(f.titles("moving"), ["moving-in.txt"])
        let docs = f.home.canonical + "/Documents"

        try FileManager.default.moveItem(atPath: docs + "/moving-in.txt", toPath: docs + "/Hidden/moving-in.txt")
        let movedIn = await f.eventually { f.titles("moving-in").isEmpty }
        XCTAssertTrue(movedIn, "a file moved into the excluded folder leaves the results")

        try FileManager.default.moveItem(atPath: docs + "/Hidden/moving-out.txt", toPath: docs + "/moving-out.txt")
        let movedOut = await f.eventually { self.keys(f, "moving-out") == [docs + "/moving-out.txt"] }
        XCTAssertTrue(movedOut, "a file moved out of it comes back")

        // A folder renamed to the excluded name takes its contents out; renamed away, back in.
        f.home.file("Documents/Incoming/incoming-file.txt")
        let arrived = await f.eventually { f.titles("incoming-file") == ["incoming-file.txt"] }
        XCTAssertTrue(arrived)
        try FileManager.default.removeItem(atPath: docs + "/Hidden")
        let hiddenGone = await f.eventually { f.titles("staying").isEmpty }
        XCTAssertTrue(hiddenGone)
        try FileManager.default.moveItem(atPath: docs + "/Incoming", toPath: docs + "/Hidden")
        let renamedIn = await f.eventually { f.titles("incoming-file").isEmpty }
        XCTAssertTrue(renamedIn, "a folder renamed into the excluded path leaves with what it holds")
        try FileManager.default.moveItem(atPath: docs + "/Hidden", toPath: docs + "/Outgoing")
        let renamedOut = await f.eventually { self.keys(f, "incoming-file") == [docs + "/Outgoing/incoming-file.txt"] }
        XCTAssertTrue(renamedOut, "renamed away from the excluded path, it is found again")
        XCTAssertEqual(f.titles("staying"), [])
    }

    // MARK: Tab: Exclude from Index…

    private func folderItem(_ path: String) -> Item {
        Item(id: ItemID(provider: "files", key: path), kind: .folder, title: (path as NSString).lastPathComponent,
             payload: .file(URL(fileURLWithPath: path, isDirectory: true)))
    }

    func testExcludeFromIndexAsksNamesTheFolderAndSaysHowToUndo() async throws {
        let f = await fixture { home in
            home.file("Documents/Taxes/2019/return.pdf")
            home.file("Elsewhere/x.txt")
        }
        let docs = f.home.canonical + "/Documents"
        let provider = ExcludeFolderActions(provider: f.provider)
        let host = RecordingActionHost()
        let row = try XCTUnwrap(f.rows("2019").first?.item)
        XCTAssertEqual(row.kind, .folder)

        let actions = provider.actions(for: ActionContext(item: row, query: "2019", host: host))
        let action = try XCTUnwrap(actions.first)
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(action.title, "Exclude from Index…")
        XCTAssertTrue(action.needsConfirmation)
        XCTAssertFalse(action.losesData)
        XCTAssertFalse(action.isDefault)
        XCTAssertFalse(action.countsAsPick)
        XCTAssertEqual(action.confirmationMessage, "Exclude “2019” from the index?")
        XCTAssertTrue(action.confirmationDetail?.hasPrefix("“2019” in ~/Documents/Taxes and everything in it") == true,
                      "the parent tells apart folders with the same name")
        XCTAssertTrue(action.confirmationDetail?.contains("Nothing on disk changes") == true)
        XCTAssertTrue(action.confirmationDetail?.contains("remove it from Excluded Folders in Index & Keywords > Folders") == true)
        XCTAssertEqual(action.confirmationButton, "Exclude")

        XCTAssertEqual(action.perform(ActionContext(item: row, query: "2019", host: host)), .dismiss)
        XCTAssertEqual(f.store.settings.exclusions.excludedFolders, ["~/Documents/Taxes/2019"], "written with ~, as the folders are")
        await f.provider.settle()
        XCTAssertEqual(f.titles("return"), [])

        // Not offered again for it or what is inside it, nor outside the index, nor for files.
        func offered(_ path: String, kind: ItemKind = .folder) -> Bool {
            var item = folderItem(path)
            item.kind = kind
            return !provider.actions(for: ActionContext(item: item, query: "", host: host)).isEmpty
        }
        XCTAssertFalse(offered(docs + "/Taxes/2019"))
        XCTAssertFalse(offered(docs + "/Taxes/2019/Inner"))
        XCTAssertFalse(offered(f.home.canonical + "/Elsewhere"))
        XCTAssertFalse(offered(docs + "/Taxes", kind: .file))
        XCTAssertTrue(offered(docs + "/Taxes"))
        XCTAssertTrue(offered(docs), "an indexed folder itself can be excluded")

        // Off: nothing offered.
        f.provider.setEnabled(false)
        XCTAssertFalse(offered(docs + "/Taxes"))
    }

    func testTheModuleRegistersTheActionForFoldersAndPublishesTheSource() throws {
        let storage = TemporaryStorage.make("monocle-files-exclude-module")
        defer { TemporaryStorage.remove(storage) }
        let store = SettingsStore(storage: storage)
        let registrar = ModuleRegistrar(storage: storage, settings: store, clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        let provider = FilesModule.install(in: registrar, environment: RecordingFactory().environment(home: "/Fixtures/Home"))
        XCTAssertTrue(registrar.service(ExcludedFolderSource.self) === provider)
        let item = folderItem("/Fixtures/Home/Documents/Sub")
        let listed = registrar.actions.actions(for: ActionContext(item: item, query: "", host: RecordingActionHost()))
        XCTAssertFalse(listed.contains { $0.id == ExcludeFolderActions.actionID }, "file search is off: not offered")
        registrar.stopAll()
    }
}
