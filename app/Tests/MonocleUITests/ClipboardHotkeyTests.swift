import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// Registers nothing with Carbon: it records what the center asks for and refuses chords listed in `taken`.
@MainActor
final class FakeHotkeyBackend: HotkeyBackend {
    final class Token {
        let chord: HotkeyChord
        let id: UInt32
        init(_ chord: HotkeyChord, _ id: UInt32) { self.chord = chord; self.id = id }
    }
    /// Chords another app holds: registering them fails with eventHotKeyExistsErr.
    var taken: Set<String> = []
    var handlersInstalled = 0
    private(set) var live: [Token] = []
    private(set) var log: [String] = []

    func installHandler() -> Int32 { handlersInstalled += 1; return 0 }
    func register(_ chord: HotkeyChord, id: UInt32) -> (status: Int32, token: AnyObject?) {
        log.append("register \(id) \(chord)")
        if taken.contains(chord.description) { return (-9878, nil) }
        let t = Token(chord, id)
        live.append(t)
        return (0, t)
    }
    func unregister(_ token: AnyObject) {
        guard let t = token as? Token else { return }
        log.append("unregister \(t.id) \(t.chord)")
        live.removeAll { $0 === t }
    }
    func removeHandler() { log.append("removeHandler") }
    func systemConflict(_ chord: HotkeyChord) -> String? { nil }

    /// The chords registered now, by hot key id.
    func chords(id: UInt32) -> [HotkeyChord] { live.filter { $0.id == id }.map(\.chord) }
}

@MainActor
final class ClipboardHotkeyTests: XCTestCase {
    private let clip = HotkeyChord.controlOptionCommandV
    private let launcherID = HotkeyCenter.launcherID
    private let clipboardID = HotkeyCenter.clipboardID

    private func center() -> (HotkeyCenter, FakeHotkeyBackend) {
        let backend = FakeHotkeyBackend()
        let center = HotkeyCenter(backend: backend)
        center.register(.optionSpace)
        return (center, backend)
    }

    private func press(_ kind: HotkeyCenter.Event.Kind = .pressed) -> HotkeyCenter.Event {
        HotkeyCenter.Event(kind: kind, handlerEntry: 10, eventTime: 10)
    }

    // MARK: Registered only while the history is on

    func testWantedOnlyWhileTheHistoryIsOn() {
        XCTAssertEqual(HotkeyCenter.wantedClipboardChord(setting: clip, historyEnabled: true), clip)
        XCTAssertNil(HotkeyCenter.wantedClipboardChord(setting: clip, historyEnabled: false))
        XCTAssertNil(HotkeyCenter.wantedClipboardChord(setting: nil, historyEnabled: true), "cleared: none")
    }

    func testRegistersWithTheHistoryOnAndReleasesItWhenTurnedOff() {
        let (c, b) = center()
        XCTAssertFalse(c.syncClipboard(HotkeyCenter.wantedClipboardChord(setting: clip, historyEnabled: false)),
                       "history off at launch: nothing registered, nothing to say")
        XCTAssertEqual(b.chords(id: clipboardID), [])

        XCTAssertTrue(c.syncClipboard(HotkeyCenter.wantedClipboardChord(setting: clip, historyEnabled: true)))
        XCTAssertEqual(b.chords(id: clipboardID), [clip])
        XCTAssertEqual(c.clipboardHotkeyChord, clip)
        XCTAssertNil(c.clipboardHotkeyProblem)
        XCTAssertEqual(b.chords(id: launcherID), [.optionSpace], "the launcher's chord is untouched")
        XCTAssertEqual(b.handlersInstalled, 1, "one handler serves both ids")

        // Any other settings change: Carbon is not called again.
        let calls = b.log.count
        XCTAssertFalse(c.syncClipboard(clip))
        XCTAssertEqual(b.log.count, calls)

        XCTAssertTrue(c.syncClipboard(HotkeyCenter.wantedClipboardChord(setting: clip, historyEnabled: false)))
        XCTAssertEqual(b.chords(id: clipboardID), [], "turning the history off unregisters it")
        XCTAssertNil(c.clipboardHotkeyChord)
        XCTAssertEqual(b.chords(id: launcherID), [.optionSpace])

        // A new chord replaces the old one.
        c.syncClipboard(clip)
        c.syncClipboard(.optionCommandSpace)
        XCTAssertEqual(b.chords(id: clipboardID), [.optionCommandSpace])
        c.teardown()
        XCTAssertEqual(b.live.count, 0)
        XCTAssertEqual(b.log.last, "removeHandler")
    }

