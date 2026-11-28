import AppKit
import MonocleCore
import MonocleUI

/// Where the settings window was last left. Kept in the module's own folder
/// (not in the user defaults), as the top-left corner: the window's height
/// changes from tab to tab, its top-left corner does not.
enum WindowPlacement {
    struct Saved: Codable, Equatable {
        var x: Double
        var y: Double
    }

    static func file(in storage: StorageRoot) -> URL {
        storage.moduleDirectory(SettingsUIModule.moduleName).appendingPathComponent("window.json")
    }

    static func load(from storage: StorageRoot) -> CGPoint? {
        guard let data = try? Data(contentsOf: file(in: storage)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.x.isFinite, saved.y.isFinite else { return nil }
        return CGPoint(x: saved.x, y: saved.y)
    }

    @discardableResult
    static func save(topLeft: CGPoint, to storage: StorageRoot) -> Bool {
        guard let data = try? JSONEncoder().encode(Saved(x: Double(topLeft.x), y: Double(topLeft.y))) else { return false }
        return (try? storage.write(data, to: file(in: storage))) != nil
    }

    /// The frame origin (bottom-left) for a window of `size` whose top-left
    /// corner was saved at `topLeft`, moved as little as needed to lie wholly
    /// on the screen it overlaps most. nil when there is nothing saved or the
    /// saved place is on no screen any more: the caller centres the window.
    static func origin(savedTopLeft topLeft: CGPoint?, size: CGSize, visibleFrames: [CGRect]) -> CGPoint? {
        guard let topLeft else { return nil }
        let frame = CGRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
        func overlap(_ screen: CGRect) -> CGFloat {
            let i = screen.intersection(frame)
            return i.isNull ? 0 : i.width * i.height
        }
        guard let screen = visibleFrames.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0 else { return nil }
        let x = min(max(frame.minX, screen.minX), max(screen.minX, screen.maxX - size.width))
        let y = min(max(frame.minY, screen.minY), max(screen.minY, screen.maxY - size.height))
        return CGPoint(x: x, y: y)
    }
}

/// The settings window: an ordinary window with the app's window chords (`ChordWindow`:
/// Command-W, Command-M, Command-Q, the editing chords, Emoji & Symbols).
@MainActor
final class SettingsWindow: ChordWindow {}

/// Toolbar-style tabs, as in every system Settings window: the window takes
/// the selected tab's name and height, and its top-left corner stays put.
@MainActor
final class SettingsTabViewController: NSTabViewController {
    struct Tab {
        var id: String
        var symbol: String
        var controller: NSViewController
    }

    static let generalID = "general", indexID = "index", commandsID = "commands", aboutID = "about"

    private(set) var tabs: [Tab] = []

    init(tabs: [Tab]) {
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        self.tabs = tabs
        for tab in tabs {
            let item = NSTabViewItem(viewController: tab.controller)
            item.identifier = tab.id
            item.label = tab.controller.title ?? tab.id
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: item.label)
            addTabViewItem(item)
        }
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func select(tab id: String) {
        if let index = tabs.firstIndex(where: { $0.id == id }) { selectedTabViewItemIndex = index }
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        fitWindow(animated: true)
    }

    /// A tab grew or shrank (a message appeared, a folder was denied): the window follows.
    override func preferredContentSizeDidChange(for viewController: NSViewController) {
        super.preferredContentSizeDidChange(for: viewController)
        if tabViewItems.indices.contains(selectedTabViewItemIndex),
           tabViewItems[selectedTabViewItemIndex].viewController === viewController { fitWindow(animated: true) }
    }

