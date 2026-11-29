import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleShortcuts

// Every test runs over fakes: no test lists the real library or runs a shortcut.

final class FakeLister: ShortcutsListing, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    var entries: [ShortcutEntry]
    var fails = false
    /// While set, `list` waits until it is signalled (a slow tool).
    var gate: DispatchSemaphore?

    init(_ entries: [ShortcutEntry] = []) { self.entries = entries }
    var calls: Int { lock.withLock { _calls } }

    func list() throws -> [ShortcutEntry] {
        lock.withLock { _calls += 1 }
        gate?.wait()
        if fails { throw CocoaError(.fileNoSuchFile) }
        return entries
    }
}

final class FakeRunner: ShortcutsRunning, @unchecked Sendable {
    struct Seen: Equatable {
        var request: ShortcutRunRequest
        /// The contents of each input file while the run was under way, and its permissions.
        var inputs: [String?]
        var permissions: [Int?]
    }
    private let lock = NSLock()
    private var _seen: [Seen] = []
    var result: ShortcutRunResult = .success
    /// What the "shortcut" writes to its output file, if anything.
    var output: String?
    /// Raw bytes it writes instead (a result that is not text).
    var outputData: Data?

    var seen: [Seen] { lock.withLock { _seen } }

    func run(_ request: ShortcutRunRequest) async -> ShortcutRunResult {
        let inputs = request.inputPaths.map { try? String(contentsOf: $0, encoding: .utf8) }
        let permissions = request.inputPaths.map {
            (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.posixPermissions] as? Int
        }
        if let data = outputData ?? output.map({ Data($0.utf8) }), let path = request.outputPath { try? data.write(to: path) }
        lock.withLock { _seen.append(Seen(request: request, inputs: inputs, permissions: permissions)) }
        return result
    }
}

final class MovableClock: MonocleClock, @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

@MainActor
final class ShortcutsTests: XCTestCase {
    static let resize = ShortcutEntry(name: "Resize Images", identifier: "6F9C1A2B-3D4E-4F50-8A61-7B8C9D0E1F23")
    static let web = ShortcutEntry(name: "Share (Web) – Café", identifier: "11111111-2222-4333-8444-555555555555")

    var storage: StorageRoot!
    var registrar: ModuleRegistrar!
    var host: RecordingProviderHost!
    let lister = FakeLister([ShortcutsTests.resize, ShortcutsTests.web])
    let runner = FakeRunner()
    let clock = MovableClock()
    var temporary: URL!
    var clipboard: String? = "from the clipboard"
    var provider: ShortcutsProvider!
    let actionHost = RecordingActionHost()

