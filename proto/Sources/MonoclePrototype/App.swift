import AppKit

/// Facts gathered once at start-up and copied into the self-test report.
struct StartupFacts {
    var readyMs: Double?
    var mainEntryMs: Double?
    var didFinishMs: Double?
    var hotkeyAndStatusMs: Double
    var indexMs: Double
    var controllerMs: Double
    var appCount: Int
    var memoryAtReady: (resident: Double, footprint: Double)
    var themesDirectory: String
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let options: Options
    private let mainEntryMs: Double?
    private let settings = Settings()
    private let metrics = Metrics()
    private let hotkey = Hotkey()
    private var themes = ThemeStore(explicitDir: nil)
    private var controller: LauncherController!
    private var registration: Hotkey.Registration?
    /// OSStatus of registering the same chord a second time on the same object (self-test).
    private var selfTestReregisterStatus: OSStatus?
    private var statusItem: NSStatusItem?
    private var scripted: Task<Void, Never>?
    private var colourObserver: NSObjectProtocol?

    init(options: Options, mainEntryMs: Double?) {
        self.options = options
        self.mainEntryMs = mainEntryMs
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let didFinishMs = ProcessFacts.msSinceProcessStart()
        themes = ThemeStore(explicitDir: options.themesDir)
        if let name = options.theme, themes.find(name) == nil {
            logLine("unknown theme \"\(name)\"; available: \(themes.themes.map(\.name).joined(separator: ", "))")
            exit(2)
        }
        // Launch arguments win and are never written back; saved choices apply only to normal runs.
        let saved = !options.isScripted
        let theme = themes.find(options.theme) ?? (saved ? themes.find(settings.theme) : nil) ?? themes.defaultTheme
        let focus = options.focus ?? (saved ? settings.focus : nil) ?? .nonActivating
        let list = options.list ?? (saved ? settings.list : nil) ?? .layers

        let t0 = nowSeconds()
        let apps = AppIndex.scan()
        let t1 = nowSeconds()
        controller = LauncherController(apps: apps, theme: theme, focus: focus, list: list, metrics: metrics)
        let t2 = nowSeconds()

        if options.snapshotDir == nil {
            Hotkey.onFire = { [weak self] entry, age in
                guard let self else { return }
                if Hotkey.pressCount == 1 { logLine("hotkey: first press received; delivery to this process is confirmed") }
                if let age { self.metrics.record("hotkey.event_to_handler", ms: age) }
                self.controller.toggle(handlerEntry: entry)
            }
            let saved = settings.hotkey
            if let problem = saved.problem { logLine("hotkey: \(problem); using \(saved.chord.description)") }
            let reg = hotkey.register(saved.chord, settingsProblem: saved.problem)
            registration = reg
            logLine("hotkey: \(reg.summary)")
            if reg.active == nil {
                logLine("hotkey: NOT registered; use the status item to show the panel")
            } else {
                if reg.fallback != nil {
                    logLine("hotkey: \(reg.requested.description) failed to register, using \(reg.active!.description) instead")
                }
                logLine("hotkey: OSStatus 0 is also returned when another app holds the same chord; "
                    + "the status menu shows whether a press has ever arrived")
            }
            if options.isScripted {
                // The self-test only needs the registration status. Holding the live
                // chord for the whole run would let a press toggle the panel mid-test
                // and keep the chord from the user's real launcher.
                selfTestReregisterStatus = hotkey.register(saved.chord).requestedStatus
                hotkey.unregister()
                logLine("hotkey: released again for the scripted run")
            }
        }
        // System-colour tokens follow the accent and contrast settings.
        colourObserver = NotificationCenter.default.addObserver(
            forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let c = self.controller else { return }
                    c.apply(theme: c.style.theme)
                }
            }
        buildStatusItem()

