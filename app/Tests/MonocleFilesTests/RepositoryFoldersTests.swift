import XCTest
import FileIndexKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleFiles

/// The file index's repositories for MonocleProjects (design/WAVE6.md, dev-projects): which
/// indexed folders hold a ".git", kept up to date from the change feed, and their folder rows
/// left out of search while the projects module shows them.
@MainActor
final class RepositoryFoldersTests: XCTestCase {
    private var fixtures: [FilesFixture] = []

    override func tearDown() async throws {
        for f in fixtures { f.cleanUp() }
        fixtures = []
    }

    private func fixture(_ build: (TempHome) -> Void) async -> FilesFixture {
        let home = TempHome()
        build(home)
        let f = FilesFixture(home: home, folders: ["~/Documents"])
        fixtures.append(f)
        await f.start()
        return f
    }

    func testRepositoryFoldersAreListedAndFollowTheIndex() async throws {
        let f = await fixture { home in
            home.file("Documents/monocle/.git/HEAD")
            home.file("Documents/monocle/README.md")
            home.file("Documents/notes/todo.txt")
        }
        let docs = f.home.canonical + "/Documents"
        XCTAssertEqual(f.provider.repositoryFolders, [docs + "/monocle"])
        var told = 0
        f.provider.onRepositoriesChange = { told += 1 }

        // git init notes
        _ = f.home.file("Documents/notes/.git/HEAD")
        await f.send([(docs + "/notes/.git", [.itemCreated, .itemIsDir])])
        XCTAssertEqual(f.provider.repositoryFolders, [docs + "/monocle", docs + "/notes"])
        XCTAssertEqual(told, 1)

        // A repository renamed: its path follows.
        try FileManager.default.moveItem(atPath: docs + "/monocle", toPath: docs + "/lens")
        f.events?.send([(docs + "/monocle", [.itemRenamed, .itemIsDir])])
        await f.send([(docs + "/lens", [.itemRenamed, .itemIsDir])])
        XCTAssertEqual(f.provider.repositoryFolders, [docs + "/lens", docs + "/notes"])
        XCTAssertEqual(told, 2)

        // rm -rf notes/.git
        try FileManager.default.removeItem(atPath: docs + "/notes/.git")
        await f.send([(docs + "/notes/.git", [.itemRemoved, .itemIsDir])])
        XCTAssertEqual(f.provider.repositoryFolders, [docs + "/lens"])
        XCTAssertEqual(told, 3)
    }

    func testFolderRowsOfRepositoriesAreHiddenOnlyWhileProjectsShowThem() async throws {
        let f = await fixture { home in
            home.file("Documents/monocle/.git/HEAD")
            home.file("Documents/monocle/Sources/main.swift")
            home.folder("Documents/monograms")
        }
        let docs = f.home.canonical + "/Documents"
        XCTAssertEqual(Set(f.titles("mono")), ["monograms", "monocle"], "without the projects module the folder row stays")
        f.provider.hidesRepositoryFolderRows = true
        XCTAssertEqual(f.titles("mono"), ["monograms"], "the project row stands for it")
        XCTAssertNil(f.provider.candidate(for: ItemID(provider: "files", key: docs + "/monocle"), query: Query(raw: "mono")),
                     "a learned pick of the folder does not bring it back")
        // Browsing still lists it, as a folder.
        var listing: [Candidate] = []
        f.provider.query(Query(raw: docs + "/", text: String((docs + "/").dropFirst()), keyword: BrowseQuery.keywords[1]), into: &listing)
        XCTAssertTrue(listing.map(\.item.title).contains("monocle"))
        XCTAssertEqual(f.titles("main"), ["main.swift"], "what is inside a repository is found as usual")
    }

    func testSwitchingFileSearchOffEmptiesTheList() async {
        let f = await fixture { home in home.file("Documents/r/.git/HEAD") }
        var told = 0
        f.provider.onRepositoriesChange = { told += 1 }
        f.provider.setEnabled(false)
        XCTAssertEqual(f.provider.repositoryFolders, [])
        XCTAssertEqual(told, 1)
    }

    func testCatalogueKeepsTheFlagThroughItsOperations() {
        var catalog = FileCatalog()
        catalog.apply(.add(entry: 0, parent: FileCatalog.none, name: "/r", matchName: "r", kind: FileCatalog.folderKind, days: 1))
        catalog.apply(.add(entry: 1, parent: 0, name: "a", matchName: nil, kind: FileCatalog.folderKind, days: 1, repository: true))
        catalog.apply(.add(entry: 2, parent: 0, name: "f", matchName: nil, kind: FileCatalog.fileKind, days: 1, repository: true))
        XCTAssertEqual(catalog.repositories, [1], "only a folder is a repository")
        let v0 = catalog.repositoriesVersion
        XCTAssertFalse(catalog.apply(.setRepository(entry: 1, isRepository: true)), "unchanged: nothing to report")
        XCTAssertEqual(catalog.repositoriesVersion, v0)
        XCTAssertTrue(catalog.apply(.setRepository(entry: 1, isRepository: false)))
        XCTAssertTrue(catalog.apply(.setRepository(entry: 1, isRepository: true)))
        XCTAssertGreaterThan(catalog.repositoriesVersion, v0)
        let v1 = catalog.repositoriesVersion
        catalog.apply(.rename(entry: 1, parent: 0, name: "b", matchName: nil))
        XCTAssertGreaterThan(catalog.repositoriesVersion, v1, "a renamed folder may have moved a repository")
        catalog.apply(.remove(entry: 1))
        XCTAssertEqual(catalog.repositories, [])
        catalog.apply(.add(entry: 1, parent: 0, name: "c", matchName: nil, kind: FileCatalog.folderKind, days: 1))
        XCTAssertFalse(catalog.isRepository(1), "an id used again starts with no flag")
    }
}