    /// Sizes the window to the selected tab, keeping the title bar where it is.
    func fitWindow(animated: Bool) {
        guard let window = view.window, selectedTabViewItemIndex >= 0, selectedTabViewItemIndex < tabs.count else { return }
        let item = tabViewItems[selectedTabViewItemIndex]
        window.title = item.label
        guard let size = item.viewController?.preferredContentSize, size.width > 0, size.height > 0 else { return }
        let target = window.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
        var frame = window.frame
        frame.origin.y += frame.height - target.height
        frame.size = target
        if frame != window.frame { window.setFrame(frame, display: true, animate: animated && window.isVisible) }
    }
}

/// Opens the settings window and the Index & Keywords window: the status menu's "Settings…" and
/// Command-comma in the panel call `showSettings`; "Index & Keywords…" and Option-Command-I call
/// `showIndexAndKeywords(page:)` (and `showIndexManagement`, its Folders page).
///
/// Nothing is built until the window is first asked for. Each time it opens
/// its tabs are made afresh, so they show what is registered and saved now.
@MainActor
final class SettingsWindowPresenter: NSObject, SettingsPresenter, NSWindowDelegate {
    private let registrar: ModuleRegistrar
    private let launchAtLogin: any LaunchAtLoginService
    private let chooser: any FolderChooser
    /// The one way anything in the settings window opens a URL (System Settings, for the
    /// Files & Folders permission). The real one is made in `register`; tests record.
    private let openURL: (URL) -> Void
    /// What the modules' pages need from the machine: the application chooser and the alert a
    /// button that deletes something asks with. The real ones are made in `register`.
    private let fieldServices: ModuleFieldServices
    private var welcomeController: WelcomeViewController?
    private var window: SettingsWindow?
    private var tabController: SettingsTabViewController?
    private var previewCache: [String: CGImage] = [:]
    /// The registrar's token for hearing that a module's page changed, while the tabs exist.
    private var paneObserver: Int?
    /// Set while the window is being opened for the first launch.
    private var welcome = false

    init(registrar: ModuleRegistrar, launchAtLogin: any LaunchAtLoginService, chooser: any FolderChooser,
         openURL: @escaping (URL) -> Void, fieldServices: ModuleFieldServices = .inert) {
        self.registrar = registrar
        self.launchAtLogin = launchAtLogin
        self.chooser = chooser
        self.openURL = openURL
        self.fieldServices = fieldServices
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0-dev"
    }

    /// The tabs for what is registered right now. Services are looked up here,
    /// when the window opens, never while modules are still registering.
    private func makeGeneral(keyName: @escaping (Int) -> String, showsWelcome: Bool) -> GeneralPaneViewController {
        let catalog = registrar.service(ThemeCatalog.self)
        previewCache = [:]
        return GeneralPaneViewController(services: .init(
            store: registrar.settings,
            hotkey: registrar.service(HotkeyStatusSource.self),
            themes: catalog,
            launchAtLogin: launchAtLogin,
            keyName: keyName,
            showsWelcome: showsWelcome,
            themePreview: { [weak self] name in
                if let cached = self?.previewCache[name] { return cached }
                guard let theme = ThemePreview.theme(named: name, in: catalog), let image = ThemePreview.image(for: theme) else { return nil }
                self?.previewCache[name] = image
                return image
            }))
    }

    /// The two steps of the first launch, or nil when no module provides file search: then
    /// there is nothing to choose and the first launch is the General tab alone.
    func makeWelcome(keyName: @escaping (Int) -> String) -> WelcomeViewController? {
        guard hasIndex else { return nil }
        return WelcomeViewController(
            general: makeGeneral(keyName: keyName, showsWelcome: true),
            files: FileSearchStepViewController(services: .init(
                store: registrar.settings,
                index: { [registrar] in registrar.service(IndexStatusSource.self) },
                home: NSHomeDirectory())))
    }

