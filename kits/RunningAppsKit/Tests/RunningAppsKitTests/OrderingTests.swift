import XCTest
@testable import RunningAppsKit

final class OrderingTests: XCTestCase {
    func testSeedOrderIsActiveThenNewestLaunchFirst() {
        let (m, _, _) = makeModel([
            app(10, "Old", launched: 1), app(11, "Mid", active: true, launched: 2),
            app(12, "New", launched: 3), finder,
        ])
        XCTAssertEqual(m.names, ["Mid", "New", "Old", "Finder"])
        XCTAssertEqual(m.snapshot.mostRecent?.name, "Mid")
    }

    func testSeedWithNilLaunchDatesKeepsSourceOrderAndPutsThemLast() {
        var a = app(10, "A"); a.launchDate = nil
        var b = app(11, "B"); b.launchDate = nil
        let (m, _, _) = makeModel([a, b, app(12, "C", launched: 5)])
        XCTAssertEqual(m.names, ["C", "A", "B"])
    }

    func testEmptySource() {
        let (m, _, _) = makeModel([])
        XCTAssertTrue(m.snapshot.all.isEmpty)
        XCTAssertNil(m.snapshot.mostRecent)
        XCTAssertEqual(m.snapshot.generation, 0)
    }

    func testActivationMovesToFrontAndKeepsSingleActive() {
        let a = app(10, "A", active: true), b = app(11, "B"), c = app(12, "C")
        let (m, s, _) = makeModel([a, b, c])
        XCTAssertEqual(m.names, ["A", "C", "B"])
        s.emit(.activated(b))
        XCTAssertEqual(m.names, ["B", "A", "C"])
        s.emit(.activated(c))
        s.emit(.activated(b))
        s.emit(.activated(a))
        XCTAssertEqual(m.names, ["A", "B", "C"])
        XCTAssertEqual(m.snapshot.all.filter(\.isActive).map(\.name), ["A"])
    }

    func testActivationDoesNotNeedDeactivationEvents() {
        let a = app(10, "A", active: true), b = app(11, "B")
        let (m, s, _) = makeModel([a, b])
        s.emit(.activated(b)) // no .deactivated(a) was sent
        XCTAssertEqual(m.snapshot.all.map(\.isActive), [true, false])
    }

    func testRepeatedActivationIsIdempotent() {
        let a = app(10, "A", active: true), b = app(11, "B")
        let (m, s, _) = makeModel([a, b])
        let g = m.snapshot.generation
        s.emit(.activated(a))
        s.emit(.activated(a))
        XCTAssertEqual(m.snapshot.generation, g)
        XCTAssertEqual(m.names, ["A", "B"])
    }

    func testDeactivationClearsFlagWithoutReordering() {
        let a = app(10, "A", active: true), b = app(11, "B")
        let (m, s, _) = makeModel([a, b])
        s.emit(.deactivated(a))
        XCTAssertEqual(m.names, ["A", "B"])
        XCTAssertEqual(m.snapshot.all.filter(\.isActive).count, 0)
    }

    func testLaunchInsertsBehindMostRecentUntilActivated() {
        let a = app(10, "A", active: true), b = app(11, "B")
        let (m, s, _) = makeModel([a, b])
        let c = app(12, "C")
        s.emit(.launched(c))
        XCTAssertEqual(m.names, ["A", "C", "B"])
        s.emit(.activated(c))
        XCTAssertEqual(m.names, ["C", "A", "B"])
    }

    func testLaunchCarryingActiveFlagGoesToFront() {
        let (m, s, _) = makeModel([app(10, "A", active: true)])
        s.emit(.launched(app(12, "C", active: true)))
        XCTAssertEqual(m.names, ["C", "A"])
        XCTAssertEqual(m.snapshot.all.map(\.isActive), [true, false])
    }

    func testLaunchIntoEmptyModel() {
        let (m, s, _) = makeModel([])
        s.emit(.launched(app(12, "C")))
        XCTAssertEqual(m.names, ["C"])
    }

