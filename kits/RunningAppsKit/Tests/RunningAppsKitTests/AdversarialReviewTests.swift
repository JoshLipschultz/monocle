import XCTest
@testable import RunningAppsKit

// Regression tests from an adversarial review of RunningAppsKit. Each test pinned a defect
// that has since been fixed; the doc comments describe the defect as it was found. They
// fail by assertion only (no traps, no hangs: every wait has a timeout), except the
// change-handler test, which would trap on a regression. Fakes only; nothing here touches
// the real system.

/// A source that lets something happen between the moment the model's `resync()` has read
/// the full list and the moment it reconciles it. That window is real: `resync()` calls
/// `source.runningApps()` with no lock held (about 4 ms against the real NSWorkspace
/// source), and the adapter may run `resync()` on a background queue while workspace
/// notifications keep arriving on the main thread.
private final class RacingSource: RunningAppsSource, @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [RunningApp]
    private var handlers: [@Sendable (RunningAppEvent) -> Void] = []
    private var afterNextRead: (@Sendable (RacingSource) -> Void)?

    init(_ apps: [RunningApp]) { self.apps = apps }

    func set(_ apps: [RunningApp]) { lock.withLock { self.apps = apps } }

    /// One-shot: runs inside the next `runningApps()`, after the list was captured and
    /// before it is handed to the model.
    func afterNextRead(_ body: @escaping @Sendable (RacingSource) -> Void) {
        lock.withLock { afterNextRead = body }
    }

    func runningApps() -> [RunningApp] {
        let (captured, hook) = lock.withLock { () -> ([RunningApp], (@Sendable (RacingSource) -> Void)?) in
            let h = afterNextRead
            afterNextRead = nil
            return (apps, h)
        }
        hook?(self)
        return captured
    }

    func observe(_ handler: @escaping @Sendable (RunningAppEvent) -> Void) -> any RunningAppsObservation {
        lock.withLock { handlers.append(handler) }
        return FakeSource.Token {}
    }

    func emit(_ event: RunningAppEvent) {
        let current = lock.withLock { handlers }
        for h in current { h(event) }
    }
}

final class AdversarialReviewTests: XCTestCase {
    private let a = app(10, "A", active: true, launched: 9)
    private let b = app(11, "B", launched: 8)
    private let c = app(12, "C", launched: 7)

    private func racingModel(_ apps: [RunningApp]) -> (RunningAppsModel, RacingSource, FakeControl) {
        let source = RacingSource(apps)
        let control = FakeControl()
        let model = RunningAppsModel(
            source: source, control: control,
            configuration: .init(launcherPID: 99, launcherBundleID: "dev.monocle.app"))
        return (model, source, control)
    }

    // MARK: 1. resync() applies a stale full list over newer events

    /// B quits while a background `resync()` is between "read the list" and "reconcile".
    /// The terminate event is applied first (B removed), then the stale list re-adds B as
    /// a "new" app. No further event will ever remove it: a dead app stays listed, marked
    /// running, and sits at index 1 (the "previous app" slot) until some later resync.
    func testAppThatQuitsDuringBackgroundResyncComesBackAsAGhost() {
        let (m, source, _) = racingModel([a, b, c])
        XCTAssertEqual(m.names, ["A", "B", "C"])

        let didRead = DispatchSemaphore(value: 0), proceed = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        source.afterNextRead { _ in
            didRead.signal()
            _ = proceed.wait(timeout: .now() + 5)
        }
        // The README's recommended usage: resync off the main thread.
        DispatchQueue.global().async { m.resync(); done.signal() }

        guard didRead.wait(timeout: .now() + 5) == .success else { return XCTFail("resync never read the source") }
        // Meanwhile, on "the main thread", B's terminate notification arrives.
        source.set([a, c])
        source.emit(.terminated(b))
        XCTAssertEqual(m.names, ["A", "C"], "sanity: the event itself is handled correctly")
        proceed.signal()
        guard done.wait(timeout: .now() + 5) == .success else { return XCTFail("resync never finished") }

        XCTAssertEqual(m.names, ["A", "C"], "resync resurrected an app that had already quit")
        XCTAssertFalse(m.snapshot.isRunning(bundleID: "com.example.b"), "running indicator shown for a dead app")
        XCTAssertNil(m.snapshot.app(pid: 11))
    }

