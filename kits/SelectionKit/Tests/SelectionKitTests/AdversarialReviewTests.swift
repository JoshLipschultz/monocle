import Foundation
import Testing
@testable import SelectionKit

// Adversarial review. Each test here demonstrated a defect in an earlier version of the
// sources and now guards its fix. Fakes only: no real reader is reachable. One test was
// changed (lateTimerMustNotTurnAQueuedTapIntoAHold); the comment on it says why.

@MainActor
@Suite struct AdversarialHoldDetectorTests {
    let clock = FakeClock(0)
    let scheduler: FakeScheduler
    let detector: HoldDetector
    let log = Log()

    @MainActor final class Log { var events: [HoldEvent] = [] }

    init() {
        scheduler = FakeScheduler(clock: clock)
        let log = self.log
        detector = HoldDetector(clock: clock, scheduler: scheduler) { log.events.append($0) }
    }

    private var holdCount: Int {
        log.events.filter { if case .holdBegan = $0 { return true } else { return false } }.count
    }

    /// Race between release and threshold. The main thread stalls: the threshold timer and
    /// a release that happened at 0.1 s are both ready at 0.5 s and the timer runs first.
    ///
    /// CHANGED from the review. The original drove this with `scheduler.advance(to: 0.5)`,
    /// which runs the timer with the clock set to its own due time (0.30) and drains any
    /// zero-delay re-post in the same call: to the detector that is an on-time timer, the
    /// same input as a genuine hold, so no detector can pass it. The stall is now modelled
    /// with `fireNextDue()` at a late clock (one queued item at a time), and the
    /// review's literal sequence is kept in the second test, which checks the backstop:
    /// the hold is retracted, its token revoked, and no selection is read.
    @Test func lateTimerMustNotTurnAQueuedTapIntoAHold() {
        detector.pressed(at: 0)
        clock.set(0.5)                       // stall: timer and release both queued
        scheduler.fireNextDue()              // the timer runs first, late
        detector.released(at: 0.1)           // the user actually tapped
        scheduler.advance(to: 1)
        #expect(holdCount == 0, "a 100 ms tap produced a hold: \(log.events)")
        #expect(log.events.count == 1)
        guard case .tap(let d) = log.events.first else { Issue.record("\(log.events)"); return }
        #expect(abs(d - 0.1) < 1e-9)
    }

    @Test func aTimerThatBeatsAQueuedReleaseIsRetractedAndReadsNothing() async {
        detector.pressed(at: 0)
        scheduler.advance(to: 0.5)          // the review's literal sequence
        detector.released(at: 0.1)
        guard case .holdBegan(let token) = log.events.first else { Issue.record("\(log.events)"); return }
        for case let .holdEnded(_, duration, end) in log.events where end == .released {
            #expect(duration >= detector.configuration.threshold, "released hold below threshold")
        }
        #expect(log.events.last == .holdEnded(token, duration: 0.1, end: .retracted))
        let source = FakeSource(.text("secret"))
        let c = SelectionCoordinator(finderReader: FakeSource(), textReader: source, clock: clock)
        let out = await c.readSelection(for: token, frontmost: textEditApp,
                                        settings: SelectionSettings(textFromOtherAppsEnabled: true))
        #expect(out.status == .tokenRejected)
        #expect(await source.callCount == 0)
    }

    /// With auto-repeating hot keys (which the detector claims to handle), reset() while
    /// the key is still physically held (README: panelDidClose, e.g. Escape during the
    /// hold) leaves the detector idle; the next repeat press starts a brand new press.
    /// Result: a second hold and a second selection read with no new deliberate press,
    /// or a spurious tap (launcher opens) when the key is released.
    @Test func resetWhileKeyHeldThenRepeatsMustNotStartANewHold() {
        detector.pressed(at: 0)
        scheduler.advance(to: 0.31)
        #expect(holdCount == 1)
        clock.set(0.5)
        detector.reset()                    // panel closed by Escape, key still down
        var t = 0.53
        while t < 1.2 {                     // repeat stream of the same physical press
            clock.set(t)
            detector.pressed(at: t)
            scheduler.advance(to: t)
            t += 0.033
        }
        #expect(holdCount == 1, "repeat after reset produced another hold: \(log.events)")
    }

    @Test func resetWhileKeyHeldThenReleaseMustNotBeATap() {
        detector.pressed(at: 0)
        scheduler.advance(to: 0.31)
        clock.set(0.5)
        detector.reset()
        clock.set(0.53); detector.pressed(at: 0.53)   // repeat of the held key
        clock.set(0.6)
        let e = detector.released(at: 0.6)            // the user lets go
        #expect(!e.contains { if case .tap = $0 { return true } else { return false } },
                "releasing the held key after reset reported a tap: \(e)")
    }
}

