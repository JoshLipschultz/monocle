import AppKit
import XCTest
import MonocleCore
import MonocleUI
import MonocleTestSupport
@testable import MonocleSettingsUI

/// The Index & Keywords window's pieces without the window: placement, the toolbar pages, the
/// presenter's wiring, the shared index listener, and each page's model over fakes.
@MainActor
final class IndexKeywordsWindowTests: XCTestCase {
    func testPlacementIsSavedAndClamped() throws {
        let storage = TemporaryStorage.make("monocle-indexwindow")
        defer { TemporaryStorage.remove(storage) }
        XCTAssertNil(IndexKeywordsPlacement.load(from: storage))
        let saved = IndexKeywordsPlacement(x: 100, y: 120, width: 720, height: 640, page: "keywords")
        XCTAssertTrue(saved.save(to: storage))
        XCTAssertEqual(IndexKeywordsPlacement.load(from: storage), saved)
        XCTAssertEqual(IndexKeywordsPlacement.load(from: storage)?.savedPage, .keywords)
        XCTAssertEqual(IndexKeywordsPlacement.file(in: storage).deletingLastPathComponent(), storage.moduleDirectory("SettingsUI"))
        XCTAssertNotEqual(IndexKeywordsPlacement.file(in: storage), WindowPlacement.file(in: storage), "Settings keeps its own place")
        try Data("{\"x\":1}".utf8).write(to: IndexKeywordsPlacement.file(in: storage))
        XCTAssertNil(IndexKeywordsPlacement.load(from: storage), "a broken file is ignored")

        let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let minimum = CGSize(width: 560, height: 440)
        XCTAssertEqual(IndexKeywordsPlacement.frame(saved: saved, minimum: minimum, visibleFrames: [screen]),
                       CGRect(x: 100, y: 120, width: 720, height: 640), "the size and the place the user gave it")
        // Smaller than the minimum (a hand edit): grown.
        let tiny = IndexKeywordsPlacement(x: 100, y: 100, width: 50, height: 50)
        XCTAssertEqual(IndexKeywordsPlacement.frame(saved: tiny, minimum: minimum, visibleFrames: [screen])?.size, minimum)
        // Hanging off the edge: moved on; larger than the screen: shrunk to it.
        let off = IndexKeywordsPlacement(x: 1200, y: -100, width: 700, height: 600)
        XCTAssertEqual(IndexKeywordsPlacement.frame(saved: off, minimum: minimum, visibleFrames: [screen]),
                       CGRect(x: 740, y: 0, width: 700, height: 600))
        let huge = IndexKeywordsPlacement(x: 0, y: 0, width: 3000, height: 2000)
        XCTAssertEqual(IndexKeywordsPlacement.frame(saved: huge, minimum: minimum, visibleFrames: [screen])?.size, screen.size)
        // On a display that is gone: centred by the caller.
        XCTAssertNil(IndexKeywordsPlacement.frame(saved: IndexKeywordsPlacement(x: 5000, y: 0, width: 700, height: 600),
                                                  minimum: minimum, visibleFrames: [screen]))
        XCTAssertNil(IndexKeywordsPlacement.frame(saved: nil, minimum: minimum, visibleFrames: [screen]))
    }

