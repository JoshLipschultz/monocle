import AppKit
import CoreGraphics

/// Drives the real panel with no user input and writes one JSON report.
/// It calls the same functions the hotkey handler calls and types by sending
/// in-process key-down events through the panel's sendEvent; nothing is posted to
/// the system, so it says nothing about the window server routing physical
/// keystrokes (see README, "What the self-test cannot prove").
@MainActor
final class SelfTest {
    /// 40 steps; "<" is a backspace. Visits "", 1-, 2-, 3-, 4- and 8-letter queries.
    static let script = Array("s<saf<<<xc<<term<<<<ps<<e<re<<calc<endar")
    /// Shows fired back to back (8-20 ms after the previous hide): the best case.
    /// MONOCLE_QUICK=1: a fraction of the samples, for checking that the run works at all.
    static let quick = ProcessInfo.processInfo.environment["MONOCLE_QUICK"] != nil
    static let burstShowCycles = quick ? 30 : 200
    /// Shows after an idle pause: the headline figure.
    static let idleShowCycles = quick ? 8 : 60
    static let idleGapSeconds = (1.0, 1.5)
    static let typingRepeats = quick ? 1 : 5
    /// Gap before each keystroke of the paced passes (about 8 characters a second).
    static let typingGapMs = (100.0, 150.0)
    static let selectionMoves = 200
    /// ANSI virtual key codes for the script's letters; 51 is Delete.
    static let keyCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "x": 7, "c": 8, "e": 14, "r": 15, "t": 17, "p": 35, "l": 37, "n": 45, "m": 46,
    ]

    enum InputPath: String {
        /// NSEvent key-down through panel.sendEvent: keyDown, key bindings, input context, insertText.
        case keyEvent = "key_event"
        /// insertText / deleteBackward called on the field editor directly.
        case fieldEditor = "field_editor"
    }

    private let c: LauncherController
    private let metrics: Metrics
    private let facts: StartupFacts
    private let registration: Hotkey.Registration
    private let reregisterStatus: OSStatus?
    private let outPath: String
    private let myPID = ProcessInfo.processInfo.processIdentifier
    private var rng = SeededRandom(seed: 0x4D4F_4E4F_434C_4531)
    private var inputPath = InputPath.keyEvent
    private var lastBecameActive = 0.0
    private var lastOtherAppActivated = 0.0
    // Activation traffic during the warm show cycles. If focus model (a) is truly
    // non-activating these stay at zero even though NSApp.isActive reads true.
    private var didBecomeActiveCount = 0
    private var workspaceActivatedMonocleCount = 0
    private var workspaceDeactivatedOtherCount = 0
    private var observers: [NSObjectProtocol] = []
    private var frameTimeouts = 0
    private var counts: [String: Int] = [:]
    private var activationMisses = 0
    /// Times the panel was not in the state the script left it in (should stay 0).
    private var stateResyncs = 0

    init(controller: LauncherController, metrics: Metrics, facts: StartupFacts,
         registration: Hotkey.Registration, reregisterStatus: OSStatus?, outPath: String) {
        self.c = controller
        self.metrics = metrics
        self.facts = facts
        self.registration = registration
        self.reregisterStatus = reregisterStatus
        self.outPath = outPath
    }

    private func sleep(ms: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(ms * 1_000_000))
    }

    private func frontmostPID() -> pid_t {
        NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
    }

    private func frames(_ n: Int) async {
        for _ in 0..<n { _ = await c.frames.nextFrame() }
    }

    private func bump(_ key: String, _ cond: Bool) {
        if cond { counts[key, default: 0] += 1 }
    }

    // MARK: Show / hide cycles

    /// One show and hide through the function the hotkey handler calls.
    /// Returns the focus state before, while shown and after.
    private func showCycle(counted: Bool) async -> (before: FocusSnapshot, shown: FocusSnapshot, hidden: FocusSnapshot) {
        if c.panel.isVisible {
            // Something other than the script left the panel up; start the cycle from hidden.
            stateResyncs += 1
            c.hide(handBack: true)
            await sleep(ms: 20)
        }
        let before = c.focusSnapshot()
        let entry = nowSeconds()
        c.toggle(handlerEntry: entry)
        if await c.frames.nextFrame() == nil { frameTimeouts += 1 }
        if c.focusModel == .activating {
            let deadline = nowSeconds() + 0.15
            while lastBecameActive <= entry && nowSeconds() < deadline { await sleep(ms: 1) }
            if lastBecameActive > entry {
                metrics.record("show.handler_to_app_active", from: entry, to: lastBecameActive)
            } else if counted {
                activationMisses += 1
            }
        }
        let shown = c.focusSnapshot()
        if !shown.panelVisible {
            stateResyncs += 1
            c.show(handlerEntry: nowSeconds())
        }
        if counted {
            bump("shown_panel_visible", shown.panelVisible)
            bump("shown_panel_is_key_window", shown.panelIsKey)
            bump("shown_field_editor_is_first_responder", shown.fieldEditorIsFirstResponder)
            bump("shown_nsapp_is_active", shown.appIsActive)
            bump("shown_frontmost_app_unchanged", shown.frontmostPID == before.frontmostPID)
            bump("shown_frontmost_app_is_monocle", shown.frontmostPID == myPID)
            bump("shown_previous_app_still_reports_active",
                 shown.frontmostPID == before.frontmostPID && shown.frontmostReportsActive)
            bump("shown_menu_bar_owner_unchanged", shown.menuBarOwnerPID == before.menuBarOwnerPID)
            bump("shown_with_all_rows", c.rows.count == min(MatchEngine.topK, facts.appCount) && c.listRowsFit)
        }

        let hideEntry = nowSeconds()
        c.toggle(handlerEntry: hideEntry)
        if c.focusModel == .activating && before.frontmostPID != myPID {
            let deadline = nowSeconds() + 0.2
            while frontmostPID() != before.frontmostPID && nowSeconds() < deadline { await sleep(ms: 1) }
            if lastOtherAppActivated > hideEntry {
                metrics.record("hide.to_previous_app_frontmost", from: hideEntry, to: lastOtherAppActivated)
            }
        }
        await sleep(ms: 8)
        let hidden = c.focusSnapshot()
        if counted {
            bump("hidden_panel_not_visible", !hidden.panelVisible)
            bump("hidden_frontmost_app_restored", hidden.frontmostPID == before.frontmostPID)
            bump("hidden_nsapp_not_active", !hidden.appIsActive)
        }
        return (before, shown, hidden)
    }

    // MARK: Typing

    /// One scripted step through the chosen input path. True when the text-change
    /// pipeline ran exactly once, synchronously, and the field holds `expected`.
    private func typeStep(_ ch: Character, expected: String) -> Bool {
        let before = c.textChangeCount
        let sent: Bool
        switch inputPath {
        case .keyEvent:
            sent = ch == "<" ? c.typeThroughKeyEvent(characters: "\u{7F}", keyCode: 51)
                             : c.typeThroughKeyEvent(characters: String(ch), keyCode: SelfTest.keyCodes[ch] ?? 0)
        case .fieldEditor:
            sent = ch == "<" ? c.backspaceThroughFieldEditor() : c.typeThroughFieldEditor(String(ch))
        }
        c.insertCallStart = nil
        return sent && c.textChangeCount == before + 1 && c.field.stringValue == expected
    }

    private func resetQuery() async {
        let was = metrics.enabled
        metrics.enabled = false
        c.field.stringValue = ""
        c.runQuery("", record: false)
        _ = await c.frames.nextFrame()
        metrics.enabled = was
    }

    /// Types the script once. `gapMs` nil: one step per display frame. Otherwise an
    /// idle pause of that length before every step. Returns the steps that failed
    /// on the chosen path (and were then set directly so the script stays in step).
    private func typeScript(record: Bool, gapMs: (Double, Double)?) async -> Int {
        var failures = 0
        var expected = ""
        for ch in SelfTest.script {
            if ch == "<" { expected.removeLast() } else { expected.append(ch) }
            if let gapMs { await sleep(ms: rng.uniform(gapMs.0, gapMs.1)) }
            metrics.enabled = record
            if !typeStep(ch, expected: expected) {
                failures += 1
                metrics.enabled = false
                c.setTextDirectly(expected)
            }
            metrics.enabled = false
            if gapMs == nil, await c.frames.nextFrame() == nil { frameTimeouts += 1 }
        }
        await resetQuery()
        return failures
    }

    // MARK: Run

    func run() async {
        // A hung run must not block the matrix.
        let watchdog = DispatchSource.makeTimerSource(queue: .global())
        watchdog.schedule(deadline: .now() + 480)
        watchdog.setEventHandler {
            logLine("self-test watchdog fired after 480 s; exiting with status 3")
            exit(3)
        }
        watchdog.resume()

        c.suppressAutoHide = true
        c.launchEnabled = false
        c.scriptedInputOnly = true
        let myPID = self.myPID
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
                let t = nowSeconds()
                MainActor.assumeIsolated {
                    self?.lastBecameActive = t
                    self?.didBecomeActiveCount += 1
                }
            })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: nil) { [weak self] note in
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated { if pid != myPID { self?.workspaceDeactivatedOtherCount += 1 } }
            })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { [weak self] note in
                let t = nowSeconds()
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated {
                    if pid == myPID { self?.workspaceActivatedMonocleCount += 1 } else { self?.lastOtherAppActivated = t }
                }
            })

        var report: [String: Any] = [:]
        var notes: [String] = []
        var failures: [String] = []
        let loadAtStart = loadAverages()
        report["config"] = [
            "focus": c.focusModel.rawValue, "focus_title": c.focusModel.title,
            "list": c.listKind.rawValue, "list_title": c.listKind.title,
            "theme": c.style.theme.name, "material": c.style.theme.material ?? "none",
            "quick": SelfTest.quick,
        ]
        if SelfTest.quick { notes.append("MONOCLE_QUICK run: fewer samples than the full self-test; not comparable") }
        var hotkey = registration.json
        if let reregisterStatus { hotkey["reregister_same_object_osstatus"] = Int(reregisterStatus) }
        hotkey["released_for_scripted_run"] = true
        hotkey["validation_of_saved_values"] = SelfTest.checkHotkeyValidation(&failures)
        report["hotkey"] = hotkey
        report["startup"] = [
            "process_start_to_ready_ms": facts.readyMs ?? -1,
            "process_start_to_main_ms": facts.mainEntryMs ?? -1,
            "process_start_to_did_finish_launching_ms": facts.didFinishMs ?? -1,
            "app_index_ms": facts.indexMs, "panel_build_ms": facts.controllerMs,
            "hotkey_and_status_item_ms": facts.hotkeyAndStatusMs,
            "apps": facts.appCount, "themes_dir": facts.themesDirectory,
        ]

        await c.icons.waitUntilComplete()
        let memAfterIcons = ProcessFacts.memoryMB()
        report["icons"] = ["prerender_ms": c.icons.lastRenderMs, "pixel_size": c.icons.pixelSize,
                           "ready": c.icons.images.filter { $0 != nil }.count]

        // 1. Engine cross-check against the plain DP oracle, every scripted query state.
        var states = Set<String>()
        var text = ""
        for ch in SelfTest.script {
            if ch == "<" { text.removeLast() } else { text.append(ch) }
            states.insert(text)
        }
        var mismatches = 0
        var hits: [Hit] = []
        for q in states.sorted() {
            let n = c.engine.query(q, into: &hits)
            let want = c.engine.oracle(q)
            if n != want.matches || hits != want.hits { mismatches += 1 }
        }
        report["engine_crosscheck"] = ["query_states": states.count, "entries": facts.appCount, "mismatches": mismatches]
        if mismatches > 0 { failures.append("engine differs from the oracle") }

        // 2. Environment the timings depend on.
        // A locked screen or sleeping display voids the run: no frame callbacks, and
        // the panel cannot become key. Sampled at the start and after every phase.
        var sawLocked = false, sawAsleep = false
        func sampleScreen() {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            if (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false { sawLocked = true }
            if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { sawAsleep = true }
        }
        sampleScreen()
        if sawLocked || sawAsleep {
            logLine("self-test not run: the screen is locked or the display is asleep; exiting with status 5")
            exit(5)
        }

        // 3. Show / hide cycles through the hotkey code path.
        // The cold first show is reported on its own and is in no percentile; nor is its hide.
        metrics.prefix = "cold."
        let cold = await showCycle(counted: false)
        var firstCycle: [String: Any] = [
            "before_show": cold.before.json, "shown": cold.shown.json, "hidden": cold.hidden.json,
            "rows_at_first_show": min(MatchEngine.topK, facts.appCount),
        ]
        var coldMs: [String: Double] = [:]
        for (name, s) in metrics.summary() where name.hasPrefix("cold.") {
            coldMs[String(name.dropFirst(5))] = s["max"] ?? -1
        }
        firstCycle["first_show_ms"] = coldMs
        metrics.reset()
        didBecomeActiveCount = 0
        workspaceActivatedMonocleCount = 0
        workspaceDeactivatedOtherCount = 0
        let fallbacksBeforeCycles = c.activationFallbacks
        let handBacksBeforeCycles = c.strandedHandBacks

        // Back to back: the next show comes 8-20 ms after the hide. Best case.
        metrics.prefix = "burst."
        for _ in 0..<SelfTest.burstShowCycles { _ = await showCycle(counted: true) }
        sampleScreen()
        // After an idle pause, as in use (though real pauses are minutes, not a second).
        metrics.prefix = ""
        for _ in 0..<SelfTest.idleShowCycles {
            await sleep(ms: rng.uniform(SelfTest.idleGapSeconds.0, SelfTest.idleGapSeconds.1) * 1000)
            _ = await showCycle(counted: true)
        }
        let cycles = SelfTest.burstShowCycles + SelfTest.idleShowCycles
        var focus: [String: Any] = [
            "cycles": cycles, "burst_cycles": SelfTest.burstShowCycles, "idle_cycles": SelfTest.idleShowCycles,
            "idle_gap_seconds": [SelfTest.idleGapSeconds.0, SelfTest.idleGapSeconds.1], "first_cycle": firstCycle,
        ]
        for key in ["shown_panel_visible", "shown_panel_is_key_window", "shown_field_editor_is_first_responder",
                    "shown_nsapp_is_active", "shown_frontmost_app_unchanged", "shown_frontmost_app_is_monocle",
                    "shown_previous_app_still_reports_active", "shown_menu_bar_owner_unchanged", "shown_with_all_rows",
                    "hidden_panel_not_visible", "hidden_frontmost_app_restored", "hidden_nsapp_not_active"] {
            focus[key] = counts[key] ?? 0
        }
        focus["nsapplication_did_become_active_notifications"] = didBecomeActiveCount
        focus["workspace_did_activate_monocle_notifications"] = workspaceActivatedMonocleCount
        focus["workspace_did_deactivate_other_app_notifications"] = workspaceDeactivatedOtherCount
        // Focus (b) only: shows where no didBecomeActive arrived within 150 ms, shows the
        // controller re-showed through the non-activating panel, and dismissals after
        // which it had to hand activation back a second time.
        focus["activation_misses"] = activationMisses
        focus["activation_fallbacks_to_nonactivating_panel"] = c.activationFallbacks - fallbacksBeforeCycles
        focus["stranded_hand_backs"] = c.strandedHandBacks - handBacksBeforeCycles
        focus["frontmost_app_at_start"] = cold.before.frontmostBundleID
        report["focus_evidence"] = focus
        if (counts["shown_with_all_rows"] ?? 0) != cycles { failures.append("a show cycle did not have all rows in place") }
        if (counts["shown_panel_is_key_window"] ?? 0) != cycles { notes.append("the panel was not key in every show cycle") }
        if activationMisses > 0 {
            notes.append("focus b: activation was not granted (no didBecomeActive within 150 ms) on \(activationMisses) of \(cycles) "
                + "shows, with \(cold.before.frontmostBundleID) frontmost at the start; those shows were carried by the "
                + "non-activating panel, so this cell's timings are largely of that fallback, not of model b")
        }

        // 4. Typing. The panel stays up; nothing in this phase's show or hide is recorded.
        sampleScreen()
        metrics.enabled = false
        if c.panel.isVisible { stateResyncs += 1 } else { c.toggle(handlerEntry: nowSeconds()) }
        _ = await c.frames.nextFrame()
        await sleep(ms: 250)  // past focus (b)'s activation grace, so a fallback has happened by now
        let typingFocus = c.focusSnapshot()

        // Display refresh as the panel's display link reports it.
        var stamps: [Double] = []
        var linkDuration = 0.0
        for _ in 0..<120 {
            if let f = await c.frames.nextFrame() {
                stamps.append(f.timestamp)
                linkDuration = f.duration
            }
        }
        let deltas = zip(stamps.dropFirst(), stamps).map { ($0 - $1) * 1000 }
        let screen = c.panel.screen ?? NSScreen.main

        // The input path is chosen once, in the unrecorded warm-up, and never mixed.
        var warmupKeyEventFailures = await typeScript(record: false, gapMs: nil)
        if warmupKeyEventFailures > 0 {
            inputPath = .fieldEditor
            notes.append("in-process key events did not drive the field (\(warmupKeyEventFailures) of \(SelfTest.script.count) "
                + "warm-up steps); typing went through the field editor's insertText instead, so key-down dispatch is not in the keystroke figures")
            if await typeScript(record: false, gapMs: nil) > 0 { warmupKeyEventFailures = -1 }
        }
        var burstFailures = 0, pacedFailures = 0
        metrics.prefix = "burst."
        for _ in 0..<SelfTest.typingRepeats { burstFailures += await typeScript(record: true, gapMs: nil) }
        metrics.prefix = ""
        for _ in 0..<SelfTest.typingRepeats { pacedFailures += await typeScript(record: true, gapMs: SelfTest.typingGapMs) }
        let steps = SelfTest.script.count * SelfTest.typingRepeats
        report["typing"] = [
            "script": String(SelfTest.script), "steps_per_pass": SelfTest.script.count,
            "input_path": inputPath.rawValue,
            "warmup_passes_not_recorded": 1,
            "paced_passes": SelfTest.typingRepeats, "paced_gap_ms": [SelfTest.typingGapMs.0, SelfTest.typingGapMs.1],
            "paced_steps": steps, "paced_steps_failed_on_input_path": pacedFailures,
            "burst_passes": SelfTest.typingRepeats, "burst_steps": steps, "burst_steps_failed_on_input_path": burstFailures,
            "focus_while_typing": typingFocus.json,
        ]
        if burstFailures + pacedFailures > 0 { failures.append("typed steps failed on the chosen input path") }

        // 5. Selection movement with ten rows showing, through doCommand(by:), one per frame.
        sampleScreen()
        metrics.enabled = true
        for i in 0..<SelfTest.selectionMoves {
            let down = (i / 9) % 2 == 0
            _ = c.commandThroughFieldEditor(down ? #selector(NSResponder.moveDown(_:)) : #selector(NSResponder.moveUp(_:)))
            if await c.frames.nextFrame() == nil { frameTimeouts += 1 }
        }
        metrics.enabled = false

        // 6. Was the list really redrawn by the end of the timed interval?
        report["list_redraw_check"] = await checkListRedraw(&failures)

        c.toggle(handlerEntry: nowSeconds())
        await sleep(ms: 300)
        let memEnd = ProcessFacts.memoryMB()
        // Idle figure for SPEC 3 row 6: panel hidden, nothing happening for three seconds.
        await sleep(ms: 3000)
        let memIdle = ProcessFacts.memoryMB()
        report["memory_mb"] = [
            "resident_at_ready": facts.memoryAtReady.resident, "footprint_at_ready": facts.memoryAtReady.footprint,
            "resident_after_icons": memAfterIcons.resident, "footprint_after_icons": memAfterIcons.footprint,
            "resident_at_end": memEnd.resident, "footprint_at_end": memEnd.footprint,
            "resident_idle_3s_after_hide": memIdle.resident, "footprint_idle_3s_after_hide": memIdle.footprint,
        ]
        report["intervals_ms"] = metrics.summary()
        report["list_diagnostics"] = c.listDiagnostics  // before the switching check replaces the list

        // 7. Behaviour checks, nothing recorded.
        report["key_handling_checks"] = await checkKeyHandling(&failures)
        let switching = await checkRuntimeSwitching()
        report["runtime_switching"] = switching.json
        if !switching.ok { failures.append("runtime switching check failed; see runtime_switching") }
        report["focus_b_checks"] = await checkFocusB(&failures)

        sampleScreen()
        if sawLocked { failures.append("the screen was locked during the run; this cell is void") }
        if sawAsleep { failures.append("the main display was asleep during the run; this cell is void") }
        report["display"] = [
            "frame_interval_ms_between_callbacks": Stats.summarize(deltas),
            "display_link_duration_ms": linkDuration * 1000,
            "screen_max_fps": screen?.maximumFramesPerSecond ?? 0,
            "screen_min_refresh_interval_ms": (screen?.minimumRefreshInterval ?? 0) * 1000,
            "screen_max_refresh_interval_ms": (screen?.maximumRefreshInterval ?? 0) * 1000,
            "backing_scale": Double(c.scale),
            "screen_locked": sawLocked,
            "display_asleep": sawAsleep,
        ]
        report["load_average"] = ["at_start": loadAtStart, "at_end": loadAverages()]
        // Input the script did not send, dropped by the panel. A key-down here is a
        // real key press that reached the panel while the test had it up.
        report["foreign_input"] = [
            "key_downs": c.foreignKeyDowns, "events_recorded": c.foreignInput.count, "events": c.foreignInput,
            "panel_state_resyncs": stateResyncs,
        ]
        if c.foreignKeyDowns > 0 || !c.foreignInput.isEmpty {
            notes.append("\(c.foreignInput.count) input events that the script did not send reached the panel "
                + "(\(c.foreignKeyDowns) key-downs): someone was using the Mac. They were dropped, but the machine was not idle")
        }
        if stateResyncs > 0 { notes.append("the panel was not in the state the script left it in \(stateResyncs) time(s)") }
        report["frame_wait_timeouts"] = frameTimeouts + c.frames.timeouts
        if frameTimeouts + c.frames.timeouts > 0 {
            notes.append("some display-link callbacks timed out; frame-based intervals have fewer samples")
        }
        report["failures"] = failures
        report["notes"] = notes
        report["os"] = ProcessInfo.processInfo.operatingSystemVersionString

        var status: Int32 = failures.isEmpty ? 0 : 1
        for f in failures { logLine("self-test FAILED: \(f)") }
        do {
            try writeJSON(report, to: outPath)
            logLine("self-test report written to \(outPath)")
        } catch {
            logLine("could not write \(outPath): \(error)")
            status = 1
        }
        for o in observers { NotificationCenter.default.removeObserver(o) }
        watchdog.cancel()
        exit(status)
    }
}

