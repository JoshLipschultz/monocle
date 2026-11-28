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
        XCTAssertNil(presenter.makeWelcome(keyName: KeyNames.usANSI), "no file search: the first launch is the General tab alone")
        var tabs = presenter.makeTabs(version: "1.2", icon: nil, keyName: KeyNames.usANSI)
        XCTAssertEqual(tabs.map(\.id), ["general", "about"],
                       "no Index tab without a file index, no Features tab when no module registered a page")
        XCTAssertEqual(tabs.map { $0.controller.title }, ["General", "About"])
        XCTAssertFalse(presenter.hasIndex)

        // A page with nothing on it (a module whose settings do not apply yet) is no reason for a tab.
        registrar.add(settingsPane: SettingsPane(id: "E", title: "Nothing Yet", symbol: "star") { [] })
        tabs = presenter.makeTabs(version: "1.2", icon: nil, keyName: KeyNames.usANSI)
        XCTAssertEqual(tabs.map(\.id), ["general", "about"])

        registrar.add(settingsPane: SettingsPane(id: "X", title: "Sample", symbol: "star") {
            [SettingsField(id: "on", label: "Sample switch", kind: .toggle, get: { .bool(true) })]
        })
        registrar.provide(ThemeCatalog.self, ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil))
        registrar.provide(IndexStatusSource.self, FakeIndex([]))
        tabs = presenter.makeTabs(version: "1.2", icon: nil, keyName: KeyNames.usANSI)
        XCTAssertTrue(presenter.hasIndex)
        XCTAssertEqual(tabs.map(\.id), ["general", "index", "commands", "about"])
        XCTAssertEqual(tabs.map { $0.controller.title }, ["General", "File Search", "Features", "About"])
        XCTAssertEqual((tabs[2].controller as? CommandsPaneViewController)?.panes.map(\.id), ["X"], "the empty page is left out")
        let general = try XCTUnwrap(tabs[0].controller as? GeneralPaneViewController)
        _ = general.view
        XCTAssertNotNil(general.previewView.image, "the app's catalog is a ThemeStore: the preview is drawn")
        for tab in tabs { XCTAssertNotNil(NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil), tab.symbol) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: WindowPlacement.file(in: storage).path))

        // The Index tab's button reaches System Settings through the presenter's hook and no other way.
        let index = try XCTUnwrap(tabs[1].controller as? IndexPaneViewController)
        _ = index.view
        XCTAssertTrue(opened.isEmpty)
        index.privacyButton.performClick(nil)
        XCTAssertEqual(opened, [IndexPaneModel.filesAndFoldersURL])
        XCTAssertEqual((tabs[3].controller as? AboutPaneViewController)?.taglineLabel.stringValue, AboutPaneViewController.taglineWithFiles)

        // With file search the first launch has two steps.
        let welcome = try XCTUnwrap(presenter.makeWelcome(keyName: KeyNames.usANSI))
        _ = welcome.view
        XCTAssertTrue(welcome.currentStep === welcome.general)
        XCTAssertTrue(welcome.general.hotkeyNote.stringValue.hasPrefix("Press ⌥Space anywhere"))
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

    private func rig(_ change: (inout Settings) -> Void = { _ in }) -> (GeneralPaneViewController, SettingsStore, FakeHotkey, FakeLogin, StorageRoot) {
        let (storage, store) = makeStore(change)
        let hotkey = FakeHotkey(), login = FakeLogin()
        let vc = GeneralPaneViewController(services: .init(store: store, hotkey: hotkey, themes: NamesOnlyCatalog(), launchAtLogin: login,
                                                           keyName: KeyNames.usANSI, themePreview: { _ in nil }))
        _ = vc.view
        vc.activate()
        return (vc, store, hotkey, login, storage)
    }

    func testRecordingSuspendsCommitsAndResumes() throws {
        let (vc, store, hotkey, _, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        let recorder = vc.recorder
        XCTAssertFalse(recorder.handleKey(keyCode: 40, modifiers: .command), "keys are ignored until recording starts")
        recorder.beginRecording()
        XCTAssertEqual(hotkey.calls, ["suspend"])
        XCTAssertEqual(recorder.displayText, "Type Shortcut")
        // Modifiers on their way down are shown; a bare key is refused with a reason and recording goes on.
        recorder.handleKey(keyCode: 58, modifiers: .option)
        XCTAssertEqual(recorder.displayText, "⌥")
        recorder.handleKey(keyCode: 40, modifiers: [])
        XCTAssertTrue(recorder.isRecording)
        XCTAssertEqual(vc.hotkeyNote.stringValue, HotkeyRecorderModel.needsModifierMessage)
        XCTAssertEqual(store.settings.hotkey, .optionSpace)
        // A valid chord: written to the settings, then the hotkey is resumed.
        recorder.handleKey(keyCode: 40, modifiers: [.control, .command])
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(store.settings.hotkey, try HotkeyChord.validated(keyCode: 40, modifiers: 4096 + 256).get())
        XCTAssertEqual(hotkey.calls, ["suspend", "resume"])
        XCTAssertEqual(recorder.displayText, "⌃⌘K")
        XCTAssertEqual(vc.hotkeyNote.stringValue, GeneralPaneViewController.hotkeyHelp)
        XCTAssertEqual(SettingsStore(storage: storage).settings.hotkey, store.settings.hotkey, "saved at once")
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
        XCTAssertEqual(vc.hotkeyNote.stringValue, "⌘K is not available; another app or the system may be using it. Still using ⌥Space.")
        // A later, unrelated change of the hotkey (a hand edit) is not reported as a failure.
        vc.showHotkeyMessage(nil, isProblem: false)
        store.update { $0.hotkey = .optionCommandSpace }
        XCTAssertEqual(vc.hotkeyNote.stringValue, GeneralPaneViewController.hotkeyHelp)
        XCTAssertEqual(vc.recorder.displayText, "⌥⌘Space")
        vc.deactivate()
    }

    /// The first launch: the line under the recorder says which shortcut opens the launcher. A
    /// problem still replaces it, and it comes back when the problem is cleared.
    func testTheFirstLaunchSaysWhichShortcutOpensTheLauncher() {
        let (storage, store) = makeStore()
        defer { TemporaryStorage.remove(storage) }
        let vc = GeneralPaneViewController(services: .init(store: store, hotkey: FakeHotkey(), themes: NamesOnlyCatalog(),
                                                           launchAtLogin: FakeLogin(), keyName: KeyNames.usANSI, showsWelcome: true,
                                                           themePreview: { _ in nil }))
        _ = vc.view
        XCTAssertEqual(vc.hotkeyNote.stringValue,
                       "Press ⌥Space anywhere to open Monocle. To change it, click the shortcut, then press the keys you want.")
        vc.showHotkeyMessage(HotkeyRecorderModel.needsModifierMessage, isProblem: true)
        XCTAssertEqual(vc.hotkeyNote.stringValue, HotkeyRecorderModel.needsModifierMessage)
        vc.showHotkeyMessage(nil, isProblem: false)
        XCTAssertTrue(vc.hotkeyNote.stringValue.hasPrefix("Press ⌥Space anywhere"))
        XCTAssertEqual(vc.formLabels.first?.stringValue, "Shortcut:")
        XCTAssertTrue(GeneralPaneViewController.hotkeyHelp.contains("Escape keeps the current one"))
    }

    func testThemeRowsAndLogin() throws {
        let (vc, store, _, login, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        vc.themePopup.selectItem(withTitle: "Monocle")
        _ = vc.themePopup.target?.perform(vc.themePopup.action, with: vc.themePopup)
        XCTAssertEqual(store.settings.themeName, "Monocle")

        vc.rowsStepper.integerValue = 10
        _ = vc.rowsStepper.target?.perform(vc.rowsStepper.action, with: vc.rowsStepper)
        XCTAssertEqual(store.settings.visibleRowCount, 10)
        XCTAssertEqual(vc.rowsField.integerValue, 10)
        vc.rowsField.integerValue = 99
        _ = vc.rowsField.target?.perform(vc.rowsField.action, with: vc.rowsField)
        XCTAssertEqual(store.settings.visibleRowCount, 20, "clamped to the allowed range")
        XCTAssertEqual(vc.rowsField.integerValue, 20)
        XCTAssertEqual(vc.rowsStepper.minValue, 3)
        XCTAssertEqual(vc.rowsStepper.maxValue, 20)

        // A change made elsewhere (the status menu) shows up.
        store.update { $0.themeName = "Claude Light"; $0.visibleRowCount = 5 }
        XCTAssertEqual(vc.themePopup.titleOfSelectedItem, "Claude Light")
        XCTAssertEqual(vc.rowsStepper.integerValue, 5)

        vc.loginCheckbox.state = .on
        _ = vc.loginCheckbox.target?.perform(vc.loginCheckbox.action, with: vc.loginCheckbox)
        XCTAssertEqual(login.requests, [true])
        XCTAssertEqual(vc.loginCheckbox.state, .on)
        // A refusal is shown and the box goes back to what is true.
        login.failure = "Monocle could not be removed from the login items: denied"
        vc.loginCheckbox.state = .off
        _ = vc.loginCheckbox.target?.perform(vc.loginCheckbox.action, with: vc.loginCheckbox)
        XCTAssertEqual(login.requests, [true, false])
        XCTAssertEqual(vc.loginCheckbox.state, .on)
        XCTAssertEqual(vc.loginNote.stringValue, "Monocle could not be removed from the login items: denied")
        login.failure = nil
        login.state = .requiresApproval
        vc.refreshLogin(error: nil)
        XCTAssertEqual(vc.loginNote.stringValue, SystemLaunchAtLogin.approvalMessage)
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
        -> (IndexPaneViewController, SettingsStore, FakeChooser, StorageRoot) {
        let (storage, store) = makeStore(change)
        let chooser = FakeChooser()
        let vc = IndexPaneViewController(services: .init(store: store, indexStatus: { source }, chooser: chooser,
                                                         openURL: { [weak self] in self?.opened.append($0) }, clock: FixedClock(date: fixedNow), home: fixtureHome, locale: Locale(identifier: "en_US")))
        _ = vc.view
        vc.activate()
        return (vc, store, chooser, storage)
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
        XCTAssertEqual(vc.folderList.selectedID, "/Volumes/Fixture")
        XCTAssertEqual(SettingsStore(storage: storage).settings.indexedFolders.count, 5, "saved at once")

        // One-click suggestions disappear once used.
        XCTAssertEqual(vc.suggestionButtons.map(\.isHidden), [false, false])
        vc.addSuggestion(0)
        XCTAssertEqual(store.settings.indexedFolders.last, "~/Pictures")
        XCTAssertEqual(vc.suggestionButtons.map(\.isHidden), [true, false])
        vc.addSuggestion(1)
        XCTAssertTrue(vc.suggestionRow.isHidden)

        // Remove: the next row takes the selection, so Delete can be pressed again.
        vc.folderList.select("~/Movies")
        vc.remove("~/Movies")
        XCTAssertEqual(vc.folderList.selectedID, "~/Pictures")
        vc.folderList.onDelete?("~/Pictures")
        XCTAssertEqual(store.settings.indexedFolders, ["~/Desktop", "~/Documents", "~/Downloads", "~/Projects", "/Volumes/Fixture"])
        XCTAssertEqual(vc.folderList.rows.count, 5)

        XCTAssertTrue(vc.rescanButton.isEnabled)
        vc.rescan()
        XCTAssertEqual(source.rescans, 1)
        // The index reports progress through its callback; the list follows without polling.
        source.indexFolders = [IndexFolderStatus(path: "~/Desktop", entryCount: 7, isScanning: true)]
        source.onChange?()
        XCTAssertEqual(vc.folderList.rows[0].detail, "7 items")
        XCTAssertEqual(vc.folderList.rows[0].badge?.text, "Scanning")
        XCTAssertEqual(vc.folderList.rowViews[0].badgeView?.badge.style, .progress)

        // The permission button asks the presenter's hook for the Files and Folders pane; nothing else is opened.
        XCTAssertEqual(vc.permissionLabel.stringValue, IndexPaneModel.permissionNote)
        XCTAssertTrue(opened.isEmpty)
        vc.privacyButton.performClick(nil)
        XCTAssertEqual(opened, [IndexPaneModel.filesAndFoldersURL])
        vc.deactivate()
    }

    /// The switch at the top of the tab is the index's own: off, nothing is known about the
    /// folders and there is nothing to rescan; the folder list stays editable either way, so the
    /// folders can be chosen before anything is read.
    func testTheFileSearchSwitch() throws {
        let source = FakeIndex([], enabled: false)
        let (vc, store, chooser, storage) = rig(source: source)
        defer { TemporaryStorage.remove(storage) }
        XCTAssertEqual(vc.enableCheckbox.title, "Find files and folders by name")
        XCTAssertEqual(vc.enableCheckbox.state, .off)
        XCTAssertTrue(vc.enableCheckbox.isEnabled)
        XCTAssertFalse(vc.rescanButton.isEnabled)
        XCTAssertEqual(vc.summaryLabel.stringValue, IndexPaneModel.offMessage)
        XCTAssertEqual(vc.folderList.rows.map(\.detail), ["", "", ""], "not \"Waiting to be scanned\": nothing will scan them")
        chooser.answer = [URL(fileURLWithPath: "/Users/fixture/Projects")]
        vc.addFolders()
        XCTAssertEqual(store.settings.indexedFolders.last, "~/Projects")
        XCTAssertEqual(source.switched, [], "editing the list switches nothing on")

        vc.enableCheckbox.performClick(nil)
        XCTAssertEqual(source.switched, [true])
        XCTAssertEqual(vc.enableCheckbox.state, .on)
        XCTAssertTrue(vc.rescanButton.isEnabled)
        XCTAssertEqual(vc.folderList.rows.map(\.detail), Array(repeating: "Waiting to be scanned", count: 4))
        // Off again: the folders stay listed.
        vc.enableCheckbox.performClick(nil)
        XCTAssertEqual(source.switched, [true, false])
        XCTAssertEqual(store.settings.indexedFolders.count, 4)
        XCTAssertEqual(vc.summaryLabel.stringValue, IndexPaneModel.offMessage)
        // The index changed its mind by itself (a hand-edited settings file): the box follows.
        source.isEnabled = true
        source.onChange?()
        XCTAssertEqual(vc.enableCheckbox.state, .on)
        vc.deactivate()

        // Without an index there is nothing to switch.
        let (bare, _, _, storage2) = rig(source: nil)
        defer { TemporaryStorage.remove(storage2) }
        XCTAssertFalse(bare.enableCheckbox.isEnabled)
        XCTAssertEqual(bare.enableCheckbox.state, .off)
        bare.deactivate()
    }

    func testExclusionRules() throws {
        let (vc, store, _, storage) = rig(source: nil)
        defer { TemporaryStorage.remove(storage) }
        XCTAssertEqual(vc.hiddenCheckbox.state, .on)
        vc.hiddenCheckbox.state = .off
        _ = vc.hiddenCheckbox.target?.perform(vc.hiddenCheckbox.action, with: vc.hiddenCheckbox)
        XCTAssertFalse(store.settings.exclusions.hiddenFiles)
        vc.packagesCheckbox.state = .off
        _ = vc.packagesCheckbox.target?.perform(vc.packagesCheckbox.action, with: vc.packagesCheckbox)
        XCTAssertFalse(store.settings.exclusions.packageContents)

        vc.folderNamesField.stringValue = "vendor,  dist ,vendor"
        _ = vc.folderNamesField.target?.perform(vc.folderNamesField.action, with: vc.folderNamesField)
        XCTAssertEqual(store.settings.exclusions.folderNames, ["vendor", "dist"])
        XCTAssertEqual(vc.folderNamesField.stringValue, "vendor, dist", "tidied after the edit")
        vc.patternsField.stringValue = "*.log, Archive/**/old-*"
        _ = vc.patternsField.target?.perform(vc.patternsField.action, with: vc.patternsField)
        XCTAssertEqual(store.settings.exclusions.patterns, ["*.log", "Archive/**/old-*"])

        // A hand edit of the file shows up while the tab is open.
        store.update { $0.exclusions.hiddenFiles = true }
        XCTAssertEqual(vc.hiddenCheckbox.state, .on)
        vc.deactivate()
        store.update { $0.exclusions.hiddenFiles = false }
        XCTAssertEqual(vc.hiddenCheckbox.state, .on, "a closed tab no longer follows the store")
    }

    func testListSelectionWithKeys() {
        let list = SimpleListView()
        list.setRows([ListRow(id: "a", title: "A"), ListRow(id: "b", title: "B"), ListRow(id: "c", title: "C")], selecting: nil)
        var changes: [String?] = []
        list.onSelectionChange = { changes.append($0) }
        list.moveSelection(by: 1)
        list.moveSelection(by: 1)
        list.moveSelection(by: 1)
        list.moveSelection(by: 1)
        XCTAssertEqual(list.selectedID, "c", "the selection stops at the end")
        list.moveSelection(by: -1)
        XCTAssertEqual(changes, ["a", "b", "c", "b"])
        list.setRows([ListRow(id: "a", title: "A")], selecting: "b")
        XCTAssertNil(list.selectedID)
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
        func fire(_ c: NSControl) { _ = c.target?.perform(c.action, with: c) }

        let confirmer = FakeConfirmer()
        let view = ModuleFieldsView(width: 440, services: ModuleFieldServices(applications: NoApplications(), confirmer: confirmer),
                                    fields: fields)
        let clear = try XCTUnwrap(view.controls["clear"] as? NSButton)
        // Cancel: nothing happens.
        fire(clear)
        XCTAssertEqual(confirmer.asked.map(\.message), ["Clear the history?"])
        XCTAssertEqual(cleared, 0)
        // The question is the field's as it is now, not as it was when the page was drawn.
        items = 7
        confirmer.answer = true
        fire(clear)
        XCTAssertEqual(confirmer.asked.last?.detail, "All 7 items will be deleted.")
        XCTAssertEqual(confirmer.asked.last?.button, "Clear History")
        XCTAssertEqual(confirmer.asked.last?.losesData, true)
        XCTAssertEqual(cleared, 1)
        // A button without a question acts at once and asks nobody.
        fire(try XCTUnwrap(view.controls["update"] as? NSButton))
        XCTAssertEqual(updated, 1)
        XCTAssertEqual(confirmer.asked.count, 2)

        // Drawn with nobody to ask: refused.
        let offscreen = ModuleFieldsView(width: 440, fields: fields)
        fire(try XCTUnwrap(offscreen.controls["clear"] as? NSButton))
        XCTAssertEqual(cleared, 1, "a button that must ask first never runs unasked")
        fire(try XCTUnwrap(offscreen.controls["update"] as? NSButton))
        XCTAssertEqual(updated, 2)
    }

    /// The application chooser kinds: one application as a path, a list as bundle identifiers.
    func testApplicationFields() throws {
        var values: [String: JSONValue] = ["term": "", "keep": ["fixture.quill", "com.fixture.missing"]]
        let apps = FakeApplications()
        let view = ModuleFieldsView(width: 440, services: ModuleFieldServices(applications: apps, confirmer: RefusingConfirmer())) {
            [SettingsField(id: "term", label: "Terminal app", kind: .application(placeholder: "Terminal"),
                           get: { values["term"]! }, set: { values["term"] = $0 }),
             SettingsField(id: "keep", label: "Keep running", kind: .applicationList, get: { values["keep"]! }, set: { values["keep"] = $0 })]
        }
        func fire(_ c: NSControl) { _ = c.target?.perform(c.action, with: c) }

        // One application: the placeholder while none is chosen, then the chosen one by name.
        let picker = try XCTUnwrap(view.controls["term"] as? ApplicationPicker)
        XCTAssertEqual(picker.shownName, "Terminal")
        XCTAssertTrue(picker.resetButton.isHidden, "nothing to go back from")
        fire(picker.chooseButton)                          // cancelled
        XCTAssertEqual(values["term"], "")
        apps.answer = [FakeApplications.lantern]
        fire(picker.chooseButton)
        XCTAssertEqual(apps.asked, [false, false], "one application: a single selection")
        XCTAssertEqual(values["term"], .string("/Fixtures/Applications/Lantern.app"))
        XCTAssertEqual(picker.shownName, "Lantern")
        XCTAssertFalse(picker.resetButton.isHidden)
        XCTAssertEqual(picker.resetButton.title, "Use Default")
        fire(picker.resetButton)
        XCTAssertEqual(values["term"], "")
        XCTAssertEqual(picker.shownName, "Terminal")
        // A path nothing is installed at is shown by its name, not hidden.
        values["term"] = "/Fixtures/Applications/Gone.app"
        view.sync()
        XCTAssertEqual(picker.shownName, "Gone")

        // A list: names for what is installed, the identifier itself for what is not.
        let list = try XCTUnwrap(view.controls["keep"] as? ApplicationListEditor)
        XCTAssertEqual(list.list.rows.map(\.title), ["Quill", "com.fixture.missing"])
        XCTAssertEqual(list.list.rows.map(\.toolTip), ["fixture.quill", "com.fixture.missing. " + ApplicationFields.notInstalledToolTip])
        XCTAssertEqual(list.list.rows.map(\.detail), ["", ApplicationFields.notInstalled])
        // A password manager Monocle ships in a list is named even when it is not installed.
        XCTAssertEqual(ApplicationFields.rows(bundleIDs: ["com.bitwarden.desktop"], catalog: NoApplications()).map(\.title), ["Bitwarden"])
        XCTAssertNil(list.list.rows[1].image, "an outlined placeholder, not somebody's icon")
        XCTAssertNotNil(list.list.rows[0].image)
        XCTAssertFalse(list.addRemove.isEnabled(forSegment: 1), "nothing selected: nothing to remove")
        // Plus: the open panel (many at once); one that is already listed is not added twice.
        apps.answer = [FakeApplications.harbor, FakeApplications.quill,
                       ApplicationInfo(name: "No Identifier", bundleID: nil, path: "/Fixtures/Applications/None.app")]
        list.choose()
        XCTAssertEqual(apps.asked.last, true)
        XCTAssertEqual(values["keep"], ["fixture.quill", "com.fixture.missing", "fixture.harbormail"])
        XCTAssertEqual(list.list.selectedID, "fixture.harbormail")
        XCTAssertTrue(list.addRemove.isEnabled(forSegment: 1))
        // Minus (or Delete): the next row takes the selection.
        list.list.select("com.fixture.missing")
        list.list.onDelete?("com.fixture.missing")
        XCTAssertEqual(values["keep"], ["fixture.quill", "fixture.harbormail"])
        XCTAssertEqual(list.list.selectedID, "fixture.harbormail")
        XCTAssertTrue(view.controls["keep"] === list, "the same control: the list keeps its place and selection")
        // A change made elsewhere is shown.
        values["keep"] = ["fixture.lantern"]
        view.sync()
        XCTAssertEqual(list.list.rows.map(\.title), ["Lantern"])
    }

    /// A table's columns are as wide as what they hold: a keyword column is narrow and the URL
    /// column gets the room, instead of three equal thirds.
    func testTableColumnsFitTheirContent() throws {
        XCTAssertEqual(TextTableEditor.widths(natural: [60, 60], available: 300), [60, 240], "ties: the later column takes the rest")
        XCTAssertEqual(TextTableEditor.widths(natural: [40, 120, 400], available: 360), [44, 120, 196])
        XCTAssertEqual(TextTableEditor.widths(natural: [400, 40, 120], available: 360), [196, 44, 120], "wherever the widest column is")
        XCTAssertEqual(TextTableEditor.widths(natural: [300, 300, 300], available: 300), [100, 100, 100], "nothing to give: equal shares")
        XCTAssertEqual(TextTableEditor.widths(natural: [150, 150, 400], available: 360), [120, 120, 120], "the widest keeps at least three tenths, or all share")
        XCTAssertEqual(TextTableEditor.widths(natural: [200], available: 300), [300])
        let editor = TextTableEditor(columns: ["Keyword", "Name", "URL"],
                                     rows: [["g", "Google", "https://www.google.com/search?q={searchTerms}"],
                                            ["maps", "Google Maps", "https://www.google.com/maps/search/{searchTerms}"]], width: 400)
        let w = editor.columnWidths
        XCTAssertEqual(w.count, 3)
        XCTAssertLessThan(w[0], w[1])
        XCTAssertLessThan(w[1], w[2])
        XCTAssertGreaterThan(w[2], 180, "the URL column has the room")
        let name = ("Google Maps" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]).width
        XCTAssertGreaterThanOrEqual(w[1], name + 10, "a name is shown whole")
        XCTAssertEqual(w.reduce(0, +), 400 - 28 - 18, accuracy: 1)
    }

    func testEveryKindWritesItsValue() throws {
        var values: [String: JSONValue] = ["t": false, "s": "old", "n": 5, "c": "One", "rows": [["a", "b"]]]
        var pressed = 0
        var showExtra = false
        let view = ModuleFieldsView(width: 440) {
            var fields = [
                SettingsField(id: "t", label: "Toggle", kind: .toggle, get: { values["t"]! }, set: { values["t"] = $0; showExtra = $0 == true }),
                SettingsField(id: "s", label: "Text", kind: .text(placeholder: "x"), get: { values["s"]! }, set: { values["s"] = $0 }),
                SettingsField(id: "n", label: "Number", kind: .number(min: 0, max: 10, step: 1), get: { values["n"]! }, set: { values["n"] = $0 }),
                SettingsField(id: "c", label: "Choice", kind: .choice(["One", "Two"]), get: { values["c"]! }, set: { values["c"] = $0 }),
                SettingsField(id: "rows", label: "Table", kind: .table(columns: ["A", "B"]), get: { values["rows"]! }, set: { values["rows"] = $0 }),
                SettingsField(id: "b", label: "Reset", kind: .button(title: "Reset"), get: { .null }, set: { _ in pressed += 1 }),
            ]
            if showExtra { fields.append(SettingsField(id: "x", label: "Extra", kind: .info, get: { "now visible" })) }
            return fields
        }
        func fire(_ c: NSControl) { _ = c.target?.perform(c.action, with: c) }

        let text = try XCTUnwrap(view.controls["s"] as? NSTextField)
        text.stringValue = "new"
        fire(text)
        XCTAssertEqual(values["s"], "new")
        XCTAssertTrue(view.controls["s"] === text, "same fields: the control is kept, so the focus is too")

        let number = try XCTUnwrap(view.controls["n"] as? NSTextField)
        number.doubleValue = 50
        fire(number)
        XCTAssertEqual(values["n"], 10, "clamped to the field's range")
        XCTAssertEqual(number.doubleValue, 10)

        let popup = try XCTUnwrap(view.controls["c"] as? NSPopUpButton)
        popup.selectItem(withTitle: "Two")
        fire(popup)
        XCTAssertEqual(values["c"], "Two")

        let button = try XCTUnwrap(view.controls["b"] as? NSButton)
        fire(button)
        XCTAssertEqual(pressed, 1)

        let table = try XCTUnwrap(view.controls["rows"] as? TextTableEditor)
        table.edit(row: 0, column: 1, to: "c")
        XCTAssertEqual(values["rows"], [["a", "c"]])
        table.addRow()
        XCTAssertEqual(values["rows"], [["a", "c"], ["", ""]])
        XCTAssertEqual(table.fields.count, 2)
        table.removeRow(0)
        XCTAssertEqual(values["rows"], [["", ""]])

        // A change that makes another field appear rebuilds the form (on the next turn of the run loop).
        let toggle = try XCTUnwrap(view.controls["t"] as? NSButton)
        toggle.state = .on
        fire(toggle)
        XCTAssertEqual(values["t"], true)
        XCTAssertNil(view.controls["x"])
        let rebuilt = expectation(description: "rebuilt")
        DispatchQueue.main.async { rebuilt.fulfill() }
        wait(for: [rebuilt], timeout: 2)
        XCTAssertEqual((view.controls["x"] as? NSTextField)?.stringValue, "now visible")
        XCTAssertEqual((view.controls["t"] as? NSButton)?.state, .on)
    }
}

@MainActor
final class WelcomeTests: XCTestCase {
    /// File search as a fresh installation has it: off, nothing read yet.
    private let source = FakeIndex([], enabled: false)

    private func rig(_ change: (inout Settings) -> Void = { _ in })
        -> (WelcomeViewController, SettingsStore, FakeHotkey, StorageRoot) {
        let (storage, store) = makeStore(change)
        let hotkey = FakeHotkey()
        let source = self.source
        let general = GeneralPaneViewController(services: .init(store: store, hotkey: hotkey, themes: NamesOnlyCatalog(),
                                                                launchAtLogin: FakeLogin(), keyName: KeyNames.usANSI, showsWelcome: true,
                                                                themePreview: { _ in nil }))
        let files = FileSearchStepViewController(services: .init(store: store, index: { source }, home: fixtureHome))
        let vc = WelcomeViewController(general: general, files: files)
        _ = vc.view
        return (vc, store, hotkey, storage)
    }

    func testStepsAndDone() throws {
        let (vc, store, hotkey, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        var finished = 0
        vc.onFinish = { finished += 1 }

        // Step 1: the shortcut.
        XCTAssertEqual(vc.title, "Welcome to Monocle")
        XCTAssertEqual(vc.stepLabel.stringValue, "Step 1 of 2")
        XCTAssertTrue(vc.backButton.isHidden)
        XCTAssertEqual(vc.nextButton.title, "Continue")
        XCTAssertEqual(vc.nextButton.keyEquivalent, "\r")
        XCTAssertTrue(vc.general.view.superview === vc.view)
        XCTAssertEqual(vc.preferredContentSize.height, vc.general.preferredContentSize.height + WelcomeViewController.barHeight)

        // Continue while the recorder is listening: recording stops and the hotkey is given back.
        vc.general.recorder.beginRecording()
        XCTAssertEqual(hotkey.calls, ["suspend"])
        vc.nextButton.performClick(nil)
        XCTAssertEqual(hotkey.calls, ["suspend", "resume"])
        XCTAssertEqual(vc.stepIndex, 1)
        XCTAssertEqual(vc.stepLabel.stringValue, "Step 2 of 2")
        XCTAssertFalse(vc.backButton.isHidden)
        XCTAssertEqual(vc.nextButton.title, "Done")
        XCTAssertNil(vc.general.view.superview)
        XCTAssertTrue(vc.files.view.superview === vc.view)
        XCTAssertEqual(vc.preferredContentSize.height, vc.files.preferredContentSize.height + WelcomeViewController.barHeight)

        // Step 2: the defaults are ticked, nothing is written while the user is choosing.
        XCTAssertEqual(vc.files.enableCheckbox.state, .on)
        XCTAssertEqual(vc.files.folderCheckboxes.map(\.title), ["Desktop", "Documents", "Downloads", "Pictures", "Movies"])
        XCTAssertEqual(vc.files.ticks, [true, true, true, false, false])
        XCTAssertEqual(vc.files.noteLabel.stringValue, FileSearchStepViewController.permissionNote)
        vc.files.folderCheckboxes[1].performClick(nil)
        vc.files.folderCheckboxes[3].performClick(nil)
        XCTAssertEqual(store.settings.indexedFolders, Settings.defaultIndexedFolders)
        XCTAssertEqual(source.switched, [], "file search is still off: macOS has been asked nothing")

        // Back and forth keeps the choice.
        vc.backButton.performClick(nil)
        XCTAssertEqual(vc.stepIndex, 0)
        XCTAssertTrue(vc.general.view.superview === vc.view)
        vc.nextButton.performClick(nil)
        XCTAssertEqual(vc.files.ticks, [true, false, true, true, false])

        // Done writes the folders, then switches file search on (this is when the index starts and
        // macOS asks), and finishes.
        XCTAssertEqual(finished, 0)
        var foldersAtSwitch: [String] = []
        source.onChange = { foldersAtSwitch = store.settings.indexedFolders }
        vc.nextButton.performClick(nil)
        XCTAssertEqual(store.settings.indexedFolders, ["~/Desktop", "~/Downloads", "~/Pictures"])
        XCTAssertEqual(source.switched, [true])
        XCTAssertEqual(foldersAtSwitch, ["~/Desktop", "~/Downloads", "~/Pictures"], "the index is made over the folders that were ticked")
        XCTAssertEqual(SettingsStore(storage: storage).settings.indexedFolders, ["~/Desktop", "~/Downloads", "~/Pictures"], "saved")
        XCTAssertEqual(finished, 1)
        vc.deactivate()
    }

    func testTurningFileSearchOff() throws {
        let (vc, store, _, storage) = rig { $0.indexedFolders = ["~/Desktop", "~/Documents", "~/Downloads", "/Volumes/Fixture"] }
        defer { TemporaryStorage.remove(storage) }
        vc.show(step: 1)
        let files = vc.files
        let tall = files.preferredContentSize.height
        XCTAssertEqual(files.chosenFolders, ["~/Desktop", "~/Documents", "~/Downloads", "/Volumes/Fixture"], "a folder of the user's own is kept")

        for box in files.folderCheckboxes where box.state == .on { box.performClick(nil) }
        XCTAssertEqual(files.chosenFolders, ["/Volumes/Fixture"])
        XCTAssertEqual(files.noteLabel.stringValue, FileSearchStepViewController.permissionNote, "the user's own folder is still searched")
        store.update { $0.indexedFolders = [] }
        files.refresh()
        XCTAssertEqual(files.noteLabel.stringValue, FileSearchStepViewController.noFoldersNote)
        XCTAssertFalse(files.turnsFileSearchOn, "nowhere to look: Done leaves it off")
        files.folderCheckboxes[0].performClick(nil)
        XCTAssertEqual(files.noteLabel.stringValue, FileSearchStepViewController.permissionNote)
        store.update { $0.indexedFolders = ["~/Desktop", "/Volumes/Fixture"] }

        files.enableCheckbox.performClick(nil)
        XCTAssertFalse(files.isEnabled)
        XCTAssertEqual(files.folderCheckboxes.map(\.isEnabled), [false, false, false, false, false])
        XCTAssertEqual(files.noteLabel.stringValue, FileSearchStepViewController.offNote)
        XCTAssertLessThanOrEqual(files.preferredContentSize.height, tall)
        XCTAssertEqual(vc.preferredContentSize.height, files.preferredContentSize.height + WelcomeViewController.barHeight,
                       "the window follows the step")
        vc.next()
        XCTAssertEqual(source.switched, [false], "off: nothing is read, so macOS has nothing to ask about")
        XCTAssertFalse(source.isEnabled)
        XCTAssertEqual(store.settings.indexedFolders, ["~/Desktop", "/Volumes/Fixture"], "the list is kept for when it is turned on")
    }

    /// Ticked, but with no folder to look in: Done leaves file search off and the list alone.
    func testDoneWithNoFolderTickedLeavesFileSearchOff() throws {
        let (vc, store, _, storage) = rig()
        defer { TemporaryStorage.remove(storage) }
        vc.show(step: 1)
        for box in vc.files.folderCheckboxes where box.state == .on { box.performClick(nil) }
        XCTAssertEqual(vc.files.noteLabel.stringValue, FileSearchStepViewController.noFoldersNote)
        vc.next()
        XCTAssertEqual(source.switched, [false])
        XCTAssertEqual(store.settings.indexedFolders, Settings.defaultIndexedFolders)
    }
}
