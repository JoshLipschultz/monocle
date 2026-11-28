import XCTest
import ActionsKit   // deliberately NOT @testable: everything here goes through the public API

// Adversarial review of ActionsKit (28 Nov 2026).
//
// Every test in this file FAILED against the kit as first delivered and names
// one concrete defect, except `testProbeCostMeasurement`, which only measures.
// All of them pass since the fixes of the same day and are kept, unchanged, as
// regression tests (the "DEFECT" comments describe the behaviour before the fix).
// Nothing here touches the system: fakes record calls, and the only disk
// access is inside a fresh temporary directory (no Trash, no real items).

// MARK: - Runner and confirmation

final class AdversarialConfirmationTests: XCTestCase {

    /// DEFECT: a confirmation builder is ignored unless `.needsConfirmation`
    /// is also set. An extension author who writes a prompt for a destructive
    /// action but forgets the second flag gets no prompt and no warning: the
    /// body runs even though the user would have said no.
    /// SPEC §14: "destructive actions confirm".
    func testConfirmationBuilderWithoutFlagStillAsks() async throws {
        let erase = Action(
            id: "erase",
            title: "Erase",
            symbolName: "trash",
            flags: [.destructive],
            confirmation: { _ in
                ConfirmationRequest(actionID: "erase", title: "Erase?", message: "", confirmTitle: "Erase", isDestructive: true)
            },
            execute: { ctx, env in
                try await env.fileOps.trash(ctx.url)
                return .completed
            }
        )
        let r = Recorder()
        let outcome = try await ActionRunner.run(erase, on: fileContext(), in: makeEnvironment(r, confirm: false))
        XCTAssertEqual(outcome, .cancelled, "the user declined; the author supplied a prompt")
        XCTAssertEqual(r.effects, [], "a declined destructive action must execute nothing")
        XCTAssertNotNil(erase.confirmationRequest(for: fileContext()),
                        "a supplied confirmation builder should not be silently dropped")
    }
}

// MARK: - Ordering

final class AdversarialOrderingTests: XCTestCase {
    let registry = ActionRegistry.standard()

    /// DEFECT (reading of the brief): "Quit (only if running; destructive-lite:
    /// no confirmation)" plus "destructive last". The model has exactly the two
    /// flags needed to say that (`destructive` without `needsConfirmation`),
    /// but Quit carries neither, so usage can float an unconfirmed Quit to the
    /// row directly under Open and it moves as usage changes.
    func testQuitIsDestructiveLiteAndStaysInTheTail() throws {
        let quit = try XCTUnwrap(registry.action("quit", for: .app))
        XCTAssertFalse(quit.needsConfirmation, "Quit must not ask")
        XCTAssertTrue(quit.isDestructive, "brief: Quit is destructive-lite")

        let heavyQuit = FakeUsage(scores: ["quit": 100])
        let list = ids(registry.actions(for: appContext(running: true), usage: heavyQuit))
        XCTAssertEqual(Array(list.suffix(2)), ["quit", "forceQuit"],
                       "destructive actions sort last whatever their usage; got \(list)")

        // The row under the user's finger must not turn into Quit as usage shifts.
        let before = ids(registry.actions(for: appContext(running: true), usage: FakeUsage(scores: ["hide": 5, "quit": 4])))
        let after = ids(registry.actions(for: appContext(running: true), usage: FakeUsage(scores: ["hide": 5, "quit": 6])))
        XCTAssertEqual(before.firstIndex(of: "quit"), after.firstIndex(of: "quit"),
                       "Quit moved from row \(before.firstIndex(of: "quit")!) to row \(after.firstIndex(of: "quit")!); it runs unconfirmed")
    }
}

// MARK: - Open With

final class AdversarialOpenWithTests: XCTestCase {