    func rig() -> (SettingsWindowPresenter, ModuleRegistrar, StorageRoot, () -> [URL]) {
        let storage = TemporaryStorage.make("monocle-indexwindow")
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage), clock: FixedClock(date: fixedNow))
        var opened: [URL] = []
        let presenter = SettingsWindowPresenter(registrar: registrar, launchAtLogin: FakeLogin(), chooser: FakeChooser(),
                                                openURL: { opened.append($0) })
        return (presenter, registrar, storage, { opened })
    }

    /// Three pages in the toolbar, in the order and with the names and symbols of SPEC 16 and
    /// DESIGN 6.3; the window itself is never made in a test.
    func testThePagesAndTheirOrder() throws {
        let (presenter, registrar, storage, _) = rig()
        defer { TemporaryStorage.remove(storage) }
        for p in keywordProviders() { registrar.add(provider: p) }
        let controller = presenter.indexKeywords
        let tabs = controller.makeTabs()
        _ = tabs.view   // loaded, as in a window, but not put in one
        XCTAssertEqual(tabs.tabStyle, .toolbar)
        XCTAssertEqual(tabs.tabViewItems.map(\.label), ["Folders", "Search Engines", "Keywords"])
        XCTAssertEqual(tabs.tabViewItems.compactMap { $0.identifier as? String }, ["folders", "searchEngines", "keywords"])
        for page in IndexKeywordsPage.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil), page.symbol)
        }
        XCTAssertEqual(tabs.selectedPage, .folders)
        var changes: [IndexKeywordsPage] = []
        tabs.onPageChange = { changes.append($0) }
        tabs.select(.keywords)
        XCTAssertEqual(tabs.selectedPage, .keywords)
        XCTAssertEqual(changes, [.keywords])
        // The pages were made from the registrar: the catalog's keywords, no engine table yet.
        XCTAssertTrue(tabs.keywords.entries.contains { $0.defaultPrefix == "clip" })
        XCTAssertFalse(tabs.searchEngines.hasSource)
        XCTAssertFalse(tabs.folders.hasIndex)

        // Which page opens: the one asked for, else the one shown last in this run, else the
        // one saved, else Folders.
        XCTAssertEqual(controller.pageToShow(nil), .folders, "the page the tabs opened on")
        let fresh = IndexKeywordsWindowController(storage: storage) { _ in presenter.indexKeywordsServices(window: { nil }) }
        XCTAssertEqual(fresh.pageToShow(nil), .folders)
        IndexKeywordsPlacement(x: 0, y: 0, width: 700, height: 600, page: "searchEngines").save(to: storage)
        XCTAssertEqual(fresh.pageToShow(nil), .searchEngines)
        XCTAssertEqual(fresh.pageToShow(.keywords), .keywords)
        XCTAssertNil(controller.window, "nothing is put on screen")
    }

    /// The presenter hands the pages the registrar's services, looked up when the window opens.
    func testThePresenterWiresThePagesToWhatIsRegistered() throws {
        let (presenter, registrar, storage, opened) = rig()
        defer { TemporaryStorage.remove(storage) }
        let index = FakeIndex([IndexFolderStatus(path: "~/Desktop", entryCount: 3)])
        let engines = FakeEngines()
        registrar.provide(IndexStatusSource.self, index)
        registrar.provide(SearchEngineSettingsSource.self, engines)
        let services = presenter.indexKeywordsServices(window: { nil })
        let folders = FoldersPageModel(services: services.folders)
        XCTAssertTrue(folders.hasIndex)
        XCTAssertTrue(services.folders.relay === presenter.indexRelay, "one listener slot, shared with the File Search tab")
        folders.openPrivacySettings()
        XCTAssertEqual(opened(), [IndexPaneModel.filesAndFoldersURL])
        let search = SearchEnginesPageModel(services: services.searchEngines)
        XCTAssertTrue(search.hasSource)
        XCTAssertEqual(search.engines.count, engines.engines.count)
        XCTAssertTrue(services.keywords.catalog === registrar.keywordCatalog)

        // With the engine table here, Settings no longer shows its old Web Searches page.
        registrar.add(settingsPane: SettingsPane(id: "WebSearch", title: "Web Searches", symbol: "magnifyingglass") {
            [SettingsField(id: "x", label: "X", kind: .toggle, get: { .bool(true) })]
        })
        registrar.add(settingsPane: SettingsPane(id: "Calc", title: "Calculator", symbol: "equal.square") {
            [SettingsField(id: "y", label: "Y", kind: .toggle, get: { .bool(true) })]
        })
        let tabs = presenter.makeTabs(version: "1", icon: nil, keyName: KeyNames.usANSI)
        XCTAssertEqual((tabs.first { $0.id == "commands" }?.controller as? CommandsPaneViewController)?.panes.map(\.id), ["Calc"])
        XCTAssertEqual(tabs.first { $0.id == "index" }?.controller.title, "File Search")
    }

    func testTheIndexListenerIsSharedAndGivenBack() {
        let relay = IndexChangeRelay()
        let index = FakeIndex([])
        var heard: [String] = []
        let a = relay.listen(to: index) { heard.append("tab") }
        let b = relay.listen(to: index) { heard.append("page") }
        XCTAssertNotNil(index.onChange)
        index.onChange?()
        XCTAssertEqual(heard, ["tab", "page"])
        relay.stop(a)
        index.onChange?()
        XCTAssertEqual(heard, ["tab", "page", "page"])
        XCTAssertNotNil(index.onChange, "still held for the other listener")
        relay.stop(b)
        XCTAssertNil(index.onChange, "given back with the last listener")
        XCTAssertEqual(relay.listenerCount, 0)
    }
}

