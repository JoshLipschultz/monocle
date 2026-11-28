import AppKit
import MonocleCore

/// What the status-bar menu shows. Plain values, so the menu is built and tested without a status bar.
public struct StatusMenuModel {
    public var hotkeyLine: String
    public var themeNames: [String]
    public var currentTheme: String
    /// Extra commands from modules.
    public var moduleCommands: [String]
    /// One entry per module command: true or false draws or omits a tick, nil means the command has no state.
    public var moduleCommandStates: [Bool?]
    /// Problems worth showing (bad settings values, theme files).
    public var problems: [String]
    /// A settings module is registered: "Manage Index…" is offered.
    public var hasIndexManagement: Bool

    public init(hotkeyLine: String, themeNames: [String], currentTheme: String, moduleCommands: [String] = [],
                moduleCommandStates: [Bool?] = [], problems: [String] = [], hasIndexManagement: Bool = false) {
        self.hotkeyLine = hotkeyLine
        self.themeNames = themeNames
        self.currentTheme = currentTheme
        self.moduleCommands = moduleCommands
        self.moduleCommandStates = moduleCommandStates
        self.problems = problems
        self.hasIndexManagement = hasIndexManagement
    }
}

/// Builds the menu and routes its commands to closures.
@MainActor
public final class StatusMenuController: NSObject, NSMenuDelegate {
    public var model: () -> StatusMenuModel
    public var onShowLauncher: () -> Void = {}
    public var onPickTheme: (String) -> Void = { _ in }
    public var onSettings: () -> Void = {}
    public var onManageIndex: () -> Void = {}
    public var onReindex: () -> Void = {}
    public var onShowTimingSummary: () -> Void = {}
    public var onModuleCommand: (Int) -> Void = { _ in }
    public var onQuit: () -> Void = {}
    private var statusItem: NSStatusItem?

    public init(model: @escaping () -> StatusMenuModel) {
        self.model = model
    }