// MARK: - Behaviour checks (run after the timed sections, nothing recorded)

extension SelfTest {
    /// The saved-hotkey validation as a pure function, with injected values: the
    /// preferences domain is never written.
    fileprivate static func checkHotkeyValidation(_ failures: inout [String]) -> [[String: Any]] {
        let optionSpace = Hotkey.Chord.optionSpace
        let cases: [(code: Int?, mods: Int?, want: Hotkey.Chord, refused: Bool)] = [
            (nil, nil, optionSpace, false),
            (49, 2304, Hotkey.Chord(keyCode: 49, modifiers: 2304), false),
            (-1, 2048, optionSpace, true),      // used to trap in UInt32(_:)
            (49, -5, optionSpace, true),
            (49, 0, optionSpace, true),         // a bare key, taken system-wide
            (49, 512, optionSpace, true),       // Shift only
            (49, 1 << 20, optionSpace, true),
            (4096, 2048, optionSpace, true),
        ]
        var out: [[String: Any]] = []
        for k in cases {
            let got = Hotkey.Chord.fromStored(keyCode: k.code.map { NSNumber(value: $0) }, modifiers: k.mods.map { NSNumber(value: $0) })
            let ok = got.chord == k.want && (got.problem != nil) == k.refused
            if !ok { failures.append("hotkey validation: unexpected result for keyCode \(String(describing: k.code)), modifiers \(String(describing: k.mods))") }
            out.append(["key_code": k.code.map { $0 as Any } ?? "unset", "modifiers": k.mods.map { $0 as Any } ?? "unset",
                        "chord_used": got.chord.description,
                        "refused": got.problem != nil, "ok": ok])
        }
        return out
    }

