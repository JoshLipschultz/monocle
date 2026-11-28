import XCTest
import MonocleCore
@testable import MonocleApps

@MainActor
final class Host: ProviderHost {
    let storage: StorageRoot
    var settings = Settings()
    let clock: any MonocleClock = SystemClock()
    var changes = 0
    var prewarmed: [ItemIcon] = []
    init(storage: StorageRoot) { self.storage = storage }
    func providerDidChange(_ id: ProviderID) { changes += 1 }
    func prewarmIcons(_ icons: [ItemIcon]) { prewarmed += icons }
}

/// Everything here runs on fake bundles in a temporary folder: no real app is listed, launched or revealed.
@MainActor
final class AppsTests: XCTestCase {
    var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("monocle-apps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func makeApp(_ relative: String, info: [String: Any] = [:]) throws -> String {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        var plist: [String: Any] = ["CFBundleName": url.deletingPathExtension().lastPathComponent,
                                    "CFBundleIdentifier": "test.fixture.app", "CFBundlePackageType": "APPL"]
        plist.merge(info) { _, new in new }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
        return url.path
    }

    func folder(_ name: String) -> String { root.appendingPathComponent(name).path }

    func testScanFindsAppsAndLeavesOutHiddenHelpers() throws {
        try makeApp("Applications/Safari.app")
        try makeApp("Applications/Slack.app")
        try makeApp("Applications/Utilities/Terminal.app")
        try makeApp("Applications/Vendor Suite/Vendor Paint.app")
        try makeApp("Applications/.Hidden Helper.app")
        try makeApp("Applications/Daemon.app", info: ["LSBackgroundOnly": true])
        try makeApp("Applications/MenuBar Thing.app", info: ["LSUIElement": true])
        try makeApp("Applications/Vendor Suite/Deeper/Too Deep.app")
        try makeApp("Applications/Safari.app/Contents/Helpers/Nested Helper.app")
        try makeApp("Elsewhere/Finder.app")
        try "not an app".write(toFile: folder("Applications") + "/readme.txt", atomically: true, encoding: .utf8)

        let records = AppScanner.scan(folders: [folder("Applications"), folder("Applications/Utilities"), folder("Missing")],
                                      allowList: [folder("Elsewhere/Finder.app"), folder("Elsewhere/Nope.app")])
        XCTAssertEqual(records.map(\.name), ["Finder", "MenuBar Thing", "Safari", "Slack", "Terminal", "Vendor Paint"])
        XCTAssertEqual(Set(records.map(\.path)).count, records.count, "Utilities is listed twice but its apps appear once")
        XCTAssertTrue(records.allSatisfy { !$0.name.hasSuffix(".app") })
    }

    func testProviderAnswersQueriesWithStableItems() throws {
        let safari = try makeApp("Applications/Safari.app")
        try makeApp("Applications/Slack.app")
        try makeApp("Applications/WhatsApp.app")
        let provider = AppsProvider(folders: [folder("Applications")], allowList: [], watchFolders: false, home: root.path)
        let host = Host(storage: StorageRoot(url: root.appendingPathComponent("storage")))
        provider.start(host: host)
        provider.stop()  // the background scan is discarded; the test scans synchronously
        provider.rescanNow()
        XCTAssertEqual(provider.appCount, 3)
        XCTAssertEqual(host.prewarmed.count, 3)
        XCTAssertEqual(host.changes, 1)

        var rows: [Candidate] = []
        provider.query(Query(raw: "sa"), into: &rows)
        XCTAssertEqual(rows.map(\.item.title), ["Safari", "Slack", "WhatsApp"])
        let item = rows[0].item
        XCTAssertEqual(item.id, ItemID(provider: "apps", key: safari))
        XCTAssertEqual(item.kind, .app)
        XCTAssertEqual(item.subtitle, "~/Applications/Safari.app", "paths under the home folder are abbreviated")
        XCTAssertEqual(item.icon, .fileIcon(path: safari))
        XCTAssertEqual(item.payload.fileURL?.path, safari)
        XCTAssertEqual(provider.item(for: item.id), item)
        XCTAssertNil(provider.item(for: ItemID(provider: "apps", key: "/nope.app")))

        rows.removeAll()
        provider.query(Query(raw: ""), into: &rows)
        XCTAssertTrue(rows.isEmpty, "an empty query offers nothing to launch by accident")
    }

    func testRescanAppliesAddsRemovesAndKeepsIds() throws {
        try makeApp("Applications/Alpha.app")
        let beta = try makeApp("Applications/Beta.app")
        let provider = AppsProvider(folders: [folder("Applications")], allowList: [], watchFolders: false)
        let host = Host(storage: StorageRoot(url: root.appendingPathComponent("storage")))
        provider.start(host: host)
        provider.stop()
        provider.rescanNow()
        func titles(_ q: String) -> [String] {
            var rows: [Candidate] = []
            provider.query(Query(raw: q), into: &rows)
            return rows.map(\.item.title)
        }
        XCTAssertEqual(titles("a"), ["Alpha", "Beta"])
        let betaItem = provider.item(for: ItemID(provider: "apps", key: beta))

        try FileManager.default.removeItem(atPath: folder("Applications/Alpha.app"))
        try makeApp("Applications/Gamma.app")
        let before = host.changes
        provider.rescanNow()
        XCTAssertEqual(host.changes, before + 1)
        XCTAssertEqual(titles("a"), ["Beta", "Gamma"], "equal scores: the shorter name first")
        XCTAssertEqual(provider.appCount, 2)
        XCTAssertEqual(provider.item(for: ItemID(provider: "apps", key: beta)), betaItem)

        // Same listing again: nothing changes, nobody is told.
        provider.rescanNow()
        XCTAssertEqual(host.changes, before + 1)
        // A display-name change for the same path is a rename; the id (the path) stays.
        provider.apply([AppRecord(path: beta, name: "Beta Renamed"), AppRecord(path: folder("Applications/Gamma.app"), name: "Gamma")])
        XCTAssertEqual(titles("ren"), ["Beta Renamed"])
        XCTAssertEqual(provider.item(for: ItemID(provider: "apps", key: beta))?.title, "Beta Renamed")
    }

    func testFolderChangesAreNoticed() async throws {
        try makeApp("Applications/Alpha.app")
        let provider = AppsProvider(folders: [folder("Applications")], allowList: [], watchFolders: true)
        let host = Host(storage: StorageRoot(url: root.appendingPathComponent("storage")))
        let first = expectation(description: "initial scan")
        first.assertForOverFulfill = false
        provider.onIndexChanged = { first.fulfill() }
        provider.start(host: host)
        await fulfillment(of: [first], timeout: 10)
        XCTAssertEqual(provider.appCount, 1)

        let noticed = expectation(description: "FSEvents rescan")
        noticed.assertForOverFulfill = false
        provider.onIndexChanged = { if provider.appCount == 2 { noticed.fulfill() } }
        try makeApp("Applications/Added Later.app")
        await fulfillment(of: [noticed], timeout: 20)
        provider.stop()
        XCTAssertNotNil(provider.item(for: ItemID(provider: "apps", key: folder("Applications/Added Later.app"))))
    }

    func testAppActionsOpenAndRevealThroughTheHost() throws {
        let url = URL(fileURLWithPath: folder("Applications/Thing.app"))
        let item = Item(id: ItemID(provider: "apps", key: url.path), kind: .app, title: "Thing", subtitle: url.path,
                        icon: .fileIcon(path: url.path), payload: .file(url))
        let registry = ActionRegistry()
        registry.register(AppActions(), for: [.app])
        let actions = registry.actions(for: item, query: "th")
        XCTAssertEqual(actions.map(\.id), [.open, .showInFinder])
        XCTAssertEqual(actions.map(\.title), ["Open", "Show in Finder"])
        XCTAssertEqual(registry.defaultAction(for: item, query: "th")?.id, .open)
        let host = RecordingActionHost()
        XCTAssertEqual(actions[0].perform(ActionContext(item: item, query: "th", host: host)), .dismiss)
        XCTAssertEqual(actions[1].perform(ActionContext(item: item, query: "th", host: host)), .dismiss)
        XCTAssertEqual(host.effects, [.open(url), .reveal(url)])
        // Nothing for an item without a file.
        XCTAssertTrue(AppActions().actions(for: Item(id: item.id, kind: .app, title: "x"), query: "").isEmpty)
    }

    /// Listing the standard application folders is allowed; only counts are asserted, no name is printed.
    func testStandardFoldersYieldApplications() throws {
        let records = AppScanner.scan(folders: AppScanner.standardFolders, allowList: [])
        try XCTSkipIf(records.isEmpty, "no applications visible to this process")
        XCTAssertGreaterThan(records.count, 20)
        XCTAssertFalse(records.contains { $0.name.hasPrefix(".") })
        XCTAssertEqual(Set(records.map(\.path)).count, records.count)
    }

    func testModuleRegistersProviderAndActions() {
        let storage = StorageRoot(url: root.appendingPathComponent("storage"))
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        registrar.register(modules: [AppsModule.self])
        XCTAssertEqual(registrar.providers.map(\.id), ["apps"])
        let item = Item(id: ItemID(provider: "apps", key: "/x.app"), kind: .app, title: "x", payload: .file(URL(fileURLWithPath: "/x.app")))
        XCTAssertEqual(registrar.actions.actions(for: item, query: "").map(\.id), [.open, .showInFinder])
    }
}
