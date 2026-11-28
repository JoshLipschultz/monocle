import XCTest
import MonocleCore
import MonocleTestSupport
import SettingsPanesKit
@testable import MonocleSettingsPanes

/// A scanner that answers from memory and counts how often it was asked. Nothing is read.
final class FakeScanner: SettingsPaneScanning, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    let result: SettingsScanResult
    init(_ result: SettingsScanResult) { self.result = result }
    var calls: Int { lock.withLock { _calls } }
    func scan() -> SettingsScanResult {
        lock.withLock { _calls += 1 }
        return result
    }
}

@MainActor
final class SettingsPanesTests: XCTestCase {
    private var storage: StorageRoot!

    override func setUp() async throws { storage = TemporaryStorage.make("monocle-settingspanes") }
    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    private func q(_ text: String) -> Query { Query(raw: text, text: text.trimmingCharacters(in: .whitespaces)) }

    private func rows(_ provider: SettingsPanesProvider, _ text: String) -> [Candidate] {
        var out: [Candidate] = []
        provider.query(q(text), into: &out)
        return out
    }

    private func pipeline(_ providers: [any Provider]) -> QueryPipeline {
        let p = QueryPipeline(providers: providers)
        p.kindRank[.settingsPane] = SettingsPanesModule.kindRank
        return p
    }

    private func fixtureCatalog() -> SettingsPaneCatalog {
        SettingsPaneCatalog(destinations: [
            SettingsDestination(paneIdentifier: "test.alpha", title: "Alpha Pane", keywords: ["Zed"], symbolName: "star", provenance: .extensionIdentifier)!,
            SettingsDestination(paneIdentifier: "test.alpha", anchor: "Deep", title: "Alpha Deep", subtitle: "System Settings › Alpha Pane",
                                symbolName: "", provenance: .searchTermsAnchor)!,
            SettingsDestination(paneIdentifier: "test.beta", title: "Beta Pane", provenance: .extensionIdentifier)!,
            SettingsDestination(paneIdentifier: "test.gamma", title: "Gamma Pane", provenance: .extensionIdentifier,
                                availabilityNote: "Shown only while a gamma is connected.")!,
        ])
    }

    // MARK: Rows

