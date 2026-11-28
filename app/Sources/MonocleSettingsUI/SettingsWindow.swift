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

/// What a Command chord means in the settings window. Monocle is a menu-bar
/// app with no main menu, so the chords a menu would provide are handled here.
enum WindowChord: Equatable {
    case close, minimize, quit
    case edit(Selector)

    static func chord(modifiers: NSEvent.ModifierFlags, characters: String?) -> WindowChord? {
        let mods = modifiers.intersection([.command, .option, .control, .shift])
        guard let c = characters?.lowercased() else { return nil }
        if mods == [.command, .shift], c == "z" { return .edit(Selector(("redo:"))) }
        guard mods == .command else { return nil }
        switch c {
        case "w": return .close
        case "m": return .minimize
        case "q": return .quit
        case "a": return .edit(#selector(NSText.selectAll(_:)))
        case "c": return .edit(#selector(NSText.copy(_:)))
        case "v": return .edit(#selector(NSText.paste(_:)))
        case "x": return .edit(#selector(NSText.cut(_:)))
        case "z": return .edit(Selector(("undo:")))
        default: return nil
        }
    }
}

@MainActor
final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The views first: the hotkey recorder takes every chord while it is listening.
        if super.performKeyEquivalent(with: event) { return true }
        guard event.type == .keyDown,
              let chord = WindowChord.chord(modifiers: event.modifierFlags, characters: event.charactersIgnoringModifiers)
        else { return false }
        switch chord {
        case .close: performClose(nil)
        case .minimize: performMiniaturize(nil)
        case .quit: NSApp.terminate(nil)
        case .edit(let action): return NSApp.sendAction(action, to: nil, from: self)
        }
        return true
    }
}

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

/// Opens the settings window: the status menu's "Settings…" and Command-comma
/// in the panel call `showSettings`, "Manage Index…" calls `showIndexManagement`.
///
/// Nothing is built until the window is first asked for. Each time it opens
/// its tabs are made afresh, so they show what is registered and saved now.
@MainActor
final class SettingsWindowPresenter: NSObject, SettingsPresenter, NSWindowDelegate {
    private let registrar: ModuleRegistrar
    private let launchAtLogin: any LaunchAtLoginService
    private let chooser: any FolderChooser
    private var window: SettingsWindow?
    private var tabController: SettingsTabViewController?
    private var previewCache: [String: CGImage] = [:]
    /// The registrar's token for hearing that a module's page changed, while the tabs exist.
    private var paneObserver: Int?

    init(registrar: ModuleRegistrar, launchAtLogin: any LaunchAtLoginService, chooser: any FolderChooser) {
        self.registrar = registrar
        self.launchAtLogin = launchAtLogin
        self.chooser = chooser
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0-dev"
    }

    /// The tabs for what is registered right now. Services are looked up here,
    /// when the window opens, never while modules are still registering.
    func makeTabs(version: String, icon: NSImage?, keyName: @escaping (Int) -> String) -> [SettingsTabViewController.Tab] {
        let catalog = registrar.service(ThemeCatalog.self)
        previewCache = [:]
        let general = GeneralPaneViewController(services: .init(
            store: registrar.settings,
            hotkey: registrar.service(HotkeyStatusSource.self),
            themes: catalog,
            launchAtLogin: launchAtLogin,
            keyName: keyName,
            themePreview: { [weak self] name in
                if let cached = self?.previewCache[name] { return cached }
                guard let theme = ThemePreview.theme(named: name, in: catalog), let image = ThemePreview.image(for: theme) else { return nil }
                self?.previewCache[name] = image
                return image
            }))
        let index = IndexPaneViewController(services: .init(
            store: registrar.settings,
            indexStatus: { [registrar] in registrar.service(IndexStatusSource.self) },
            chooser: chooser,
            clock: registrar.clock,
            home: NSHomeDirectory(),
            locale: .current))
        var tabs: [SettingsTabViewController.Tab] = [
            .init(id: SettingsTabViewController.generalID, symbol: "gearshape", controller: general),
            .init(id: SettingsTabViewController.indexID, symbol: "folder.badge.gearshape", controller: index),
        ]
        let panes = CommandsModel.panes(settingsPanes: registrar.settingsPanes, menuCommands: registrar.menuCommands)
        if let paneObserver { registrar.removeSettingsPaneObserver(paneObserver) }
        paneObserver = nil
        if !panes.isEmpty {
            let commands = CommandsPaneViewController(panes: panes)
            tabs.append(.init(id: SettingsTabViewController.commandsID, symbol: "command", controller: commands))
            // A page whose content changes by itself (rates updated, a command failed) is redrawn while it shows.
            paneObserver = registrar.observeSettingsPanes { [weak commands] id in commands?.paneDidChange(id) }
        }
        tabs.append(.init(id: SettingsTabViewController.aboutID, symbol: "info.circle",
                          controller: AboutPaneViewController(version: version, icon: icon)))
        return tabs
    }

    // MARK: SettingsPresenter

    func showSettings() { show(tab: nil) }

    func showIndexManagement() { show(tab: SettingsTabViewController.indexID) }

    /// The one place Monocle makes itself the active application: a settings
    /// window is an ordinary window and needs the keyboard.
    private func show(tab: String?) {
        if let window, window.isVisible || window.isMiniaturized, let tabController {
            if let tab { tabController.select(tab: tab) }
            if window.isMiniaturized { window.deminiaturize(nil) }
        } else {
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
        let old = tabController
        tabController = nil
        if let paneObserver { registrar.removeSettingsPaneObserver(paneObserver) }
        paneObserver = nil
        for tab in old?.tabs ?? [] {
            (tab.controller as? GeneralPaneViewController)?.deactivate()
            (tab.controller as? IndexPaneViewController)?.deactivate()
        }
        // Monocle has no other window to be active for: the app the user was in gets the keyboard back.
        NSApp.deactivate()
    }
}