    /// The mirror image: an app that launches inside the window is inserted by its launch
    /// event and then thrown away by the stale list ("vanished apps are dropped").
    func testAppThatLaunchesDuringResyncIsDropped() {
        let (m, source, _) = racingModel([a, b])
        let late = c, newList = [a, b, c]
        source.afterNextRead { s in
            s.set(newList)
            s.emit(.launched(late))
        }
        m.resync()
        XCTAssertEqual(m.names, ["A", "C", "B"], "an app launched during resync vanished from the model")
        XCTAssertTrue(m.snapshot.isRunning(bundleID: "com.example.c"))
    }

    /// `init` documents: "Subscribes to the source's events first, then seeds from its
    /// current list, so an app that launches in between is not missed." It is missed when
    /// the launch lands after the list was read (the existing test only covers a launch
    /// that lands before the read).
    func testInitMissesAnAppLaunchedBetweenTheReadAndTheReconcile() {
        let source = RacingSource([a, b])
        let late = c, newList = [a, b, c]
        source.afterNextRead { s in
            s.set(newList)
            s.emit(.launched(late))
        }
        let m = RunningAppsModel(source: source, control: FakeControl())
        XCTAssertTrue(m.snapshot.isRunning(bundleID: "com.example.c"),
                      "init's doc comment promises a launch between subscribe and seed is not missed")
        XCTAssertEqual(m.names, ["A", "C", "B"])
    }

    /// The user switches from A to B inside the window. The stale list still says A is
    /// active, so reconcile moves A back to the front and marks it active. The default
    /// (nil) target of an UNCONFIRMED action is then the wrong app: "Quit" quits A, the
    /// app the user just left, instead of B, the app they are in.
    func testActivationDuringResyncIsRevertedAndTheDefaultQuitHitsTheWrongApp() {
        let (m, source, control) = racingModel([a, b, c])
        let bActive = app(11, "B", active: true, launched: 8)
        let aIdle = app(10, "A", launched: 9)
        let newList = [aIdle, bActive, c]
        source.afterNextRead { s in
            s.set(newList)
            s.emit(.activated(bActive))
        }
        m.resync()
        XCTAssertEqual(m.snapshot.mostRecent?.name, "B", "stale resync undid the activation of B")
        XCTAssertEqual(m.snapshot.all.filter(\.isActive).map(\.name), ["B"])
        _ = m.execute(m.prepare(.quit))
        XCTAssertEqual(control.calls, [.init(op: .terminate, pid: 11)], "default Quit went to the app the user had left")
    }

    // MARK: 1b. "Accessory apps" admits system agents, and they can become the default target

    /// The option to include accessory apps is documented as "menu-bar apps and the like".
    /// The model applies no filter beyond the activation policy, so on a real Mac the view
    /// is dominated by loginwindow, Dock, SystemUIServer, Control Center, WebKit XPC
    /// services and bundle-less processes (see the read-only real-system test in
    /// RunningAppsKitAppKitTests/AdversarialReviewRealSystemTests.swift). Worse,
    /// `mostRecent` and the nil-target default come from this same unfiltered list: as soon
    /// as one of those agents is reported active, an UNCONFIRMED default "Quit" is aimed at
    /// it, and "Quit all other apps" keeps the agent and lists every regular app, including
    /// the one the user is working in, as a target. (Whether macOS actually posts an
    /// activation notification for loginwindow and friends was NOT verified; the model has
    /// no defence if it does.)
    func testAccessoryViewAndDefaultTargetAdmitSystemAgentsAndXPCServices() {
        func accessory(_ pid: Int32, _ name: String, _ id: String, _ path: String?) -> RunningApp {
            RunningApp(pid: pid, bundleID: id, name: name, bundleURL: path.map { URL(fileURLWithPath: $0) },
                       activationPolicy: .accessory, launchDate: nil)
        }
        let menuBarApp = accessory(30, "Rectangle", "com.knollsoft.Rectangle", "/Applications/Rectangle.app")
        let loginwindow = accessory(31, "loginwindow", "com.apple.loginwindow", "/System/Library/CoreServices/loginwindow.app")
        let xpc = accessory(32, "Safari Networking", "com.apple.WebKit.Networking",
                            "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc")
        let bundleless = accessory(33, "Safari Web Content", "com.apple.WebKit.WebContent", nil)
        let (m, s, _) = makeModel([a, b, menuBarApp, loginwindow, xpc, bundleless])

        XCTAssertEqual(Set(m.snapshot.withAccessory.titles), ["A", "B", "Rectangle"],
                       "the accessory view lists system agents, XPC services and bundle-less processes")

        s.emit(.activated(loginwindow))
        XCTAssertEqual(m.snapshot.mostRecent?.name, "A", "a system agent became the default target")
        XCTAssertEqual(m.prepare(.quit).targets.map(\.name), ["A"], "default Quit (no confirmation) is aimed at loginwindow")
        let plan = m.prepare(.quitAllOthers)
        XCTAssertEqual(plan.kept?.name, "A", "quit-all keeps loginwindow instead of the user's app")
        XCTAssertEqual(plan.targets.map(\.name), ["B"], "quit-all would quit the app the user is in")
    }

