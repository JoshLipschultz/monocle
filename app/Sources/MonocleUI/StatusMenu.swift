import AppKit
import AVFoundation
import UniformTypeIdentifiers
import MonocleCore

/// What the status-bar menu shows. Plain values, so the menu is built and tested without a status bar.
public struct StatusMenuModel {
    /// The active shortcut, shown beside Show Launcher as any menu shows a shortcut; nil when
    /// none is active or the key cannot be shown in a menu.
    public var launcherShortcut: (key: String, modifiers: NSEvent.ModifierFlags)?
    public var themeNames: [String]
    public var currentTheme: String
    /// Extra commands from modules.
    public var moduleCommands: [String]
    /// One entry per module command: true or false draws or omits a tick, nil means the command has no state.
    public var moduleCommandStates: [Bool?]
    /// What is wrong right now, in plain words, one line each (the shortcut is taken by another
    /// app, a settings value was bad, a theme file could not be read). Empty when all is well:
    /// the menu then holds commands only.
    public var problems: [String]
    /// There is a window for the index and the keywords: "Index & Keywords…" (Option-Command-I)
    /// is offered.
    public var hasIndexManagement: Bool
    /// "Relaunch to Update (build 214)" while the bundle on disk is newer than the running app
    /// (`UpdateCoordinator.menuTitle`); nil hides the item.
    public var updateTitle: String?

    public init(launcherShortcut: (key: String, modifiers: NSEvent.ModifierFlags)? = nil, themeNames: [String],
                currentTheme: String, moduleCommands: [String] = [], moduleCommandStates: [Bool?] = [],
                problems: [String] = [], hasIndexManagement: Bool = false, updateTitle: String? = nil) {
        self.updateTitle = updateTitle
        self.launcherShortcut = launcherShortcut
        self.themeNames = themeNames
        self.currentTheme = currentTheme
        self.moduleCommands = moduleCommands
        self.moduleCommandStates = moduleCommandStates
        self.problems = problems
        self.hasIndexManagement = hasIndexManagement
    }
}

/// Builds the menu and routes its commands to closures.
///
/// Top to bottom: Show Launcher (with the shortcut), any problem lines, then Theme, Settings…
/// (Command-comma), Index & Keywords… (Option-Command-I, when a settings window can show it),
/// Rescan Apps and Files, the modules' commands,
/// About Monocle (with Relaunch to Update under it while a newer build is on disk) and Quit
/// Monocle. Holding Option turns the rescan into Show Timing Summary, which is for
/// measuring, not for every day (`Monocle --timing-report` prints the same).
@MainActor
public final class StatusMenuController: NSObject, NSMenuDelegate {
    /// What it reloads: the applications, the file index and every other provider's data.
    /// (The File Search tab's own button, under the folder list, stays "Rescan Now".)
    public static let rescanTitle = "Rescan Apps and Files"
    /// The Index & Keywords window: Folders, Search Engines, Keywords (SPEC 16, 18).
    public static let indexAndKeywordsTitle = "Index & Keywords…"
    /// Its key equivalent, shown in the menu and also handled by the launcher panel (`PanelChord`).
    public static let indexAndKeywordsKey = (key: "i", modifiers: NSEvent.ModifierFlags([.option, .command]))
    public static let timingTitle = "Show Timing Summary"

    public var model: () -> StatusMenuModel
    public var onShowLauncher: () -> Void = {}
    public var onPickTheme: (String) -> Void = { _ in }
    public var onSettings: () -> Void = {}
    public var onManageIndex: () -> Void = {}
    public var onReindex: () -> Void = {}
    public var onShowTimingSummary: () -> Void = {}
    public var onModuleCommand: (Int) -> Void = { _ in }
    public var onAbout: () -> Void = {}
    public var onRelaunchToUpdate: () -> Void = {}
    public var onQuit: () -> Void = {}
    private var statusItem: NSStatusItem?

    public init(model: @escaping () -> StatusMenuModel) {
        self.model = model
    }

