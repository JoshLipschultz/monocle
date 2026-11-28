import Foundation
import Testing
@testable import SelectionKit

@Suite struct CoordinatorTests {
    let clock = FakeClock(1_000)
    let on = SelectionSettings(textFromOtherAppsEnabled: true)
    let off = SelectionSettings()

    func coordinator(
        finder: any SelectionSource = FakeSource(),
        text: any SelectionSource = FakeSource(),
        configuration: SelectionConfiguration = SelectionConfiguration(launcherBundleID: "dev.monocle.app"),
        sleeper: @escaping SelectionSleeper = taskSleeper
    ) -> SelectionCoordinator {
        SelectionCoordinator(finderReader: finder, textReader: text, configuration: configuration, clock: clock, sleeper: sleeper)
    }

    // MARK: Strategy

    @Test func finderUsesTheFinderReaderOnly() async {
        let finder = FakeSource(.files([URL(fileURLWithPath: "/tmp/Report.pdf")]))
        let text = FakeSource(.text("never"))
        let c = coordinator(finder: finder, text: text)
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        #expect(out.status == .read)
        #expect(out.item == .files([URL(fileURLWithPath: "/tmp/Report.pdf")]))
        #expect(out.source == finderApp)
        #expect(out.displayTitle == "Report.pdf")
        #expect(out.symbolName == "doc.richtext")
        #expect(await finder.callCount == 1)
        #expect(await text.callCount == 0)
    }

