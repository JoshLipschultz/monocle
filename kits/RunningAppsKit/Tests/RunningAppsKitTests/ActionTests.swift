import XCTest
@testable import RunningAppsKit

final class ActionTests: XCTestCase {
    let a = app(10, "A", active: true, launched: 9)
    let b = app(11, "B", launched: 8)
    let c = app(12, "C", launched: 7)
    let menu = app(13, "Menu", policy: .accessory, launched: 6)
    let daemon = app(14, "Daemon", policy: .prohibited, launched: 5)

    func standard(excluded: Set<String> = []) -> (RunningAppsModel, FakeSource, FakeControl) {
        makeModel([a, b, c, menu, daemon, finder, launcher], excluded: excluded)
    }

    // MARK: Flags

    func testActionFlags() {
        XCTAssertEqual(RunningAppAction.allCases.filter(\.needsConfirmation), [.forceQuit, .quitAllOthers])
        XCTAssertEqual(RunningAppAction.allCases.filter(\.isBulk), [.hideOthers, .quitAllOthers])
        XCTAssertEqual(RunningAppAction.allCases.filter(\.isDestructive), [.quit, .forceQuit, .quitAllOthers])
    }

    // MARK: Single-app actions

    func testEachSingleActionCallsTheRightControlMethodWithTheLiveValue() {
        let table: [(RunningAppAction, FakeControl.Op)] = [
            (.switchTo, .activate), (.hide, .hide), (.unhide, .unhide), (.quit, .terminate),
        ]
        for (action, op) in table {
            let (m, _, control) = standard()
            let report = m.perform(action, target: b) { _ in XCTFail("must not ask"); return false }
            XCTAssertEqual(control.calls, [.init(op: op, pid: 11)], "\(action)")
            XCTAssertEqual(report.status, .executed)
            XCTAssertEqual(report.items.map(\.outcome), [.done])
            XCTAssertTrue(report.succeeded)
            XCTAssertEqual(control.receivedApps.first, m.snapshot.app(pid: 11))
        }
    }

    func testControlReceivesCurrentValueNotTheStaleOneHandedIn() {
        let (m, s, control) = standard()
        s.emit(.hidden(b))
        _ = m.execute(m.prepare(.switchTo, target: b)) // `b` still says isHidden == false
        XCTAssertEqual(control.receivedApps.first?.isHidden, true)
    }

    func testNilTargetMeansMostRecentlyUsedApp() {
        let (m, s, control) = standard()
        s.emit(.activated(c))
        _ = m.execute(m.prepare(.hide))
        XCTAssertEqual(control.calls, [.init(op: .hide, pid: 12)])
    }

    func testDefaultTargetIsNeverABackgroundProcess() {
        // Nothing is flagged active (the launcher itself is frontmost) and the newest
        // launch is a background helper.
        let helper = app(50, "Helper", policy: .prohibited, launched: 999)
        let (m, s, control) = makeModel([b, c, helper, finder, launcher])
        XCTAssertEqual(m.snapshot.all.first?.name, "Helper")
        XCTAssertEqual(m.snapshot.mostRecent?.name, "B")
        XCTAssertEqual(m.prepare(.quit).targets.map(\.name), ["B"])
        let plan = m.prepare(.quitAllOthers)
        XCTAssertEqual(plan.kept?.name, "B")
        XCTAssertEqual(plan.targets.map(\.name), ["C"])
        XCTAssertEqual(m.prepare(.hideOthers).kept?.name, "B")

        // The front app quits while a freshly launched helper sits right behind it.
        s.emit(.activated(c))
        s.emit(.launched(app(51, "Helper2", policy: .prohibited)))
        XCTAssertEqual(m.allNames.prefix(2), ["C", "Helper2"])
        s.emit(.terminated(c))
        XCTAssertEqual(m.snapshot.all.first?.name, "Helper2")
        XCTAssertEqual(m.snapshot.mostRecent?.name, "B")
        _ = m.execute(m.prepare(.hide))
        XCTAssertEqual(control.calls, [.init(op: .hide, pid: 11)])
    }

