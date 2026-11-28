import AppKit
import MonocleCore
import MonocleUI

/// What providers may ask of the app.
@MainActor
final class AppProviderHost: ProviderHost {
    let storage: StorageRoot
    let clock: any MonocleClock
    private let store: SettingsStore
    var onProviderChange: ((ProviderID) -> Void)?
    var onPrewarm: (([ItemIcon]) -> Void)?

    init(storage: StorageRoot, store: SettingsStore, clock: any MonocleClock) {
        self.storage = storage
        self.store = store
        self.clock = clock
    }
    var settings: Settings { store.settings }
    func providerDidChange(_ id: ProviderID) { onProviderChange?(id) }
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
    private var menu: StatusMenuController!
    private let textWindow = TextWindowController()
    private var settingsObservation: SettingsStore.Observation?
    private var colourObserver: NSObjectProtocol?
    private var currentTheme = Theme.fallback

    init(storage: StorageRoot) {
        self.storage = storage
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let clock = SystemClock()
        settings = SettingsStore(storage: storage)
        for p in settings.settings.problems { Log.line("settings: \(p)") }
        timingLog = TimingLog(file: storage.timingLog)
        recorder = LatencyRecorder(log: timingLog, clock: clock)
        themes = ThemeStore(shippedDirectory: ThemeStore.locateShippedDirectory(), userDirectory: storage.themesDirectory)
        currentTheme = themes.theme(named: settings.settings.themeName)

        // Modules plug in here. A stub registers nothing.
        registrar = ModuleRegistrar(storage: storage, settings: settings, clock: clock)
        registrar.provide(ThemeCatalog.self, themes)
        registrar.provide(HotkeyStatusSource.self, hotkey)
        registrar.register(modules: allModules)

        let ranker = registrar.ranker ?? PassthroughRanker()
        pipeline = QueryPipeline(providers: registrar.providers, ranker: ranker)
        let icons = IconCache()
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        launcher = LauncherController(theme: currentTheme, visibleRows: settings.settings.visibleRowCount, scale: scale,
                                      pipeline: pipeline, actions: registrar.actions, icons: icons,
                                      actionHost: SystemActionHost(ranker: ranker), recorder: recorder, clock: clock)
        panel = PanelController(launcher: launcher, theme: currentTheme, recorder: recorder)

        providerHost = AppProviderHost(storage: storage, store: settings, clock: clock)
        providerHost.onProviderChange = { [weak self] _ in
            self?.pipeline.reloadKeywords()
            self?.launcher.indexChanged()
        }
        providerHost.onPrewarm = { icons.prewarm($0) }
        for provider in registrar.providers { provider.start(host: providerHost) }

        hotkey.onPress = { [weak self] entry, age in
            guard let self else { return }
            if self.hotkey.pressCount == 1 { Log.line("hotkey: first press received; delivery to this process is confirmed") }
            self.panel.toggle(handlerEntry: entry, eventAgeMs: age)
        }
        registerHotkey(settings.settings.hotkey)

        settingsObservation = settings.observe { [weak self] old, new in self?.settingsChanged(from: old, to: new) }
        // System-colour tokens follow the accent and contrast settings.
        colourObserver = NotificationCenter.default.addObserver(
            forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.panel.apply(theme: self.currentTheme)
                }
            }
        buildMenu()
        Log.line("ready: \(registrar.providers.count) provider(s), theme \(currentTheme.name), modules \(registrar.registeredModules.joined(separator: ", "))")
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkey.teardown()
        for provider in registrar?.providers ?? [] { provider.stop() }
        timingLog?.flushNow()
    }

    private func registerHotkey(_ chord: HotkeyChord) {
        let reg = hotkey.register(chord)
        Log.line("hotkey: \(reg.summary)")
        if reg.active == nil {
            Log.line("hotkey: NOT registered; use the status item to show the launcher")
        } else if reg.usedFallback {
            Log.line("hotkey: \(reg.requested) could not be registered, using \(reg.active!) instead")
        }
    }

    private func settingsChanged(from old: Settings, to new: Settings) {
        if old.hotkey != new.hotkey { registerHotkey(new.hotkey) }
        if old.themeName != new.themeName {
            currentTheme = themes.theme(named: new.themeName)
            panel.apply(theme: currentTheme)
        }
        if old.visibleRowCount != new.visibleRowCount { launcher.setVisibleRows(new.visibleRowCount) }
    }

    // MARK: Status menu

    private func buildMenu() {
        menu = StatusMenuController { [unowned self] in
            StatusMenuModel(hotkeyLine: self.hotkey.statusLine, themeNames: self.themes.themeNames,
                            currentTheme: self.currentTheme.name,
                            moduleCommands: self.registrar.menuCommands.map(\.title),
                            problems: self.settings.settings.problems + self.themes.themeProblems)
        }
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
            self.textWindow.show(title: "Monocle timing", text: text)
        }
        menu.onModuleCommand = { [unowned self] index in
            if self.registrar.menuCommands.indices.contains(index) { self.registrar.menuCommands[index].run() }
        }
        menu.onQuit = { NSApp.terminate(nil) }
        menu.install()
    }

    private func showSettings() {
        if let presenter = registrar.settingsPresenter {
            presenter.showSettings()
            return
        }
        // No settings window yet: show the file it would edit.
        settings.save()
        NSWorkspace.shared.activateFileViewerSelecting([storage.settingsFile])
    }
}