    func testDuplicateLaunchIsIgnored() {
        let a = app(10, "A", active: true), b = app(11, "B")
        let (m, s, _) = makeModel([a, b])
        let g = m.snapshot.generation
        s.emit(.launched(b))
        XCTAssertEqual(m.names, ["A", "B"])
        XCTAssertEqual(m.snapshot.generation, g)
    }

    func testTerminateRemovesAndUnknownTerminateIsHarmless() {
        let a = app(10, "A", active: true), b = app(11, "B"), c = app(12, "C")
        let (m, s, _) = makeModel([a, b, c])
        s.emit(.terminated(c))
        XCTAssertEqual(m.names, ["A", "B"])
        let g = m.snapshot.generation
        s.emit(.terminated(c))
        s.emit(.terminated(app(555, "Ghost")))
        XCTAssertEqual(m.names, ["A", "B"])
        XCTAssertEqual(m.snapshot.generation, g)
    }

    func testStaleTerminateForReusedPidIsIgnored() {
        let old = app(10, "Old", launched: 1)
        let reused = app(10, "Reused", launched: 50)
        let (m, s, _) = makeModel([reused])
        s.emit(.terminated(old))
        XCTAssertEqual(m.names, ["Reused"])
    }

    func testPidReuseOnLaunchReplacesOldProcess() {
        let a = app(10, "A", active: true), old = app(11, "Old", launched: 1)
        let (m, s, _) = makeModel([a, old])
        s.emit(.launched(app(11, "Reused", launched: 50)))
        XCTAssertEqual(m.names, ["A", "Reused"])
    }

    func testActivationOfUnknownAppInsertsItAtFront() {
        let (m, s, _) = makeModel([app(10, "A", active: true)])
        s.emit(.activated(app(77, "Surprise")))
        XCTAssertEqual(m.names, ["Surprise", "A"])
        XCTAssertEqual(m.snapshot.all.map(\.isActive), [true, false])
    }

    func testHideAndUnhideUpdateFlagOnly() {
        let a = app(10, "A", active: true), b = app(11, "B")
        let (m, s, _) = makeModel([a, b])
        s.emit(.hidden(b))
        XCTAssertEqual(m.snapshot.app(pid: 11)?.isHidden, true)
        XCTAssertEqual(m.names, ["A", "B"])
        s.emit(.unhidden(b))
        XCTAssertEqual(m.snapshot.app(pid: 11)?.isHidden, false)
        // A stale "active" claim inside a hide event must not steal the active flag.
        s.emit(.hidden(app(11, "B", active: true)))
        XCTAssertEqual(m.snapshot.all.filter(\.isActive).map(\.name), ["A"])
    }

    func testEventRefreshesMetadata() {
        let a = app(10, "A", active: true)
        let (m, s, _) = makeModel([a, app(11, "B", policy: .accessory)])
        XCTAssertEqual(m.names, ["A"])
        var renamed = app(11, "B Renamed", policy: .regular)
        renamed.bundleID = "com.example.b"
        s.emit(.deactivated(renamed))
        XCTAssertEqual(m.names, ["A", "B Renamed"])
    }

    func testLauncherIsNeverListedAndItsActivationDoesNotReorder() {
        let a = app(10, "A", active: true), b = app(11, "B")
        let (m, s, _) = makeModel([a, b, launcher])
        XCTAssertEqual(m.allNames, ["A", "B"])
        s.emit(.activated(launcher))
        XCTAssertEqual(m.allNames, ["A", "B"])
        XCTAssertEqual(m.snapshot.all.filter(\.isActive).count, 0)
        XCTAssertEqual(m.snapshot.mostRecent?.name, "A", "previous app stays the default target")
        // Same bundle id under another pid (second instance) is the launcher too.
        s.emit(.launched(app(98, "Monocle", id: "DEV.Monocle.App")))
        s.emit(.hidden(launcher))
        s.emit(.deactivated(launcher))
        XCTAssertEqual(m.allNames, ["A", "B"])
        XCTAssertFalse(m.snapshot.isRunning(bundleID: "dev.monocle.app"))
    }

