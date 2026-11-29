import XCTest
import MonocleCore
import MonocleTestSupport
import SelectionKit
@testable import MonocleSelection
@testable import MonocleUI

/// The press-and-hold flow over fakes: a fake clock and scheduler drive the real `HoldDetector`,
/// and a real `SelectionCoordinator` runs over fake readers.
@MainActor
final class InstantSendControllerTests: XCTestCase {

    // MARK: A tap is what it always was

    func testATapShowsThePanelFirstWithThePressStampsAndReadsNothing() async throws {
        let finder = FakeSource(.files([Fixture.report]))
        let text = FakeSource(.text("hello"))
        let rig = HoldRig(finder: finder, text: text)

        rig.press(at: 100, entry: 42.0, age: 3.5)
        // The very first thing the press does is today's toggle, with the press's own stamps:
        // the "show" interval starts and ends exactly where it did before Instant Send.
        XCTAssertEqual(rig.log.entries.first, "toggle(42.0, 3.5)")
        XCTAssertTrue(rig.panel.isVisible)
        XCTAssertEqual(rig.log.entries, ["toggle(42.0, 3.5)", "frontmost"], "the frontmost app is noted only after the show")

        rig.release(at: 100.12)
        // The tap cost one timer, now cancelled. Nothing was read, nothing presented.
        XCTAssertEqual(rig.scheduler.pendingCount, 0)
        XCTAssertNil(rig.controller.readTask)
        rig.scheduler.advance(to: 101)
        let finderCalls = await finder.callCount
        let textCalls = await text.callCount
        XCTAssertEqual(finderCalls, 0)
        XCTAssertEqual(textCalls, 0)
        XCTAssertEqual(rig.log.entries, ["toggle(42.0, 3.5)", "frontmost"])
        XCTAssertNil(rig.controller.lastStatus)
        XCTAssertFalse(rig.send.session.isHoldingSomething)
    }

    func testATapJustUnderTheThresholdIsStillATap() async {
        let finder = FakeSource(.files([Fixture.report]))
        let rig = HoldRig(finder: finder)
        rig.press(at: 100)
        rig.scheduler.advance(to: 100.29)
        rig.release(at: 100.29)
        rig.scheduler.advance(to: 102)
        let calls = await finder.callCount
        XCTAssertEqual(calls, 0)
        XCTAssertTrue(rig.panel.presented.isEmpty)
    }

    func testAPressWhileThePanelShowsHidesItAndHoldingOnOpensNothing() async {
        let finder = FakeSource(.files([Fixture.report]))
        let rig = HoldRig(finder: finder)
        rig.panel.isVisible = true
        rig.press(at: 100)
        XCTAssertFalse(rig.panel.isVisible, "a press toggles the panel away, as before")
        rig.scheduler.advance(to: 101)            // well past the threshold, key still down
        XCTAssertNil(rig.controller.readTask)
        XCTAssertTrue(rig.controller.detector.isSuppressed)
        rig.release(at: 101)
        let calls = await finder.callCount
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(rig.log.entries.filter { $0.hasPrefix("toggle") }.count, 1)
    }

    func testARepeatedPressOfAKeyStillDownDoesNotToggleAgain() {
        let rig = HoldRig()
        rig.press(at: 100)
        rig.press(at: 100.05)
        rig.press(at: 100.1)
        XCTAssertEqual(rig.log.entries.filter { $0.hasPrefix("toggle") }.count, 1)
        XCTAssertTrue(rig.panel.isVisible)
    }

    // MARK: A hold reads the selection and presents it

    func testHoldingInFinderPresentsTheSelectedFile() async throws {
        let finder = FakeSource(.files([Fixture.report]))
        let text = FakeSource(.text("hello"))
        let rig = HoldRig(finder: finder, text: text)
        await rig.hold()

        let subject = try XCTUnwrap(rig.panel.presented.last)
        XCTAssertEqual(subject.title, "Report.pdf")
        XCTAssertEqual(subject.item.kind, .file)
        XCTAssertEqual(subject.item.icon, .fileIcon(path: Fixture.report.path), "the file's own icon")
        XCTAssertEqual(subject.item.payload, .file(Fixture.report))
        XCTAssertEqual(subject.item.id.provider, InstantSendIDs.provider)
        XCTAssertFalse(subject.item.id.key.contains("Report"), "no path in the id: nothing of the selection can reach the learning store")
        XCTAssertEqual(rig.send.session.liveContents, .files([SubjectFile(url: Fixture.report, isDirectory: false)]))
        let finderCalls = await finder.callCount
        let textCalls = await text.callCount
        XCTAssertEqual(finderCalls, 1)
        XCTAssertEqual(textCalls, 0)
        XCTAssertEqual(rig.controller.lastStatus, .read)
        // The panel was up from the press; the hold only added the subject.
        XCTAssertEqual(rig.log.entries, ["toggle(42.0, 3.5)", "frontmost", "present(Report.pdf)"])
        // Letting go keeps it.
        rig.release(at: 100.6)
        XCTAssertEqual(rig.send.session.liveContents?.files.count, 1)
    }