    func makeTabs(version: String, icon: NSImage?, keyName: @escaping (Int) -> String) -> [SettingsTabViewController.Tab] {
        let general = makeGeneral(keyName: keyName, showsWelcome: welcome)
        let index = IndexPaneViewController(services: .init(
            store: registrar.settings,
            indexStatus: { [registrar] in registrar.service(IndexStatusSource.self) },
            relay: indexRelay,
            locale: .current,
            manageFolders: { [weak self] in self?.showIndexAndKeywords(page: .folders) }))
        var tabs: [SettingsTabViewController.Tab] = [
            .init(id: SettingsTabViewController.generalID, symbol: "gearshape", controller: general),
        ]
        // The File Search tab is about file search: it is offered once a module provides an index.
        if hasIndex {
            tabs.append(.init(id: SettingsTabViewController.indexID, symbol: "folder.badge.gearshape", controller: index))
        }
        // Once a module publishes the engine table to the Index & Keywords window, its old page here goes.
        let enginesElsewhere = registrar.service(SearchEngineSettingsSource.self) != nil
        let panes = CommandsModel.panes(settingsPanes: registrar.settingsPanes.filter {
            !(enginesElsewhere && $0.id == SettingsWindowPresenter.webSearchPaneID)
        }, menuCommands: registrar.menuCommands)
        if let paneObserver { registrar.removeSettingsPaneObserver(paneObserver) }
        paneObserver = nil
        if !panes.isEmpty {
            let commands = CommandsPaneViewController(panes: panes, services: fieldServices)
            tabs.append(.init(id: SettingsTabViewController.commandsID, symbol: CommandsPaneViewController.tabSymbol,
                              controller: commands))
            // A page whose content changes by itself (rates updated, a command failed) is redrawn while it shows.
            paneObserver = registrar.observeSettingsPanes { [weak commands] id in commands?.paneDidChange(id) }
        }
        tabs.append(.init(id: SettingsTabViewController.aboutID, symbol: "info.circle",
                          controller: AboutPaneViewController(version: version, icon: icon, findsFiles: hasIndex)))
        return tabs
    }

    /// A module has published a file index (`IndexStatusSource`). Without one the Index tab,
    /// and the status menu's Manage Index…, are left out.
    var hasIndex: Bool { registrar.service(IndexStatusSource.self) != nil }

    // MARK: The Index & Keywords window

    /// The web-search module's page in Settings ("Search Engines"), which edits the same engine table.
    static let webSearchPaneID = "WebSearch"

    /// Shared by the File Search tab and the Folders page: the index has one listener slot.
    let indexRelay = IndexChangeRelay()

    private(set) lazy var indexKeywords = IndexKeywordsWindowController(storage: registrar.storage) { [unowned self] window in
        self.indexKeywordsServices(window: window)
    }

    /// What the three pages are made from, looked up now (when the window opens).
    func indexKeywordsServices(window: @escaping () -> NSWindow?) -> IndexKeywordsServices {
        let confirmer = fieldServices.confirmer
        return IndexKeywordsServices(
            folders: FoldersPageServices(store: registrar.settings,
                                         indexStatus: { [registrar] in registrar.service(IndexStatusSource.self) },
                                         relay: indexRelay, chooser: chooser, openURL: openURL, clock: registrar.clock,
                                         home: NSHomeDirectory(), locale: .current, window: window),
            searchEngines: SearchEnginesPageServices(source: { [registrar] in registrar.service(SearchEngineSettingsSource.self) },
                                                     confirmer: confirmer,
                                                     openWebSearchSettings: { [weak self] in self?.showWebSearchSettings() },
                                                     window: window),
            keywords: KeywordsPageServices(catalog: registrar.keywordCatalog, confirmer: confirmer, window: window))
    }

    /// The Search Engines page of Settings, for when the engine table is not published to the Index & Keywords window.
    func showWebSearchSettings() {
        show(tab: SettingsTabViewController.commandsID)
        let commands = tabController?.tabs.first { $0.id == SettingsTabViewController.commandsID }?.controller as? CommandsPaneViewController
        commands?.show(paneID: SettingsWindowPresenter.webSearchPaneID)
    }

    // MARK: SettingsPresenter

    func showSettings() { show(tab: nil) }

    /// The file index's settings are the Folders page of the Index & Keywords window now.
    func showIndexManagement() { showIndexAndKeywords(page: .folders) }

    func showIndexAndKeywords(page: IndexKeywordsPage?) { indexKeywords.show(page: page) }

    func showAbout() { show(tab: SettingsTabViewController.aboutID) }

