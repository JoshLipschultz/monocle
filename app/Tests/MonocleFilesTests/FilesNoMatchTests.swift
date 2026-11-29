import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleFiles

/// The reason row file search gives for text that found nothing (SPEC 24, "helpful No Results"):
/// off, a folder macOS refused, or still indexing; nothing when the index is complete.
@MainActor
final class FilesNoMatchTests: XCTestCase {
    private var fixtures: [FilesFixture] = []

    override func tearDown() async throws {
        for f in fixtures { f.cleanUp() }
        fixtures = []
    }

    private func fixture(folders: [String] = ["~/Documents"], enabled: Bool = true, build: (TempHome) -> Void = { _ in }) async -> FilesFixture {
        let home = TempHome()
        build(home)
        let f = FilesFixture(home: home, folders: folders, enabled: enabled)
        fixtures.append(f)
        await f.start()
        return f
    }

    private func reasons(_ f: FilesFixture, _ text: String = "zzq") -> [Candidate] {
        var rows: [Candidate] = []
        f.provider.noMatchRows(for: Query(raw: text), into: &rows)
        return rows
    }

    func testFileSearchOffSaysSoAndItsRowOpensTheFoldersPage() async throws {
        let f = await fixture(enabled: false)
        let rows = reasons(f)
        XCTAssertEqual(rows.map(\.item.title), ["Files aren\u{2019}t searched"])
        XCTAssertEqual(rows.first?.item.subtitle, "Turn on in Settings\u{2026}")
        XCTAssertEqual(rows.first?.item.kind, .noMatchReason)

        var shown = 0
        let actions = NoMatchReasonActions(showFolders: { shown += 1 })
        let host = RecordingActionHost()
        let item = try XCTUnwrap(rows.first?.item)
        let action = try XCTUnwrap(actions.actions(for: ActionContext(item: item, query: "zzq", host: host)).first)
        XCTAssertTrue(action.isDefault)
        XCTAssertFalse(action.countsAsPick, "answering a reason teaches the ranker nothing")
        XCTAssertEqual(action.perform(ActionContext(item: item, query: "zzq", host: host)), .dismiss)
        XCTAssertEqual(shown, 1)
        XCTAssertTrue(host.effects.isEmpty)
    }

    func testACompleteIndexGivesNoReason() async {
        let f = await fixture { home in home.file("Documents/plan.txt") }
        XCTAssertTrue(reasons(f).isEmpty, "file search is on and indexed: nothing to explain")
    }

    func testARefusedFolderIsNamedAndItsRowOpensFilesAndFolders() async throws {
        var locked = ""
        let f = await fixture(folders: ["~/Desktop", "~/Documents"]) { home in
            home.file("Documents/open-plan.txt")
            home.folder("Desktop")
            locked = home.canonical + "/Desktop"
            chmod(locked, 0o000)
        }
        defer { chmod(locked, 0o755) }
        let rows = reasons(f)
        XCTAssertEqual(rows.map(\.item.title), ["Desktop isn\u{2019}t readable"])
        XCTAssertEqual(rows.first?.item.subtitle, "Open Privacy Settings\u{2026}")

        let host = RecordingActionHost()
        let item = try XCTUnwrap(rows.first?.item)
        let action = try XCTUnwrap(NoMatchReasonActions(showFolders: {}).actions(for: ActionContext(item: item, query: "", host: host)).first)
        XCTAssertEqual(action.perform(ActionContext(item: item, query: "", host: host)), .dismiss)
        XCTAssertEqual(host.effects, [.openURL(FilesNoMatch.filesAndFoldersURL)], "recorded, not opened")
        XCTAssertTrue(FilesNoMatch.filesAndFoldersURL.absoluteString.hasSuffix("Privacy_FilesAndFolders"))
    }

    func testStillIndexingSaysHowFarItGotAndOffersNothingToRun() throws {
        XCTAssertEqual(FilesNoMatch.indexingStep(12_400, locale: Locale(identifier: "en_US")), "12,400 files so far")
        XCTAssertEqual(FilesNoMatch.indexingStep(1, locale: Locale(identifier: "en_US")), "1 file so far")
        let item = Item(id: ItemID(provider: FilesProvider.providerID, key: FilesNoMatch.indexingKey), kind: .noMatchReason,
                        title: FilesNoMatch.indexingTitle)
        XCTAssertTrue(NoMatchReasonActions(showFolders: {}).actions(for: ActionContext(item: item, query: "", host: RecordingActionHost())).isEmpty)
    }

    func testAnotherModulesReasonGetsNoFilesAction() {
        let item = Item(id: ItemID(provider: "other", key: FilesNoMatch.offKey), kind: .noMatchReason, title: "x")
        XCTAssertTrue(NoMatchReasonActions(showFolders: {}).actions(for: ActionContext(item: item, query: "", host: RecordingActionHost())).isEmpty)
    }
}
