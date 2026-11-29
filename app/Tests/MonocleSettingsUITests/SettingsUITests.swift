import AppKit
import XCTest
import MonocleCore
import MonocleUI
import MonocleTestSupport
@testable import MonocleSettingsUI

@MainActor
final class SettingsUIModuleTests: XCTestCase {
    func testRegistersAPresenterAndNothingElse() throws {
        let storage = TemporaryStorage.make("monocle-settingsui")
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage), clock: FixedClock(date: fixedNow))
        registrar.register(modules: [SettingsUIModule.self])
        XCTAssertTrue(SettingsUIModule.isImplemented)
        XCTAssertEqual(registrar.registeredModules, ["SettingsUI"])
        XCTAssertTrue(registrar.settingsPresenter is SettingsWindowPresenter)
        XCTAssertTrue(registrar.providers.isEmpty)
        XCTAssertTrue(registrar.menuCommands.isEmpty)
        XCTAssertTrue(registrar.settingsPanes.isEmpty)
        registrar.startAll(host: RecordingProviderHost(storage: storage))
        registrar.stopAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [], "registering writes nothing")
    }

    /// The tabs are made from what is registered when the window opens. (The window itself is never made in a test.)
    func testTabsFollowWhatIsRegistered() throws {
        let storage = TemporaryStorage.make("monocle-settingsui")
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage), clock: FixedClock(date: fixedNow))
        var opened: [URL] = []
        let presenter = SettingsWindowPresenter(registrar: registrar, launchAtLogin: FakeLogin(), chooser: FakeChooser(),
                                                openURL: { opened.append($0) })
        let bare = presenter.makeWelcome(keyName: KeyNames.usANSI)
        XCTAssertEqual(bare.model.steps, [.shortcut, .theme], "no file search: no folders to choose")
        bare.deactivate()
        var tabs = presenter.makeTabs(version: "1.2", icon: nil, keyName: KeyNames.usANSI)
        XCTAssertEqual(tabs.map(\.id), ["general"],
                       "About is a window of its own; no File Search tab without a file index, no Features tab when no module registered a page")
        XCTAssertEqual(tabs.map { $0.controller.title }, ["General"])
        XCTAssertFalse(presenter.hasIndex)

        // A page with nothing on it (a module whose settings do not apply yet) is no reason for a tab.
        registrar.add(settingsPane: SettingsPane(id: "E", title: "Nothing Yet", symbol: "star") { [] })
        tabs = presenter.makeTabs(version: "1.2", icon: nil, keyName: KeyNames.usANSI)
        XCTAssertEqual(tabs.map(\.id), ["general"])

        registrar.add(settingsPane: SettingsPane(id: "X", title: "Sample", symbol: "star") {
            [SettingsField(id: "on", label: "Sample switch", kind: .toggle, get: { .bool(true) })]
        })
        registrar.provide(ThemeCatalog.self, ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil))
        registrar.provide(IndexStatusSource.self, FakeIndex([]))
        tabs = presenter.makeTabs(version: "1.2", icon: nil, keyName: KeyNames.usANSI)
        XCTAssertTrue(presenter.hasIndex)
        XCTAssertEqual(tabs.map(\.id), ["general", "commands", "index"])
        XCTAssertEqual(tabs.map { $0.controller.title }, ["General", "Features", "File Search"])
        XCTAssertEqual((tabs[1].controller as? CommandsPaneViewController)?.panes.map(\.id), ["X"], "the empty page is left out")
        let general = try XCTUnwrap(tabs[0].controller as? GeneralPaneViewController)
        XCTAssertTrue(general.model.hasThumbnails, "the app's catalog is a ThemeStore: the thumbnails are drawn")
        XCTAssertNotNil(general.model.thumbnail("System"))
        for tab in tabs { XCTAssertNotNil(NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil), tab.symbol) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: WindowPlacement.file(in: storage).path))

        // The File Search tab is the switch and Manage Folders…; the Folders page of the Index &
        // Keywords window reaches System Settings through the presenter's hook and no other way.
        let index = try XCTUnwrap(tabs[2].controller as? IndexPaneViewController)
        XCTAssertEqual(IndexPaneViewController.manageTitle, "Manage Folders…")
        XCTAssertTrue(index.model.hasIndex)
        let services = presenter.indexKeywordsServices(window: { nil })
        let folders = FoldersPageModel(services: services.folders)
        XCTAssertTrue(opened.isEmpty)
        folders.openPrivacySettings()
        XCTAssertEqual(opened, [IndexPaneModel.filesAndFoldersURL])
        // Every tab is one width, so moving between them never moves the window sideways.
        XCTAssertEqual(PaneMetrics.featuresSize.width, PaneMetrics.formWidth)

        // With file search the first launch has three steps.
        let welcome = presenter.makeWelcome(keyName: KeyNames.usANSI)
        XCTAssertEqual(welcome.model.steps, [.shortcut, .folders, .theme])
        XCTAssertTrue(welcome.model.general.hotkeyNote.hasPrefix("Press ⌥Space anywhere"))
        welcome.deactivate()
        XCTAssertEqual(opened.count, 1)
    }

    func testWindowChords() {
        XCTAssertEqual(WindowChord.chord(modifiers: .command, characters: "w"), .close)
        XCTAssertEqual(WindowChord.chord(modifiers: [.command, .capsLock], characters: "W"), .close)
        XCTAssertEqual(WindowChord.chord(modifiers: .command, characters: "q"), .quit)
        XCTAssertEqual(WindowChord.chord(modifiers: .command, characters: "m"), .minimize)
        XCTAssertEqual(WindowChord.chord(modifiers: .command, characters: "v"), .edit(#selector(NSText.paste(_:))))
        XCTAssertEqual(WindowChord.chord(modifiers: [.command, .shift], characters: "z"), .edit(Selector(("redo:"))))
        XCTAssertNil(WindowChord.chord(modifiers: [.command, .option], characters: "w"))
        XCTAssertNil(WindowChord.chord(modifiers: [], characters: "w"))
        // Emoji & Symbols, which the Edit menu would carry.
        XCTAssertEqual(WindowChord.chord(modifiers: [.command, .control], characters: " "), .characterPalette)
    }

    func testWindowPlacement() {
        let storage = TemporaryStorage.make("monocle-settingsui")
        defer { TemporaryStorage.remove(storage) }
        XCTAssertNil(WindowPlacement.load(from: storage))
        XCTAssertTrue(WindowPlacement.save(topLeft: CGPoint(x: 120, y: 800), to: storage))
        XCTAssertEqual(WindowPlacement.load(from: storage), CGPoint(x: 120, y: 800))
        XCTAssertEqual(WindowPlacement.file(in: storage).deletingLastPathComponent(), storage.moduleDirectory("SettingsUI"))
        try? Data("not json".utf8).write(to: WindowPlacement.file(in: storage))
        XCTAssertNil(WindowPlacement.load(from: storage))

        let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = CGSize(width: 640, height: 400)
        XCTAssertNil(WindowPlacement.origin(savedTopLeft: nil, size: size, visibleFrames: [screen]))
        XCTAssertEqual(WindowPlacement.origin(savedTopLeft: CGPoint(x: 120, y: 800), size: size, visibleFrames: [screen]), CGPoint(x: 120, y: 400))
        // Hanging off the right and bottom edges: moved back on.
        XCTAssertEqual(WindowPlacement.origin(savedTopLeft: CGPoint(x: 1300, y: 200), size: size, visibleFrames: [screen]), CGPoint(x: 800, y: 0))
        // A taller tab than the one it was saved with: the top stays under the menu bar.
        XCTAssertEqual(WindowPlacement.origin(savedTopLeft: CGPoint(x: 10, y: 900), size: size, visibleFrames: [screen]), CGPoint(x: 10, y: 475))
        // Saved on a display that is gone.
        XCTAssertNil(WindowPlacement.origin(savedTopLeft: CGPoint(x: 3000, y: 800), size: size, visibleFrames: [screen]))
        // Two displays: it stays on the one it is on.
        let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(WindowPlacement.origin(savedTopLeft: CGPoint(x: 2000, y: 1000), size: size, visibleFrames: [screen, second]),
                       CGPoint(x: 2000, y: 600))
        XCTAssertNil(WindowPlacement.origin(savedTopLeft: CGPoint(x: 1, y: 1), size: size, visibleFrames: []))
    }

    /// The tab shown last is saved with the corner; a file from before has no tab and still loads.
    func testTheLastTabIsRemembered() throws {
        let storage = TemporaryStorage.make("monocle-settingsui")
        defer { TemporaryStorage.remove(storage) }
        try storage.write(Data(#"{"x":120,"y":800}"#.utf8), to: WindowPlacement.file(in: storage))
        XCTAssertEqual(WindowPlacement.load(from: storage), CGPoint(x: 120, y: 800))
        XCTAssertNil(WindowPlacement.loadTab(from: storage))
        XCTAssertTrue(WindowPlacement.save(topLeft: CGPoint(x: 10, y: 700), tab: "commands", to: storage))
        XCTAssertEqual(WindowPlacement.loadTab(from: storage), "commands")
        // Moving the window keeps the tab.
        XCTAssertTrue(WindowPlacement.save(topLeft: CGPoint(x: 20, y: 700), to: storage))
        XCTAssertEqual(WindowPlacement.loadTab(from: storage), "commands")
        XCTAssertEqual(WindowPlacement.load(from: storage), CGPoint(x: 20, y: 700))

        let tabs = SettingsTabViewController(tabs: [
            .init(id: "general", symbol: "gearshape", controller: NSViewController.blank("General")),
            .init(id: "about", symbol: "info.circle", controller: NSViewController.blank("About")),
        ])
        _ = tabs.view
        var heard: [String] = []
        tabs.onTabChange = { heard.append($0) }
        tabs.select(tab: "about")
        XCTAssertEqual(tabs.selectedTabID, "about")
        XCTAssertEqual(heard, ["about"])
    }
}

@MainActor
final class HotkeyRecorderTests: XCTestCase {
    func testModel() {
        XCTAssertEqual(HotkeyRecorderModel.evaluate(keyCode: 49, modifiers: .option), .chord(.optionSpace))
        XCTAssertEqual(HotkeyRecorderModel.evaluate(keyCode: 49, modifiers: [.option, .command, .capsLock, .function]), .chord(.optionCommandSpace))
        XCTAssertEqual(HotkeyRecorderModel.evaluate(keyCode: 53, modifiers: []), .cancel)
        // Escape with a modifier is a chord like any other.
        if case .chord = HotkeyRecorderModel.evaluate(keyCode: 53, modifiers: .control) {} else { XCTFail("Control-Escape is a chord") }
        XCTAssertEqual(HotkeyRecorderModel.evaluate(keyCode: 58, modifiers: .option), .modifierOnly)
        XCTAssertEqual(HotkeyRecorderModel.evaluate(keyCode: 0, modifiers: []), .refused(HotkeyRecorderModel.needsModifierMessage))
        XCTAssertEqual(HotkeyRecorderModel.evaluate(keyCode: 0, modifiers: .shift), .refused(HotkeyRecorderModel.needsModifierMessage))
        XCTAssertEqual(HotkeyRecorderModel.evaluate(keyCode: 200, modifiers: .command), .refused(HotkeyRecorderModel.unusableKeyMessage))
        XCTAssertEqual(HotkeyRecorderModel.needsModifierMessage, "Add ⌘, ⌥ or ⌃ to the shortcut.")
        XCTAssertEqual(HotkeyRecorderModel.carbonModifiers([.command, .shift, .option, .control]), 256 + 512 + 2048 + 4096)
    }

    func testDisplay() throws {
        XCTAssertEqual(HotkeyRecorderModel.display(.optionSpace, keyName: KeyNames.usANSI), "⌥Space")
        let all = try HotkeyChord.validated(keyCode: 40, modifiers: 256 + 512 + 2048 + 4096).get()
        XCTAssertEqual(HotkeyRecorderModel.display(all, keyName: KeyNames.usANSI), "⌃⌥⇧⌘K")
        XCTAssertEqual(KeyNames.usANSI(122), "F1")
        XCTAssertEqual(KeyNames.usANSI(36), "↩")
        XCTAssertEqual(KeyNames.usANSI(127), "Key 127")
        // Every virtual key code has some name, and no two printable keys share one.
        XCTAssertEqual(Set(KeyNames.usPrintable.values).count, KeyNames.usPrintable.count)
        XCTAssertTrue(Set(KeyNames.usPrintable.keys).isDisjoint(with: KeyNames.special.keys))
    }

    private func rig(_ change: (inout MonocleCore.Settings) -> Void = { _ in }) -> (GeneralPaneModel, SettingsStore, FakeHotkey, FakeLogin, StorageRoot) {
        let (storage, store) = makeStore(change)
        let hotkey = FakeHotkey(), login = FakeLogin()
        let model = GeneralPaneModel(services: .init(store: store, hotkey: hotkey, themes: NamesOnlyCatalog(), launchAtLogin: login,
                                                     keyName: KeyNames.usANSI, themePreview: { _ in nil }))
        model.activate()
        return (model, store, hotkey, login, storage)
    }

    func testRecordingSuspendsCommitsAndResumes() throws {
        let (vc, store, hotkey, _, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        let recorder = vc.recorder
        XCTAssertEqual(recorder.intrinsicContentSize, NSSize(width: 120, height: 22))
        XCTAssertFalse(recorder.handleKey(keyCode: 40, modifiers: .command), "keys are ignored until recording starts")
        recorder.beginRecording()
        XCTAssertEqual(hotkey.calls, ["suspend"])
        XCTAssertEqual(recorder.displayText, "Type Shortcut")
        // Modifiers on their way down are shown; a bare key is refused with a reason and recording goes on.
        recorder.handleKey(keyCode: 58, modifiers: .option)
        XCTAssertEqual(recorder.displayText, "⌥")
        recorder.handleKey(keyCode: 40, modifiers: [])
        XCTAssertTrue(recorder.isRecording)
        XCTAssertEqual(vc.hotkeyNote, HotkeyRecorderModel.needsModifierMessage)
        XCTAssertTrue(vc.hotkeyNoteIsProblem)
        XCTAssertEqual(store.settings.hotkey, .optionSpace)
        // A valid chord: written to the settings, then the hotkey is resumed.
        recorder.handleKey(keyCode: 40, modifiers: [.control, .command])
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(store.settings.hotkey, try HotkeyChord.validated(keyCode: 40, modifiers: 4096 + 256).get())
        XCTAssertEqual(hotkey.calls, ["suspend", "resume"])
        XCTAssertEqual(recorder.displayText, "⌃⌘K")
        XCTAssertEqual(recorder.drawnText, "⌃⌘\u{2009}K", "drawn with a thin space before the key")
        XCTAssertEqual(vc.hotkeyNote, GeneralPaneModel.hotkeyHelp)
        XCTAssertFalse(vc.hotkeyNoteIsProblem)
        XCTAssertEqual(SettingsStore(storage: storage).settings.hotkey, store.settings.hotkey, "saved at once")
        // The clear button puts the default back.
        XCTAssertTrue(recorder.showsClearButton)
        recorder.clear()
        XCTAssertEqual(store.settings.hotkey, .optionSpace)
        XCTAssertFalse(recorder.showsClearButton, "the default has nothing to clear")
        vc.deactivate()
    }

    func testEscapeAndSameChordKeepTheHotkey() {
        let (vc, store, hotkey, _, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        var changes = 0
        let token = store.observe { _, _ in changes += 1 }
        vc.recorder.beginRecording()
        vc.recorder.handleKey(keyCode: 53, modifiers: [])
        XCTAssertFalse(vc.recorder.isRecording)
        XCTAssertEqual(hotkey.calls, ["suspend", "resume"])
        // Typing the chord that is already set changes nothing; `resume` is what puts it back.
        vc.recorder.beginRecording()
        vc.recorder.handleKey(keyCode: 49, modifiers: .option)
        XCTAssertEqual(hotkey.calls, ["suspend", "resume", "suspend", "resume"])
        XCTAssertEqual(changes, 0)
        // Losing the keyboard, another application coming forward, or closing the window ends recording too.
        vc.recorder.beginRecording()
        vc.recorder.windowDidResignKey()
        XCTAssertFalse(vc.recorder.isRecording)
        XCTAssertEqual(hotkey.calls.suffix(2), ["suspend", "resume"])
        vc.recorder.beginRecording()
        XCTAssertTrue(vc.recorder.resignFirstResponder())
        vc.recorder.beginRecording()
        vc.deactivate()
        XCTAssertEqual(hotkey.calls.suffix(4), ["suspend", "resume", "suspend", "resume"])
        XCTAssertEqual(store.settings.hotkey, .optionSpace)
        token.cancel()
    }

    func testAChordTheAppCouldNotRegisterIsExplained() throws {
        let (vc, store, _, _, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        vc.recorder.beginRecording()
        vc.recorder.handleKey(keyCode: 40, modifiers: .command)
        // What the app does when registration fails: it writes the working chord back.
        store.update { $0.hotkey = .optionSpace }
        XCTAssertEqual(vc.recorder.displayText, "⌥Space")
        XCTAssertEqual(vc.hotkeyNote, "⌘K is in use by another app or by macOS. Monocle still opens with ⌥Space.")
        XCTAssertTrue(vc.hotkeyNoteIsProblem)
        // A later, unrelated change of the hotkey (a hand edit) is not reported as a failure.
        vc.showHotkeyMessage(nil, isProblem: false)
        store.update { $0.hotkey = .optionCommandSpace }
        XCTAssertEqual(vc.hotkeyNote, GeneralPaneModel.hotkeyHelp)
        XCTAssertEqual(vc.recorder.displayText, "⌥⌘Space")
        XCTAssertEqual(vc.shortcut, "⌥⌘Space", "the Instant Send line names the shortcut as it is now")
        vc.deactivate()
    }

    /// The first launch: the line under the recorder says which shortcut opens the launcher. A
    /// problem still replaces it, and it comes back when the problem is cleared.
    func testTheFirstLaunchSaysWhichShortcutOpensTheLauncher() {
        let (storage, store) = makeStore()
        defer { TemporaryStorage.remove(storage) }
        let vc = GeneralPaneModel(services: .init(store: store, hotkey: FakeHotkey(), themes: NamesOnlyCatalog(),
                                                  launchAtLogin: FakeLogin(), keyName: KeyNames.usANSI, showsWelcome: true,
                                                  themePreview: { _ in nil }))
        XCTAssertEqual(vc.hotkeyNote, "Press ⌥Space anywhere to open Monocle. Click the shortcut to choose another.")
        vc.showHotkeyMessage(HotkeyRecorderModel.needsModifierMessage, isProblem: true)
        XCTAssertEqual(vc.hotkeyNote, HotkeyRecorderModel.needsModifierMessage)
        vc.showHotkeyMessage(nil, isProblem: false)
        XCTAssertTrue(vc.hotkeyNote.hasPrefix("Press ⌥Space anywhere"))
        XCTAssertEqual(GeneralPaneModel.hotkeyHelp, "Click to record a new shortcut.")
    }

    /// Settings > General > Search field (SPEC 24): keep what was typed, and the recent items.
    func testKeepInputAndRecentItemsAreWrittenToTheStore() throws {
        let (vc, store, _, _, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        XCTAssertEqual(vc.keepInput, .thirtySeconds, "the default")
        XCTAssertTrue(vc.showRecentItems, "on by default")
        XCTAssertEqual(KeepInputSetting.allCases.map(GeneralPaneModel.title(of:)),
                       ["Never", "For 30 seconds", "For 2 minutes", "Always"])
        vc.setKeepInput(.always)
        vc.setShowRecentItems(false)
        XCTAssertEqual(store.settings.keepInput, .always)
        XCTAssertFalse(store.settings.showRecentItems)
        store.update { $0.keepInput = .never }
        XCTAssertEqual(vc.keepInput, .never, "the page follows the store")
    }

    func testThemeRowsAndLogin() throws {
        let (vc, store, _, login, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        XCTAssertEqual(vc.themeNames, ["System", "Claude Dark", "Claude Light", "Monocle"], "the saved theme is listed, System themes first")
        XCTAssertFalse(vc.hasThumbnails)
        vc.setTheme("Monocle")
        XCTAssertEqual(store.settings.themeName, "Monocle")
        XCTAssertEqual(vc.themeName, "Monocle")

        vc.setRows(10)
        XCTAssertEqual(store.settings.visibleRowCount, 10)
        XCTAssertEqual(vc.visibleRows, 10)
        vc.setRows(99)
        XCTAssertEqual(store.settings.visibleRowCount, 20, "clamped to the allowed range")
        XCTAssertEqual(vc.visibleRows, 20)
        vc.setRows(0)
        XCTAssertEqual(vc.visibleRows, 3)

        // A change made elsewhere (the status menu) shows up.
        store.update { $0.themeName = "Claude Light"; $0.visibleRowCount = 5 }
        XCTAssertEqual(vc.themeName, "Claude Light")
        XCTAssertEqual(vc.visibleRows, 5)

        vc.setOpensAtLogin(true)
        XCTAssertEqual(login.requests, [true])
        XCTAssertTrue(vc.opensAtLogin)
        // A refusal is shown and the switch goes back to what is true.
        login.failure = "Monocle could not be removed from the login items: denied"
        vc.setOpensAtLogin(false)
        XCTAssertEqual(login.requests, [true, false])
        XCTAssertTrue(vc.opensAtLogin)
        XCTAssertEqual(vc.loginNote, "Monocle could not be removed from the login items: denied")
        XCTAssertTrue(vc.loginNoteIsProblem)
        login.failure = nil
        login.state = .requiresApproval
        vc.refreshLogin(error: nil)
        XCTAssertEqual(vc.loginNote, SystemLaunchAtLogin.approvalMessage)
        XCTAssertFalse(vc.loginNoteIsProblem)
        login.state = .unavailable("Not an app")
        vc.refreshLogin(error: nil)
        XCTAssertFalse(vc.canChangeLogin)
        vc.deactivate()
    }

    /// The three new values are written to settings.json under their own top-level keys, as
    /// plain JSON, and nothing is written for them until the user changes one.
    func testPanelMaterialHintsAndInstantSendAreWrittenToTheFile() throws {
        let (vc, store, _, _, storage) = rig { $0.visibleRowCount = 7 }
        defer { TemporaryStorage.remove(storage) }
        func file() throws -> [String: Any] {
            let data = try Data(contentsOf: storage.settingsFile)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        // Defaults, and none of the keys in the file.
        XCTAssertEqual(vc.material, .glass)
        XCTAssertFalse(vc.showRowShortcuts)
        XCTAssertFalse(vc.instantSendText)
        XCTAssertTrue(vc.materialApplies)
        let before = try file()
        for key in ["panelMaterial", "showRowShortcuts", "instantSendText"] { XCTAssertNil(before[key], key) }

        vc.setMaterial(.vibrancy)
        vc.setShowRowShortcuts(true)
        vc.setInstantSendText(true)
        XCTAssertEqual(vc.material, .vibrancy)
        XCTAssertTrue(vc.showRowShortcuts)
        XCTAssertTrue(vc.instantSendText)
        let after = try file()
        XCTAssertEqual(after["panelMaterial"] as? String, "vibrancy")
        XCTAssertEqual((after["showRowShortcuts"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() }, true, "a JSON Boolean")
        XCTAssertEqual(after["showRowShortcuts"] as? Bool, true)
        XCTAssertEqual(after["instantSendText"] as? Bool, true)
        XCTAssertEqual(after["themeName"] as? String, "System", "the other settings are untouched")
        // Read back by a fresh store, as the app reads them.
        let reread = SettingsStore(storage: storage).settings
        XCTAssertEqual(ExtraSettings.panelMaterial(in: reread), .vibrancy)
        XCTAssertTrue(ExtraSettings.showRowShortcuts(in: reread))
        XCTAssertTrue(ExtraSettings.instantSendText(in: reread))

        // A hand edit shows up; a value the page does not know reads as the default.
        store.update { ExtraSettings.set(.string("Frosted"), for: ExtraSettings.panelMaterialKey, in: &$0) }
        XCTAssertEqual(vc.material, .glass)
        vc.setInstantSendText(false)
        XCTAssertEqual(try file()["instantSendText"] as? Bool, false)

        // The material applies to the System themes only.
        vc.setTheme("Claude Dark")
        XCTAssertFalse(vc.materialApplies)
        XCTAssertTrue(ExtraSettings.isSystemTheme("system dark"))
        XCTAssertFalse(ExtraSettings.isSystemTheme("Systemic"))
        vc.deactivate()
    }
}

@MainActor
final class IndexPaneTests: XCTestCase {
    func testModel() {
        let home = fixtureHome
        XCTAssertEqual(IndexPaneModel.abbreviate("/Users/fixture/Pictures/", home: home), "~/Pictures")
        XCTAssertEqual(IndexPaneModel.abbreviate("/Users/fixture", home: home), "~")
        XCTAssertEqual(IndexPaneModel.abbreviate("/Users/fixture2/x", home: home), "/Users/fixture2/x")
        XCTAssertEqual(IndexPaneModel.abbreviate("/", home: home), "/")
        XCTAssertEqual(IndexPaneModel.adding(["/Users/fixture/Desktop", "/Volumes/Fixture", "/Volumes/Fixture/"], to: ["~/Desktop"], home: home),
                       ["~/Desktop", "/Volumes/Fixture"])
        XCTAssertEqual(IndexPaneModel.parseList(" node_modules, .git ,,\n build , .git"), ["node_modules", ".git", "build"])
        XCTAssertEqual(IndexPaneModel.joinList(["a", "b"]), "a, b")
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(IndexPaneModel.count(1, locale: us), "1 item")
        XCTAssertEqual(IndexPaneModel.count(52_800, locale: us), "52,800 items")
        XCTAssertEqual(IndexPaneModel.ago(fixedNow.addingTimeInterval(-10), now: fixedNow, locale: us), "just now")
        XCTAssertEqual(IndexPaneModel.ago(fixedNow.addingTimeInterval(-60), now: fixedNow, locale: us), "1 minute ago")
        XCTAssertEqual(IndexPaneModel.ago(fixedNow.addingTimeInterval(-3 * 3600), now: fixedNow, locale: us), "3 hours ago")
        XCTAssertEqual(IndexPaneModel.ago(fixedNow.addingTimeInterval(-30 * 3600), now: fixedNow, locale: us), "yesterday")
        XCTAssertTrue(IndexPaneModel.ago(fixedNow.addingTimeInterval(-10 * 86_400), now: fixedNow, locale: us).hasPrefix("on "))
        XCTAssertEqual(IndexPaneModel.summary(folders: ["a", "b"], status: [IndexFolderStatus(path: "a", entryCount: 5),
                                                                           IndexFolderStatus(path: "gone", entryCount: 100)], locale: us),
                       "5 items in 2 folders.")
        XCTAssertEqual(IndexPaneModel.summary(folders: ["a"], status: nil, locale: us), IndexPaneModel.noIndexMessage)
        XCTAssertEqual(IndexPaneModel.summary(folders: ["a", "b"], status: [IndexFolderStatus(path: "a", entryCount: 5),
                                                                           IndexFolderStatus(path: "b", entryCount: 9, accessDenied: true)], locale: us),
                       "5 items in 2 folders. macOS has not allowed access to 1 folder.")
        XCTAssertTrue(IndexPaneModel.summary(folders: [], status: [], locale: us).hasPrefix("No folders are listed"))
        // Switched off: nothing is known about the folders, and the line says that nothing is read.
        XCTAssertEqual(IndexPaneModel.summary(folders: ["a"], status: [], enabled: false, locale: us), IndexPaneModel.offMessage)
        XCTAssertEqual(IndexPaneModel.rows(folders: ["a", "b"], status: [], enabled: false, now: fixedNow, locale: us).map(\.detail), ["", ""])
        // The deep link is the one SettingsPanesKit's catalogue has for Privacy & Security > Files and Folders.
        XCTAssertEqual(IndexPaneModel.filesAndFoldersURL.absoluteString,
                       "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders")
        XCTAssertTrue(IndexPaneModel.permissionNote.contains("System Settings > Privacy & Security > Files & Folders"))
        XCTAssertTrue(IndexPaneModel.permissionNote.contains("once for each folder"))

        let rows = IndexPaneModel.rows(folders: ["a", "b", "c", "d"], status: [
            IndexFolderStatus(path: "a", entryCount: 3, accessDenied: true),
            IndexFolderStatus(path: "b", entryCount: 0, isScanning: true),
            IndexFolderStatus(path: "c", entryCount: 2, lastScan: fixedNow),
        ], now: fixedNow, locale: us)
        XCTAssertEqual(rows.map(\.badge), [ListBadge(text: "No Access", style: .warning), ListBadge(text: "Scanning", style: .progress), nil, nil])
        XCTAssertEqual(rows.map(\.detail), ["", "", "2 items · scanned just now", "Waiting to be scanned"])
        XCTAssertEqual(rows[0].toolTip, IndexPaneModel.deniedToolTip)
        // What is wrong with a folder is said in its row.
        let troubled = IndexPaneModel.rows(folders: ["a", "b"], status: [
            IndexFolderStatus(path: "a", entryCount: 0, problem: "Folder not found"),
            IndexFolderStatus(path: "b", entryCount: 12, problem: "Scan incomplete"),
        ], now: fixedNow, locale: us)
        XCTAssertEqual(troubled.map(\.detail), ["", "12 items"])
        XCTAssertEqual(troubled.map(\.badge?.text), ["Not Found", "Incomplete"])
        XCTAssertEqual(troubled.map(\.toolTip), ["Folder not found", "Scan incomplete"], "the sentence is in the tooltip")
    }

    func testFirstLaunchFolders() {
        let home = "/Users/fixture"
        XCTAssertEqual(IndexPaneModel.standardFolders.map(\.path), ["~/Desktop", "~/Documents", "~/Downloads", "~/Pictures", "~/Movies"])
        XCTAssertEqual(IndexPaneModel.initialTicks(folders: Settings.defaultIndexedFolders, home: home), [true, true, true, false, false])
        XCTAssertEqual(IndexPaneModel.initialTicks(folders: [], home: home), [true, true, true, false, false], "nothing chosen yet: the defaults")
        XCTAssertEqual(IndexPaneModel.initialTicks(folders: ["/Users/fixture/Movies", "/Volumes/Fixture"], home: home),
                       [false, false, false, false, true])
        XCTAssertEqual(IndexPaneModel.chosenFolders(enabled: true, ticks: [true, false, true, true, false],
                                                    existing: ["~/Documents", "/Volumes/Fixture"], home: home),
                       ["~/Desktop", "~/Downloads", "~/Pictures", "/Volumes/Fixture"])
        XCTAssertEqual(IndexPaneModel.chosenFolders(enabled: false, ticks: [true, true, true, true, true], existing: ["/Volumes/Fixture"], home: home),
                       ["/Volumes/Fixture"], "left off: the list is not touched")
    }

    private var opened: [URL] = []

    private func rig(source: FakeIndex?, _ change: (inout Settings) -> Void = { _ in })
        -> (FoldersPageModel, SettingsStore, FakeChooser, StorageRoot) {
        let (storage, store) = makeStore(change)
        let chooser = FakeChooser()
        let model = FoldersPageModel(services: FoldersPageServices(
            store: store, indexStatus: { source }, relay: IndexChangeRelay(), chooser: chooser,
            openURL: { [weak self] in self?.opened.append($0) }, clock: FixedClock(date: fixedNow), home: fixtureHome,
            locale: Locale(identifier: "en_US")))
        model.activate()
        return (model, store, chooser, storage)
    }

    func testAddRemoveAndRescan() throws {
        let source = FakeIndex([])
        let (vc, store, chooser, storage) = rig(source: source)
        defer { TemporaryStorage.remove(storage) }
        // Cancelling the chooser changes nothing.
        vc.addFolders()
        XCTAssertEqual(chooser.asked, 1)
        XCTAssertEqual(store.settings.indexedFolders, Settings.defaultIndexedFolders)
        // Chosen folders are written the way the settings write them; one already listed is not added twice.
        chooser.answer = [URL(fileURLWithPath: "/Users/fixture/Projects"), URL(fileURLWithPath: "/Users/fixture/Desktop"),
                          URL(fileURLWithPath: "/Volumes/Fixture")]
        vc.addFolders()
        XCTAssertEqual(store.settings.indexedFolders, ["~/Desktop", "~/Documents", "~/Downloads", "~/Projects", "/Volumes/Fixture"])
        XCTAssertEqual(vc.selection, "/Volumes/Fixture")
        XCTAssertEqual(SettingsStore(storage: storage).settings.indexedFolders.count, 5, "saved at once")

        // Remove: the next row takes the selection, so − can be pressed again.
        vc.selection = "~/Projects"
        XCTAssertTrue(vc.canRemove)
        vc.removeSelected()
        XCTAssertEqual(vc.selection, "/Volumes/Fixture")
        vc.removeSelected()
        XCTAssertEqual(vc.selection, "~/Downloads")
        XCTAssertEqual(store.settings.indexedFolders, ["~/Desktop", "~/Documents", "~/Downloads"])
        XCTAssertEqual(vc.rows.count, 3)

        // Arrow keys move through the list and stop at its ends.
        vc.selection = nil
        vc.moveSelection(by: 1)
        XCTAssertEqual(vc.selection, "~/Desktop")
        vc.moveSelection(by: -1)
        XCTAssertEqual(vc.selection, "~/Desktop")
        vc.moveSelection(by: 5)
        XCTAssertEqual(vc.selection, "~/Downloads")

        // One-click suggestions disappear once used.
        XCTAssertEqual(vc.suggestions.map(\.title), ["Pictures", "Movies"])
        vc.addSuggestion(0)
        XCTAssertEqual(store.settings.indexedFolders.last, "~/Pictures")
        XCTAssertEqual(vc.suggestions.map(\.title), ["Movies"])
        vc.selection = "~/Pictures"
        vc.removeSelected()

        XCTAssertTrue(vc.canRescan)
        vc.rescan()
        XCTAssertEqual(source.rescans, 1)
        // The index reports progress through its callback; the list follows without polling.
        source.indexFolders = [IndexFolderStatus(path: "~/Desktop", entryCount: 7, isScanning: true)]
        source.onChange?()
        XCTAssertEqual(vc.rows[0].detail, "7 items")
        XCTAssertEqual(vc.rows[0].badge, ListBadge(text: "Scanning", style: .progress))

        // The permission button asks the presenter's hook for the Files and Folders pane; nothing else is opened.
        XCTAssertTrue(opened.isEmpty)
        vc.openPrivacySettings()
        XCTAssertEqual(opened, [IndexPaneModel.filesAndFoldersURL])
        vc.deactivate()
        XCTAssertNil(source.onChange)
    }

    /// The switch at the top of the page is the index's own: off, nothing is known about the
    /// folders and there is nothing to rescan; the folder list stays editable either way, so the
    /// folders can be chosen before anything is read.
    func testTheFileSearchSwitch() throws {
        let source = FakeIndex([], enabled: false)
        let (vc, store, chooser, storage) = rig(source: source)
        defer { TemporaryStorage.remove(storage) }
        XCTAssertFalse(vc.isEnabled)
        XCTAssertTrue(vc.hasIndex)
        XCTAssertFalse(vc.canRescan)
        XCTAssertEqual(vc.summary, IndexPaneModel.offMessage)
        XCTAssertEqual(vc.rows.map(\.detail), ["", "", ""], "not \"Waiting to be scanned\": nothing will scan them")
        chooser.answer = [URL(fileURLWithPath: "/Users/fixture/Projects")]
        vc.addFolders()
        XCTAssertEqual(store.settings.indexedFolders.last, "~/Projects")
        XCTAssertEqual(source.switched, [], "editing the list switches nothing on")

        vc.setFileSearch(true)
        XCTAssertEqual(source.switched, [true])
        XCTAssertTrue(vc.isEnabled)
        XCTAssertTrue(vc.canRescan)
        XCTAssertEqual(vc.rows.map(\.detail), Array(repeating: "Waiting to be scanned", count: 4))
        vc.setFileSearch(false)
        XCTAssertEqual(source.switched, [true, false])
        XCTAssertEqual(store.settings.indexedFolders.count, 4)
        // The index changed its mind by itself (a hand-edited settings file): the page follows.
        source.isEnabled = true
        source.onChange?()
        XCTAssertTrue(vc.isEnabled)
        vc.deactivate()

        // Without an index there is nothing to switch.
        let (bare, _, _, storage2) = rig(source: nil)
        defer { TemporaryStorage.remove(storage2) }
        XCTAssertFalse(bare.hasIndex)
        XCTAssertFalse(bare.isEnabled)
        XCTAssertEqual(bare.summary, IndexPaneModel.noIndexMessage)
        bare.deactivate()
    }

    func testExclusionRules() throws {
        let (vc, store, _, storage) = rig(source: nil)
        defer { TemporaryStorage.remove(storage) }
        XCTAssertTrue(vc.hiddenFiles)
        vc.setHiddenFiles(false)
        XCTAssertFalse(store.settings.exclusions.hiddenFiles)
        XCTAssertFalse(vc.hiddenFiles)
        vc.setPackageContents(false)
        XCTAssertFalse(store.settings.exclusions.packageContents)

        vc.folderNamesText = "vendor,  dist ,vendor"
        vc.commitFolderNames()
        XCTAssertEqual(store.settings.exclusions.folderNames, ["vendor", "dist"])
        XCTAssertEqual(vc.folderNamesText, "vendor, dist", "tidied after the edit")
        vc.patternsText = "*.log, Archive/**/old-*"
        vc.commitPatterns()
        XCTAssertEqual(store.settings.exclusions.patterns, ["*.log", "Archive/**/old-*"])

        // A hand edit of the file shows up while the page is open, without losing what is being typed.
        vc.patternsText = "*.tmp"
        store.update { $0.exclusions.hiddenFiles = true }
        XCTAssertTrue(vc.hiddenFiles)
        XCTAssertEqual(vc.patternsText, "*.tmp")
        vc.deactivate()
        XCTAssertEqual(store.settings.exclusions.patterns, ["*.tmp"], "a rule being typed when the page closes is kept")
        store.update { $0.exclusions.hiddenFiles = false }
        XCTAssertTrue(vc.hiddenFiles, "a closed page no longer follows the store")
    }
}

@MainActor
final class ModuleFieldsTests: XCTestCase {
    /// A button that deletes or resets something asks first, with the field's own question,
    /// read at the moment of the press; `set` runs only on a yes. Without anybody to ask (a
    /// page drawn off screen) it is refused, never run.
    func testAButtonWithAConfirmationAsksFirst() throws {
        var cleared = 0, updated = 0, items = 3
        let fields: () -> [SettingsField] = {
            [SettingsField(id: "clear", label: "Clear History…", kind: .button(title: "Clear History…"),
                           confirmation: SettingsConfirmation(message: "Clear the history?", detail: "All \(items) items will be deleted.",
                                                              button: "Clear History", losesData: true),
                           get: { .null }, set: { _ in cleared += 1 }),
             SettingsField(id: "update", label: "Update Now", kind: .button(title: "Update Now"), get: { .null }, set: { _ in updated += 1 })]
        }
        let confirmer = FakeConfirmer()
        let page = ModuleFieldsModel(services: ModuleFieldServices(applications: NoApplications(), confirmer: confirmer), fields: fields)
        // Cancel: nothing happens.
        page.press("clear")
        XCTAssertEqual(confirmer.asked.map(\.message), ["Clear the history?"])
        XCTAssertEqual(cleared, 0)
        // The question is the field's as it is now, not as it was when the page was drawn.
        items = 7
        confirmer.answer = true
        page.press("clear")
        XCTAssertEqual(confirmer.asked.last?.detail, "All 7 items will be deleted.")
        XCTAssertEqual(confirmer.asked.last?.button, "Clear History")
        XCTAssertEqual(confirmer.asked.last?.losesData, true)
        XCTAssertEqual(cleared, 1)
        // A button without a question acts at once and asks nobody.
        page.press("update")
        XCTAssertEqual(updated, 1)
        XCTAssertEqual(confirmer.asked.count, 2)

        // Drawn with nobody to ask: refused.
        let offscreen = ModuleFieldsModel(fields: fields)
        offscreen.press("clear")
        XCTAssertEqual(cleared, 1, "a button that must ask first never runs unasked")
        offscreen.press("update")
        XCTAssertEqual(updated, 2)
    }

    /// The application chooser kinds: one application as a path, a list as bundle identifiers.
    func testApplicationFields() throws {
        var values: [String: JSONValue] = ["term": "", "keep": ["fixture.quill", "com.fixture.missing"]]
        let apps = FakeApplications()
        let page = ModuleFieldsModel(services: ModuleFieldServices(applications: apps, confirmer: RefusingConfirmer())) {
            [SettingsField(id: "term", label: "Terminal app", kind: .application(placeholder: "Terminal"),
                           get: { values["term"]! }, set: { values["term"] = $0 }),
             SettingsField(id: "keep", label: "Keep running", kind: .applicationList, get: { values["keep"]! }, set: { values["keep"] = $0 })]
        }
        // One application: the placeholder while none is chosen, then the chosen one by name.
        XCTAssertEqual(page.application("term").name, "Terminal")
        XCTAssertFalse(page.application("term").isSet, "nothing to go back from")
        page.chooseApplication("term")                       // cancelled
        XCTAssertEqual(values["term"], "")
        apps.answer = [FakeApplications.lantern]
        page.chooseApplication("term")
        XCTAssertEqual(apps.asked, [false, false], "one application: a single selection")
        XCTAssertEqual(values["term"], .string("/Fixtures/Applications/Lantern.app"))
        XCTAssertEqual(page.application("term").name, "Lantern")
        XCTAssertNotNil(page.application("term").icon)
        XCTAssertTrue(page.application("term").isSet)
        page.useDefaultApplication("term")
        XCTAssertEqual(values["term"], "")
        XCTAssertEqual(page.application("term").name, "Terminal")
        // A path nothing is installed at is shown by its name, not hidden.
        values["term"] = "/Fixtures/Applications/Gone.app"
        page.sync()
        XCTAssertEqual(page.application("term").name, "Gone")
        XCTAssertTrue(page.application("term").isMissing)

        // A list: names for what is installed, the identifier itself for what is not.
        var rows = page.applicationRows("keep")
        XCTAssertEqual(rows.map(\.title), ["Quill", "com.fixture.missing"])
        XCTAssertEqual(rows.map(\.toolTip), ["fixture.quill", "com.fixture.missing. " + ApplicationFields.notInstalledToolTip])
        XCTAssertEqual(rows.map(\.detail), ["", ApplicationFields.notInstalled])
        // A password manager Monocle ships in a list is named even when it is not installed.
        XCTAssertEqual(ApplicationFields.rows(bundleIDs: ["com.bitwarden.desktop"], catalog: NoApplications()).map(\.title), ["Bitwarden"])
        XCTAssertNil(rows[1].image, "an outlined placeholder, not somebody's icon")
        XCTAssertNotNil(rows[0].image)
        XCTAssertNil(page.listSelection["keep"], "nothing selected: nothing to remove")
        // Plus: the open panel (many at once); one that is already listed is not added twice.
        apps.answer = [FakeApplications.harbor, FakeApplications.quill,
                       ApplicationInfo(name: "No Identifier", bundleID: nil, path: "/Fixtures/Applications/None.app")]
        page.addApplications("keep")
        XCTAssertEqual(apps.asked.last, true)
        XCTAssertEqual(values["keep"], ["fixture.quill", "com.fixture.missing", "fixture.harbormail"])
        XCTAssertEqual(page.listSelection["keep"], "fixture.harbormail")
        // Minus: the next row takes the selection.
        page.listSelection["keep"] = "com.fixture.missing"
        page.removeSelectedApplication("keep")
        XCTAssertEqual(values["keep"], ["fixture.quill", "fixture.harbormail"])
        XCTAssertEqual(page.listSelection["keep"], "fixture.harbormail")
        // A change made elsewhere is shown.
        values["keep"] = ["fixture.lantern"]
        page.sync()
        rows = page.applicationRows("keep")
        XCTAssertEqual(rows.map(\.title), ["Lantern"])
        XCTAssertEqual(page.groups.map(\.header), [nil, "Keep running"], "a list is a section of its own, titled by its label")
    }

    /// A table's columns are as wide as what they hold: a keyword column is narrow and the URL
    /// column gets the room, instead of three equal thirds.
    func testTableColumnsFitTheirContent() throws {
        XCTAssertEqual(TableColumnLayout.widths(natural: [60, 60], available: 300), [60, 240], "ties: the later column takes the rest")
        XCTAssertEqual(TableColumnLayout.widths(natural: [40, 120, 400], available: 360), [44, 120, 196])
        XCTAssertEqual(TableColumnLayout.widths(natural: [400, 40, 120], available: 360), [196, 44, 120], "wherever the widest column is")
        XCTAssertEqual(TableColumnLayout.widths(natural: [300, 300, 300], available: 300), [100, 100, 100], "nothing to give: equal shares")
        XCTAssertEqual(TableColumnLayout.widths(natural: [150, 150, 400], available: 360), [120, 120, 120], "the widest keeps at least three tenths, or all share")
        XCTAssertEqual(TableColumnLayout.widths(natural: [200], available: 300), [300])
        let natural = TableColumnLayout.natural(columns: ["Keyword", "Name", "URL"],
                                                rows: [["g", "Google", "https://www.google.com/search?q={searchTerms}"],
                                                       ["maps", "Google Maps", "https://www.google.com/maps/search/{searchTerms}"]])
        XCTAssertLessThan(natural[0], natural[1])
        XCTAssertLessThan(natural[1], natural[2])
    }

    func testEveryKindWritesItsValue() throws {
        var values: [String: JSONValue] = ["t": false, "s": "old", "n": 5, "c": "One", "rows": [["a", "b"]]]
        var pressed = 0
        var showExtra = false
        let page = ModuleFieldsModel {
            var fields = [
                SettingsField(id: "t", label: "Toggle", help: "Turns it on.", kind: .toggle, get: { values["t"]! },
                              set: { values["t"] = $0; showExtra = $0 == true }),
                SettingsField(id: "s", label: "Text", kind: .text(placeholder: "x"), get: { values["s"]! }, set: { values["s"] = $0 }),
                SettingsField(id: "n", label: "Number", kind: .number(min: 0, max: 10, step: 1), get: { values["n"]! }, set: { values["n"] = $0 }),
                SettingsField(id: "c", label: "Choice", kind: .choice(["One", "Two"]), get: { values["c"]! }, set: { values["c"] = $0 }),
                SettingsField(id: "rows", label: "Table", kind: .table(columns: ["A", "B"]), get: { values["rows"]! }, set: { values["rows"] = $0 }),
                SettingsField(id: "b", label: "Reset", kind: .button(title: "Reset"), get: { .null }, set: { _ in pressed += 1 }),
            ]
            if showExtra { fields.append(SettingsField(id: "x", label: "Extra", kind: .info, get: { "now visible" })) }
            return fields
        }
        // The page's leading switch stands alone with its help as the footnote; the table is its
        // own section; the rest share one.
        XCTAssertEqual(page.groups.map { $0.fields.map(\.id) }, [["t"], ["s", "n", "c"], ["rows"], ["b"]])
        XCTAssertEqual(page.groups.first?.footer, "Turns it on.")

        // Typed text is written on Return or when the field is left, not on every key.
        page.drafts["s"] = "new"
        XCTAssertEqual(values["s"], "old")
        page.commitText("s")
        XCTAssertEqual(values["s"], "new")
        XCTAssertNil(page.drafts["s"])
        let rebuilds = page.rebuilds

        page.drafts["n"] = "50"
        page.commitText("n")
        XCTAssertEqual(values["n"], 10, "clamped to the field's range")
        page.step("n", to: -3)
        XCTAssertEqual(values["n"], 0)
        page.drafts["n"] = "not a number"
        page.commitText("n")
        XCTAssertEqual(values["n"], 0, "nothing written for text that is not a number")

        page.set("c", "Two")
        XCTAssertEqual(values["c"], "Two")

        page.press("b")
        XCTAssertEqual(pressed, 1)

        page.editCell("rows", row: 0, column: 1, to: "c")
        XCTAssertEqual(values["rows"], [["a", "c"]])
        page.addRow("rows")
        XCTAssertEqual(values["rows"], [["a", "c"], ["", ""]])
        XCTAssertEqual(page.tables["rows"]?.count, 2)
        XCTAssertEqual(page.listSelection["rows"], "1")
        page.removeRow("rows", 0)
        XCTAssertEqual(values["rows"], [["", ""]])
        XCTAssertEqual(page.rebuilds, rebuilds, "same fields: the page stays as it is")

        // A change that makes another field appear lays the page out again.
        page.set("t", true)
        XCTAssertEqual(values["t"], true)
        XCTAssertEqual(page.value("x"), "now visible")
        XCTAssertEqual(page.rebuilds, rebuilds + 1)
        XCTAssertEqual(page.value("t"), true)
    }

    /// The Features tab: a list of the features and the selected one's page.
    func testFeaturesList() throws {
        var on = true
        let panes = [
            SettingsPane(id: "Learning", title: "Learning", symbol: "brain") {
                [SettingsField(id: "on", label: "Learn from what you pick", kind: .toggle, get: { .bool(on) }, set: { on = $0.boolValue ?? on })]
            },
            SettingsPane(id: "Calc", title: "Calculator", symbol: "equal.square") {
                [SettingsField(id: "on", label: "Show calculations in results", kind: .toggle, get: { .bool(true) })]
            },
            SettingsPane(id: "Later", title: "A Later Module", symbol: "star") {
                [SettingsField(id: "i", label: "Info", kind: .info, get: { "x" })]
            },
        ]
        let vc = CommandsPaneViewController(panes: CommandsModel.panes(settingsPanes: panes))
        XCTAssertEqual(vc.panes.map(\.id), ["Calc", "Learning", "Later"])
        XCTAssertEqual(vc.selectedPaneID, "Calc")
        vc.sidebar.select("Learning")
        XCTAssertEqual(vc.sidebar.selectedID, "Learning")
        XCTAssertEqual(vc.fieldsView?.currentFields.map(\.id), ["on"])
        // Clicking the empty part of the list keeps the page.
        vc.sidebar.select(nil)
        XCTAssertEqual(vc.selectedPaneID, "Learning")
        vc.model.moveSelection(by: 1)
        XCTAssertEqual(vc.selectedPaneID, "Later")
        vc.model.moveSelection(by: 5)
        XCTAssertEqual(vc.selectedPaneID, "Later", "the selection stops at the end")
        // DESIGN 6.3's tiles; a module this table does not know keeps its own symbol.
        XCTAssertEqual(CommandsModel.tile(for: panes[0]).symbol, "sparkles")
        XCTAssertEqual(CommandsModel.tile(for: panes[2]).symbol, "star")
        for (id, tile) in CommandsModel.tiles {
            XCTAssertNotNil(NSImage(systemSymbolName: tile.symbol, accessibilityDescription: nil), id)
        }
        // Something half typed is kept when another feature is selected.
        var limit: JSONValue = 5
        let typed = CommandsPaneViewController(panes: [
            SettingsPane(id: "A", title: "A", symbol: "star") {
                [SettingsField(id: "n", label: "Limit", kind: .number(min: 0, max: 10, step: 1), get: { limit }, set: { limit = $0 })]
            },
            SettingsPane(id: "B", title: "B", symbol: "star") { [SettingsField(id: "i", label: "Info", kind: .info, get: { "x" })] },
        ])
        typed.fieldsView?.drafts["n"] = "8"
        typed.sidebar.select("B")
        XCTAssertEqual(limit, 8)

        // A page the module says changed is read again only while it shows.
        let fields = try XCTUnwrap(vc.fieldsView)
        let reads = fields.reads
        vc.paneDidChange("Calc")
        XCTAssertEqual(fields.reads, reads)
        vc.paneDidChange("Later")
        XCTAssertEqual(fields.reads, reads + 1)
    }
}

@MainActor
final class WelcomeTests: XCTestCase {
    /// File search as a fresh installation has it: off, nothing read yet.
    private let source = FakeIndex([], enabled: false)

    private func rig(index: Bool = true, _ change: (inout MonocleCore.Settings) -> Void = { _ in })
        -> (WelcomeModel, SettingsStore, FakeHotkey, StorageRoot) {
        let (storage, store) = makeStore(change)
        let hotkey = FakeHotkey()
        let source = self.source
        let general = GeneralPaneModel(services: .init(store: store, hotkey: hotkey, themes: NamesOnlyCatalog(),
                                                       launchAtLogin: FakeLogin(), keyName: KeyNames.usANSI, showsWelcome: true,
                                                       themePreview: { _ in nil }))
        let files = index ? FileSearchStepModel(services: .init(store: store, index: { source }, home: fixtureHome)) : nil
        return (WelcomeModel(general: general, files: files), store, hotkey, storage)
    }

    func testStepsAndDone() throws {
        let (vc, store, hotkey, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        var finished = 0
        vc.onFinish = { finished += 1 }

        // Step 1: the shortcut.
        XCTAssertEqual(WelcomeModel.windowTitle, "Welcome to Monocle")
        XCTAssertEqual(vc.steps, [.shortcut, .folders, .theme])
        XCTAssertEqual(vc.step, .shortcut)
        XCTAssertFalse(vc.canGoBack)
        XCTAssertEqual(vc.nextTitle, "Continue")

        // Continue while the recorder is listening: recording stops and the hotkey is given back.
        vc.general.recorder.beginRecording()
        XCTAssertEqual(hotkey.calls, ["suspend"])
        vc.next()
        XCTAssertEqual(hotkey.calls, ["suspend", "resume"])
        XCTAssertEqual(vc.step, .folders)
        XCTAssertTrue(vc.canGoBack)
        XCTAssertEqual(vc.nextTitle, "Continue")

        // Step 2: the defaults are ticked, nothing is written while the user is choosing.
        let files = try XCTUnwrap(vc.files)
        XCTAssertTrue(files.isEnabled)
        XCTAssertEqual(files.folders.map(\.title), ["Desktop", "Documents", "Downloads", "Pictures", "Movies"])
        XCTAssertEqual(files.ticks, [true, true, true, false, false])
        XCTAssertEqual(files.note, FileSearchStepModel.permissionNote)
        files.setTick(1, false)
        files.setTick(3, true)
        XCTAssertEqual(store.settings.indexedFolders, MonocleCore.Settings.defaultIndexedFolders)
        XCTAssertEqual(source.switched, [], "file search is still off: macOS has been asked nothing")

        // Back and forth keeps the choice.
        vc.back()
        XCTAssertEqual(vc.step, .shortcut)
        vc.next()
        XCTAssertEqual(files.ticks, [true, false, true, true, false])

        // Step 3: the theme, then Done writes the folders, switches file search on (this is when
        // the index starts and macOS asks), and finishes.
        vc.next()
        XCTAssertEqual(vc.step, .theme)
        XCTAssertEqual(vc.nextTitle, "Done")
        vc.general.setTheme("Monocle")
        XCTAssertEqual(store.settings.themeName, "Monocle", "the theme applies at once, as in Settings")
        XCTAssertEqual(finished, 0)
        XCTAssertEqual(source.switched, [])
        var foldersAtSwitch: [String] = []
        source.onChange = { foldersAtSwitch = store.settings.indexedFolders }
        vc.next()
        XCTAssertEqual(store.settings.indexedFolders, ["~/Desktop", "~/Downloads", "~/Pictures"])
        XCTAssertEqual(source.switched, [true])
        XCTAssertEqual(foldersAtSwitch, ["~/Desktop", "~/Downloads", "~/Pictures"], "the index is made over the folders that were ticked")
        XCTAssertEqual(SettingsStore(storage: storage).settings.indexedFolders, ["~/Desktop", "~/Downloads", "~/Pictures"], "saved")
        XCTAssertEqual(finished, 1)
        vc.deactivate()
    }

    func testWithoutFileSearch() throws {
        let (vc, _, _, storage) = rig(index: false)
        defer { TemporaryStorage.remove(storage) }
        XCTAssertEqual(vc.steps, [.shortcut, .theme])
        var finished = 0
        vc.onFinish = { finished += 1 }
        vc.next()
        XCTAssertEqual(vc.nextTitle, "Done")
        vc.next()
        XCTAssertEqual(finished, 1)
        XCTAssertEqual(source.switched, [], "no file search: nothing switched")
    }

    func testTurningFileSearchOff() throws {
        let (vc, store, _, storage) = rig { $0.indexedFolders = ["~/Desktop", "~/Documents", "~/Downloads", "/Volumes/Fixture"] }
        defer { TemporaryStorage.remove(storage) }
        let files = try XCTUnwrap(vc.files)
        XCTAssertEqual(files.chosenFolders, ["~/Desktop", "~/Documents", "~/Downloads", "/Volumes/Fixture"], "a folder of the user's own is kept")

        for i in files.ticks.indices { files.setTick(i, false) }
        XCTAssertEqual(files.chosenFolders, ["/Volumes/Fixture"])
        XCTAssertEqual(files.note, FileSearchStepModel.permissionNote, "the user's own folder is still searched")
        store.update { $0.indexedFolders = [] }
        XCTAssertEqual(files.note, FileSearchStepModel.noFoldersNote)
        XCTAssertFalse(files.turnsFileSearchOn, "nowhere to look: Done leaves it off")
        files.setTick(0, true)
        XCTAssertEqual(files.note, FileSearchStepModel.permissionNote)
        store.update { $0.indexedFolders = ["~/Desktop", "/Volumes/Fixture"] }

        files.setEnabled(false)
        XCTAssertFalse(files.isEnabled)
        XCTAssertEqual(files.note, FileSearchStepModel.offNote)
        vc.show(step: 2)
        vc.next()
        XCTAssertEqual(source.switched, [false], "off: nothing is read, so macOS has nothing to ask about")
        XCTAssertFalse(source.isEnabled)
        XCTAssertEqual(store.settings.indexedFolders, ["~/Desktop", "/Volumes/Fixture"], "the list is kept for when it is turned on")
    }

    /// Switched on, but with no folder to look in: Done leaves file search off and the list alone.
    func testDoneWithNoFolderTickedLeavesFileSearchOff() throws {
        let (vc, store, _, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        let files = try XCTUnwrap(vc.files)
        for i in files.ticks.indices { files.setTick(i, false) }
        XCTAssertEqual(files.note, FileSearchStepModel.noFoldersNote)
        vc.show(step: 2)
        vc.next()
        XCTAssertEqual(source.switched, [false])
        XCTAssertEqual(store.settings.indexedFolders, MonocleCore.Settings.defaultIndexedFolders)
    }
}

@MainActor
final class FileSearchTabTests: XCTestCase {
    func testTheSwitchAndTheSummary() throws {
        let (storage, store) = makeStore()
        defer { TemporaryStorage.remove(storage) }
        let source = FakeIndex([], enabled: false)
        var manage = 0
        let tab = IndexPaneViewController(services: .init(store: store, indexStatus: { source }, relay: IndexChangeRelay(),
                                                          locale: Locale(identifier: "en_US"), manageFolders: { manage += 1 }))
        tab.activate()
        XCTAssertFalse(tab.model.isEnabled)
        XCTAssertEqual(tab.model.summary, IndexPaneModel.offMessage)
        tab.model.setFileSearch(true)
        XCTAssertEqual(source.switched, [true])
        XCTAssertTrue(tab.model.isEnabled)
        XCTAssertEqual(tab.model.summary, "0 items in 3 folders.")
        tab.model.manageFolders()
        XCTAssertEqual(manage, 1, "Manage Folders… opens the Folders page")
        XCTAssertEqual(IndexPaneViewController.manageDetail(folders: 3), "3 folders chosen")
        XCTAssertEqual(IndexPaneViewController.manageDetail(folders: 1), "1 folder chosen")
        XCTAssertNotNil(source.onChange)
        tab.deactivate()
        XCTAssertNil(source.onChange, "the index's one listener slot is given back")

        let none = IndexPaneViewController(services: .init(store: store, indexStatus: { nil }, relay: IndexChangeRelay(),
                                                           locale: Locale(identifier: "en_US"), manageFolders: {}))
        XCTAssertFalse(none.model.hasIndex)
        XCTAssertEqual(none.model.summary, IndexPaneModel.noIndexMessage)
    }
}

extension NSViewController {
    static func blank(_ title: String) -> NSViewController {
        let c = NSViewController()
        c.view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        c.title = title
        return c
    }
}