    func testAFolderIsPresentedAsAFolder() async throws {
        let rig = HoldRig(finder: FakeSource(.files([Fixture.photos])))
        await rig.hold()
        let subject = try XCTUnwrap(rig.panel.presented.last)
        XCTAssertEqual(subject.item.kind, .folder)
        XCTAssertEqual(subject.title, "Photos")
        XCTAssertEqual(subject.item.icon, .fileIcon(path: Fixture.photos.path))
    }

    func testAPackageIsAFileWhateverItsSpelling() {
        // Finder may hand an app or an .rtfd over with a trailing slash; it is still one file.
        let app = URL(fileURLWithPath: "/Fixtures/Desk/Sample Viewer.app/")
        XCTAssertTrue(app.hasDirectoryPath)
        let files = InstantSendSubjects.classify(.files([app]), isDirectory: { _ in false })
        XCTAssertEqual(files.map(\.isDirectory), [false])
        let made = InstantSendSubjects.make(item: .files([app]), displayTitle: "Sample Viewer.app", symbolName: "app",
                                            files: files, hold: 3)
        XCTAssertEqual(made?.subject.item.kind, .file)
    }

    func testSeveralFilesArePresentedAsItems() async throws {
        let rig = HoldRig(finder: FakeSource(.files([Fixture.report, Fixture.notes, Fixture.photos])))
        await rig.hold()
        let subject = try XCTUnwrap(rig.panel.presented.last)
        XCTAssertEqual(subject.title, "3 items")
        XCTAssertEqual(subject.item.kind, InstantSendIDs.itemsKind)
        XCTAssertEqual(subject.item.payload, .none)
        XCTAssertEqual(rig.send.session.liveContents?.files.map(\.isDirectory), [false, false, true])
    }

    func testSelectedTextIsReadOnlyWhenTheSettingIsOn() async throws {
        let text = FakeSource(.text("The quick brown fox jumps over the lazy dog"))
        let off = HoldRig(frontmost: Fixture.editor, text: text)
        await off.hold()
        let callsWhenOff = await text.callCount
        XCTAssertEqual(callsWhenOff, 0, "text reading is off by default: Accessibility is never asked")
        XCTAssertEqual(off.controller.lastStatus, .skipped(.textReadingDisabled))
        XCTAssertTrue(off.panel.presented.isEmpty)

        let text2 = FakeSource(.text("The quick brown fox jumps over the lazy dog"))
        let on = HoldRig(frontmost: Fixture.editor, text: text2)
        on.readsText = true
        await on.hold()
        let callsWhenOn = await text2.callCount
        XCTAssertEqual(callsWhenOn, 1)
        let subject = try XCTUnwrap(on.panel.presented.last)
        XCTAssertEqual(subject.item.kind, .text)
        XCTAssertEqual(subject.item.payload, .text("The quick brown fox jumps over the lazy dog"))
        XCTAssertTrue(subject.title.hasPrefix("The quick brown"))
        XCTAssertLessThanOrEqual(subject.title.count, 41)
    }

    func testNothingSelectedLeavesTheLauncherAsItIs() async {
        let rig = HoldRig(finder: FakeSource(.nothingSelected))
        await rig.hold()
        XCTAssertTrue(rig.panel.presented.isEmpty)
        XCTAssertNil(rig.send.notices.notice)
        XCTAssertEqual(rig.controller.lastStatus, .nothingSelected)
        XCTAssertTrue(rig.panel.isVisible)
    }

    func testMonocleItselfInFrontReadsNothing() async {
        let finder = FakeSource(.files([Fixture.report]))
        let rig = HoldRig(frontmost: SourceApp(bundleID: "app.monocle.personal", name: "Monocle"), finder: finder)
        await rig.hold()
        let calls = await finder.callCount
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(rig.controller.lastStatus, .skipped(.launcherIsFrontmost))
    }

    // MARK: Permissions

