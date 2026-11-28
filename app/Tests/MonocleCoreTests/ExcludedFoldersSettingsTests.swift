import XCTest
import MonocleCore
import MonocleTestSupport

/// `Settings.exclusions.excludedFolders` (SPEC 22): tolerant decoding, unknown keys kept,
/// written only once there is one, and a save and reload that gives the same list back.
@MainActor
final class ExcludedFoldersSettingsTests: XCTestCase {
    private func decode(_ json: String) throws -> Settings {
        try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
    }

    private func object(_ settings: Settings) throws -> [String: Any] {
        let data = try JSONEncoder().encode(settings)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testDefaultsHaveNoneAndDoNotWriteTheKey() throws {
        let settings = Settings()
        XCTAssertEqual(settings.exclusions.excludedFolders, [])
        let exclusions = try XCTUnwrap(try object(settings)["exclusions"] as? [String: Any])
        XCTAssertNil(exclusions["excludedFolders"], "a file that never had one is not rewritten with an empty list")
    }

    func testBadEntriesAreDroppedOneByOneAndTheRestKept() throws {
        let s = try decode("""
        {"exclusions": {"excludedFolders": ["~/Documents/Old/", 42, "", "  ", "~/Documents/Old", "/Volumes/Archive", null, "~"],
                        "hiddenFiles": false}}
        """)
        XCTAssertEqual(s.exclusions.excludedFolders, ["~/Documents/Old", "/Volumes/Archive", "~"],
                       "trailing slash trimmed, duplicates and non-strings dropped")
        XCTAssertFalse(s.exclusions.hiddenFiles, "the other rules still read")
        XCTAssertEqual(s.exclusions.expandedExcludedFolders(home: "/Users/fixture"),
                       ["/Users/fixture/Documents/Old", "/Volumes/Archive", "/Users/fixture"])
    }

    func testAListOfTheWrongTypeGivesNoneAndTheRestOfTheFileReads() throws {
        let s = try decode(#"{"exclusions": {"excludedFolders": "~/Documents"}, "visibleRowCount": 7}"#)
        XCTAssertEqual(s.exclusions.excludedFolders, [])
        XCTAssertEqual(s.visibleRowCount, 7)
        XCTAssertEqual(s.exclusions.folderNames, ExclusionRules().folderNames)
    }

    func testUnknownKeysInsideExclusionsAreWrittenBack() throws {
        let s = try decode(#"{"exclusions": {"excludedFolders": ["~/A"], "laterOption": {"x": [1, 2]}}}"#)
        let exclusions = try XCTUnwrap(try object(s)["exclusions"] as? [String: Any])
        XCTAssertEqual(exclusions["excludedFolders"] as? [String], ["~/A"])
        XCTAssertEqual((exclusions["laterOption"] as? [String: Any])?["x"] as? [Int], [1, 2])
    }

    func testSaveAndReloadRoundTrip() throws {
        let storage = TemporaryStorage.make("monocle-excluded-folders")
        defer { TemporaryStorage.remove(storage) }
        let store = SettingsStore(storage: storage)
        XCTAssertTrue(store.update { $0.exclusions.excludedFolders = ["~/Documents/Old Projects", "/Volumes/Big [2019]"] })
        let reread = SettingsStore(storage: storage)
        XCTAssertEqual(reread.settings.exclusions.excludedFolders, ["~/Documents/Old Projects", "/Volumes/Big [2019]"])
        XCTAssertEqual(reread.settings, store.settings)
        XCTAssertEqual(reread.settings.problems, [])
        // Taken off again: the key goes with the last one.
        store.update { $0.exclusions.excludedFolders = [] }
        let text = try String(contentsOf: storage.settingsFile, encoding: .utf8)
        XCTAssertFalse(text.contains("excludedFolders"))
    }
}