    override func setUp() async throws {
        storage = TemporaryStorage.make("monocle-shortcuts")
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent("monocle-shortcuts-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage), clock: clock)
        let environment = ShortcutsEnvironment(lister: lister, runner: runner, clipboardText: { [unowned self] in self.clipboard },
                                               temporaryDirectory: temporary, icon: .symbol("square.stack.3d.up"))
        provider = ShortcutsModule.register(in: registrar, environment: environment)
        host = RecordingProviderHost(storage: storage, clock: clock)
    }

    override func tearDown() async throws {
        registrar.stopAll()
        TemporaryStorage.remove(storage)
        try? FileManager.default.removeItem(at: temporary)
    }

    private func started() async {
        registrar.startAll(host: host)
        await provider.refreshTask?.value
    }

    private func rows(_ text: String, keyword: ProviderKeyword? = nil) -> [Item] {
        var out: [Candidate] = []
        provider.query(Query(raw: text, text: text, keyword: keyword), into: &out)
        return out.map(\.item)
    }

    private func perform(_ id: ActionID, on item: Item) -> ActionOutcome? {
        let context = ActionContext(item: item, query: "", host: actionHost, listing: true)
        return registrar.actions.actions(for: context).first { $0.id == id }?.perform(context)
    }

    private func lastRun() async {
        // The registrar's actions hold the run centre; its last task is reachable through the
        // send target, which shares it.
        await (registrar.service(SubjectInputTarget.self) as? ShortcutsSendTarget)?.runs.lastRun?.value
    }

    // MARK: Listing

    func testParserReadsNamesWithParenthesesAndUnicode() {
        let output = """
        Resize Images (6F9C1A2B-3D4E-4F50-8A61-7B8C9D0E1F23)
        Share (Web) – Café (11111111-2222-4333-8444-555555555555)
        Timer (5 min) 🍅 (AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE)
        Not a shortcut line
        Bare (name)
        """
        XCTAssertEqual(ShortcutsListParser.parse(output), [
            ShortcutsTests.resize,
            ShortcutsTests.web,
            ShortcutEntry(name: "Timer (5 min) 🍅", identifier: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"),
        ])
    }

    func testRowsMatchByNameAndUnderTheScope() async {
        await started()
        XCTAssertEqual(rows("resize").map(\.title), ["Resize Images"])
        XCTAssertEqual(rows("resize").first?.kind, .shortcut)
        XCTAssertEqual(rows("resize").first?.id, ItemID(provider: "shortcuts", key: ShortcutsTests.resize.identifier))
        XCTAssertEqual(rows("", keyword: ShortcutsProvider.keyword).map(\.title), ["Resize Images", "Share (Web) – Café"])
        XCTAssertEqual(rows("caf", keyword: ShortcutsProvider.keyword).map(\.title), ["Share (Web) – Café"])
        XCTAssertNotNil(ShortcutsProvider.keyword.scope)
        XCTAssertEqual(ShortcutsProvider.keyword.scope?.title, "Shortcuts")
    }

    func testRefreshIsThrottledToOnceAMinute() async {
        await started()
        XCTAssertEqual(lister.calls, 1, "listed at launch")
        clock.advance(30)
        provider.launcherDidShow()
        await provider.refreshTask?.value
        XCTAssertEqual(lister.calls, 1, "30 s later: not again")
        clock.advance(31)
        provider.launcherDidShow()
        await provider.refreshTask?.value
        XCTAssertEqual(lister.calls, 2, "61 s after the first: listed again")
        provider.reindex()
        await provider.refreshTask?.value
        XCTAssertEqual(lister.calls, 3, "Rescan Now does not wait")
    }

    func testAMissingToolMeansNoRowsAndNoCrash() async {
        lister.fails = true
        await started()
        XCTAssertEqual(rows("resize"), [])
        XCTAssertEqual(rows("", keyword: ShortcutsProvider.keyword), [])
        XCTAssertEqual(provider.status.itemCount, 0)
    }

    func testNoRowsUntilTheFirstListingAndTheKeystrokeNeverWaits() async {
        let gate = DispatchSemaphore(value: 0)
        lister.gate = gate
        registrar.startAll(host: host)
        // The listing is blocked in the background; the keystroke answers at once, with nothing.
        let t0 = Date()
        XCTAssertEqual(rows("resize"), [])
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.5)
        gate.signal()
        await provider.refreshTask?.value
        XCTAssertEqual(rows("resize").map(\.title), ["Resize Images"])
        XCTAssertTrue(host.indexChanges.contains("shortcuts"), "the host hears when the rows arrive")
    }

    // MARK: Running

    func testReturnRunsTheShortcutByItsIdentifier() async throws {
        await started()
        let row = try XCTUnwrap(rows("resize").first)
        let context = ActionContext(item: row, query: "resize", host: actionHost)
        let action = try XCTUnwrap(registrar.actions.defaultAction(for: context))
        XCTAssertEqual(action.id, "shortcuts.run")
        XCTAssertEqual(action.perform(context), .dismiss, "the panel hides at once")
        await lastRun()
        XCTAssertEqual(runner.seen.map(\.request.identifier), [ShortcutsTests.resize.identifier])
        XCTAssertEqual(runner.seen.first?.request.inputPaths, [])
        XCTAssertEqual(actionHost.effects, [], "nothing is copied when the user did not ask")
    }

    func testTabOffersTheRunVariantsEditAndCopyName() async throws {
        await started()
        let row = try XCTUnwrap(rows("resize").first)
        let ids = registrar.actions.actions(for: ActionContext(item: row, query: "", host: actionHost, listing: true)).map(\.id)
        XCTAssertEqual(ids, ["shortcuts.run", "shortcuts.runAndCopy", "shortcuts.runWithClipboard", "shortcuts.edit", "shortcuts.copyName"])
        _ = perform("shortcuts.edit", on: row)
        _ = perform("shortcuts.copyName", on: row)
        XCTAssertEqual(actionHost.effects, [.openURL(URL(string: "shortcuts://open-shortcut?name=Resize%20Images")!), .copy("Resize Images")])
    }

    func testRunAndCopyResultCopiesTheOutputWithThePanelHidden() async throws {
        await started()
        runner.output = "42 images resized\nmore"
        let row = try XCTUnwrap(rows("resize").first)
        XCTAssertEqual(perform("shortcuts.runAndCopy", on: row), .dismiss)
        await lastRun()
        XCTAssertEqual(actionHost.effects, [.copy("42 images resized\nmore")])
        XCTAssertNotNil(runner.seen.first?.request.outputPath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: runner.seen.first!.request.outputPath!.path), "removed afterwards")
    }