    func testNoDefaultTargetWhenOnlyBackgroundProcessesRun() {
        let (m, _, control) = makeModel([app(50, "Helper", policy: .prohibited)])
        XCTAssertNil(m.snapshot.mostRecent)
        for action in RunningAppAction.allCases {
            XCTAssertEqual(m.perform(action) { _ in true }.status, .rejected(.noTarget))
        }
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testDefaultTargetMayBeAnAccessoryApp() {
        let (m, s, _) = standard()
        s.emit(.activated(menu))
        XCTAssertEqual(m.snapshot.mostRecent?.name, "Menu")
        XCTAssertEqual(m.prepare(.quitAllOthers).kept?.name, "Menu")
    }

    func testAccessoryAndBackgroundAppsCanBeSingleTargets() {
        let (m, _, control) = standard()
        XCTAssertTrue(m.execute(m.prepare(.quit, target: menu)).succeeded)
        XCTAssertTrue(m.execute(m.prepare(.quit, target: daemon)).succeeded)
        XCTAssertEqual(control.calls.map(\.pid), [13, 14])
    }

    func testFinderCanBeQuitWhenNamedExplicitly() {
        let (m, _, control) = standard()
        XCTAssertTrue(m.execute(m.prepare(.quit, target: finder)).succeeded)
        XCTAssertEqual(control.calls, [.init(op: .terminate, pid: 1)])
    }

    func testForceQuitNeedsConfirmation() {
        let (m, _, control) = standard()
        let prepared = m.prepare(.forceQuit, target: b)
        XCTAssertTrue(prepared.requiresConfirmation)
        XCTAssertEqual(prepared.targets.map(\.pid), [11])

        XCTAssertEqual(m.execute(prepared).status, .declined)
        XCTAssertEqual(m.execute(prepared, confirmed: false).status, .declined)
        XCTAssertTrue(control.calls.isEmpty)

        var asked = 0
        let declined = m.perform(.forceQuit, target: b) { p in asked += 1; XCTAssertEqual(p.targets.count, 1); return false }
        XCTAssertEqual(declined.status, .declined)
        XCTAssertFalse(declined.succeeded)
        XCTAssertTrue(declined.items.isEmpty)
        XCTAssertTrue(control.calls.isEmpty)

        let done = m.perform(.forceQuit, target: b) { _ in asked += 1; return true }
        XCTAssertEqual(asked, 2)
        XCTAssertEqual(done.status, .executed)
        XCTAssertEqual(control.calls, [.init(op: .forceTerminate, pid: 11)])
    }

    func testRejections() {
        let (m, s, control) = standard()
        for action in RunningAppAction.allCases {
            XCTAssertEqual(m.prepare(action, target: launcher).rejection, .targetIsLauncher, "\(action)")
            XCTAssertEqual(m.prepare(action, target: app(98, "Other Monocle", id: "DEV.MONOCLE.APP")).rejection, .targetIsLauncher)
            XCTAssertEqual(m.prepare(action, target: app(500, "Ghost")).rejection, .targetNotRunning, "\(action)")
            // Same pid, different process (pid reuse).
            XCTAssertEqual(m.prepare(action, target: app(11, "B", launched: 12345)).rejection, .targetNotRunning)
            let p = m.prepare(action, target: app(500, "Ghost"))
            XCTAssertFalse(p.requiresConfirmation)
            XCTAssertTrue(p.targets.isEmpty)
            let report = m.perform(action, target: app(500, "Ghost")) { _ in XCTFail("must not ask"); return true }
            XCTAssertEqual(report.status, .rejected(.targetNotRunning))
            XCTAssertEqual(m.execute(p, confirmed: true).status, .rejected(.targetNotRunning))
        }
        s.emit(.terminated(b))
        XCTAssertEqual(m.prepare(.quit, target: b).rejection, .targetNotRunning)
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testNoTargetWhenNothingIsRunning() {
        let (m, _, control) = makeModel([launcher])
        for action in RunningAppAction.allCases {
            let report = m.perform(action) { _ in XCTFail("must not ask"); return true }
            XCTAssertEqual(report.status, .rejected(.noTarget))
        }
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testRefusedAndNotRunningResultsAreReported() {
        let (m, _, control) = standard()
        control.results = [11: .refused, 12: .notRunning]
        let r1 = m.execute(m.prepare(.quit, target: b))
        XCTAssertEqual(r1.items.map(\.outcome), [.failed])
        XCTAssertFalse(r1.succeeded)
        let r2 = m.execute(m.prepare(.quit, target: c))
        XCTAssertEqual(r2.items.map(\.outcome), [.gone])
        XCTAssertTrue(r2.succeeded)
    }

    func testTargetDisappearsBetweenPrepareAndExecute() {
        let (m, s, control) = standard()
        let prepared = m.prepare(.forceQuit, target: b)
        s.emit(.terminated(b))
        let report = m.execute(prepared, confirmed: true)
        XCTAssertEqual(report.status, .executed)
        XCTAssertEqual(report.items.map(\.outcome), [.gone])
        XCTAssertTrue(control.calls.isEmpty, "a vanished app is never passed to the control")
    }

    func testPidReusedBetweenPrepareAndExecuteIsNotTouched() {
        let (m, s, control) = standard()
        let prepared = m.prepare(.forceQuit, target: b)
        s.emit(.terminated(b))
        s.emit(.launched(app(11, "Innocent", id: "com.example.innocent", launched: 4242)))
        let report = m.execute(prepared, confirmed: true)
        XCTAssertEqual(report.items.map(\.outcome), [.gone])
        XCTAssertTrue(control.calls.isEmpty)
    }

    // MARK: Hide others

    func testHideOthersHidesRegularAppsExceptKeptWithoutAsking() {
        let (m, s, control) = standard()
        s.emit(.hidden(c))
        let prepared = m.prepare(.hideOthers)
        XCTAssertFalse(prepared.requiresConfirmation)
        XCTAssertEqual(prepared.kept?.pid, 10)
        XCTAssertEqual(prepared.targets.map(\.name), ["B", "Finder"], "C is already hidden; Finder is hidden like any app")
        XCTAssertTrue(prepared.spared.isEmpty)
        let report = m.execute(prepared)
        XCTAssertEqual(control.calls, [.init(op: .hide, pid: 11), .init(op: .hide, pid: 1)])
        XCTAssertTrue(report.succeeded)
    }

    func testHideOthersKeepingAnExplicitApp() {
        let (m, _, control) = standard()
        _ = m.execute(m.prepare(.hideOthers, target: c))
        XCTAssertEqual(Set(control.calls.map(\.pid)), [10, 11, 1])
        XCTAssertTrue(control.calls.allSatisfy { $0.op == .hide })
    }

    func testHideOthersIgnoresUserExclusionList() {
        let (m, _, _) = standard(excluded: ["com.example.b"])
        XCTAssertEqual(m.prepare(.hideOthers).targets.map(\.name), ["B", "C", "Finder"])
    }

    // MARK: Quit all others

    func testQuitAllOthersTargetsAndExclusions() {
        let (m, _, control) = standard(excluded: ["COM.Example.C"])
        let prepared = m.prepare(.quitAllOthers)
        XCTAssertTrue(prepared.requiresConfirmation)
        XCTAssertEqual(prepared.kept?.name, "A")
        XCTAssertEqual(prepared.targets.map(\.name), ["B"])
        XCTAssertEqual(prepared.spared.map(\.app.name), ["C", "Finder"])
        XCTAssertEqual(prepared.spared.map(\.reason), [.userExcluded, .protected])

        XCTAssertEqual(m.execute(prepared).status, .declined)
        XCTAssertTrue(control.calls.isEmpty, "declined: nothing called")

        let report = m.execute(prepared, confirmed: true)
        XCTAssertEqual(control.calls, [.init(op: .terminate, pid: 11)])
        XCTAssertEqual(report.items.map(\.app.pid), [11])
        let touched = Set(control.calls.map(\.pid))
        for spared: Int32 in [10, 12, 13, 14, 1, 99] { XCTAssertFalse(touched.contains(spared)) }
    }

    func testQuitAllOthersNeverTouchesAccessoryBackgroundLauncherOrFinder() {
        let (m, _, control) = standard()
        _ = m.perform(.quitAllOthers) { _ in true }
        XCTAssertEqual(control.calls, [.init(op: .terminate, pid: 11), .init(op: .terminate, pid: 12)])
    }

    func testQuitAllOthersDeclinedCallsNothing() {
        let (m, _, control) = standard()
        var shown: [String] = []
        let report = m.perform(.quitAllOthers) { p in shown = p.targets.map(\.name); return false }
        XCTAssertEqual(shown, ["B", "C"])
        XCTAssertEqual(report.status, .declined)
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testQuitAllOthersKeepingExplicitApp() {
        let (m, _, control) = standard()
        _ = m.perform(.quitAllOthers, target: b) { p in XCTAssertEqual(p.kept?.pid, 11); return true }
        XCTAssertEqual(Set(control.calls.map(\.pid)), [10, 12])
    }

    func testQuitAllOthersKeepingAnAccessoryApp() {
        let (m, _, control) = standard()
        _ = m.perform(.quitAllOthers, target: menu) { _ in true }
        XCTAssertEqual(Set(control.calls.map(\.pid)), [10, 11, 12])
    }

    func testQuitAllOthersWithStaleKeepTargetDoesNothing() {
        let (m, s, control) = standard()
        s.emit(.terminated(b))
        let report = m.perform(.quitAllOthers, target: b) { _ in XCTFail("must not ask"); return true }
        XCTAssertEqual(report.status, .rejected(.targetNotRunning), "never fall back to quitting everything")
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testQuitAllOthersIncludesRegularAppsWithoutBundleID() {
        let bare = RunningApp(pid: 30, name: "Bare", launchDate: t0)
        let (m, _, _) = makeModel([a, bare, finder])
        XCTAssertEqual(m.prepare(.quitAllOthers).targets.map(\.name), ["Bare"])
    }

    func testQuitAllOthersWithNothingToQuitDoesNotAsk() {
        let (m, _, control) = makeModel([a, finder, menu])
        let prepared = m.prepare(.quitAllOthers)
        XCTAssertFalse(prepared.requiresConfirmation)
        let report = m.perform(.quitAllOthers) { _ in XCTFail("must not ask"); return true }
        XCTAssertEqual(report.status, .executed)
        XCTAssertTrue(report.items.isEmpty)
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testFinderProtectionIsCaseInsensitiveAndConfigurable() {
        let source = FakeSource([a, app(2, "Finder", id: "COM.APPLE.FINDER"), b])
        let m = RunningAppsModel(source: source, control: FakeControl())
        XCTAssertEqual(m.prepare(.quitAllOthers).targets.map(\.name), ["B"])
        let m2 = RunningAppsModel(source: source, control: FakeControl(),
                                  configuration: .init(protectedBundleIDs: []))
        XCTAssertEqual(Set(m2.prepare(.quitAllOthers).targets.map(\.name)), ["B", "Finder"])
    }

    func testUserExclusionListCanChangeAtRuntime() {
        let (m, _, _) = standard()
        XCTAssertEqual(m.prepare(.quitAllOthers).targets.map(\.name), ["B", "C"])
        m.setUserExcludedBundleIDs(["com.example.b", "com.not.running", ""])
        XCTAssertEqual(m.configuration.userExcludedBundleIDs.count, 3)
        XCTAssertEqual(m.prepare(.quitAllOthers).targets.map(\.name), ["C"])
        m.setUserExcludedBundleIDs([])
        XCTAssertEqual(m.prepare(.quitAllOthers).targets.map(\.name), ["B", "C"])
    }

    func testAppsLaunchedAfterConfirmationAreNotQuit() {
        let (m, s, control) = standard()
        let prepared = m.prepare(.quitAllOthers)
        s.emit(.launched(app(40, "Late")))
        _ = m.execute(prepared, confirmed: true)
        XCTAssertEqual(control.calls.map(\.pid), [11, 12])
    }

    func testAppDisappearsMidBulkAction() {
        let (m, s, control) = standard()
        let cValue = c
        // While B is being quit, C exits on its own and the event arrives synchronously
        // (this also proves the model's lock is not held across control calls).
        control.onCall = { call in
            if call.pid == 11 { s.emit(.terminated(cValue)) }
        }
        let report = m.perform(.quitAllOthers) { _ in true }
        XCTAssertEqual(control.calls, [.init(op: .terminate, pid: 11)], "C was gone before its turn")
        XCTAssertEqual(report.items.map(\.app.pid), [11, 12])
        XCTAssertEqual(report.items.map(\.outcome), [.done, .gone])
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(m.names, ["A", "B", "Finder"], "B stays listed until its own terminate event")
    }

    func testMixedOutcomesInBulkAction() {
        let d = app(15, "D", launched: 4)
        let (m, _, control) = makeModel([a, b, c, d, finder])
        control.results = [11: .refused, 12: .notRunning]
        let report = m.perform(.quitAllOthers) { _ in true }
        XCTAssertEqual(report.items.map(\.outcome), [.failed, .gone, .done])
        XCTAssertEqual(control.calls.map(\.pid), [11, 12, 15], "a refusal does not stop the rest")
        XCTAssertFalse(report.succeeded)
    }

    func testModelIsNotUpdatedOptimistically() {
        let (m, _, _) = standard()
        _ = m.execute(m.prepare(.quit, target: b))
        _ = m.execute(m.prepare(.hide, target: c))
        XCTAssertNotNil(m.snapshot.app(pid: 11))
        XCTAssertEqual(m.snapshot.app(pid: 12)?.isHidden, false)
    }

    func testActionsStillWorkAfterStop() {
        let (m, _, control) = standard()
        m.stop()
        XCTAssertTrue(m.execute(m.prepare(.switchTo, target: b)).succeeded)
        XCTAssertEqual(control.calls, [.init(op: .activate, pid: 11)])
    }
}