    // MARK: 2. A late event for an app that has already terminated resurrects it

    /// README, "Malformed input": "events for unknown apps insert them; stale or duplicate
    /// events change nothing." A deactivate / hide / unhide / activate that arrives after
    /// the same process's terminate event is the canonical stale event, and it re-inserts
    /// the dead process at index 1. The model keeps no record of processes it has seen
    /// terminate, and the real source forwards events without looking at
    /// `NSRunningApplication.isTerminated`. (Whether macOS ever delivers the notifications
    /// in this order, e.g. after a force quit or crash, was NOT verified.)
    func testStaleEventAfterTerminateResurrectsTheApp() {
        let stale: [(String, (RunningApp) -> RunningAppEvent)] = [
            ("deactivated", { .deactivated($0) }), ("hidden", { .hidden($0) }),
            ("unhidden", { .unhidden($0) }), ("activated", { .activated($0) }),
        ]
        for (label, make) in stale {
            let (m, s, _) = makeModel([a, b, c])
            s.emit(.terminated(b))
            XCTAssertEqual(m.names, ["A", "C"])
            let g = m.snapshot.generation
            s.emit(make(b)) // late, for the process that is already gone
            XCTAssertEqual(m.names, ["A", "C"], "a stale .\(label) after .terminated brought the dead app back")
            XCTAssertEqual(m.snapshot.generation, g, "README: stale events change nothing (.\(label))")
            XCTAssertFalse(m.snapshot.isRunning(bundleID: "com.example.b"), ".\(label)")
        }
    }

    // MARK: 3. The default Configuration does not know the launcher

    /// Brief: "quit-all excludes the launcher itself". README: single-app actions accept
    /// any app "but never the launcher". Both only hold if the adapter remembers to pass
    /// `launcherPID`; `Configuration()` defaults it to nil although the model always runs
    /// inside the launcher process and could default to its own pid. With the default the
    /// launcher is listed, is a quit-all target, can be force quit, and (once it has been
    /// activated, e.g. its Settings window) becomes the app quit-all KEEPS while the app
    /// the user was working in is quit.
    func testDefaultConfigurationDoesNotProtectTheLauncherItself() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let me = RunningApp(pid: ownPID, bundleID: "dev.monocle.app", name: "Monocle",
                            activationPolicy: .regular, launchDate: t0)
        let source = FakeSource([a, me, b])
        let m = RunningAppsModel(source: source, control: FakeControl()) // default configuration
        XCTAssertNil(m.snapshot.app(pid: ownPID), "the launcher is listed")
        XCTAssertFalse(m.prepare(.quitAllOthers).targets.contains { $0.pid == ownPID },
                       "quit-all would quit the launcher itself")
        XCTAssertEqual(m.prepare(.forceQuit, target: me).rejection, .targetIsLauncher)

