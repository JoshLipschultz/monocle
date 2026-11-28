import Foundation
import os

/// Proof that a hold gesture happened. Only ``HoldDetector`` can create one, and
/// ``SelectionCoordinator`` reads a selection only when given a live, unused, fresh token:
/// this is how "never read the selection without the hold gesture" is enforced in code.
///
/// Copies of a token share one lock-protected state, so:
/// - **single use is global:** once any coordinator has consumed a token, every copy is
///   refused by every coordinator;
/// - **revocation:** the detector revokes the token when its hold ends by ``HoldEnd/reset``,
///   ``HoldEnd/lostRelease`` or ``HoldEnd/retracted``. A revoked token reads nothing, and a
///   read already in progress has its answer dropped. A normal ``HoldEnd/released`` does
///   not revoke: the panel stays up after the key is let go.
///
/// Equality and hashing use `id`, `pressedAt` and `recognisedAt` only.
public struct HoldToken: Sendable, Hashable, CustomStringConvertible {
    /// Process-wide, strictly increasing.
    public let id: UInt64
    /// When the key went down (clock timebase).
    public let pressedAt: TimeInterval
    /// When the hold was recognised (clock timebase).
    public let recognisedAt: TimeInterval
    private let life: Life

    init(id: UInt64, pressedAt: TimeInterval, recognisedAt: TimeInterval) {
        self.id = id
        self.pressedAt = pressedAt
        self.recognisedAt = recognisedAt
        self.life = Life()
    }

    /// True once the detector revoked the token (hold reset, lost or retracted).
    public var isRevoked: Bool { life.state.withLock { $0.revoked } }
    /// True once a coordinator accepted the token.
    public var isConsumed: Bool { life.state.withLock { $0.consumed } }

    func revoke() { life.state.withLock { $0.revoked = true } }

    /// Atomically: not revoked and not consumed yet -> mark consumed, true.
    func consumeIfLive() -> Bool {
        life.state.withLock { s in
            guard !s.revoked, !s.consumed else { return false }
            s.consumed = true
            return true
        }
    }

    private final class Life: Sendable {
        let state = OSAllocatedUnfairLock<(revoked: Bool, consumed: Bool)>(initialState: (false, false))
    }

    private static let counter = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    static func nextID() -> UInt64 {
        counter.withLock { value in
            value &+= 1
            return value
        }
    }

    public static func == (a: HoldToken, b: HoldToken) -> Bool {
        a.id == b.id && a.pressedAt == b.pressedAt && a.recognisedAt == b.recognisedAt
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(pressedAt)
        hasher.combine(recognisedAt)
    }

    public var description: String { "HoldToken(\(id))" }
}

/// Why a hold ended.
public enum HoldEnd: Sendable, Equatable {
    /// The key was released.
    case released
    /// The host called ``HoldDetector/reset()`` (panel closed, app resigned, etc.).
    case reset
    /// A new press arrived long after the last one with no release in between, so the
    /// release was assumed lost. A new press starts right after this event.
    case lostRelease
    /// The release arrived stamped BEFORE the threshold, after the hold had already been
    /// reported: the main thread stalled, the threshold timer ran first, and the user had
    /// in fact tapped. The token is revoked (the coordinator reads nothing, or drops what
    /// it read). The host should undo the hold UI and treat the press as a tap.
    /// `duration` is the real (sub-threshold) press length.
    case retracted
}

/// What the detector reports. Exactly one of `.tap` or `.holdBegan` per press; a
/// `.holdBegan` is always followed, eventually, by one `.holdEnded` with the same token.
/// A `.holdEnded(_, _, .released)` always has `duration >= threshold`; a sub-threshold
/// release after `.holdBegan` ends with `.retracted` instead.
public enum HoldEvent: Sendable, Equatable {
    /// Released before the threshold. Reported inside the `released` call, with no delay.
    case tap(duration: TimeInterval)
    /// Still held at the threshold. Reported as soon as the threshold passes (timer), or
    /// inside `released` when the release is already past the threshold and the timer has
    /// not fired yet (a busy main thread).
    case holdBegan(HoldToken)
    /// Informational: the panel's lifetime does not depend on it.
    case holdEnded(HoldToken, duration: TimeInterval, end: HoldEnd)
}

