import XCTest
@testable import ClipboardKit

final class OutcomeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [CaptureOutcome] = []
    func append(_ o: CaptureOutcome) { lock.withLock { _all.append(o) } }
    var all: [CaptureOutcome] { lock.withLock { _all } }
}

final class AppBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _app: SourceApp?
    private var _calls = 0
    var app: SourceApp? {
        get { lock.withLock { _app } }
        set { lock.withLock { _app = newValue } }
    }
    var calls: Int { lock.withLock { _calls } }
    func get() -> SourceApp? { lock.withLock { _calls += 1; return _app } }
}

final class PollerTests: KitTestCase {
    let pb = FakePasteboard()
    let scheduler = ManualScheduler()
    let log = OutcomeLog()
    let front = AppBox()
    var history: ClipboardHistory!

    func makePoller(_ config: ClipboardPollerConfiguration = ClipboardPollerConfiguration(
        baseInterval: 0.5, maxInterval: 4, backoffMultiplier: 2, idleTicksBeforeBackoff: 2),
                    historyConfig: ClipboardConfiguration = ClipboardConfiguration()) -> ClipboardPoller {
        history = makeHistory(historyConfig)
        return ClipboardPoller(pasteboard: pb, history: history, scheduler: scheduler, configuration: config,
                               sourceApp: { [front] in front.get() }, onOutcome: { [log] in log.append($0) })
    }

    func testNothingHappensUntilStarted() {
        let p = makePoller()
        pb.copy(text: "before start")
        XCTAssertEqual(scheduler.scheduledDelays, [], "off by default: no timer")
        XCTAssertFalse(p.isRunning)
        XCTAssertFalse(p.isCapturing)
        XCTAssertNil(p.pollNow())
        XCTAssertEqual(history.items, [])
    }

    func testContentPresentBeforeStartIsNotRecorded() {
        let p = makePoller()
        pb.copy(text: "copied before enabling")
        p.start()
        XCTAssertTrue(p.isCapturing)
        XCTAssertEqual(scheduler.scheduledDelays, [0.5])
        scheduler.fire()
        XCTAssertEqual(history.items, [])
        XCTAssertEqual(pb.dataReads, [], "nothing was even read")
    }

