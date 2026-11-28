import XCTest
import FileIndexKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleFiles

/// The provider over a real `FileIndex`, on folders this file creates in the temporary directory.
@MainActor
final class FilesIndexTests: XCTestCase {
    private var fixtures: [FilesFixture] = []

    override func tearDown() async throws {
        for f in fixtures { f.cleanUp() }
        fixtures = []
    }

    private func fixture(folders: [String] = ["~/Documents"], events: FilesFixture.Events = .fake, enabled: Bool = true,
                         build: (TempHome) -> Void) async -> FilesFixture {
        let home = TempHome()
        build(home)
        let f = FilesFixture(home: home, folders: folders, events: events, enabled: enabled)
        fixtures.append(f)
        await f.start()
        return f
    }

    private func day(_ n: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(n) * 86_400 + 3_600) }

    // MARK: Rows

    func testRowsForFilesFoldersAndPackages() async throws {
        let f = await fixture { home in
            home.file("Documents/Plans/Budget 2026.txt")
            home.folder("Documents/Plans/Quarterly Review")
            home.file("Documents/Sketch.app/Contents/Info.plist")
            home.file("Documents/.hidden-budget")
            home.file("Documents/node_modules/budget-lib/index.js")
        }
        let file = try XCTUnwrap(f.rows("budget").first)
        XCTAssertEqual(f.titles("budget"), ["Budget 2026.txt"], "hidden files and node_modules are left out")
        XCTAssertEqual(file.item.kind, .file)
        XCTAssertEqual(file.item.subtitle, "Plans", "the name of the folder it is in, not its path")
        let path = f.home.canonical + "/Documents/Plans/Budget 2026.txt"
        XCTAssertEqual(file.item.id, ItemID(provider: "files", key: path))
        XCTAssertEqual(file.item.icon, .fileIcon(path: path))
        XCTAssertEqual(file.item.payload, .file(URL(fileURLWithPath: path, isDirectory: false)))

        let folder = try XCTUnwrap(f.rows("quarterly").first)
        XCTAssertEqual(folder.item.kind, .folder)
        XCTAssertEqual(folder.item.title, "Quarterly Review")
        XCTAssertEqual(folder.item.payload.fileURL?.hasDirectoryPath, true)

        let package = try XCTUnwrap(f.rows("sketch").first)
        XCTAssertEqual(package.item.kind, .file, "a package is a file to the launcher")
        XCTAssertEqual(package.item.title, "Sketch.app")
        XCTAssertEqual(f.titles("info"), [], "nothing inside a package is indexed")

        let root = try XCTUnwrap(f.rows("documents").first)
        XCTAssertEqual(root.item.title, "Documents", "the indexed folder itself can be found")
        XCTAssertEqual(root.item.subtitle, (f.home.canonical as NSString).lastPathComponent, "the home folder by its name")
        XCTAssertEqual(root.item.kind, .folder)

        XCTAssertEqual(f.titles(""), [], "an empty field shows no files")
        XCTAssertEqual(f.provider.status.itemCount, f.provider.entryCount)
        XCTAssertEqual(f.provider.status.message, "5 items")
        XCTAssertEqual(f.host.indexChanges.first, "files")
    }

    func testAppsStayAheadOfFilesAndDatesOrderEqualNames() async throws {
        let f = await fixture { home in
            home.file("Documents/2024/Report.txt", modified: self.day(19_800))
            home.file("Documents/2026/Report.txt", modified: self.day(20_500))
            home.file("Documents/2025/Report.txt", modified: self.day(20_100))
        }
        // An application with the same name, scored by the same rules: the tie goes to the application.
        let apps = FixtureProvider(id: "apps", kind: .app, config: .files, names: ["Report.txt"])
        let pipeline = QueryPipeline(providers: [f.provider, apps])
        let rows = pipeline.setQuery("report")
        XCTAssertEqual(rows.map(\.item.kind), [.app, .file, .file, .file])
        XCTAssertEqual(Set(rows.map(\.score)).count, 1, "all four match equally well")
        XCTAssertEqual(rows.dropFirst().map(\.item.subtitle), ["2026", "2025", "2024"],
                       "equal names: newest first, told apart by their folders")
        XCTAssertEqual(Set(rows.map(\.item.id)).count, 4)
        // With the application's own tuning the application simply scores higher.
        let realApps = FixtureProvider(id: "apps", kind: .app, names: ["Report.txt"])
        XCTAssertEqual(QueryPipeline(providers: [f.provider, realApps]).setQuery("rep").first?.item.kind, .app)
    }

    func testLearnedItemsComeBackByIdBeyondTheTopFifty() async throws {
        let f = await fixture { home in
            for i in 0..<80 { home.file("Documents/Batch/memo-\(String(format: "%03d", i)).txt", modified: self.day(20_000 + i)) }
        }
        let shown = f.rows("memo")
        XCTAssertEqual(shown.count, 50)
        XCTAssertEqual(shown.first?.item.title, "memo-079.txt", "equal scores: the newest survive the cut")
        let oldest = ItemID(provider: "files", key: f.home.canonical + "/Documents/Batch/memo-000.txt")
        XCTAssertFalse(shown.contains { $0.item.id == oldest })
        let item = try XCTUnwrap(f.provider.item(for: oldest))
        XCTAssertEqual(item.title, "memo-000.txt")
        let row = try XCTUnwrap(f.provider.candidate(for: oldest, query: Query(raw: "memo")))
        XCTAssertEqual(row.item, item)
        XCTAssertEqual(row.score, shown[0].score, "its real text score, not a made-up one")
        XCTAssertEqual(row.tieBreak, TieBreak.value(provider: 20_000))
        XCTAssertNil(f.provider.candidate(for: oldest, query: Query(raw: "zebra")), "it does not match that text")
        XCTAssertNil(f.provider.item(for: ItemID(provider: "files", key: f.home.canonical + "/Documents/Batch/gone.txt")))
        XCTAssertNil(f.provider.item(for: ItemID(provider: "apps", key: oldest.key)))
    }

    func testDecomposedNamesAreFoundByComposedTyping() async throws {
        let f = await fixture { home in home.file("Documents/re\u{301}sume\u{301}.txt") }
        XCTAssertEqual(f.titles("r\u{e9}sum\u{e9}").count, 1)
    }

    // MARK: Live changes

    func testAddRenameAndDeleteReachTheResults() async throws {
        let f = await fixture { home in home.file("Documents/Plans/first.txt") }
        let docs = f.home.canonical + "/Documents"
        let before = f.host.indexChanges.count
        XCTAssertEqual(f.titles("invoice"), [])

        // Added.
        let created = f.home.file("Documents/Plans/invoice-march.txt")
        await f.send([(created, [.itemCreated, .itemIsFile])])
        XCTAssertEqual(f.titles("invoice"), ["invoice-march.txt"])
        XCTAssertEqual(f.host.indexChanges.count, before + 1, "one notice for the batch")

        // Renamed: the old name is gone, the new one found, in the same folder.
        let renamed = docs + "/Plans/receipt-march.txt"
        try FileManager.default.moveItem(atPath: created, toPath: renamed)
        f.events?.send([(created, [.itemRenamed, .itemIsFile])])
        await f.send([(renamed, [.itemRenamed, .itemIsFile])])
        XCTAssertEqual(f.titles("invoice"), [])
        XCTAssertEqual(f.rows("receipt").map(\.item.id.key), [renamed])

        // A renamed folder takes its contents along.
        try FileManager.default.moveItem(atPath: docs + "/Plans", toPath: docs + "/Archive")
        await f.send([(docs + "/Plans", [.itemRenamed, .itemIsDir]), (docs + "/Archive", [.itemRenamed, .itemIsDir])])
        XCTAssertEqual(f.rows("receipt").map(\.item.subtitle), ["Archive"])
        XCTAssertEqual(f.rows("receipt").map(\.item.id.key), [docs + "/Archive/receipt-march.txt"])
        XCTAssertEqual(f.titles("plans"), [])
        XCTAssertNotNil(f.provider.item(for: ItemID(provider: "files", key: docs + "/Archive/first.txt")))
        XCTAssertNil(f.provider.item(for: ItemID(provider: "files", key: docs + "/Plans/first.txt")))

        // Deleted.
        try FileManager.default.removeItem(atPath: docs + "/Archive/receipt-march.txt")
        await f.send([(docs + "/Archive/receipt-march.txt", [.itemRemoved, .itemIsFile])])
        XCTAssertEqual(f.titles("receipt"), [])
        // A folder deleted with what it holds.
        try FileManager.default.removeItem(atPath: docs + "/Archive")
        await f.send([(docs + "/Archive", [.itemRemoved, .itemIsDir])])
        XCTAssertEqual(f.titles("first"), [])
        XCTAssertEqual(f.provider.entryCount, 1, "only the indexed folder itself is left")
    }

    func testAChangeShowsInAnOpenListWithoutMovingTheSelection() async throws {
        let f = await fixture { home in
            home.file("Documents/alpha-notes.txt", modified: self.day(20_000))
            home.file("Documents/beta-notes.txt", modified: self.day(20_001))
        }
        let pipeline = QueryPipeline(providers: [f.provider])
        f.host.onIndexChange = { [weak pipeline] id in pipeline?.refresh(changed: id) }
        XCTAssertEqual(pipeline.setQuery("notes").map(\.item.title), ["beta-notes.txt", "alpha-notes.txt"])
        let created = f.home.file("Documents/gamma-notes.txt", modified: day(20_002))
        await f.send([(created, [.itemCreated, .itemIsFile])])
        XCTAssertEqual(pipeline.results.map(\.item.title), ["beta-notes.txt", "gamma-notes.txt", "alpha-notes.txt"],
                       "the new file is folded in under the selected row")
        try FileManager.default.removeItem(atPath: f.home.canonical + "/Documents/beta-notes.txt")
        await f.send([(f.home.canonical + "/Documents/beta-notes.txt", [.itemRemoved, .itemIsFile])])
        XCTAssertEqual(pipeline.results.map(\.item.title), ["gamma-notes.txt", "alpha-notes.txt"])
    }

    /// FSEvents itself, on a temporary folder: no event is injected here.
    func testRealFileSystemEventsReachTheResults() async throws {
        let f = await fixture(events: .real) { home in home.file("Documents/standing.txt") }
        XCTAssertEqual(f.titles("standing"), ["standing.txt"])
        let docs = f.home.canonical + "/Documents"
        f.home.file("Documents/arriving-now.txt")
        let added = await f.eventually { f.titles("arriving") == ["arriving-now.txt"] }
        XCTAssertTrue(added, "a new file is found without a rescan")
        try FileManager.default.moveItem(atPath: docs + "/arriving-now.txt", toPath: docs + "/settled-now.txt")
        let renamed = await f.eventually { f.titles("arriving").isEmpty && f.titles("settled") == ["settled-now.txt"] }
        XCTAssertTrue(renamed)
        try FileManager.default.removeItem(atPath: docs + "/settled-now.txt")
        let removed = await f.eventually { f.titles("settled").isEmpty }
        XCTAssertTrue(removed)
        XCTAssertEqual(f.titles("standing"), ["standing.txt"])
    }

    // MARK: Folders, rules, status

    func testDeniedFolderIsSkippedAndReportedAndTheRestWorks() async throws {
        var locked = ""
        let f = await fixture(folders: ["~/Desktop", "~/Documents", "~/Nowhere"]) { home in
            home.file("Desktop/secret-plan.txt")
            home.file("Documents/open-plan.txt")
            locked = home.canonical + "/Desktop"
            chmod(locked, 0o000)
        }
        defer { chmod(locked, 0o755) }
        let source: any IndexStatusSource = f.provider
        XCTAssertEqual(source.indexFolders.map(\.path), ["~/Desktop", "~/Documents", "~/Nowhere"], "as written in the settings")
        XCTAssertEqual(source.indexFolders.map(\.accessDenied), [true, false, false])
        XCTAssertEqual(source.indexFolders.map(\.isScanning), [false, false, false])
        XCTAssertEqual(source.indexFolders.map(\.entryCount), [0, 1, 0])
        XCTAssertNotNil(source.indexFolders[1].lastScan)
        XCTAssertEqual(f.titles("plan"), ["open-plan.txt"], "the app keeps working with a folder denied")
        XCTAssertEqual(f.provider.status.message, "macOS denied access to 1 folder")
        XCTAssertEqual(f.provider.indexFolders.map(\.problem), [nil, nil, "Folder not found"], "a refused folder is flagged, not described")

        // Access granted later: Rescan Now picks the folder up.
        var notices = 0
        f.provider.onChange = { notices += 1 }
        chmod(locked, 0o755)
        source.rescan()
        await f.provider.settle()
        XCTAssertEqual(source.indexFolders.map(\.accessDenied), [false, false, false])
        XCTAssertEqual(source.indexFolders.map(\.entryCount), [1, 1, 0])
        XCTAssertEqual(f.titles("plan").sorted(), ["open-plan.txt", "secret-plan.txt"])
        XCTAssertGreaterThan(notices, 0, "the index window hears of it")
        XCTAssertEqual(f.provider.status.message, "4 items")
    }

    func testFoldersAndRulesFollowTheSettings() async throws {
        let f = await fixture { home in
            home.file("Documents/keep.txt")
            home.file("Documents/trace.log")
            home.file("Documents/build/output.bin")
            home.file("Pictures/holiday.jpg")
        }
        XCTAssertEqual(f.titles("holiday"), [])
        XCTAssertEqual(f.titles("output"), [], "a build folder is skipped by default")
        XCTAssertEqual(f.titles("trace"), ["trace.log"])

        f.store.update { $0.indexedFolders.append("~/Pictures") }
        await f.provider.settle()
        XCTAssertEqual(f.titles("holiday"), ["holiday.jpg"])
        XCTAssertEqual(f.provider.indexFolders.map(\.path), ["~/Documents", "~/Pictures"])
        XCTAssertEqual(f.provider.indexFolders.map(\.entryCount), [2, 1])

        f.store.update { $0.exclusions.patterns = ["*.log"] }
        await f.provider.settle()
        XCTAssertEqual(f.titles("trace"), [])
        f.store.update { $0.exclusions.folderNames.removeAll { $0 == "build" } }
        await f.provider.settle()
        XCTAssertEqual(f.titles("output"), ["output.bin"])

        f.store.update { $0.indexedFolders.removeAll { $0 == "~/Documents" } }
        await f.provider.settle()
        XCTAssertEqual(f.titles("keep"), [])
        XCTAssertEqual(f.titles("holiday"), ["holiday.jpg"])
        XCTAssertEqual(f.provider.indexFolders.map(\.path), ["~/Pictures"])
    }

    func testSwitchingOffForgetsEverythingAndOnAgainScansAfresh() async throws {
        let f = await fixture { home in home.file("Documents/ledger.txt") }
        let snapshot = f.storage.moduleDirectory("Files").appendingPathComponent("file-index.snapshot")
        XCTAssertEqual(f.titles("ledger"), ["ledger.txt"])
        f.store.update { $0.setModuleSettings("Files", FilesOptions(enabled: false)) }
        XCTAssertEqual(f.titles("ledger"), [], "at once, not when the index has finished stopping")
        XCTAssertEqual(f.provider.entryCount, 0)
        await f.provider.lifecycleSettled()
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.path), "no list of file names is kept once file search is off")
        f.store.update { $0.setModuleSettings("Files", FilesOptions(enabled: true)) }
        await f.provider.settle()
        XCTAssertEqual(f.titles("ledger"), ["ledger.txt"])
        XCTAssertEqual(f.provider.applyStats.snapshotOperations, 0)
    }

    func testStartsWithTheSwitchOffAndIndexesWhenItIsTurnedOn() async throws {
        let f = await fixture(enabled: false) { home in home.file("Documents/ledger.txt") }
        XCTAssertFalse(f.provider.isActive)
        XCTAssertEqual(f.titles("ledger"), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.storage.moduleDirectory("Files").path))
        f.store.update { $0.setModuleSettings("Files", FilesOptions(enabled: true)) }
        await f.provider.settle()
        XCTAssertEqual(f.titles("ledger"), ["ledger.txt"])
    }

    // MARK: Relaunch

    func testRelaunchLoadsTheSnapshotFromStorage() async throws {
        let f = await fixture { home in
            for i in 0..<40 { home.file("Documents/Year/statement-\(i).pdf") }
        }
        XCTAssertEqual(f.rows("statement").count, 40)
        let key = f.rows("statement")[0].item.id
        XCTAssertEqual(f.provider.applyStats.snapshotOperations, 0, "the first launch crawls")
        await f.relaunch()
        let snapshot = f.storage.moduleDirectory("Files").appendingPathComponent("file-index.snapshot")
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshot.path), "kept under the storage root's Modules/Files")
        XCTAssertEqual(f.provider.applyStats.snapshotOperations, 42, "the second launch restores every entry from the snapshot")
        XCTAssertEqual(f.rows("statement").count, 40)
        XCTAssertNotNil(f.provider.item(for: key), "ids are the same after a relaunch")
        XCTAssertEqual(f.provider.indexFolders.map(\.entryCount), [41])
    }

    // MARK: Browse Into

    func testBrowsingAnIndexedFolderListsItFromMemory() async throws {
        let f = await fixture(folders: ["~/Documents", "~/Desktop"]) { home in
            home.file("Documents/Plans/budget.txt", modified: self.day(20_000))
            home.file("Documents/Plans/Agenda.txt", modified: self.day(20_001))
            home.folder("Documents/Plans/Old")
            home.file("Documents/Plans/Old/budget-2019.txt")
            home.file("Desktop/shot.png")
        }
        let pipeline = QueryPipeline(providers: [f.provider, FixtureProvider(id: "apps", kind: .app, names: ["Budget Planner"])])
        XCTAssertEqual(BrowseQuery.text(forFolder: f.home.path + "/Documents/Plans", home: f.home.path), "~/Documents/Plans/")
        // The text Browse Into puts in the field: everything in the folder, by name; nobody else answers.
        XCTAssertEqual(pipeline.setQuery("~/Documents/Plans/").map(\.item.title), ["Agenda.txt", "budget.txt", "Old"])
        XCTAssertEqual(pipeline.results.map(\.item.kind), [.file, .file, .folder])
        XCTAssertEqual(pipeline.results.map(\.item.subtitle), Array(repeating: "Plans", count: 3))
        // Typing on filters the folder's own entries only.
        XCTAssertEqual(pipeline.setQuery("~/Documents/Plans/bud").map(\.item.title), ["budget.txt"])
        XCTAssertEqual(pipeline.setQuery("~/Documents/Plans/Old/").map(\.item.title), ["budget-2019.txt"])
        XCTAssertEqual(pipeline.setQuery("~/Documents/Plans/zzz").count, 0)
        // The home folder is not indexed and is not read: it leads to the folders that are.
        XCTAssertEqual(pipeline.setQuery("~/").map(\.item.title), ["Desktop", "Documents"])
        XCTAssertEqual(pipeline.setQuery("~/doc").map(\.item.title), ["Documents"])
        XCTAssertEqual(pipeline.setQuery("~/Music/").count, 0)
        // An absolute path, in either spelling of the temporary folder.
        XCTAssertEqual(pipeline.setQuery(f.home.canonical + "/Documents/Plans/ag").map(\.item.title), ["Agenda.txt"])
        XCTAssertEqual(pipeline.setQuery(f.home.path + "/Documents/Plans/ag").map(\.item.title), ["Agenda.txt"])
        // A learned pick is found again while browsing, and not where it is not.
        let id = ItemID(provider: "files", key: f.home.canonical + "/Documents/Plans/budget.txt")
        let browse = try XCTUnwrap(QueryRouter.strip(BrowseQuery.keywords[0], from: "~/Documents/Plans/"))
        let query = Query(raw: "~/Documents/Plans/", text: browse, keyword: BrowseQuery.keywords[0])
        XCTAssertEqual(f.provider.candidate(for: id, query: query)?.item.title, "budget.txt")
        XCTAssertNil(f.provider.candidate(for: id, query: Query(raw: "~/Desktop/", text: "Desktop/", keyword: BrowseQuery.keywords[0])))
    }
}