        source.emit(.activated(me))
        let plan = m.prepare(.quitAllOthers)
        XCTAssertEqual(plan.kept?.name, "A", "after the launcher activates, quit-all keeps the launcher and quits A")
    }

    // MARK: 4. app(bundleID:) can hand back a background helper instead of the app

    /// Documented as "the instance a 'Quit' action on an installed-app result should hit".
    /// It returns the first process with that id in the all-policies order, so a
    /// background-only process sharing the id (or simply sitting ahead in MRU order, where
    /// every newly seen process is inserted at index 1) wins over the regular app. Quit
    /// then goes to the helper, the report says `.done`, and the app keeps running.
    func testAppByBundleIDPrefersTheRegularAppOverABackgroundProcessWithTheSameID() {
        let other = app(20, "Other", active: true, launched: 50)
        let real = app(21, "Editor", id: "com.example.editor", launched: 10)
        let (m, s, control) = makeModel([other, real])
        s.emit(.launched(app(22, "Editor Helper", id: "com.example.editor", policy: .prohibited, launched: 60)))
        XCTAssertEqual(m.snapshot.app(bundleID: "com.example.editor")?.pid, 21,
                       "a background-only process was returned as the instance to quit")
        if let target = m.snapshot.app(bundleID: "com.example.editor") {
            _ = m.execute(m.prepare(.quit, target: target))
        }
        XCTAssertEqual(control.calls, [.init(op: .terminate, pid: 21)])
    }

    // MARK: 5. Further cases around the same fixes

    /// A deactivation inside the window is activity too: the stale list's "A is active"
    /// must not be re-applied.
    func testDeactivationDuringResyncIsNotUndone() {
        let (m, source, _) = racingModel([a, b, c])
        let stale = a
        source.afterNextRead { s in s.emit(.deactivated(stale)) }
        m.resync()
        XCTAssertTrue(m.snapshot.all.filter(\.isActive).isEmpty)
        XCTAssertEqual(m.names, ["A", "B", "C"], "deactivation does not reorder")
    }

    /// The launcher coming forward inside the window clears the active flag; the stale
    /// list must not set it again.
    func testLauncherActivationDuringResyncIsKept() {
        let (m, source, _) = racingModel([a, b])
        source.afterNextRead { s in s.emit(.activated(launcher)) }
        m.resync()
        XCTAssertTrue(m.snapshot.all.filter(\.isActive).isEmpty)
        XCTAssertEqual(m.snapshot.mostRecent?.name, "A")
    }

    /// Only the apps events were about are protected: everything else in the same resync
    /// still follows the list (D appears, C vanishes, B's rename is picked up).
    func testResyncStillAppliesTheListToAppsNoEventTouched() {
        let (m, source, _) = racingModel([a, b, c])
        let d = app(13, "D", launched: 1), e = app(14, "E", launched: 2)
        var renamed = b; renamed.name = "B2"
        source.set([a, renamed, d])
        source.afterNextRead { s in s.emit(.launched(e)) }
        let g = m.snapshot.generation
        m.resync()
        XCTAssertEqual(m.names, ["A", "D", "E", "B2"])
        XCTAssertEqual(m.snapshot.generation, g + 2, "one change for the event, one for the reconcile")
        // The window is closed again: the next resync trusts the list fully.
        source.set([a, renamed, d])
        m.resync()
        XCTAssertEqual(m.names, ["A", "D", "B2"], "E is only kept while its event is newer than the list")
    }

    /// An event for a pid the model does not track (a terminate for a process it never
    /// saw) still protects that pid from the stale list.
    func testTerminateOfUntrackedAppDuringResyncKeepsItOut() {
        let (m, source, _) = racingModel([a])
        let ghost = b
        source.set([a, ghost]) // the list being read still has it
        source.afterNextRead { s in s.emit(.terminated(ghost)) }
        m.resync()
        XCTAssertEqual(m.names, ["A"])
    }

    func testResyncAfterStopLeavesNoWindowOpen() {
        let (m, source, _) = racingModel([a, b])
        m.stop()
        source.set([a])
        m.resync()
        XCTAssertEqual(m.names, ["A", "B"])
        XCTAssertEqual(m.state.withLock { $0.resyncsInFlight }, 0)
        XCTAssertTrue(m.state.withLock { $0.touchedDuringResync.isEmpty })
    }

    /// Stopping the model while a resync is reading: the read finishes, nothing is applied
    /// and the window is closed.
    func testStopDuringResyncAppliesNothing() {
        let (m, source, _) = racingModel([a, b])
        source.set([a])
        source.afterNextRead { _ in m.stop() }
        m.resync()
        XCTAssertEqual(m.names, ["A", "B"])
        XCTAssertEqual(m.state.withLock { $0.resyncsInFlight }, 0)
    }

    /// Resyncs on several threads while events arrive on others: no crash, the invariants
    /// hold, the window bookkeeping returns to zero, and a final quiet resync converges on
    /// the source's list.
    func testConcurrentResyncsAndEventsConverge() {
        let pool = (1...10).map { app(Int32(200 + $0), "P\($0)") }
        let (m, s, _) = makeModel(pool)
        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            for i in 0..<400 {
                let x = pool[(i &* 7 &+ worker) % pool.count]
                switch (i &+ worker) % 5 {
                case 0: m.resync()
                case 1: s.emit(.activated(x))
                case 2: s.emit(.terminated(x))
                case 3: s.emit(.launched(x))
                default: _ = m.snapshot.mostRecent
                }
            }
        }
        XCTAssertEqual(m.state.withLock { $0.resyncsInFlight }, 0)
        XCTAssertTrue(m.state.withLock { $0.touchedDuringResync.isEmpty })
        m.resync()
        let snap = m.snapshot
        XCTAssertEqual(Set(snap.all.map(\.pid)), Set(pool.map(\.pid)))
        XCTAssertEqual(snap.all.count, pool.count)
        XCTAssertLessThanOrEqual(snap.all.filter(\.isActive).count, 1)
    }

    // Tombstones

    func testLaunchClearsTheTombstoneAndRelaunchedAppIsTrackedAgain() {
        let (m, s, _) = makeModel([a, b])
        s.emit(.terminated(b))
        s.emit(.activated(b))
        XCTAssertEqual(m.names, ["A"])
        s.emit(.launched(b)) // same pid, same identity: a launch always wins
        XCTAssertEqual(m.names, ["A", "B"])
        s.emit(.activated(b))
        XCTAssertEqual(m.names, ["B", "A"])
    }

    func testTombstoneDoesNotBlockADifferentProcessOnTheSamePid() {
        let (m, s, _) = makeModel([a, b])
        s.emit(.terminated(b))
        // pid 11 reused by another app whose launch notification was missed.
        s.emit(.activated(app(11, "Other", id: "com.example.other", launched: 500)))
        XCTAssertEqual(m.names, ["Other", "A"])
    }

    func testResyncListingATombstonedProcessBringsItBack() {
        // Outside the race window the full list is the authority.
        let (m, s, _) = makeModel([a, b])
        s.emit(.terminated(b))
        m.resync()
        XCTAssertEqual(m.names, ["A", "B"])
        s.emit(.hidden(b))
        XCTAssertEqual(m.snapshot.app(pid: 11)?.isHidden, true, "the tombstone was cleared by the resync")
    }

    func testTombstoneListIsBounded() {
        let (m, s, _) = makeModel([a])
        for i in 0..<200 { s.emit(.terminated(app(Int32(1000 + i), "T\(i)"))) }
        XCTAssertEqual(m.state.withLock { $0.tombstones.count }, ModelState.tombstoneLimit)
        // The oldest fell off: a late event for it inserts it (documented limit).
        s.emit(.hidden(app(1000, "T0")))
        XCTAssertNotNil(m.snapshot.app(pid: 1000))
        // The newest is still blocked.
        s.emit(.hidden(app(1199, "T199")))
        XCTAssertNil(m.snapshot.app(pid: 1199))
    }

    func testTerminateWithMalformedPidIsIgnored() {
        let (m, s, _) = makeModel([a])
        let g = m.snapshot.generation
        s.emit(.terminated(RunningApp(pid: 0, name: "x")))
        s.emit(.terminated(RunningApp(pid: -4, name: "x")))
        XCTAssertEqual(m.snapshot.generation, g)
        XCTAssertTrue(m.state.withLock { $0.tombstones.isEmpty })
    }

    /// A stale event ignored because of a tombstone must not count as activity inside a
    /// resync window: the list's active flag is still applied.
    func testStaleEventInsideResyncWindowIsNotActivity() {
        let idleA = app(10, "A", launched: 9)
        let (m, source, _) = racingModel([idleA, b, c])
        source.emit(.terminated(c))
        let activeB = app(11, "B", active: true, launched: 8)
        let dead = c
        source.set([idleA, activeB])
        source.afterNextRead { s in s.emit(.activated(dead)) }
        m.resync()
        XCTAssertEqual(m.names, ["B", "A"])
        XCTAssertEqual(m.snapshot.all.filter(\.isActive).map(\.name), ["B"])
    }

    // Listing rules and the default target

    func testListablePathRules() {
        let ok = ["/Applications/Rectangle.app", "/Applications/Rectangle.app/", "/Applications/Utilities/X.APP",
                  "/Users/me/Applications/My Tool.app", "/System/Applications/Utilities/Thing.app",
                  "/Volumes/Disk.app.backup/Tool.app"]
        for p in ok { XCTAssertTrue(ModelState.isUserFacingBundle(path: p), p) }
        let no = ["", "/", ".app", "/.app/", "Relative/Tool.app", "/Applications/Tool", "/Applications/Tool.app.zip",
                  "/Applications/Host.app/Contents/Library/LoginItems/Helper.app",
                  "/Applications/Host.APP/Contents/MacOS/Helper.app",
                  "/Library/Frameworks/Thing.framework/Versions/A/Resources/Agent.app",
                  "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc",
                  "/Applications/Host.app/Contents/PlugIns/Ext.appex/Contents/MacOS/Inner.app",
                  "/Library/Things/Some.bundle/Contents/Agent.app", "/Library/Things/Some.plugin/Agent.app",
                  "/Library/X.xpc/Agent.app",
                  "/System/Library/CoreServices/loginwindow.app", "/System/Library/CoreServices/Dock.app",
                  "/System/Volumes/Preboot/Cryptexes/App/System/Library/CoreServices/Agent.app",
                  "/usr/libexec/Thing.app", "/Applications/caf\u{e9}/\u{1F600}"]
        for p in no { XCTAssertFalse(ModelState.isUserFacingBundle(path: p), p) }
    }

    func testAccessoryListingRulesAndConfigurableDenyList() {
        func accessory(_ pid: Int32, _ id: String, _ url: URL?) -> RunningApp {
            RunningApp(pid: pid, bundleID: id, name: id, bundleURL: url, activationPolicy: .accessory)
        }
        let menu = accessory(30, "com.x.menu", URL(fileURLWithPath: "/Applications/Menu.app"))
        let web = accessory(31, "com.x.web", URL(string: "https://example.com/Thing.app"))
        let renamedDock = accessory(32, "COM.APPLE.DOCK", URL(fileURLWithPath: "/Applications/Dock Copy.app"))
        let mine = accessory(33, "com.x.noisy", URL(fileURLWithPath: "/Applications/Noisy.app"))
        let source = FakeSource([a, menu, web, renamedDock, mine])
        let m = RunningAppsModel(source: source, control: FakeControl(), configuration: .init(launcherPID: 99))
        XCTAssertEqual(Set(m.snapshot.withAccessory.titles), ["A", "com.x.menu", "com.x.noisy"])
        XCTAssertEqual(m.snapshot.all.count, 5, "unlisted processes are still tracked")
        XCTAssertTrue(m.snapshot.isRunning(bundleID: "com.apple.dock"), "and still count for the running indicator")

        var config = RunningAppsModel.Configuration(launcherPID: 99)
        config.unlistedAccessoryBundleIDs.insert("com.x.NOISY")
        let m2 = RunningAppsModel(source: source, control: FakeControl(), configuration: config)
        XCTAssertEqual(Set(m2.snapshot.withAccessory.titles), ["A", "com.x.menu"])

        // An unlisted process can still be named explicitly; it is just never offered.
        XCTAssertEqual(m.prepare(.hide, target: renamedDock).targets.map(\.pid), [32])
    }

    /// An accessory app that merely sits at the front (it launched, or the front app quit)
    /// is not the default target; one the user actually activated is.
    func testNeverActivatedAccessoryAtTheFrontIsNotTheDefaultTarget() {
        let menu = app(30, "Menu", policy: .accessory, launched: 100)
        let (m, s, _) = makeModel([b, menu, c]) // nothing active: seed is Menu, B, C
        XCTAssertEqual(m.snapshot.withAccessory.titles, ["Menu", "B", "C"])
        XCTAssertEqual(m.snapshot.mostRecent?.name, "B")
        XCTAssertEqual(m.prepare(.quit).targets.map(\.name), ["B"])

        s.emit(.activated(menu))
        XCTAssertEqual(m.snapshot.mostRecent?.name, "Menu")
        s.emit(.activated(launcher)) // the panel opening does not change the target
        XCTAssertEqual(m.snapshot.mostRecent?.name, "Menu")
        s.emit(.activated(b))
        XCTAssertEqual(m.snapshot.mostRecent?.name, "B")
        s.emit(.terminated(b)) // Menu is next in MRU order and was used
        XCTAssertEqual(m.allNames, ["Menu", "C"])
        XCTAssertEqual(m.snapshot.mostRecent?.name, "C", "only the last activated accessory app counts")
    }

    /// "Was activated" belongs to the process, not the pid: an unused accessory app that
    /// inherits the pid of the last activated one does not inherit its standing.
    func testPidReuseDoesNotInheritTheActivatedStanding() {
        let menu = app(30, "Menu", policy: .accessory, launched: 100)
        let squatter = app(30, "Squatter", id: "com.example.squatter", policy: .accessory, launched: 900)
        // Reuse seen through an event.
        let (m, s, _) = makeModel([b, menu])
        s.emit(.activated(menu))
        XCTAssertEqual(m.snapshot.mostRecent?.name, "Menu")
        s.emit(.hidden(squatter)) // replaces Menu at pid 30, lands behind the front app
        s.emit(.terminated(b))
        XCTAssertEqual(m.allNames, ["Squatter"])
        XCTAssertNil(m.snapshot.mostRecent)
        // Reuse seen through a full list.
        let (m2, s2, _) = makeModel([b, menu])
        s2.emit(.activated(menu))
        s2.set([squatter, b])
        m2.resync()
        XCTAssertEqual(m2.snapshot.mostRecent?.name, "B")
        s2.emit(.terminated(b))
        XCTAssertNil(m2.snapshot.mostRecent)
    }

    func testNoDefaultTargetWhenOnlyUnusedAccessoryAppsRun() {
        let (m, _, control) = makeModel([app(30, "Menu", policy: .accessory)])
        XCTAssertNil(m.snapshot.mostRecent)
        XCTAssertEqual(m.perform(.quit) { _ in true }.status, .rejected(.noTarget))
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testAccessoryActiveInTheSeedListIsTheDefaultTarget() {
        let (m, _, _) = makeModel([b, app(30, "Menu", policy: .accessory, active: true)])
        XCTAssertEqual(m.snapshot.mostRecent?.name, "Menu")
    }

    func testAppByBundleIDRanksListedAccessoryAboveUnlistedAndBackground() {
        let id = "com.example.suite"
        let helper = RunningApp(pid: 40, bundleID: id, name: "Nested", bundleURL: URL(fileURLWithPath: "/Applications/S.app/Contents/Helpers/N.app"), activationPolicy: .accessory, launchDate: t0)
        let daemon = app(41, "Daemon", id: id, policy: .prohibited)
        let menu = app(42, "Menu", id: id, policy: .accessory)
        let (m, s, _) = makeModel([a, daemon, helper, menu])
        XCTAssertEqual(m.snapshot.app(bundleID: id)?.pid, 42)
        s.emit(.terminated(menu))
        XCTAssertEqual(m.snapshot.app(bundleID: id)?.pid, 40)
        s.emit(.terminated(helper))
        XCTAssertEqual(m.snapshot.app(bundleID: id)?.pid, 41)
        // Two regular instances: the most recently used one.
        let (m2, s2, _) = makeModel([a, app(50, "W1", id: id), app(51, "W2", id: id)])
        s2.emit(.activated(app(50, "W1", id: id)))
        XCTAssertEqual(m2.snapshot.app(bundleID: id)?.pid, 50)
    }

    // Change handler

    /// Replacing the change handler releases the old closure outside the lock. Here the old
    /// closure holds the last reference to an object whose deinit reads the model; with the
    /// closure released inside the (non-recursive) lock this test would trap.
    func testReplacingChangeHandlerMayRunADeinitThatReadsTheModel() {
        final class Probe: @unchecked Sendable {
            let model: RunningAppsModel
            let seen: FakeBox
            init(model: RunningAppsModel, seen: FakeBox) { self.model = model; self.seen = seen }
            deinit { seen.set(model.snapshot.all.count) }
        }
        let (m, _, _) = makeModel([a, b])
        let seen = FakeBox()
        var probe: Probe? = Probe(model: m, seen: seen)
        m.setChangeHandler { [probe] in _ = probe }
        probe = nil
        XCTAssertNil(seen.value)
        m.setChangeHandler(nil)
        XCTAssertEqual(seen.value, 2)
    }
}

final class FakeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Int?
    var value: Int? { lock.withLock { _value } }
    func set(_ v: Int) { lock.withLock { _value = v } }
}
