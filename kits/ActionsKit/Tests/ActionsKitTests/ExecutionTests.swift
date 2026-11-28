import XCTest
@testable import ActionsKit

final class ExecutionTests: XCTestCase {
    let registry = ActionRegistry.standard()

    private func run(_ id: ActionID, _ context: ItemContext, _ env: ActionEnvironment) async throws -> ActionOutcome {
        let action = try XCTUnwrap(registry.action(id, for: context.kind), "\(id) not registered for \(context.kind)")
        return try await ActionRunner.run(action, on: context, in: env)
    }

    private func assertThrows(_ expected: ActionError, _ body: () async throws -> ActionOutcome,
                              file: StaticString = #filePath, line: UInt = #line) async {
        do {
            let outcome = try await body()
            XCTFail("expected \(expected), got \(outcome)", file: file, line: line)
        } catch let error as ActionError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }

    // MARK: Exact executor calls

    func testFileActionsCallExecutorsWithExactArguments() async throws {
        let cases: [(ActionID, Call)] = [
            ("open", .open(fileURL)),
            ("reveal", .reveal(fileURL)),
            ("quickLook", .preview(fileURL)),
            ("copyPath", .setString("/nonexistent-actionskit/Docs/Report Q3.pdf")),
            ("copyFile", .setFileURLs([fileURL])),
            ("copyName", .setString("Report Q3.pdf")),
            ("getInfo", .showInfo(fileURL)),
        ]
        for (id, expected) in cases {
            let r = Recorder()
            let outcome = try await run(id, fileContext(), makeEnvironment(r))
            XCTAssertEqual(outcome, .completed, "\(id)")
            XCTAssertEqual(r.calls, [expected], "\(id)")
        }
    }

    func testFolderActionsCallExecutorsWithExactArguments() async throws {
        let cases: [(ActionID, Call)] = [
            ("open", .open(folderURL)),
            ("reveal", .reveal(folderURL)),
            ("quickLook", .preview(folderURL)),
            ("openInTerminal", .terminal(folderURL)),
            ("claudeCodeSession", .claude(folderURL)),
            ("copyPath", .setString("/nonexistent-actionskit/Projects/monocle")),
            ("copyFile", .setFileURLs([folderURL])),
            ("copyName", .setString("monocle")),
            ("getInfo", .showInfo(folderURL)),
        ]
        for (id, expected) in cases {
            let r = Recorder()
            let outcome = try await run(id, folderContext(), makeEnvironment(r))
            XCTAssertEqual(outcome, .completed, "\(id)")
            XCTAssertEqual(r.calls, [expected], "\(id)")
        }
    }

    func testBrowseIntoCallsNothingAndTellsTheHost() async throws {
        let r = Recorder()
        let outcome = try await run("browseInto", folderContext(), makeEnvironment(r))
        XCTAssertEqual(outcome, .browseInto(folderURL))
        XCTAssertEqual(r.calls, [])
    }

    func testAppActionsCallExecutorsWithExactArguments() async throws {
        let context = appContext(running: true, bundleID: "com.example.app", pid: 4242)
        let target = AppTarget(bundleURL: appURL, bundleIdentifier: "com.example.app", processIdentifier: 4242)
        XCTAssertEqual(context.appTarget, target)
        let cases: [(ActionID, Call)] = [
            ("open", .open(appURL)),
            ("reveal", .reveal(appURL)),
            ("quit", .quit(target)),
            ("hide", .hide(target)),
            ("getInfo", .showInfo(appURL)),
            ("copyBundleIdentifier", .setString("com.example.app")),
            ("copyPath", .setString("/nonexistent-actionskit/Applications/Example App.app")),
        ]
        for (id, expected) in cases {
            let r = Recorder()
            // The prompt would say no: none of these may ask.
            let outcome = try await run(id, context, makeEnvironment(r, confirm: false))
            XCTAssertEqual(outcome, .completed, "\(id)")
            XCTAssertEqual(r.calls, [expected], "\(id)")
        }
    }

    // MARK: Confirmation