    /// DEFECT: duplicates are dropped by `URL` equality, but the action id is
    /// built from `url.path`. The same bundle given with and without a
    /// trailing slash (Launch Services returns directory URLs with one; a URL
    /// made from a path string has none) survives de-duplication and yields
    /// two actions with the SAME id. README: "duplicates dropped"; `Action`
    /// is `Identifiable`.
    func testSameAppWithAndWithoutTrailingSlashIsOneChoice() {
        let plain = URL(fileURLWithPath: "/nonexistent-actionskit/Applications/Viewer.app", isDirectory: false)
        let slashed = URL(fileURLWithPath: "/nonexistent-actionskit/Applications/Viewer.app", isDirectory: true)
        XCTAssertEqual(plain.path, slashed.path)
        let choices = StandardActions.openWithChoices([
            ApplicationCandidate(url: plain, name: "Viewer"),
            ApplicationCandidate(url: slashed, name: "Viewer", isDefault: true),
        ])
        XCTAssertEqual(Set(choices.map(\.id)).count, choices.count, "duplicate ActionID in the chooser: \(ids(choices))")
        XCTAssertEqual(choices.count, 1, "one application listed \(choices.count) times")
    }
}

// MARK: - Extension by other modules

final class AdversarialExtensionTests: XCTestCase {

    /// DEFECT: `ActionCapabilities` is a public OptionSet with a public
    /// `init(rawValue:)`, so a module adding a kind can declare its own
    /// optional service. But `ActionEnvironment.capabilities` is computed from
    /// four fixed fields and `.all` is those four bits, so such an action is
    /// never listed by default and can NEVER be run: `ActionRunner` throws
    /// `missingCapability` in every possible environment.
    /// This test expects extension bits to be satisfiable; making the type
    /// closed (no public `init(rawValue:)`) and documenting it is the other fix.
    func testAnExtensionCapabilityCanBeSatisfied() async {
        let clipboardStore = ActionCapabilities(rawValue: 1 << 4)
        let paste = Action(id: "paste", title: "Paste", symbolName: "doc.on.clipboard", requires: clipboardStore) { _, _ in .completed }
        var registry = ActionRegistry.standard()
        registry.register(paste, for: "clipboard")
        registry.setDefaultRule(["paste"], for: "clipboard")
        let context = ItemContext(kind: "clipboard", url: URL(fileURLWithPath: "/nonexistent-actionskit/clip", isDirectory: false))

        XCTAssertEqual(ids(registry.actions(for: context)), ["paste"],
                       "with default arguments the extension action is not listed")
        do {
            let outcome = try await ActionRunner.run(paste, on: context, in: makeEnvironment(Recorder()))
            XCTAssertEqual(outcome, .completed)
        } catch {
            XCTFail("no ActionEnvironment can ever provide an extension capability: \(error)")
        }
    }
}

// MARK: - Key hints

final class AdversarialKeyHintTests: XCTestCase {

    /// DEFECT: StandardActions says its hints avoid "the text-editing keys of
    /// the search field", and SPEC §14 requires standard text editing keys to
    /// work there (it names ⌥←). ⌘↓ / ⌘↑ / ⌘← / ⌘→ and ⌥← / ⌥→ are standard
    /// caret-movement keys in an NSTextField; Browse Into is hinted ⌘↓. The
    /// author's reserved list contains only the plain arrows.
    func testHintsAvoidCaretMovementKeys() {
        var reserved: Set<KeyHint> = []
        for key in [KeyHint.upKey, KeyHint.downKey, KeyHint.leftKey, KeyHint.rightKey] {
            reserved.insert(KeyHint(key, .command))
            reserved.insert(KeyHint(key, .option))
            reserved.insert(KeyHint(key, [.shift, .command]))
            reserved.insert(KeyHint(key, [.shift, .option]))
        }
        let registry = ActionRegistry.standard()
        for kind in registry.kinds {
            for action in registry.allActions(for: kind) {
                if let hint = action.keyHint {
                    XCTAssertFalse(reserved.contains(hint), "\(kind)/\(action.id) is hinted \(hint.display), a text-editing key")
                }
            }
        }
    }
}

// MARK: - ItemContext.probe (temporary directory only)

