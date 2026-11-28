import AppKit
import XCTest
import RunningAppsKit
@testable import RunningAppsKitAppKit

/// These tests only READ from the real system. Nothing is activated, hidden or quit:
/// the control is only ever asked about pids that cannot be acted on.
final class WorkspaceTests: XCTestCase {
    func testRealSourceListIsReadableAndWellFormed() {
        let apps = WorkspaceRunningAppsSource().runningApps()
        // Lenient: a headless CI session could in principle list nothing.
        for app in apps {
            XCTAssertNotEqual(app.pid, 0)
            if let id = app.bundleID { XCTAssertFalse(id.isEmpty) }
        }
        XCTAssertLessThanOrEqual(apps.filter(\.isActive).count, 1)
        print("[RunningAppsKitAppKit] real source listed \(apps.count) processes, " +
              "\(apps.filter { $0.activationPolicy == .regular }.count) regular")
    }

    func testModelSeedsFromRealSourceWithFakeControl() {
        let control = NeverControl()
        let model = RunningAppsModel(source: WorkspaceRunningAppsSource(), control: control)
        let snap = model.snapshot
        XCTAssertEqual(snap.regular.apps.count, snap.regular.titles.count)
        XCTAssertTrue(snap.regular.apps.allSatisfy { $0.activationPolicy == .regular })
        XCTAssertFalse(snap.regular.titles.contains { $0.trimmingCharacters(in: .whitespaces).isEmpty })
        XCTAssertEqual(Set(snap.all.map(\.pid)).count, snap.all.count)
        if let finder = snap.app(bundleID: "com.apple.finder") {
            XCTAssertTrue(snap.isRunning(bundleID: "COM.APPLE.FINDER"))
            // Planning is pure; it must spare Finder. Nothing is executed.
            let plan = model.prepare(.quitAllOthers)
            XCTAssertFalse(plan.targets.contains { $0.pid == finder.pid })
        }
        model.stop()
    }

    /// Measured, not asserted: what "call resync() when the panel opens" costs for real.
    func testBenchmarkRealSourceReadAndResync() {
        let source = WorkspaceRunningAppsSource()
        let model = RunningAppsModel(source: source, control: NeverControl())
        let clock = ContinuousClock()
        var count = 0
        let n = 50
        let tRead = clock.measure { for _ in 0..<n { count = source.runningApps().count } }
        let tResync = clock.measure { for _ in 0..<n { model.resync() } }
        func us(_ d: Duration) -> String {
            let total = Double(d.components.seconds) * 1e6 + Double(d.components.attoseconds) / 1e12
            return String(format: "%.0f us", total / Double(n))
        }
        #if DEBUG
        let config = "debug"
        #else
        let config = "release"
        #endif
        print("[RunningAppsKitAppKit benchmark, \(config) build, \(count) real processes] " +
              "runningApps() \(us(tRead)) / call, model.resync() \(us(tResync)) / call")
        model.stop()
    }

    func testObserveAndCancel() {
        let observation = WorkspaceRunningAppsSource().observe { _ in }
        observation.cancel()
        observation.cancel()
    }

    func testControlResolvesNothingForDeadOrMismatchedProcesses() throws {
        let control = WorkspaceAppControl()
        XCTAssertNil(control.resolve(RunningApp(pid: -1, name: "x")))
        XCTAssertNil(control.resolve(RunningApp(pid: 0, name: "x")))
        XCTAssertNil(control.resolve(RunningApp(pid: Int32.max - 7, name: "x")))
        XCTAssertNil(control.resolve(RunningApp(pid: ProcessInfo.processInfo.processIdentifier, name: "self")))
        // Read-only identity check against a real app: a wrong launch date must not resolve.
        // `resolve` only looks the process up; nothing is sent to it.
        let own = ProcessInfo.processInfo.processIdentifier
        let others = WorkspaceRunningAppsSource().runningApps().filter { $0.pid > 0 && $0.pid != own }
        let candidates = others.filter { $0.activationPolicy == .regular && $0.bundleID != nil }
        guard let real = candidates.first(where: { $0.launchDate != nil }) ?? candidates.first
        else { throw XCTSkip("no regular app with a bundle id other than the test process is running") }
        // The positive case: a live regular app must resolve, or the control could never act.
        let live = try XCTUnwrap(control.resolve(real), "a running regular app did not resolve")
        XCTAssertEqual(live.processIdentifier, real.pid)
        var wrongID = real
        wrongID.launchDate = nil
        wrongID.bundleID = "invalid.not.the.same.app"
        XCTAssertNil(control.resolve(wrongID), "same pid, different bundle id")
        if real.launchDate != nil {
            var stale = real
            stale.launchDate = Date(timeIntervalSince1970: 1)
            XCTAssertNil(control.resolve(stale), "same pid, different launch date")
        }
    }

    /// `resync()` may be called off the main thread; this reads the real list from a
    /// background queue (read-only) and checks it matches a main-thread read in shape.
    func testRealSourceCanBeReadFromABackgroundQueue() {
        let onMain = WorkspaceRunningAppsSource().runningApps()
        let done = expectation(description: "background read")
        let box = Box()
        DispatchQueue.global().async {
            box.set(WorkspaceRunningAppsSource().runningApps())
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        let offMain = box.value
        XCTAssertFalse(offMain.contains { $0.pid <= 0 })
        XCTAssertEqual(Set(offMain.map(\.pid)).count, offMain.count)
        // Processes come and go between the two reads; the lists should still mostly agree.
        let common = Set(onMain.map(\.pid)).intersection(offMain.map(\.pid))
        XCTAssertGreaterThanOrEqual(common.count * 2, onMain.count)
    }

    func testControlReportsNotRunningForAPidThatCannotExist() {
        let control = WorkspaceAppControl()
        let ghost = RunningApp(pid: Int32.max - 7, name: "ghost")
        XCTAssertEqual(control.activate(ghost), .notRunning)
        XCTAssertEqual(control.hide(ghost), .notRunning)
        XCTAssertEqual(control.unhide(ghost), .notRunning)
        XCTAssertEqual(control.terminate(ghost), .notRunning)
        XCTAssertEqual(control.forceTerminate(ghost), .notRunning)
    }
}

/// Fails the test if anything is ever sent.
private struct NeverControl: AppControl {
    private func never() -> AppControlResult { XCTFail("control must not be called"); return .refused }
    func activate(_ app: RunningApp) -> AppControlResult { never() }
    func hide(_ app: RunningApp) -> AppControlResult { never() }
    func unhide(_ app: RunningApp) -> AppControlResult { never() }
    func terminate(_ app: RunningApp) -> AppControlResult { never() }
    func forceTerminate(_ app: RunningApp) -> AppControlResult { never() }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [RunningApp] = []
    var value: [RunningApp] { lock.withLock { apps } }
    func set(_ v: [RunningApp]) { lock.withLock { apps = v } }
}
