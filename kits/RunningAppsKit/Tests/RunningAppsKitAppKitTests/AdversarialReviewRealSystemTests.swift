import AppKit
import XCTest
import RunningAppsKit
@testable import RunningAppsKitAppKit

/// Regression tests from an adversarial review, real system, STRICTLY READ-ONLY. Only
/// `WorkspaceRunningAppsSource.runningApps()` and snapshot lookups are used. No control
/// method is ever invoked: the control below fails the test if it is reached.
final class AdversarialReviewRealSystemTests: XCTestCase {
    private struct NeverControl: AppControl {
        private func never() -> AppControlResult { XCTFail("control must not be called"); return .refused }
        func activate(_ app: RunningApp) -> AppControlResult { never() }
        func hide(_ app: RunningApp) -> AppControlResult { never() }
        func unhide(_ app: RunningApp) -> AppControlResult { never() }
        func terminate(_ app: RunningApp) -> AppControlResult { never() }
        func forceTerminate(_ app: RunningApp) -> AppControlResult { never() }
    }

    /// As reviewed, the accessory view applied no filter beyond the activation policy.
    /// The kit documented `withAccessory` as "Regular and accessory apps (menu-bar apps and
    /// the like)" and the README as "adds accessory (menu-bar) apps". Against the real
    /// source the accessory policy is mostly NOT menu-bar apps: it is loginwindow, Dock,
    /// SystemUIServer, WindowManager, Control Center, Notification Center, WebKit XPC
    /// services ("Safari Web Content"), login-item helpers nested inside other apps, and
    /// processes with no bundle at all. They all became switch / hide / quit / force-quit
    /// candidates and possible default targets. The model now lists only standalone,
    /// non-system ".app" accessory bundles. Verified here: the list contents (the survivors
    /// and the hidden ones are printed for a human to judge). NOT verified: whether macOS
    /// posts activation notifications for these agents.
    func testRealAccessoryViewIsMenuBarAppsNotSystemAgentsAndXPCServices() throws {
        let model = RunningAppsModel(source: WorkspaceRunningAppsSource(), control: NeverControl())
        XCTAssertEqual(model.configuration.launcherPID, ProcessInfo.processInfo.processIdentifier,
                       "the default configuration identifies the launcher as the current process")
        let snap = model.snapshot
        model.stop()
        let accessory = snap.withAccessory.apps.filter { $0.activationPolicy == .accessory }
        try XCTSkipIf(accessory.isEmpty, "no accessory processes listed (headless session)")

        let notAppBundles = accessory.filter { $0.bundleURL?.pathExtension != "app" }
        let nested = accessory.filter {
            guard let path = $0.bundleURL?.path else { return false }
            return path.contains(".app/") || path.contains(".framework/")
        }
        let systemAgents = accessory.filter { $0.bundleURL?.path.hasPrefix("/System/Library/") == true }
        print("[RunningAppsKit review] accessory processes in the real 'include accessory' view: \(accessory.count); " +
              "not an .app bundle: \(notAppBundles.count); nested inside another bundle or framework: \(nested.count); " +
              "under /System/Library: \(systemAgents.count)")

        // Hard assertions only on the cases no reading of "accessory apps" can include.
        // The /System/Library and nested-helper counts above are printed, not asserted:
        // which of those to hide is a policy choice for the fix.
        let hidden = snap.all.filter { app in
            app.activationPolicy == .accessory && !accessory.contains { $0.pid == app.pid }
        }
        print("[RunningAppsKit review] listed accessory apps: \(accessory.map(\.name).sorted())")
        print("[RunningAppsKit review] accessory processes tracked but not listed (\(hidden.count)): \(hidden.map(\.name).sorted())")
        XCTAssertTrue(nested.isEmpty)
        XCTAssertTrue(systemAgents.isEmpty)
        if let target = snap.mostRecent {
            XCTAssertTrue(snap.withAccessory.apps.contains { $0.pid == target.pid })
        }
        XCTAssertTrue(notAppBundles.isEmpty,
                      "\(notAppBundles.count) of \(accessory.count) 'accessory apps' are XPC services or bundle-less processes, e.g. \(notAppBundles.prefix(4).map(\.name))")
        XCTAssertFalse(snap.withAccessory.apps.contains { $0.bundleID?.lowercased() == "com.apple.loginwindow" },
                       "loginwindow is offered as an app to switch to, quit or force quit")
    }

    /// Measured, not asserted: the running-indicator lookup against the real snapshot's
    /// bundle ids (longer and more varied than the fake data's).
    func testBenchmarkIsRunningAgainstRealSnapshot() throws {
        let model = RunningAppsModel(source: WorkspaceRunningAppsSource(), control: NeverControl())
        let snap = model.snapshot
        model.stop()
        var ids = snap.all.compactMap(\.bundleID)
        try XCTSkipIf(ids.isEmpty, "no processes with a bundle id")
        ids += ids.map { $0.uppercased() + ".missing" } // half hits, half misses
        var hits = 0
        let n = 1_000_000
        let t = ContinuousClock().measure {
            for i in 0..<n where snap.isRunning(bundleID: ids[i % ids.count]) { hits &+= 1 }
        }
        #if DEBUG
        let config = "debug"
        #else
        let config = "release"
        #endif
        let ns = (Double(t.components.seconds) * 1e9 + Double(t.components.attoseconds) / 1e9) / Double(n)
        print(String(format: "[RunningAppsKitAppKit benchmark, %@ build, %d real ids] isRunning(bundleID:) %.1f ns / call",
                     config, ids.count / 2, ns))
        XCTAssertGreaterThan(hits, 0)
    }
}
