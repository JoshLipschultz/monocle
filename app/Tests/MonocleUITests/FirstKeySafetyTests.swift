import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// First-keystroke safety (SPEC 24, E; design/WAVE6.md "first-keystroke-safety"): Option still
/// held from ⌥Space does not turn "s" into "ß", and keys that arrive before the field is ready
/// are replayed in order. Pure values with made-up times; the panel is never put on screen.
@MainActor
final class FirstKeySafetyTests: XCTestCase {
    private let t0: TimeInterval = 1_000

    private func armed(_ hotkey: NSEvent.ModifierFlags = [.option], held: NSEvent.ModifierFlags = [.option]) -> FirstKeyNormalizer {
        var n = FirstKeyNormalizer()
        n.arm(hotkeyModifiers: hotkey, held: held, at: t0)
        return n
    }

    // MARK: FirstKeyNormalizer

    func testALetterTypedWithTheHotkeysOptionStillHeldIsThePlainLetter() {
        var n = armed()
        XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: "s", at: t0 + 0.05),
                       .rewrite(characters: "s", modifierFlags: []))
        XCTAssertTrue(n.isArmed, "until Option comes up, every key is read the same way")
        XCTAssertEqual(n.decide(modifierFlags: [.option, .capsLock], charactersIgnoringModifiers: "a", at: t0 + 0.1),
                       .rewrite(characters: "A", modifierFlags: [.capsLock]),
                       "Caps Lock is kept, and applied: charactersIgnoringModifiers leaves it out")
        XCTAssertEqual(n.decide(modifierFlags: [.option, .capsLock, .shift], charactersIgnoringModifiers: "A", at: t0 + 0.1),
                       .rewrite(characters: "A", modifierFlags: [.capsLock, .shift]))
    }

    /// The raw flags carry device-dependent bits (left Option 0x20, right Option 0x40); the
    /// rewritten key keeps none of them, so nothing that reads raw flags still sees Option.
    func testTheRewriteDropsTheDeviceDependentOptionBits() {
        var n = armed()
        let leftOption = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x20 | 0x100)
        guard case .rewrite(_, let flags) = n.decide(modifierFlags: leftOption, charactersIgnoringModifiers: "s", at: t0 + 0.05) else {
            return XCTFail("rewritten")
        }
        XCTAssertEqual(flags.rawValue, 0)
    }

    /// ⌥⌘Space: a key typed with the whole chord still down, or with what is left of it as it
    /// comes up, is the plain key; one more modifier than the chord has passes it.
    func testAChordWithMoreThanOptionRewritesItsOwnModifiersOnly() {
        var n = armed([.option, .command], held: [.option, .command])
        XCTAssertEqual(n.decide(modifierFlags: [.option, .command], charactersIgnoringModifiers: "i", at: t0 + 0.05),
                       .rewrite(characters: "i", modifierFlags: []), "not Index & Keywords: the chord is still down")
        XCTAssertEqual(n.decide(modifierFlags: [.option, .command, .shift], charactersIgnoringModifiers: "I", at: t0 + 0.06),
                       .rewrite(characters: "I", modifierFlags: [.shift]))
        XCTAssertEqual(n.decide(modifierFlags: [.option, .command, .control], charactersIgnoringModifiers: "s", at: t0 + 0.07),
                       .pass, "⌃ is not the hotkey's")
        XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: "s", at: t0 + 0.08),
                       .rewrite(characters: "s", modifierFlags: []), "⌘ already up, ⌥ still down")
        XCTAssertEqual(n.decide(modifierFlags: [.command], charactersIgnoringModifiers: "v", at: t0 + 0.09), .pass,
                       "⌥ up: ⌘V is a paste again")
        XCTAssertFalse(n.isArmed)
    }

    func testShiftIsKept() {
        var n = armed()
        XCTAssertEqual(n.decide(modifierFlags: [.option, .shift], charactersIgnoringModifiers: "S", at: t0 + 0.05),
                       .rewrite(characters: "S", modifierFlags: [.shift]))
    }

    func testCommandOrControlChordsPassUntouched() {
        var n = armed()
        XCTAssertEqual(n.decide(modifierFlags: [.option, .command], charactersIgnoringModifiers: "i", at: t0 + 0.05), .pass,
                       "⌥⌘I still opens Index & Keywords")
        XCTAssertEqual(n.decide(modifierFlags: [.command], charactersIgnoringModifiers: ",", at: t0 + 0.05), .pass)
        XCTAssertEqual(n.decide(modifierFlags: [.option, .control], charactersIgnoringModifiers: "a", at: t0 + 0.05), .pass)
        n = armed()
        XCTAssertEqual(n.decide(modifierFlags: [], charactersIgnoringModifiers: "s", at: t0 + 0.05), .pass, "a plain key is plain")
        XCTAssertFalse(n.isArmed, "and shows Option is up, even without a flags change")
        XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: "s", at: t0 + 0.06), .pass)
    }

    func testNonPrintingKeysKeepTheirOption() {
        var n = armed()
        for key in ["\u{F702}", "\u{F703}", "\t", "\u{7F}", "\u{1B}", ""] {
            XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: key, at: t0 + 0.05), .pass,
                           "⌥← and ⌥⌫ still move and delete by word")
        }
        XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: nil, at: t0 + 0.05), .pass)
    }

    func testReturnWithTheHotkeysOptionStillDownIsAPlainReturn() {
        var n = armed()
        XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: "\r", at: t0 + 0.05),
                       .rewrite(characters: "\r", modifierFlags: []),
                       "Option-Return would copy into a held folder or switch a template's assistant")
        XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: "\u{3}", at: t0 + 0.06),
                       .rewrite(characters: "\u{3}", modifierFlags: []), "Enter too")
        XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: "\r", at: t0 + FirstKeyNormalizer.window + 0.01),
                       .pass, "after the window Option-Return is the user's own")
    }

    func testOnceOptionIsReleasedOptionCharactersTypeAgain() {
        var n = armed()
        n.flagsChanged([.option, .shift])
        XCTAssertTrue(n.isArmed, "Shift going down is not the release")
        n.flagsChanged([])
        XCTAssertFalse(n.isArmed)
        XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: "s", at: t0 + 0.1), .pass,
                       "a fresh press of Option types ß")
    }

    func testAfterTheWindowAHeldOptionTypesItsCharacters() {
        var n = armed()
        XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: "s", at: t0 + FirstKeyNormalizer.window),
                       .rewrite(characters: "s", modifierFlags: []), "the window's edge still counts")
        XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: "s", at: t0 + FirstKeyNormalizer.window + 0.01),
                       .pass, "held deliberately: ß")
        XCTAssertFalse(n.isArmed)
    }

    func testNotArmedWithoutOptionInTheChordOrWhenItIsAlreadyUp() {
        var n = FirstKeyNormalizer()
        n.arm(hotkeyModifiers: [.control, .command], held: [.option], at: t0)
        XCTAssertFalse(n.isArmed, "the chord has no Option to linger")
        n.arm(hotkeyModifiers: [.option], held: [], at: t0)
        XCTAssertFalse(n.isArmed, "Option came up before the panel took the keyboard")
        n.arm(hotkeyModifiers: [.option, .command], held: [.option], at: t0)
        XCTAssertTrue(n.isArmed, "⌥⌘Space: ⌘ released first, ⌥ still down")
        XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: "s", at: t0 + 0.05),
                       .rewrite(characters: "s", modifierFlags: []))
        n.disarm()
        XCTAssertEqual(n.decide(modifierFlags: [.option], charactersIgnoringModifiers: "s", at: t0 + 0.05), .pass)
    }

    func testCarbonMasksBecomeAppKitFlags() {
        XCTAssertEqual(FirstKeyNormalizer.flags(carbon: HotkeyChord.optionSpace.modifiers), [.option])
        XCTAssertEqual(FirstKeyNormalizer.flags(carbon: HotkeyChord.optionCommandSpace.modifiers), [.option, .command])
        XCTAssertEqual(FirstKeyNormalizer.flags(carbon: HotkeyChord.control | HotkeyChord.shift), [.control, .shift])
    }

    func testTheRewrittenEventKeepsKeyCodeTimeAndWindow() throws {
        let e = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: 123.5,
                                               windowNumber: 7, context: nil, characters: "ß", charactersIgnoringModifiers: "s",
                                               isARepeat: false, keyCode: 1))
        let r = try XCTUnwrap(FirstKeyNormalizer.rewritten(e, characters: "s", modifierFlags: []))
        XCTAssertEqual(r.characters, "s")
        XCTAssertEqual(r.charactersIgnoringModifiers, "s")
        XCTAssertFalse(r.modifierFlags.contains(.option))
        XCTAssertEqual([Double(r.keyCode), r.timestamp, Double(r.windowNumber)], [1, 123.5, 7])
    }

    // MARK: TypeAheadBuffer

    func testKeysHeldBeforeTheFieldIsReadyAreReplayedInOrder() {
        var b = TypeAheadBuffer<String>()
        b.open(at: t0)
        XCTAssertTrue(b.hold("m", at: t0 + 0.01))
        XCTAssertTrue(b.hold("o", at: t0 + 0.02))
        XCTAssertTrue(b.hold("n", at: t0 + 0.03))
        XCTAssertEqual(b.drain(at: t0 + 0.05), ["m", "o", "n"])
        XCTAssertNil(b.openedAt, "collecting ends with the replay")
        XCTAssertFalse(b.hold("x", at: t0 + 0.06))
    }

    func testKeysAreDroppedWhenTheFieldIsNotReadyInTime() {
        var b = TypeAheadBuffer<String>()
        b.open(at: t0)
        XCTAssertTrue(b.hold("a", at: t0 + 0.01))
        XCTAssertEqual(b.drain(at: t0 + TypeAheadBuffer<String>.window + 0.01), [], "they went to the app behind")
        b.open(at: t0)
        XCTAssertFalse(b.hold("late", at: t0 + 0.3), "past the window a key goes on as it would have")
        XCTAssertNil(b.openedAt)
    }

    func testTheBufferHoldsSixteenKeys() {
        var b = TypeAheadBuffer<Int>()
        b.open(at: t0)
        let taken = (0..<20).map { b.hold($0, at: t0 + 0.01) }
        XCTAssertEqual(taken.filter { $0 }.count, 16)
        XCTAssertEqual(b.drain(at: t0 + 0.02), Array(0..<16))
    }

    func testClosingDropsWhatWasHeld() {
        var b = TypeAheadBuffer<Int>()
        b.open(at: t0)
        _ = b.hold(1, at: t0)
        b.close()
        XCTAssertEqual(b.drain(at: t0), [])
    }

    // MARK: The panel

    private func panelController(recorder: LatencyRecorder? = nil) -> PanelController {
        _ = NSApplication.shared
        let c = LauncherController(theme: .fallback, visibleRows: 9, scale: 2,
                                   pipeline: QueryPipeline(providers: [SampleProvider()]), actions: ActionRegistry(),
                                   icons: IconCache(renderer: { i, p in syntheticIcon(i, p) }), actionHost: RecordingHost())
        return PanelController(launcher: c, theme: .fallback, recorder: recorder)
    }

    private func key(_ chars: String, ignoring: String, _ flags: NSEvent.ModifierFlags, at time: TimeInterval,
                     window: Int) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time,
                                       windowNumber: window, context: nil, characters: chars,
                                       charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: 1))
    }

    /// Every key-down passes the panel's filter: without a show nothing is armed or held, so a
    /// key goes on exactly as it came (the usual keystroke pays two checks).
    func testWithoutAShowTheFilterPassesKeysAsTheyCame() throws {
        let p = panelController()
        let e = try key("ß", ignoring: "s", [.option], at: ProcessInfo.processInfo.systemUptime, window: p.panel.windowNumber)
        XCTAssertTrue(p.filterKeyDown(e) === e)
        XCTAssertFalse(p.firstKey.isArmed)
        XCTAssertNil(p.typeAhead.openedAt)
    }

    /// Armed (as a hotkey show arms it), the panel's normalization rewrites "ß" to "s" and
    /// counts it in the timing log's counters.
    func testThePanelRewritesAndCountsTheFirstKey() throws {
        let recorder = LatencyRecorder()
        let p = panelController(recorder: recorder)
        let now = ProcessInfo.processInfo.systemUptime
        var n = FirstKeyNormalizer()
        n.arm(hotkeyModifiers: p.hotkeyModifiers, held: [.option], at: now)
        p.firstKey = n
        let out = p.normalized(try key("ß", ignoring: "s", [.option], at: now + 0.02, window: p.panel.windowNumber))
        XCTAssertEqual(out.characters, "s")
        XCTAssertFalse(out.modifierFlags.contains(.option))
        XCTAssertEqual(recorder.counts["firstKeyRewritten"], 1)
        let chord = p.normalized(try key("ˆ", ignoring: "i", [.option, .command], at: now + 0.03, window: p.panel.windowNumber))
        XCTAssertEqual(chord.characters, "ˆ", "⌥⌘I is left for the chord table")
        XCTAssertEqual(recorder.counts["firstKeyRewritten"], 1)
    }

    /// A flags change reaching the panel with Option up disarms it.
    func testTheFlagsChangeThroughThePanelDisarms() throws {
        let p = panelController()
        var n = FirstKeyNormalizer()
        n.arm(hotkeyModifiers: [.option], held: [.option], at: ProcessInfo.processInfo.systemUptime)
        p.firstKey = n
        let flags = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: p.panel.windowNumber, context: nil, characters: "",
                                                   charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58))
        p.panel.flagsDidChange?(flags.modifierFlags)
        XCTAssertFalse(p.firstKey.isArmed)
    }

    /// Before the field is ready, keys are held, except during a hold of the shortcut (Instant
    /// Send decides the panel then).
    func testKeysAreHeldWhileTheFieldIsNotReadyButNotDuringAHold() throws {
        let p = panelController()
        let now = ProcessInfo.processInfo.systemUptime
        var b = TypeAheadBuffer<NSEvent>()
        b.open(at: now)
        p.typeAhead = b
        let w = p.panel.windowNumber
        XCTAssertNil(p.filterKeyDown(try key("m", ignoring: "m", [], at: now + 0.01, window: w)), "held: the panel is not key")
        XCTAssertNil(p.filterKeyDown(try key("o", ignoring: "o", [], at: now + 0.02, window: w)))
        XCTAssertEqual(p.typeAhead.held.map(\.characters), ["m", "o"])
        p.isHolding = { true }
        let during = try key("x", ignoring: "x", [], at: now + 0.03, window: w)
        XCTAssertTrue(p.filterKeyDown(during) === during, "a key during a hold is not type-ahead")
        XCTAssertEqual(p.typeAhead.held.count, 2)
    }

    /// The design's "no global monitor": first-keystroke safety sees only the panel's own events
    /// (`LauncherPanel.sendEvent`), so it needs no Accessibility permission and reads no other
    /// app's keys. Nothing in the app installs a global monitor.
    func testNoGlobalEventMonitorIsInstalled() throws {
        let sources = packageRoot.appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var swift = 0
        for case let url as URL in files where url.pathExtension == "swift" {
            swift += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertFalse(text.contains("addGlobalMonitorForEvents"), url.lastPathComponent)
        }
        XCTAssertGreaterThan(swift, 20, "the sources were found")
    }
}
