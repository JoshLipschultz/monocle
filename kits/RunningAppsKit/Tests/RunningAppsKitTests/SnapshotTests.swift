import XCTest
@testable import RunningAppsKit

final class SnapshotTests: XCTestCase {
    func testDefaultViewIsRegularOnlyAndAccessoryIsOptIn() {
        let (m, _, _) = makeModel([
            app(10, "A", active: true, launched: 9),
            app(11, "Menu", policy: .accessory, launched: 8),
            app(12, "Daemon", policy: .prohibited, launched: 7),
            app(13, "B", launched: 6),
        ])
        let snap = m.snapshot
        XCTAssertEqual(snap.view().titles, ["A", "B"])
        XCTAssertEqual(snap.view(includeAccessory: false).apps.map(\.pid), [10, 13])
        XCTAssertEqual(snap.view(includeAccessory: true).titles, ["A", "Menu", "B"])
        XCTAssertEqual(snap.all.map(\.name), ["A", "Menu", "Daemon", "B"])
    }

    func testAccessoryActivationKeepsMRUAcrossViews() {
        let a = app(10, "A", active: true), menu = app(11, "Menu", policy: .accessory), b = app(12, "B")
        let (m, s, _) = makeModel([a, menu, b])
        s.emit(.activated(menu))
        XCTAssertEqual(m.snapshot.withAccessory.titles, ["Menu", "A", "B"])
        XCTAssertEqual(m.snapshot.regular.titles, ["A", "B"])
        XCTAssertEqual(m.snapshot.regular.apps.filter(\.isActive).count, 0)
    }

    func testRunningIndicatorByBundleID() {
        let (m, s, _) = makeModel([
            app(10, "Safari", id: "com.apple.Safari", active: true),
            app(11, "Menu", id: "com.x.menu", policy: .accessory),
            app(12, "Daemon", id: "com.x.daemon", policy: .prohibited),
            RunningApp(pid: 13, name: "NoID"),
        ])
        let snap = m.snapshot
        XCTAssertTrue(snap.isRunning(bundleID: "com.apple.Safari"))
        XCTAssertTrue(snap.isRunning(bundleID: "COM.APPLE.SAFARI"))
        XCTAssertTrue(snap.isRunning(bundleID: "com.x.menu"), "accessory apps count as running")
        XCTAssertTrue(snap.isRunning(bundleID: "com.x.daemon"))
        XCTAssertFalse(snap.isRunning(bundleID: "com.apple.Safar"))
        XCTAssertFalse(snap.isRunning(bundleID: "com.apple.Safari2"))
        XCTAssertFalse(snap.isRunning(bundleID: ""))
        XCTAssertFalse(snap.isRunning(bundleID: "cöm.apple.safari"))
        s.emit(.terminated(app(10, "Safari", id: "com.apple.Safari")))
        XCTAssertFalse(m.snapshot.isRunning(bundleID: "com.apple.Safari"))
        XCTAssertTrue(snap.isRunning(bundleID: "com.apple.Safari"), "old snapshot is immutable")
    }

    func testRunningIndicatorByPath() {
        let (m, _, _) = makeModel([app(10, "Safari"), RunningApp(pid: 11, name: "NoURL")])
        let snap = m.snapshot
        XCTAssertTrue(snap.isRunning(bundlePath: "/Applications/Safari.app"))
        XCTAssertTrue(snap.isRunning(bundlePath: "/Applications/Safari.app/"))
        XCTAssertFalse(snap.isRunning(bundlePath: "/Applications/safari.app"))
        XCTAssertFalse(snap.isRunning(bundlePath: "/Applications"))
        XCTAssertFalse(snap.isRunning(bundlePath: ""))
        XCTAssertFalse(snap.isRunning(bundlePath: "/"))
    }

    func testTwoInstancesOfOneBundle() {
        let one = app(10, "Preview", id: "com.apple.Preview", launched: 1)
        let two = app(11, "Preview", id: "com.apple.Preview", active: true, launched: 2)
        let (m, s, _) = makeModel([one, two])
        XCTAssertEqual(m.snapshot.app(bundleID: "com.apple.preview")?.pid, 11, "most recently used instance")
        s.emit(.terminated(two))
        XCTAssertTrue(m.snapshot.isRunning(bundleID: "com.apple.Preview"))
        XCTAssertEqual(m.snapshot.app(bundleID: "com.apple.Preview")?.pid, 10)
        s.emit(.terminated(one))
        XCTAssertFalse(m.snapshot.isRunning(bundleID: "com.apple.Preview"))
        XCTAssertNil(m.snapshot.app(bundleID: "com.apple.Preview"))
    }

