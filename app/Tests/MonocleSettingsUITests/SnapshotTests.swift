import AppKit
import SwiftUI
import XCTest
import MonocleCore
import MonocleUI
import MonocleTestSupport
@testable import MonocleSettingsUI

/// Every Settings tab and every step of the first-run window, laid out at its own size and drawn
/// into build/snapshots/settings-*.png and welcome-*.png in light and dark. No window, no open
/// panel, no login item, no real folder: fakes and fixtures only.
@MainActor
final class SnapshotTests: XCTestCase {
    private var storages: [StorageRoot] = []
    override func tearDown() async throws {
        await MainActor.run { storages.forEach(TemporaryStorage.remove); storages = [] }
    }

    func themes(dark: Bool = false) -> ThemeStore {
        let store = ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil)
        store.systemIsDark = { dark }
        return store
    }

    func generalServices(catalog: (any ThemeCatalog)?, login: FakeLogin = FakeLogin(), hotkey: FakeHotkey = FakeHotkey(),
                         welcome: Bool = false, change: (inout MonocleCore.Settings) -> Void = { _ in })
        -> (GeneralPaneModel.Services, SettingsStore) {
        let (storage, store) = makeStore(change)
        storages.append(storage)
        var cache: [String: CGImage] = [:]
        return (GeneralPaneModel.Services(
            store: store, hotkey: hotkey, themes: catalog, launchAtLogin: login, keyName: KeyNames.usANSI, showsWelcome: welcome,
            themePreview: { name in
                if let c = cache[name] { return c }
                guard let theme = ThemePreview.theme(named: name, in: catalog) else { return nil }
                cache[name] = ThemePreview.thumbnail(for: theme)
                return cache[name]
            }), store)
    }

    func testGeneral() throws {
        let catalog = themes()
        let (services, store) = generalServices(catalog: catalog)
        let vc = GeneralPaneViewController(services: services)
        XCTAssertEqual(vc.model.themeNames, ["System", "System Light", "System Dark", "Claude Dark", "Claude Light", "Claude Code", "Monocle"])
        XCTAssertTrue(vc.model.hasThumbnails)
        XCTAssertTrue(vc.model.materialApplies)
        try writeSnapshot(try render(vc).image, "settings-general-light.png")
        XCTAssertEqual(vc.preferredContentSize.width, PaneMetrics.formWidth)

        // Dark, with a theme the material does not apply to and the options switched on (a
        // page opened on these values: a switch flipped in place animates, and a picture of it
        // mid-animation shows nothing useful).
        // A shortcut other than the default, so the recorder shows its clear button.
        store.update { $0.themeName = "Claude Dark"; $0.visibleRowCount = 12; $0.hotkey = .optionCommandSpace }
        vc.model.setShowRowShortcuts(true)
        vc.model.setInstantSendText(true)
        XCTAssertFalse(vc.model.materialApplies)
        XCTAssertTrue(vc.model.showRowShortcuts)
        let reopened = GeneralPaneViewController(services: services)
        XCTAssertTrue(reopened.model.instantSendText)
        try writeSnapshot(try render(reopened, dark: true).image, "settings-general-dark.png")
    }

    /// Only names known (no theme to draw), a refused key while recording, and no login item.
    func testGeneralNamesOnlyAndMessages() throws {
        let login = FakeLogin(.unavailable(SystemLaunchAtLogin.notAnAppMessage))
        let (services, _) = generalServices(catalog: NamesOnlyCatalog(), login: login) { $0.themeName = "Claude Dark" }
        let vc = GeneralPaneViewController(services: services)
        XCTAssertFalse(vc.model.hasThumbnails, "no thumbnails without themes to draw: a pop-up instead")
        vc.recorder.beginRecording()
        vc.recorder.handleKey(keyCode: 0, modifiers: [])
        XCTAssertEqual(vc.model.hotkeyNote, HotkeyRecorderModel.needsModifierMessage)
        XCTAssertFalse(vc.model.canChangeLogin)
        try writeSnapshot(try render(vc).image, "settings-general-names-only-recording.png")
        vc.recorder.cancelRecording()
    }

    func fileSearch(source: FakeIndex?, change: (inout MonocleCore.Settings) -> Void = { _ in }) -> IndexPaneViewController {
        let (storage, store) = makeStore(change)
        storages.append(storage)
        return IndexPaneViewController(services: .init(store: store, indexStatus: { source }, relay: IndexChangeRelay(),
                                                       locale: Locale(identifier: "en_US"), manageFolders: {}))
    }

    func testFileSearch() throws {
        let folders = ["~/Desktop", "~/Documents", "~/Downloads", "~/Archive"]
        let source = FakeIndex([
            IndexFolderStatus(path: folders[0], entryCount: 412, lastScan: fixedNow.addingTimeInterval(-300)),
            IndexFolderStatus(path: folders[1], entryCount: 48_211, lastScan: fixedNow.addingTimeInterval(-7200)),
            IndexFolderStatus(path: folders[2], entryCount: 1, isScanning: true),
            IndexFolderStatus(path: folders[3], entryCount: 0, accessDenied: true),
        ])
        let vc = fileSearch(source: source) { $0.indexedFolders = folders }
        vc.activate()
        for dark in [false, true] {
            try writeSnapshot(try render(vc, dark: dark).image, "settings-file-search-\(dark ? "dark" : "light").png")
        }
        vc.deactivate()

        let off = fileSearch(source: FakeIndex([], enabled: false))
        off.activate()
        try writeSnapshot(try render(off).image, "settings-file-search-off.png")
        off.deactivate()
    }

    func featurePanes(values: @escaping () -> [String: JSONValue], set: @escaping (String, JSONValue) -> Void) -> [SettingsPane] {
        func field(_ id: String, _ label: String, _ kind: SettingsField.Kind, help: String = "") -> SettingsField {
            SettingsField(id: id, label: label, help: help, kind: kind, get: { values()[id] ?? .null }, set: { set(id, $0) })
        }
        return [
            SettingsPane(id: "Calc", title: "Calculator", symbol: "equal.square") {
                [field("on", "Show calculations in results", .toggle, help: "Type a sum such as 12 * 4 to see the answer as you type."),
                 field("format", "Number format", .choice(["Automatic", "1,234.5", "1.234,5"])),
                 SettingsField(id: "currency", label: "Currencies", kind: .info, get: { "Rates from 28 Nov 2026" })]
            },
            SettingsPane(id: "Clipboard", title: "Clipboard History", symbol: "list.clipboard") {
                [field("clip", "Keep a history of what you copy", .toggle,
                       help: "Text and file paths you copy are kept on this Mac only. Type “clip” and a space to search them."),
                 SettingsField(id: "status", label: "Status", kind: .info, get: { "Recording · 3 items" }),
                 field("max", "Items to keep", .number(min: 10, max: 1000, step: 10), help: "Pinned items do not count."),
                 field("apps", "Never record from", .applicationList, help: "Copies made while one of these apps is in front are skipped."),
                 field("clear", "Clear Clipboard History…", .button(title: "Clear Clipboard History…"),
                       help: "Deletes every item, pinned ones included.")]
            },
            SettingsPane(id: "Actions", title: "Open in Terminal", symbol: "terminal") {
                [field("term", "Open folders in", .application(placeholder: "Terminal")),
                 SettingsField(id: "problem", label: "Problem", kind: .info, get: { "The app chosen before is not installed." })]
            },
            SettingsPane(id: "Sample", title: "Keywords Sample", symbol: "star") {
                [field("rows", "Searches", .table(columns: ["Keyword", "Name", "URL"]), help: "Type a keyword and a space, then the search.")]
            },
        ]
    }

    func testFeatures() throws {
        var values: [String: JSONValue] = ["on": true, "format": "Automatic", "clip": true, "max": 200,
                                           "apps": ["fixture.quill", "com.bitwarden.desktop"], "term": "",
                                           "rows": [["g", "Google", "https://www.google.com/search?q={searchTerms}"],
                                                    ["w", "Wikipedia", "https://en.wikipedia.org/w/index.php?search={searchTerms}"]]]
        let panes = featurePanes(values: { values }, set: { values[$0] = $1 })
        let vc = CommandsPaneViewController(panes: CommandsModel.panes(settingsPanes: panes),
                                            services: ModuleFieldServices(applications: FakeApplications(), confirmer: RefusingConfirmer()))
        XCTAssertEqual(vc.panes.map(\.title), ["Calculator", "Clipboard History", "Open in Terminal", "Keywords Sample"])
        XCTAssertEqual(vc.selectedPaneID, "Calc", "the first page shows")
        for pane in vc.panes {
            vc.sidebar.select(pane.id)
            XCTAssertEqual(vc.selectedPaneID, pane.id)
            for dark in [false, true] {
                try writeSnapshot(try render(vc, dark: dark).image, "settings-features-\(pane.id.lowercased())-\(dark ? "dark" : "light").png")
            }
        }
        XCTAssertEqual(vc.preferredContentSize, PaneMetrics.featuresSize)
    }

    func welcome(index: FakeIndex?, dark: Bool = false) -> WelcomeViewController {
        let (services, store) = generalServices(catalog: themes(dark: dark), welcome: true)
        let files = index.map { source in FileSearchStepModel(services: .init(store: store, index: { source }, home: fixtureHome)) }
        return WelcomeViewController(general: GeneralPaneModel(services: services), files: files, icon: appIcon)
    }

    func testWelcomeSteps() throws {
        for dark in [false, true] {
            let vc = welcome(index: FakeIndex([], enabled: false), dark: dark)
            let suffix = dark ? "dark" : "light"
            XCTAssertEqual(vc.model.steps, [.shortcut, .folders, .theme])
            try writeSnapshot(try render(vc, dark: dark).image, "welcome-1-shortcut-\(suffix).png")
            vc.model.next()
            try writeSnapshot(try render(vc, dark: dark).image, "welcome-2-folders-\(suffix).png")
            vc.model.next()
            try writeSnapshot(try render(vc, dark: dark).image, "welcome-3-theme-\(suffix).png")
            XCTAssertEqual(vc.model.nextTitle, "Done")
            XCTAssertEqual(vc.preferredContentSize, WelcomeView.size, "the window keeps one size through the steps")
            vc.deactivate()
        }
        // File search switched off on the folders step.
        let off = welcome(index: FakeIndex([], enabled: false))
        off.model.next()
        off.model.files?.setEnabled(false)
        try writeSnapshot(try render(off).image, "welcome-2-folders-off.png")
        off.deactivate()
    }

    func testAbout() throws {
        XCTAssertNotNil(appIcon, "the bundle's icon, concept A")
        let vc = AboutPaneViewController(version: "0.4.0", icon: appIcon, findsFiles: true)
        XCTAssertEqual(vc.tagline, AboutPaneViewController.taglineWithFiles)
        for dark in [false, true] {
            try writeSnapshot(try render(vc, dark: dark).image, "settings-about-\(dark ? "dark" : "light").png")
        }
        XCTAssertEqual(vc.preferredContentSize.width, PaneMetrics.aboutWidth)
        XCTAssertEqual(AboutPaneViewController.versionText("0.4.0"), "Version 0.4.0")
        XCTAssertEqual(AboutPaneViewController(version: "1", icon: nil).tagline, AboutPaneViewController.tagline)
    }
}
