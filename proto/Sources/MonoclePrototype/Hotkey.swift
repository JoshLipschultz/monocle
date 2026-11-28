import AppKit
import Carbon.HIToolbox

/// Global hotkey through Carbon RegisterEventHotKey. Needs no Accessibility or
/// Input Monitoring permission.
///
/// OSStatus 0 means "registered", not "delivered": the call also returns 0 when
/// another process already holds the same chord, and then which of them receives
/// a press is not knowable from here. `pressCount` is the only delivery evidence.
@MainActor
final class Hotkey {
    struct Chord: Equatable, Sendable {
        var keyCode: UInt32
        var modifiers: UInt32

        static let optionSpace = Chord(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))

        var description: String {
            var parts: [String] = []
            if modifiers & UInt32(controlKey) != 0 { parts.append("Control") }
            if modifiers & UInt32(optionKey) != 0 { parts.append("Option") }
            if modifiers & UInt32(shiftKey) != 0 { parts.append("Shift") }
            if modifiers & UInt32(cmdKey) != 0 { parts.append("Command") }
            parts.append(keyCode == UInt32(kVK_Space) ? "Space" : "key \(keyCode)")
            return parts.joined(separator: "-")
        }

        /// Turns saved preference values into a chord. Anything that is not a plain
        /// virtual key code plus at least one of Command, Option or Control is
        /// refused (a bare or Shift-only key would be swallowed system-wide) and the
        /// default is used instead. Pure, so the self-test can exercise it without
        /// touching preferences.
        static func fromStored(keyCode: NSNumber?, modifiers: NSNumber?) -> (chord: Chord, problem: String?) {
            if keyCode == nil && modifiers == nil { return (optionSpace, nil) }
            let code = keyCode.map(\.intValue) ?? Int(optionSpace.keyCode)
            let mods = modifiers.map(\.intValue) ?? Int(optionSpace.modifiers)
            let known = cmdKey | shiftKey | optionKey | controlKey
            guard (0...127).contains(code) else {
                return (optionSpace, "saved hotkeyKeyCode \(code) is not a virtual key code (0-127)")
            }
            guard mods >= 0, mods & ~known == 0 else {
                return (optionSpace, "saved hotkeyModifiers \(mods) has bits other than Command 256, Shift 512, Option 2048, Control 4096")
            }
            guard mods & (cmdKey | optionKey | controlKey) != 0 else {
                return (optionSpace, "saved hotkeyModifiers \(mods) has no Command, Option or Control; refusing to take a bare key")
            }
            return (Chord(keyCode: UInt32(code), modifiers: UInt32(mods)), nil)
        }
    }

    struct Registration: Sendable {
        var requested: Chord
        var requestedStatus: OSStatus
        var fallback: Chord?
        var fallbackStatus: OSStatus?
        var handlerStatus: OSStatus
        var active: Chord?
        /// An enabled system symbolic hotkey with the same chord as the active one, if the system lists one.
        var systemConflict: String?
        /// Why the saved chord was not used, if it was not.
        var settingsProblem: String?

        var summary: String {
            var s = "requested \(requested.description): OSStatus \(requestedStatus)"
            if let fallback, let fallbackStatus {
                s += "; fell back to \(fallback.description): OSStatus \(fallbackStatus)"
            }
            s += "; active: \(active?.description ?? "none")"
            if active != nil { s += " (registered; delivery is unknown until a press arrives)" }
            if let systemConflict { s += "; system symbolic hotkey with the same chord: \(systemConflict)" }
            return s
        }

        var json: [String: Any] {
            var d: [String: Any] = [
                "requested": requested.description,
                "requested_keycode": Int(requested.keyCode),
                "requested_modifiers": Int(requested.modifiers),
                "requested_osstatus": Int(requestedStatus),
                "handler_install_osstatus": Int(handlerStatus),
                "active": active?.description ?? "none",
                "registered": active != nil,
                "delivery_confirmed": false,
                "used_fallback": fallback != nil && active == fallback,
                "summary": summary,
            ]
            if let fallback, let fallbackStatus {
                d["fallback"] = fallback.description
                d["fallback_osstatus"] = Int(fallbackStatus)
            }
            d["system_symbolic_conflict"] = systemConflict ?? "none listed"
            if let settingsProblem { d["settings_problem"] = settingsProblem }
            return d
        }
    }

    static let fallbackChord = Chord(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | cmdKey))

    /// Called on the main thread with the time the Carbon handler was entered and,
    /// when sane, how long the event waited between the system stamping it and the handler.
    static var onFire: ((_ handlerEntry: Double, _ eventAgeMs: Double?) -> Void)?
    /// Presses delivered to this process since launch.
    static private(set) var pressCount = 0
    fileprivate static func notePress() { pressCount += 1 }

    /// Every successful registration this object holds (at most one in practice).
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var handlerRef: EventHandlerRef?
    private var handlerStatus: OSStatus = noErr

    /// Registers `chord`, releasing whatever this object held before, so it can be
    /// called again when the chord changes.
    func register(_ chord: Chord, settingsProblem: String? = nil) -> Registration {
        unregister()
        if handlerRef == nil {
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            handlerStatus = InstallEventHandler(GetEventDispatcherTarget(), hotkeyEventHandler, 1, &eventType, nil, &handlerRef)
        }
        var reg = Registration(requested: chord, requestedStatus: 0, fallback: nil, fallbackStatus: nil,
                               handlerStatus: handlerStatus, active: nil, systemConflict: nil,
                               settingsProblem: settingsProblem)
        reg.requestedStatus = tryRegister(chord)
        if reg.requestedStatus == noErr {
            reg.active = chord
        } else if chord != Hotkey.fallbackChord {
            reg.fallback = Hotkey.fallbackChord
            let st = tryRegister(Hotkey.fallbackChord)
            reg.fallbackStatus = st
            if st == noErr { reg.active = Hotkey.fallbackChord }
        }
        if let active = reg.active { reg.systemConflict = Hotkey.systemSymbolicConflict(active) }
        return reg
    }

    private func tryRegister(_ chord: Chord) -> OSStatus {
        let id = EventHotKeyID(signature: hotkeySignature, id: 1)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(chord.keyCode, chord.modifiers, id, GetEventDispatcherTarget(), 0, &ref)
        if status == noErr, let ref { hotKeyRefs.append(ref) }
        return status
    }

    /// Releases the chord; the event handler stays installed for a later register().
    func unregister() {
        for ref in hotKeyRefs { UnregisterEventHotKey(ref) }
        hotKeyRefs.removeAll()
    }

    /// Releases the chord and removes the event handler.
    func teardown() {
        unregister()
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
    }

    /// Reads (never writes) the system's symbolic hotkey table, e.g. Spotlight's.
    private static func systemSymbolicConflict(_ chord: Chord) -> String? {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
              let list = unmanaged?.takeRetainedValue() as? [[String: Any]] else { return nil }
        for entry in list {
            guard let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let mods = entry[kHISymbolicHotKeyModifiers as String] as? Int,
                  let enabled = entry[kHISymbolicHotKeyEnabled as String] as? Bool else { continue }
            if enabled && UInt32(code) == chord.keyCode && UInt32(mods) == chord.modifiers {
                return "enabled entry (code \(code), modifiers \(mods))"
            }
        }
        return nil
    }
}

/// 'MNCL': marks hot key events as this app's.
private let hotkeySignature = OSType(0x4D4E_434C)

private func hotkeyEventHandler(_ call: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    let entry = nowSeconds()
    guard let event else { return OSStatus(eventNotHandledErr) }
    // Only our own hot key: other code in the process could register one too.
    var id = EventHotKeyID()
    let got = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard got == noErr, id.signature == hotkeySignature else { return OSStatus(eventNotHandledErr) }
    // EventTime is seconds since system start-up, the same clock as nowSeconds().
    var age: Double?
    let d = (entry - GetEventTime(event)) * 1000
    if d >= 0 && d < 1000 { age = d }
    MainActor.assumeIsolated {
        Hotkey.notePress()
        Hotkey.onFire?(entry, age)
    }
    return noErr
}