    func testTheLaunchersRegisterAndUnregisterLeaveTheClipboardChord() {
        let (c, b) = center()
        c.syncClipboard(clip)
        var lost = 0
        c.onKeyStateLost = { lost += 1 }
        c.register(.optionCommandSpace)
        XCTAssertEqual(b.chords(id: clipboardID), [clip])
        c.unregister()
        XCTAssertEqual(b.chords(id: clipboardID), [clip])
        XCTAssertEqual(lost, 2, "the launcher's key state is lost twice; the clipboard chord does not count")
        c.syncClipboard(nil)
        XCTAssertEqual(lost, 2, "releasing the clipboard chord does not reset Instant Send's key tracking")
    }

    // MARK: Never the launcher's chord

    func testTheLaunchersChordIsRefusedWithoutTryingIt() {
        let (c, b) = center()
        XCTAssertTrue(c.syncClipboard(.optionSpace))
        XCTAssertEqual(b.chords(id: clipboardID), [])
        XCTAssertFalse(b.log.contains("register \(clipboardID) Option-Space"), "never registered under the second id")
        XCTAssertEqual(b.chords(id: launcherID), [.optionSpace], "the launcher keeps its chord")
        XCTAssertEqual(c.clipboardRegistration?.sameAsLauncher, true)
        XCTAssertEqual(c.clipboardRegistration?.requestedStatus, HotkeyCenter.sameAsLauncherStatus)
        XCTAssertEqual(HotkeyCenter.clipboardProblem(registration: c.clipboardRegistration) { KeyNames.display($0, keyName: KeyNames.usANSI) },
                       "⌥Space opens the launcher. Choose another shortcut.")

        // The launcher moves away: the refused chord is tried again at the next settings change.
        c.register(.optionCommandSpace)
        XCTAssertTrue(c.syncClipboard(.optionSpace))
        XCTAssertEqual(b.chords(id: clipboardID), [.optionSpace])
    }

    func testTheLauncherTakingTheClipboardChordReleasesItThere() {
        let (c, b) = center()
        c.syncClipboard(clip)
        c.register(clip)        // a hand-edited file named the same chord twice
        XCTAssertEqual(b.chords(id: launcherID), [clip])
        XCTAssertEqual(b.chords(id: clipboardID), [], "one chord, one owner: the launcher")
        XCTAssertEqual(c.clipboardRegistration?.sameAsLauncher, true)
        XCTAssertNil(c.clipboardHotkeyChord)
        XCTAssertFalse(c.syncClipboard(clip), "still the launcher's: nothing to try")
    }

    func testTheLaunchersFallbackNeverTakesTheClipboardChord() {
        let backend = FakeHotkeyBackend()
        let c = HotkeyCenter(backend: backend)
        c.syncClipboard(.optionCommandSpace)       // the launcher's built-in fallback chord
        backend.taken = ["Option-Space"]
        let reg = c.register(.optionSpace)
        XCTAssertNil(reg.active, "the fallback is skipped rather than stolen from Clipboard History")
        XCTAssertEqual(backend.chords(id: clipboardID), [.optionCommandSpace])
    }

    // MARK: Taken by another app

    func testAChordAnotherAppHoldsKeepsTheWorkingOneAndSaysSo() {
        let (c, b) = center()
        let display: (HotkeyChord) -> String = { KeyNames.display($0, keyName: KeyNames.usANSI) }
        b.taken = [HotkeyChord.optionCommandSpace.description]
        // None working before: none now, and the field says why.
        c.syncClipboard(.optionCommandSpace)
        XCTAssertEqual(b.chords(id: clipboardID), [])
        XCTAssertEqual(HotkeyCenter.clipboardProblem(registration: c.clipboardRegistration, display: display),
                       "⌥⌘Space is in use by another app or by macOS. Choose another shortcut.")
        XCTAssertFalse(c.syncClipboard(.optionCommandSpace), "a failed chord is not tried at every settings change")

        // A working chord, then a change to a taken one: the working one stays.
        c.syncClipboard(clip)
        XCTAssertNil(c.clipboardHotkeyProblem)
        let reg = c.registerClipboard(.optionCommandSpace)
        XCTAssertEqual(reg?.active, clip)
        XCTAssertEqual(b.chords(id: clipboardID), [clip])
        XCTAssertEqual(HotkeyCenter.clipboardProblem(registration: c.clipboardRegistration, display: display),
                       "⌥⌘Space is in use by another app or by macOS. Clipboard History still opens with ⌃⌥⌘V.")
        // The app writes the working chord back to the settings; syncing to it changes nothing
        // and the failure stays on record.
        XCTAssertFalse(c.syncClipboard(clip))
        XCTAssertNotNil(c.clipboardHotkeyProblem)
        XCTAssertEqual(b.chords(id: launcherID), [.optionSpace], "never the launcher's chord")
        // Asked for again (a hand edit back to it), and free now: tried, and taken.
        b.taken = []
        XCTAssertTrue(c.syncClipboard(.optionCommandSpace))
        XCTAssertEqual(b.chords(id: clipboardID), [.optionCommandSpace])
        XCTAssertNil(c.clipboardHotkeyProblem)
    }

