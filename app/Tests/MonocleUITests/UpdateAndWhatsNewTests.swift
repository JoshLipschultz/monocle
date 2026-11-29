import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// Relaunch to Update and What's New (SPEC 24, E; design/WAVE6.md "stable-signing-updates", with
/// the lead's change: the owner runs Monocle from dist/, so the bundle it runs from is the one
/// watched and nothing is copied). Temp-folder bundles, a fake relauncher and a made-up clock;
/// nothing is relaunched, opened or terminated.
@MainActor
final class UpdateAndWhatsNewTests: XCTestCase {
    /// A clock long after any file these tests write: every bundle has settled.
    private let later: () -> Double = { Date().timeIntervalSince1970 + 60 }

    /// A fake bundle in a temp folder: an Info.plist stating `build`, signed (CodeResources) and
    /// with its executable, as make_app.sh leaves it.
    private func bundle(build: String?, signed: Bool = true, executable: Bool = true) throws -> URL {
        let app = makeTempDir().appendingPathComponent("Monocle Copy.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        if executable { try Data("bin".utf8).write(to: app.appendingPathComponent("Contents/MacOS/Monocle")) }
        if let build { try writePlist(app, build: build, signed: signed) }
        return app
    }

    /// Rewrites Info.plist dated `bump` seconds from now and, when `signed`, the signature
    /// dated the same, as a rebuild does (a rebuild within the same second must still look new).
    private func writePlist(_ app: URL, build: String, signed: Bool = true, bump: TimeInterval = 0) throws {
        let url = app.appendingPathComponent("Contents/Info.plist")
        let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": build], format: .xml, options: 0)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(bump)], ofItemAtPath: url.path)
        if signed { try sign(app, bump: bump) }
    }

    private func sign(_ app: URL, bump: TimeInterval) throws {
        let dir = app.appendingPathComponent("Contents/_CodeSignature")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("CodeResources")
        try Data("<plist/>".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(bump)], ofItemAtPath: url.path)
    }

    private func monitor(_ app: URL, running: Int?, now: (() -> Double)? = nil) -> BundleUpdateMonitor {
        BundleUpdateMonitor(bundleURL: app, runningBuild: running, now: now ?? later)
    }

    // MARK: Build comparison

    func testANewerBuildOnDiskIsOfferedAndAnEqualOlderOrMissingOneIsNot() throws {
        let app = try bundle(build: "214")
        XCTAssertEqual(monitor(app, running: 213).check(), BundleBuild(build: 214))
        XCTAssertNil(monitor(app, running: 214).check(), "equal")
        XCTAssertNil(monitor(app, running: 215).check(), "older")
        XCTAssertNil(monitor(try bundle(build: nil), running: 213).check(), "no Info.plist")
        XCTAssertNil(monitor(makeTempDir().appendingPathComponent("Gone.app"), running: 1).check(), "no bundle at all")
        XCTAssertNil(monitor(app, running: nil).check(), "a swift-run binary never offers")
    }