    func testTrashDeclinedExecutesNothing() async throws {
        for context in [fileContext(), folderContext()] {
            let r = Recorder()
            let outcome = try await run("trash", context, makeEnvironment(r, confirm: false))
            XCTAssertEqual(outcome, .cancelled)
            XCTAssertEqual(r.effects, [])
            XCTAssertEqual(r.calls.count, 1) // asked exactly once
        }
    }

    func testTrashConfirmedAsksThenTrashes() async throws {
        let r = Recorder()
        let outcome = try await run("trash", fileContext(), makeEnvironment(r, confirm: true))
        XCTAssertEqual(outcome, .completed)
        let request = ConfirmationRequest(
            actionID: "trash",
            title: "Move “Report Q3.pdf” to the Trash?",
            message: "You can put it back from the Trash in Finder.",
            confirmTitle: "Move to Trash",
            isDestructive: true)
        XCTAssertEqual(r.calls, [.confirm(request), .trash(fileURL)])
    }

    func testForceQuitDeclinedExecutesNothing() async throws {
        let r = Recorder()
        let outcome = try await run("forceQuit", appContext(running: true), makeEnvironment(r, confirm: false))
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(r.effects, [])
    }

    func testForceQuitConfirmedAsksThenTerminates() async throws {
        let r = Recorder()
        let context = appContext(running: true, pid: 77)
        let outcome = try await run("forceQuit", context, makeEnvironment(r, confirm: true))
        XCTAssertEqual(outcome, .completed)
        let request = ConfirmationRequest(
            actionID: "forceQuit",
            title: "Force quit “Example App”?",
            message: "Any unsaved changes will be lost.",
            confirmTitle: "Force Quit",
            isDestructive: true)
        XCTAssertEqual(r.calls, [.confirm(request), .terminate(context.appTarget)])
    }

    func testOnlyTrashAndForceQuitAsk() {
        for kind in registry.kinds {
            for action in registry.allActions(for: kind) {
                let asks = action.id == "trash" || action.id == "forceQuit"
                XCTAssertEqual(action.needsConfirmation, asks, "\(kind)/\(action.id)")
                let context = ItemContext(kind: kind, url: fileURL, isRunning: true, bundleIdentifier: "x")
                XCTAssertEqual(action.confirmationRequest(for: context) != nil, asks)
            }
        }
    }

    func testGenericConfirmationForExtensionActions() async throws {
        let custom = Action(id: "wipe", title: "Wipe", symbolName: "flame",
                            flags: [.needsConfirmation],
                            execute: { ctx, env in try await env.fileOps.trash(ctx.url); return .completed })
        let request = try XCTUnwrap(custom.confirmationRequest(for: fileContext()))
        XCTAssertEqual(request, ConfirmationRequest(actionID: "wipe", title: "Wipe “Report Q3.pdf”?", message: "",
                                                    confirmTitle: "Wipe", isDestructive: false))
        let declined = Recorder()
        let no = try await ActionRunner.run(custom, on: fileContext(), in: makeEnvironment(declined, confirm: false))
        XCTAssertEqual(no, .cancelled)
        XCTAssertEqual(declined.calls, [.confirm(request)])
        let accepted = Recorder()
        let yes = try await ActionRunner.run(custom, on: fileContext(), in: makeEnvironment(accepted, confirm: true))
        XCTAssertEqual(yes, .completed)
        XCTAssertEqual(accepted.calls, [.confirm(request), .trash(fileURL)])
    }

    // MARK: Guard rails

    func testUnavailableActionThrowsBeforeAskingOrExecuting() async {
        let cases: [(ActionID, ItemContext)] = [
            ("trash", fileContext(writable: false)),
            ("trash", fileContext(exists: false)),
            ("open", fileContext(exists: false)),
            ("quit", appContext(running: false)),
            ("forceQuit", appContext(running: false)),
            ("hide", appContext(running: false)),
            ("browseInto", folderContext(package: true)),
            ("copyBundleIdentifier", appContext(bundleID: nil)),
        ]
        for (id, context) in cases {
            let r = Recorder()
            await assertThrows(.unavailable(id)) { try await self.run(id, context, makeEnvironment(r)) }
            XCTAssertEqual(r.calls, [], "\(id)")
        }
    }

