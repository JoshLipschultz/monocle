import XCTest
import FileIndexKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleFiles

/// Registration and the master switch (`IndexStatusSource.isEnabled` / `setEnabled`, which the
/// Index tab and the first-run step use). No folder is read in this file: the index is a
/// recording double.
@MainActor
final class FilesModuleTests: XCTestCase {
    private var storage: StorageRoot!
    private var store: SettingsStore!
    private var registrar: ModuleRegistrar!
    private var host: RecordingProviderHost!
    private var factory: RecordingFactory!

    override func setUp() async throws {
        storage = TemporaryStorage.make("monocle-files-module")
        store = SettingsStore(storage: storage)
        registrar = ModuleRegistrar(storage: storage, settings: store,
                                    clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        host = RecordingProviderHost(storage: storage)
        factory = RecordingFactory()
    }

    override func tearDown() async throws {
        registrar.stopAll()
        TemporaryStorage.remove(storage)
    }

    private func install() -> FilesProvider {
        FilesModule.install(in: registrar, environment: factory.environment(home: "/Fixtures/Home"))
    }

    /// The switch as the Index tab reaches it: through the published service, never the provider's type.
    private func index() throws -> any IndexStatusSource { try XCTUnwrap(registrar.service(IndexStatusSource.self)) }

    // MARK: Registration

    func testRegistersProviderAndStatusSource() throws {
        let provider = install()
        XCTAssertTrue(FilesModule.isImplemented)
        XCTAssertEqual(registrar.providers.map(\.id), ["files"])
        XCTAssertTrue(registrar.service(IndexStatusSource.self) === provider)
        XCTAssertTrue(registrar.settingsPanes.isEmpty, "everything about file search is on the Index tab")
        XCTAssertFalse(try index().isEnabled, "off until the user turns it on")
        XCTAssertNil(registrar.ranker)
        XCTAssertTrue(registrar.menuCommands.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [], "registering writes nothing")
    }

    /// The app's own entry point, with the real file system behind it, started with the switch
    /// off (as the integration harness and a first launch do): nothing is made and nothing written.
    func testPublicRegisterWithTheSwitchOffTouchesNothing() throws {
        registrar.register(modules: [FilesModule.self])
        registrar.startAll(host: host)
        let provider = try XCTUnwrap(registrar.providers.first as? FilesProvider)
        XCTAssertFalse(provider.isActive)
        XCTAssertEqual(registrar.makePipeline().setQuery("report").count, 0)
        registrar.reindexAll()
        registrar.stopAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [])
    }

    // MARK: Not enabled: no file system access

