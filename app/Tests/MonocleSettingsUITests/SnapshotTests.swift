import AppKit
import XCTest
import MonocleCore
import MonocleUI
import MonocleTestSupport
@testable import MonocleSettingsUI

/// Every tab, laid out at its own size and drawn into build/snapshots/settings-*.png.
/// No window, no open panel, no login item, no real folder: fakes and fixtures only.
@MainActor
final class SnapshotTests: XCTestCase {
    private var storages: [StorageRoot] = []
    override func tearDown() async throws {
        await MainActor.run { storages.forEach(TemporaryStorage.remove); storages = [] }
    }

    func general(catalog: (any ThemeCatalog)?, login: FakeLogin = FakeLogin(), hotkey: FakeHotkey = FakeHotkey(), welcome: Bool = false,
                 change: (inout Settings) -> Void = { _ in }) -> (GeneralPaneViewController, SettingsStore) {
        let (storage, store) = makeStore(change)
        storages.append(storage)
        var cache: [String: CGImage] = [:]
        let vc = GeneralPaneViewController(services: .init(
            store: store, hotkey: hotkey, themes: catalog, launchAtLogin: login, keyName: KeyNames.usANSI, showsWelcome: welcome,
            themePreview: { name in
                if let c = cache[name] { return c }
                guard let theme = ThemePreview.theme(named: name, in: catalog) else { return nil }
                cache[name] = ThemePreview.image(for: theme)
                return cache[name]
            }))
        return (vc, store)
    }

    func index(source: FakeIndex?, change: (inout Settings) -> Void = { _ in }) -> (IndexPaneViewController, SettingsStore, FakeChooser) {
        let (storage, store) = makeStore(change)
        storages.append(storage)
        let chooser = FakeChooser()
        let vc = IndexPaneViewController(services: .init(store: store, indexStatus: { source }, chooser: chooser, openURL: { _ in },
                                                         clock: FixedClock(date: fixedNow), home: fixtureHome,
                                                         locale: Locale(identifier: "en_US")))
        return (vc, store, chooser)
    }

    func testGeneralWithThemePreview() throws {
        let themes = ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil)
        XCTAssertEqual(themes.themes.count, 6)
        let (vc, store) = general(catalog: themes)
        let r = try render(vc)
        try writeSnapshot(r.image, "settings-general.png")
        assertNothingClipped(vc.view)
        assertLabelColumn(vc.formLabels, in: vc.view)
        XCTAssertEqual(vc.themePopup.itemTitles, themes.themeNames)
        XCTAssertEqual(vc.themePopup.titleOfSelectedItem, "Claude Dark")
        XCTAssertNotNil(vc.previewView.image)
        XCTAssertEqual(vc.recorder.displayText, "⌥Space")
        XCTAssertEqual(vc.rowsField.integerValue, 9)

