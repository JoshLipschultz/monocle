import XCTest
@testable import ActionsKit

// Tests added with the fixes for the adversarial review. Fakes and a fresh
// temporary directory only; nothing here touches the system.

// MARK: - Which running process a target means (pure)

final class RunningAppResolutionTests: XCTestCase {
    let stable = URL(fileURLWithPath: "/nonexistent-actionskit/Applications/Editor.app", isDirectory: true)
    let beta = URL(fileURLWithPath: "/nonexistent-actionskit/Applications/Editor Beta.app", isDirectory: true)
    let other = URL(fileURLWithPath: "/nonexistent-actionskit/Applications/Mail.app", isDirectory: true)
    let editorID = "com.example.editor"

    func cand(_ pid: Int32, _ url: URL?, _ identifier: String?) -> RunningAppCandidate {
        RunningAppCandidate(processIdentifier: pid, bundleURL: url, bundleIdentifier: identifier)
    }

    func testPidIsUsedWhenItIsStillTheSameBundle() {
        let target = AppTarget(bundleURL: stable, bundleIdentifier: editorID, processIdentifier: 20)
        let running = [cand(10, stable, editorID), cand(20, stable, editorID)]   // two instances: the pid picks one
        XCTAssertEqual(target.resolve(among: running), .match(processIdentifier: 20))
    }

    func testStalePidNowBelongingToAnotherAppIsNeverTrusted() {
        let target = AppTarget(bundleURL: stable, bundleIdentifier: editorID, processIdentifier: 20)
        // pid 20 was recycled by an unrelated app; the editor is no longer running.
        XCTAssertEqual(target.resolve(among: [cand(20, other, "com.example.mail")]), .notRunning)
        // ...or it relaunched under a new pid: the bundle URL finds it.
        XCTAssertEqual(target.resolve(among: [cand(20, other, "com.example.mail"), cand(31, stable, editorID)]),
                       .match(processIdentifier: 31))
    }

    func testPidOfAnotherCopyWithTheSameIdentifierIsRejected() {
        // Host snapshot says pid 20, but pid 20 is the beta at another path.
        let target = AppTarget(bundleURL: stable, bundleIdentifier: editorID, processIdentifier: 20)
        XCTAssertEqual(target.resolve(among: [cand(20, beta, editorID), cand(21, stable, editorID)]), .match(processIdentifier: 21))
    }

    func testBundleURLIsMatchedBeforeTheIdentifier() {
        // Stable and beta share an identifier; the beta comes first in the list.
        let target = AppTarget(bundleURL: stable, bundleIdentifier: editorID)
        XCTAssertEqual(target.resolve(among: [cand(5, beta, editorID), cand(6, stable, editorID)]), .match(processIdentifier: 6))
        let betaTarget = AppTarget(bundleURL: beta, bundleIdentifier: editorID)
        XCTAssertEqual(betaTarget.resolve(among: [cand(6, stable, editorID), cand(5, beta, editorID)]), .match(processIdentifier: 5))
    }

    func testTrailingSlashAndDotSegmentsDoNotMatter() {
        let spelled = URL(fileURLWithPath: "/nonexistent-actionskit/Applications/./Editor.app", isDirectory: false)
        let target = AppTarget(bundleURL: spelled)
        XCTAssertEqual(target.resolve(among: [cand(7, stable, nil)]), .match(processIdentifier: 7))
    }

    func testSeveralInstancesOfTheSameBundleWithoutAPidAreAmbiguous() {
        let target = AppTarget(bundleURL: stable, bundleIdentifier: editorID)
        XCTAssertEqual(target.resolve(among: [cand(1, stable, editorID), cand(2, stable, editorID)]), .ambiguous)
        // A pid that matches neither does not help.
        let stale = AppTarget(bundleURL: stable, bundleIdentifier: editorID, processIdentifier: 99)
        XCTAssertEqual(stale.resolve(among: [cand(1, stable, editorID), cand(2, stable, editorID)]), .ambiguous)
    }

    func testIdentifierFallbackOnlyWhenExactlyOneInstance() {
        // Running from another path (e.g. translocated): no URL match.
        let elsewhere = URL(fileURLWithPath: "/nonexistent-actionskit/private/translocated/Editor.app", isDirectory: true)
        let target = AppTarget(bundleURL: stable, bundleIdentifier: editorID)
        XCTAssertEqual(target.resolve(among: [cand(3, elsewhere, editorID), cand(4, other, "com.example.mail")]),
                       .match(processIdentifier: 3))
        XCTAssertEqual(target.resolve(among: [cand(3, elsewhere, editorID), cand(4, beta, editorID)]), .ambiguous)
        // No identifier on the target: never falls back.
        XCTAssertEqual(AppTarget(bundleURL: stable).resolve(among: [cand(3, elsewhere, editorID)]), .notRunning)
        XCTAssertEqual(AppTarget(bundleURL: stable, bundleIdentifier: "").resolve(among: [cand(3, elsewhere, "")]), .notRunning)
    }