    func testChangesAreCapturedWithSourceApp() {
        let p = makePoller()
        p.start()
        front.app = SourceApp(bundleID: "com.example.notes", name: "Notes")
        pb.copy(text: "first")
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), ["first"])
        XCTAssertEqual(history.items.first?.sourceApp?.name, "Notes")
        scheduler.fire()
        scheduler.fire()
        XCTAssertEqual(history.count, 1, "unchanged count is not re-captured")
        XCTAssertEqual(front.calls, 1, "source app asked only on a change")
        pb.copy(text: "second")
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), ["second", "first"])
        XCTAssertEqual(log.all.count, 2)
        _ = p
    }

    func testOnlyTheLatestOfSeveralChangesBetweenTicksIsSeen() {
        let p = makePoller()
        p.start()
        pb.copy(text: "one")
        pb.copy(text: "two")
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), ["two"])
        _ = p
    }

    func testSkipsAreReportedAndNotStored() {
        let p = makePoller(historyConfig: ClipboardConfiguration(excludedBundleIDs: ["com.vault"]))
        p.start()
        pb.copy(text: "pw", extra: [pb.marker(PasteboardType.concealed)])
        scheduler.fire()
        front.app = SourceApp(bundleID: "com.vault")
        pb.copy(text: "from vault")
        scheduler.fire()
        front.app = nil
        pb.set([])
        scheduler.fire()
        XCTAssertEqual(log.all, [.skipped(.concealed), .skipped(.excludedApp), .skipped(.empty)])
        XCTAssertEqual(history.items, [])
        // A skipped item is not retried on the next tick.
        scheduler.fire()
        XCTAssertEqual(log.all.count, 3)
        _ = p
    }

    func testBackOffWhenIdleAndResetOnChange() {
        let p = makePoller()
        p.start()
        for _ in 0..<8 { scheduler.fire() }
        // 2 idle ticks stay at base, then doubling up to the 4 s cap.
        XCTAssertEqual(scheduler.scheduledDelays, [0.5, 0.5, 0.5, 1, 2, 4, 4, 4, 4])
        XCTAssertEqual(p.currentInterval, 4)
        pb.copy(text: "activity")
        XCTAssertEqual(scheduler.fire(), 4)
        XCTAssertEqual(p.currentInterval, 0.5, "a change snaps back to the base interval")
        XCTAssertEqual(scheduler.scheduledDelays.last, 0.5)
        for _ in 0..<3 { scheduler.fire() }
        XCTAssertEqual(Array(scheduler.scheduledDelays.suffix(4)), [0.5, 0.5, 0.5, 1])
        XCTAssertEqual(scheduler.pending.count, 1, "exactly one timer is ever pending")
    }

    func testSkippedChangeAlsoResetsBackOff() {
        let p = makePoller()
        p.start()
        for _ in 0..<6 { scheduler.fire() }
        XCTAssertEqual(p.currentInterval, 4)
        pb.copy(text: "pw", extra: [pb.marker(PasteboardType.transient)])
        scheduler.fire()
        XCTAssertEqual(p.currentInterval, 0.5)
    }

    func testConfigurationIsSanitised() {
        let c = ClipboardPollerConfiguration(baseInterval: -1, maxInterval: 0, backoffMultiplier: 0.2, idleTicksBeforeBackoff: -4)
        XCTAssertEqual(c.baseInterval, 0.01)
        XCTAssertEqual(c.maxInterval, 0.01)
        XCTAssertEqual(c.backoffMultiplier, 1)
        XCTAssertEqual(c.idleTicksBeforeBackoff, 0)
        let p = makePoller(c)
        p.start()
        for _ in 0..<5 { scheduler.fire() }
        XCTAssertEqual(Set(scheduler.scheduledDelays), [0.01])
    }

    func testPauseAndResume() {
        let p = makePoller()
        p.start()
        pb.copy(text: "before pause")
        scheduler.fire()
        p.pause()
        XCTAssertTrue(p.isPaused)
        XCTAssertTrue(p.isRunning)
        XCTAssertFalse(p.isCapturing)
        XCTAssertEqual(scheduler.pending.count, 0, "no timer while paused")
        pb.copy(text: "copied while paused")
        XCTAssertNil(p.pollNow())
        XCTAssertNil(scheduler.fire())
        p.resume()
        XCTAssertFalse(p.isPaused)
        XCTAssertEqual(scheduler.pending.count, 1)
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), ["before pause"], "paused-time copy is never recorded")
        pb.copy(text: "after resume")
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), ["after resume", "before pause"])
        p.resume()   // resuming when not paused does nothing
        XCTAssertEqual(scheduler.pending.count, 1)
    }

    func testPauseBeforeStartIsHonoured() {
        let p = makePoller()
        p.pause()
        p.start()
        XCTAssertEqual(scheduler.pending.count, 0)
        pb.copy(text: "x")
        p.resume()
        scheduler.fire()
        XCTAssertEqual(history.items, [])
        pb.copy(text: "y")
        scheduler.fire()
        XCTAssertEqual(history.items.map(\.searchText), ["y"])
    }

    func testStopAndRestart() {
        let p = makePoller()
        p.start()
        p.start()   // idempotent
        XCTAssertEqual(scheduler.pending.count, 1)
        p.stop()
        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(scheduler.pending.count, 0)
        pb.copy(text: "while stopped")
        p.start()
        scheduler.fire()
        XCTAssertEqual(history.items, [], "re-baselined on restart")
        pb.copy(text: "after restart")
        scheduler.fire()
        XCTAssertEqual(history.count, 1)
    }

    func testCancelledTimerThatStillFiresIsIgnored() {
        let p = makePoller()
        p.start()
        let stale = scheduler.allTasksEver[0]
        p.pause()
        pb.copy(text: "x")
        p.resume()
        pb.copy(text: "y")
        p.pause()
        scheduler.fireIgnoringCancellation(stale)
        XCTAssertEqual(history.items, [])
        XCTAssertEqual(scheduler.pending.count, 0, "a stale fire does not reschedule")
        p.stop()
        scheduler.fireIgnoringCancellation(stale)
        XCTAssertEqual(history.items, [])
    }

    func testPollNowCapturesImmediatelyAndResetsInterval() {
        let p = makePoller()
        p.start()
        for _ in 0..<6 { scheduler.fire() }
        XCTAssertEqual(p.currentInterval, 4)
        XCTAssertNil(p.pollNow(), "nothing changed")
        XCTAssertEqual(p.currentInterval, 0.5)
        pb.copy(text: "now")
        XCTAssertEqual(p.pollNow()?.item?.searchText, "now")
        XCTAssertEqual(scheduler.pending.count, 1)
        scheduler.fire()
        XCTAssertEqual(history.count, 1, "the timer does not capture it a second time")
    }

    func testIgnoreCurrentContentsSkipsTheHostsOwnWrite() {
        let p = makePoller()
        p.start()
        front.app = SourceApp(bundleID: "com.example.notes")
        pb.copy(text: "original")
        scheduler.fire()
        let item = history.items[0]
        clock.advance(10)
        front.app = SourceApp(bundleID: "com.monocle.launcher")
        // The host restores the item, then tells the poller.
        pb.set(history.pasteboardRepresentations(for: item.id).map { ($0.type, $0.data) })
        p.ignoreCurrentContents()
        scheduler.fire()
        XCTAssertNil(p.pollNow())
        XCTAssertEqual(history.items, [item], "copy count, date and source app are unchanged")
        XCTAssertEqual(pb.dataReads, [])
        // Later copies are still seen.
        pb.copy(text: "next")
        scheduler.fire()
        XCTAssertEqual(history.count, 2)
    }

    func testAgeRetentionFiresFromTicksWithoutNewCopies() {
        let p = makePoller(historyConfig: ClipboardConfiguration(maxAge: 60))
        p.start()
        pb.copy(text: "short lived")
        scheduler.fire()
        XCTAssertEqual(history.count, 1)
        clock.advance(61)
        scheduler.fire()
        XCTAssertEqual(history.items, [])
        XCTAssertEqual(makeHistory(ClipboardConfiguration(maxAge: 60)).items, [])
    }

    func testPollerDoesNotKeepItselfAlive() {
        var p: ClipboardPoller? = makePoller()
        weak let weakP = p
        p?.start()
        p = nil
        XCTAssertNil(weakP)
        XCTAssertEqual(scheduler.pending.count, 0, "deinit cancels the timer")
        scheduler.fire()
    }

    func testDispatchSchedulerFiresAndCancels() {
        let queue = DispatchQueue(label: "ClipboardKitTests.scheduler")
        let s = DispatchClipboardScheduler(queue: queue)
        let fired = expectation(description: "fired")
        let notFired = OutcomeLog()
        _ = s.schedule(after: 0.01) { fired.fulfill() }
        let cancelled = s.schedule(after: 0.01) { notFired.append(.skipped(.empty)) }
        cancelled.cancel()
        wait(for: [fired], timeout: 5)
        queue.sync {}
        Thread.sleep(forTimeInterval: 0.05)
        queue.sync {}
        XCTAssertEqual(notFired.all, [])
    }

    func testRealSchedulerEndToEnd() {
        history = makeHistory()
        let queue = DispatchQueue(label: "ClipboardKitTests.e2e")
        let captured = expectation(description: "captured")
        let p = ClipboardPoller(pasteboard: pb, history: history, scheduler: DispatchClipboardScheduler(queue: queue),
                                configuration: ClipboardPollerConfiguration(baseInterval: 0.01, maxInterval: 0.02),
                                onOutcome: { _ in captured.fulfill() })
        p.start()
        pb.copy(text: "end to end")
        wait(for: [captured], timeout: 5)
        p.stop()
        queue.sync {}
        XCTAssertEqual(history.items.map(\.searchText), ["end to end"])
    }
}