    func testMalformedEntriesAreDroppedOrRepaired() {
        let (m, s, _) = makeModel([
            RunningApp(pid: -1, name: "Negative"), RunningApp(pid: 0, name: "Zero"),
            RunningApp(pid: 20, bundleID: "com.x.blank", name: "  ",
                       bundleURL: URL(fileURLWithPath: "/Applications/Nice Tool.app")),
            RunningApp(pid: 21, bundleID: "com.x.tool", name: ""),
            RunningApp(pid: 22, name: "\n"),
            RunningApp(pid: 23, name: "  Padded "),
            RunningApp(pid: 25, bundleID: "", name: "\t", bundleURL: URL(fileURLWithPath: "/")),
            app(24, "Dup"), app(24, "DupSecond"),
        ])
        let byPID = Dictionary(uniqueKeysWithValues: m.snapshot.all.map { ($0.pid, $0.name) })
        XCTAssertEqual(byPID, [20: "Nice Tool", 21: "com.x.tool", 22: "pid 22", 23: "Padded", 25: "pid 25", 24: "Dup"])
        let g = m.snapshot.generation
        s.emit(.launched(RunningApp(pid: -5, name: "Bad")))
        s.emit(.activated(RunningApp(pid: 0, name: "Bad")))
        s.emit(.hidden(RunningApp(pid: Int32.min, name: "Bad")))
        s.emit(.terminated(RunningApp(pid: -5, name: "Bad")))
        XCTAssertEqual(m.snapshot.generation, g)
        XCTAssertFalse(m.snapshot.isRunning(bundleID: ""))
    }

    func testChangeHandlerFiresOnlyOnRealChangesAndMayReenter() {
        let a = app(10, "A", active: true), b = app(11, "B")
        let (m, s, _) = makeModel([a, b])
        let seen = Box<[UInt64]>([])
        m.setChangeHandler { [unowned m] in seen.value.append(m.snapshot.generation) } // re-enters the lock
        s.emit(.activated(a)) // no change
        s.emit(.activated(b))
        s.emit(.terminated(a))
        XCTAssertEqual(seen.value.count, 2)
        XCTAssertEqual(seen.value, seen.value.sorted())
        m.setChangeHandler(nil)
        s.emit(.launched(a))
        XCTAssertEqual(seen.value.count, 2)
    }

    func testEventArrivingBeforeFirstSnapshotIsReconciledNotDuplicated() {
        let source = FakeSource([app(10, "A", active: true)])
        source.onObserve = {
            // An app launches after the model subscribed but before it read the list.
            $0.set([app(10, "A", active: true), app(11, "Early")])
            $0.emit(.launched(app(11, "Early")))
        }
        let m = RunningAppsModel(source: source, control: FakeControl())
        XCTAssertEqual(m.names, ["A", "Early"])
    }

    func testStopCancelsObservationAndIgnoresLaterEvents() {
        let a = app(10, "A", active: true), b = app(11, "B")
        let (m, s, _) = makeModel([a, b])
        XCTAssertEqual(s.observerCount, 1)
        m.stop()
        m.stop()
        XCTAssertEqual(s.observerCount, 0)
        XCTAssertEqual(s.cancelCount, 1)
        s.emit(.activated(b))
        m.resync()
        XCTAssertEqual(m.names, ["A", "B"])
    }

    func testDeinitCancelsObservation() {
        let source = FakeSource([app(10, "A")])
        do { _ = RunningAppsModel(source: source, control: FakeControl()) }
        XCTAssertEqual(source.observerCount, 0)
    }

    func testResyncKeepsOrderDropsVanishedAddsNewAndFollowsActive() {
        let a = app(10, "A", active: true), b = app(11, "B"), c = app(12, "C"), d = app(13, "D")
        let (m, s, _) = makeModel([a, b, c, d])
        s.emit(.activated(b)); s.emit(.activated(c)) // C B A D
        XCTAssertEqual(m.names, ["C", "B", "A", "D"])
        // B quit silently, E and F appeared silently, D became active, A became accessory.
        var a2 = a; a2.activationPolicy = .accessory; a2.isActive = false
        s.set([a2, app(13, "D", active: true), c, app(20, "E", launched: 100), app(21, "F", launched: 200)])
        m.resync()
        XCTAssertEqual(m.allNames, ["D", "C", "F", "E", "A"])
        XCTAssertEqual(m.names, ["D", "C", "F", "E"])
        XCTAssertEqual(m.snapshot.all.filter(\.isActive).map(\.name), ["D"])
        let g = m.snapshot.generation
        m.resync()
        XCTAssertEqual(m.snapshot.generation, g, "resync with nothing new changes nothing")
    }