        // Dark appearance, another theme, a chord with every modifier.
        store.update { $0.themeName = "Claude Light"; $0.visibleRowCount = 12 }
        vc.refresh()
        XCTAssertEqual(vc.themePopup.titleOfSelectedItem, "Claude Light")
        let dark = try render(vc, dark: true)
        try writeSnapshot(dark.image, "settings-general-dark.png")
    }

    /// The first launch, with the theme that follows the Mac's appearance picked.
    func testGeneralOnTheFirstLaunchWithTheSystemTheme() throws {
        let themes = ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil)
        themes.systemIsDark = { true }
        let (vc, store) = general(catalog: themes, welcome: true) { $0.themeName = "System" }
        let r = try render(vc)
        try writeSnapshot(r.image, "settings-general-welcome.png")
        assertNothingClipped(vc.view)
        assertLabelColumn(vc.formLabels, in: vc.view)
        XCTAssertTrue(vc.hotkeyNote.stringValue.hasPrefix("Press ⌥Space anywhere to open Monocle."))
        XCTAssertEqual(vc.themePopup.titleOfSelectedItem, "System", "the pop-up shows what is saved, not what it resolves to")
        XCTAssertEqual(vc.themePopup.itemTitles, ["Claude Dark", "Claude Light", "Claude Code", "System", "System Light", "System Dark", "Monocle"])
        XCTAssertNotNil(vc.previewView.image, "the preview is the system theme for the Mac's appearance")
        XCTAssertEqual(store.settings.themeName, "System")
    }

    func testGeneralNamesOnlyAndMessages() throws {
        let login = FakeLogin(.unavailable(SystemLaunchAtLogin.notAnAppMessage))
        let (vc, _) = general(catalog: NamesOnlyCatalog(), login: login)
        _ = vc.view
        XCTAssertNil(vc.previewView.superview, "no preview without themes to draw")
        vc.recorder.beginRecording()
        vc.recorder.handleKey(keyCode: 0, modifiers: [])
        XCTAssertEqual(vc.hotkeyNote.stringValue, HotkeyRecorderModel.needsModifierMessage)
        XCTAssertFalse(vc.loginCheckbox.isEnabled)
        let r = try render(vc)
        try writeSnapshot(r.image, "settings-general-names-only-recording.png")
        assertNothingClipped(vc.view)
        assertLabelColumn(vc.formLabels, in: vc.view)
        vc.recorder.cancelRecording()
    }

    func testGeneralWithoutCatalogStillShowsSavedTheme() throws {
        let (vc, _) = general(catalog: nil) { $0.themeName = "Hand Written" }
        _ = try render(vc)
        XCTAssertEqual(vc.themePopup.itemTitles, ["Hand Written"])
        XCTAssertFalse(vc.themePopup.isEnabled)
        assertNothingClipped(vc.view)
    }

    func testIndexWithStatus() throws {
        let folders = ["~/Desktop", "~/Documents", "~/Downloads", "~/Projects/A Rather Long Folder Name/Client Work/2026/Archive", "/Volumes/Fixture"]
        let source = FakeIndex([
            IndexFolderStatus(path: folders[0], entryCount: 412, lastScan: fixedNow.addingTimeInterval(-300)),
            IndexFolderStatus(path: folders[1], entryCount: 48_211, lastScan: fixedNow.addingTimeInterval(-7200)),
            IndexFolderStatus(path: folders[2], entryCount: 1, isScanning: true),
            IndexFolderStatus(path: folders[3], entryCount: 0, accessDenied: true),
        ])
        let (vc, _, _) = index(source: source) { $0.indexedFolders = folders; $0.exclusions.patterns = ["*.log", "Archive/**/old-*"] }
        _ = vc.view
        vc.activate()
        vc.folderList.select(folders[1])
        let r = try render(vc)
        try writeSnapshot(r.image, "settings-index.png")
        assertNothingClipped(vc.view)
        assertLabelColumn(vc.formLabels, in: vc.view)
        // The status text of every row is shown whole; only the path may be shortened.
        for row in vc.folderList.rowViews where !row.row.detail.isEmpty {
            let need = (row.row.detail as NSString).size(withAttributes: [.font: row.detail.font as Any]).width
            XCTAssertGreaterThanOrEqual(row.detail.frame.width, need, "status cut off: \(row.row.detail)")
            XCTAssertLessThanOrEqual(row.title.frame.maxX, row.detail.frame.minX, "path runs into the status")
        }
        // Badges: whole, inside the row, right of everything else.
        let badges = vc.folderList.rowViews.compactMap(\.badgeView)
        XCTAssertEqual(badges.map(\.badge.text), ["Scanning", "No Access"])
        for row in vc.folderList.rowViews {
            guard let badge = row.badgeView else { continue }
            XCTAssertGreaterThanOrEqual(badge.frame.width, badge.label.intrinsicContentSize.width, "badge cut off")
            XCTAssertTrue(row.bounds.contains(badge.frame))
            XCTAssertLessThanOrEqual(row.title.frame.maxX, badge.frame.minX, "path runs into the badge")
            if !row.row.detail.isEmpty { XCTAssertLessThanOrEqual(row.detail.frame.maxX, badge.frame.minX) }
        }
        XCTAssertFalse(vc.privacyButton.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(vc.permissionLabel.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(vc.rescanButton.isEnabled)
        XCTAssertTrue(vc.addRemove.isEnabled(forSegment: 1))
        XCTAssertNotNil(source.onChange)
        XCTAssertEqual(vc.folderList.rows.map(\.detail), ["412 items · scanned 5 minutes ago", "48,211 items · scanned 2 hours ago",
                                                          "1 item", "", "Waiting to be scanned"])
        try writeSnapshot(try render(vc, dark: true).image, "settings-index-dark.png")
        vc.deactivate()
        XCTAssertNil(source.onChange, "the index's one listener slot is given back")
    }

    /// File search switched off (a fresh installation), and a folder with something wrong with it.
    func testIndexSwitchedOffAndWithAProblem() throws {
        let off = FakeIndex([], enabled: false)
        let (vc, _, _) = index(source: off)
        _ = vc.view
        vc.activate()
        try writeSnapshot(try render(vc).image, "settings-index-off.png")
        assertNothingClipped(vc.view)
        assertLabelColumn(vc.formLabels, in: vc.view)
        XCTAssertEqual(vc.enableCheckbox.state, .off)
        XCTAssertFalse(vc.rescanButton.isEnabled)
        vc.deactivate()

        let folders = ["~/Documents", "~/Gone", "/Volumes/Fixture"]
        let source = FakeIndex([
            IndexFolderStatus(path: folders[0], entryCount: 9_302, lastScan: fixedNow.addingTimeInterval(-60)),
            IndexFolderStatus(path: folders[1], entryCount: 0, problem: "Folder not found"),
            IndexFolderStatus(path: folders[2], entryCount: 118, problem: "Scan incomplete"),
        ])
        let (troubled, _, _) = index(source: source) { $0.indexedFolders = folders }
        _ = troubled.view
        troubled.activate()
        try writeSnapshot(try render(troubled).image, "settings-index-problem.png")
        assertNothingClipped(troubled.view)
        XCTAssertEqual(troubled.folderList.rowViews.compactMap(\.badgeView).map(\.badge.text), ["Not Found", "Incomplete"])
        for row in troubled.folderList.rowViews where !row.row.detail.isEmpty {
            let need = (row.row.detail as NSString).size(withAttributes: [.font: row.detail.font as Any]).width
            XCTAssertGreaterThanOrEqual(row.detail.frame.width, need, "status cut off: \(row.row.detail)")
        }
        troubled.deactivate()
    }

    func testIndexWithoutAnIndex() throws {
        let (vc, _, _) = index(source: nil)
        _ = vc.view
        vc.activate()
        let r = try render(vc)
        try writeSnapshot(r.image, "settings-index-no-source.png")
        assertNothingClipped(vc.view)
        XCTAssertFalse(vc.rescanButton.isEnabled)
        XCTAssertEqual(vc.summaryLabel.stringValue, IndexPaneModel.noIndexMessage)
        XCTAssertEqual(vc.folderList.rows.map(\.title), Settings.defaultIndexedFolders)
        XCTAssertEqual(vc.folderList.rows.map(\.detail), ["", "", ""])
        vc.deactivate()
    }

    func testIndexWithNoFolders() throws {
        let (vc, _, _) = index(source: FakeIndex([])) { $0.indexedFolders = []; $0.exclusions.folderNames = [] }
        _ = vc.view
        vc.activate()
        let r = try render(vc)
        try writeSnapshot(r.image, "settings-index-empty.png")
        assertNothingClipped(vc.view)
        XCTAssertFalse(vc.rescanButton.isEnabled)
        XCTAssertFalse(vc.addRemove.isEnabled(forSegment: 1))
        vc.deactivate()
    }

    func testCommands() throws {
        var values: [String: JSONValue] = ["on": true, "confirm": true, "engine": "Second", "max": 200, "name": ""]
        func field(_ id: String, _ label: String, _ kind: SettingsField.Kind, help: String = "") -> SettingsField {
            SettingsField(id: id, label: label, help: help, kind: kind, get: { values[id] ?? .null }, set: { values[id] = $0 })
        }
        let panes = [
            SettingsPane(id: "A", title: "Sample Commands", symbol: "power") {
                [field("on", "Show sample commands in results", .toggle, help: "Type a command’s name, such as Sleep or Lock Screen, and press Return."),
                 field("confirm", "Ask before commands that end your session", .toggle),
                 field("name", "Opens with", .text(placeholder: "Terminal"), help: "Leave empty for the standard application."),
                 field("engine", "Default engine", .choice(["First", "Second", "Third"])),
                 field("max", "History size", .number(min: 10, max: 1000, step: 10), help: "Older entries are removed."),
                 SettingsField(id: "info", label: "A label that is much too long for its column", kind: .info,
                               get: { "Read-only text that is long enough to wrap onto a second line inside the control column of the form." }),
                 field("clear", "History", .button(title: "Clear History…")),
                 SettingsField(id: "table", label: "Keywords", kind: .table(columns: ["Keyword", "Name", "URL"]),
                               get: { [["g", "Sample Search", "https://example.com/?q={query}"], ["w", "Sample Wiki", "https://example.org/{query}"]] })]
            },
            SettingsPane(id: "B", title: "Calculator", symbol: "equal.square") { [field("on", "Show calculations in results", .toggle)] },
            SettingsPane(id: "C", title: "Emoji", symbol: "face.smiling") { [] },
        ]
        var clip = true
        let all = CommandsModel.panes(settingsPanes: panes, menuCommands: [
            MenuCommand(title: "Update Rates Now") {},
            MenuCommand(title: "Clipboard History", isChecked: { clip }) { clip.toggle() },
        ])
        // A page with nothing on it is left out, and the status menu's switches get no page of
        // their own (each is on its module's page). Pages no order knows are listed by title.
        XCTAssertEqual(all.map(\.title), ["Calculator", "Sample Commands"])
        let vc = CommandsPaneViewController(panes: all)
        _ = vc.view
        vc.sidebar.select("A")
        let r = try render(vc)
        try writeSnapshot(r.image, "settings-commands.png")
        assertNothingClipped(vc.view)
        XCTAssertEqual(vc.selectedPaneID, "A")
        let fields = try XCTUnwrap(vc.fieldsView)
        assertLabelColumn(fields.formLabels, in: fields)

        // A change goes to the module at once and the control stays (same fields came back).
        let box = try XCTUnwrap(fields.controls["on"] as? NSButton)
        box.state = .off
        _ = box.target?.perform(box.action, with: box)
        XCTAssertEqual(values["on"], false)
        XCTAssertTrue(fields.controls["on"] === box)
        let popup = try XCTUnwrap(fields.controls["engine"] as? NSPopUpButton)
        XCTAssertEqual(popup.titleOfSelectedItem, "Second")

        _ = clip

        // Clicking the empty part of the list keeps the page.
        vc.sidebar.select(nil)
        XCTAssertEqual(vc.selectedPaneID, "A")
        XCTAssertEqual(vc.sidebar.selectedID, "A")
    }

    func welcome(_ change: (inout Settings) -> Void = { _ in }) -> WelcomeViewController {
        let themes = ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil)
        let (general, store) = general(catalog: themes, welcome: true, change: change)
        return WelcomeViewController(general: general,
                                     files: FileSearchStepViewController(services: .init(store: store, index: { nil }, home: fixtureHome)))
    }

    func testWelcomeSteps() throws {
        let vc = welcome()
        _ = vc.view
        var r = try render(vc)
        try writeSnapshot(r.image, "settings-welcome-shortcut.png")
        assertNothingClipped(vc.view)
        assertLabelColumn(vc.general.formLabels, in: vc.view)

        vc.next()
        r = try render(vc)
        try writeSnapshot(r.image, "settings-welcome-files.png")
        assertNothingClipped(vc.view)
        assertLabelColumn(vc.files.formLabels, in: vc.view)
        // The buttons sit in the bar under the step, Done at the right margin.
        let done = vc.nextButton.convert(vc.nextButton.bounds, to: vc.view)
        let back = vc.backButton.convert(vc.backButton.bounds, to: vc.view)
        XCTAssertEqual(done.maxX, PaneMetrics.width - PaneMetrics.margin, accuracy: 0.5)
        XCTAssertLessThan(back.maxX, done.minX)
        XCTAssertGreaterThanOrEqual(done.minY, vc.files.view.frame.maxY)
        try writeSnapshot(try render(vc, dark: true).image, "settings-welcome-files-dark.png")

        vc.files.enableCheckbox.performClick(nil)
        r = try render(vc)
        try writeSnapshot(r.image, "settings-welcome-files-off.png")
        assertNothingClipped(vc.view)
        vc.deactivate()
    }

    func testAboutWithFiles() throws {
        let vc = AboutPaneViewController(version: "0.1.0", icon: nil, findsFiles: true)
        let r = try render(vc)
        try writeSnapshot(r.image, "settings-about-files.png")
        assertNothingClipped(vc.view)
        XCTAssertEqual(vc.taglineLabel.stringValue, "A fast keyboard launcher for apps, files, commands and quick answers.")
    }

    func testAbout() throws {
        let vc = AboutPaneViewController(version: "0.1.0", icon: nil)
        let r = try render(vc)
        try writeSnapshot(r.image, "settings-about.png")
        assertNothingClipped(vc.view)
        XCTAssertEqual(vc.versionLabel.stringValue, "Version 0.1.0")
        XCTAssertEqual(vc.nameLabel.stringValue, "Monocle")
    }
}