    func testLookupByPid() {
        let (m, _, _) = makeModel([app(10, "A")])
        XCTAssertEqual(m.snapshot.app(pid: 10)?.name, "A")
        XCTAssertNil(m.snapshot.app(pid: 11))
        XCTAssertNil(m.snapshot.app(pid: 99))
    }

    func testFoldedIDHashingAndEquality() {
        XCTAssertEqual(FoldedID("com.Apple.Finder"), FoldedID("COM.apple.finder"))
        XCTAssertEqual(FoldedID("com.Apple.Finder").hashValue, FoldedID("COM.apple.finder").hashValue)
        XCTAssertNotEqual(FoldedID("a"), FoldedID("ab"))
        XCTAssertNotEqual(FoldedID("a-b"), FoldedID("a_b"))
        XCTAssertNotEqual(FoldedID("[x"), FoldedID("{x"), "only letters fold")
        XCTAssertEqual(FoldedID(""), FoldedID(""))
    }

    func testIsSameProcess() {
        let a = app(10, "A")
        XCTAssertTrue(a.isSameProcess(as: a))
        XCTAssertFalse(a.isSameProcess(as: app(11, "A", launched: 10)))
        XCTAssertFalse(a.isSameProcess(as: app(10, "A", launched: 999)))
        var noDate = a; noDate.launchDate = nil
        XCTAssertTrue(a.isSameProcess(as: noDate))
        var otherID = noDate; otherID.bundleID = "com.else"
        XCTAssertFalse(a.isSameProcess(as: otherID))
        otherID.bundleID = nil
        XCTAssertTrue(a.isSameProcess(as: otherID))
    }

    // MARK: Measured, not asserted

    func testBenchmarkPerKeystrokePaths() {
        var apps: [RunningApp] = []
        for i in 0..<60 {
            let policy: RunningApp.ActivationPolicy = i % 5 == 0 ? .accessory : .regular
            apps.append(app(Int32(1000 + i), "Application Number \(i)", id: "com.Example.app\(i)",
                            policy: policy, active: i == 1))
        }
        let (m, s, _) = makeModel(apps)
        let clock = ContinuousClock()
        var sink = 0

        let reads = 1_000_000
        let tRead = clock.measure {
            for _ in 0..<reads { sink &+= m.snapshot.regular.titles.count }
        }
        let snap = m.snapshot
        let ids = (0..<120).map { "com.example.APP\($0)" }
        let tID = clock.measure {
            for i in 0..<reads { if snap.isRunning(bundleID: ids[i % ids.count]) { sink &+= 1 } }
        }
        let paths = (0..<120).map { "/Applications/Application Number \($0).app" }
        let tPath = clock.measure {
            for i in 0..<reads { if snap.isRunning(bundlePath: paths[i % paths.count]) { sink &+= 1 } }
        }
        let events = 20_000
        let tEvent = clock.measure {
            for i in 0..<events { s.emit(.activated(apps[(i * 7) % apps.count])) }
        }
        let tResync = clock.measure { for _ in 0..<2_000 { m.resync() } }
        let tPrepare = clock.measure { for _ in 0..<20_000 { sink &+= m.prepare(.quitAllOthers).targets.count } }

        func ns(_ d: Duration, _ n: Int) -> String {
            let total = Double(d.components.seconds) * 1e9 + Double(d.components.attoseconds) / 1e9
            return String(format: "%.1f ns", total / Double(n))
        }
        #if DEBUG
        let config = "debug"
        #else
        let config = "release"
        #endif
        print("""
        [RunningAppsKit benchmark, 60 running apps, \(config) build]
          snapshot read                 \(ns(tRead, reads)) / call
          isRunning(bundleID:)          \(ns(tID, reads)) / call
          isRunning(bundlePath:)        \(ns(tPath, reads)) / call
          activation event (rebuild)    \(ns(tEvent, events)) / event
          resync (no change)            \(ns(tResync, 2_000)) / call
          prepare(.quitAllOthers)       \(ns(tPrepare, 20_000)) / call
        """)
        XCTAssertGreaterThan(sink, 0)
    }
}