    private func showForCheck() async {
        if !c.panel.isVisible { c.show(handlerEntry: nowSeconds()) }
        _ = await c.frames.nextFrame()
        if c.focusModel == .activating {
            // Either the activation is granted, or the grace period passes and the
            // controller re-shows through the non-activating panel.
            let deadline = nowSeconds() + 0.3
            while !c.panel.isKeyWindow && nowSeconds() < deadline { await sleep(ms: 1) }
            await sleep(ms: 20)
        }
    }

    /// Renders the list's layer tree straight after a typed update returns and again
    /// three frames later. If anything (SwiftUI in particular) had put off its
    /// redraw past the timed interval, the two pictures would differ. Also covers
    /// a show that follows a reset made while the panel was hidden.
    fileprivate func checkListRedraw(_ failures: inout [String]) async -> [String: Any] {
        var checked = 0, staleAtFlush = 0, unchangedByUpdate = 0, typedFailures = 0
        await resetQuery()
        await frames(3)
        let emptyReference = c.listPixels()
        var expected = ""
        for ch in "sa<f<<x<calc<<<<" {
            if ch == "<" { expected.removeLast() } else { expected.append(ch) }
            let before = c.listPixels()
            if !typeStep(ch, expected: expected) {
                typedFailures += 1
                c.setTextDirectly(expected)
            }
            let atFlush = c.listPixels()
            await frames(3)
            let settled = c.listPixels()
            checked += 1
            if atFlush != settled { staleAtFlush += 1 }
            if atFlush == before { unchangedByUpdate += 1 }
        }
        // Type, hide (the query is reset while hidden), show again.
        _ = typeStep("s", expected: "s")
        await frames(2)
        let typedPicture = c.listPixels()
        c.hide(handBack: true)
        await sleep(ms: 80)
        c.show(handlerEntry: nowSeconds())
        let atShow = c.listPixels()
        await frames(3)
        let settledAfterShow = c.listPixels()
        if c.focusModel == .activating {
            let deadline = nowSeconds() + 0.3
            while !c.panel.isKeyWindow && nowSeconds() < deadline { await sleep(ms: 1) }
        }
        let showCurrent = atShow == settledAfterShow
        let showIsEmptyQuery = settledAfterShow == emptyReference && typedPicture != emptyReference
        let ok = emptyReference != nil && staleAtFlush == 0 && unchangedByUpdate == 0 && typedFailures == 0
            && showCurrent && showIsEmptyQuery
        if !ok { failures.append("list redraw check failed; see list_redraw_check") }
        return [
            "ok": ok, "updates_checked": checked,
            "updates_whose_picture_changed_after_the_flush": staleAtFlush,
            "updates_that_did_not_change_the_picture": unchangedByUpdate,
            "show_after_hidden_reset_already_current_when_show_returned": showCurrent,
            "show_after_hidden_reset_shows_the_empty_query_rows": showIsEmptyQuery,
            "method": "CALayer.render(in:) of the list view at 1x, compared byte for byte",
        ]
    }