    func testNothingIsAskedOfTheFileSystemUntilFileSearchIsEnabled() async throws {
        let provider = install()
        let pipeline = registrar.makePipeline()
        registrar.startAll(host: host)

        // Everything a session can do with the switch off.
        store.update { $0.indexedFolders = ["~/Desktop", "~/Documents", "~/Pictures"] }
        store.update { $0.exclusions.patterns = ["*.log"] }
        registrar.reindexAll()
        provider.rescan()
        provider.launcherDidShow()
        pipeline.launcherDidShow()
        for text in ["r", "report", "~/", "~/Documents/", "/"] { XCTAssertEqual(pipeline.setQuery(text).count, 0, text) }
        XCTAssertNil(provider.item(for: ItemID(provider: "files", key: "/Fixtures/Home/Documents/report.txt")))
        XCTAssertNil(provider.candidate(for: ItemID(provider: "files", key: "/Fixtures/Home/Documents/report.txt"), query: Query(raw: "rep")))
        var heard = 0
        try index().onChange = { heard += 1 }
        await provider.lifecycleSettled()

        XCTAssertTrue(factory.configurations.isEmpty, "no index may exist before file search is switched on")
        XCTAssertTrue(factory.removed.urls.isEmpty)
        XCTAssertFalse(provider.isActive)
        XCTAssertEqual(provider.keywords, [], "no browse keyword while off: \"/\" and \"~/\" stay ordinary text")
        XCTAssertEqual(provider.indexFolders, [])
        XCTAssertEqual(provider.status, ProviderStatus())
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.moduleDirectory("Files").path))
        XCTAssertFalse(try index().isEnabled)
        XCTAssertEqual(heard, 0)

        // The switch (the Index tab's checkbox, the first-run step's Done) is the moment the index is made.
        try index().setEnabled(true)
        XCTAssertGreaterThan(heard, 0, "the index window is told")
        await provider.lifecycleSettled()
        XCTAssertEqual(factory.configurations.count, 1)
        XCTAssertEqual(factory.configurations[0].roots.map(\.path),
                       ["/Fixtures/Home/Desktop", "/Fixtures/Home/Documents", "/Fixtures/Home/Pictures"])
        XCTAssertEqual(factory.configurations[0].rules.globPatterns, ["*.log"])
        XCTAssertEqual(factory.directories, [storage.moduleDirectory("Files")])
        XCTAssertEqual(factory.backends[0].calls, ["start"])
        XCTAssertTrue(provider.isActive)
        XCTAssertEqual(provider.keywords, BrowseQuery.keywords)
        XCTAssertEqual(host.keywordChanges, ["files"])
        XCTAssertTrue(try index().isEnabled)
        XCTAssertEqual(store.settings.moduleSettings("Files", as: FilesOptions.self), FilesOptions(enabled: true))
        // Until the index has reported, every folder counts as being scanned.
        XCTAssertEqual(provider.indexFolders.map(\.path), ["~/Desktop", "~/Documents", "~/Pictures"])
        XCTAssertTrue(provider.indexFolders.allSatisfy { $0.isScanning && $0.entryCount == 0 })

        // Folder and rule edits reach the same index; Rescan Now and showing the launcher too.
        store.update { $0.indexedFolders.removeAll { $0 == "~/Pictures" } }
        try index().rescan()
        registrar.reindexAll()
        provider.launcherDidShow()
        XCTAssertEqual(factory.backends[0].calls, ["start", "configure:/Fixtures/Home/Desktop,/Fixtures/Home/Documents",
                                                   "rescan", "rescan", "flush"])
        XCTAssertEqual(factory.configurations.count, 1)

        // Off again: the index stops and its snapshot is deleted. The folders stay listed in the settings.
        try index().setEnabled(false)
        XCTAssertEqual(store.settings.indexedFolders, ["~/Desktop", "~/Documents"])
        await provider.lifecycleSettled()
        XCTAssertEqual(factory.backends[0].calls.last, "stop")
        XCTAssertEqual(factory.removed.urls, [storage.moduleDirectory("Files")])
        XCTAssertFalse(provider.isActive)
        XCTAssertEqual(provider.indexFolders, [])
        XCTAssertEqual(host.keywordChanges, ["files", "files"])
        provider.rescan()
        XCTAssertEqual(factory.backends[0].calls.last, "stop", "nothing is asked of an index that was switched off")

        // And on once more: a new index, never the old one again.
        try index().setEnabled(true)
        try index().setEnabled(true)
        await provider.lifecycleSettled()
        XCTAssertEqual(factory.backends.count, 2)
        XCTAssertEqual(factory.backends[1].calls, ["start"])
    }

    func testQuitStopsTheIndexWithoutDeletingItsSnapshot() async throws {
        let provider = install()
        store.update { $0.setModuleSettings("Files", FilesOptions(enabled: true)) }
        registrar.startAll(host: host)
        await provider.lifecycleSettled()
        registrar.stopAll()
        XCTAssertEqual(factory.backends[0].calls, ["start", "stop"])
        XCTAssertTrue(factory.removed.urls.isEmpty)
        // Settings changed after quitting do not bring anything back.
        store.update { $0.indexedFolders = ["~/Movies"] }
        XCTAssertEqual(factory.backends.count, 1)
    }

    // MARK: Settings

    func testOptionsDefaultToOffAndTolerateBadValues() {
        XCTAssertFalse(FilesOptions().enabled)
        XCTAssertFalse(FilesOptions.read(Settings()).enabled)
        var settings = Settings()
        settings.modules["Files"] = .object(["enabled": .string("yes")])
        XCTAssertFalse(FilesOptions.read(settings).enabled, "a value that is not a boolean never switches file search on")
        settings.modules["Files"] = .object(["enabled": .bool(true), "later": .number(1)])
        XCTAssertTrue(FilesOptions.read(settings).enabled)
    }

    func testDefaultFoldersAndRules() {
        let config = FilesRules.configuration(for: Settings(), home: "/Fixtures/Home")
        XCTAssertEqual(config.roots.map(\.path), ["/Fixtures/Home/Desktop", "/Fixtures/Home/Documents", "/Fixtures/Home/Downloads"])
        XCTAssertEqual(config.rules, FileIndexKit.ExclusionRules.standard, "untouched settings mean the kit's standard rules")
    }

    func testRulesFollowTheIndexTab() {
        var rules = MonocleCore.ExclusionRules()
        rules.hiddenFiles = false
        rules.packageContents = false
        rules.folderNames.removeAll { $0 == "build" }
        rules.folderNames.append("Archive ")
        rules.patterns = ["*.log", " ", "Old/**"]
        let kit = FilesRules.kitRules(from: rules)
        XCTAssertFalse(kit.skipHidden)
        XCTAssertFalse(kit.packagesAsLeaves)
        XCTAssertFalse(kit.skippedDirectoryNames.contains("build"), "a name the user took out of the list is indexed")
        XCTAssertTrue(kit.skippedDirectoryNames.contains("Archive"))
        XCTAssertTrue(kit.skippedDirectoryNames.contains("node_modules"))
        XCTAssertTrue(kit.skippedDirectoryNames.contains("site-packages"), "the kit's further defaults stay")
        XCTAssertEqual(kit.globPatterns, ["*.log", "Old/**"])
        XCTAssertEqual(FilesRules.expand("~", home: "/h"), "/h")
        XCTAssertEqual(FilesRules.expand("/Volumes/Work", home: "/h"), "/Volumes/Work")
    }

    // MARK: Wording

    func testSubtitlesAbbreviateTheHomeFolder() {
        let homes = ["/var/home", "/private/var/home"]
        XCTAssertEqual(FilesText.abbreviate("/private/var/home/Documents/Plans", homes: homes), "~/Documents/Plans")
        XCTAssertEqual(FilesText.abbreviate("/var/home", homes: homes), "~")
        XCTAssertEqual(FilesText.abbreviate("/var/homestead/x", homes: homes), "/var/homestead/x")
        XCTAssertEqual(FilesText.abbreviate("/Volumes/Work", homes: homes), "/Volumes/Work")
    }

    /// Switching on before the provider was started (the first-run step can come that early)
    /// writes the setting and tells the listener; the index is made at `start`.
    func testTheSwitchWorksBeforeStart() async throws {
        let provider = install()
        var heard = 0
        provider.onChange = { heard += 1 }
        provider.setEnabled(true)
        XCTAssertEqual(heard, 1)
        XCTAssertTrue(provider.isEnabled)
        XCTAssertTrue(factory.configurations.isEmpty, "not started yet: nothing is made")
        registrar.startAll(host: host)
        await provider.lifecycleSettled()
        XCTAssertEqual(factory.configurations.count, 1)
    }
}