    func testAResultIsOfferedOnlyWhileThePanelWasOpenedAgainDuringTheRun() async throws {
        await started()
        runner.output = "Done: 3 files"
        let row = try XCTUnwrap(rows("resize").first)
        // Hidden throughout: the result is dropped.
        _ = perform("shortcuts.run", on: row)
        await lastRun()
        provider.launcherDidShow()
        XCTAssertEqual(rows(""), [])
        // Opened again while it ran: the result is a row, and Return copies it.
        let runs = try XCTUnwrap((registrar.service(SubjectInputTarget.self) as? ShortcutsSendTarget)?.runs)
        runs.start(ShortcutsTests.resize, input: .none, copyResult: false, host: actionHost)
        provider.launcherDidShow()
        await lastRun()
        let notice = try XCTUnwrap(rows("").first)
        XCTAssertEqual(notice.kind, .shortcutResult)
        XCTAssertEqual(notice.title, "Done: 3 files")
        XCTAssertEqual(registrar.makePipeline().rowDetail(for: notice), "Copy Result")
        XCTAssertEqual(perform("shortcuts.copyResult", on: notice), .dismiss)
        XCTAssertEqual(actionHost.effects, [.copy("Done: 3 files")])
        XCTAssertEqual(rows(""), [], "taken down once used")
    }

    func testAFailureShowsOnTheNextShowAndNotOnTheOneAfter() async throws {
        await started()
        runner.result = .failure("It ended with an error")
        let row = try XCTUnwrap(rows("resize").first)
        _ = perform("shortcuts.run", on: row)
        await lastRun()
        XCTAssertEqual(rows(""), [], "the panel is hidden: nothing to show yet")
        provider.launcherDidShow()
        let notice = try XCTUnwrap(rows("").first)
        XCTAssertEqual(notice.kind, .shortcutFailure)
        XCTAssertEqual(notice.title, "\u{201C}Resize Images\u{201D} failed")
        XCTAssertEqual(registrar.makePipeline().rowDetail(for: notice), "It ended with an error", "why it failed")
        XCTAssertEqual(rows("res").map(\.kind), [.shortcut], "typing moves on from the notice")
        let open = try XCTUnwrap(registrar.actions.defaultAction(for: ActionContext(item: notice, query: "", host: actionHost)))
        XCTAssertEqual(open.title, "Open in Shortcuts")
        XCTAssertFalse(open.countsAsPick)
        provider.launcherDidShow()
        XCTAssertEqual(rows(""), [], "gone on the show after")
    }

    /// Opened again while the run went on: the failure is offered on that show (the panel may be
    /// up), and on the next one in case it was hidden again first; never on a third.
    func testAFailureWhileThePanelWasOpenedAgainIsOfferedThenAndOnTheNextShowOnly() async throws {
        await started()
        runner.result = .failure("Timed out after 60 seconds")
        let runs = try XCTUnwrap((registrar.service(SubjectInputTarget.self) as? ShortcutsSendTarget)?.runs)
        runs.start(ShortcutsTests.resize, input: .none, copyResult: false, host: actionHost)
        provider.launcherDidShow()
        await lastRun()
        XCTAssertEqual(rows("").map(\.kind), [.shortcutFailure], "on the show under way")
        XCTAssertEqual(registrar.makePipeline().rowDetail(for: try XCTUnwrap(rows("").first)), "Timed out after 60 seconds")
        provider.launcherDidShow()
        XCTAssertEqual(rows("").map(\.kind), [.shortcutFailure], "and the next")
        provider.launcherDidShow()
        XCTAssertEqual(rows(""), [], "not a third")
    }

    /// Only "Run and Copy Result" asks for the result as text; a plain Run takes the result in its
    /// own type, so a shortcut that returns an image cannot fail over it.
    func testOnlyRunAndCopyResultAsksForPlainText() async throws {
        await started()
        let row = try XCTUnwrap(rows("resize").first)
        _ = perform("shortcuts.run", on: row)
        await lastRun()
        _ = perform("shortcuts.runAndCopy", on: row)
        await lastRun()
        XCTAssertEqual(runner.seen.map(\.request.outputAsText), [false, true])
        XCTAssertEqual(runner.seen.map { $0.request.outputPath?.pathExtension }, ["", "txt"],
                       "no extension the tool could take a type from, unless text was asked for")
    }