    func testProcessWithoutABundleURL() {
        let target = AppTarget(bundleURL: stable, bundleIdentifier: editorID, processIdentifier: 8)
        XCTAssertEqual(target.resolve(among: [cand(8, nil, editorID)]), .match(processIdentifier: 8))
        XCTAssertEqual(target.resolve(among: [cand(8, nil, "com.example.else")]), .notRunning)
        XCTAssertEqual(target.resolve(among: [cand(8, nil, nil)]), .notRunning)
    }

    func testNothingRunning() {
        XCTAssertEqual(AppTarget(bundleURL: stable, bundleIdentifier: editorID, processIdentifier: 1).resolve(among: []), .notRunning)
    }
}

// MARK: - Confirmation, flags, capabilities

final class ReviewFixModelTests: XCTestCase {

    func testConfirmationBuilderImpliesTheFlag() {
        let a = Action(id: "x", title: "X", symbolName: "x",
                       confirmation: { _ in ConfirmationRequest(actionID: "x", title: "X?", message: "", confirmTitle: "X", isDestructive: false) },
                       execute: { _, _ in .completed })
        XCTAssertEqual(a.flags, [.needsConfirmation])
        XCTAssertTrue(a.needsConfirmation)
        XCTAssertEqual(a.confirmationRequest(for: fileContext())?.title, "X?")
        // No builder, no flag: no prompt.
        let b = Action(id: "y", title: "Y", symbolName: "x", flags: [.destructive], execute: { _, _ in .completed })
        XCTAssertNil(b.confirmationRequest(for: fileContext()))
    }

    func testNoBuiltInActionHasAPromptItDoesNotAnnounce() {
        let registry = ActionRegistry.standard()
        for kind in registry.kinds {
            for action in registry.allActions(for: kind) {
                XCTAssertEqual(action.confirmationRequest(for: appContext(running: true)) != nil, action.needsConfirmation)
            }
        }
        let asking = Set(registry.kinds.flatMap { registry.allActions(for: $0) }.filter(\.needsConfirmation).map(\.id.rawValue))
        XCTAssertEqual(asking, ["trash", "forceQuit"])
    }

    /// Quit is destructive-lite: in the tail, but it never asks.
    func testQuitRunsWithoutAskingEvenIfThePromptWouldDecline() async throws {
        let r = Recorder()
        let context = appContext(running: true, pid: 77)
        let outcome = try await ActionRunner.run(StandardActions.quit, on: context, in: makeEnvironment(r, confirm: false))
        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(r.effects, [.quit(context.appTarget)])
        XCTAssertNil(StandardActions.quit.confirmationRequest(for: context))
    }

    func testExtensionCapabilityIsGatedByTheEnvironment() async throws {
        let store = ActionCapabilities.custom(0)
        XCTAssertEqual(store.rawValue, 1 << 16)
        XCTAssertTrue(ActionCapabilities.builtIn.isDisjoint(with: store))
        XCTAssertTrue(ActionCapabilities.all.isSuperset(of: store))
        XCTAssertEqual(ActionCapabilities.custom(-3), .custom(0))
        XCTAssertEqual(ActionCapabilities.custom(500), .custom(47))

        let paste = Action(id: "paste", title: "Paste", symbolName: "doc", requires: store) { _, _ in .completed }
        var registry = ActionRegistry()
        registry.register(paste, for: "clipboard")
        let context = ItemContext(kind: "clipboard", url: fileURL)

        var env = makeEnvironment(Recorder(), optional: .builtIn)   // host does not provide it
        XCTAssertFalse(env.capabilities.contains(store))
        XCTAssertEqual(ids(registry.actions(for: context, capabilities: env.capabilities)), [])
        do {
            _ = try await ActionRunner.run(paste, on: context, in: env)
            XCTFail("expected missingCapability")
        } catch {
            XCTAssertEqual(error as? ActionError, .missingCapability("paste"))
        }

        env.additionalCapabilities = store                           // now it does
        XCTAssertEqual(ids(registry.actions(for: context, capabilities: env.capabilities)), ["paste"])
        let outcome = try await ActionRunner.run(paste, on: context, in: env)
        XCTAssertEqual(outcome, .completed)
    }

