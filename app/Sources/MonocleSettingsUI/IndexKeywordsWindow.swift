import AppKit
import SwiftUI
import MonocleCore
import MonocleUI

/// Where the Index & Keywords window was left: its whole frame and the page it showed. Kept in
/// the module's own folder (never the user defaults), like the Settings window's place.
struct IndexKeywordsPlacement: Codable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var page: String?

    static let defaultContentSize = CGSize(width: 680, height: 600)
    static let minimumContentSize = CGSize(width: 560, height: 420)

    static func file(in storage: StorageRoot) -> URL {
        storage.moduleDirectory(SettingsUIModule.moduleName).appendingPathComponent("index-keywords-window.json")
    }

    static func load(from storage: StorageRoot) -> IndexKeywordsPlacement? {
        guard let data = try? Data(contentsOf: file(in: storage)),
              let saved = try? JSONDecoder().decode(IndexKeywordsPlacement.self, from: data),
              [saved.x, saved.y, saved.width, saved.height].allSatisfy(\.isFinite),
              saved.width > 0, saved.height > 0 else { return nil }
        return saved
    }

    @discardableResult
    func save(to storage: StorageRoot) -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        return (try? storage.write(data, to: IndexKeywordsPlacement.file(in: storage))) != nil
    }

    var savedPage: IndexKeywordsPage? { page.flatMap(IndexKeywordsPage.init(rawValue:)) }

    /// The frame to open with: the saved one, no smaller than `minimum` and no larger than the
    /// screen it is mostly on, moved as little as needed to lie wholly on it. nil when the saved
    /// place is on no screen any more (the caller centres the window at its default size).
    static func frame(saved: IndexKeywordsPlacement?, minimum: CGSize, visibleFrames: [CGRect]) -> CGRect? {
        guard let saved else { return nil }
        let wanted = CGRect(x: saved.x, y: saved.y, width: max(saved.width, minimum.width), height: max(saved.height, minimum.height))
        func overlap(_ screen: CGRect) -> CGFloat {
            let i = screen.intersection(wanted)
            return i.isNull ? 0 : i.width * i.height
        }
        guard let screen = visibleFrames.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0 else { return nil }
        let size = CGSize(width: min(wanted.width, screen.width), height: min(wanted.height, screen.height))
        // Keep the top-left corner where it was, then move as little as needed to lie on the screen.
        let x = min(max(wanted.minX, screen.minX), screen.maxX - size.width)
        let y = min(max(wanted.maxY - size.height, screen.minY), screen.maxY - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}

/// The Index & Keywords window: a standard titled window, separate from Settings (SPEC 18),
/// with the window chords of `ChordWindow` (Command-W closes it).
@MainActor
final class IndexKeywordsWindow: ChordWindow {}

extension IndexKeywordsPage {
    /// The toolbar item's name, which is also the window's title while the page shows.
    var title: String {
        switch self {
        case .folders: return FoldersPageModel.pageTitle
        case .searchEngines: return SearchEnginesPageModel.pageTitle
        case .keywords: return KeywordsPageModel.pageTitle
        }
    }

    /// DESIGN 6.3's symbols for the same three pages.
    var symbol: String {
        switch self {
        case .folders: return "folder"
        case .searchEngines: return "magnifyingglass"
        case .keywords: return "textformat"
        }
    }
}

/// One page: its model's lifetime follows the page being on screen.
@MainActor
final class IndexKeywordsPageController<Content: View>: NSHostingController<Content> {
    var onAppear: () -> Void = {}
    var onDisappear: () -> Void = {}

    override func viewWillAppear() {
        super.viewWillAppear()
        onAppear()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        onDisappear()
    }
}

/// Toolbar-style tabs, as in a system Settings window, over the three pages. Unlike the
/// Settings window it does not change size from page to page (DESIGN 6.2): the user sizes it and
/// a long page scrolls.
@MainActor
final class IndexKeywordsTabController: NSTabViewController {
    let folders: FoldersPageModel
    let searchEngines: SearchEnginesPageModel
    let keywords: KeywordsPageModel
    /// Told the page the user moved to.
    var onPageChange: (IndexKeywordsPage) -> Void = { _ in }

    init(folders: FoldersPageModel, searchEngines: SearchEnginesPageModel, keywords: KeywordsPageModel) {
        self.folders = folders
        self.searchEngines = searchEngines
        self.keywords = keywords
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        transitionOptions = []
        for page in IndexKeywordsPage.allCases {
            let controller = makeController(page)
            controller.title = page.title
            let item = NSTabViewItem(viewController: controller)
            item.identifier = page.rawValue
            item.label = page.title
            item.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: page.title)
            addTabViewItem(item)
        }
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func makeController(_ page: IndexKeywordsPage) -> NSViewController {
        func hosted<V: View>(_ view: V, appear: @escaping () -> Void, disappear: @escaping () -> Void) -> NSViewController {
            let c = IndexKeywordsPageController(rootView: view)
            // The window keeps the size the user gave it; the page does not push its own.
            c.sizingOptions = []
            c.onAppear = appear
            c.onDisappear = disappear
            return c
        }
        switch page {
        case .folders:
            return hosted(FoldersPageView(model: folders), appear: { [folders] in folders.activate() },
                          disappear: { [folders] in folders.deactivate() })
        case .searchEngines:
            return hosted(SearchEnginesPageView(model: searchEngines), appear: { [searchEngines] in searchEngines.activate() },
                          disappear: { [searchEngines] in searchEngines.deactivate() })
        case .keywords:
            return hosted(KeywordsPageView(model: keywords), appear: { [keywords] in keywords.activate() },
                          disappear: { [keywords] in keywords.deactivate() })
        }
    }

    var selectedPage: IndexKeywordsPage {
        guard tabViewItems.indices.contains(selectedTabViewItemIndex),
              let id = tabViewItems[selectedTabViewItemIndex].identifier as? String else { return .folders }
        return IndexKeywordsPage(rawValue: id) ?? .folders
    }

    func select(_ page: IndexKeywordsPage) {
        if let index = tabViewItems.firstIndex(where: { ($0.identifier as? String) == page.rawValue }) {
            selectedTabViewItemIndex = index
        }
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        view.window?.title = selectedPage.title
        onPageChange(selectedPage)
    }

    /// Lets go of the index's and the settings' callbacks.
    func deactivateAll() {
        folders.deactivate()
        searchEngines.deactivate()
        keywords.deactivate()
    }
}

/// Everything the window's pages are made from. The presenter fills it in from the registrar
/// when the window opens; tests build the pages from fakes without it.
@MainActor
struct IndexKeywordsServices {
    var folders: FoldersPageServices
    var searchEngines: SearchEnginesPageServices
    var keywords: KeywordsPageServices
}

/// Opens, places and remembers the Index & Keywords window. Built the first time it is asked
/// for; its pages are made afresh each time it opens, so they show what is registered now.
@MainActor
final class IndexKeywordsWindowController: NSObject, NSWindowDelegate {
    private let storage: StorageRoot
    private let makeServices: (_ window: @escaping () -> NSWindow?) -> IndexKeywordsServices
    private(set) var window: IndexKeywordsWindow?
    private(set) var tabs: IndexKeywordsTabController?
    /// The page shown last in this run, before the saved one is consulted.
    private var lastPage: IndexKeywordsPage?

    init(storage: StorageRoot, makeServices: @escaping (_ window: @escaping () -> NSWindow?) -> IndexKeywordsServices) {
        self.storage = storage
        self.makeServices = makeServices
    }

    /// The pages over the services, not in a window (tests use this too).
    func makeTabs() -> IndexKeywordsTabController {
        let services = makeServices { [weak self] in self?.window }
        let controller = IndexKeywordsTabController(folders: FoldersPageModel(services: services.folders),
                                                    searchEngines: SearchEnginesPageModel(services: services.searchEngines),
                                                    keywords: KeywordsPageModel(services: services.keywords))
        controller.onPageChange = { [weak self] page in
            self?.lastPage = page
            self?.savePlacement()
        }
        return controller
    }

    /// The page to open on: the one asked for, else the one shown last, else Folders.
    func pageToShow(_ page: IndexKeywordsPage?) -> IndexKeywordsPage {
        page ?? lastPage ?? IndexKeywordsPlacement.load(from: storage)?.savedPage ?? .folders
    }

    func show(page: IndexKeywordsPage?) {
        let target = pageToShow(page)
        if let window, let tabs, window.isVisible || window.isMiniaturized {
            tabs.select(target)
            if window.isMiniaturized { window.deminiaturize(nil) }
        } else {
            let tabs = makeTabs()
            let window = self.window ?? makeWindow()
            window.contentViewController = tabs
            self.tabs = tabs
            tabs.select(target)
            window.title = target.title
            place(window)
        }
        lastPage = target
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> IndexKeywordsWindow {
        let size = IndexKeywordsPlacement.defaultContentSize
        let window = IndexKeywordsWindow(contentRect: NSRect(origin: .zero, size: size),
                                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                         backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .preference
        window.contentMinSize = IndexKeywordsPlacement.minimumContentSize
        window.delegate = self
        self.window = window
        return window
    }

    private func place(_ window: NSWindow) {
        let minimum = window.frameRect(forContentRect: NSRect(origin: .zero, size: IndexKeywordsPlacement.minimumContentSize)).size
        if let frame = IndexKeywordsPlacement.frame(saved: IndexKeywordsPlacement.load(from: storage), minimum: minimum,
                                                    visibleFrames: NSScreen.screens.map(\.visibleFrame)) {
            window.setFrame(frame, display: false)
        } else {
            window.setContentSize(IndexKeywordsPlacement.defaultContentSize)
            window.center()
        }
    }

    private func savePlacement() {
        guard let window, window.isVisible else { return }
        let f = window.frame
        IndexKeywordsPlacement(x: f.minX, y: f.minY, width: f.width, height: f.height,
                               page: (tabs?.selectedPage ?? lastPage)?.rawValue).save(to: storage)
    }

    // MARK: NSWindowDelegate

    func windowDidMove(_ notification: Notification) { savePlacement() }
    func windowDidEndLiveResize(_ notification: Notification) { savePlacement() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Ends editing, so a half-typed keyword or rule is written.
        sender.makeFirstResponder(nil)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        savePlacement()
        window?.makeFirstResponder(nil)
        tabs?.deactivateAll()
        tabs = nil
        window?.contentViewController = nil
        // Monocle has no other window to be active for, unless Settings is open.
        if !NSApp.windows.contains(where: { $0 !== window && $0.isVisible && $0.canBecomeKey && !($0 is NSPanel) }) {
            NSApp.deactivate()
        }
    }
}
