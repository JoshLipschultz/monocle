import AppKit
import SwiftUI
import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleSettingsUI

/// The Folders page's Excluded Folders section (SPEC 22). Fakes only: no open panel is run and
/// no folder is read.
@MainActor
final class ExcludedFoldersPageTests: XCTestCase {
    private var storages: [StorageRoot] = []
    override func tearDown() async throws {
        await MainActor.run { storages.forEach(TemporaryStorage.remove); storages = [] }
    }

    private func rig(source: FakeIndex?, _ change: (inout MonocleCore.Settings) -> Void = { _ in }) -> (FoldersPageModel, SettingsStore, FakeChooser) {
        let (storage, store) = makeStore(change)
        storages.append(storage)
        let chooser = FakeChooser()
        let model = FoldersPageModel(services: FoldersPageServices(
            store: store, indexStatus: { source }, relay: IndexChangeRelay(), chooser: chooser, openURL: { _ in },
            clock: FixedClock(date: fixedNow), home: fixtureHome, locale: Locale(identifier: "en_US")))
        model.activate()
        return (model, store, chooser)
    }

    func testRowsSayWhatEachFolderHides() {
        let rows = FoldersPageModel.excludedRows(
            ["~/Documents/Old", "~/Elsewhere", "~/Documents/Gone", "~/Documents/Old/Inner", "~/Documents/New"],
            status: [
                ExcludedFolderStatus(path: "~/Documents/Old", hiddenCount: 1_204),
                ExcludedFolderStatus(path: "~/Elsewhere", isOutsideIndexedFolders: true),
                ExcludedFolderStatus(path: "~/Documents/Gone", hiddenCount: 0, problem: "Folder not found"),
                ExcludedFolderStatus(path: "~/Documents/Old/Inner", hiddenCount: 1),
                ExcludedFolderStatus(path: "~/Documents/New"),
            ],
            locale: Locale(identifier: "en_US"))
        XCTAssertEqual(rows.map(\.detail), ["Hides 1,204 items", "Not inside an indexed folder", "", "Hides 1 item", ""])
        XCTAssertEqual(rows.map(\.badge?.text), [nil, nil, "Not Found", nil, nil],
                       "no count known: the path alone, never a Counting that does not end")
        XCTAssertEqual(Set(rows.map(\.symbol)), [FoldersPageModel.excludedSymbol], "not the indexed folders' icon")
        XCTAssertEqual(rows[1].toolTip, FoldersPageModel.outsideToolTip)
        // File search off: listed as written, nothing claimed about them.
        let off = FoldersPageModel.excludedRows(["~/Documents/Old"], status: nil, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(off.map(\.detail), [""])
        XCTAssertNil(off[0].badge)
    }

    func testAddStartsInTheFirstIndexedFolderAndRemoveTakesItBack() {
        let source = FakeIndex([])
        let (model, store, chooser) = rig(source: source) { $0.indexedFolders = ["~/Documents", "~/Desktop"] }
        XCTAssertTrue(model.excludedRows.isEmpty)

        model.addExcludedFolders()
        XCTAssertEqual(chooser.excludeAskedIn, [URL(fileURLWithPath: "/Users/fixture/Documents", isDirectory: true)])
        XCTAssertEqual(store.settings.exclusions.excludedFolders, [], "cancelled: nothing changes")

        chooser.answer = [URL(fileURLWithPath: "/Users/fixture/Documents/Old Projects"), URL(fileURLWithPath: "/Volumes/Archive"),
                          URL(fileURLWithPath: "/Users/fixture/Documents/Old Projects/")]
        model.addExcludedFolders()
        XCTAssertEqual(store.settings.exclusions.excludedFolders, ["~/Documents/Old Projects", "/Volumes/Archive"],
                       "written with ~, each once, and a folder outside the index is kept")
        XCTAssertEqual(store.settings.indexedFolders, ["~/Documents", "~/Desktop"], "the indexed folders are not touched")
        XCTAssertEqual(model.excludedRows.map(\.title), ["~/Documents/Old Projects", "/Volumes/Archive"])
        XCTAssertEqual(model.excludedSelection, "/Volumes/Archive")
        XCTAssertNil(model.selection, "one list has the selection at a time")

        model.excludedSelection = "~/Documents/Old Projects"
        model.removeAnySelected()
        XCTAssertEqual(store.settings.exclusions.excludedFolders, ["/Volumes/Archive"])
        XCTAssertEqual(model.excludedSelection, "/Volumes/Archive", "the next row takes the selection")
        model.removeSelectedExcluded()
        XCTAssertEqual(store.settings.exclusions.excludedFolders, [])
        XCTAssertNil(model.excludedSelection)
        XCTAssertFalse(model.canRemoveExcluded)

        // Selecting a folder above clears the excluded selection, and Delete then removes the folder.
        model.selection = "~/Desktop"
        XCTAssertNil(model.excludedSelection)
        model.removeAnySelected()
        XCTAssertEqual(store.settings.indexedFolders, ["~/Documents"])
    }

    func testAnExcludedIndexedFolderShowsAQuietBadge() {
        let rows = IndexPaneModel.rows(folders: ["~/Documents"],
                                       status: [IndexFolderStatus(path: "~/Documents", entryCount: 0, problem: "Reworded", isExcluded: true)],
                                       now: fixedNow, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(rows[0].badge, ListBadge(text: "Excluded", style: .neutral), "the flag decides, not the wording")
        XCTAssertEqual(rows[0].toolTip, IndexPaneModel.excludedRootToolTip)
    }

    func testAFolderInsideAnExcludedOneIsSaidSoByItsFlag() {
        let rows = FoldersPageModel.excludedRows(["~/Code/vendor"], status: [
            ExcludedFolderStatus(path: "~/Code/vendor", problem: "Reworded", isInsideExcludedFolder: true),
        ], locale: Locale(identifier: "en_US"))
        XCTAssertEqual(rows[0].detail, "Reworded")
        XCTAssertNil(rows[0].badge, "not a warning")
    }

    func testTheSummaryDoesNotCountAnExcludedFolderAsSearched() {
        let status = [
            IndexFolderStatus(path: "~/Documents", entryCount: 100),
            IndexFolderStatus(path: "~/Desktop", entryCount: 20),
            IndexFolderStatus(path: "~/Code", entryCount: 0, problem: "Excluded", isExcluded: true),
        ]
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(IndexPaneModel.summary(folders: ["~/Documents", "~/Desktop", "~/Code"], status: status, locale: locale),
                       "120 items in 2 folders.")
        XCTAssertEqual(IndexPaneModel.summary(folders: ["~/Code"], status: status, locale: locale), "0 items in 0 folders.")
    }

    func testTheSectionFollowsTheIndex() {
        let source = FakeIndex([IndexFolderStatus(path: "~/Documents", entryCount: 10)])
        let (model, _, _) = rig(source: source) {
            $0.indexedFolders = ["~/Documents"]
            $0.exclusions.excludedFolders = ["~/Documents/Old"]
        }
        XCTAssertEqual(model.excludedRows.first?.badge?.text, "Counting…")
        source.excludedFolders = [ExcludedFolderStatus(path: "~/Documents/Old", hiddenCount: 12)]
        source.onChange?()
        XCTAssertEqual(model.excludedRows.first?.detail, "Hides 12 items")
        model.deactivate()
    }

    /// The counts follow the index while the page is open: a placeholder while one is made,
    /// the number once the index announces it, a new number on the next change, and no row
    /// once the folder is no longer excluded, whatever the index still says about it.
    func testCountsFollowTheIndexWhileThePageIsOpen() {
        let source = FakeIndex([IndexFolderStatus(path: "~/Documents", entryCount: 10)])
        let (model, store, _) = rig(source: source) { $0.indexedFolders = ["~/Documents"] }
        XCTAssertTrue(model.excludedRows.isEmpty)

        model.exclude(paths: ["/Users/fixture/Documents/Old"])
        XCTAssertEqual(model.excludedRows.map(\.badge?.text), [FoldersPageModel.countingText],
                       "the settings changed before the index said anything")
        source.excludedFolders = [ExcludedFolderStatus(path: "~/Documents/Old", isCounting: true)]
        source.onChange?()
        XCTAssertEqual(model.excludedRows.first?.badge, ListBadge(text: "Counting…", style: .progress))
        XCTAssertEqual(model.excludedRows.first?.detail, "")

        source.excludedFolders = [ExcludedFolderStatus(path: "~/Documents/Old", hiddenCount: 1_204)]
        source.onChange?()
        XCTAssertEqual(model.excludedRows.first?.detail, "Hides 1,204 items", "the count appears")
        XCTAssertNil(model.excludedRows.first?.badge)

        source.excludedFolders = [ExcludedFolderStatus(path: "~/Documents/Old", hiddenCount: 1_205)]
        source.onChange?()
        XCTAssertEqual(model.excludedRows.first?.detail, "Hides 1,205 items", "an index change updates it")

        model.excludedSelection = "~/Documents/Old"
        model.removeSelectedExcluded()
        XCTAssertEqual(store.settings.exclusions.excludedFolders, [])
        XCTAssertTrue(model.excludedRows.isEmpty, "the row goes at once")
        source.onChange?()
        XCTAssertTrue(model.excludedRows.isEmpty, "a late word from the index does not bring it back")
        model.deactivate()
        XCTAssertNil(source.onChange, "the page gives the slot back when it closes")
    }

    func testAStillCountingFolderShowsThePlaceholderNotAnOldNumber() {
        let rows = FoldersPageModel.excludedRows(["~/Documents/Old"], status: [
            ExcludedFolderStatus(path: "~/Documents/Old", hiddenCount: 7, isCounting: true),
        ], locale: Locale(identifier: "en_US"))
        XCTAssertEqual(rows[0].badge?.text, FoldersPageModel.countingText)
        XCTAssertEqual(rows[0].detail, "")
    }

    /// The page with the new section, drawn off screen in light and dark (build/snapshots).
    func testSnapshot() throws {
        let (storage, store) = makeStore {
            $0.indexedFolders = ["~/Desktop", "~/Documents", "~/Downloads", "~/Code"]
            $0.exclusions.excludedFolders = ["~/Documents/Old Projects", "~/Code/vendor-mirror", "~/Documents/Taxes/2019",
                                             "/Volumes/Archive", "~/Code"]
        }
        storages.append(storage)
        let index = FakeIndex([
            IndexFolderStatus(path: "~/Desktop", entryCount: 412, lastScan: fixedNow.addingTimeInterval(-300)),
            IndexFolderStatus(path: "~/Documents", entryCount: 48_211, lastScan: fixedNow.addingTimeInterval(-7200)),
            IndexFolderStatus(path: "~/Downloads", entryCount: 1_093, lastScan: fixedNow.addingTimeInterval(-60)),
            IndexFolderStatus(path: "~/Code", entryCount: 0, problem: "Excluded", isExcluded: true),
        ])
        index.excludedFolders = [
            ExcludedFolderStatus(path: "~/Documents/Old Projects", hiddenCount: 3_418),
            ExcludedFolderStatus(path: "~/Code/vendor-mirror", problem: "Inside an excluded folder", isInsideExcludedFolder: true),
            ExcludedFolderStatus(path: "~/Documents/Taxes/2019"),
            ExcludedFolderStatus(path: "/Volumes/Archive", isOutsideIndexedFolders: true),
            ExcludedFolderStatus(path: "~/Code", hiddenCount: 9_870),
        ]
        let model = FoldersPageModel(services: FoldersPageServices(
            store: store, indexStatus: { index }, relay: IndexChangeRelay(), chooser: FakeChooser(), openURL: { _ in },
            clock: FixedClock(date: fixedNow), home: fixtureHome, locale: Locale(identifier: "en_US")))
        model.activate()
        model.excludedSelection = "~/Documents/Old Projects"
        XCTAssertEqual(model.excludedRows.count, 5)
        XCTAssertTrue(model.summary.hasPrefix("49,716 items in 3 folders."), model.summary)
        for dark in [false, true] {
            let image = try renderPage(FoldersPageView(model: model), size: CGSize(width: 680, height: 1_240), dark: dark)
            try writeSnapshot(image, "index-folders-excluded-\(dark ? "dark" : "light").png")
        }
        model.deactivate()
    }
}