    func testMissingCapabilityThrowsAndCallsNothing() async {
        for id in ["quickLook", "openWith", "openInTerminal", "claudeCodeSession"] as [ActionID] {
            let r = Recorder()
            await assertThrows(.missingCapability(id)) {
                try await self.run(id, folderContext(), makeEnvironment(r, optional: []))
            }
            XCTAssertEqual(r.calls, [], "\(id)")
        }
    }

    func testClaudeCodeIsAHookOnly() async throws {
        // Without the hook it is neither listed nor runnable.
        let without = makeEnvironment(Recorder(), optional: [.quickLook, .terminal, .openWith])
        XCTAssertFalse(ids(registry.actions(for: folderContext(), capabilities: without.capabilities)).contains("claudeCodeSession"))
        // With it, the only effect is the hook call with the folder; nothing is opened.
        let r = Recorder()
        _ = try await run("claudeCodeSession", folderContext(), makeEnvironment(r))
        XCTAssertEqual(r.calls, [.claude(folderURL)])
        XCTAssertNil(registry.action("claudeCodeSession", for: .file))
    }

    func testExecutorErrorsPropagate() async {
        for id in ["open", "copyPath", "getInfo", "quickLook", "openWith"] as [ActionID] {
            let r = Recorder()
            r.failing = true
            do {
                _ = try await run(id, fileContext(), makeEnvironment(r))
                XCTFail("\(id) should have thrown")
            } catch {
                XCTAssertTrue(error is FakeError, "\(id): \(error)")
            }
            XCTAssertEqual(r.calls.count, 1)
        }
        // A failing trash still asked first, and reports the failure rather than .completed.
        let r = Recorder()
        r.failing = true
        do {
            _ = try await run("trash", fileContext(), makeEnvironment(r, confirm: true))
            XCTFail("should have thrown")
        } catch {
            XCTAssertTrue(error is FakeError)
        }
        XCTAssertEqual(r.calls.count, 2)
    }

    func testCopyBundleIdentifierUncheckedWithoutIdentifier() async {
        let r = Recorder()
        await assertThrows(.unavailable("copyBundleIdentifier")) {
            try await StandardActions.copyBundleIdentifier.executeUnchecked(appContext(bundleID: nil), in: makeEnvironment(r))
        }
        XCTAssertEqual(r.calls, [])
    }

    func testAwkwardPathsAreCopiedVerbatim() async throws {
        let odd = URL(fileURLWithPath: "/nonexistent-actionskit/a b/“quoted” é 日本語/file name.tar.gz")
        let r = Recorder()
        let context = ItemContext(kind: .file, url: odd)
        _ = try await run("copyPath", context, makeEnvironment(r))
        _ = try await run("copyName", context, makeEnvironment(r))
        XCTAssertEqual(r.calls, [.setString("/nonexistent-actionskit/a b/“quoted” é 日本語/file name.tar.gz"),
                                 .setString("file name.tar.gz")])
    }

    // MARK: Open With

    func testOpenWithReturnsCandidatesWithoutOpening() async throws {
        let preview = ApplicationCandidate(url: URL(fileURLWithPath: "/Apps/Preview.app"), name: "Preview",
                                           bundleIdentifier: "com.apple.Preview", isDefault: true)
        let other = ApplicationCandidate(url: URL(fileURLWithPath: "/Apps/Other.app"), name: "Other")
        let r = Recorder()
        let outcome = try await run("openWith", fileContext(), makeEnvironment(r, candidates: [other, preview]))
        XCTAssertEqual(outcome, .chooseApplication(candidates: [other, preview], target: fileURL))
        XCTAssertEqual(r.calls, [.candidates(fileURL)])
    }

    func testOpenWithNoCandidates() async throws {
        let r = Recorder()
        let outcome = try await run("openWith", fileContext(), makeEnvironment(r))
        XCTAssertEqual(outcome, .chooseApplication(candidates: [], target: fileURL))
        XCTAssertTrue(StandardActions.openWithChoices([]).isEmpty)
    }

