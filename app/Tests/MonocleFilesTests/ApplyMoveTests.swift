import XCTest
import FileIndexKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleFiles

/// The index's side of Move to… (SPEC 24): the folders it offers, and the catalogue following a
/// move at once, before any file-system event (the fake event source sends none here).
@MainActor
final class ApplyMoveTests: XCTestCase {
    private var fixtures: [FilesFixture] = []

    override func tearDown() async throws {
        for f in fixtures { f.cleanUp() }
        fixtures = []
    }

    private func fixture(build: (TempHome) -> Void) async -> FilesFixture {
        let home = TempHome()
        build(home)
        let f = FilesFixture(home: home, folders: ["~/Documents"], events: .fake)
        fixtures.append(f)
        await f.start()
        return f
    }

    func testAMovedFileIsFoundAtItsNewPlaceWithoutWaitingForEvents() async throws {
        let f = await fixture { home in
            home.file("Documents/Desk/report-march.txt")
            home.folder("Documents/Invoices")
        }
        let docs = f.home.canonical + "/Documents"
        let from = URL(fileURLWithPath: docs + "/Desk/report-march.txt")
        let to = URL(fileURLWithPath: docs + "/Invoices/report-march.txt")
        try FileManager.default.moveItem(at: from, to: to)
        let before = f.host.indexChanges.count
        f.provider.applyMove(from: from, to: to)
        XCTAssertEqual(f.rows("report").map(\.item.id.key), [to.path])
        XCTAssertEqual(f.rows("report").map(\.item.subtitle), ["Invoices"])
        XCTAssertEqual(f.host.indexChanges.count, before + 1, "the panel is told to ask again")

        // Keep Both's new name is matched too; undo moves it back.
        let renamed = URL(fileURLWithPath: docs + "/Desk/report-march 2.txt")
        try FileManager.default.moveItem(at: to, to: renamed)
        f.provider.applyMove(from: to, to: renamed)
        XCTAssertEqual(f.rows("report").map(\.item.id.key), [renamed.path])
    }

    func testAMoveOutOfTheIndexTakesTheEntryOut() async throws {
        let f = await fixture { home in home.file("Documents/Desk/memo.txt") }
        let outside = TempHome("monocle-files-outside")
        defer { outside.remove() }
        f.provider.applyMove(from: URL(fileURLWithPath: f.home.canonical + "/Documents/Desk/memo.txt"),
                             to: URL(fileURLWithPath: outside.canonical + "/memo.txt"))
        XCTAssertEqual(f.titles("memo"), [])
    }

    func testAnUnindexedSourceChangesNothing() async throws {
        let f = await fixture { home in home.file("Documents/Desk/memo.txt") }
        let before = f.host.indexChanges.count
        f.provider.applyMove(from: URL(fileURLWithPath: "/Elsewhere/memo.txt"),
                             to: URL(fileURLWithPath: f.home.canonical + "/Documents/memo.txt"))
        XCTAssertEqual(f.host.indexChanges.count, before)
        XCTAssertEqual(f.titles("memo"), ["memo.txt"])
    }

    func testFolderItemsAreTheIndexedFolders() async throws {
        let f = await fixture { home in
            home.folder("Documents/Invoices")
            home.file("Documents/Desk/memo.txt")
            home.file("Documents/Sketch.app/Contents/Info.plist")
        }
        XCTAssertEqual(Set(f.provider.folderItems().map(\.item.title)), ["Documents", "Invoices", "Desk"], "no files, no packages")
        XCTAssertTrue(f.provider.folderItems().allSatisfy { $0.item.kind == .folder && $0.item.payload.fileURL?.path == $0.path })
        // The folder a filing went to is the same row as the list's: learned as one destination.
        let invoices = URL(fileURLWithPath: f.home.canonical + "/Documents/Invoices")
        XCTAssertEqual(f.provider.folderItem(at: invoices)?.id, f.provider.folderItems().first { $0.item.title == "Invoices" }?.item.id)
        XCTAssertNil(f.provider.folderItem(at: URL(fileURLWithPath: f.home.canonical + "/Documents/Desk/memo.txt")), "a file is no folder")
        XCTAssertNil(f.provider.folderItem(at: URL(fileURLWithPath: "/Elsewhere")))
    }
}
