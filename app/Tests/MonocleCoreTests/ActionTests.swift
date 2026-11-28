import XCTest
@testable import MonocleCore

@MainActor
final class ActionTests: XCTestCase {
    func action(_ id: String, _ outcome: ActionOutcome = .dismiss) -> Action {
        Action(id: ActionID(rawValue: id), title: id) { ctx in
            ctx.host.copyToPasteboard("\(id):\(ctx.item.title):\(ctx.query)")
            return outcome
        }
    }

    func testRegistryOrdersByPriorityAndKind() {
        let registry = ActionRegistry()
        let base = ClosureActionProvider { _, _ in [self.action("open"), self.action("reveal")] }
        let extra = ClosureActionProvider { item, _ in item.title == "Running" ? [self.action("quit")] : [] }
        let override = ClosureActionProvider { _, _ in [self.action("special"), self.action("open")] }
        let everywhere = ClosureActionProvider { _, _ in [self.action("forget")] }
        registry.register(base, for: [.app, .file])
        registry.register(extra, for: [.app])
        registry.registerForAllKinds(everywhere)
        let app = Item(id: ItemID(provider: "apps", key: "a"), kind: .app, title: "Running")
        let file = Item(id: ItemID(provider: "files", key: "f"), kind: .file, title: "f.txt")
        let clip = Item(id: ItemID(provider: "clip", key: "c"), kind: .clipboard, title: "text")

        XCTAssertEqual(registry.actions(for: app, query: "r").map(\.id.rawValue), ["open", "reveal", "quit", "forget"])
        XCTAssertEqual(registry.actions(for: file, query: "f").map(\.id.rawValue), ["open", "reveal", "forget"])
        XCTAssertEqual(registry.actions(for: clip, query: "t").map(\.id.rawValue), ["forget"])
        XCTAssertEqual(registry.defaultAction(for: app, query: "r")?.id, .open)

        // A higher priority provider goes first, and its "open" replaces the base one.
        registry.register(override, for: [.file], priority: 10)
        XCTAssertEqual(registry.actions(for: file, query: "f").map(\.id.rawValue), ["special", "open", "reveal", "forget"])
        XCTAssertEqual(registry.defaultAction(for: file, query: "f")?.id.rawValue, "special")
    }

    func testActionsActThroughTheHostSoTestsAssertValues() {
        let host = RecordingActionHost()
        let url = URL(fileURLWithPath: "/fixture/Thing.app")
        let item = Item(id: ItemID(provider: "apps", key: url.path), kind: .app, title: "Thing", payload: .file(url))
        let open = Action(id: .open, title: "Open") { ctx in
            if let u = ctx.item.payload.fileURL { ctx.host.open(u) }
            return .dismiss
        }
        let reveal = Action(id: .showInFinder, title: "Show in Finder") { ctx in
            if let u = ctx.item.payload.fileURL { ctx.host.reveal(u) }
            return .dismiss
        }
        XCTAssertEqual(open.perform(ActionContext(item: item, query: "th", host: host)), .dismiss)
        XCTAssertEqual(reveal.perform(ActionContext(item: item, query: "th", host: host)), .dismiss)
        XCTAssertEqual(host.effects, [.open(url), .reveal(url)])
        XCTAssertEqual(action("x", .setQuery("~/")).perform(ActionContext(item: item, query: "q", host: host)), .setQuery("~/"))
        XCTAssertEqual(host.effects.last, .copy("x:Thing:q"))
    }

    /// The verbs SPEC 4's action sets need, all recordable.
    func testTheHostCoversEveryActionTheSpecNames() {
        let host = RecordingActionHost()
        let file = URL(fileURLWithPath: "/fixture/report.pdf"), app = URL(fileURLWithPath: "/fixture/Thing.app")
        let terminal = URL(fileURLWithPath: "/fixture/Terminal.app")
        host.open(file)
        host.open(file, withApplicationAt: app)
        host.reveal(file)
        host.quickLook(file)
        host.copyToPasteboard(file.path)
        host.copyFile(file)
        XCTAssertTrue(host.moveToTrash(file))
        host.trashSucceeds = false
        XCTAssertFalse(host.moveToTrash(file))
        host.open(URL(fileURLWithPath: "/fixture/folder"), withApplicationAt: terminal)
        XCTAssertFalse(host.isApplicationRunning(at: app))
        host.runningApplications = [app]
        XCTAssertTrue(host.isApplicationRunning(at: app))
        host.quitApplication(at: app)
        host.showInfo(app)
        host.openURL(URL(string: "https://example.com/?q=cats")!)
        XCTAssertEqual(host.effects, [
            .open(file), .openWith(file, application: app), .reveal(file), .quickLook(file), .copy("/fixture/report.pdf"),
            .copyFile(file), .trash(file), .trash(file),
            .openWith(URL(fileURLWithPath: "/fixture/folder"), application: terminal),
            .quit(app), .showInfo(app), .openURL(URL(string: "https://example.com/?q=cats")!),
        ])
    }

    func testModuleRegistrar() {
        final class Rates: CurrencyRateSource {
            func rate(from: String, to: String) -> Double? { from == "EUR" && to == "USD" ? 1.1 : nil }
            var ratesDate: Date? { nil }
            var knownCurrencies: [String] { ["EUR", "USD"] }
        }
        enum Demo: MonocleModule {
            static let moduleName = "Demo"
            static func register(in registrar: ModuleRegistrar) {
                registrar.add(provider: FakeIndexProvider(id: "demo", kind: .app, config: .apps, names: ["Demo"]))
                registrar.setRanker(LearningDouble())
                registrar.provide(CurrencyRateSource.self, Rates())
                registrar.add(menuCommand: MenuCommand(title: "Demo command") {})
            }
        }
        let storage = StorageRoot(url: makeTempDir())
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                        clock: FixedClock(date: Date(timeIntervalSince1970: 5)))
        var reindexed = 0
        registrar.onReindex { reindexed += 1 }
        registrar.register(modules: [Demo.self])
        XCTAssertEqual(registrar.registeredModules, ["Demo"])
        XCTAssertEqual(registrar.providers.map(\.id), ["demo"])
        XCTAssertTrue(registrar.ranker is LearningDouble)
        XCTAssertEqual(registrar.service(CurrencyRateSource.self)?.rate(from: "EUR", to: "USD"), 1.1)
        XCTAssertNil(registrar.service(IndexStatusSource.self))
        XCTAssertEqual(registrar.menuCommands.map(\.title), ["Demo command"])
        XCTAssertEqual(registrar.clock.now(), Date(timeIntervalSince1970: 5))
        registrar.reindexAll()
        XCTAssertEqual(reindexed, 1)
    }
}