    /// A result that is not UTF-8 text (an image written in its own type) is no text result: the
    /// run succeeded, no row is offered and nothing is copied.
    func testAResultThatIsNotTextIsNoResult() async throws {
        runner.outputData = Data([0x89, 0x50, 0x4E, 0x47, 0xFF, 0xFE, 0x00, 0xC3])
        let (result, output) = await ShortcutRunJob.perform(identifier: "x", input: .none, wantsOutput: true,
                                                            runner: runner, temporaryDirectory: temporary)
        XCTAssertEqual(result, .success)
        XCTAssertNil(output)
        await started()
        let runs = try XCTUnwrap((registrar.service(SubjectInputTarget.self) as? ShortcutsSendTarget)?.runs)
        runs.start(ShortcutsTests.resize, input: .none, copyResult: false, host: actionHost)
        provider.launcherDidShow()
        await lastRun()
        XCTAssertEqual(rows(""), [], "no result row, and no failure")
        XCTAssertEqual(actionHost.effects, [])
    }

    /// A read cut at the size cap inside a character still gives the text before it.
    func testATextResultCutInsideACharacterIsStillText() {
        let text = Data("caf\u{00E9}".utf8)               // é is two bytes
        XCTAssertEqual(ShortcutRunJob.decodeText(text.dropLast(), truncated: true), "caf")
        XCTAssertNil(ShortcutRunJob.decodeText(text.dropLast(), truncated: false))
    }

    func testRunWithClipboardPassesThePrivateTextFile() async throws {
        await started()
        let row = try XCTUnwrap(rows("resize").first)
        XCTAssertEqual(perform("shortcuts.runWithClipboard", on: row), .dismiss)
        await lastRun()
        XCTAssertEqual(runner.seen.first?.inputs, ["from the clipboard"])
        clipboard = nil
        XCTAssertEqual(perform("shortcuts.runWithClipboard", on: row), .failed("The clipboard holds no text"))
    }

    // MARK: Instant Send

    func testHeldFilesArePassedAsTheShortcutsInput() async throws {
        await started()
        let row = try XCTUnwrap(rows("resize").first)
        let target = try XCTUnwrap(registrar.service(SubjectInputTarget.self))
        let files = [URL(fileURLWithPath: "/Fixtures/a.png"), URL(fileURLWithPath: "/Fixtures/b.png")]
        let send = try XCTUnwrap(target.sendAction(.files(files), to: row))
        XCTAssertEqual(send.title, "Run \u{201C}Resize Images\u{201D} with 2 items")
        XCTAssertTrue(send.isDefault)
        XCTAssertEqual(send.perform(ActionContext(item: row, query: "res", host: actionHost)), .dismiss)
        await lastRun()
        XCTAssertEqual(runner.seen.first?.request.inputPaths, files)
        XCTAssertNil(target.sendAction(.files(files), to: Item(id: ItemID(provider: "apps", key: "x"), kind: .app, title: "X")))
    }

    func testHeldTextGoesInAPrivateTemporaryFileThatIsRemovedAfterwards() async throws {
        await started()
        let row = try XCTUnwrap(rows("resize").first)
        let text = "Line one\nline two — ünïcode\n"
        let send = try XCTUnwrap(registrar.service(SubjectInputTarget.self)?.sendAction(.text(text), to: row))
        _ = send.perform(ActionContext(item: row, query: "res", host: actionHost))
        await lastRun()
        let seen = try XCTUnwrap(runner.seen.first)
        XCTAssertEqual(seen.inputs, [text], "exactly the text")
        XCTAssertEqual(seen.permissions, [0o600])
        let input = try XCTUnwrap(seen.request.inputPaths.first)
        XCTAssertTrue(input.path.hasPrefix(temporary.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: input.path), "deleted when the run ended")
        XCTAssertFalse(FileManager.default.fileExists(atPath: input.deletingLastPathComponent().path), "with its folder")
    }

    func testTheRunsFolderIsPrivateAndGoneEvenAfterAFailure() async throws {
        runner.result = .failure("Timed out after 60 seconds")
        let (result, output) = await ShortcutRunJob.perform(identifier: "x", input: .text("t"), wantsOutput: true,
                                                            runner: runner, temporaryDirectory: temporary)
        XCTAssertEqual(result, .failure("Timed out after 60 seconds"))
        XCTAssertNil(output)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temporary.path), [])
        let folder = try XCTUnwrap(ShortcutRunJob.makePrivateFolder(in: temporary))
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: folder.path))[.posixPermissions] as? Int, 0o700)
    }

    func testFirstLineOfAResult() {
        XCTAssertEqual(ShortcutNotices.firstLine("\n  \nhello world  \nsecond"), "hello world")
        XCTAssertEqual(ShortcutNotices.firstLine(String(repeating: "a", count: 200)).count, 121)
    }
}