@MainActor
final class SearchEnginesPageTests: XCTestCase {
    func model(_ source: FakeEngines?, confirmer: FakeConfirmer = FakeConfirmer(), opened: Counter = Counter()) -> SearchEnginesPageModel {
        SearchEnginesPageModel(services: SearchEnginesPageServices(source: { source }, confirmer: confirmer,
                                                                   openWebSearchSettings: { opened.count += 1 }))
    }

    func testSwitchesFallbackAndRemoval() {
        let source = FakeEngines()
        let page = model(source)
        XCTAssertEqual(page.engines.map(\.name).prefix(3), ["Google", "Wikipedia", "eBay"])
        XCTAssertNil(page.selected)
        page.selection = "ebay"
        XCTAssertEqual(page.selected?.name, "eBay")
        XCTAssertFalse(page.selected?.showsSuggestions ?? true, "suggestions are off until turned on")

        page.setEnabled(false, for: "ebay")
        page.setRemembersSearches(false, for: "ebay")
        page.setShowsSuggestions(true, for: "google")
        page.setFallback("wikipedia")
        XCTAssertEqual(source.calls, ["enabled ebay false", "remember ebay false", "suggest google true", "fallback wikipedia"])
        XCTAssertEqual(page.fallbackID, "wikipedia")
        XCTAssertFalse(page.selected?.isEnabled ?? true)
        page.setFallback(nil)
        XCTAssertNil(page.fallbackID)

        // A refusal is shown in a sentence and changes nothing.
        source.refusal = "The saved searches could not be read, so changes are not kept."
        page.setEnabled(true, for: "ebay")
        XCTAssertEqual(page.notice, source.refusal)
        XCTAssertFalse(page.selected?.isEnabled ?? true)
        source.refusal = nil

        // Arrow keys move through the table.
        page.moveSelection(by: -1)
        XCTAssertEqual(page.selection, "wikipedia")
        page.moveSelection(by: 1)
        XCTAssertEqual(page.selection, "ebay")

        // Removing moves the selection to the next engine, so − can be pressed again.
        page.removeSelected()
        XCTAssertFalse(page.engines.contains { $0.id == "ebay" })
        XCTAssertEqual(page.selection, "youtube")
        XCTAssertNil(page.notice)

        // The table changed by itself: the page follows.
        source.engines.removeAll { $0.id == "youtube" }
        source.onChange?()
        XCTAssertNil(page.selection)
        page.deactivate()
        XCTAssertNil(source.onChange)
    }

    func testRestoreAndClearAskFirst() {
        let source = FakeEngines()
        let confirmer = FakeConfirmer()
        let page = model(source, confirmer: confirmer)
        page.clearHistory()
        XCTAssertEqual(confirmer.asked.last?.button, "Clear History")
        XCTAssertEqual(confirmer.asked.last?.detail, "All 23 remembered searches are deleted from this Mac. You can’t undo this.")
        XCTAssertTrue(confirmer.asked.last?.losesData ?? false)
        page.restoreDefaults()
        XCTAssertEqual(confirmer.asked.last, SearchEnginesPageModel.restoreQuestion)
        XCTAssertEqual(source.calls, [], "a no changes nothing")
        confirmer.answer = true
        page.clearHistory()
        page.restoreDefaults()
        XCTAssertEqual(source.calls, ["clear", "restore"])
        XCTAssertEqual(page.historyCount, 0)
        XCTAssertEqual(SearchEnginesPageModel.historySummary(0), "None")
        XCTAssertEqual(SearchEnginesPageModel.historySummary(1), "1 search")
        XCTAssertEqual(SearchEnginesPageModel.historySummary(1200), "1,200 searches")
    }