    func testAMissingPermissionShowsTheExplainerRow() async throws {
        let rig = HoldRig(finder: FakeSource(.permissionNeeded(.notDetermined)))
        await rig.hold()
        XCTAssertTrue(rig.panel.presented.isEmpty)
        XCTAssertEqual(rig.send.notices.notice, PermissionNotice(permission: .finderAutomation, status: .notDetermined))
        XCTAssertEqual(rig.log.entries.last, "noticesChanged")

        var rows: [Candidate] = []
        rig.send.notices.query(Query(raw: "", text: ""), into: &rows)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].pin, PinLevel.answer)
        XCTAssertEqual(rows[0].item.title, "Allow Monocle to See Your Finder Selection\u{2026}")
        var typed: [Candidate] = []
        rig.send.notices.query(Query(raw: "x", text: "x"), into: &typed)
        XCTAssertTrue(typed.isEmpty, "typing moves on: the row is for the empty field only")

        // Closing the panel drops it, and the launcher is told so the row does not come back.
        rig.panel.hide()
        XCTAssertNil(rig.send.notices.notice)
        XCTAssertEqual(rig.log.entries.last, "noticesChanged")
    }

    func testTheExplainerOpensTheRightPaneThroughTheActionHost() async throws {
        let permissions = FakePermissions()
        let rig = HoldRig(environment: makeEnvironment(permissions: permissions))
        // A refused permission the explainer still covers (only Finder's has a notice of its own).
        rig.send.notices.show(PermissionNotice(permission: .finderAutomation, status: .denied))
        let registry = ActionRegistry()
        registry.register(NoticeActions(notices: rig.send.notices, permissions: permissions), for: [InstantSendIDs.noticeKind])
        let host = RecordingActionHost()
        let row = try XCTUnwrap(rig.send.notices.item)
        let action = try XCTUnwrap(registry.defaultAction(for: row, query: "", host: host))
        XCTAssertEqual(action.perform(ActionContext(item: row, query: "", host: host)), .dismiss)
        XCTAssertEqual(host.effects,
                       [.openURL(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)])
        XCTAssertTrue(permissions.requests.isEmpty)
    }

    func testAutomationNeverAskedIsAskedForFromTheRow() async throws {
        let permissions = FakePermissions()
        let rig = HoldRig(finder: FakeSource(.permissionNeeded(.notDetermined)), environment: makeEnvironment(permissions: permissions))
        await rig.hold()
        let notice = try XCTUnwrap(rig.send.notices.notice)
        XCTAssertTrue(notice.asksTheSystem)
        XCTAssertEqual(notice.title, "Allow Monocle to See Your Finder Selection\u{2026}")
        let row = try XCTUnwrap(rig.send.notices.item)
        let host = RecordingActionHost()
        let action = try XCTUnwrap(NoticeActions(notices: rig.send.notices, permissions: permissions)
            .actions(for: ActionContext(item: row, query: "", host: host)).first)
        XCTAssertEqual(action.perform(ActionContext(item: row, query: "", host: host)), .dismiss)
        for _ in 0..<200 where permissions.requests.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(permissions.requests, [.finderAutomation])
        XCTAssertTrue(host.effects.isEmpty)
    }

    // MARK: Finder refused (SPEC 24, remembered denials)

    func testARefusedFinderReadPresentsAFailureNoticeInsteadOfAnEmptyLauncher() async throws {
        let rig = HoldRig(finder: FakeSource(.permissionNeeded(.denied)))
        await rig.hold()
        XCTAssertTrue(rig.panel.presented.isEmpty, "no subject")
        XCTAssertNil(rig.send.notices.notice, "not the explainer row")
        let notice = try XCTUnwrap(rig.panel.notices.last)
        XCTAssertEqual(notice.style, .failure)
        XCTAssertEqual(notice.message, "Monocle can\u{2019}t read Finder\u{2019}s selection")
        let fix = try XCTUnwrap(notice.fix)
        XCTAssertEqual(fix.title, "Allow in Privacy & Security\u{2026}")
        let host = RecordingActionHost()
        XCTAssertEqual(fix.perform(ActionContext(item: Item(id: ItemID(provider: "x", key: "y"), kind: .text, title: ""),
                                                 query: "", host: host)), .dismiss)
        XCTAssertEqual(host.effects,
                       [.openURL(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)])
        XCTAssertTrue(rig.controller.finderDenial.isRemembered)
    }

    func testTheDenialIsKeptInSettingsAndClearedByAReadThatWorks() async throws {
        let storage = TemporaryStorage.make("monocle-finder-denial")
        defer { TemporaryStorage.remove(storage) }
        let store = SettingsStore(storage: storage)
        let memory = FinderDenialMemory(settings: store, clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        let refused = HoldRig(finder: FakeSource(.permissionNeeded(.denied)), finderDenial: memory)
        await refused.hold()
        XCTAssertEqual(store.settings.instantSend.lastFinderDenial, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(SettingsStore(storage: storage).settings.instantSend.lastFinderDenial,
                       Date(timeIntervalSince1970: 1_800_000_000), "written to settings.json")
        XCTAssertTrue(FinderDenialMemory(settings: SettingsStore(storage: storage)).isRemembered, "read back at launch")

        let allowed = HoldRig(finder: FakeSource(.files([Fixture.report])), finderDenial: memory)
        await allowed.hold()
        XCTAssertFalse(memory.isRemembered)
        XCTAssertNil(store.settings.instantSend.lastFinderDenial)
    }

    func testAHoldWithNoAnswerAfterADenialSaysWhy() async throws {
        let memory = FinderDenialMemory()
        let refused = HoldRig(finder: FakeSource(.permissionNeeded(.denied)), finderDenial: memory)
        await refused.hold()
        let finder = HangingSource(result: .files([Fixture.report]))
        let rig = HoldRig(finder: finder, deadline: 0.02, finderDenial: memory)
        await rig.hold()
        finder.release()
        XCTAssertEqual(rig.controller.lastStatus, .timedOut)
        XCTAssertEqual(rig.panel.notices.map(\.message), ["Monocle can\u{2019}t read Finder\u{2019}s selection"])

        // Without a denial on record a timeout stays quiet, as before.
        let quiet = HoldRig(finder: HangingSource(result: .files([Fixture.report])), deadline: 0.02)
        await quiet.hold()
        XCTAssertTrue(quiet.panel.notices.isEmpty)
    }

    func testAccessibilityMissingPointsAtItsPane() {
        let notice = PermissionNotice(permission: .accessibility, status: .notGranted)
        XCTAssertFalse(notice.asksTheSystem)
        XCTAssertEqual(notice.settingsPane.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    // MARK: Nothing survives the panel

    func testClosingThePanelRevokesTheTokenAndDropsALateAnswer() async throws {
        let finder = HangingSource(result: .files([Fixture.report]))
        let rig = HoldRig(finder: finder, deadline: 5)
        var token: HoldToken?
        let previous = rig.controller.detector.onEvent
        rig.controller.detector.onEvent = { event in
            if case .holdBegan(let t) = event { token = t }
            previous?(event)
        }
        rig.press(at: 100)
        rig.scheduler.advance(to: 100.31)
        let task = try XCTUnwrap(rig.controller.readTask)
        for _ in 0..<200 where finder.calls == 0 { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(finder.calls, 1)

        rig.panel.hide()                          // Escape, a click elsewhere, Command-W...
        XCTAssertEqual(token?.isRevoked, true, "the token is revoked when the panel closes")
        XCTAssertNil(rig.controller.readTask)
        finder.release()                          // Finder answers after all
        await task.value
        XCTAssertTrue(rig.panel.presented.isEmpty, "a late answer is dropped")
        XCTAssertFalse(rig.send.session.isHoldingSomething)
        // The key is still down: holding on, or its release, opens nothing.
        XCTAssertTrue(rig.controller.detector.isSuppressed)
        rig.release(at: 101)
        XCTAssertTrue(rig.panel.presented.isEmpty)
    }

    func testClosingThePanelDropsThePresentedSubject() async throws {
        let rig = HoldRig()
        await rig.hold()
        XCTAssertNotNil(rig.send.session.liveContents)
        rig.panel.hide()
        XCTAssertEqual(rig.log.entries.last, "clearSubject")
        XCTAssertFalse(rig.send.session.isHoldingSomething)
        XCTAssertNil(rig.send.session.liveContents)
    }

    func testAHoldRetractedByAQueuedReleaseReadsNothing() async throws {
        let finder = HangingSource(result: .files([Fixture.report]))
        let rig = HoldRig(finder: finder, deadline: 5)
        rig.press(at: 100)
        // The main thread stalled: the timer fires late, then a release stamped before the
        // threshold is delivered. The press was a tap.
        rig.clock.set(100.35)
        rig.scheduler.advance(to: 100.35)
        let task = try XCTUnwrap(rig.controller.readTask, "the late timer reported a hold")
        rig.release(at: 100.1)
        XCTAssertNil(rig.controller.readTask)
        finder.release()
        await task.value
        XCTAssertTrue(rig.panel.presented.isEmpty)
        XCTAssertTrue(rig.panel.isVisible, "the panel stays: it was a tap")
    }

    func testLosingTheHotkeyForgetsTheKey() {
        let rig = HoldRig()
        rig.press(at: 100)
        XCTAssertTrue(rig.controller.detector.isKeyDown)
        rig.controller.hotkeyKeyStateLost()
        XCTAssertFalse(rig.controller.detector.isKeyDown)
        XCTAssertEqual(rig.scheduler.pendingCount, 0)
    }

    // MARK: The setting

    func testTheTextSettingIsOffByDefaultAndReadFromTheFile() throws {
        XCTAssertFalse(InstantSendSettings.textFromOtherApps(Settings()))
        let top = try JSONDecoder().decode(Settings.self, from: Data(#"{"instantSendText": true}"#.utf8))
        XCTAssertTrue(InstantSendSettings.textFromOtherApps(top))
        let off = try JSONDecoder().decode(Settings.self, from: Data(#"{"instantSendText": false}"#.utf8))
        XCTAssertFalse(InstantSendSettings.textFromOtherApps(off))
        var typed = Settings()
        typed.instantSendText = true
        XCTAssertTrue(InstantSendSettings.textFromOtherApps(typed))
    }
}

/// The shortcut's two halves (HotkeyCenter), without Carbon.
@MainActor
final class HotkeyEventTests: XCTestCase {
    func testPressAndReleaseAreBothDeliveredAndOnlyPressesCount() {
        let center = HotkeyCenter()
        var events: [HotkeyCenter.Event] = []
        var presses: [(Double, Double?)] = []
        center.onPress = { presses.append(($0, $1)) }
        center.onEvent = { events.append($0) }
        center.deliver(HotkeyCenter.Event(kind: .pressed, handlerEntry: 10, eventTime: 9.998, eventAgeMs: 2))
        // The press reaches its handler synchronously, inside the delivery: nothing waits for the release.
        XCTAssertEqual(events.map(\.kind), [.pressed])
        XCTAssertEqual(presses.count, 1)
        XCTAssertEqual(presses.first?.0, 10)
        center.deliver(HotkeyCenter.Event(kind: .released, handlerEntry: 10.1, eventTime: 10.1))
        XCTAssertEqual(events.map(\.kind), [.pressed, .released])
        XCTAssertEqual(center.pressCount, 1, "a release is not a press")
        XCTAssertEqual(presses.count, 1)
        center.teardown()
    }

    func testCarbonKindsAndTheEventAge() {
        let press = HotkeyCenter.Event.carbon(kind: 5, handlerEntry: 20, eventTime: 19.996)       // kEventHotKeyPressed
        XCTAssertEqual(press?.kind, .pressed)
        XCTAssertEqual(press?.eventAgeMs ?? 0, 4, accuracy: 0.001)
        let release = HotkeyCenter.Event.carbon(kind: 6, handlerEntry: 20, eventTime: 21)          // kEventHotKeyReleased
        XCTAssertEqual(release?.kind, .released)
        XCTAssertNil(release?.eventAgeMs, "a stamp in the future is not believed")
        XCTAssertNil(HotkeyCenter.Event.carbon(kind: 1, handlerEntry: 20, eventTime: 20))
    }

    func testTheInstantSendPressPathCallsTheSameToggleAsBefore() {
        // Before Instant Send the app did `panel.toggle(handlerEntry: entry, eventAgeMs: age)` in
        // `onPress`. Now the press event goes to the controller, whose first call is that same toggle.
        let rig = HoldRig()
        let center = HotkeyCenter()
        center.onEvent = { e in
            if e.kind == .pressed {
                rig.controller.hotkeyPressed(handlerEntry: e.handlerEntry, eventAgeMs: e.eventAgeMs, eventTime: e.eventTime)
            } else {
                rig.controller.hotkeyReleased(eventTime: e.eventTime)
            }
        }
        center.deliver(HotkeyCenter.Event.carbon(kind: 5, handlerEntry: 100.002, eventTime: 100)!)
        XCTAssertEqual(rig.log.entries.first, "toggle(100.002, \(HotkeyCenter.Event.carbon(kind: 5, handlerEntry: 100.002, eventTime: 100)!.eventAgeMs!))")
        center.deliver(HotkeyCenter.Event.carbon(kind: 6, handlerEntry: 100.1, eventTime: 100.1)!)
        XCTAssertEqual(rig.scheduler.pendingCount, 0)
        XCTAssertTrue(rig.panel.presented.isEmpty)
        center.teardown()
    }
}
