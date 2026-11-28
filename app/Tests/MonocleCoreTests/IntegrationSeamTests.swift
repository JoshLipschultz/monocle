import XCTest
import MonocleCore
import MonocleTestSupport

/// The interface additions made when the modules were put together: destructive actions
/// and the wording of a confirmation, Hide and Force Quit on the host, the cue that the
/// launcher was shown, glyph icons, and the pipeline built from the registrar.
@MainActor
final class IntegrationSeamTests: XCTestCase {
    private let item = Item(id: ItemID(provider: "apps", key: "/x/A.app"), kind: .app, title: "A",
                            payload: .file(URL(fileURLWithPath: "/x/A.app")))

    private func action(_ id: String, isDefault: Bool = false, destructive: Bool = false) -> Action {
        Action(id: ActionID(rawValue: id), title: id, isDefault: isDefault, isDestructive: destructive) { _ in .dismiss }
    }

    func testDestructiveActionsAreListedLastWhoeverAddedThem() {
        let registry = ActionRegistry()
        // The owner: Open (default), an extra, and Move to Trash.
        registry.register(ClosureActionProvider { _, _ in
            [self.action("open", isDefault: true), self.action("copyPath"), self.action("trash", destructive: true)]
        }, for: [.app])
        // Modules registered later, at the same and at the all-kinds priority.
        registry.register(ClosureActionProvider { _, _ in [self.action("sendToClaude"), self.action("forceQuit", destructive: true)] }, for: [.app])
        registry.registerForAllKinds(ClosureActionProvider { _, _ in [self.action("forget")] })

        let list = registry.actions(for: item, query: "", host: RecordingActionHost())
        XCTAssertEqual(list.map(\.id.rawValue), ["open", "copyPath", "sendToClaude", "forget", "trash", "forceQuit"],
                       "harmless rows keep their order; the destructive ones follow in theirs")
        XCTAssertEqual(registry.defaultAction(for: item, query: "", host: RecordingActionHost())?.id, .open)
    }

    func testADestructiveDefaultStaysFirst() {
        let registry = ActionRegistry()
        registry.register(ClosureActionProvider { _, _ in
            [self.action("copy"), self.action("restart", isDefault: true, destructive: true), self.action("info")]
        }, for: [.app])
        XCTAssertEqual(registry.actions(for: item, query: "", host: RecordingActionHost()).map(\.id.rawValue), ["restart", "copy", "info"])
    }

    func testConfirmationWordingIsOptionalAndCarried() {
        let plain = Action(id: "x", title: "Move to Trash", needsConfirmation: true) { _ in .dismiss }
        XCTAssertNil(plain.confirmationMessage)
        XCTAssertNil(plain.confirmationDetail)
        XCTAssertNil(plain.confirmationButton)
        XCTAssertFalse(plain.isDestructive)
        let full = Action(id: "x", title: "Restart", needsConfirmation: true, confirmationMessage: "Restart this Mac?",
                          confirmationDetail: "Open apps will quit.", confirmationButton: "Restart", isDestructive: true) { _ in .dismiss }
        XCTAssertEqual(full.confirmationDetail, "Open apps will quit.")
        XCTAssertEqual(full.confirmationButton, "Restart")
        XCTAssertTrue(full.isDestructive)
        XCTAssertTrue(full.needsConfirmation, "destructive does not replace needsConfirmation; this one sets both")
    }

    func testTheRecordingHostRecordsHideAndForceQuit() {
        let host = RecordingActionHost()
        let url = URL(fileURLWithPath: "/x/A.app")
        host.hideApplication(at: url)
        host.forceQuitApplication(at: url)
        host.quitApplication(at: url)
        XCTAssertEqual(host.effects, [.hide(url), .forceQuit(url), .quit(url)])
    }

    func testAGlyphIconIsAnIconLikeAnyOther() throws {
        let icon = ItemIcon.glyph("👍")
        XCTAssertNotEqual(icon, .glyph("👎"))
        XCTAssertNotEqual(icon, .symbol("👍"))
        let data = try JSONEncoder().encode(Item(id: item.id, kind: "emoji", title: "Thumbs up", icon: icon, payload: .text("👍")))
        XCTAssertEqual(try JSONDecoder().decode(Item.self, from: data).icon, icon)
    }

    @MainActor
    final class ShowCounting: Provider {
        let id: ProviderID
        var shows = 0
        init(_ id: ProviderID) { self.id = id }
        func query(_ query: Query, into results: inout [Candidate]) {}
        func launcherDidShow() { shows += 1 }
    }

    func testThePipelineTellsEveryProviderTheLauncherWasShown() {
        let a = ShowCounting("a"), b = ShowCounting("b")
        // A provider that does not care inherits the default, which does nothing.
        let quiet = FixtureProvider(id: "quiet", kind: .app, names: ["Safari"])
        let pipeline = QueryPipeline(providers: [a, quiet, b])
        pipeline.launcherDidShow()
        pipeline.launcherDidShow()
        XCTAssertEqual([a.shows, b.shows], [2, 2])
        XCTAssertEqual(pipeline.setQuery("saf").map(\.item.title), ["Safari"])
    }

    func testAModuleCanSayItsSettingsPageChanged() {
        let storage = TemporaryStorage.make()
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        registrar.settingsPaneDidChange("Currency")          // nobody listening (the window is closed): nothing happens
        var heard: [String] = [], second: [String] = []
        let token = registrar.observeSettingsPanes { heard.append($0) }
        let other = registrar.observeSettingsPanes { second.append($0) }
        registrar.settingsPaneDidChange("Currency")
        registrar.settingsPaneDidChange("SystemCommands")
        XCTAssertEqual(heard, ["Currency", "SystemCommands"])
        XCTAssertEqual(second, heard)
        registrar.removeSettingsPaneObserver(token)
        registrar.settingsPaneDidChange("Currency")
        XCTAssertEqual(heard.count, 2, "removed: the closed window hears nothing more")
        XCTAssertEqual(second.count, 3)
        registrar.removeSettingsPaneObserver(other)
        registrar.removeSettingsPaneObserver(other)           // twice is harmless
    }

    func testTheRegistrarBuildsThePipelineWithItsProvidersRankerAndKindRanks() {
        let storage = TemporaryStorage.make()
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        registrar.add(provider: FixtureProvider(id: "things", kind: "thing", names: ["Lock Screen"]))
        registrar.add(provider: FixtureProvider(id: "panes", kind: "pane", names: ["Lock Screen"]))
        registrar.setKindRank(5, for: "thing")
        registrar.setKindRank(4, for: "pane")
        let pipeline = registrar.makePipeline()
        XCTAssertEqual(pipeline.providers.map(\.id), ["things", "panes"])
        XCTAssertEqual(pipeline.kindRank["thing"], 5)
        XCTAssertEqual(pipeline.kindRank[.app], 0, "the built-in ranks stay")
        XCTAssertTrue(pipeline.ranker is PassthroughRanker)
        XCTAssertEqual(pipeline.setQuery("lock").map(\.item.kind), ["pane", "thing"], "equal scores: the rank the module set decides")
        XCTAssertEqual(pipeline.keywordConflicts, [])
    }
}