    /// What Restore Defaults did to a taken keyword is said in one line, in the footer's grey (it
    /// is no refusal), until the next change.
    func testRestoreSaysWhatHappenedToATakenKeyword() {
        let source = FakeEngines()
        source.restoreNote = "“w” is used by My Wiki, so Wikipedia keeps “wiki”."
        let confirmer = FakeConfirmer()
        confirmer.answer = true
        let page = model(source, confirmer: confirmer)
        page.restoreDefaults()
        XCTAssertEqual(page.note, "“w” is used by My Wiki, so Wikipedia keeps “wiki”.")
        XCTAssertNil(page.notice)
        page.setEnabled(false, for: "ebay")
        XCTAssertNil(page.note, "cleared by the next change")
        page.restoreDefaults()
        page.selection = "wikipedia"
        page.editSelected()
        page.editor?.draft.keyword = "wp"
        page.commitEditor()
        XCTAssertNil(page.editor)
        XCTAssertNil(page.note, "and by an edit in the sheet")

        source.refusal = "The table could not be saved."
        page.restoreDefaults()
        XCTAssertEqual(page.notice, "The table could not be saved.")
        XCTAssertNil(page.note)
    }

    /// The engine table's highlight fills its row between the separators, as NSTableView's inset
    /// style does: it never draws over one. The numbers are the ones the view pads by.
    func testTheEngineTableSelectionStaysBetweenItsSeparators() {
        let o = PackedListMetrics.selectionOutset
        XCTAssertEqual(o.top, 0, "nothing over the separator above")
        XCTAssertEqual(o.bottom, 0, "nor over the one below")
        XCTAssertEqual(o.leading, PackedListMetrics.sideOutset)
        XCTAssertEqual(o.trailing, PackedListMetrics.sideOutset)
        XCTAssertNotEqual(o, SelectionOutset.formRow, "the form rows' outset is for rows with the form's padding round them")
        let h = EngineRowView.height
        XCTAssertEqual(PackedListMetrics.height(rows: 8, rowHeight: h), 8 * h + 7 * PackedListMetrics.separatorHeight)
        XCTAssertEqual(PackedListMetrics.height(rows: 0, rowHeight: h), 0)
    }

    /// The two separators touching the selected row are hidden, as NSTableRowView hides them;
    /// every other one is drawn.
    func testTheSeparatorsTouchingTheSelectionAreHidden() {
        let shown = (1..<5).filter { PackedListMetrics.showsSeparator(before: $0, selected: 2) }
        XCTAssertEqual(shown, [1, 4], "the ones above and below row 2 are hidden")
        XCTAssertEqual((1..<5).filter { PackedListMetrics.showsSeparator(before: $0, selected: nil) }, [1, 2, 3, 4])
        XCTAssertEqual((1..<5).filter { PackedListMetrics.showsSeparator(before: $0, selected: 0) }, [2, 3, 4],
                       "the first row has none above it")
    }