    /// Tab must not select the query; Command-digit must work with Caps Lock on and from the keypad.
    fileprivate func checkKeyHandling(_ failures: inout [String]) async -> [String: Any] {
        await showForCheck()
        let typedS = typeStep("s", expected: "s")
        _ = c.commandThroughFieldEditor(#selector(NSResponder.insertTab(_:)))
        let afterTab = typeStep("a", expected: "sa")
        _ = c.commandThroughFieldEditor(#selector(NSResponder.insertBacktab(_:)))
        let afterBacktab = typeStep("f", expected: "saf")
        let tabOK = typedS && afterTab && afterBacktab

        // Launching is disabled, so "handled and the panel closed" is the observable result.
        func commandDigit(_ flags: NSEvent.ModifierFlags, keyCode: UInt16) async -> Bool {
            await showForCheck()
            let handled = c.commandKeyForTest("2", keyCode: keyCode, extraFlags: flags)
            let closed = !c.panel.isVisible
            await sleep(ms: 60)
            return handled && closed
        }
        let plain = await commandDigit([], keyCode: 19)
        let capsLock = await commandDigit(.capsLock, keyCode: 19)
        let keypad = await commandDigit(.numericPad, keyCode: 84)
        let withOption = await commandDigit(.option, keyCode: 19)  // a different chord: must not launch
        if c.panel.isVisible { c.hide(handBack: true) }
        await sleep(ms: 60)
        let ok = tabOK && plain && capsLock && keypad && !withOption
        if !ok { failures.append("key handling check failed; see key_handling_checks") }
        return [
            "ok": ok, "tab_and_shift_tab_leave_the_query_alone": tabOK, "command_digit": plain,
            "command_digit_with_caps_lock": capsLock, "command_digit_from_numeric_keypad": keypad,
            "option_command_digit_ignored": !withOption,
        ]
    }

    /// Exercises what the status-item submenus call: every list and both focus
    /// models swapped in a running process, each followed by a show and a typed query.
    fileprivate func checkRuntimeSwitching() async -> (ok: Bool, json: [String: Any]) {
        let originalList = c.listKind, originalFocus = c.focusModel
        var steps: [[String: Any]] = []
        var allOK = true

        func probe(_ label: String) async {
            let fallbacksBefore = c.activationFallbacks
            await showForCheck()
            let typed = typeStep("s", expected: "s") && typeStep("a", expected: "sa")
            _ = await c.frames.nextFrame()
            let snap = c.focusSnapshot()
            let nonActivatingMask = c.panel.styleMask.contains(.nonactivatingPanel)
            // Under focus (b) the non-activating panel is right only as the fallback for an activation that was not granted.
            let rightPanel = nonActivatingMask == (c.focusModel == .nonActivating)
                || (c.focusModel == .activating && c.activationFallbacks > fallbacksBefore)
            let ok = typed && !c.rows.isEmpty && c.listRowsFit
                && snap.panelVisible && snap.panelIsKey && snap.fieldEditorIsFirstResponder
                && rightPanel
                && (c.renderPNG()?.count ?? 0) > 1000
            if !ok { allOK = false }
            steps.append([
                "step": label, "ok": ok, "list": c.listKind.rawValue, "focus": c.focusModel.rawValue,
                "rows": c.rows.count, "typed": typed, "input_path": inputPath.rawValue,
                "panel_is_key_window": snap.panelIsKey, "nonactivating_style_mask": nonActivatingMask,
                "activation_fallback_used": c.activationFallbacks > fallbacksBefore,
                "frontmost_is_monocle": snap.frontmostPID == myPID,
            ])
            c.hide(handBack: true)
            await sleep(ms: 60)
        }

        for kind in ListKind.allCases.filter({ $0 != originalList }) + [originalList] {
            c.setList(kind)
            await probe("setList(\(kind.rawValue))")
        }
        let other: FocusModel = originalFocus == .nonActivating ? .activating : .nonActivating
        for model in [other, originalFocus] {
            c.setFocusModel(model)
            await probe("setFocusModel(\(model.rawValue))")
        }
        return (allOK, ["ok": allOK, "steps": steps])
    }

    /// Focus model (b)'s two failure modes, provoked in-process:
    /// 1. activation is not granted (simulated: the panel is ordered front without
    ///    activating, which is what a declined NSApp.activate() leaves) - the show
    ///    must end up key and typeable through the non-activating panel;
    /// 2. a dismiss that hands nothing back (Return with nothing coming forward,
    ///    losing key status) - Monocle must not stay the active app with no window.
    fileprivate func checkFocusB(_ failures: inout [String]) async -> [String: Any] {
        let original = c.focusModel
        c.setFocusModel(.activating)
        await sleep(ms: 100)
        let other = frontmostPID()

        let fallbacksBefore = c.activationFallbacks
        c.simulateActivationRefusal = true
        c.show(handlerEntry: nowSeconds())
        _ = await c.frames.nextFrame()
        let early = c.focusSnapshot()
        await sleep(ms: LauncherController.activationGrace * 1000 + 150)
        c.simulateActivationRefusal = false
        let late = c.focusSnapshot()
        let typed = typeStep("s", expected: "s")
        let viaNonActivating = c.panel.styleMask.contains(.nonactivatingPanel)
        let refusalOK = !early.panelIsKey && late.panelVisible && late.panelIsKey && late.fieldEditorIsFirstResponder
            && typed && viaNonActivating && c.activationFallbacks == fallbacksBefore + 1
        c.hide(handBack: true)
        // The next show must start from the activating panel again.
        let backToActivatingPanel = !c.panel.styleMask.contains(.nonactivatingPanel)
        await sleep(ms: 150)

        func strandedAfter(_ dismiss: () -> Void) async -> [String: Any] {
            await showForCheck()
            let wasActive = frontmostPID() == myPID && NSRunningApplication.current.isActive
            let handBacksBefore = c.strandedHandBacks
            dismiss()
            await sleep(ms: 150)
            let strandedAt150 = frontmostPID() == myPID
            await sleep(ms: 650)
            let front = frontmostPID()
            return [
                // False means the system did not grant the activation, so there was
                // nothing to strand and this run of the check proves nothing.
                "monocle_was_the_active_app_before": wasActive,
                "monocle_still_frontmost_150_ms_after": strandedAt150,
                "monocle_frontmost_800_ms_after": front == myPID,
                "previous_app_frontmost_800_ms_after": front == other,
                "hand_backs_by_the_check": c.strandedHandBacks - handBacksBefore,
                "ok": front != myPID && !c.panel.isVisible,
            ]
        }
        let afterReturn = await strandedAfter { c.launchSelected() }
        let afterLostKey = await strandedAfter { c.dismissForLostKey() }
        c.setFocusModel(original)
        await sleep(ms: 100)

        let ok = refusalOK && backToActivatingPanel && (afterReturn["ok"] as? Bool == true) && (afterLostKey["ok"] as? Bool == true)
        if !ok { failures.append("focus b robustness check failed; see focus_b_checks") }
        return [
            "ok": ok,
            "refused_activation": [
                "ok": refusalOK, "simulated": true,
                "panel_key_one_frame_after_show": early.panelIsKey,
                "panel_key_after_grace": late.panelIsKey,
                "field_editor_first_responder_after_grace": late.fieldEditorIsFirstResponder,
                "shown_through_nonactivating_panel": viaNonActivating, "typed_after_fallback": typed,
                "content_back_in_activating_panel_after_hide": backToActivatingPanel,
            ],
            "return_with_nothing_coming_forward": afterReturn,
            "dismiss_on_lost_key": afterLostKey,
        ]
    }
}

/// Renders the panel once per theme (plus four more states) to PNG, in-process.
@MainActor
final class Snapshotter {
    static let sampleQuery = "sa"
    static let selectedRow = 2
    static let noMatchQuery = "zzqxj"

    private let c: LauncherController
    private let themes: ThemeStore
    private let dir: String

    init(controller: LauncherController, themes: ThemeStore, dir: String) {
        self.c = controller
        self.themes = themes
        self.dir = dir
    }

    private func write(_ name: String) async throws -> Bool {
        _ = await c.frames.nextFrame()
        _ = await c.frames.nextFrame()
        guard let png = c.renderPNG() else {
            logLine("snapshot failed for \(name)")
            return false
        }
        try png.write(to: URL(fileURLWithPath: dir + "/" + name), options: .atomic)
        return true
    }

    func run() async {
        c.suppressAutoHide = true
        c.launchEnabled = false
        c.scriptedInputOnly = true
        var status: Int32 = 0
        var contrast: [String: Any] = [:]
        var md = "# Theme contrast (WCAG 2.x)\n\n"
            + "Computed from the theme files; colours with alpha are composited first. Text pairs need 4.5:1 and fail "
            + "the snapshot run if they miss. The two 3:1 rows (caret, selected-row fill against the window) are "
            + "reported only.\n\n"
            + "For the two System themes the backdrop is a nominal grey (#202020 dark, #E8E8E8 light) under the tint, "
            + "because the real one is whatever the system material produces behind the panel; that has not been "
            + "seen or measured. Rows marked *system* use system colours resolved under the panel's appearance, so "
            + "they follow this Mac's accent colour and contrast settings as they were when this file was written.\n\n"
            + "| Theme | Pair | Ratio | Needs | Result |\n|---|---|---|---|---|\n"
        do {
            try FileManager.default.createDirectory(atPath: dir + "/states", withIntermediateDirectories: true)
            for theme in themes.themes {
                c.apply(theme: theme)
                await c.icons.waitUntilComplete()
                if !c.panel.isVisible { c.show(handlerEntry: nowSeconds()) }
                let stem = theme.slug + "-" + c.listKind.rawValue

                // The standard picture: a two-letter query, third row selected.
                c.setTextForSnapshot(Snapshotter.sampleQuery)
                c.setSelection(min(Snapshotter.selectedRow, max(0, c.rows.count - 1)), record: false)
                if try await !write(stem + ".png") { status = 1 }

                // Icons not ready yet: the placeholder tile in every row.
                c.stripIconsForSnapshot()
                if try await !write("states/" + stem + "-placeholder.png") { status = 1 }

                // Empty field: placeholder text, the first ten apps, first row selected under the box.
                c.setTextForSnapshot("")
                if try await !write("states/" + stem + "-empty.png") { status = 1 }

                // Nothing matches: the search box alone.
                c.setTextForSnapshot(Snapshotter.noMatchQuery)
                if try await !write("states/" + stem + "-nomatch.png") { status = 1 }

                // Long names and paths (truncation), first row selected, query text selected.
                c.setTextForSnapshot(Snapshotter.sampleQuery)
                let icon = c.rows.first?.icon
                c.setRowsForSnapshot([
                    RowModel(app: -1, title: "An Application Whose Name Runs To Well Over Sixty Characters So That The Title Has To Be Truncated",
                             subtitle: "/Applications/Some Vendor/A Deeply Nested Folder/Another Folder/Yet Another One/An Application With A Sixty Character Name For Truncation Tests.app",
                             hint: "\u{2318}1", icon: icon),
                    RowModel(app: -2, title: "Second Application With A Long Name That Also Has To Be Cut Short Before The Shortcut Hint",
                             subtitle: "~/Applications/Second Application With A Long Name That Also Has To Be Cut Short Somewhere In The Middle.app",
                             hint: "\u{2318}2", icon: icon),
                ])
                c.selectAllTextForSnapshot()
                if try await !write("states/" + stem + "-long.png") { status = 1 }
                c.setTextForSnapshot("")

                logLine("snapshots for \(theme.name) (\(c.listKind.rawValue)) written to \(dir)")
                var pairs: [String: Any] = [:]
                for p in theme.contrastReport() {
                    pairs[p.pair] = ["ratio": (p.ratio * 100).rounded() / 100, "required": p.required,
                                     "gating": p.gating, "depends_on_system_colours": p.dependsOnSystemColours]
                    let result = p.passes ? "pass" : (p.gating ? "FAIL" : "below (reported only)")
                    md += "| \(theme.name) | \(p.pair)\(p.dependsOnSystemColours ? " *system*" : "") "
                        + "| \(String(format: "%.2f", p.ratio)) | \(p.required == 3 ? "3" : "4.5") | \(result) |\n"
                    if p.gating && !p.passes {
                        logLine("contrast FAIL: \(theme.name), \(p.pair): \(String(format: "%.2f", p.ratio))")
                        status = 1
                    }
                }
                contrast[theme.name] = pairs
            }
            try writeJSON(contrast, to: dir + "/contrast.json")
            try md.write(toFile: dir + "/CONTRAST.md", atomically: true, encoding: .utf8)
        } catch {
            logLine("snapshot error: \(error)")
            status = 1
        }
        c.hide(handBack: false)
        exit(status)
    }
}