    /// The first launch. With file search: two steps in the window, the shortcut (the General
    /// tab, with a line saying which shortcut opens the launcher) and then whether to find files
    /// and in which folders; Done writes the folders, switches file search on and closes the
    /// window. Without it: the General tab alone.
    /// Either way the ordinary tabs are what the window shows the next time it opens.
    func showWelcome() {
        guard let controller = makeWelcome(keyName: KeyNames.currentLayout) else {
            welcome = true
            show(tab: SettingsTabViewController.generalID)
            welcome = false
            return
        }
        dropContent()
        controller.onFinish = { [weak self] in
            guard let window = self?.window else { return }
            window.makeFirstResponder(nil)
            window.close()
        }
        controller.onSizeChange = { [weak self, weak controller] in
            guard let self, let controller, let window = self.window, self.welcomeController === controller else { return }
            SettingsWindowPresenter.fit(window, toContent: controller.preferredContentSize, animated: true)
        }
        let window = self.window ?? makeWindow()
        window.contentViewController = controller
        welcomeController = controller
        window.title = WelcomeViewController.windowTitle
        SettingsWindowPresenter.fit(window, toContent: controller.preferredContentSize, animated: false)
        place(window)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Sizes a window to its content, keeping the title bar where it is.
    static func fit(_ window: NSWindow, toContent size: NSSize, animated: Bool) {
        guard size.width > 0, size.height > 0 else { return }
        let target = window.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
        var frame = window.frame
        frame.origin.y += frame.height - target.height
        frame.size = target
        if frame != window.frame { window.setFrame(frame, display: true, animate: animated && window.isVisible) }
    }

    /// Lets go of what the window shows: observers, the recorder, the index's change callback.
    private func dropContent() {
        let old = tabController
        tabController = nil
        if let paneObserver { registrar.removeSettingsPaneObserver(paneObserver) }
        paneObserver = nil
        for tab in old?.tabs ?? [] {
            (tab.controller as? GeneralPaneViewController)?.deactivate()
            (tab.controller as? IndexPaneViewController)?.deactivate()
        }
        welcomeController?.deactivate()
        welcomeController = nil
    }

    /// The one place Monocle makes itself the active application: a settings
    /// window is an ordinary window and needs the keyboard.
    private func show(tab: String?) {
        if let window, window.isVisible || window.isMiniaturized, let tabController {
            if let tab { tabController.select(tab: tab) }
            if window.isMiniaturized { window.deminiaturize(nil) }
        } else {
            // The first-launch steps, if they are still up, give way to the tabs.
            dropContent()
            // A hand edit of settings.json made while the window was closed is shown, not overwritten.
            registrar.settings.reloadIfChangedOnDisk()
            let controller = SettingsTabViewController(tabs: makeTabs(version: SettingsWindowPresenter.appVersion,
                                                                      icon: NSApp.applicationIconImage,
                                                                      keyName: KeyNames.currentLayout))
            if let tab { controller.select(tab: tab) }
            let window = self.window ?? makeWindow()
            window.contentViewController = controller
            tabController = controller
            controller.fitWindow(animated: false)
            place(window)
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> SettingsWindow {
        let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: PaneMetrics.width, height: 300),
                                    styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .preference
        window.title = "Settings"
        window.delegate = self
        self.window = window
        return window
    }

    private func place(_ window: NSWindow) {
        let saved = WindowPlacement.load(from: registrar.storage)
        if let origin = WindowPlacement.origin(savedTopLeft: saved, size: window.frame.size,
                                               visibleFrames: NSScreen.screens.map(\.visibleFrame)) {
            window.setFrameOrigin(origin)
        } else {
            window.center()
        }
    }

    private func savePlacement() {
        guard let window, window.isVisible else { return }
        WindowPlacement.save(topLeft: CGPoint(x: window.frame.minX, y: window.frame.maxY), to: registrar.storage)
    }

    // MARK: NSWindowDelegate

    func windowDidMove(_ notification: Notification) { savePlacement() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Ends editing, so a half-typed text field is saved, and stops the hotkey recorder.
        sender.makeFirstResponder(nil)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        savePlacement()
        window?.makeFirstResponder(nil)
        // The tabs are made again next time; dropping them now also returns the index's change callback.
        dropContent()
        // Unless the Index & Keywords window is still open, Monocle has no other window to be
        // active for: the app the user was in gets the keyboard back.
        if !NSApp.windows.contains(where: { $0 !== window && $0.isVisible && $0.canBecomeKey && !($0 is NSPanel) }) {
            NSApp.deactivate()
        }
    }
}