    func testTheSheetValidatesAsYouTypeAndSaves() {
        let source = FakeEngines()
        let page = model(source)
        page.addEngine()
        let editor = try! XCTUnwrap(page.editor)
        XCTAssertEqual(editor.title, "Add Search Engine")
        XCTAssertEqual(editor.commitTitle, "Add")
        XCTAssertFalse(editor.canSave)
        XCTAssertEqual(editor.shownProblems, [], "nothing is said about fields not typed in yet")

        editor.draft.name = "Kagi"; editor.touch(.name)
        editor.draft.keyword = "clip"; editor.touch(.keyword)
        XCTAssertEqual(editor.problem(.keyword), "“clip” is already used by Clipboard History.")
        editor.draft.keyword = "k"
        XCTAssertNil(editor.problem(.keyword))
        editor.draft.urlTemplate = "https://kagi.com/search?q="; editor.touch(.urlTemplate)
        XCTAssertEqual(editor.problem(.urlTemplate), "The URL needs {searchTerms} where the typed text goes.")
        XCTAssertNil(editor.previewURL)
        editor.draft.urlTemplate = "https://kagi.com/search?q={searchTerms}"
        XCTAssertEqual(editor.previewURL, "https://kagi.com/search?q=lego+bricks")
        XCTAssertEqual(editor.tile.monogram, "K", "the name's first letter until a monogram is typed")
        editor.color = Color(.sRGB, red: 1, green: 0.7, blue: 0.1)
        XCTAssertTrue(editor.draft.colorHex.hasPrefix("#FFB"), editor.draft.colorHex)
        XCTAssertTrue(editor.tile.darkText, "a light tile gets a dark monogram")
        XCTAssertTrue(editor.canSave)

        page.commitEditor()
        XCTAssertNil(page.editor, "the sheet closes once the engine is added")
        XCTAssertEqual(page.engines.last?.name, "Kagi")
        XCTAssertEqual(page.selection, page.engines.last?.id)

        // Editing: the sheet starts from the engine; a refusal keeps it open with the reason.
        page.selection = "ebay"
        page.editSelected()
        let edit = try! XCTUnwrap(page.editor)
        XCTAssertEqual(edit.title, "Edit eBay")
        XCTAssertEqual(edit.draft.urlTemplate, "https://www.ebay.com/sch/i.html?_nkw={searchTerms}")
        source.refusal = "The change could not be saved."
        page.commitEditor()
        XCTAssertNotNil(page.editor)
        XCTAssertEqual(edit.problem(.other), "The change could not be saved.")
        page.cancelEditor()
        XCTAssertNil(page.editor)
    }

    func testWithoutTheEngineTable() {
        let opened = Counter()
        let page = model(nil, opened: opened)
        XCTAssertFalse(page.hasSource)
        page.addEngine()
        XCTAssertNil(page.editor)
        page.services.openWebSearchSettings()
        XCTAssertEqual(opened.count, 1)
    }

    func testTiles() {
        XCTAssertEqual(SearchEngineTiles.normalizedHex("#abc"), "#AABBCC")
        XCTAssertEqual(SearchEngineTiles.normalizedHex("0064d2"), "#0064D2")
        XCTAssertNil(SearchEngineTiles.normalizedHex("blue"))
        XCTAssertFalse(SearchEngineTiles.prefersDarkText("#0064D2"))
        XCTAssertTrue(SearchEngineTiles.prefersDarkText("#F5C518"), "IMDb's yellow")
        XCTAssertEqual(SearchEngineTiles.tile(for: SearchEngineDraft(name: "duck", colorHex: "nope")).colorHex, "#8E8E93")
        XCTAssertEqual(SearchEngineTiles.tile(for: SearchEngineDraft(name: "duck")).monogram, "D")
    }
}

import SwiftUI

@MainActor
final class KeywordsPageTests: XCTestCase {
    func rig() -> (KeywordsPageModel, SettingsStore, FakeConfirmer, StorageRoot) {
        let (storage, store) = makeStore()
        let providers = keywordProviders()
        let confirmer = FakeConfirmer()
        let model = KeywordsPageModel(services: KeywordsPageServices(
            catalog: KeywordCatalog(providers: { providers }, settings: store), confirmer: confirmer))
        model.activate()
        return (model, store, confirmer, storage)
    }

    func id(_ model: KeywordsPageModel, _ prefix: String) -> String { model.entries.first { $0.defaultPrefix == prefix }!.id }

