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

    /// `.failed` is a failure notice with no fix; notices compare by their fix's and undo's ids.
    func testNoticeOutcomes() {
        XCTAssertEqual(ActionOutcome.failed("No disk").notice, .failure("No disk"))
        XCTAssertEqual(ActionOutcome.notice(.success("Moved")).notice, .success("Moved"))
        for plain in [ActionOutcome.dismiss, .keepOpen, .setQuery("x"), .showActions(title: "t", actions: [])] {
            XCTAssertNil(plain.notice)
        }
        let fix = action("fix"), other = action("other")
        XCTAssertEqual(ActionOutcome.notice(.failure("a", fix: fix)), .notice(.failure("a", fix: action("fix"))))
        XCTAssertNotEqual(ActionOutcome.notice(.failure("a", fix: fix)), .notice(.failure("a", fix: other)))
        XCTAssertNotEqual(ActionOutcome.notice(.failure("a", fix: fix)), .notice(.failure("a")))
        XCTAssertNotEqual(ActionOutcome.notice(.success("a", undo: fix)), .notice(.success("a")))
        XCTAssertNotEqual(ActionOutcome.notice(.success("a")), .notice(.failure("a")))
        XCTAssertNotEqual(ActionOutcome.notice(.failure("a")), .failed("a"), "the same notice, told apart as written")
        XCTAssertEqual(ActionNotice.failure("a").defaultSymbol, "exclamationmark.triangle")
        XCTAssertEqual(ActionNotice.success("a").defaultSymbol, "arrow.uturn.backward")
        XCTAssertEqual(ActionNotice.undoWindow, 6)
    }

    func testRegistryOrdersByPriorityAndKind() {
        let registry = ActionRegistry()
        let host = RecordingActionHost()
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

        XCTAssertEqual(registry.actions(for: app, query: "r", host: host).map(\.id.rawValue), ["open", "reveal", "quit", "forget"])
        XCTAssertEqual(registry.actions(for: file, query: "f", host: host).map(\.id.rawValue), ["open", "reveal", "forget"])
        XCTAssertEqual(registry.actions(for: clip, query: "t", host: host).map(\.id.rawValue), ["forget"])
        XCTAssertEqual(registry.defaultAction(for: app, query: "r", host: host)?.id, .open)

        // A higher priority provider goes first in the list, and its "open" replaces the base one
        // (same id: the earlier provider wins). With nothing marked as default, the first is the default.
        registry.register(override, for: [.file], priority: 10)
        XCTAssertEqual(registry.actions(for: file, query: "f", host: host).map(\.id.rawValue), ["special", "open", "reveal", "forget"])
        XCTAssertEqual(registry.defaultAction(for: file, query: "f", host: host)?.id.rawValue, "special")
    }

    /// What Return runs is the action MARKED as default, wherever other modules register and at
    /// whatever priority (review finding: extras at priority 10 used to take Return over; on a
    /// running app that was Quit).
    func testReturnRunsTheMarkedDefaultWhateverThePriorities() {
        let registry = ActionRegistry()
        let host = RecordingActionHost()
        func open(_ item: Item) -> Action {
            Action(id: .open, title: "Open", isDefault: true) { ctx in ctx.host.open(item.payload.fileURL!); return .dismiss }
        }
        // The kind's owner (MonocleApps for .app, MonocleActions for .file and .folder).
        registry.register(ClosureActionProvider { item, _ in
            [open(item), Action(id: .showInFinder, title: "Show in Finder") { ctx in ctx.host.reveal(item.payload.fileURL!); return .dismiss }]
        }, for: [.app, .file, .folder])
        // Extras from another module, registered at a HIGHER priority: Quit only while the app runs (host asked at list time).
        registry.register(ClosureActionProvider(context: { ctx in
            guard ctx.item.kind == .app, let url = ctx.item.payload.fileURL else { return [] }
            var list = [Action(id: "showInfo", title: "Show Info") { c in c.host.showInfo(url); return .dismiss }]
            if ctx.host.isApplicationRunning(at: url) {
                list.insert(Action(id: "quit", title: "Quit") { c in c.host.quitApplication(at: url); return .dismiss }, at: 0)
            }
            return list
        }), for: [.app], priority: 10)
        // An assistant hand-off for every kind, also registered above the owner.
        registry.registerForAllKinds(ClosureActionProvider { _, _ in
            [Action(id: "ask", title: "Ask Assistant") { ctx in ctx.host.openURL(URL(string: "assistant-fixture://new")!); return .dismiss }]
        }, priority: 50)

        for kind in [ItemKind.app, .file, .folder] {
            let url = URL(fileURLWithPath: "/fixture/thing")
            let item = Item(id: ItemID(provider: "p", key: url.path), kind: kind, title: "thing", payload: .file(url))
            host.runningApplications = [url]
            host.effects = []
            let list = registry.actions(for: item, query: "th", host: host)
            XCTAssertEqual(list.first?.id, .open, "\(kind): the default heads the Tab list")
            let action = registry.defaultAction(for: item, query: "th", host: host)
            XCTAssertEqual(action?.id, .open, "\(kind)")
            _ = action?.perform(ActionContext(item: item, query: "th", host: host))
            XCTAssertEqual(host.effects, [.open(url)], "\(kind): Return opens; it never quits or asks an assistant")
            if kind == .app {
                XCTAssertEqual(list.map(\.id.rawValue), ["open", "ask", "quit", "showInfo", "showInFinder"])
                host.runningApplications = []
                XCTAssertEqual(registry.actions(for: item, query: "th", host: host).map(\.id.rawValue),
                               ["open", "ask", "showInfo", "showInFinder"], "Quit is offered only while the app runs")
            }
        }
    }

    /// The seam of the rule above: a provider that offers the SAME id as the owner's default, ahead
    /// of it, replaces that action (as for any id) and Return runs the replacement. Return never
    /// falls through to whatever else heads the list.
    func testAReplacementOfTheDefaultActionInheritsTheDefaultRole() {
        let registry = ActionRegistry()
        let host = RecordingActionHost()
        registry.register(ClosureActionProvider { _, _ in
            [Action(id: .open, title: "Open", isDefault: true) { ctx in ctx.host.copyToPasteboard("owner open"); return .dismiss },
             self.action("reveal")]
        }, for: [.file])
        registry.register(ClosureActionProvider { _, _ in
            [self.action("special"),
             Action(id: .open, title: "Open in Viewer") { ctx in ctx.host.copyToPasteboard("replacement open"); return .dismiss }]
        }, for: [.file], priority: 10)
        let file = Item(id: ItemID(provider: "files", key: "f"), kind: .file, title: "f.txt")
        let list = registry.actions(for: file, query: "f", host: host)
        XCTAssertEqual(list.map(\.id.rawValue), ["open", "special", "reveal"])
        XCTAssertEqual(list.map(\.title), ["Open in Viewer", "special", "reveal"])
        let action = registry.defaultAction(for: file, query: "f", host: host)
        XCTAssertEqual(action?.id, .open, "not \"special\", although it heads the higher-priority provider")
        _ = action?.perform(ActionContext(item: file, query: "f", host: host))
        XCTAssertEqual(host.effects, [.copy("replacement open")])
    }

    /// Open With...: the list comes from the host, the outcome is a second list, failure has an outcome.
    func testOpenWithUsesTheHostAndASecondList() {
        let host = RecordingActionHost()
        let file = URL(fileURLWithPath: "/fixture/report.pdf")
        let viewer = URL(fileURLWithPath: "/fixture/Viewer.app"), editor = URL(fileURLWithPath: "/fixture/Editor.app")
        host.applicationsToOpen = [viewer, editor]
        let item = Item(id: ItemID(provider: "files", key: file.path), kind: .file, title: "report.pdf", payload: .file(file))
        let openWith = Action(id: "openWith", title: "Open With…") { ctx in
            let apps = ctx.host.applications(toOpen: file)
            guard !apps.isEmpty else { return .failed("No application can open this file") }
            return .showActions(title: "Open \(ctx.item.title) with", actions: apps.map { app in
                Action(id: ActionID(rawValue: "openWith:" + app.path), title: app.deletingPathExtension().lastPathComponent) { c in
                    c.host.open(file, withApplicationAt: app)
                    return .dismiss
                }
            })
        }
        let ctx = ActionContext(item: item, query: "rep", host: host)
        guard case .showActions(let title, let list) = openWith.perform(ctx) else { return XCTFail("expected a second list") }
        XCTAssertEqual(title, "Open report.pdf with")
        XCTAssertEqual(list.map(\.title), ["Viewer", "Editor"])
        XCTAssertEqual(list[1].perform(ctx), .dismiss)
        XCTAssertEqual(host.effects, [.openWith(file, application: editor)])
        host.applicationsToOpen = []
        XCTAssertEqual(openWith.perform(ctx), .failed("No application can open this file"))
        // Outcomes compare by value; lists by title and action ids.
        XCTAssertEqual(ActionOutcome.showActions(title: "t", actions: list), .showActions(title: "t", actions: list))
        XCTAssertNotEqual(ActionOutcome.showActions(title: "t", actions: list), .showActions(title: "t", actions: []))
        XCTAssertNotEqual(ActionOutcome.failed("a"), .keepOpen)
        // Trash failing has something to say.
        host.trashSucceeds = false
        let trash = Action(id: "trash", title: "Move to Trash", needsConfirmation: true,
                           confirmationMessage: "Move “report.pdf” to the Trash?") { c in
            c.host.moveToTrash(file) ? .dismiss : .failed("“report.pdf” could not be moved to the Trash")
        }
        XCTAssertEqual(trash.perform(ctx), .failed("“report.pdf” could not be moved to the Trash"))
        XCTAssertEqual(trash.confirmationMessage, "Move “report.pdf” to the Trash?")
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
        XCTAssertEqual(host.applications(toOpen: file), [])
        host.applicationsToOpen = [app]
        XCTAssertEqual(host.applications(toOpen: file), [app])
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
                registrar.add(menuCommand: MenuCommand(title: "Demo switch", isChecked: { Demo.on }) { Demo.on.toggle() })
                registrar.setKindRank(4, for: "demo.kind")
                registrar.onStart { Demo.log.append("start") }
                registrar.onStop { Demo.log.append("stop") }
                registrar.add(settingsPane: SettingsPane(id: "Demo", title: "Demo", symbol: "gearshape") {
                    [SettingsField(id: "enabled", label: "Enabled", kind: .toggle,
                                   get: { .bool(registrar.settings.settings.modules["Demo"]?["enabled"]?.boolValue ?? false) },
                                   set: { v in registrar.settings.update { $0.modules["Demo"] = ["enabled": v] } })]
                })
            }
            @MainActor static var on = false
            @MainActor static var log: [String] = []
        }
        @MainActor final class StartStop: Provider {
            let id: ProviderID = "lifecycle"
            func start(host: any ProviderHost) { Demo.log.append("provider start") }
            func stop() { Demo.log.append("provider stop") }
            func query(_ query: Query, into results: inout [Candidate]) {}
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
        XCTAssertEqual(registrar.menuCommands.map(\.title), ["Demo command", "Demo switch"])
        XCTAssertEqual(registrar.menuCommands.map { $0.isChecked?() }, [nil, false])
        registrar.menuCommands[1].run()
        XCTAssertEqual(registrar.menuCommands[1].isChecked?(), true)
        XCTAssertEqual(registrar.kindRanks, ["demo.kind": 4])
        XCTAssertEqual(registrar.clock.now(), Date(timeIntervalSince1970: 5))
        registrar.reindexAll()
        XCTAssertEqual(reindexed, 1)

        // Lifecycle for modules without a provider (the ranker's store, the currency cache):
        // start handlers run before the providers start, stop handlers after they stop.
        registrar.add(provider: StartStop())
        registrar.startAll(host: RecordingProviderHost(storage: storage))
        registrar.stopAll()
        XCTAssertEqual(Demo.log, ["start", "provider start", "provider stop", "stop"])

        // A settings pane is data: a toggle whose value lives in settings.json under "modules".
        XCTAssertEqual(registrar.settingsPanes.map(\.title), ["Demo"])
        let field = registrar.settingsPanes[0].fields()[0]
        XCTAssertEqual(field.kind, .toggle)
        XCTAssertEqual(field.get(), .bool(false))
        var seen: [JSONValue?] = []
        let token = registrar.settings.observe { _, new in seen.append(new.modules["Demo"]) }
        field.set(.bool(true))
        XCTAssertEqual(field.get(), .bool(true))
        XCTAssertEqual(seen, [["enabled": true]], "module settings reach observers like any other setting")
        token.cancel()
        XCTAssertEqual(SettingsStore(storage: storage).settings.modules["Demo"], ["enabled": true], "and they are in the file")
    }
}