    // MARK: Recording pauses both

    func testSuspendAndResumeCoverBothChords() {
        let (c, b) = center()
        c.syncClipboard(clip)
        c.suspend()
        XCTAssertEqual(b.live.count, 0, "either recorder hears either chord")
        XCTAssertEqual(c.clipboardHotkeyChord, clip, "still the chord the General recorder refuses")
        XCTAssertNil(c.clipboardHotkeyProblem, "nothing to report while paused")
        XCTAssertFalse(c.syncClipboard(clip), "an unrelated settings change while recording does not unpause it")
        XCTAssertEqual(b.live.count, 0)
        c.resume()
        XCTAssertEqual(b.chords(id: launcherID), [.optionSpace])
        XCTAssertEqual(b.chords(id: clipboardID), [clip])

        // The clipboard recorder commits a new chord while paused: it replaces the paused one.
        c.suspend()
        XCTAssertTrue(c.syncClipboard(.optionCommandSpace))
        c.resume()
        XCTAssertEqual(b.chords(id: clipboardID), [.optionCommandSpace])
        XCTAssertEqual(b.chords(id: launcherID), [.optionSpace])
    }

    // MARK: A plain press, never Instant Send's

    func testAClipboardPressGoesOnlyToItsOwnCallback() {
        let (c, _) = center()
        c.syncClipboard(clip)
        var launcherEvents: [HotkeyCenter.Event.Kind] = []
        var launcherPresses = 0
        var clipboardPresses = 0
        c.onEvent = { launcherEvents.append($0.kind) }
        c.onPress = { _, _ in launcherPresses += 1 }
        c.onClipboardPress = { _ in clipboardPresses += 1 }

        c.deliver(press(.pressed), hotKeyID: clipboardID)
        c.deliver(press(.released), hotKeyID: clipboardID)
        XCTAssertEqual(clipboardPresses, 1, "the press; the release is not reported")
        XCTAssertEqual(c.clipboardPressCount, 1)
        XCTAssertEqual(launcherEvents, [], "Instant Send's hold detection never sees it")
        XCTAssertEqual(launcherPresses, 0)
        XCTAssertEqual(c.pressCount, 0, "nor does the launcher's status line")

        c.deliver(press(.pressed), hotKeyID: launcherID)
        c.deliver(press(.released), hotKeyID: launcherID)
        XCTAssertEqual(launcherEvents, [.pressed, .released])
        XCTAssertEqual(clipboardPresses, 1, "the launcher's chord never reaches Clipboard History")

        c.syncClipboard(nil)
        c.deliver(press(.pressed), hotKeyID: clipboardID)
        XCTAssertEqual(clipboardPresses, 1, "a press that arrives after the chord was released is dropped")
    }

    // MARK: The panel's decision

    func testThePressShowsSwitchesOrHides() {
        XCTAssertEqual(PanelController.scopePress(onScreen: false, fading: false, inScope: false), .show)
        XCTAssertEqual(PanelController.scopePress(onScreen: true, fading: true, inScope: true), .show, "mid-fade: back up")
        XCTAssertEqual(PanelController.scopePress(onScreen: true, fading: false, inScope: false), .switchTo)
        XCTAssertEqual(PanelController.scopePress(onScreen: true, fading: false, inScope: true), .hide, "pressed again: hide")
        // The launcher's own toggle rule is unchanged (it hides whatever is up). That it opens on
        // the empty field afterwards: ClipboardHotkeyIntegrationTests.
        XCTAssertTrue(PanelController.toggleHides(onScreen: true, fading: false))
    }

    func testTheClipboardChordsCarbonModifiersConvertToTheFlagsTheFirstKeyFixIsArmedWith() {
        XCTAssertEqual(FirstKeyNormalizer.flags(carbon: clip.modifiers), [.control, .option, .command])
    }
}