    func testOpenWithChoicesOrderDedupeAndExecution() async throws {
        let a = ApplicationCandidate(url: URL(fileURLWithPath: "/Apps/A.app"), name: "A")
        let b = ApplicationCandidate(url: URL(fileURLWithPath: "/Apps/B.app"), name: "B",
                                     bundleIdentifier: "Com.Example.B", isDefault: true)
        let c = ApplicationCandidate(url: URL(fileURLWithPath: "/Apps/C.app"), name: "C")
        let choices = StandardActions.openWithChoices([a, b, c, a, b])
        XCTAssertEqual(choices.map(\.title), ["B", "A", "C"])
        XCTAssertEqual(choices.map(\.subtitle), ["Default", nil, nil])
        XCTAssertEqual(ids(choices), ["openWith:/Apps/B.app", "openWith:/Apps/A.app", "openWith:/Apps/C.app"])
        XCTAssertEqual(choices[0].searchStrings, ["B", "com.example.b"])
        XCTAssertEqual(choices[1].searchStrings, ["A"])

        let r = Recorder()
        let outcome = try await ActionRunner.run(choices[2], on: fileContext(), in: makeEnvironment(r, confirm: false))
        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(r.calls, [.openWith(fileURL, app: c.url)])

        let gone = Recorder()
        await assertThrows(.unavailable("openWith:/Apps/C.app")) {
            try await ActionRunner.run(choices[2], on: fileContext(exists: false), in: makeEnvironment(gone))
        }
        XCTAssertEqual(gone.calls, [])
    }
}

/// The only tests that touch the disk, and only inside a fresh temporary directory.
final class ItemContextProbeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ActionsKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Plain removal of our own temporary directory; the Trash is never involved.
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try FileManager.default.removeItem(at: root)
    }

    func testPlainFile() throws {
        let url = root.appendingPathComponent("note.txt")
        try Data("hi".utf8).write(to: url)
        let context = ItemContext.probe(url: url)
        XCTAssertEqual(context.kind, .file)
        XCTAssertTrue(context.exists)
        XCTAssertTrue(context.isWritable)
        XCTAssertFalse(context.isPackage)
        XCTAssertFalse(context.isRunning)
        XCTAssertEqual(context.url, url)
        XCTAssertTrue(ids(ActionRegistry.standard().actions(for: context)).contains("trash"))
    }

    func testPlainFolder() throws {
        let url = root.appendingPathComponent("stuff", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let context = ItemContext.probe(url: url)
        XCTAssertEqual(context.kind, .folder)
        XCTAssertTrue(context.exists)
        XCTAssertFalse(context.isPackage)
        XCTAssertTrue(ids(ActionRegistry.standard().actions(for: context)).contains("browseInto"))
    }

    func testAppBundleDirectory() throws {
        let url = root.appendingPathComponent("Fake.app", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let context = ItemContext.probe(url: url, isRunning: true, bundleIdentifier: "com.example.fake", processIdentifier: 9)
        XCTAssertEqual(context.kind, .app)
        XCTAssertTrue(context.isPackage)
        XCTAssertTrue(context.isRunning)
        XCTAssertEqual(context.bundleIdentifier, "com.example.fake")
        XCTAssertEqual(context.processIdentifier, 9)
        XCTAssertEqual(context.displayName, "Fake")
    }

    func testMissingItem() {
        let url = root.appendingPathComponent("not-here.txt")
        let context = ItemContext.probe(url: url)
        XCTAssertEqual(context.kind, .file)
        XCTAssertFalse(context.exists)
        XCTAssertFalse(context.isWritable)
        XCTAssertEqual(ids(ActionRegistry.standard().actions(for: context)), ["copyPath", "copyName"])
    }

    func testExplicitKindWins() throws {
        let url = root.appendingPathComponent("dir", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertEqual(ItemContext.probe(url: url, kind: .file).kind, .file)
        XCTAssertEqual(ItemContext.probe(url: url, kind: "custom").kind, "custom")
    }

    func testItemInReadOnlyFolderIsNotWritable() throws {
        let locked = root.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false)
        let url = locked.appendingPathComponent("kept.txt")
        try Data().write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let context = ItemContext.probe(url: url)
        XCTAssertTrue(context.exists)
        XCTAssertFalse(context.isWritable)
        XCTAssertFalse(ids(ActionRegistry.standard().actions(for: context)).contains("trash"))
    }
}