/// Tunables. Out-of-range values are clamped, NaN falls back to the default.
public struct HoldConfiguration: Sendable, Equatable {
    public static let defaultThreshold: TimeInterval = 0.30
    public static let thresholdRange: ClosedRange<TimeInterval> = 0.05...5.0
    public static let defaultLostReleaseGap: TimeInterval = 2.5
    /// Timestamps more than this far behind the clock (or ahead of it) are distrusted and
    /// replaced by the clock's reading.
    public static let maximumTimestampSkew: TimeInterval = 1.0
    /// A timer that fires this much early still counts.
    public static let timerTolerance: TimeInterval = 0.000_5
    /// A threshold timer that runs more than this late (a stalled main thread) does not
    /// report the hold at once: it re-posts itself with zero delay first, so a release
    /// already queued has a chance to be seen. Best effort; ``HoldEnd/retracted`` is the
    /// guarantee.
    public static let lateTimerSlack: TimeInterval = 0.010

    /// Press-to-hold time. Default 0.30 s.
    public let threshold: TimeInterval
    /// While the key is (believed) down, a further press closer than this to the previous
    /// press event is key repeat and ignored. A press after a longer silence means the
    /// release was lost: the old press ends (`.lostRelease`) and the new one starts. The
    /// default 2.5 s is longer than the slowest "Delay until repeat" setting.
    public let lostReleaseGap: TimeInterval