    func testRowsCarryTitleSubtitleSymbolAndURL() throws {
        let provider = SettingsPanesProvider()
        let top = try XCTUnwrap(rows(provider, "bluetooth").first)
        XCTAssertEqual(top.item.title, "Bluetooth")
        XCTAssertEqual(top.item.subtitle, "System Settings")
        XCTAssertEqual(top.item.kind, .settingsPane)
        XCTAssertEqual(top.item.id, ItemID(provider: "settingsPanes", key: "com.apple.BluetoothSettings"))
        XCTAssertEqual(top.item.payload, .url(URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!))
        guard case .symbol(let name) = top.item.icon else { return XCTFail("expected an SF Symbol") }
        XCTAssertFalse(name.isEmpty)

        let section = try XCTUnwrap(rows(provider, "full disk").first)
        XCTAssertEqual(section.item.title, "Full Disk Access")
        XCTAssertEqual(section.item.subtitle, "System Settings › Privacy & Security")
        XCTAssertEqual(section.item.payload.url?.absoluteString,
                       "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
    }

    func testEveryBundledDestinationHasARowWithAStableUniqueID() {
        let provider = SettingsPanesProvider()
        let all = SettingsPaneCatalog.bundled.destinations
        XCTAssertGreaterThan(all.count, 100)
        var seen = Set<ItemID>()
        for d in all {
            let id = ItemID(provider: "settingsPanes", key: d.id)
            let item = provider.item(for: id)
            // A pane named like a command says it is the settings ("Lock Screen Settings").
            XCTAssertEqual(item?.title, d.title == "Lock Screen" ? "Lock Screen Settings" : d.title)
            XCTAssertEqual(item?.payload, .url(d.url))
            XCTAssertEqual(item?.payload.url?.scheme, "x-apple.systempreferences")
            XCTAssertFalse(item?.title.isEmpty ?? true)
            XCTAssertFalse(item?.subtitle.isEmpty ?? true)
            XCTAssertTrue(seen.insert(id).inserted)
        }
        XCTAssertNil(provider.item(for: ItemID(provider: "apps", key: "com.apple.BluetoothSettings")))
        XCTAssertNil(provider.item(for: ItemID(provider: "settingsPanes", key: "nope")))
        XCTAssertEqual(provider.status.itemCount, all.count)
    }

    func testAnEmptySymbolHintFallsBackToTheGear() {
        let provider = SettingsPanesProvider(catalog: fixtureCatalog())
        XCTAssertEqual(provider.item(for: ItemID(provider: "settingsPanes", key: "test.alpha"))?.icon, .symbol("star"))
        XCTAssertEqual(provider.item(for: ItemID(provider: "settingsPanes", key: "test.alpha?Deep"))?.icon, .symbol("gearshape"))
    }

    // MARK: Matching

    func testMatchesByTitleAndKeyword() {
        let provider = SettingsPanesProvider()
        XCTAssertEqual(rows(provider, "displ").first?.item.title, "Displays")
        XCTAssertEqual(rows(provider, "wifi").first?.item.id.key, "com.apple.wifi-settings-extension")
        XCTAssertEqual(rows(provider, "audio").first?.item.title, "Sound")              // keyword
        XCTAssertEqual(rows(provider, "energy saver").first?.item.title, "Battery")     // old name
        XCTAssertEqual(rows(provider, "privacy and security").first?.item.title, "Privacy & Security")
        XCTAssertEqual(rows(provider, "bluetooth settings").first?.item.title, "Bluetooth")
    }

    /// A row found through a hidden keyword names the keyword; one the kit found only through
    /// scattered letters of a keyword is not listed. The title's own letters still count.
    func testARowExplainsWhyItIsThere() {
        let provider = SettingsPanesProvider()
        func row(_ text: String, _ title: String) -> Item? { rows(provider, text).first { $0.item.title == title }?.item }
        // Scattered letters of the keyword "Boot Volume" used to list Startup Disk for "blue".
        XCTAssertNil(row("blue", "Startup Disk"))
        XCTAssertEqual(row("blue", "Night Shift")?.subtitle, "System Settings › Displays · Blue Light")
        XCTAssertEqual(row("boot", "Startup Disk")?.subtitle, "System Settings › General · Boot Disk")
        XCTAssertEqual(row("boot v", "Startup Disk")?.subtitle, "System Settings › General · Boot Volume")
        XCTAssertEqual(row("audio", "Sound")?.subtitle.hasSuffix(" · Audio"), true)
        // Found by the title (a prefix, a later word, without its hyphen): nothing is added.
        XCTAssertEqual(row("displ", "Displays")?.subtitle, "System Settings")
        XCTAssertEqual(row("wifi", "Wi-Fi")?.subtitle, "System Settings")
        XCTAssertEqual(row("disk", "Full Disk Access")?.subtitle.contains(" · "), false)
        XCTAssertEqual(row("full d", "Full Disk Access")?.subtitle.contains(" · "), false)
        // Letters of the title in order are an abbreviation, as for an application's name.
        XCTAssertNotNil(row("bltth", "Bluetooth"))
        // The row itself is not changed by the note: same id, and `item(for:)` gives the plain one.
        let night = row("blue", "Night Shift")!
        XCTAssertEqual(provider.item(for: night.id)?.subtitle, "System Settings › Displays")
        XCTAssertEqual(provider.candidate(for: night.id, query: q("blue"))?.item.subtitle, "System Settings › Displays · Blue Light")
        XCTAssertNil(provider.candidate(for: ItemID(provider: "settingsPanes", key: row("boot", "Startup Disk")!.id.key), query: q("blue")))
        // Dropping a row does not shorten a full list.
        XCTAssertEqual(rows(provider, "s").count, SettingsPanesProvider.defaultLimit)
    }

    func testWordsOfATitle() {
        let wifi = SettingsPaneWords("Wi-Fi"), access = SettingsPaneWords("Full Disk Access"), dock = SettingsPaneWords("Desktop & Dock")
        XCTAssertEqual(wifi.words.count, 2)
        XCTAssertTrue(wifi.shows(SettingsPaneWords("wifi")))
        XCTAssertTrue(wifi.shows(SettingsPaneWords("WI")))
        XCTAssertTrue(wifi.shows(SettingsPaneWords("fi")))
        XCTAssertTrue(access.shows(SettingsPaneWords("disk a")))
        XCTAssertTrue(access.shows(SettingsPaneWords("fulldisk")))
        XCTAssertFalse(access.shows(SettingsPaneWords("isk")))
        XCTAssertFalse(access.shows(SettingsPaneWords("")))
        XCTAssertTrue(dock.shows(SettingsPaneWords("dock")))
        XCTAssertTrue(access.hasInOrder(SettingsPaneWords("fda")))
        XCTAssertFalse(access.hasInOrder(SettingsPaneWords("blue")))
    }

    func testEmptyAndUnmatchedQueriesGiveNothing() {
        let provider = SettingsPanesProvider()
        XCTAssertTrue(rows(provider, "").isEmpty)
        XCTAssertTrue(rows(provider, "   ").isEmpty)
        XCTAssertTrue(rows(provider, "qqqqzzzz").isEmpty)
        XCTAssertTrue(rows(provider, String(repeating: "x", count: 5_000)).isEmpty)
    }

    func testResultsAreCappedAndAppendedInKitOrder() {
        let provider = SettingsPanesProvider()
        var out = [Candidate(item: Item(id: ItemID(provider: "x", key: "k"), kind: .text, title: "kept"), score: 1)]
        provider.query(q("s"), into: &out)
        XCTAssertEqual(out.first?.item.title, "kept", "rows already there are left alone")
        let mine = Array(out.dropFirst())
        XCTAssertEqual(mine.count, SettingsPanesProvider.defaultLimit)
        XCTAssertEqual(mine.map(\.item.title), SettingsPaneCatalog.bundled.search("s", limit: 8).map(\.destination.title))
        // The pipeline's order (score, then tieBreak) is the kit's order.
        XCTAssertEqual(pipeline([provider]).setQuery("s").map(\.item.title), mine.map(\.item.title))
        for (a, b) in zip(mine, mine.dropFirst()) {
            XCTAssertTrue(a.score > b.score || (a.score == b.score && a.tieBreak > b.tieBreak))
        }
    }

    // MARK: Score scale

    func testScoreMappingStaysOnTheEngineScaleAndIsMonotone() {
        for n in [1, 2, 3, 5, 9, 20, 64, 500] {
            let top = ScoreScale.prefixMatch(queryLength: min(n, 64))
            XCTAssertEqual(SettingsPaneScore.score(kitScore: 2000, queryLength: n), top)
            XCTAssertEqual(SettingsPaneScore.score(kitScore: 1830, queryLength: n), top)
            XCTAssertLessThan(SettingsPaneScore.score(kitScore: 1829, queryLength: n), top)
            XCTAssertLessThan(SettingsPaneScore.score(kitScore: 1700, queryLength: n), top, "a keyword never ties with a name prefix")
            XCTAssertEqual(SettingsPaneScore.score(kitScore: 300, queryLength: n), ScoreScale.weakMatch(queryLength: min(n, 64)))
            XCTAssertGreaterThan(SettingsPaneScore.score(kitScore: 0, queryLength: n), 0)
            var last = Int32.min
            for kit in stride(from: 0, through: 2100, by: 10) {
                let s = SettingsPaneScore.score(kitScore: kit, queryLength: n)
                XCTAssertGreaterThanOrEqual(s, last)
                last = s
            }
        }
        XCTAssertEqual(SettingsPaneScore.score(kitScore: 2000, queryLength: 0), ScoreScale.prefixMatch(queryLength: 1))
    }

    func testAnApplicationWinsOnEqualScore() throws {
        // Fixture names only. An app and a pane both start with the query: same score, app first.
        let apps = FixtureProvider(id: "apps", kind: .app, names: ["Displays Helper", "Soundboard", "Unrelated"])
        let p = pipeline([SettingsPanesProvider(), apps])
        let r = p.setQuery("displ")
        let app = try XCTUnwrap(r.firstIndex { $0.item.title == "Displays Helper" })
        let pane = try XCTUnwrap(r.firstIndex { $0.item.title == "Displays" })
        XCTAssertEqual(r[app].score, r[pane].score)
        XCTAssertLessThan(app, pane)
        XCTAssertEqual(app, 0)
        XCTAssertEqual(pane, 1)

        // Registration order does not matter.
        let other = pipeline([apps, SettingsPanesProvider()]).setQuery("sound")
        XCTAssertEqual(other.prefix(2).map(\.item.title), ["Soundboard", "Sound"])
    }

    func testAPaneTitleBeatsAMidWordAppMatchAndAFile() {
        let apps = FixtureProvider(id: "apps", kind: .app, names: ["Rebluetoothed"])
        let files = FixtureProvider(id: "files", kind: .file, config: .files, names: ["bluetooth notes.txt"])
        let r = pipeline([apps, files, SettingsPanesProvider()]).setQuery("blue")
        XCTAssertEqual(r.first?.item.title, "Bluetooth")
    }

    func testAKeywordMatchRanksBelowAnAppNamePrefix() throws {
        let apps = FixtureProvider(id: "apps", kind: .app, names: ["Audio Fixture"])
        let r = pipeline([SettingsPanesProvider(), apps]).setQuery("audio")
        XCTAssertEqual(r.first?.item.title, "Audio Fixture")
        let sound = try XCTUnwrap(r.first { $0.item.title == "Sound" })
        XCTAssertLessThan(sound.score, r[0].score)
    }

    // MARK: Learned picks

    func testCandidateForAnItemBeyondTheCutHasTheScoreItWouldHaveHad() throws {
        let provider = SettingsPanesProvider(limit: 2)
        let shown = rows(provider, "s")
        XCTAssertEqual(shown.count, 2)
        let all = SettingsPaneCatalog.bundled.search("s", limit: 500)
        let beyond = try XCTUnwrap(all.dropFirst(5).first)
        let id = ItemID(provider: "settingsPanes", key: beyond.destination.id)
        XCTAssertFalse(shown.contains { $0.item.id == id })
        let c = try XCTUnwrap(provider.candidate(for: id, query: q("s")))
        XCTAssertEqual(c.item.title, beyond.destination.title)
        XCTAssertEqual(c.score, SettingsPaneScore.score(kitScore: beyond.score, queryLength: 1))
        // A row inside the cut is the same either way.
        XCTAssertEqual(provider.candidate(for: shown[1].item.id, query: q("s")), shown[1])
        // Gone, not matching, someone else's, or an empty query: nil.
        XCTAssertNil(provider.candidate(for: id, query: q("qqqqzzzz")))
        XCTAssertNil(provider.candidate(for: id, query: q("")))
        XCTAssertNil(provider.candidate(for: ItemID(provider: "apps", key: beyond.destination.id), query: q("s")))
        XCTAssertNil(provider.candidate(for: ItemID(provider: "settingsPanes", key: "nope"), query: q("s")))
    }

    // MARK: Actions

    func testReturnOpensThePaneThroughTheHostAndCopyLinkCopiesIt() throws {
        let registry = ActionRegistry()
        registry.register(SettingsPaneActions(), for: [.settingsPane])
        let host = RecordingActionHost()
        let item = try XCTUnwrap(rows(SettingsPanesProvider(), "full disk").first?.item)
        let link = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"

        let list = registry.actions(for: item, query: "full disk", host: host)
        XCTAssertEqual(list.map(\.title), ["Open in System Settings", "Copy Link"])
        XCTAssertEqual(list.map(\.id), [.open, SettingsPaneActions.copyLink])
        XCTAssertEqual(list.map(\.isDefault), [true, false])
        XCTAssertTrue(list.allSatisfy { !$0.needsConfirmation })
        XCTAssertTrue(list.allSatisfy { if case .symbol(let s) = $0.icon { return !s.isEmpty } else { return false } })
        XCTAssertTrue(host.effects.isEmpty, "building the list has no effect")

        let context = ActionContext(item: item, query: "full disk", host: host)
        let open = try XCTUnwrap(registry.defaultAction(for: item, query: "full disk", host: host))
        XCTAssertEqual(open.id, .open)
        XCTAssertEqual(open.perform(context), .dismiss)
        XCTAssertEqual(host.effects, [.openURL(URL(string: link)!)])

        XCTAssertEqual(list[1].perform(context), .dismiss)
        XCTAssertEqual(host.effects, [.openURL(URL(string: link)!), .copy(link)])
    }

    func testActionsIgnoreOtherKinds() {
        let host = RecordingActionHost()
        let file = Item(id: ItemID(provider: "files", key: "f"), kind: .file, title: "fixture.txt",
                        payload: .file(URL(fileURLWithPath: "/nonexistent/fixture.txt")))
        XCTAssertTrue(SettingsPaneActions().actions(for: ActionContext(item: file, query: "", host: host)).isEmpty)
        let bare = Item(id: ItemID(provider: "settingsPanes", key: "x"), kind: .settingsPane, title: "No link")
        XCTAssertTrue(SettingsPaneActions().actions(for: ActionContext(item: bare, query: "", host: host)).isEmpty)
    }

    // MARK: Scan and refresh

    private func waitForScan(_ provider: SettingsPanesProvider, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<400 where provider.status.isIndexing { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertFalse(provider.status.isIndexing, "the scan did not finish", file: file, line: line)
    }

    func testNothingIsScannedBeforeStartOrOnTheKeystrokePath() async {
        let scanner = FakeScanner(SettingsScanResult(extensions: []))
        let provider = SettingsPanesProvider(catalog: fixtureCatalog(), scanner: scanner)
        XCTAssertEqual(rows(provider, "alpha").map(\.item.title), ["Alpha Pane", "Alpha Deep"])
        XCTAssertEqual(scanner.calls, 0)

        let host = RecordingProviderHost(storage: storage)
        provider.start(host: host)
        await waitForScan(provider)
        XCTAssertEqual(scanner.calls, 1)
        for text in ["a", "al", "beta", "gamma", "zed"] { _ = rows(provider, text) }
        XCTAssertEqual(scanner.calls, 1, "queries never scan")
        XCTAssertTrue(host.indexChanges.isEmpty, "an empty scan changes nothing")
        XCTAssertEqual(rows(provider, "gamma").map(\.item.title), ["Gamma Pane"],
                       "a pane with an availability note is kept: the kit cannot tell whether it shows")
        provider.stop()
    }

    func testACompleteScanRemovesPanesThatAreNotInstalled() async {
        let scan = SettingsScanResult(extensions: [
            ScannedSettingsExtension(identifier: "test.alpha", displayName: "Alpha Pane"),
            ScannedSettingsExtension(identifier: "test.beta", displayName: "Beta Pane"),
        ])
        XCTAssertTrue(scan.isComplete)
        let provider = SettingsPanesProvider(catalog: fixtureCatalog(), scanner: FakeScanner(scan))
        let host = RecordingProviderHost(storage: storage)
        XCTAssertEqual(rows(provider, "gamma").count, 1)
        provider.start(host: host)
        await waitForScan(provider)

        XCTAssertEqual(host.indexChanges, ["settingsPanes"], "one change for the applied refresh")
        XCTAssertTrue(rows(provider, "gamma").isEmpty)
        XCTAssertNil(provider.item(for: ItemID(provider: "settingsPanes", key: "test.gamma")))
        XCTAssertNil(provider.candidate(for: ItemID(provider: "settingsPanes", key: "test.gamma"), query: q("gamma")))
        XCTAssertEqual(rows(provider, "beta").map(\.item.title), ["Beta Pane"])
        XCTAssertNotNil(provider.status.message)

        // Reindex starts again from the table and scans once more: same end state.
        provider.reindex()
        XCTAssertEqual(rows(provider, "gamma").count, 1, "back to the table until the scan answers")
        await waitForScan(provider)
        XCTAssertTrue(rows(provider, "gamma").isEmpty)
        XCTAssertEqual(host.indexChanges.count, 3)
        provider.stop()
    }

    func testStopDropsAScanThatHasNotAnswered() async {
        let scan = SettingsScanResult(extensions: [
            ScannedSettingsExtension(identifier: "test.alpha", displayName: "Alpha Pane"),
            ScannedSettingsExtension(identifier: "test.beta", displayName: "Beta Pane"),
        ])
        let provider = SettingsPanesProvider(catalog: fixtureCatalog(), scanner: FakeScanner(scan))
        let host = RecordingProviderHost(storage: storage)
        provider.start(host: host)
        provider.stop()                                   // before the main actor could take the answer
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(host.indexChanges.isEmpty)
        XCTAssertEqual(rows(provider, "gamma").count, 1)
        XCTAssertFalse(provider.status.isIndexing)
    }

    // MARK: Options

    func testDisabledAnswersNothingAndSectionsCanBeLeftOut() {
        let provider = SettingsPanesProvider()
        let host = RecordingProviderHost(storage: storage)
        provider.start(host: host)                         // no scanner: nothing to do
        XCTAssertEqual(rows(provider, "full disk").first?.item.title, "Full Disk Access")

        provider.includesSections = false
        XCTAssertFalse(rows(provider, "full disk").contains { $0.item.title == "Full Disk Access" })
        XCTAssertEqual(rows(provider, "bluetooth").first?.item.title, "Bluetooth")
        XCTAssertEqual(provider.status.itemCount, SettingsPaneCatalog.bundled.panes.count)
        XCTAssertNil(provider.candidate(for: ItemID(provider: "settingsPanes",
                                                    key: "com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"),
                                        query: q("full disk")))

        provider.isEnabled = false
        XCTAssertTrue(rows(provider, "bluetooth").isEmpty)
        XCTAssertNil(provider.candidate(for: ItemID(provider: "settingsPanes", key: "com.apple.BluetoothSettings"), query: q("blue")))
        XCTAssertEqual(provider.status.itemCount, 0)
        XCTAssertEqual(host.indexChanges, ["settingsPanes", "settingsPanes"])

        provider.isEnabled = false                         // no change, no notification
        XCTAssertEqual(host.indexChanges.count, 2)
    }

    // MARK: Module

    func testModuleRegistersProviderKindRankActionsAndSettingsPage() throws {
        let store = SettingsStore(storage: storage)
        let registrar = ModuleRegistrar(storage: storage, settings: store,
                                        clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        let scanner = FakeScanner(SettingsScanResult(extensions: []))
        SettingsPanesModule.register(in: registrar, scanner: scanner)
        XCTAssertTrue(SettingsPanesModule.isImplemented)
        XCTAssertEqual(SettingsPanesModule.moduleName, "SettingsPanes")
        XCTAssertEqual(scanner.calls, 0, "register only registers")

        XCTAssertEqual(registrar.providers.map(\.id), ["settingsPanes"])
        let rank = try XCTUnwrap(registrar.kindRanks[.settingsPane])
        XCTAssertGreaterThan(rank, QueryPipeline.standardKindRank[.app]!)
        XCTAssertLessThan(rank, QueryPipeline.standardKindRank[.folder]!)
        XCTAssertNil(registrar.ranker)
        XCTAssertTrue(registrar.menuCommands.isEmpty)

        // Return on a row, with the module's own registration.
        let provider = try XCTUnwrap(registrar.providers.first as? SettingsPanesProvider)
        let item = try XCTUnwrap(rows(provider, "displays").first?.item)
        let host = RecordingActionHost()
        let action = try XCTUnwrap(registrar.actions.defaultAction(for: item, query: "displays", host: host))
        XCTAssertEqual(action.perform(ActionContext(item: item, query: "displays", host: host)), .dismiss)
        XCTAssertEqual(host.effects, [.openURL(try XCTUnwrap(item.payload.url))])
        XCTAssertEqual(item.payload.url?.scheme, "x-apple.systempreferences")

        // The settings page drives the provider through the store.
        XCTAssertEqual(registrar.settingsPanes.map(\.id), ["SettingsPanes"])
        let fields = registrar.settingsPanes[0].fields()
        XCTAssertEqual(fields.map(\.id), ["enabled", "includeSections"])
        XCTAssertEqual(fields.map { $0.get() }, [.bool(true), .bool(true)])
        fields[1].set(.bool(false))
        XCTAssertFalse(provider.includesSections)
        XCTAssertTrue(provider.isEnabled)
        fields[0].set(.bool(false))
        XCTAssertTrue(rows(provider, "displays").isEmpty)
        XCTAssertEqual(store.settings.moduleSettings("SettingsPanes", as: SettingsPanesModule.Options.self),
                       SettingsPanesModule.Options(enabled: false, includeSections: false))
        XCTAssertEqual(registrar.settingsPanes[0].fields().map { $0.get() }, [.bool(false), .bool(false)])
        fields[0].set(.bool(true))
        XCTAssertEqual(rows(provider, "displays").first?.item.title, "Displays")

        // Saved options are read at registration.
        let again = ModuleRegistrar(storage: storage, settings: store, clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        SettingsPanesModule.register(in: again, scanner: nil)
        let second = try XCTUnwrap(again.providers.first as? SettingsPanesProvider)
        XCTAssertTrue(second.isEnabled)
        XCTAssertFalse(second.includesSections)
    }

    func testOptionsDecodeTolerantly() throws {
        let decoded = try JSONDecoder().decode(SettingsPanesModule.Options.self, from: Data(#"{"enabled":"yes","other":1}"#.utf8))
        XCTAssertEqual(decoded, SettingsPanesModule.Options())
        let off = try JSONDecoder().decode(SettingsPanesModule.Options.self, from: Data(#"{"enabled":false}"#.utf8))
        XCTAssertEqual(off, SettingsPanesModule.Options(enabled: false, includeSections: true))
    }
}
