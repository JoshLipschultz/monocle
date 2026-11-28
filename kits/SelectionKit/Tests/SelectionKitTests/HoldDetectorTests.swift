import Foundation
import Testing
@testable import SelectionKit

@MainActor
@Suite struct HoldDetectorTests {
    let clock: FakeClock
    let scheduler: FakeScheduler
    let detector: HoldDetector
    let log: EventLog

    @MainActor final class EventLog {
        var events: [HoldEvent] = []
    }

    init() {
        clock = FakeClock(0)
        scheduler = FakeScheduler(clock: clock)
        let log = EventLog()
        self.log = log
        detector = HoldDetector(clock: clock, scheduler: scheduler) { log.events.append($0) }
    }

    private func at(_ t: TimeInterval) -> TimeInterval { t }

    private func token(_ event: HoldEvent?) -> HoldToken? {
        switch event {
        case .holdBegan(let t)?: return t
        case .holdEnded(let t, _, _)?: return t
        default: return nil
        }
    }

    // MARK: Tap

    @Test func tapIsReportedInsideTheReleaseCall() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.1))
        let events = detector.released(at: at(0.1))
        #expect(events.count == 1)
        guard case .tap(let d) = events.first else { Issue.record("expected tap, got \(events)"); return }
        #expect(abs(d - 0.1) < 1e-9)
        #expect(log.events == events, "handler got it synchronously")
        #expect(scheduler.pendingCount == 0, "timer cancelled")
        scheduler.advance(to: at(10))
        #expect(log.events.count == 1, "nothing after the tap")
    }

    @Test func veryShortTapAndZeroLengthTap() {
        detector.pressed(at: at(0))
        #expect(detector.released(at: at(0)) == [.tap(duration: 0)])
        detector.pressed(at: at(1))
        let e = detector.released(at: at(1.001))
        guard case .tap = e.first else { Issue.record("\(e)"); return }
    }

    @Test func justBelowThresholdIsATap() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.2999))
        let e = detector.released(at: at(0.2999))
        guard case .tap = e.first else { Issue.record("\(e)"); return }
        #expect(e.count == 1)
    }

    // MARK: Hold

    @Test func holdIsReportedWhenTheThresholdPassesWhileHeld() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.29))
        #expect(log.events.isEmpty)
        #expect(!detector.isHolding)
        scheduler.advance(to: at(0.30))
        #expect(log.events.count == 1)
        guard case .holdBegan(let tok) = log.events.first else { Issue.record("\(log.events)"); return }
        #expect(tok.pressedAt == at(0))
        #expect(abs(tok.recognisedAt - at(0.30)) < 1e-9)
        #expect(detector.isHolding)

        scheduler.advance(to: at(1.0))
        let end = detector.released(at: at(1.0))
        #expect(end == [.holdEnded(tok, duration: 1.0, end: .released)])
        #expect(!detector.isHolding && !detector.isKeyDown)
    }

    @Test func timerIsScheduledForTheRemainingTimeNotTheFullThreshold() {
        clock.set(at(0.12))  // delivered 120 ms after the key went down
        detector.pressed(at: at(0))
        #expect(scheduler.requestedDelays.count == 1)
        #expect(abs(scheduler.requestedDelays[0] - 0.18) < 1e-9)
        scheduler.advance(to: at(0.30))
        guard case .holdBegan = log.events.first else { Issue.record("\(log.events)"); return }
    }

    @Test func pressDeliveredAfterTheThresholdBecomesAHoldOnlyViaTheTimer() {
        clock.set(at(0.5))
        #expect(detector.pressed(at: at(0)).isEmpty, "never decided inside pressed")
        #expect(scheduler.requestedDelays == [0])
        scheduler.advance(to: at(0.5))
        guard case .holdBegan(let tok) = log.events.first else { Issue.record("\(log.events)"); return }
        #expect(tok.pressedAt == at(0))
        #expect(detector.isHolding)
    }

    @Test func lateDeliveredTapStaysATap() {
        // Main thread stalled: press (t=0) and release (t=0.1) both delivered at t=0.5.
        clock.set(at(0.5))
        #expect(detector.pressed(at: at(0)).isEmpty)
        let e = detector.released(at: at(0.1))
        guard case .tap(let d) = e.first else { Issue.record("\(e)"); return }
        #expect(abs(d - 0.1) < 1e-9)
        scheduler.advance(to: at(1))
        #expect(log.events.count == 1, "no hold, no read: \(log.events)")
    }

    @Test func releaseExactlyAtThresholdBeforeTimerFiredIsAHold() {
        detector.pressed(at: at(0))
        clock.set(at(0.30))  // timer due but not yet run (busy main thread)
        let e = detector.released(at: at(0.30))
        #expect(e.count == 2)
        guard case .holdBegan(let tok) = e.first else { Issue.record("\(e)"); return }
        #expect(e.last == .holdEnded(tok, duration: 0.30, end: .released))
        scheduler.advance(to: at(5))
        #expect(log.events == e, "the cancelled timer adds nothing")
    }

    @Test func releasePastThresholdWithLateTimerIsAHoldNotATap() {
        detector.pressed(at: at(0))
        clock.set(at(0.45))
        let e = detector.released(at: at(0.45))
        #expect(!e.contains { if case .tap = $0 { return true } else { return false } })
        guard case .holdBegan = e.first, case .holdEnded(_, let d, .released)? = e.last else { Issue.record("\(e)"); return }
        #expect(abs(d - 0.45) < 1e-9)
    }

    @Test func earlyTimerIsRescheduledForTheRest() {
        scheduler.nextFiresEarlyBy = 0.1
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.2))
        #expect(log.events.isEmpty, "fired at 0.2, too early")
        #expect(scheduler.requestedDelays.count == 2)
        #expect(abs(scheduler.requestedDelays[1] - 0.1) < 1e-9)
        scheduler.advance(to: at(0.30))
        guard case .holdBegan = log.events.first else { Issue.record("\(log.events)"); return }
    }

    @Test func timerWithinToleranceStillCounts() {
        scheduler.nextFiresEarlyBy = 0.0002
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.2998))
        guard case .holdBegan = log.events.first else { Issue.record("\(log.events)"); return }
    }

    // MARK: Repeat, stray events

    @Test func keyRepeatIsIgnoredAndDoesNotRestartTheTimer() {
        detector.pressed(at: at(0))
        for i in 1...5 {
            clock.set(at(Double(i) * 0.05))
            #expect(detector.pressed(at: at(Double(i) * 0.05)).isEmpty)
        }
        #expect(scheduler.requestedDelays.count == 1)
        scheduler.advance(to: at(0.30))
        #expect(log.events.count == 1)
        guard case .holdBegan(let tok) = log.events.first else { Issue.record("\(log.events)"); return }
        #expect(tok.pressedAt == at(0), "hold measured from the first press")
    }

    @Test func repeatDuringAHoldIsIgnored() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.30))
        for i in 1...20 {
            let t = at(0.30 + Double(i) * 0.033)
            clock.set(t)
            #expect(detector.pressed(at: t).isEmpty)
        }
        let e = detector.released(at: at(1.0))
        #expect(e.count == 1)
        #expect(log.events.count == 2)
    }

    @Test func releaseWithoutPressIsIgnored() {
        #expect(detector.released(at: at(0)).isEmpty)
        #expect(detector.released().isEmpty)
        #expect(log.events.isEmpty)
        #expect(!detector.isKeyDown)
    }

    @Test func secondReleaseIsIgnored() {
        detector.pressed(at: at(0))
        #expect(detector.released(at: at(0.1)).count == 1)
        #expect(detector.released(at: at(0.2)).isEmpty)
        detector.pressed(at: at(1))
        scheduler.advance(to: at(1.3))
        #expect(detector.released(at: at(1.5)).count == 1)
        #expect(detector.released(at: at(1.6)).isEmpty)
    }

    // MARK: Long holds, lost releases

    @Test func veryLongHoldWithRepeatReportsOneBeganAndOneEnded() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.30))
        var t = 0.35
        while t < 600 {
            clock.set(at(t))
            detector.pressed(at: at(t))
            t += 0.05
        }
        clock.set(at(600))
        let e = detector.released(at: at(600))
        #expect(log.events.count == 2)
        guard case .holdEnded(_, let d, .released)? = e.first else { Issue.record("\(e)"); return }
        #expect(abs(d - 600) < 1e-6)
    }

    @Test func veryLongHoldWithoutRepeatEndsOnRelease() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(3_600))
        #expect(detector.isHolding)
        let e = detector.released(at: at(3_600))
        guard case .holdEnded(_, let d, .released)? = e.first else { Issue.record("\(e)"); return }
        #expect(abs(d - 3_600) < 1e-6)
    }

    @Test func secondPressLongAfterAHoldMeansTheReleaseWasLost() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.30))
        guard case .holdBegan(let first) = log.events.first else { Issue.record("\(log.events)"); return }
        scheduler.advance(to: at(10))
        let e = detector.pressed(at: at(10))
        #expect(e == [.holdEnded(first, duration: 0, end: .lostRelease)])
        #expect(detector.isKeyDown && !detector.isHolding)
        // The new press is a normal press again.
        let tap = detector.released(at: at(10.1))
        guard case .tap = tap.first else { Issue.record("\(tap)"); return }
    }

    @Test func secondPressShortlyAfterHoldBeganIsRepeatNotLostRelease() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.30))
        scheduler.advance(to: at(2.0))
        #expect(detector.pressed(at: at(2.0)).isEmpty, "1.7 s after the last press is within the 2.5 s gap")
        #expect(detector.isHolding)
    }

    // Changed for the reset-suppression fix: a press 1.1 s after the original press, with
    // no release in between, cannot be told apart from key repeat of a key still held
    // after reset(). Recovery from a lost release now needs a press after lostReleaseGap.
    @Test func resetRecoversFromALostRelease() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.30))
        guard case .holdBegan(let tok) = log.events.first else { Issue.record("\(log.events)"); return }
        clock.set(at(1))
        #expect(detector.reset() == [.holdEnded(tok, duration: 1, end: .reset)])
        #expect(detector.isKeyDown && detector.isSuppressed, "the key may still be down")
        #expect(tok.isRevoked)
        clock.set(at(1.1))
        #expect(detector.pressed(at: at(1.1)).isEmpty, "within the gap: repeat, swallowed")
        clock.set(at(4))
        detector.pressed(at: at(4))   // 2.9 s of silence: a new press
        #expect(!detector.isSuppressed)
        let e = detector.released(at: at(4.1))
        guard case .tap = e.first else { Issue.record("\(e)"); return }
    }

    @Test func releaseAfterResetEndsSuppressionWithoutEvents() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.30))
        clock.set(at(0.4))
        detector.reset()
        clock.set(at(0.5))
        #expect(detector.released(at: at(0.5)).isEmpty, "no tap for the reset press")
        #expect(!detector.isKeyDown)
        clock.set(at(0.6))
        detector.pressed(at: at(0.6))
        let e = detector.released(at: at(0.7))
        guard case .tap = e.first else { Issue.record("next press is normal: \(e)"); return }
    }

    @Test func resetBeforeThresholdAlsoSuppressesRepeat() {
        detector.pressed(at: at(0))
        clock.set(at(0.1))
        #expect(detector.reset().isEmpty)
        var t = 0.13
        while t < 1.0 {
            clock.set(at(t)); detector.pressed(at: at(t)); scheduler.advance(to: at(t)); t += 0.033
        }
        #expect(detector.released(at: at(1.0)).isEmpty)
        #expect(log.events.isEmpty, "neither a hold nor a tap: \(log.events)")
    }

    @Test func forgetKeyStateGoesStraightToIdle() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.30))
        clock.set(at(0.5))
        let e = detector.forgetKeyState()
        guard case .holdEnded(let tok, _, .reset)? = e.first else { Issue.record("\(e)"); return }
        #expect(tok.isRevoked)
        #expect(!detector.isKeyDown)
        clock.set(at(0.6))
        detector.pressed(at: at(0.6))
        guard case .tap = detector.released(at: at(0.7)).first else { Issue.record("not a fresh press"); return }
    }

    // MARK: Late timer (stalled main thread)

    @Test func lateTimerHopsOnceSoAQueuedReleaseIsSeenFirst() {
        detector.pressed(at: at(0))
        clock.set(at(0.5))                    // stall: timer and release both queued
        #expect(scheduler.fireNextDue())      // the threshold timer runs first, late
        #expect(log.events.isEmpty, "late timer re-posts instead of reporting")
        let e = detector.released(at: at(0.1))
        guard case .tap(let d) = e.first else { Issue.record("\(e)"); return }
        #expect(abs(d - 0.1) < 1e-9)
        scheduler.advance(to: at(1))
        #expect(log.events.count == 1, "only the tap: \(log.events)")
    }

    @Test func lateTimerStillReportsTheHoldAfterItsHop() {
        detector.pressed(at: at(0))
        clock.set(at(0.5))
        #expect(scheduler.fireNextDue())
        #expect(scheduler.fireNextDue(), "the zero-delay hop")
        guard case .holdBegan = log.events.first else { Issue.record("\(log.events)"); return }
        #expect(!scheduler.fireNextDue(), "only one hop")
    }

    @Test func onTimeTimerDoesNotHop() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.305))
        #expect(scheduler.requestedDelays.count == 1)
        guard case .holdBegan = log.events.first else { Issue.record("\(log.events)"); return }
    }

    @Test func subThresholdReleaseAfterHoldBeganIsRetractedAndRevokes() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.5))        // the fake runs the timer at 0.30: on time
        guard case .holdBegan(let tok) = log.events.first else { Issue.record("\(log.events)"); return }
        let e = detector.released(at: at(0.1)) // ... but the release was stamped 0.1
        #expect(e == [.holdEnded(tok, duration: 0.1, end: .retracted)])
        #expect(tok.isRevoked)
        #expect(!detector.isKeyDown)
    }

    @Test(arguments: [3.0, 99.0, -5.0, Double.nan, -Double.infinity])
    func anImplausibleReleaseStampNeverRetractsAHold(stamp: Double) {
        clock.set(100)
        detector.pressed(at: 100)
        scheduler.advance(to: 100.30)
        guard case .holdBegan(let tok) = log.events.first else { Issue.record("\(log.events)"); return }
        clock.set(100.5)
        let e = detector.released(at: stamp)   // another timebase, or before the press
        guard case .holdEnded(_, let d, .released)? = e.first else { Issue.record("\(e)"); return }
        #expect(abs(d - 0.5) < 1e-9, "falls back to the clock")
        #expect(!tok.isRevoked)
    }

    @Test func normalReleaseDoesNotRevoke() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.30))
        guard case .holdBegan(let tok) = log.events.first else { Issue.record("\(log.events)"); return }
        clock.set(at(0.4))
        #expect(detector.released(at: at(0.4)) == [.holdEnded(tok, duration: 0.4, end: .released)])
        #expect(!tok.isRevoked, "the panel stays up after the release")
    }

    @Test func lostReleaseRevokesTheOldToken() {
        detector.pressed(at: at(0))
        scheduler.advance(to: at(0.30))
        guard case .holdBegan(let tok) = log.events.first else { Issue.record("\(log.events)"); return }
        scheduler.advance(to: at(10))
        detector.pressed(at: at(10))
        #expect(tok.isRevoked)
    }

    @Test func resetBeforeThresholdDropsThePressSilently() {
        detector.pressed(at: at(0))
        #expect(detector.reset().isEmpty)
        scheduler.advance(to: at(1))
        #expect(log.events.isEmpty)
        #expect(detector.released(at: at(1)).isEmpty)
        #expect(detector.reset().isEmpty, "reset when idle")
    }

    // MARK: Generations

    @Test func staleTimerFromAnEarlierPressCannotFireAHold() {
        scheduler.honoursCancel = false  // a timer that runs despite cancel()
        detector.pressed(at: at(0))
        clock.set(at(0.1))
        detector.released(at: at(0.1))
        clock.set(at(0.2))
        detector.pressed(at: at(0.2))
        scheduler.advance(to: at(0.35))  // press 1's timer fires here
        #expect(log.events.count == 1, "only the tap: \(log.events)")
        scheduler.advance(to: at(0.5))
        #expect(log.events.count == 2)
        guard case .holdBegan(let tok) = log.events.last else { Issue.record("\(log.events)"); return }
        #expect(tok.pressedAt == at(0.2))
    }

    @Test func tokensAreUniqueAndIncreasing() {
        var ids: [UInt64] = []
        for i in 0..<5 {
            let base = Double(i) * 10
            scheduler.advance(to: at(base))
            detector.pressed(at: at(base))
            scheduler.advance(to: at(base + 0.3))
            detector.released(at: at(base + 0.4))
        }
        for case .holdBegan(let t) in log.events { ids.append(t.id) }
        #expect(ids.count == 5)
        #expect(ids == ids.sorted() && Set(ids).count == 5)
    }

    // MARK: Timestamps and configuration

    @Test func releaseTimestampBeforePressGivesZeroDuration() {
        detector.pressed(at: at(0.5))
        #expect(detector.released(at: at(0.2)) == [.tap(duration: 0)])
    }

    @Test func futureOrBogusTimestampsFallBackToTheClock() {
        // forgetKeyState, not reset: after reset() a press at the same instant would be
        // swallowed as repeat of a key still held.
        clock.set(100)
        detector.pressed(at: 150)  // far in the future
        #expect(abs(scheduler.requestedDelays[0] - 0.30) < 1e-9)
        detector.forgetKeyState()
        detector.pressed(at: 3)  // far in the past, another timebase
        #expect(scheduler.requestedDelays.count == 2)
        guard scheduler.requestedDelays.count == 2 else { return }
        #expect(abs(scheduler.requestedDelays[1] - 0.30) < 1e-9)
        detector.forgetKeyState()
        detector.pressed(at: .nan)
        guard scheduler.requestedDelays.count == 3 else { Issue.record("press swallowed"); return }
        #expect(abs(scheduler.requestedDelays[2] - 0.30) < 1e-9)
        clock.set(100.25)
        let e = detector.released(at: .infinity)
        guard case .tap(let d) = e.first else { Issue.record("\(e)"); return }
        #expect(abs(d - 0.25) < 1e-9)
    }

    @Test func nilTimestampsUseTheClock() {
        detector.pressed()
        clock.set(at(0.2))
        let e = detector.released()
        guard case .tap(let d) = e.first else { Issue.record("\(e)"); return }
        #expect(abs(d - 0.2) < 1e-9)
    }

    @Test func releaseTimestampInTheFutureIsClampedToNow() {
        detector.pressed(at: at(0))
        clock.set(at(0.1))
        let e = detector.released(at: at(0.9))
        guard case .tap(let d) = e.first else { Issue.record("\(e)"); return }
        #expect(abs(d - 0.1) < 1e-9)
    }

    @Test(arguments: [
        (Double.nan, 0.30), (-1.0, 0.05), (0.0, 0.05), (0.01, 0.05), (0.5, 0.5), (99.0, 5.0), (Double.infinity, 5.0),
    ])
    func thresholdIsSanitised(input: Double, expected: Double) {
        #expect(HoldConfiguration(threshold: input).threshold == expected)
    }

    @Test func lostReleaseGapIsNeverShorterThanTheThreshold() {
        #expect(HoldConfiguration(threshold: 1, lostReleaseGap: 0.1).lostReleaseGap == 1)
        #expect(HoldConfiguration(lostReleaseGap: .nan).lostReleaseGap == 2.5)
        #expect(HoldConfiguration().threshold == 0.30)
    }

    @Test func customThreshold() {
        let d = HoldDetector(configuration: HoldConfiguration(threshold: 0.5), clock: clock, scheduler: scheduler)
        d.pressed(at: at(0))
        scheduler.advance(to: at(0.4))
        let e = d.released(at: at(0.4))
        guard case .tap = e.first else { Issue.record("\(e)"); return }
    }

    @Test func handlerMayResetFromInsideHoldBegan() {
        var seen: [HoldEvent] = []
        let d = HoldDetector(clock: clock, scheduler: scheduler)
        d.onEvent = { [weak d] event in
            seen.append(event)
            if case .holdBegan = event { d?.reset() }
        }
        d.pressed(at: at(0))
        scheduler.advance(to: at(0.3))
        #expect(seen.count == 2)
        guard case .holdEnded(_, _, .reset)? = seen.last else { Issue.record("\(seen)"); return }
        #expect(d.released(at: at(0.4)).isEmpty)
    }

    // MARK: Invariants under random input

    @Test func randomSequencesKeepTheInvariants() {
        var rng = SplitMix(seed: 42)
        var t = 0.0
        for _ in 0..<20_000 {
            t += Double(rng.next() % 400) / 1000  // 0-0.4 s
            scheduler.advance(to: at(t))
            switch rng.next() % 5 {
            case 0, 1: detector.pressed(at: at(t))
            case 2, 3: detector.released(at: at(t))
            default: if rng.next() % 10 == 0 { detector.reset() }
            }
        }
        detector.reset()
        // Every holdBegan is closed by exactly one holdEnded with its token before the
        // next press result; no tap while holding.
        var open: HoldToken?
        for event in log.events {
            switch event {
            case .tap:
                #expect(open == nil)
            case .holdBegan(let tok):
                #expect(open == nil)
                open = tok
            case .holdEnded(let tok, let d, let end):
                #expect(open == tok)
                #expect(d >= 0)
                if end == .released {
                    #expect(d >= detector.configuration.threshold - HoldConfiguration.timerTolerance,
                            "a released hold is never shorter than the threshold")
                }
                if end != .released { #expect(tok.isRevoked) }
                open = nil
            }
        }
        #expect(open == nil)
    }
}

/// Real dispatch scheduler: only Dispatch, nothing outside the process.
@MainActor
@Suite struct MainQueueHoldSchedulerTests {
    @Test func firesOnTheMainActorAndCancelWorks() async {
        let scheduler = MainQueueHoldScheduler()
        let fired = Flag()
        let cancelled = Flag()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let task = scheduler.schedule(after: 0.02) { cancelled.value = true }
            task.cancel()
            _ = scheduler.schedule(after: 0.01) {
                fired.value = true
            }
            _ = scheduler.schedule(after: 0.05) { c.resume() }
        }
        #expect(fired.value)
        #expect(!cancelled.value)
    }

    @MainActor final class Flag { var value = false }
}

struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