    func testBuildNumbersAreReadStrictly() throws {
        XCTAssertEqual(BundleBuild.number(" 214 "), 214)
        XCTAssertNil(BundleBuild.number("0.9.1"))
        XCTAssertNil(BundleBuild.number("0"))
        XCTAssertNil(BundleBuild.number(""))
        XCTAssertNil(BundleBuild.number(nil))
        let app = try bundle(build: nil)
        try Data("<plist><dict><key>CFBundle".utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try sign(app, bump: 0)
        XCTAssertNil(monitor(app, running: 1).check(), "a half-written plist offers nothing")
    }

    /// The plist is read only when the file changed; the other two files are only stat'ed.
    func testThePlistIsReadOnlyWhenTheFileChanges() throws {
        let app = try bundle(build: "213")
        let m = monitor(app, running: 213)
        XCTAssertNil(m.check())
        XCTAssertNil(m.check())
        XCTAssertNil(m.check())
        XCTAssertEqual(m.reads, 1)
        try writePlist(app, build: "214", bump: 10)
        XCTAssertEqual(m.check()?.build, 214)
        XCTAssertEqual(m.check()?.build, 214)
        XCTAssertEqual(m.reads, 2)
    }

    /// A bundle still being written or copied is not offered: relaunching into it would start an
    /// unsigned or half-copied app. It is offered once it is whole, without the plist changing again.
    func testABundleThatIsNotWholeYetIsNotOffered() throws {
        let app = try bundle(build: "214", signed: false)
        let m = monitor(app, running: 213)
        XCTAssertNil(m.check(), "Info.plist written, no signature yet")
        try sign(app, bump: -30)
        XCTAssertEqual(m.check()?.build, 214, "signed: whole, whichever file a copy stamped first")
        XCTAssertEqual(m.reads, 1, "the plist was not read again for it")

        let noBinary = try bundle(build: "214", executable: false)
        XCTAssertNil(monitor(noBinary, running: 213).check(), "no executable yet")
    }

    /// A bundle copied in file by file keeps its source's modification times, but every file's
    /// change time is the copy's: the offer waits until nothing has changed for `settleTime`.
    func testABundleIsOfferedOnlyOnceItHasSettled() throws {
        let app = try bundle(build: "214")
        var clock = Date().timeIntervalSince1970
        let m = monitor(app, running: 213, now: { clock })
        XCTAssertNil(m.check(), "just written")
        clock += BundleUpdateMonitor.settleTime + 1
        XCTAssertEqual(m.check()?.build, 214)
    }

    // MARK: The relaunch

    private final class FakeRelauncher: AppRelaunching {
        var calls: [(URL, Int32)] = []
        var fails = false
        func relaunch(bundle: URL, afterExitOf pid: Int32) throws {
            if fails { throw RelaunchError(status: 1) }
            calls.append((bundle, pid))
        }
    }

    func testTheHelperGetsThePidAndPathAsArgumentsAndWaitsBeforeOpening() throws {
        let path = URL(fileURLWithPath: "/tmp/it's a \"dist\" folder/Monocle.app")
        let args = RelaunchCommand.arguments(bundle: path, pid: 4242)
        XCTAssertEqual(args.count, 5)
        XCTAssertEqual(args[0], "-c")
        XCTAssertEqual(Array(args[3...]), ["4242", path.path], "passed as $1 and $2, never spliced into the script")
        let script = args[1]
        XCTAssertFalse(script.contains(path.path))
        XCTAssertTrue(script.hasPrefix("( ") && script.hasSuffix(") &"),
                      "the waiter is put in the background and the shell exits: launchd adopts it")
        XCTAssertTrue(script.contains("/bin/kill -0 \"$1\""), "waits for the old process (InstanceGuard)")
        XCTAssertTrue(script.contains("/usr/bin/open -n \"$2\""))
        let wait = try XCTUnwrap(script.range(of: "kill -0")), open = try XCTUnwrap(script.range(of: "open -n"))
        XCTAssertLessThan(wait.lowerBound, open.lowerBound)
        XCTAssertEqual(RelaunchCommand.shell, "/bin/sh")
        XCTAssertEqual(RelaunchCommand.environment(home: "/Users/someone"), ["PATH=/usr/bin:/bin", "HOME=/Users/someone"],
                       "none of Monocle's own environment (a Terminal's DYLD_* settings) goes on")
    }

    func testRelaunchStartsTheHelperThenQuitsAndAFailureDoesNotQuit() throws {
        let app = try bundle(build: "214")
        let fake = FakeRelauncher()
        var quits = 0
        var failures: [String] = []
        let u = UpdateCoordinator(bundleURL: app, runningBuild: 213, relauncher: fake, pid: 77, now: later) { quits += 1 }
        u.onFailure = { failures.append($0) }
        u.refresh()
        u.relaunch()
        XCTAssertEqual(fake.calls.map(\.0), [app])
        XCTAssertEqual(fake.calls.map(\.1), [77])
        XCTAssertEqual(quits, 1)
        XCTAssertEqual(failures, [])
        fake.fails = true
        u.relaunch()
        XCTAssertEqual(quits, 1, "still running: the helper never started")
        XCTAssertEqual(failures, [UpdateCoordinator.failureMessage], "and the user is told, whichever way it was asked for")
    }

    func testRefreshFollowsTheBundleOnDisk() throws {
        let app = try bundle(build: "213")
        let u = UpdateCoordinator(bundleURL: app, runningBuild: 213, relauncher: FakeRelauncher(), now: later) {}
        u.refresh()
        XCTAssertNil(u.pending)
        XCTAssertNil(u.menuTitle)
        XCTAssertNil(u.headerHint)
        try writePlist(app, build: "214", bump: 10)
        u.refresh()
        XCTAssertEqual(u.pending, BundleBuild(build: 214))
        try writePlist(app, build: "213", bump: 20)
        u.refresh()
        XCTAssertNil(u.pending, "a newer build replaced by an older one: the offer goes")
        try writePlist(app, build: "214", bump: 30)
        u.refresh()
        XCTAssertEqual(u.menuTitle, "Relaunch to Update (build 214)")
        XCTAssertEqual(u.headerHint, "Build 214 is ready. Choose Relaunch to Update in the menu bar.")
    }

    // MARK: The status menu

    func testTheMenuOffersTheRelaunchUnderAboutOnlyWhileABuildWaits() throws {
        var title: String?
        var relaunches = 0
        let controller = StatusMenuController { StatusMenuModel(themeNames: ["Monocle"], currentTheme: "Monocle", updateTitle: title) }
        controller.onRelaunchToUpdate = { relaunches += 1 }
        let menu = NSMenu()
        controller.populate(menu)
        XCTAssertFalse(menu.items.contains { $0.title.hasPrefix("Relaunch") })
        title = "Relaunch to Update (build 214)"
        controller.populate(menu)
        XCTAssertEqual(Array(menu.items.prefix(3).map { $0.isSeparatorItem ? "-" : $0.title }),
                       ["About Monocle", "Relaunch to Update (build 214)", "-"])
        menu.performActionForItem(at: 1)
        XCTAssertEqual(relaunches, 1)
    }

    // MARK: The line on the empty field

    private func launcher(host: RecordingHost = RecordingHost()) -> LauncherController {
        let c = LauncherController(theme: .fallback, visibleRows: 9, scale: 2,
                                   pipeline: QueryPipeline(providers: [SampleProvider()], ranker: RecordingRanker()),
                                   actions: sampleActions(), icons: IconCache(renderer: { i, p in syntheticIcon(i, p) }), actionHost: host)
        c.onRequestHide = { [unowned c] in c.reset() }
        return c
    }

    /// A newer build is a line under the idle header, not a row: on the empty field a row would
    /// be the selection, and Return, which does nothing there, would quit Monocle.
    func testANewerBuildIsAHintOnTheEmptyFieldAndReturnStillDoesNothing() throws {
        let app = try bundle(build: "213")
        let fake = FakeRelauncher()
        var quits = 0
        let u = UpdateCoordinator(bundleURL: app, runningBuild: 213, relauncher: fake, now: later) { quits += 1 }
        try writePlist(app, build: "214", bump: 10)
        u.refresh()
        let host = RecordingHost()
        let c = launcher(host: host)
        c.announce(u.headerHint)    // what the app does as the panel shows
        guard case .item(let header) = c.content.header else { return XCTFail("the idle header is an item") }
        XCTAssertEqual(header.name, LauncherController.idleTitle)
        XCTAssertEqual(header.notice?.message, "Build 214 is ready. Choose Relaunch to Update in the menu bar.")
        XCTAssertTrue(c.results.isEmpty, "no row")
        c.handle(.returnKey)
        XCTAssertEqual(fake.calls.count, 0)
        XCTAssertEqual(quits, 0)
    }

    // MARK: What's New

    func testTheTopSectionGivesUpToSixBullets() {
        let md = """
            # What's New in Monocle
            Some prose.
            - not in a section

            ## 0.9 · 29 Nov
            - One.
            - Two
            * Three
            - Four
            - Five
            - Six
            - Seven
            - Eight

            ## 0.8
            - Older
            """
        let w = WhatsNew.parse(md)
        XCTAssertEqual(w?.bullets, ["One.", "Two", "Three", "Four", "Five", "Six"])
        XCTAssertEqual(w?.headerLine, "New: One", "sentence case, no full stop")
    }

    func testAnEmptyOrBulletlessFileHasNoLine() {
        XCTAssertNil(WhatsNew.parse(""))
        let bare = WhatsNew.parse("## 0.9\n\nprose only\n")
        XCTAssertEqual(bare, WhatsNew(heading: "0.9", bullets: []))
        XCTAssertNil(bare?.headerLine)
    }

    func testTheShippedFileParses() throws {
        let text = try String(contentsOf: packageRoot.appendingPathComponent("WHATSNEW.md"), encoding: .utf8)
        let w = try XCTUnwrap(WhatsNew.parse(text))
        XCTAssertFalse(w.bullets.isEmpty)
        XCTAssertLessThanOrEqual(w.bullets.count, WhatsNew.maxBullets)
        XCTAssertNotNil(w.headerLine)
    }

    func testTheFingerprintFollowsTheSectionsContent() throws {
        let a = WhatsNew(heading: "0.9", bullets: ["One", "Two"])
        XCTAssertEqual(a.fingerprint, WhatsNew(heading: "0.9", bullets: ["One", "Two"]).fingerprint, "stable")
        XCTAssertEqual(a.fingerprint.count, 16)
        XCTAssertNotEqual(a.fingerprint, WhatsNew(heading: "0.9", bullets: ["One", "Three"]).fingerprint, "an edited bullet")
        XCTAssertNotEqual(a.fingerprint, WhatsNew(heading: "1.0", bullets: ["One", "Two"]).fingerprint, "a new section")
        XCTAssertEqual(WhatsNew.parse("## 0.9 · 29 Nov\n- One\n")?.heading, "0.9 · 29 Nov")
    }

    /// The line waits until the idle header has drawn it, and then never comes back for that section.
    func testTheLineShowsUntilSeenAndOncePerSection() {
        var stored: String?
        let w = WhatsNew(heading: "0.9", bullets: ["Relaunch to Update"])
        let a = WhatsNewAnnouncer(whatsNew: w, lastSeen: stored, isFirstLaunch: false) { stored = $0 }
        XCTAssertEqual(a.pendingLine, "New: Relaunch to Update", "a Monocle from before What's New: the line shows")
        XCTAssertNil(stored, "not marked before it shows")
        XCTAssertEqual(a.pendingLine, "New: Relaunch to Update", "asking does not use it up")
        a.markShown()
        XCTAssertEqual(stored, w.fingerprint)
        XCTAssertNil(a.pendingLine, "not on the next show")

        // Rebuilt and relaunched with WHATSNEW.md untouched: nothing.
        let rebuilt = WhatsNewAnnouncer(whatsNew: w, lastSeen: stored, isFirstLaunch: false) { stored = $0 }
        XCTAssertNil(rebuilt.pendingLine)
        // The section edited: the line again.
        let edited = WhatsNew(heading: "0.9", bullets: ["Relaunch to Update", "Faster first keys"])
        XCTAssertNotNil(WhatsNewAnnouncer(whatsNew: edited, lastSeen: stored, isFirstLaunch: false) { stored = $0 }.pendingLine)
    }

    func testAFirstLaunchOrNothingToSayOnlyRecordsTheSection() {
        var seen: [String] = []
        let w = WhatsNew(heading: "0.9", bullets: ["Relaunch to Update"])
        let first = WhatsNewAnnouncer(whatsNew: w, lastSeen: nil, isFirstLaunch: true) { seen.append($0) }
        XCTAssertNil(first.pendingLine, "a new user has no earlier Monocle to compare with")
        let bare = WhatsNew(heading: "1.0", bullets: [])
        let silent = WhatsNewAnnouncer(whatsNew: bare, lastSeen: w.fingerprint, isFirstLaunch: false) { seen.append($0) }
        XCTAssertNil(silent.pendingLine)
        XCTAssertEqual(seen, [w.fingerprint, bare.fingerprint])
        let none = WhatsNewAnnouncer(whatsNew: nil, lastSeen: "x", isFirstLaunch: false) { seen.append($0) }
        XCTAssertNil(none.pendingLine, "no file in the bundle (swift run)")
        none.markShown()
        XCTAssertEqual(seen.count, 2)
    }

    /// The launcher reports the line as shown on hide only if its idle header drew it: a show
    /// that opened on other text, or became an Instant Send hold, leaves it for next time.
    func testTheAnnouncementIsReportedOnlyWhenTheIdleHeaderDrewIt() {
        let c = launcher()
        var shown: [String] = []
        c.onAnnouncementShown = { shown.append($0) }

        c.type("sa")
        c.announce("New: Relaunch to Update")
        c.reset()
        XCTAssertEqual(shown, [], "the header showed the typed text's item, never the line")

        c.announce("New: Relaunch to Update")
        c.present(subject: LauncherSubject(item: Item(id: ItemID(provider: "t", key: "x"), kind: ItemKind("text"),
                                                      title: "x", icon: .symbol("doc")), title: "x"))
        c.reset()
        XCTAssertEqual(shown, [], "a hold took the show over")

        c.announce("New: Relaunch to Update")
        c.reset()
        XCTAssertEqual(shown, ["New: Relaunch to Update"])
        c.reset()
        XCTAssertEqual(shown.count, 1, "once")
    }

    func testTheAnnouncementIsTheIdleHeadersSecondLineUntilReset() throws {
        let c = launcher()
        c.announce("New: Relaunch to Update")
        guard case .item(let header) = c.content.header else { return XCTFail("the idle header is an item") }
        XCTAssertEqual(header.name, LauncherController.idleTitle)
        XCTAssertEqual(header.notice, HeaderNotice(message: "New: Relaunch to Update", isFailure: false))
        XCTAssertTrue(c.content.isHeaderNoticeShown)
        c.type("sa")
        if case .item(let h) = c.content.header { XCTAssertNil(h.notice, "typing shows the selected item as always") }
        c.type("")
        XCTAssertTrue(c.content.isHeaderNoticeShown, "back to the empty field within the same show")
        c.reset()
        XCTAssertNil(c.announcement)
        if case .item(let h) = c.content.header { XCTAssertNil(h.notice, "gone after the panel hides") }
    }
}
