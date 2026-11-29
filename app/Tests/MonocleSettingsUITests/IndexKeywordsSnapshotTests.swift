import AppKit
import SwiftUI
import XCTest
import MonocleCore
import MonocleUI
import MonocleTestSupport
@testable import MonocleSettingsUI

/// The three pages of the Index & Keywords window and the engine sheet, drawn into
/// build/snapshots/index-*.png in light and dark. Fakes only: no window, no open panel, no folder read.
@MainActor
final class IndexKeywordsSnapshotTests: XCTestCase {
    private var storages: [StorageRoot] = []
    override func tearDown() async throws {
        await MainActor.run { storages.forEach(TemporaryStorage.remove); storages = [] }
    }

    static let pageSize = CGSize(width: 680, height: 600)

    func foldersModel() -> FoldersPageModel {
        let (storage, store) = makeStore {
            $0.indexedFolders = ["~/Desktop", "~/Documents", "~/Downloads", "~/Projects/Client Work/2026/Archive", "/Volumes/Fixture"]
            $0.exclusions.folderNames = ["node_modules", ".git", ".build", "DerivedData"]
            $0.exclusions.patterns = ["*.log"]
        }
        storages.append(storage)
        let index = FakeIndex([
            IndexFolderStatus(path: "~/Desktop", entryCount: 412, lastScan: fixedNow.addingTimeInterval(-300)),
            IndexFolderStatus(path: "~/Documents", entryCount: 48_211, lastScan: fixedNow.addingTimeInterval(-7200)),
            IndexFolderStatus(path: "~/Downloads", entryCount: 1, isScanning: true),
            IndexFolderStatus(path: "~/Projects/Client Work/2026/Archive", entryCount: 0, accessDenied: true),
        ])
        let model = FoldersPageModel(services: FoldersPageServices(
            store: store, indexStatus: { index }, relay: IndexChangeRelay(), chooser: FakeChooser(), openURL: { _ in },
            clock: FixedClock(date: fixedNow), home: fixtureHome, locale: Locale(identifier: "en_US")))
        model.activate()
        model.selection = "~/Documents"
        return model
    }

    func testFolders() throws {
        let model = foldersModel()
        XCTAssertEqual(model.rows.count, 5)
        for dark in [false, true] {
            let image = try renderPage(FoldersPageView(model: model), size: CGSize(width: 680, height: 1_160), dark: dark)
            try writeSnapshot(image, "index-folders-\(dark ? "dark" : "light").png")
        }
        // As the window opens: the default size, scrolled to the top.
        try writeSnapshot(try renderPage(FoldersPageView(model: model), size: Self.pageSize, dark: false), "index-folders-window.png")
        model.deactivate()
    }

    func searchEnginesModel(_ source: FakeEngines?) -> SearchEnginesPageModel {
        let model = SearchEnginesPageModel(services: SearchEnginesPageServices(source: { source }, confirmer: FakeConfirmer()))
        model.selection = "google"
        return model
    }

    func testSearchEngines() throws {
        let model = searchEnginesModel(FakeEngines())
        for dark in [false, true] {
            let image = try renderPage(SearchEnginesPageView(model: model), size: CGSize(width: 680, height: 1060), dark: dark)
            try writeSnapshot(image, "index-search-engines-\(dark ? "dark" : "light").png")
        }
        // A row in the middle selected: both its separators and their trailing ends show.
        model.selection = "ebay"
        try writeSnapshot(try renderPage(SearchEnginesPageView(model: model), size: CGSize(width: 680, height: 420), dark: false),
                          "index-search-engines-middle-selected.png")
        let unavailable = searchEnginesModel(nil)
        try writeSnapshot(try renderPage(SearchEnginesPageView(model: unavailable), size: CGSize(width: 680, height: 200), dark: false),
                          "index-search-engines-unavailable.png")
    }

    func testEditSheet() throws {
        let source = FakeEngines()
        let edit = EngineEditorModel(source: source, editing: "ebay", draft: SearchEngineDraft(source.engines[2]))
        let add = EngineEditorModel(source: source, editing: nil,
                                    draft: SearchEngineDraft(name: "Kagi", keyword: "clip", urlTemplate: "https://kagi.com/search?q=",
                                                             colorHex: "#FFB319", monogram: "K"))
        add.touch(.keyword)
        add.touch(.urlTemplate)
        XCTAssertEqual(add.shownProblems.map(\.field), [.keyword, .urlTemplate])
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            try writeSnapshot(try renderPage(EngineEditorView(model: edit, commit: {}, cancel: {}),
                                             size: CGSize(width: EngineEditorView.width, height: EngineEditorView.height), dark: dark),
                              "index-engine-edit-\(suffix).png")
            try writeSnapshot(try renderPage(EngineEditorView(model: add, commit: {}, cancel: {}),
                                             size: CGSize(width: EngineEditorView.width, height: EngineEditorView.height), dark: dark),
                              "index-engine-add-problems-\(suffix).png")
        }
    }

    func testKeywords() throws {
        let (storage, store) = makeStore()
        storages.append(storage)
        let providers = keywordProviders()
        let catalog = KeywordCatalog(providers: { providers }, settings: store)
        let model = KeywordsPageModel(services: KeywordsPageServices(catalog: catalog, confirmer: FakeConfirmer()))
        let clip = try XCTUnwrap(model.entries.first { $0.defaultPrefix == "clip" })
        model.edit(clip.id, "cb")
        model.commit(clip.id)
        let quit = try XCTUnwrap(model.entries.first { $0.defaultPrefix == "quit" })
        model.setEnabled(false, for: quit.id)
        let ask = try XCTUnwrap(model.entries.first { $0.defaultPrefix == "ask" })
        model.edit(ask.id, "claude")
        XCTAssertEqual(model.problems[ask.id], "“claude” is already used by Ask Claude.")
        for dark in [false, true] {
            let image = try renderPage(KeywordsPageView(model: model), size: CGSize(width: 680, height: 880), dark: dark)
            try writeSnapshot(image, "index-keywords-\(dark ? "dark" : "light").png")
        }
    }
}
