import AppKit
import MonocleCore
import MonocleSelection
import MonocleUI

/// What providers may ask of the app.
@MainActor
final class AppProviderHost: ProviderHost {
    let storage: StorageRoot
    let clock: any MonocleClock
    private let store: SettingsStore
    var onIndexChange: ((ProviderID) -> Void)?
    var onKeywordsChange: ((ProviderID) -> Void)?
    var onPrewarm: (([ItemIcon]) -> Void)?

    init(storage: StorageRoot, store: SettingsStore, clock: any MonocleClock) {
        self.storage = storage
        self.store = store
        self.clock = clock
    }
    var settings: Settings { store.settings }
    func indexDidChange(_ id: ProviderID) { onIndexChange?(id) }
    func keywordsDidChange(_ id: ProviderID) { onKeywordsChange?(id) }
    func prewarmIcons(_ icons: [ItemIcon]) { onPrewarm?(icons) }
}

/// The composition root: builds the pieces, wires them and nothing else.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let storage: StorageRoot
    private var settings: SettingsStore!
    private var registrar: ModuleRegistrar!
    private var themes: ThemeStore!
    private var recorder: LatencyRecorder!
    private var timingLog: TimingLog!
    private var pipeline: QueryPipeline!
    private var launcher: LauncherController!
    private var panel: PanelController!
    private var providerHost: AppProviderHost!
    private let hotkey = HotkeyCenter()
    /// Press and hold the shortcut (SPEC 20). Nil only if its module is not registered.
    private var instantSend: InstantSendController?
    private var menu: StatusMenuController!
    /// A newer build of this bundle on disk: the menu item that relaunches into it and the idle header's line (SPEC 24, E).
    private var updates: UpdateCoordinator!
    /// The What's New line, once per edit of WHATSNEW.md.
    private var whatsNew: WhatsNewAnnouncer!
    private let textWindow = TextWindowController()
    private var settingsObservation: SettingsStore.Observation?
    private var colourObserver: NSObjectProtocol?
    private var appearanceObservation: NSKeyValueObservation?
    private var currentTheme = Theme.fallback

    init(storage: StorageRoot) {
        self.storage = storage
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let clock = SystemClock()
        // No settings file yet: this is the first launch (asked before anything can write one).
        let isFirstLaunch = !FileManager.default.fileExists(atPath: storage.settingsFile.path)
        settings = SettingsStore(storage: storage)
        for p in settings.settings.problems { Log.line("settings: \(p)") }
        timingLog = TimingLog(file: storage.timingLog)
        recorder = LatencyRecorder(log: timingLog, clock: clock)
        themes = ThemeStore(shippedDirectory: ThemeStore.locateShippedDirectory(), userDirectory: storage.themesDirectory)
        // The theme called "System" is System Light or System Dark, whichever the Mac is in.
        themes.systemIsDark = { NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
        currentTheme = themes.theme(named: settings.settings.themeName)

        // Modules plug in here. A stub registers nothing.
        registrar = ModuleRegistrar(storage: storage, settings: settings, clock: clock)
        registrar.provide(ThemeCatalog.self, themes)
        registrar.provide(HotkeyStatusSource.self, hotkey)
        registrar.register(modules: allModules)
        registerUpdates(isFirstLaunch: isFirstLaunch)

        // Providers in registration order, the ranker and the kind ranks the modules set.
        pipeline = registrar.makePipeline()
        let ranker = pipeline.ranker
        let icons = IconCache()
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        launcher = LauncherController(theme: currentTheme, visibleRows: settings.settings.visibleRowCount, scale: scale,
                                      pipeline: pipeline, actions: registrar.actions, icons: icons,
                                      actionHost: SystemActionHost(ranker: ranker), recorder: recorder, clock: clock)
        icons.prewarm([LauncherController.noResultsIcon])     // after the controller has set the icon size
        launcher.ask.handoff = registrar.service(AskHandoff.self)  // ASK HOOK: ask mode (MonocleUI/AskMode.swift)
        launcher.keepInput = settings.settings.keepInput                // SPEC 24: kept input, recent items
        launcher.showsRecentItems = settings.settings.showRecentItems
        panel = PanelController(launcher: launcher, theme: currentTheme, recorder: recorder)
        // The General tab's options (SPEC 18, 19); each re-applies the theme only if it differs from the default.
        panel.showsRowShortcuts = settings.settings.showRowShortcuts
        panel.panelMaterial = PanelMaterial(settings.settings.panelMaterial)
        panel.onShowSettings = { [weak self] in self?.showSettings() }
        panel.onShowIndexAndKeywords = { [weak self] in self?.showIndexAndKeywords() }
        panel.willShow = { [weak self] in self?.panelWillShow() }
        launcher.onAnnouncementShown = { [weak self] line in self?.announcementShown(line) }

        providerHost = AppProviderHost(storage: storage, store: settings, clock: clock)
        // An index change re-asks that one provider and keeps the selected row where it is;
        // a keyword change only re-reads the keyword table (it applies from the next keystroke).
        providerHost.onIndexChange = { [weak self] id in self?.launcher.indexChanged(id) }
        providerHost.onKeywordsChange = { [weak self] _ in self?.pipeline.reloadKeywords() }
        providerHost.onPrewarm = { icons.prewarm($0) }
        // Start handlers (stores of modules without a provider), then the providers.
        registrar.startAll(host: providerHost)
        // The learning store has loaded: the recent items, first made from nothing, are made again.
        launcher.refreshRecentItems()

        wireHotkey()
        registerHotkey(settings.settings.hotkey)
        wireClipboardHotkey()
        syncClipboardHotkey(isChange: false)

        settingsObservation = settings.observe { [weak self] old, new in self?.settingsChanged(from: old, to: new) }
        // System-colour tokens follow the accent and contrast settings.
        colourObserver = NotificationCenter.default.addObserver(
            forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.panel.apply(theme: self.currentTheme)
                }
            }
        // The Mac went from Light to Dark or back: a theme that follows it is resolved again.
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.systemAppearanceChanged() }
        }
        buildMenu()
        if isFirstLaunch { welcome() }
        Log.line("ready: \(registrar.providers.count) provider(s), theme \(currentTheme.name), modules \(registrar.registeredModules.joined(separator: ", "))")
    }

    /// The shortcut: a press shows (or hides) the panel exactly as it always has; holding it past
    /// the threshold also picks up what is selected in the app in front (Instant Send, SPEC 20).
    private func wireHotkey() {
        if let send = registrar.service(InstantSend.self) {
            let store = settings!
            let controller = InstantSendSystem.controller(send: send, panel: PanelInstantSendAdapter(panel: panel),
                                                          readsText: { InstantSendSettings.textFromOtherApps(store.settings) })
            instantSend = controller
            send.session.liveSubject = { [weak launcher] in launcher?.subject }
            panel.onDidHide = { [weak controller] in controller?.panelDidHide() }
            hotkey.onKeyStateLost = { [weak controller] in controller?.hotkeyKeyStateLost() }
            panel.isHolding = { [weak controller] in controller?.detector.isHolding ?? false }
        }
        hotkey.onEvent = { [weak self] event in
            guard let self else { return }
            switch event.kind {
            case .pressed:
                if self.hotkey.pressCount == 1 { Log.line("hotkey: first press received; delivery to this process is confirmed") }
                if let instantSend = self.instantSend {
                    instantSend.hotkeyPressed(handlerEntry: event.handlerEntry, eventAgeMs: event.eventAgeMs,
                                              eventTime: event.eventTime)
                } else {
                    self.panel.toggle(handlerEntry: event.handlerEntry, eventAgeMs: event.eventAgeMs)
                }
            case .released:
                self.instantSend?.hotkeyReleased(eventTime: event.eventTime)
            }
        }
    }

    // MARK: The Clipboard History shortcut

    /// A press of the second shortcut opens the launcher in the clipboard history, or hides it
    /// from there. Its own callback, never Instant Send's: a plain press, never a hold.
    private func wireClipboardHotkey() {
        guard let history = registrar.service(ClipboardHistorySource.self) else { return }
        hotkey.onClipboardPress = { [weak self] event in
            guard let self, history.isEnabled else { return }
            // The launcher's shortcut is down and its hold not yet decided: that press owns the panel.
            if self.instantSend?.detector.isHolding == true { return }
            if self.hotkey.clipboardPressCount == 1 { Log.line("clipboard hotkey: first press received") }
            // Nothing is read from the pasteboard before the first frame: the show's own look
            // (`launcherDidShow`) takes in a copy made just before the press, and the launcher
            // selects it as the first row.
            let chord = self.hotkey.clipboardHotkeyChord
            self.panel.toggle(scope: history.scope, handlerEntry: event.handlerEntry, eventAgeMs: event.eventAgeMs,
                              modifiers: FirstKeyNormalizer.flags(carbon: chord?.modifiers ?? 0))
        }
    }

    /// Registers the Clipboard History chord while the history is on, releases it while it is
    /// off, and tells the settings page what happened. Calls Carbon only when the chord asked
    /// for changes. A failed CHANGE goes back to the chord that was working, in settings.json too.
    private func syncClipboardHotkey(isChange: Bool) {
        guard let history = registrar.service(ClipboardHistorySource.self) else { return }
        let wanted = HotkeyCenter.wantedClipboardChord(setting: settings.settings.clipboardHotkey, historyEnabled: history.isEnabled)
        guard hotkey.syncClipboard(wanted) else { return }
        if let reg = hotkey.clipboardRegistration {
            Log.line("clipboard hotkey: \(reg.summary)")
            if isChange, let active = reg.active, active != reg.requested {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.settings.settings.clipboardHotkey == reg.requested,
                              self.hotkey.clipboardHotkeyChord == active else { return }
                        self.settings.update { $0.clipboardHotkey = active }
                    }
                }
            }
        } else {
            Log.line("clipboard hotkey: none registered")
        }
        history.hotkeyStatusDidChange()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkey.teardown()
        registrar?.stopAll()
        timingLog?.flushNow()
    }

    /// The first launch: nothing else tells a new user that Monocle is running or which keys open
    /// it. The Settings window opens on the shortcut and the theme, with one line saying what
    /// the shortcut is, and then offers file search and its folders. File search is off until
    /// the user clicks Done there (the modules were started with it off), so nothing of the
    /// user's has been read and macOS has asked for nothing by the time this window is up. The
    /// settings file is written so this happens once.
    private func welcome() {
        if !FileManager.default.fileExists(atPath: storage.settingsFile.path) { settings.save() }
        registrar.settingsPresenter?.showWelcome()
    }

    private func systemAppearanceChanged() {
        guard themes.isAutomatic(settings.settings.themeName) else { return }
        let theme = themes.theme(named: settings.settings.themeName)
        guard theme != currentTheme else { return }
        currentTheme = theme
        panel.apply(theme: theme)
    }

    /// `isChange`: the user just picked another chord (as opposed to launch).
    private func registerHotkey(_ chord: HotkeyChord, isChange: Bool = false) {
        let reg = hotkey.register(chord)
        Log.line("hotkey: \(reg.summary)")
        // Its Option, still held as the first letters are typed, is not applied to them.
        panel.hotkeyModifiers = FirstKeyNormalizer.flags(carbon: (reg.active ?? chord).modifiers)
        if reg.active == nil {
            Log.line("hotkey: NOT registered; use the status item to show the launcher")
        } else if let active = reg.active, active != reg.requested {
            Log.line("hotkey: \(reg.requested) could not be registered, using \(active) instead")
            // A failed CHANGE goes back to the chord that was working, and settings.json goes back with it
            // (the failure stays in the status menu). At launch the saved chord is left alone: whatever
            // holds it now may be gone next time.
            guard isChange else { return }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.settings.settings.hotkey == reg.requested, self.hotkey.activeChord == active else { return }
                    self.settings.update { $0.hotkey = active }
                }
            }
        }
    }

    private func settingsChanged(from old: Settings, to new: Settings) {
        if old.hotkey != new.hotkey, hotkey.activeChord != new.hotkey { registerHotkey(new.hotkey, isChange: true) }
        // The chord, the history's switch (a module setting) or the launcher's chord may have changed.
        syncClipboardHotkey(isChange: true)
        // The recorder and the line under it follow every change, also the write-back after a failed change.
        if old.hotkey != new.hotkey || old.clipboardHotkey != new.clipboardHotkey {
            registrar.service(ClipboardHistorySource.self)?.hotkeyStatusDidChange()
        }
        if old.themeName != new.themeName {
            currentTheme = themes.theme(named: new.themeName)
            panel.apply(theme: currentTheme)
        }
        if old.visibleRowCount != new.visibleRowCount { launcher.setVisibleRows(new.visibleRowCount) }
        if old.panelMaterial != new.panelMaterial { panel.panelMaterial = PanelMaterial(new.panelMaterial) }
        if old.showRowShortcuts != new.showRowShortcuts { panel.showsRowShortcuts = new.showRowShortcuts }
        if old.keepInput != new.keepInput { launcher.keepInput = new.keepInput }
        if old.showRecentItems != new.showRecentItems { launcher.showsRecentItems = new.showRecentItems }
        // `instantSendText` needs nothing here: Instant Send reads it at each hold.
    }

    // MARK: Updates and What's New (SPEC 24, E)

    /// The running bundle's build, read once: `Bundle.main` keeps the Info.plist it launched
    /// with, while the file on disk may already be a newer build's. Nil outside a stamped .app
    /// (`swift run`), which then never offers an update.
    private static var runningBuild: Int? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return BundleBuild.number(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    }

    /// The update offer, and What's New, read from the bundle now, before a rebuild can replace it.
    private func registerUpdates(isFirstLaunch: Bool) {
        updates = UpdateCoordinator(bundleURL: Bundle.main.bundleURL, runningBuild: AppDelegate.runningBuild,
                                    relauncher: DetachedRelauncher()) {
            // After the menu has closed.
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        updates.onFailure = { message in
            // Monocle is an agent app: it must come forward for its alert to be seen.
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = message
            alert.runModal()
        }
        let store = settings!
        whatsNew = WhatsNewAnnouncer(whatsNew: WhatsNew.load(from: .main), lastSeen: store.settings.lastSeenWhatsNew,
                                     isFirstLaunch: isFirstLaunch) { seen in
            // Written after the hide, never inside it.
            DispatchQueue.main.async { MainActor.assumeIsolated { _ = store.update { $0.lastSeenWhatsNew = seen } } }
        }
    }

    /// Before each show: a few stats of the bundle on disk (its build is read only when Info.plist
    /// changed), then the idle header's line: that a newer build is ready, else the What's New
    /// line until it has been seen (it waits while the update line takes its place).
    private func panelWillShow() {
        updates.refresh()
        launcher.announce(updates.headerHint ?? whatsNew.pendingLine)
    }

    /// The idle header drew `line` this show: if it was What's New, it has now been seen.
    private func announcementShown(_ line: String) {
        if line == whatsNew.pendingLine { whatsNew.markShown() }
    }

    // MARK: Status menu

    private func buildMenu() {
        menu = StatusMenuController { [unowned self] in
            // A hand edit of settings.json is picked up each time the menu opens.
            self.settings.reloadIfChangedOnDisk()
            self.updates.refresh()
            let keyName = KeyNames.currentLayout
            // The name the pop-up of the settings window would show as selected: the saved one
            // ("System" stays "System"), or the theme in use when the saved one is not installed.
            let saved = self.settings.settings.themeName
            let names = self.themes.themeNames
            let shown = names.first { $0.caseInsensitiveCompare(saved) == .orderedSame } ?? self.currentTheme.name
            return StatusMenuModel(launcherShortcut: self.hotkey.activeChord.flatMap { KeyNames.menuKeyEquivalent($0, keyName: keyName) },
                                   themeNames: names, currentTheme: shown,
                                   moduleCommands: self.registrar.menuCommands.map(\.title),
                                   moduleCommandStates: self.registrar.menuCommands.map { $0.isChecked?() },
                                   problems: (self.hotkey.problem { KeyNames.display($0, keyName: keyName) }.map { [$0] } ?? [])
                                       + self.settings.settings.problems + self.themes.themeProblems,
                                   // The Index & Keywords window has the search engines and the
                                   // keywords as well as the folders, so it is offered whenever
                                   // there is a settings window to show it.
                                   hasIndexManagement: self.registrar.settingsPresenter != nil,
                                   updateTitle: self.updates.menuTitle)
        }
        menu.onRelaunchToUpdate = { [unowned self] in self.updates.relaunch() }
        menu.onManageIndex = { [unowned self] in self.showIndexAndKeywords() }
        menu.onShowLauncher = { [unowned self] in self.panel.show(fromHotkey: false) }
        menu.onPickTheme = { [unowned self] name in self.settings.update { $0.themeName = name } }
        menu.onSettings = { [unowned self] in self.showSettings() }
        menu.onReindex = { [unowned self] in
            self.themes.reload()
            self.registrar.reindexAll()
        }
        menu.onShowTimingSummary = { [unowned self] in
            self.timingLog.flushNow()
            let text = self.recorder.summary() + "\n" + TimingReport.report(storage: self.storage)
            self.textWindow.show(title: "Timing Summary", text: text)
        }
        menu.onModuleCommand = { [unowned self] index in
            if self.registrar.menuCommands.indices.contains(index) { self.registrar.menuCommands[index].run() }
        }
        menu.onAbout = { [unowned self] in
            if let presenter = self.registrar.settingsPresenter {
                presenter.showAbout()
            } else {
                NSApp.activate()
                NSApp.orderFrontStandardAboutPanel(nil)
            }
        }
        menu.onQuit = { NSApp.terminate(nil) }
        menu.install()
    }

    /// Status menu > Index & Keywords… and Option-Command-I in the panel: the window opens on
    /// the page it showed last.
    private func showIndexAndKeywords() {
        registrar.settingsPresenter?.showIndexAndKeywords(page: nil)
    }

    private func showSettings() {
        if let presenter = registrar.settingsPresenter {
            presenter.showSettings()
            return
        }
        // No settings window yet: show the file it would edit. Edits made to it by hand are read
        // first, and the file is only written when it does not exist yet (never over an edit).
        settings.reloadIfChangedOnDisk()
        if !FileManager.default.fileExists(atPath: storage.settingsFile.path) { settings.save() }
        NSWorkspace.shared.activateFileViewerSelecting([storage.settingsFile])
    }
}
