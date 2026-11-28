import XCTest
@testable import ActionsKit

final class OrderingTests: XCTestCase {
    let registry = ActionRegistry.standard()

    func testDefaultActionIsOpenForEveryKind() {
        XCTAssertEqual(registry.defaultAction(for: fileContext())?.id, "open")
        XCTAssertEqual(registry.defaultAction(for: folderContext())?.id, "open")
        XCTAssertEqual(registry.defaultAction(for: appContext())?.id, "open")
        XCTAssertEqual(registry.defaultAction(for: appContext(running: true))?.id, "open")
        for kind in [ItemKind.file, .folder, .app] { XCTAssertEqual(registry.defaultRule(for: kind), ["open"]) }
    }

    func testUsageOrdersTheMiddleDefaultFirstDestructiveLast() {
        let usage = FakeUsage(scores: ["copyName": 5, "getInfo": 9, "trash": 1_000, "open": -50, "quickLook": 5])
        let list = ids(registry.actions(for: fileContext(), usage: usage))
        // open stays first despite a negative score; trash stays last despite the highest.
        // copyName and quickLook tie at 5: registration order (quickLook first) breaks it.
        XCTAssertEqual(list, ["open", "getInfo", "quickLook", "copyName", "reveal", "openWith", "copyPath", "copyFile", "trash"])
    }

    func testUsageIsPerKind() {
        let usage = FakeUsage(scores: ["folder/copyPath": 3])
        XCTAssertEqual(ids(registry.actions(for: folderContext(), usage: usage)).prefix(2), ["open", "copyPath"])
        XCTAssertEqual(ids(registry.actions(for: fileContext(), usage: usage)), ids(registry.actions(for: fileContext())))
    }

    func testEqualAndMissingUsageKeepsRegistrationOrder() {
        let flat = FakeUsage(scores: Dictionary(uniqueKeysWithValues:
            registry.allActions(for: .folder).map { ($0.id.rawValue, 7.0) }))
        let baseline = ids(registry.actions(for: folderContext()))
        XCTAssertEqual(ids(registry.actions(for: folderContext(), usage: flat)), baseline)
        XCTAssertEqual(ids(registry.actions(for: folderContext(), usage: FakeUsage())), baseline)
        // Deterministic across repeated calls.
        for _ in 0..<20 { XCTAssertEqual(ids(registry.actions(for: folderContext(), usage: flat)), baseline) }
    }

    func testNaNAndInfiniteUsage() {
        let usage = FakeUsage(scores: ["copyName": .nan, "reveal": .infinity, "copyPath": -.infinity, "getInfo": 1])
        let list = ids(registry.actions(for: fileContext(), usage: usage))
        XCTAssertEqual(list, ["open", "reveal", "getInfo", "openWith", "quickLook", "copyFile", "copyName", "copyPath", "trash"])
    }

    func testDestructiveKeepsRegistrationOrderAmongItself() {
        var r = ActionRegistry()
        let noop: @Sendable (ItemContext, ActionEnvironment) async throws -> ActionOutcome = { _, _ in .completed }
        r.register(Action(id: "d1", title: "D1", symbolName: "x", flags: .destructive, execute: noop), for: "k")
        r.register(Action(id: "a", title: "A", symbolName: "x", execute: noop), for: "k")
        r.register(Action(id: "d2", title: "D2", symbolName: "x", flags: .destructive, execute: noop), for: "k")
        r.register(Action(id: "b", title: "B", symbolName: "x", execute: noop), for: "k")
        let usage = FakeUsage(scores: ["d2": 100, "b": 2])
        let context = ItemContext(kind: "k", url: fileURL)
        XCTAssertEqual(ids(r.actions(for: context, usage: usage)), ["b", "a", "d1", "d2"])
        // A destructive default still leads.
        r.setDefaultRule(["d2"], for: "k")
        XCTAssertEqual(ids(r.actions(for: context, usage: usage)), ["d2", "b", "a", "d1"])
    }

    func testAppRunningOrderWithUsage() {
        // Quit and Force Quit are destructive: usage never lifts them out of the tail.
        let usage = FakeUsage(scores: ["quit": 4, "forceQuit": 99, "hide": 2])
        XCTAssertEqual(ids(registry.actions(for: appContext(running: true), usage: usage)),
                       ["open", "hide", "reveal", "getInfo", "copyBundleIdentifier", "copyPath", "quit", "forceQuit"])
    }

    func testNoDefaultWhenOpenUnavailable() {
        let usage = FakeUsage(scores: ["copyName": 2])
        let context = fileContext(exists: false)
        XCTAssertNil(registry.defaultAction(for: context))
        XCTAssertEqual(ids(registry.actions(for: context, usage: usage)), ["copyName", "copyPath"])
    }
}

final class RegistryTests: XCTestCase {
    private func action(_ id: String, title: String? = nil, flags: ActionFlags = [],
                        requires: ActionCapabilities = [],
                        available: @escaping @Sendable (ItemContext) -> Bool = { _ in true }) -> Action {
        Action(id: ActionID(id), title: title ?? id, symbolName: "circle", flags: flags, requires: requires,
               isAvailable: available, execute: { _, _ in .completed })
    }

    func testEmptyRegistry() {
        let r = ActionRegistry()
        XCTAssertTrue(r.kinds.isEmpty)
        XCTAssertTrue(r.actions(for: fileContext()).isEmpty)
        XCTAssertNil(r.defaultAction(for: fileContext()))
    }