@Suite struct AdversarialCoordinatorTests {
    let clock = FakeClock(1_000)
    let on = SelectionSettings(textFromOtherAppsEnabled: true)

    func coordinator(text: any SelectionSource, configuration: SelectionConfiguration = SelectionConfiguration()) -> SelectionCoordinator {
        SelectionCoordinator(finderReader: FakeSource(), textReader: text, configuration: configuration, clock: clock)
    }

    /// Truncation runs on the raw string, after the blank check. Leading whitespace longer
    /// than maximumTextLength yields status .read with a blank item: the panel enters
    /// Instant Send with an empty header instead of opening the launcher.
    @Test func truncationMustNotYieldABlankReadItem() async {
        let text = String(repeating: " ", count: 10) + "hello world"
        let c = coordinator(text: FakeSource(.text(text)),
                            configuration: SelectionConfiguration(maximumTextLength: 5))
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on)
        #expect(!(out.status == .read && out.item.normalized == .none),
                "status .read with blank item \(out.item)")
        if out.status == .read { #expect(!out.displayTitle.isEmpty) }
    }

    /// The clamps live only in init; the fields are public var. maximumTextLength = 0 set
    /// afterwards gives .read with "" (truncated), i.e. Instant Send with nothing.
    @Test func clampsMustSurviveMutationAfterInit() async {
        var config = SelectionConfiguration()
        config.maximumTextLength = 0
        let c = coordinator(text: FakeSource(.text("hello")), configuration: config)
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on)
        #expect(out.item != .text(""), "read an empty string as a selection: \(out)")
    }

    /// Readers compute `maximumTextLength + 1` / `maximumFileCount + 1`
    /// (AccessibilityTextReader.readBlocking, FinderSelectionReader.parse). The public init
    /// accepts Int.max, so the request handed to a real reader would overflow-trap there.
    @Test func requestLimitsMustLeaveHeadroomForReaders() async {
        let source = FakeSource(.nothingSelected)
        let c = coordinator(text: source,
                            configuration: SelectionConfiguration(maximumTextLength: .max, maximumFileCount: .max))
        _ = await c.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on)
        guard let request = await source.requests.first else { Issue.record("reader not called"); return }
        #expect(!request.maximumTextLength.addingReportingOverflow(1).overflow, "AX reader would trap")
        #expect(!request.maximumFileCount.addingReportingOverflow(1).overflow, "Finder reader would trap")
    }

    /// "Each token works once" is per coordinator instance only: a token already consumed
    /// by one coordinator reads the selection again through a second one.
    @Test func aConsumedTokenMustNotWorkOnASecondCoordinator() async {
        let first = FakeSource(.text("secret"))
        let second = FakeSource(.text("secret"))
        let token = freshToken(clock: clock)
        _ = await coordinator(text: first).readSelection(for: token, frontmost: textEditApp, settings: on)
        let out = await coordinator(text: second).readSelection(for: token, frontmost: textEditApp, settings: on)
        #expect(out.status == .tokenRejected)
        #expect(await second.callCount == 0, "token reused across coordinators")
    }

    /// A hold that was reset (panel closed) still yields a token that reads the selection
    /// for up to tokenLifetime (5 s). Nothing ties the token to the hold still being live.
    @MainActor @Test func aTokenFromAResetHoldMustNotRead() async {
        let hclock = FakeClock(1_000)
        let scheduler = FakeScheduler(clock: hclock)
        var token: HoldToken?
        let detector = HoldDetector(clock: hclock, scheduler: scheduler) {
            if case .holdBegan(let t) = $0 { token = t }
        }
        detector.pressed(at: 1_000)
        scheduler.advance(to: 1_000.31)
        detector.reset()                          // panel closed, selection must not be read
        hclock.set(1_002)
        guard let token else { Issue.record("no hold"); return }
        let source = FakeSource(.text("secret"))
        let c = SelectionCoordinator(finderReader: FakeSource(), textReader: source, clock: hclock)
        _ = await c.readSelection(for: token, frontmost: textEditApp, settings: on)
        #expect(await source.callCount == 0, "read the selection after the hold was reset")
    }
}

@Suite struct AdversarialModelTests {
    /// "A short display title": text is cut to maximumLength, file names are not.
    @Test func fileTitleMustRespectMaximumLength() {
        let name = String(repeating: "a", count: 200) + ".pdf"
        let title = SelectedItem.files([URL(fileURLWithPath: "/tmp/" + name)]).displayTitle(maximumLength: 40)
        #expect(title.count <= 41, "file title is \(title.count) characters")
    }
}