    /// A host cannot claim a built-in service it did not inject.
    func testAdditionalCapabilitiesCannotFakeABuiltInService() async {
        let r = Recorder()
        var env = makeEnvironment(r, optional: [])
        env.additionalCapabilities = .all
        XCTAssertTrue(env.capabilities.isDisjoint(with: .builtIn))
        do {
            _ = try await ActionRunner.run(StandardActions.quickLook, on: fileContext(), in: env)
            XCTFail("expected missingCapability")
        } catch {
            XCTAssertEqual(error as? ActionError, .missingCapability("quickLook"))
        }
        XCTAssertEqual(r.effects, [])
    }

    func testOpenWithChoiceIdsAreUniqueAndStandardized() {
        let a = URL(fileURLWithPath: "/nonexistent-actionskit/Applications/A.app", isDirectory: true)
        let aDotted = URL(fileURLWithPath: "/nonexistent-actionskit/Applications/../Applications/A.app", isDirectory: false)
        let b = URL(fileURLWithPath: "/nonexistent-actionskit/Applications/B.app", isDirectory: true)
        let choices = StandardActions.openWithChoices([
            ApplicationCandidate(url: a, name: "A"),
            ApplicationCandidate(url: b, name: "B", isDefault: true),
            ApplicationCandidate(url: aDotted, name: "A again"),
        ])
        XCTAssertEqual(ids(choices), [
            "openWith:/nonexistent-actionskit/Applications/B.app",
            "openWith:/nonexistent-actionskit/Applications/A.app",
        ])
        XCTAssertEqual(choices.map(\.title), ["B", "A"])
    }
}

// MARK: - probe (temporary directory only)