    /// Puts the item in the menu bar. Only the app calls this.
    public func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = StatusMenuController.glyph()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        populate(menu)
    }

    public func menuNeedsUpdate(_ menu: NSMenu) { populate(menu) }

    /// The menu-bar glyph's file in the app's Resources: the design's vector glyph (concept A,
    /// SPEC 18), 18 x 18 pt, black on transparency. `scripts/make_app.sh` copies it from
    /// `Resources/`.
    public static let glyphResource = (name: "MonocleTemplate", extension: "pdf")

    /// The menu-bar glyph: a monocle (a lens ring and its bead chain), as a template image so the
    /// menu bar colours it. Not the system's magnifying glass, which reads as Spotlight. The
    /// app's bundled `MonocleTemplate.pdf` when there is one; otherwise (tests, `swift run`) the
    /// same shape drawn here.
    public static func glyph(in bundle: Bundle = .main) -> NSImage {
        if let url = bundle.url(forResource: glyphResource.name, withExtension: glyphResource.extension),
           let image = glyph(contentsOf: url) { return image }
        return drawnGlyph()
    }

    /// The glyph read from a file, sized to 18 x 18 pt and marked as a template; nil when the
    /// file is missing or not an image.
    public static func glyph(contentsOf url: URL) -> NSImage? {
        guard let image = NSImage(contentsOf: url), image.isValid else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        image.accessibilityDescription = "Monocle"
        return image
    }

    /// The glyph drawn in code: the fallback when the bundle has no file for it.
    public static func drawnGlyph() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let ring = NSBezierPath(ovalIn: NSRect(x: 1.75, y: 5.75, width: 10.5, height: 10.5))
            ring.lineWidth = 1.6
            NSColor.black.setStroke()
            ring.stroke()
            // The chain: three beads from the rim's lower right, and the clip.
            for (x, y, d) in [(12.2, 5.0, 1.7), (13.6, 3.5, 1.7), (15.0, 2.0, 1.7)] as [(CGFloat, CGFloat, CGFloat)] {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: x - d / 2, y: y - d / 2, width: d, height: d)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Monocle"
        return image
    }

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
        // P12: the order of Apple's status menus. About first; Show Launcher (and any problem under
        // it); the modules' switches; Theme, Settings…, Index & Keywords… and Rescan together; Quit last.
        _ = command("About Monocle", #selector(about))
        // Where a Mac app's "Check for Updates…" goes: under About.
        if let update = m.updateTitle { _ = command(update, #selector(relaunchToUpdate)) }
        menu.addItem(.separator())
        let show = command("Show Launcher", #selector(showLauncher))
        if let shortcut = m.launcherShortcut {
            show.keyEquivalent = shortcut.key
            show.keyEquivalentModifierMask = shortcut.modifiers
        }
        for p in m.problems.prefix(5) { info(p) }
        menu.addItem(.separator())
        if !m.moduleCommands.isEmpty {
            for (i, title) in m.moduleCommands.enumerated() {
                let item = command(title, #selector(moduleCommand(_:)), tag: i)
                if m.moduleCommandStates.indices.contains(i), let on = m.moduleCommandStates[i] { item.state = on ? .on : .off }
            }
            menu.addItem(.separator())
        }

        let themeParent = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        let themes = NSMenu(title: "Theme")
        for (i, name) in m.themeNames.enumerated() {
            let item = command(name, #selector(pickTheme(_:)), tag: i, to: themes)
            item.representedObject = name
            item.state = name.caseInsensitiveCompare(m.currentTheme) == .orderedSame ? .on : .off
        }
        themeParent.submenu = themes
        menu.addItem(themeParent)
        let settingsItem = command("Settings…", #selector(settings))
        settingsItem.keyEquivalent = ","
        settingsItem.keyEquivalentModifierMask = [.command]
        if m.hasIndexManagement {
            let index = command(StatusMenuController.indexAndKeywordsTitle, #selector(manageIndex))
            index.keyEquivalent = StatusMenuController.indexAndKeywordsKey.key
            index.keyEquivalentModifierMask = StatusMenuController.indexAndKeywordsKey.modifiers
        }
        _ = command(StatusMenuController.rescanTitle, #selector(reindex))
        // The same place in the menu while Option is held.
        let timingItem = command(StatusMenuController.timingTitle, #selector(timing))
        timingItem.isAlternate = true
        timingItem.keyEquivalentModifierMask = [.option]
        menu.addItem(.separator())
        let quitItem = command("Quit Monocle", #selector(quit))
        quitItem.keyEquivalent = "q"
        quitItem.keyEquivalentModifierMask = [.command]
    }

    @objc private func showLauncher() {
        // Let the menu finish closing first, otherwise it takes key status straight back.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onShowLauncher() } }
    }
    @objc private func pickTheme(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String { onPickTheme(name) }
    }
    @objc private func settings() { onSettings() }
    @objc private func relaunchToUpdate() { onRelaunchToUpdate() }
    @objc private func manageIndex() { onManageIndex() }
    @objc private func reindex() { onReindex() }
    @objc private func timing() { onShowTimingSummary() }
    @objc private func moduleCommand(_ sender: NSMenuItem) { onModuleCommand(sender.tag) }
    @objc private func about() { onAbout() }
    @objc private func quit() { onQuit() }
}

/// A plain window with monospaced text: the timing summary. A `ChordWindow`, so Command-W
/// closes it and Command-A and Command-C work on its text without a menu bar.
@MainActor
public final class TextWindowController: NSObject {
    private var window: NSWindow?
    private let textView = NSTextView()

    public override init() { super.init() }

    public func show(title: String, text: String) {
        if window == nil {
            let w = ChordWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 460),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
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
        window?.makeFirstResponder(textView)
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
                if let error { Log.line("open failed: \(SystemActionHost.describe(error))") }
            }
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    public func open(_ url: URL, withApplicationAt appURL: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { Log.line("open failed: \(SystemActionHost.describe(error))") }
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

    /// The system's Quick Look panel, in this process, beside the launcher as in Finder: the
    /// launcher stays open and keeps the keyboard, so Space closes the preview, the arrows move
    /// it to the next row, and Escape closes it first. It finds its controller the documented way,
    /// through the responder chain (`QuickLookController`, put after NSApp).
    public func quickLook(_ url: URL) {
        quickLook.show([url])
    }
    public var isQuickLookShown: Bool { quickLook.isShown }
    public func closeQuickLook() { quickLook.close() }
    private let quickLook = QuickLookController()

    @discardableResult
    public func moveToTrash(_ url: URL) -> Bool {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return true
        } catch {
            Log.line("move to trash failed: \(SystemActionHost.describe(error))")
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

    // Filing (Move to…, Copy to…, Make Alias in…): FileManager through `FilingCore`, with the
    // real Trash for a replaced item and for undoing a copy or an alias.
    private let filing = FilingCore { url in
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        // Without where it went, an Undo could not bring it back: a Replace stops here instead.
        guard let place = trashed as URL? else { throw CocoaError(.fileNoSuchFile) }
        return place
    }

    public func filingState(of sources: [URL], in folder: URL) -> FilingState? { filing.state(of: sources, in: folder) }
    public func moveItems(_ items: [FilingItem], to folder: URL,
                          progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult {
        logged(filing.move(items, to: folder, progress: progress))
    }
    public func copyItems(_ items: [FilingItem], to folder: URL,
                          progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult {
        logged(filing.copy(items, to: folder, progress: progress))
    }
    public func makeAlias(_ items: [FilingItem], in folder: URL) -> FilingResult { logged(filing.file(.alias, items, into: folder)) }
    public func undoFiling(_ record: FilingRecord) -> FilingFailure? {
        let failure = filing.undo(record)
        if failure != nil { Log.line("filing: undo failed") }
        return failure
    }

    /// Notes a failure in the log without its names (`Log.line` never holds names from the user's folders).
    private func logged(_ result: FilingResult) -> FilingResult {
        if case .failed(let failure) = result {
            Log.line("filing: failed (\(failure.logLabel))")
        }
        return result
    }

    // MARK: Held text (design/WAVE6.md "text-actions")

    private let largeType = LargeTypeController()
    private var speech: SpeechPlayer?

    /// On the screen the launcher is on (the key window's while the action runs), shown once
    /// the launcher's hide has run, so the hide cannot take the keyboard back from it.
    public func showLargeType(_ text: String) {
        let screen = NSScreen.main
        DispatchQueue.main.async { [largeType] in largeType.show(text, on: screen) }
    }

    /// The voice and rate chosen in System Settings > Accessibility > Spoken Content read the
    /// text. It stops when any of Monocle's windows becomes key (the launcher shown again) or
    /// another Speak starts; the player is let go once it ends, either way.
    public func speak(_ text: String) {
        speech?.stop()
        speech = nil
        let player = SpeechPlayer(text: text)
        player.onFinish = { [weak self, weak player] in
            if let self, self.speech === player { self.speech = nil }
        }
        speech = player
    }

    /// The system Save panel, starting on the Desktop with the suggested name; the file is
    /// written as UTF-8 only once a place is chosen. Monocle comes forward for the panel, as any
    /// app does for its own Save dialog, and afterwards (saved, cancelled or failed) the app the
    /// user was working in comes back to the front: Monocle has no window to leave them in. A
    /// failed write is shown as an alert, so the user knows the file is not there.
    public func saveText(_ text: String, suggestedName: String) {
        // The launcher's panel does not activate Monocle, so the front app now is the user's.
        let previous = NSWorkspace.shared.frontmostApplication
        DispatchQueue.main.async {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = suggestedName
            panel.allowedContentTypes = [.plainText]
            panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            NSApp.activate()
            defer {
                if let previous, previous.processIdentifier != ProcessInfo.processInfo.processIdentifier { previous.activate() }
            }
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do { try Data(text.utf8).write(to: url, options: .atomic) } catch {
                Log.line("save text failed: \(SystemActionHost.describe(error))")
                NSAlert(error: error).runModal()
            }
        }
    }

    /// An error for the log: its domain and code only. Foundation's descriptions of file errors
    /// name the item, and the log never holds names from the user's folders (`Log.line`).
    nonisolated static func describe(_ error: any Error) -> String {
        let e = error as NSError
        return "\(e.domain) \(e.code)"
    }
}

/// One reading by the user's Spoken Content voice, stopped when any of Monocle's windows becomes
/// key. When it finishes it removes its observer and tells its owner, so nothing outlives it.
@MainActor
final class SpeechPlayer: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var observer: (any NSObjectProtocol)?
    /// Called once the reading ends, finished or stopped.
    var onFinish: (@MainActor () -> Void)?

    init(text: String) {
        super.init()
        synthesizer.delegate = self
        let utterance = AVSpeechUtterance(string: text)
        // The voice and rate from System Settings > Accessibility > Spoken Content.
        utterance.prefersAssistiveTechnologySettings = true
        synthesizer.speak(utterance)
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        // AVSpeechSynthesizer calls its delegate on the main thread.
        MainActor.assumeIsolated { ended() }
    }

    /// Stopped (the launcher shown again) is reported as a cancel, not a finish: the owner lets
    /// go of the player, and the held text in its utterance, either way.
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        MainActor.assumeIsolated { ended() }
    }

    private func ended() {
        stop()
        onFinish?()
        onFinish = nil
    }
}

/// The controller and data source of the system's `QLPreviewPanel`. QuickLookUI is loaded the
/// first time (not linked: it brings the Contacts frameworks with it, which nothing else in
/// Monocle needs), so the panel's informal protocols are implemented by selector name.
@MainActor
final class QuickLookController: NSResponder {
    private var urls: [URL] = []
    private weak var panel: NSPanel?

    /// Shows `urls`, or shows them in the panel already up. The panel floats beside the launcher
    /// without taking the keyboard from it (ordered front, never made key), so Monocle need not
    /// activate and the app in front stays in front.
    func show(_ urls: [URL]) {
        self.urls = urls
        guard let panel = QuickLookController.sharedPanel() else { return Log.line("quick look failed: no preview panel") }
        self.panel = panel
        // At the end of every responder chain, so the panel finds this controller from the key window.
        if NSApp.nextResponder !== self {
            nextResponder = NSApp.nextResponder
            NSApp.nextResponder = self
        }
        if panel.isVisible {
            _ = panel.perform(NSSelectorFromString("reloadData"))
            return
        }
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
        _ = panel.perform(NSSelectorFromString("updateController"))
        panel.orderFrontRegardless()
        // Should the panel not have found this controller in the chain, give it the item
        // directly rather than show an empty panel.
        if (panel.value(forKey: "currentController") as AnyObject?) !== self {
            panel.setValue(self, forKey: "dataSource")
        }
        _ = panel.perform(NSSelectorFromString("reloadData"))
    }

    var isShown: Bool { panel?.isVisible ?? false }

    func close() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        urls = []
    }

    static func sharedPanel() -> NSPanel? {
        if NSClassFromString("QLPreviewPanel") == nil {
            _ = Bundle(path: "/System/Library/Frameworks/QuickLookUI.framework")?.load()
        }
        guard let type = NSClassFromString("QLPreviewPanel") as? NSObject.Type else { return nil }
        let shared = NSSelectorFromString("sharedPreviewPanel")
        guard type.responds(to: shared) else { return nil }
        return type.perform(shared)?.takeUnretainedValue() as? NSPanel
    }

    // MARK: QLPreviewPanelController

    @objc(acceptsPreviewPanelControl:)
    func acceptsPreviewPanelControl(_ panel: NSPanel?) -> Bool { !urls.isEmpty }

    @objc(beginPreviewPanelControl:)
    func beginPreviewPanelControl(_ panel: NSPanel?) {
        panel?.setValue(self, forKey: "dataSource")
        _ = panel?.perform(NSSelectorFromString("reloadData"))
    }

    @objc(endPreviewPanelControl:)
    func endPreviewPanelControl(_ panel: NSPanel?) {
        panel?.setValue(nil, forKey: "dataSource")
    }

    // MARK: QLPreviewPanelDataSource (a file URL is a preview item)

    @objc(numberOfPreviewItemsInPreviewPanel:)
    func numberOfPreviewItems(in panel: NSPanel?) -> Int { urls.count }

    @objc(previewPanel:previewItemAtIndex:)
    func previewItem(in panel: NSPanel?, at index: Int) -> NSURL? {
        urls.indices.contains(index) ? urls[index] as NSURL : nil
    }
}