    public init(threshold: TimeInterval = defaultThreshold, lostReleaseGap: TimeInterval = defaultLostReleaseGap) {
        let t = threshold.isNaN ? Self.defaultThreshold : threshold
        self.threshold = min(max(t, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
        let gap = lostReleaseGap.isNaN ? Self.defaultLostReleaseGap : lostReleaseGap
        // Never shorter than the threshold, or a slow repeat could restart a press that is
        // about to become a hold.
        self.lostReleaseGap = min(max(gap, self.threshold), 3_600)
    }
}

/// Tap-versus-hold for a global hotkey (Carbon `kEventHotKeyPressed` /
/// `kEventHotKeyReleased`).
///
/// Synchronous state machine on the main actor. `pressed` and `released` return the events
/// they produce and also pass each to `onEvent`, synchronously, before returning. The
/// timer's `.holdBegan` goes only to `onEvent`.
///
/// Rules:
/// - A tap is reported on release, in that call: the tap path adds nothing to show latency.
/// - A hold is reported once the threshold passes while the key is down, without waiting
///   for release. The timer is scheduled for `threshold - (now - pressTime)` (at least 0),
///   so delivery lag does not postpone it; when it fires the clock is re-checked. A press
///   delivered after the threshold still goes through a (zero-delay) timer, so a release
///   already queued behind it is seen first and the press stays a tap.
/// - Duration is `release - press`; exactly the threshold counts as a hold.
/// - A timer that runs late (stall) re-posts once with zero delay before reporting the hold;
///   if a release stamped before the threshold still arrives after `.holdBegan`, the hold
///   ends with ``HoldEnd/retracted`` and its token is revoked.
/// - Presses while down are key repeat (ignored, timer untouched) unless the silence since
///   the previous press exceeds `lostReleaseGap` (then: lost release, see ``HoldEnd``).
/// - After ``reset()`` with the key still down, repeat presses of that same physical press
///   are swallowed until a release, or until a press comes more than `lostReleaseGap`
///   after the previous one (then it is a new press).
/// - A release with no press, or a second release, is ignored.
/// - Each press has a generation; a timer left over from an earlier press does nothing.
@MainActor public final class HoldDetector {
    public let configuration: HoldConfiguration
    public var onEvent: (@MainActor (HoldEvent) -> Void)?

    private let clock: any HoldClock
    private let scheduler: any HoldScheduler

    private enum State {
        case idle
        case pressing(generation: UInt64, pressedAt: TimeInterval, lastPressEvent: TimeInterval, timer: any HoldScheduledTask)
        case holding(token: HoldToken, lastPressEvent: TimeInterval)
        /// After `reset()` while the key was down: repeats are swallowed until a release.
        case suppressed(lastPressEvent: TimeInterval)
    }

    private var state: State = .idle
    private var generation: UInt64 = 0

    public init(
        configuration: HoldConfiguration = HoldConfiguration(),
        clock: any HoldClock = SystemUptimeClock(),
        scheduler: any HoldScheduler = MainQueueHoldScheduler(),
        onEvent: (@MainActor (HoldEvent) -> Void)? = nil
    ) {
        self.configuration = configuration
        self.clock = clock
        self.scheduler = scheduler
        self.onEvent = onEvent
    }

    /// True between a recognised hold and its end.
    public var isHolding: Bool {
        if case .holding = state { return true }
        return false
    }

    /// True while the key is believed down (before or after the threshold, or after a
    /// `reset()` until the release).
    public var isKeyDown: Bool {
        if case .idle = state { return false }
        return true
    }

    /// True after a `reset()` with the key down, until its release: presses are repeat of
    /// the reset press and are swallowed.
    public var isSuppressed: Bool {
        if case .suppressed = state { return true }
        return false
    }

    /// Key down. `timestamp` is the event's time in the clock's timebase, or nil for "now".
    @discardableResult
    public func pressed(at timestamp: TimeInterval? = nil) -> [HoldEvent] {
        let now = clock.now
        let t = sanitizedTimestamp(timestamp, now: now)
        var events: [HoldEvent] = []

        switch state {
        case .idle:
            break
        case let .pressing(gen, pressedAt, last, timer):
            if t - last <= configuration.lostReleaseGap {
                state = .pressing(generation: gen, pressedAt: pressedAt, lastPressEvent: max(last, t), timer: timer)
                return []
            }
            // Lost release before the threshold was even reached (only possible when the
            // timer never fired): drop it silently, neither a tap nor a hold.
            timer.cancel()
            state = .idle
        case let .holding(token, last):
            if t - last <= configuration.lostReleaseGap {
                state = .holding(token: token, lastPressEvent: max(last, t))
                return []
            }
            state = .idle
            token.revoke()
            events.append(.holdEnded(token, duration: max(0, last - token.pressedAt), end: .lostRelease))
        case let .suppressed(last):
            if t - last <= configuration.lostReleaseGap {
                state = .suppressed(lastPressEvent: max(last, t))
                return []
            }
            // Silence longer than any repeat delay: the release was lost, this is new.
            state = .idle
        }

        events += startPress(at: t, now: now)
        deliver(events)
        return events
    }

    /// Key up. `timestamp` as for ``pressed(at:)``.
    @discardableResult
    public func released(at timestamp: TimeInterval? = nil) -> [HoldEvent] {
        let now = clock.now
        let events: [HoldEvent]
        switch state {
        case .idle:
            return []
        case .suppressed:
            // The end of the press that was reset: neither a tap nor a hold.
            state = .idle
            return []
        case let .pressing(_, pressedAt, _, timer):
            timer.cancel()
            state = .idle
            let r = releaseTime(timestamp, pressedAt: pressedAt, now: now)
            let duration = r - pressedAt
            if duration >= configuration.threshold {
                // The timer was late (busy main thread). The user did hold.
                let token = HoldToken(id: HoldToken.nextID(), pressedAt: pressedAt, recognisedAt: now)
                events = [.holdBegan(token), .holdEnded(token, duration: duration, end: .released)]
            } else {
                events = [.tap(duration: duration)]
            }
        case let .holding(token, _):
            state = .idle
            // Retraction trusts the stamp, so only a plausible one may retract: finite, not
            // before the press, within the skew window of now. Anything else (another
            // timebase, say) falls back to now, which is past the threshold: `.released`.
            let plausible = timestamp.map { r in
                r.isFinite && r >= token.pressedAt && abs(now - r) <= HoldConfiguration.maximumTimestampSkew
            } ?? false
            let r = plausible ? releaseTime(timestamp, pressedAt: token.pressedAt, now: now) : max(now, token.pressedAt)
            let duration = r - token.pressedAt
            if duration < configuration.threshold - HoldConfiguration.timerTolerance {
                // The timer beat a release that happened before the threshold (stall).
                token.revoke()
                events = [.holdEnded(token, duration: duration, end: .retracted)]
            } else {
                events = [.holdEnded(token, duration: duration, end: .released)]
            }
        }
        deliver(events)
        return events
    }

    /// Forget the current press. Ends a hold with `.reset` (and revokes its token); a
    /// press not yet past the threshold is dropped without a tap. Call when the panel
    /// closes or the hotkey is unregistered.
    ///
    /// The key may still be physically down (Escape during a hold), so the detector does
    /// not go idle: it swallows repeat presses until the release (which reports nothing)
    /// or until a press arrives more than `lostReleaseGap` after the previous one, which
    /// is a new press (this is also how a lost release is recovered). Use
    /// ``forgetKeyState()`` when the hotkey is unregistered and no release can come.
    @discardableResult
    public func reset() -> [HoldEvent] {
        let now = clock.now
        var events: [HoldEvent] = []
        switch state {
        case .idle, .suppressed:
            return []
        case let .pressing(_, _, last, timer):
            timer.cancel()
            state = .suppressed(lastPressEvent: last)
        case let .holding(token, last):
            token.revoke()
            state = .suppressed(lastPressEvent: last)
            events = [.holdEnded(token, duration: max(0, now - token.pressedAt), end: .reset)]
        }
        deliver(events)
        return events
    }

    /// Like ``reset()``, then also drops the "key is down" belief, so the next press
    /// starts at once. For when the hotkey is unregistered or re-registered.
    @discardableResult
    public func forgetKeyState() -> [HoldEvent] {
        let events = reset()
        state = .idle
        return events
    }

    // MARK: - Private

    private func startPress(at t: TimeInterval, now: TimeInterval) -> [HoldEvent] {
        generation &+= 1
        let gen = generation
        // Never decide inside `pressed`, even when the press arrives after the threshold:
        // if the main thread stalled, the release may already be queued behind it, and a
        // tap must not become a hold. A zero-delay timer runs after whatever is queued.
        let remaining = max(0, configuration.threshold - (now - t))
        // A late press already gets a zero-delay timer, so it counts as "hopped".
        let hopped = remaining == 0
        let timer = scheduler.schedule(after: remaining) { [weak self] in
            self?.timerFired(generation: gen, hopped: hopped)
        }
        state = .pressing(generation: gen, pressedAt: t, lastPressEvent: t, timer: timer)
        return []
    }

    private func timerFired(generation gen: UInt64, hopped: Bool) {
        guard case let .pressing(current, pressedAt, last, _) = state, current == gen else { return }
        let now = clock.now
        let remaining = configuration.threshold - (now - pressedAt)
        if remaining > HoldConfiguration.timerTolerance {
            // Fired early: wait out the rest.
            let timer = scheduler.schedule(after: remaining) { [weak self] in
                self?.timerFired(generation: gen, hopped: hopped)
            }
            state = .pressing(generation: gen, pressedAt: pressedAt, lastPressEvent: last, timer: timer)
            return
        }
        if !hopped, -remaining > HoldConfiguration.lateTimerSlack {
            // Late (stalled main thread): a release may be queued behind us. Let it run
            // first by re-posting once with zero delay.
            let timer = scheduler.schedule(after: 0) { [weak self] in
                self?.timerFired(generation: gen, hopped: true)
            }
            state = .pressing(generation: gen, pressedAt: pressedAt, lastPressEvent: last, timer: timer)
            return
        }
        let token = HoldToken(id: HoldToken.nextID(), pressedAt: pressedAt, recognisedAt: now)
        state = .holding(token: token, lastPressEvent: last)
        deliver([.holdBegan(token)])
    }

    private func sanitizedTimestamp(_ timestamp: TimeInterval?, now: TimeInterval) -> TimeInterval {
        guard let t = timestamp, t.isFinite else { return now }
        if t > now + HoldConfiguration.maximumTimestampSkew || now - t > HoldConfiguration.maximumTimestampSkew {
            return now
        }
        return min(t, now)
    }

    private func releaseTime(_ timestamp: TimeInterval?, pressedAt: TimeInterval, now: TimeInterval) -> TimeInterval {
        guard let r = timestamp, r.isFinite else { return max(now, pressedAt) }
        // Never before the press, never in the future.
        return max(pressedAt, min(r, max(now, pressedAt)))
    }

    private func deliver(_ events: [HoldEvent]) {
        guard let handler = onEvent else { return }
        for event in events { handler(event) }
    }
}