    func testEveryKeywordIsListedAndGrouped() {
        let (model, _, _, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        XCTAssertEqual(model.featureEntries.map(\.defaultPrefix), ["~/", "/", "=", ":", "emoji", "clip", "ask", "claude", "running", "quit"])
        XCTAssertEqual(model.engineEntries.map(\.defaultPrefix), ["g", "ebay"])
        XCTAssertFalse(model.entries.first { $0.defaultPrefix == "~/" }!.isEditable)
        XCTAssertFalse(model.anyChanged)
    }

    func testRenamingIsCheckedAsYouTypeAndWrittenWhenAccepted() {
        let (model, store, _, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        let clip = id(model, "clip")
        model.edit(clip, "claude")
        XCTAssertEqual(model.problems[clip], "“claude” is already used by Ask Claude.")
        model.commit(clip)
        XCTAssertEqual(store.settings.keywordOverrides, [], "a refused keyword is not written")
        XCTAssertEqual(model.text(for: model.entry(clip)!), "claude", "what was typed stays on screen with the reason")
        model.edit(clip, "c b")
        XCTAssertEqual(model.problems[clip], "A keyword can’t contain spaces.")
        model.edit(clip, "~/x")
        XCTAssertNotNil(model.problems[clip])
        model.edit(clip, " cb ")
        XCTAssertNil(model.problems[clip])
        model.commit(clip)
        XCTAssertEqual(store.settings.keywordOverrides, [KeywordOverride(provider: "clipboard", keyword: "clip", change: .rename("cb"))])
        XCTAssertEqual(model.entry(clip)?.currentPrefix, "cb")
        XCTAssertNil(model.drafts[clip])
        XCTAssertTrue(model.anyChanged)

        // Escape puts the stored keyword back.
        model.edit(clip, "zz")
        model.discardDraft(clip)
        XCTAssertEqual(model.text(for: model.entry(clip)!), "cb")

        // Its own Restore Default.
        model.restoreDefault(clip)
        XCTAssertEqual(store.settings.keywordOverrides, [])
        XCTAssertEqual(model.entry(clip)?.currentPrefix, "clip")
    }

    func testSwitchingOffAndRestoringEverything() {
        let (model, store, confirmer, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        let quit = id(model, "quit")
        model.setEnabled(false, for: quit)
        XCTAssertNil(model.entry(quit)?.currentPrefix)
        XCTAssertEqual(model.text(for: model.entry(quit)!), "quit", "a switched-off keyword shows what it would be")
        // The launcher's own prefixes cannot be switched off.
        let home = id(model, "~/")
        model.setEnabled(false, for: home)
        XCTAssertEqual(model.problems[home], "“~/” is used for browsing folders and can’t be changed.")
        XCTAssertTrue(model.entry(home)!.isEnabled)

        // A change made elsewhere (a hand edit) shows while the page is open.
        store.update { $0.keywordOverrides.append(KeywordOverride(provider: "calc", keyword: "=", change: .rename("calc"))) }
        XCTAssertEqual(model.entry(id(model, "="))?.currentPrefix, "calc")

        model.restoreAll()
        XCTAssertEqual(confirmer.asked, [KeywordsPageModel.restoreAllQuestion])
        XCTAssertEqual(store.settings.keywordOverrides.count, 2, "no: nothing restored")
        confirmer.answer = true
        model.restoreAll()
        XCTAssertEqual(store.settings.keywordOverrides, [])
        XCTAssertTrue(model.entry(quit)!.isEnabled)
        // A keyword typed when the page closes is written if it is accepted, and dropped if not.
        model.edit(quit, "q")
        model.edit(id(model, "running"), "claude")
        model.deactivate()
        XCTAssertEqual(store.settings.keywordOverrides, [KeywordOverride(provider: "runningApps", keyword: "quit", change: .rename("q"))])
        store.update { $0.keywordOverrides = [KeywordOverride(provider: "calc", keyword: "=", change: .disable)] }
        XCTAssertTrue(model.entry(id(model, "="))!.isEnabled, "a closed page no longer follows the store")
    }

    /// Restore All leaves a keyword on its change when its default is held by one that stays (an
    /// engine given the freed word): its row says by whom and the holder's row is marked.
    func testRestoreAllSaysWhoHoldsADefaultItCouldNotRestore() throws {
        let (storage, store) = makeStore()
        defer { TemporaryStorage.remove(storage) }
        let providers = keywordProviders()
        let confirmer = FakeConfirmer()
        confirmer.answer = true
        let model = KeywordsPageModel(services: KeywordsPageServices(
            catalog: KeywordCatalog(providers: { providers }, settings: store), confirmer: confirmer))
        model.activate()
        let quit = id(model, "quit")
        model.edit(quit, "close")
        model.commit(quit)
        let web = try XCTUnwrap(providers.last as? FixtureProvider)
        web.keywords.append(ProviderKeyword(prefix: "quit", requiresSpace: true, exclusive: false, title: "Search Quitter"))
        model.refresh()

        model.restoreAll()
        XCTAssertEqual(model.entry(quit)?.currentPrefix, "close")
        XCTAssertEqual(model.problems[quit], "“quit” is already used by Search Quitter.")
        let holder = try XCTUnwrap(model.entries.first { $0.title == "Search Quitter" })
        XCTAssertTrue(model.isMarked(holder.id), "the row holding the default is marked")
    }
}

/// The Keywords page's Abbreviations section (SPEC 24): listed, edited in place with the same
/// clash check, and removed with the minus button.
@MainActor
final class AbbreviationsPageTests: XCTestCase {
    func testAnInlineEditToAClashingValueIsRefusedWithTheClashMessage() throws {
        let (storage, store) = makeStore()
        defer { TemporaryStorage.remove(storage) }
        let providers = keywordProviders()
        let abbreviations = AbbreviationStore(file: nil)
        let catalog = KeywordCatalog(providers: { providers }, settings: store, abbreviations: abbreviations)
        let downloads = Item(id: ItemID(provider: "files", key: "/fixture/Downloads"), kind: .folder, title: "Downloads",
                             icon: .symbol("folder"))
        let budget = Item(id: ItemID(provider: "files", key: "/fixture/Budget.xlsx"), kind: .file, title: "Budget.xlsx")
        XCTAssertNil(catalog.assignAbbreviation("ff", to: downloads))
        XCTAssertNil(catalog.assignAbbreviation("tax", to: budget))
        let model = KeywordsPageModel(services: KeywordsPageServices(catalog: catalog, confirmer: FakeConfirmer()))
        model.activate()
        XCTAssertEqual(model.abbreviations.map(\.text), ["ff", "tax"])
        XCTAssertEqual(model.abbreviations.first?.title, "Downloads", "with the item's title")
        XCTAssertEqual(model.abbreviations.first?.icon, .symbol("folder"), "and its icon")
        let ff = try XCTUnwrap(model.abbreviations.first).id

        model.editAbbreviation(ff, "ebay")
        XCTAssertEqual(model.abbreviationProblems[ff], "\u{201C}ebay\u{201D} is eBay\u{2019}s keyword", "checked as typed")
        model.commitAbbreviation(ff)
        XCTAssertEqual(abbreviations.abbreviation(for: downloads.id)?.text, "ff", "refused: nothing written")
        model.editAbbreviation(ff, "tax")
        XCTAssertEqual(model.abbreviationProblems[ff], "\u{201C}tax\u{201D} already opens Budget.xlsx")

        model.editAbbreviation(ff, "dl")
        XCTAssertNil(model.abbreviationProblems[ff])
        model.commitAbbreviation(ff)
        XCTAssertEqual(abbreviations.abbreviation(for: downloads.id)?.text, "dl")
        XCTAssertEqual(model.text(for: try XCTUnwrap(model.abbreviation(ff))), "dl")

        model.removeAbbreviation(ff)
        XCTAssertEqual(model.abbreviations.map(\.text), ["tax"])

        // Assigned from the launcher while the page is open: listed at once.
        abbreviations.set("ff", for: downloads)
        XCTAssertEqual(model.abbreviations.map(\.text), ["ff", "tax"])
        model.deactivate()
    }
}
