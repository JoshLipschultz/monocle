import XCTest
import MonocleCore
@testable import MonocleUI

/// Right and Left arrows browse folders, as in LaunchBar.
final class BrowseArrowTests: XCTestCase {
    let home = "/Users/someone"

    func up(_ t: String) -> (String, String)? { LauncherController.browseUp(from: t, home: home).map { ($0.text, $0.left) } }

    func testLeftGoesUpOneLevel() {
        XCTAssertEqual(up("~/Desktop/Plans/")?.0, "~/Desktop/")
        XCTAssertEqual(up("~/Desktop/Plans/")?.1, "Plans")
        XCTAssertEqual(up("~/Desktop/Plans/bud")?.0, "~/Desktop/", "a typed filter goes with the level")
        XCTAssertEqual(up("~/Desktop/")?.0, "~/")
        XCTAssertEqual(up("~/Desktop/")?.1, "Desktop")
        XCTAssertEqual(up("~/")?.0, "/Users/")
        XCTAssertEqual(up("~/")?.1, "someone")
        XCTAssertEqual(up("/Applications/")?.0, "/")
        XCTAssertEqual(up("/Applications/")?.1, "Applications")
        XCTAssertNil(up("/"), "nothing above the root")
        XCTAssertNil(up("desk"), "not a listing: Left moves the caret")
    }
}

@MainActor
final class FolderRowProvider: Provider {
    let id: ProviderID = "folders"
    func query(_ query: Query, into results: inout [Candidate]) {
        guard !query.text.isEmpty, "plans".hasPrefix(query.text.lowercased()) else { return }
        results.append(Candidate(item: Item(id: ItemID(provider: id, key: "p"), kind: .folder, title: "Plans",
                                            icon: .symbol("folder"), payload: .file(URL(fileURLWithPath: "/tmp/fixture/Plans"))),
                                 score: 10_000))
    }
    func item(for id: ItemID) -> Item? { nil }
}

@MainActor
final class BrowseArrowControllerTests: XCTestCase {
    func testRightOnAFolderRowListsIt() throws {
        let theme = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find("System Light"))
        let rig = Rig(theme: theme, extraProviders: [FolderRowProvider()])
        rig.controller.type("plans")
        XCTAssertTrue(rig.controller.browseIntoSelection())
        XCTAssertEqual(rig.controller.content.text, "/tmp/fixture/Plans/")
        XCTAssertTrue(rig.controller.browseUp())
        XCTAssertEqual(rig.controller.content.text, "/tmp/fixture/")
    }

    func testRightOnAnAppRowIsTheCaretsOwn() throws {
        let theme = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find("System Light"))
        let rig = Rig(theme: theme)
        rig.controller.type("sa")
        XCTAssertFalse(rig.controller.browseIntoSelection())
        XCTAssertFalse(rig.controller.browseUp())
        XCTAssertEqual(rig.controller.content.text, "sa")
    }
}