final class ReviewFixProbeTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("ActionsKitFixes-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Plain removal of our own temporary directory; the Trash is never involved.
        try fm.removeItem(at: root)
    }

    private func makeApp(_ name: String, plist: Data?) throws -> URL {
        let app = root.appendingPathComponent(name, isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        if let plist { try plist.write(to: contents.appendingPathComponent("Info.plist", isDirectory: false)) }
        return app
    }

    private func plist(_ identifier: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
    }

    func testBundleIdentifierIsReadFreshEachTime() throws {
        let app = try makeApp("Fresh.app", plist: try plist("com.example.one"))
        XCTAssertEqual(ItemContext.probe(url: app).bundleIdentifier, "com.example.one")
        try plist("com.example.two").write(to: app.appendingPathComponent("Contents/Info.plist"))
        XCTAssertEqual(ItemContext.probe(url: app).bundleIdentifier, "com.example.two", "identifier was cached")
        try fm.removeItem(at: app.appendingPathComponent("Contents/Info.plist"))
        XCTAssertNil(ItemContext.probe(url: app).bundleIdentifier)
    }

    func testExplicitBundleIdentifierWins() throws {
        let app = try makeApp("Named.app", plist: try plist("com.example.disk"))
        XCTAssertEqual(ItemContext.probe(url: app, bundleIdentifier: "com.example.host").bundleIdentifier, "com.example.host")
    }

    func testMalformedOrOddInfoPlistGivesNoIdentifier() throws {
        let garbage = try makeApp("Garbage.app", plist: Data([0x00, 0xff, 0x13, 0x37]))
        let empty = try makeApp("Empty.app", plist: Data())
        let notAString = try makeApp("Number.app", plist: try plist(42))
        let blank = try makeApp("Blank.app", plist: try plist(""))
        let array = try makeApp("Array.app", plist: try PropertyListSerialization.data(fromPropertyList: ["x"], format: .xml, options: 0))
        let none = try makeApp("None.app", plist: nil)
        for app in [garbage, empty, notAString, blank, array, none] {
            let context = ItemContext.probe(url: app)
            XCTAssertEqual(context.kind, .app, app.lastPathComponent)
            XCTAssertNil(context.bundleIdentifier, app.lastPathComponent)
            XCTAssertFalse(ids(ActionRegistry.standard().actions(for: context)).contains("copyBundleIdentifier"))
        }
        XCTAssertNil(ItemContext.readBundleIdentifier(ofBundleAt: URL(string: "monocle-clip://x/Fake.app")!))
        XCTAssertNil(ItemContext.readBundleIdentifier(ofBundleAt: root.appendingPathComponent("missing.app")))
    }

    func testFilesAndFoldersNeverGetABundleIdentifier() throws {
        let file = root.appendingPathComponent("a.txt")
        try Data().write(to: file)
        XCTAssertNil(ItemContext.probe(url: file).bundleIdentifier)
        XCTAssertNil(ItemContext.probe(url: root).bundleIdentifier)
        // A plain file forced to kind .app has no bundle to read.
        XCTAssertNil(ItemContext.probe(url: file, kind: .app).bundleIdentifier)
    }

    func testSymlinkToAnAppIsAnAppAndKeepsItsOwnURL() throws {
        let app = try makeApp("Real.app", plist: try plist("com.example.real"))
        let link = root.appendingPathComponent("Alias.app", isDirectory: false)
        try fm.createSymbolicLink(at: link, withDestinationURL: app)
        let context = ItemContext.probe(url: link)
        XCTAssertEqual(context.kind, .app)
        XCTAssertTrue(context.isPackage)
        XCTAssertEqual(context.url, link, "the link stays the target of Trash and Copy")
        XCTAssertEqual(context.bundleIdentifier, "com.example.real")
    }

    func testSymlinkToAFileIsAFileAndTheLinkItselfIsWhatGetsTrashed() async throws {
        let real = root.appendingPathComponent("real.txt")
        try Data().write(to: real)
        let link = root.appendingPathComponent("link.txt", isDirectory: false)
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        let context = ItemContext.probe(url: link)
        XCTAssertEqual(context.kind, .file)
        XCTAssertTrue(context.exists)
        XCTAssertTrue(context.isWritable)
        let r = Recorder()
        _ = try await ActionRunner.run(StandardActions.trash, on: context, in: makeEnvironment(r))
        XCTAssertEqual(r.effects, [.trash(link)])   // fake: nothing is moved
    }

    func testDanglingAndLoopingSymlinksAreMissing() throws {
        let dangling = root.appendingPathComponent("dangling", isDirectory: false)
        try fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: "nowhere")
        let a = root.appendingPathComponent("loop-a", isDirectory: false)
        let b = root.appendingPathComponent("loop-b", isDirectory: false)
        try fm.createSymbolicLink(atPath: a.path, withDestinationPath: "loop-b")
        try fm.createSymbolicLink(atPath: b.path, withDestinationPath: "loop-a")
        for url in [dangling, a] {
            let context = ItemContext.probe(url: url)
            XCTAssertFalse(context.exists)
            XCTAssertFalse(context.isWritable)
            XCTAssertEqual(ids(ActionRegistry.standard().actions(for: context)), ["copyPath", "copyName"])
        }
    }

    func testProbeSeesAnItemAppearAndAFolderBecomeAFile() throws {
        let url = root.appendingPathComponent("later")
        XCTAssertFalse(ItemContext.probe(url: url).exists)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertEqual(ItemContext.probe(url: url).kind, .folder)
        try fm.removeItem(at: url)
        try Data().write(to: url)
        let context = ItemContext.probe(url: url)
        XCTAssertTrue(context.exists)
        XCTAssertEqual(context.kind, .file)
    }

    func testNonFileURLKeepsAnExplicitKindButNeverExists() {
        let url = URL(string: "monocle-clip://item/42")!
        let context = ItemContext.probe(url: url, kind: "clipboard", isRunning: true, bundleIdentifier: "x", processIdentifier: 3)
        XCTAssertEqual(context.kind, "clipboard")
        XCTAssertEqual(context.url, url)
        XCTAssertFalse(context.exists)
        XCTAssertFalse(context.isWritable)
        XCTAssertFalse(context.isPackage)
        XCTAssertTrue(context.isRunning)
        XCTAssertEqual(context.bundleIdentifier, "x")
        XCTAssertEqual(context.processIdentifier, 3)
    }

    func testUnlockingAFileMakesItWritableAgain() throws {
        let url = root.appendingPathComponent("lock.txt")
        try Data().write(to: url)
        try fm.setAttributes([.immutable: true], ofItemAtPath: url.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: url.path) }
        XCTAssertFalse(ItemContext.probe(url: url).isWritable)
        try fm.setAttributes([.immutable: false], ofItemAtPath: url.path)
        XCTAssertTrue(ItemContext.probe(url: url).isWritable)
    }

    func testNonAppPackageIsAFileWithThePackageFlag() throws {
        // `.bundle` is a package type the system declares itself.
        let url = root.appendingPathComponent("Thing.bundle", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        let context = ItemContext.probe(url: url)
        XCTAssertTrue(context.isPackage)
        XCTAssertEqual(context.kind, .file)
        XCTAssertNil(context.bundleIdentifier)
    }

    /// Measured, not asserted: probing an app includes reading its Info.plist.
    func testProbeAppBundleCostMeasurement() throws {
        let app = try makeApp("Bench.app", plist: try plist("com.example.bench"))
        let n = 2_000
        var found = 0
        var start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<n where ItemContext.probe(url: app).bundleIdentifier != nil { found += 1 }
        let reading = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(n) / 1_000
        start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<n where ItemContext.probe(url: app, bundleIdentifier: "com.example.bench").bundleIdentifier != nil { found += 1 }
        let passed = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(n) / 1_000
        XCTAssertEqual(found, 2 * n)
        print(String(format: "[benchmark] ItemContext.probe on an app bundle: %.1f µs reading Info.plist, %.1f µs with the identifier passed in (%d calls each)", reading, passed, n))
    }
}