    func testResyncWithTwoAppsClaimingActiveKeepsOne() {
        let (m, _, _) = makeModel([app(10, "A", active: true), app(11, "B", active: true)])
        XCTAssertEqual(m.snapshot.all.filter(\.isActive).count, 1)
    }

    func testResyncDetectsPidReuse() {
        let a = app(10, "A", active: true), b = app(11, "B", launched: 1)
        let (m, s, _) = makeModel([a, b])
        s.set([a, app(11, "Other", id: "com.example.other", launched: 500)])
        m.resync()
        XCTAssertEqual(m.names, ["A", "Other"])
    }

    func testLongRandomEventSequenceKeepsInvariants() {
        var rng = SystemRandomNumberGenerator()
        let pool = (1...12).map { app(Int32(100 + $0), "App\($0)", policy: $0 % 4 == 0 ? .accessory : .regular) }
        let (m, s, _) = makeModel(Array(pool.prefix(6)))
        var expectedFront: Int32?
        // Processes reported terminated and not launched again: any other event for one
        // of them is a late notification and must change nothing.
        var dead: Set<Int32> = []
        for _ in 0..<3000 {
            let a = pool.randomElement(using: &rng)!
            switch Int.random(in: 0..<6, using: &rng) {
            case 0: s.emit(.launched(a)); dead.remove(a.pid)
            case 1: s.emit(.terminated(a)); dead.insert(a.pid); if expectedFront == a.pid { expectedFront = nil }
            case 2: s.emit(.activated(a)); if !dead.contains(a.pid) { expectedFront = a.pid }
            case 3: s.emit(.deactivated(a))
            case 4: s.emit(.hidden(a))
            default: s.emit(.unhidden(a))
            }
            let snap = m.snapshot
            XCTAssertEqual(Set(snap.all.map(\.pid)).count, snap.all.count, "no duplicate pids")
            XCTAssertTrue(dead.isDisjoint(with: snap.all.map(\.pid)), "a terminated process came back without a launch")
            if let target = snap.mostRecent {
                XCTAssertTrue(snap.withAccessory.apps.contains(target), "the default target is always a listed app")
            } else {
                XCTAssertTrue(snap.regular.apps.isEmpty, "there is a default target whenever a regular app runs")
            }
            let active = snap.all.enumerated().filter { $0.element.isActive }
            XCTAssertLessThanOrEqual(active.count, 1)
            if let first = active.first { XCTAssertEqual(first.offset, 0) }
            if let expectedFront, snap.app(pid: expectedFront) != nil, active.count == 1 {
                XCTAssertEqual(snap.all[0].pid, expectedFront)
            }
            XCTAssertEqual(snap.regular.apps.map(\.name), snap.regular.titles)
            XCTAssertEqual(snap.withAccessory.apps.map(\.name), snap.withAccessory.titles)
        }
    }

    func testConcurrentEventsAndReads() {
        let pool = (1...8).map { app(Int32(100 + $0), "App\($0)") }
        let (m, s, _) = makeModel(pool)
        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            for i in 0..<2000 {
                let a = pool[(worker + i) % pool.count]
                switch i % 4 {
                case 0: s.emit(.activated(a))
                case 1: _ = m.snapshot.regular.titles.count
                case 2: s.emit(.terminated(a))
                default: s.emit(.launched(a))
                }
            }
        }
        let snap = m.snapshot
        XCTAssertEqual(Set(snap.all.map(\.pid)).count, snap.all.count)
        XCTAssertLessThanOrEqual(snap.all.filter(\.isActive).count, 1)
    }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { _value = value }
    var value: T {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