        // "Ready" = apps indexed, panel built, hotkey registered. Icons are still rendering.
        let facts = StartupFacts(readyMs: ProcessFacts.msSinceProcessStart(), mainEntryMs: mainEntryMs,
                                 didFinishMs: didFinishMs, hotkeyAndStatusMs: (nowSeconds() - t2) * 1000, indexMs: (t1 - t0) * 1000,
                                 controllerMs: (t2 - t1) * 1000, appCount: apps.count,
                                 memoryAtReady: ProcessFacts.memoryMB(),
                                 themesDirectory: themes.directory ?? "built-in fallback")
        logLine(String(format: "ready in %.1f ms (index %.1f ms, panel %.1f ms), %d apps, theme %@, list %@, focus %@",
                       facts.readyMs ?? -1, facts.indexMs, facts.controllerMs, apps.count,
                       theme.name, list.rawValue, focus.rawValue))

        if let out = options.selftestOut, let registration {
            let test = SelfTest(controller: controller, metrics: metrics, facts: facts,
                                registration: registration, reregisterStatus: selfTestReregisterStatus, outPath: out)
            scripted = Task { await test.run() }
        } else if let dir = options.snapshotDir {
            let shooter = Snapshotter(controller: controller, themes: themes, dir: dir)
            scripted = Task { await shooter.run() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkey.teardown()
        guard !options.isScripted else { return }
        metrics.logSummary()
        if let path = options.metricsOut {
            do {
                var hk = registration?.json ?? [:]
                hk["presses_received"] = Hotkey.pressCount
                hk["delivery_confirmed"] = Hotkey.pressCount > 0
                try writeJSON(["intervals_ms": metrics.summary(), "hotkey": hk], to: path)
            } catch {
                logLine("could not write \(path): \(error)")
            }
        }
    }

    // MARK: Status item

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "magnifyingglass.circle", accessibilityDescription: "Monocle prototype")
        image?.isTemplate = true
        item.button?.image = image
        if image == nil { item.button?.title = "M" }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        menuNeedsUpdate(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let chord = registration?.active?.description ?? "no hotkey"
        let header = NSMenuItem(title: "Monocle prototype (\(chord))", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if registration?.active != nil {
            // Registration succeeding does not show the chord reaches this app.
            let n = Hotkey.pressCount
            let delivery = NSMenuItem(
                title: n == 0 ? "\(chord) has not arrived yet: another app may hold it"
                              : "\(chord) received \(n) time\(n == 1 ? "" : "s")",
                action: nil, keyEquivalent: "")
            delivery.isEnabled = false
            menu.addItem(delivery)
        }
        menu.addItem(item("Show Launcher", #selector(showLauncher)))
        menu.addItem(.separator())

        func submenu(_ title: String, _ entries: [(title: String, value: String, on: Bool)], _ action: Selector) {
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for e in entries {
                let i = item(e.title, action)
                i.representedObject = e.value
                i.state = e.on ? .on : .off
                sub.addItem(i)
            }
            parent.submenu = sub
            menu.addItem(parent)
        }
        submenu("Theme", themes.themes.map { ($0.name, $0.name, $0.name == controller.style.theme.name) },
                #selector(pickTheme(_:)))
        submenu("Result List", ListKind.allCases.map { ($0.title, $0.rawValue, $0 == controller.listKind) },
                #selector(pickList(_:)))
        submenu("Focus Model", FocusModel.allCases.map { ($0.title, $0.rawValue, $0 == controller.focusModel) },
                #selector(pickFocus(_:)))
        menu.addItem(.separator())
        menu.addItem(item("Log Timing Summary", #selector(logTimings)))
        menu.addItem(item("Quit Monocle Prototype", #selector(quit)))
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        return i
    }

    @objc private func showLauncher() {
        // Let the menu finish closing first, otherwise it takes key status straight back.
        DispatchQueue.main.async { self.controller.show(handlerEntry: nowSeconds()) }
    }

    @objc private func pickTheme(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let theme = themes.find(name) else { return }
        controller.apply(theme: theme)
        settings.save(theme: theme.name)
    }

    @objc private func pickList(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let kind = ListKind(rawValue: raw) else { return }
        controller.setList(kind)
        settings.save(list: kind)
    }

    @objc private func pickFocus(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let model = FocusModel(rawValue: raw) else { return }
        controller.setFocusModel(model)
        settings.save(focus: model)
    }

    @objc private func logTimings() {
        metrics.logSummary()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