    @Test func finderIsMatchedCaseInsensitivelyAndWithTextReadingOff() async {
        let finder = FakeSource(.nothingSelected)
        let c = coordinator(finder: finder)
        let app = SourceApp(bundleID: "COM.Apple.Finder", name: "Finder", pid: 1)
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: app, settings: off)
        #expect(out.status == .nothingSelected)
        #expect(out.item == .none)
        #expect(await finder.callCount == 1)
    }

    @Test func otherAppWithTextReadingOffReadsNothing() async {
        let finder = FakeSource(), text = FakeSource(.text("secret"))
        let c = coordinator(finder: finder, text: text)
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: off)
        #expect(out.status == .skipped(.textReadingDisabled))
        #expect(out.item == .none)
        #expect(await text.callCount == 0)
        #expect(await finder.callCount == 0)
    }

    @Test func otherAppWithTextReadingOnUsesTheTextReader() async {
        let text = FakeSource(.text("Hello world"))
        let c = coordinator(text: text)
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on)
        #expect(out.status == .read)
        #expect(out.item == .text("Hello world"))
        #expect(out.symbolName == "text.quote")
        let req = await text.requests.first
        #expect(req?.app == textEditApp)
        #expect(req?.deadline == 0.25)
        #expect(req?.maximumTextLength == 2_000)
    }

    @Test func launcherExcludedAndMissingAppsReadNothing() async {
        let text = FakeSource(.text("x")), finder = FakeSource(.files([URL(fileURLWithPath: "/a")]))
        let c = coordinator(finder: finder, text: text)
        let launcher = SourceApp(bundleID: "DEV.monocle.APP", name: "Monocle", pid: 2)
        let onePassword = SourceApp(bundleID: "com.1password.1password", name: "1Password", pid: 3)
        #expect(await c.readSelection(for: freshToken(clock: clock), frontmost: launcher, settings: on).status == .skipped(.launcherIsFrontmost))
        #expect(await c.readSelection(for: freshToken(clock: clock), frontmost: onePassword, settings: on).status == .skipped(.excludedApp))
        #expect(await c.readSelection(for: freshToken(clock: clock), frontmost: nil, settings: on).status == .skipped(.noFrontmostApp))
        #expect(await text.callCount == 0)
        #expect(await finder.callCount == 0)
    }

    @Test func strategyIsPure() {
        let cfg = SelectionConfiguration(launcherBundleID: "dev.monocle.app")
        #expect(SelectionStrategy.choose(for: finderApp, settings: off, configuration: cfg) == .finder)
        #expect(SelectionStrategy.choose(for: textEditApp, settings: on, configuration: cfg) == .accessibilityText)
        #expect(SelectionStrategy.choose(for: textEditApp, settings: off, configuration: cfg) == .skip(.textReadingDisabled))
        let noID = SourceApp(bundleID: nil, name: "Odd", pid: 9)
        #expect(SelectionStrategy.choose(for: noID, settings: on, configuration: cfg) == .accessibilityText)
        #expect(SelectionStrategy.choose(for: noID, settings: off, configuration: cfg) == .skip(.textReadingDisabled))
        // Finder in the exclusion list still goes to Finder: the Finder rule comes first.
        let cfg2 = SelectionConfiguration(excludedBundleIDs: ["com.apple.finder"])
        #expect(SelectionStrategy.choose(for: finderApp, settings: on, configuration: cfg2) == .finder)
    }

    // MARK: Permissions and failures

    @Test func permissionNeededCarriesWhichPermission() async {
        let c = coordinator(finder: FakeSource(.permissionNeeded(.denied)), text: FakeSource(.permissionNeeded(.notGranted)))
        let f = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        #expect(f.status == .permissionNeeded(.finderAutomation, .denied))
        #expect(f.item == .none)
        let t = await c.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on)
        #expect(t.status == .permissionNeeded(.accessibility, .notGranted))
    }

    @Test func failuresGiveNone() async {
        let c = coordinator(finder: FakeSource(.failed(.appNotRunning)))
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        #expect(out.status == .failed(.appNotRunning))
        #expect(out.item == .none)
    }

    // MARK: Deadline

    @Test func hangingReaderTimesOutWithoutBeingAwaited() async {
        let hanging = HangingSource()
        let c = coordinator(finder: hanging, configuration: SelectionConfiguration(deadline: 0.05))
        let start = ContinuousClock.now
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        let elapsed = ContinuousClock.now - start
        #expect(out.status == .timedOut)
        #expect(out.item == .none)
        #expect(elapsed < .seconds(2), "returned in \(elapsed)")
        #expect(hanging.calls == 1)
        hanging.release()  // its late "late" text goes nowhere
    }

    @Test func defaultDeadlineIs250ms() async {
        #expect(SelectionConfiguration().deadline == 0.25)
        let hanging = HangingSource()
        let c = coordinator(finder: hanging)
        let start = ContinuousClock.now
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        let elapsed = ContinuousClock.now - start
        #expect(out.status == .timedOut)
        #expect(elapsed >= .milliseconds(240) && elapsed < .seconds(3), "\(elapsed)")
        hanging.release()
    }

    @Test func deterministicTimeoutWithAnInjectedSleeper() async {
        let hanging = HangingSource()
        let c = coordinator(finder: hanging, sleeper: { _ in })  // deadline passes at once
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        #expect(out.status == .timedOut)
        hanging.release()
    }

    @Test func fastReaderBeatsASleeperThatNeverWakes() async {
        let c = coordinator(finder: FakeSource(.files([URL(fileURLWithPath: "/x")])), sleeper: { _ in
            try await Task.sleep(nanoseconds: 60_000_000_000)
        })
        let start = ContinuousClock.now
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        #expect(out.status == .read)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func requestIsAbandonedOnceTheCoordinatorStopsWaiting() async {
        // After a timeout: queued reader work that starts later must see it.
        let recorder = RecordingHangingSource()
        let c = coordinator(finder: recorder, configuration: SelectionConfiguration(deadline: 0.05))
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        #expect(out.status == .timedOut)
        let seen = recorder.request
        #expect(seen?.isAbandoned == true)
        recorder.release()

        // After a normal answer too.
        let fast = FakeSource(.nothingSelected)
        let c2 = coordinator(finder: fast)
        _ = await c2.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        let req = await fast.requests.first
        #expect(req?.isAbandoned == true)
    }

    @Test func requestIsNotAbandonedWhileTheReaderIsStillAwaited() async {
        let probe = AbandonProbeSource()
        let c = coordinator(finder: probe)
        _ = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        #expect(probe.sawAbandonedDuringRead == false)
    }

    @Test func lateAnswerIsNotCachedOrReused() async {
        let hanging = HangingSource(result: .text("from the first hold"))
        let c = coordinator(text: hanging, configuration: SelectionConfiguration(deadline: 0.05))
        let first = await c.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on)
        #expect(first.status == .timedOut)
        hanging.release()
        try? await Task.sleep(nanoseconds: 50_000_000)
        // Second hold: the reader is asked again and answers again (released now).
        let second = await c.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on)
        #expect(hanging.calls == 2)
        #expect(second.item == .text("from the first hold"))
    }

    @Test func everyHoldReadsAgain() async {
        let finder = FakeSource(.files([URL(fileURLWithPath: "/a")]), .files([URL(fileURLWithPath: "/b")]), .nothingSelected)
        let c = coordinator(finder: finder)
        let a = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        let b = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        let n = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        #expect(a.item == .files([URL(fileURLWithPath: "/a")]))
        #expect(b.item == .files([URL(fileURLWithPath: "/b")]))
        #expect(n.item == .none, "an empty selection does not fall back to the previous one")
        #expect(await finder.callCount == 3)
    }

    @Test func cancellationReturnsPromptly() async {
        let hanging = HangingSource()
        let c = coordinator(finder: hanging, configuration: SelectionConfiguration(deadline: 5))
        let token = freshToken(clock: clock)
        let task = Task { await c.readSelection(for: token, frontmost: finderApp, settings: on) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        let start = ContinuousClock.now
        task.cancel()
        let out = await task.value
        #expect(out.status == .cancelled)
        #expect(ContinuousClock.now - start < .seconds(2))
        hanging.release()
    }

    @Test func alreadyCancelledTaskDoesNotRead() async {
        let finder = FakeSource(.files([URL(fileURLWithPath: "/a")]))
        let c = coordinator(finder: finder)
        let token = freshToken(clock: clock)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await c.readSelection(for: token, frontmost: finderApp, settings: on)
        }
        #expect(await task.value.status == .cancelled)
        #expect(await finder.callCount == 0)
    }

    // MARK: Tokens

    @Test func aTokenWorksOnce() async {
        let finder = FakeSource(.files([URL(fileURLWithPath: "/a")]))
        let c = coordinator(finder: finder)
        let token = freshToken(clock: clock)
        #expect(await c.readSelection(for: token, frontmost: finderApp, settings: on).status == .read)
        let again = await c.readSelection(for: token, frontmost: finderApp, settings: on)
        #expect(again.status == .tokenRejected)
        #expect(again.item == .none)
        #expect(await finder.callCount == 1)
    }

    @Test func anOlderTokenIsRejectedAfterANewerOne() async {
        let finder = FakeSource(.nothingSelected)
        let c = coordinator(finder: finder)
        let older = freshToken(clock: clock)
        let newer = freshToken(clock: clock)
        #expect(await c.readSelection(for: newer, frontmost: finderApp, settings: on).status == .nothingSelected)
        #expect(await c.readSelection(for: older, frontmost: finderApp, settings: on).status == .tokenRejected)
        #expect(await finder.callCount == 1)
    }

    @Test func anExpiredOrFutureTokenIsRejected() async {
        let finder = FakeSource(.nothingSelected)
        let c = coordinator(finder: finder)
        let old = freshToken(clock: clock)
        clock.set(clock.now + 6)
        #expect(await c.readSelection(for: old, frontmost: finderApp, settings: on).status == .tokenRejected)
        let future = HoldToken(id: HoldToken.nextID(), pressedAt: clock.now + 50, recognisedAt: clock.now + 50)
        #expect(await c.readSelection(for: future, frontmost: finderApp, settings: on).status == .tokenRejected)
        #expect(await finder.callCount == 0)
    }

    @Test @MainActor func tokenFromARealHoldIsAccepted() async {
        let scheduler = FakeScheduler(clock: clock)
        var began: HoldToken?
        let detector = HoldDetector(clock: clock, scheduler: scheduler) {
            if case .holdBegan(let t) = $0 { began = t }
        }
        detector.pressed()
        scheduler.advance(to: clock.now + 0.31)
        guard let hold = began else { Issue.record("no hold"); return }
        let c = coordinator(finder: FakeSource(.files([URL(fileURLWithPath: "/a")])))
        #expect(await c.readSelection(for: hold, frontmost: finderApp, settings: on).status == .read)
    }

    // MARK: Truncation and normalisation

    @Test func textIsTruncatedToTheMaximum() async {
        let long = String(repeating: "abcde ", count: 1_000)  // 6,000 characters
        let c = coordinator(text: FakeSource(.text(long)))
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on)
        guard case .text(let s) = out.item else { Issue.record("\(out)"); return }
        #expect(s.count == 2_000)
        #expect(out.wasTruncated)
    }

    @Test func truncationCountsCharactersNotUTF16() async {
        let family = "👨‍👩‍👧‍👦"  // one Character, 11 UTF-16 units
        let c = coordinator(
            text: FakeSource(.text(String(repeating: family, count: 10))),
            configuration: SelectionConfiguration(maximumTextLength: 3))
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on)
        #expect(out.item == .text(String(repeating: family, count: 3)))
        #expect(out.wasTruncated)
    }

    @Test func textAtExactlyTheMaximumIsNotMarkedTruncated() async {
        let c = coordinator(text: FakeSource(.text("12345")), configuration: SelectionConfiguration(maximumTextLength: 5))
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on)
        #expect(out.item == .text("12345"))
        #expect(!out.wasTruncated)
    }

    @Test func blankTextAndEmptyFilesAreNothing() async {
        let c = coordinator(finder: FakeSource(.files([])), text: FakeSource(.text(" \n\t ")))
        #expect(await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on).status == .nothingSelected)
        #expect(await c.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on).status == .nothingSelected)
    }

    @Test func filesAreDedupedFilteredAndCapped() async {
        let urls = [
            URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/a"), URL(string: "https://example.com/x")!,
            URL(fileURLWithPath: "/b"), URL(fileURLWithPath: "/c"),
        ]
        let c = coordinator(finder: FakeSource(.files(urls)), configuration: SelectionConfiguration(maximumFileCount: 2))
        let out = await c.readSelection(for: freshToken(clock: clock), frontmost: finderApp, settings: on)
        #expect(out.item == .files([URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b")]))
        #expect(out.wasTruncated)
        #expect(out.displayTitle == "2 items")
    }

    @Test func configurationIsSanitised() {
        let c = SelectionConfiguration(deadline: -1, systemCallTimeout: .nan, maximumTextLength: 0, maximumFileCount: -5, tokenLifetime: 0)
        #expect(c.deadline == 0.25)
        #expect(c.systemCallTimeout == 1.0)
        #expect(c.maximumTextLength == 1)
        #expect(c.maximumFileCount == 1)
        #expect(c.tokenLifetime == 5)
        #expect(SelectionConfiguration(deadline: 2, systemCallTimeout: 0.5).systemCallTimeout == 2, "never shorter than the deadline")
    }

    // MARK: Fixes from the adversarial review

    @Test func aTokenRevokedWhileTheReaderRunsHasItsAnswerDropped() async {
        let token = freshToken(clock: clock)
        let c = coordinator(text: RevokingSource(token: token))
        let out = await c.readSelection(for: token, frontmost: textEditApp, settings: on)
        #expect(out.status == .cancelled)
        #expect(out.item == .none)
    }

    @Test func aRevokedTokenIsRejectedBeforeAnyRead() async {
        let token = freshToken(clock: clock)
        token.revoke()
        let source = FakeSource(.text("secret"))
        let out = await coordinator(text: source).readSelection(for: token, frontmost: textEditApp, settings: on)
        #expect(out.status == .tokenRejected)
        #expect(await source.callCount == 0)
    }

    @Test func leadingWhitespaceIsDroppedOnlyWhenTheTextIsCut() async {
        let fits = coordinator(text: FakeSource(.text("  hi  ")), configuration: SelectionConfiguration(maximumTextLength: 6))
        #expect(await fits.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on).item == .text("  hi  "))
        let cut = coordinator(text: FakeSource(.text("\n\n   hello world")), configuration: SelectionConfiguration(maximumTextLength: 5))
        let out = await cut.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on)
        #expect(out.item == .text("hello"))
        #expect(out.wasTruncated)
        let onlyLeading = coordinator(text: FakeSource(.text("      hello")), configuration: SelectionConfiguration(maximumTextLength: 5))
        let o2 = await onlyLeading.readSelection(for: freshToken(clock: clock), frontmost: textEditApp, settings: on)
        #expect(o2.item == .text("hello"))
        #expect(!o2.wasTruncated, "only blanks were dropped")
    }

    @Test func everyLimitIsClampedOnAssignment() {
        var c = SelectionConfiguration()
        c.maximumTextLength = .max
        c.maximumFileCount = .min
        c.deadline = .nan
        c.tokenLifetime = -1
        c.systemCallTimeout = .infinity
        #expect(c.maximumTextLength == SelectionConfiguration.limitCeiling)
        #expect(c.maximumFileCount == 1)
        #expect(c.deadline == 0.25)
        #expect(c.tokenLifetime == 5)
        #expect(c.systemCallTimeout == SelectionConfiguration.systemCallTimeoutCeiling)
        c.deadline = .infinity
        #expect(c.deadline == 10)
        c.systemCallTimeout = 0.5
        #expect(c.systemCallTimeout == 10, "never shorter than the deadline")
        #expect(SelectionConfiguration(tokenLifetime: 1e9).tokenLifetime == 60)
    }
}

/// Revokes the token while "reading", like a hold reset during the Apple Event.
struct RevokingSource: SelectionSource {
    let token: HoldToken
    func readSelection(_ request: SelectionRequest) async -> SelectionReadResult {
        token.revoke()
        return .text("secret")
    }
}