    /// Puts the item in the menu bar. Only the app calls this.
    public func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "magnifyingglass.circle", accessibilityDescription: "Monocle")
        image?.isTemplate = true
        item.button?.image = image
        if image == nil { item.button?.title = "M" }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        populate(menu)
    }

    public func menuNeedsUpdate(_ menu: NSMenu) { populate(menu) }

    /// The whole menu, rebuilt each time it opens.
    public func populate(_ menu: NSMenu) {
        menu.removeAllItems()
        let m = model()
        func info(_ title: String) {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
        }
        func command(_ title: String, _ action: Selector, tag: Int = 0, to target: NSMenu? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.tag = tag
            (target ?? menu).addItem(i)
            return i
        }
        info("Monocle")
        info(m.hotkeyLine)
        for p in m.problems.prefix(5) { info("⚠︎ " + p) }
        _ = command("Show Launcher", #selector(showLauncher))
        menu.addItem(.separator())

        let themeParent = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        let themes = NSMenu(title: "Theme")
        for (i, name) in m.themeNames.enumerated() {
            let item = command(name, #selector(pickTheme(_:)), tag: i, to: themes)
            item.representedObject = name
            item.state = name == m.currentTheme ? .on : .off
        }
        themeParent.submenu = themes
        menu.addItem(themeParent)
        let settingsItem = command("Settings…", #selector(settings))
        settingsItem.keyEquivalent = ","
        settingsItem.keyEquivalentModifierMask = [.command]
        if m.hasIndexManagement { _ = command("Manage Index…", #selector(manageIndex)) }
        _ = command("Reindex", #selector(reindex))
        _ = command("Show Timing Summary", #selector(timing))
        if !m.moduleCommands.isEmpty {
            menu.addItem(.separator())
            for (i, title) in m.moduleCommands.enumerated() {
                let item = command(title, #selector(moduleCommand(_:)), tag: i)
                if m.moduleCommandStates.indices.contains(i), let on = m.moduleCommandStates[i] { item.state = on ? .on : .off }
            }
        }
        menu.addItem(.separator())
        _ = command("Quit Monocle", #selector(quit))
    }

    @objc private func showLauncher() {
        // Let the menu finish closing first, otherwise it takes key status straight back.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onShowLauncher() } }
    }
    @objc private func pickTheme(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String { onPickTheme(name) }
    }
    @objc private func settings() { onSettings() }
    @objc private func manageIndex() { onManageIndex() }
    @objc private func reindex() { onReindex() }
    @objc private func timing() { onShowTimingSummary() }
    @objc private func moduleCommand(_ sender: NSMenuItem) { onModuleCommand(sender.tag) }
    @objc private func quit() { onQuit() }
}

/// A plain window with monospaced text: the timing summary.
@MainActor
public final class TextWindowController: NSObject {
    private var window: NSWindow?
    private let textView = NSTextView()

    public override init() { super.init() }

    public func show(title: String, text: String) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 460),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
            w.isReleasedWhenClosed = false
            let scroll = NSScrollView(frame: w.contentLayoutRect)
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autoresizingMask = [.width, .height]
            textView.isEditable = false
            textView.isRichText = false
            textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            textView.textContainerInset = NSSize(width: 10, height: 10)
            textView.autoresizingMask = [.width]
            textView.isHorizontallyResizable = true
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            scroll.documentView = textView
            w.contentView = scroll
            w.center()
            window = w
        }
        window?.title = title
        textView.string = text
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

/// The real side effects of actions: NSWorkspace and the general pasteboard.
/// Tests never construct this; they use a recording host.
@MainActor
public final class SystemActionHost: ActionHost {
    public var ranker: any Ranker

    public init(ranker: any Ranker) { self.ranker = ranker }

    public func open(_ url: URL) {
        if url.pathExtension.lowercased() == "app" {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error { Log.line("open failed: \(error.localizedDescription)") }
            }
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    public func open(_ url: URL, withApplicationAt appURL: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { Log.line("open failed: \(error.localizedDescription)") }
        }
    }

    public func openURL(_ url: URL) { NSWorkspace.shared.open(url) }

    public func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    public func copyToPasteboard(_ string: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(string, forType: .string)
    }

    public func copyFile(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
    }

    /// Quick Look through the system's `qlmanage -p`, so no preview panel has to live in this process.
    public func quickLook(_ url: URL) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        task.arguments = ["-p", url.path]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { Log.line("quick look failed: \(error.localizedDescription)") }
    }

    @discardableResult
    public func moveToTrash(_ url: URL) -> Bool {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return true
        } catch {
            Log.line("move to trash failed: \(error.localizedDescription)")
            return false
        }
    }

    private func running(at url: URL) -> [NSRunningApplication] {
        let target = url.resolvingSymlinksInPath().standardizedFileURL
        return NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == target
        }
    }

    public func isApplicationRunning(at url: URL) -> Bool { !running(at: url).isEmpty }

    /// The default application first, then the others Launch Services lists.
    public func applications(toOpen url: URL) -> [URL] {
        var out: [URL] = []
        if let preferred = NSWorkspace.shared.urlForApplication(toOpen: url) { out.append(preferred) }
        for app in NSWorkspace.shared.urlsForApplications(toOpen: url) where !out.contains(app) { out.append(app) }
        return out
    }

    public func quitApplication(at url: URL) {
        for app in running(at: url) { app.terminate() }
    }

    public func hideApplication(at url: URL) {
        for app in running(at: url) { app.hide() }
    }

    public func forceQuitApplication(at url: URL) {
        for app in running(at: url) { app.forceTerminate() }
    }

    /// Finder's Get Info. Needs the user's permission to control Finder the first time.
    public func showInfo(_ url: URL) {
        let escaped = url.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "tell application \"Finder\"\nactivate\nopen information window of (POSIX file \"\(escaped)\" as alias)\nend tell"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if error != nil { Log.line("show info failed") }
    }
}