    func testNewKindFromAnotherModule() {
        var r = ActionRegistry.standard()
        let clipboard: ItemKind = "clipboard"
        r.register([action("paste"), action("pin"), action("deleteEntry", flags: .destructive)], for: clipboard)
        r.setDefaultRule(["paste"], for: clipboard)
        XCTAssertEqual(r.kinds, [.app, "clipboard", .file, .folder])
        let context = ItemContext(kind: clipboard, url: URL(fileURLWithPath: "/dev/null"))
        XCTAssertEqual(ids(r.actions(for: context, usage: FakeUsage(scores: ["pin": 1]))), ["paste", "pin", "deleteEntry"])
        XCTAssertEqual(r.defaultAction(for: context)?.id, "paste")
        // Built-in kinds are untouched.
        XCTAssertEqual(ids(r.actions(for: fileContext())), ids(ActionRegistry.standard().actions(for: fileContext())))
    }

    func testExtendingABuiltInKind() {
        var r = ActionRegistry.standard()
        XCTAssertFalse(r.register(action("sendToClaude"), for: .file))
        let list = ids(r.actions(for: fileContext()))
        // New non-destructive action lands before the destructive tail.
        XCTAssertEqual(list.suffix(2), ["sendToClaude", "trash"])
        XCTAssertNil(r.action("sendToClaude", for: .folder))
    }

    func testDuplicateIDReplacesInPlace() {
        var r = ActionRegistry()
        r.register([action("a"), action("b"), action("c")], for: "k")
        XCTAssertTrue(r.register(action("b", title: "B2"), for: "k"))
        XCTAssertEqual(r.allActions(for: "k").map(\.title), ["a", "B2", "c"])
        XCTAssertEqual(r.action("b", for: "k")?.title, "B2")
        // Same id under another kind is independent.
        XCTAssertFalse(r.register(action("b"), for: "other"))
        XCTAssertEqual(r.action("b", for: "other")?.title, "b")
    }

    func testUnregister() {
        var r = ActionRegistry.standard()
        XCTAssertTrue(r.unregister("trash", for: .file))
        XCTAssertFalse(r.unregister("trash", for: .file))
        XCTAssertFalse(r.unregister("trash", for: "nope"))
        XCTAssertFalse(ids(r.actions(for: fileContext())).contains("trash"))
        XCTAssertNotNil(r.action("trash", for: .folder))
        // Removing the default leaves the list without a pinned first row.
        XCTAssertTrue(r.unregister("open", for: .file))
        XCTAssertNil(r.defaultAction(for: fileContext()))
        XCTAssertEqual(ids(r.actions(for: fileContext())).first, "reveal")
        // A kind emptied of actions is no longer listed.
        var small = ActionRegistry()
        small.register(action("only"), for: "k")
        small.unregister("only", for: "k")
        XCTAssertTrue(small.kinds.isEmpty)
    }

    func testDefaultRuleFallsThrough() {
        var r = ActionRegistry()
        r.register([
            action("needsQL", requires: .quickLook),
            action("ifRunning", available: { $0.isRunning }),
            action("always"),
        ], for: "k")
        r.setDefaultRule(["notRegistered", "needsQL", "ifRunning", "always"], for: "k")
        var context = ItemContext(kind: "k", url: fileURL)
        XCTAssertEqual(r.defaultAction(for: context, capabilities: .all)?.id, "needsQL")
        XCTAssertEqual(r.defaultAction(for: context, capabilities: [])?.id, "always")
        context.isRunning = true
        XCTAssertEqual(r.defaultAction(for: context, capabilities: [])?.id, "ifRunning")
        XCTAssertEqual(ids(r.actions(for: context, capabilities: [])), ["ifRunning", "always"])
        r.setDefaultRule([], for: "k")
        XCTAssertNil(r.defaultAction(for: context))
        // A rule for a kind with no actions is harmless.
        r.setDefaultRule(["x"], for: "empty")
        XCTAssertNil(r.defaultAction(for: ItemContext(kind: "empty", url: fileURL)))
        XCTAssertFalse(r.kinds.contains("empty"))
    }

    func testRegistryIsAValue() {
        let original = ActionRegistry.standard()
        var copy = original
        copy.unregister("open", for: .app)
        XCTAssertNotNil(original.action("open", for: .app))
        XCTAssertNil(copy.action("open", for: .app))
    }

    func testIdentifierTypes() {
        XCTAssertEqual(ItemKind("x"), ItemKind(rawValue: "x"))
        XCTAssertEqual(ItemKind.app.description, "app")
        XCTAssertEqual(ActionID("open"), ActionID(rawValue: "open"))
        XCTAssertEqual("\(StandardActions.trashID)", "trash")
        XCTAssertEqual(StandardActions.open.id, StandardActions.openID)
    }

    /// Measured, not asserted: building the Tab list runs once per Tab press.
    func testListBuildingBenchmark() {
        let registry = ActionRegistry.standard()
        let usage = FakeUsage(scores: ["copyName": 5, "getInfo": 9, "quickLook": 2])
        let contexts = [fileContext(), folderContext(), appContext(running: true)]
        let iterations = 20_000
        var total = 0
        for context in contexts { total += registry.actions(for: context, usage: usage).count } // warm up
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for i in 0..<iterations { total += registry.actions(for: contexts[i % 3], usage: usage).count }
        }
        let nanos = Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        print(String(format: "[benchmark] ActionRegistry.actions(for:usage:) %.2f µs per list (%@ build, %d lists)",
                     nanos / Double(iterations) / 1_000, build, iterations))
        XCTAssertGreaterThan(total, 0)
    }
}