final class AdversarialProbeTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("ActionsKitAdversarial-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Plain removal of our own temporary directory; the Trash is never involved.
        if let e = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let u as URL in e { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path) }
        }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try fm.removeItem(at: root)
    }

    /// DEFECT: `probe` reads through `URL.resourceValues`, which caches on the
    /// URL object. A host that keeps `URL` values (an index does) and probes
    /// one again gets the OLD answer: a deleted item still "exists", so Open
    /// and Move to Trash are listed for something that is gone. On the main
    /// thread the cache lasts until the run loop turns; on a Swift concurrency
    /// thread (no run loop) it was still stale 0.3 s later in my runs.
    /// Seen to work off the main thread: `removeAllCachedResourceValues()` on
    /// a copy before reading, or building a fresh URL from the path.
    func testProbeIsNotStaleAfterTheItemDisappears() throws {
        let url = root.appendingPathComponent("gone.txt", isDirectory: false)
        try Data("x".utf8).write(to: url)
        XCTAssertTrue(ItemContext.probe(url: url).exists)
        try fm.removeItem(at: url)
        let second = ItemContext.probe(url: url)
        XCTAssertFalse(second.exists, "probe reported a deleted item as present")
        let listed = ids(ActionRegistry.standard().actions(for: second))
        XCTAssertEqual(listed, ["copyPath", "copyName"], "actions offered for a deleted item")
    }

    /// Same defect, off the main thread, with time passing between the probes.
    func testProbeIsNotStaleOffTheMainThread() async throws {
        let url = root.appendingPathComponent("gone-later.txt", isDirectory: false)
        try Data("x".utf8).write(to: url)
        let existsAfterDelete = await Task.detached { () -> Bool in
            _ = ItemContext.probe(url: url)
            try? FileManager.default.removeItem(at: url)
            try? await Task.sleep(nanoseconds: 100_000_000)
            return ItemContext.probe(url: url).exists
        }.value
        XCTAssertFalse(existsAfterDelete, "0.1 s after deletion, probe on a background task still says the item exists")
    }

    /// Same defect: a file replaced by a folder of the same name keeps its old kind.
    func testProbeSeesAFileReplacedByAFolder() throws {
        let url = root.appendingPathComponent("shape", isDirectory: false)
        try Data().write(to: url)
        XCTAssertEqual(ItemContext.probe(url: url).kind, .file)
        try fm.removeItem(at: url)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertEqual(ItemContext.probe(url: url).kind, .folder, "stale kind after the item changed type")
    }

    /// DEFECT: `resourceValues` does not follow links, so a symbolic link to a
    /// folder is classified `.file`: no Browse Into, no Open in Terminal, no
    /// Claude Code session, although Finder and the shell treat it as a folder.
    func testSymlinkToFolderIsAFolder() throws {
        let real = root.appendingPathComponent("real", isDirectory: true)
        try fm.createDirectory(at: real, withIntermediateDirectories: false)
        let link = root.appendingPathComponent("link", isDirectory: false)
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        let context = ItemContext.probe(url: link)
        XCTAssertEqual(context.kind, .folder, "a symlink to a folder was classified as \(context.kind)")
        let listed = ids(ActionRegistry.standard().actions(for: context))
        XCTAssertTrue(listed.contains("browseInto"), "\(listed)")
        XCTAssertTrue(listed.contains("openInTerminal"), "\(listed)")
    }

    /// DEFECT: a dangling symlink is reported as an existing file, so Open,
    /// Quick Look and Open With are offered for a target that is not there.
    func testBrokenSymlinkDoesNotOfferOpen() throws {
        let link = root.appendingPathComponent("dangling", isDirectory: false)
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("nowhere"))
        let context = ItemContext.probe(url: link)
        let listed = ids(ActionRegistry.standard().actions(for: context))
        XCTAssertFalse(listed.contains("open"), "Open offered for a dangling symlink: \(listed)")
        XCTAssertFalse(listed.contains("quickLook"), "\(listed)")
    }

    /// DEFECT: `probe` infers kind `.app` but never reads the bundle. Following
    /// the README example (`probe(url:isRunning:)`), `bundleIdentifier` is nil
    /// for every app, so the brief's Copy Bundle Identifier is never listed.
    /// This test expects probe to read the identifier; fixing the README
    /// example to pass it in is an equally valid fix (then change this test).
    func testProbeOfAnAppBundleFindsItsBundleIdentifier() throws {
        let app = root.appendingPathComponent("Fake.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.example.fake",
            "CFBundleName": "Fake",
            "CFBundlePackageType": "APPL",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist", isDirectory: false))

        let context = ItemContext.probe(url: app, isRunning: false)   // exactly as README does
        XCTAssertEqual(context.kind, .app)
        XCTAssertEqual(context.bundleIdentifier, "com.example.fake")
        XCTAssertTrue(ids(ActionRegistry.standard().actions(for: context)).contains("copyBundleIdentifier"),
                      "following the README, Copy Bundle Identifier is never listed")
    }

    /// DEFECT: for a non-file URL `resourceValues` succeeds with empty
    /// values, so `probe` says the item EXISTS; `isWritable` is then computed
    /// from `url.path` as if it were a file path (a relative path for an
    /// opaque URL, resolved against the working directory). The result is the
    /// full file list, Move to Trash included. The URLs below use a made-up
    /// scheme and are never opened or fetched.
    func testNonFileURLIsNotAnExistingWritableFile() throws {
        let real = root.appendingPathComponent("real.txt", isDirectory: false)
        try Data().write(to: real)
        let urls = [
            URL(string: "monocle-clip:42")!,
            URL(string: "monocle-clip://item/42")!,
            URL(string: "monocle-clip://item" + real.path)!,   // path happens to name a real file
        ]
        for url in urls {
            XCTAssertFalse(url.isFileURL)
            let context = ItemContext.probe(url: url)
            XCTAssertFalse(context.exists, "\(url) probed as existing")
            XCTAssertFalse(context.isWritable, "\(url) probed as removable")
            let listed = ids(ActionRegistry.standard().actions(for: context))
            XCTAssertFalse(listed.contains("trash"), "Move to Trash listed for \(url)")
            XCTAssertFalse(listed.contains("open"), "Open listed for \(url)")
        }
    }

    /// DEFECT: `isDeletableFile` ignores the user-immutable (Finder "Locked")
    /// flag, so Move to Trash is offered and the user is asked to confirm.
    /// INFERRED, not run: the trash move would then fail. No Trash operation
    /// is performed here; the rename below (inside the temp directory) only
    /// shows that a locked file cannot be moved.
    func testLockedFileIsNotWritable() throws {
        let url = root.appendingPathComponent("locked.txt", isDirectory: false)
        try Data().write(to: url)
        try fm.setAttributes([.immutable: true], ofItemAtPath: url.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: url.path) }
        XCTAssertThrowsError(try fm.moveItem(at: url, to: root.appendingPathComponent("moved.txt", isDirectory: false)),
                             "precondition: a locked file cannot be moved")
        let context = ItemContext.probe(url: url)
        XCTAssertFalse(context.isWritable, "a locked file was reported as removable")
        XCTAssertFalse(ids(ActionRegistry.standard().actions(for: context)).contains("trash"))
    }

    /// Doc claim: probe costs "tens of microseconds". Measured, not asserted.
    /// (Passes; the claim holds. A reused URL is cheaper only because of the
    /// cache that causes the staleness above.)
    func testProbeCostMeasurement() throws {
        let url = root.appendingPathComponent("bench.txt", isDirectory: false)
        try Data("x".utf8).write(to: url)
        let path = url.path
        let n = 2_000
        var existing = 0
        var start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<n where ItemContext.probe(url: URL(fileURLWithPath: path, isDirectory: false)).exists { existing += 1 }
        let fresh = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(n) / 1_000
        start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<n where ItemContext.probe(url: url).exists { existing += 1 }
        let reused = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(n) / 1_000
        XCTAssertEqual(existing, 2 * n)
        print(String(format: "[adversarial benchmark] ItemContext.probe %.1f µs per call with a fresh URL, %.1f µs reusing one URL (%d calls each)", fresh, reused, n))
    }
}
