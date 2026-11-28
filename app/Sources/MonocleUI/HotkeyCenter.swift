import AppKit
import Carbon.HIToolbox
import MonocleCore

/// Global hotkey through Carbon RegisterEventHotKey. Needs no Accessibility or
/// Input Monitoring permission.
///
/// OSStatus 0 means "registered", not "delivered": the call also returns 0 when
/// another process already holds the same chord, and then which of them gets a
/// press cannot be known from here. `pressCount` is the only delivery evidence;
/// the first press is written to the log.
///
/// One object can register, change and release its chord any number of times:
/// the event handler is installed once, every registration is released before
/// the next, and the handler only reacts to this app's own hot key id.
///
/// Both halves of a press are delivered (`onEvent`): the key going down
/// (`kEventHotKeyPressed`) and coming back up (`kEventHotKeyReleased`), each with the
/// time the handler was entered and the event's own time stamp. Instant Send (SPEC 20)
/// tells a tap from a press-and-hold with them; the press is delivered first and
/// synchronously, so a tap shows the panel exactly as before.
@MainActor
public final class HotkeyCenter: HotkeyStatusSource {
    /// One half of a hot key press.
    public struct Event: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case pressed, released }
        public var kind: Kind
        /// `CACurrentMediaTime()` when the Carbon handler was entered: where the "show" interval starts.
        public var handlerEntry: Double
        /// The event's own time stamp (`GetEventTime`): seconds since start-up, the timebase of
        /// `ProcessInfo.systemUptime` and `CACurrentMediaTime`.
        public var eventTime: Double
        /// How long the event waited between the system stamping it and the handler (ms), when sane.
        public var eventAgeMs: Double?

        public init(kind: Kind, handlerEntry: Double, eventTime: Double, eventAgeMs: Double? = nil) {
            self.kind = kind
            self.handlerEntry = handlerEntry
            self.eventTime = eventTime
            self.eventAgeMs = eventAgeMs
        }

        /// The event for a Carbon hot key event kind, or nil for any other kind. The age is kept
        /// only when it is 0 to 1000 ms: a stamp in the future or older than a second is not believed.
        public static func carbon(kind: UInt32, handlerEntry: Double, eventTime: Double) -> Event? {
            let k: Kind
            switch kind {
            case UInt32(kEventHotKeyPressed): k = .pressed
            case UInt32(kEventHotKeyReleased): k = .released
            default: return nil
            }
            let d = (handlerEntry - eventTime) * 1000
            return Event(kind: k, handlerEntry: handlerEntry, eventTime: eventTime, eventAgeMs: d >= 0 && d < 1000 ? d : nil)
        }
    }

    public struct Registration: Sendable, Equatable {
        public var requested: HotkeyChord
        public var requestedStatus: Int32
        public var fallback: HotkeyChord?
        public var fallbackStatus: Int32?
        public var handlerStatus: Int32
        public var active: HotkeyChord?
        /// An enabled system shortcut with the same chord as the active one, if the system lists one.
        public var systemConflict: String?

        public init(requested: HotkeyChord, requestedStatus: Int32, fallback: HotkeyChord? = nil, fallbackStatus: Int32? = nil,
                    handlerStatus: Int32 = 0, active: HotkeyChord? = nil, systemConflict: String? = nil) {
            self.requested = requested
            self.requestedStatus = requestedStatus
            self.fallback = fallback
            self.fallbackStatus = fallbackStatus
            self.handlerStatus = handlerStatus
            self.active = active
            self.systemConflict = systemConflict
        }

        public var usedFallback: Bool { fallback != nil && active == fallback }

        public var summary: String {
            var s = "requested \(requested): OSStatus \(requestedStatus)"
            if let fallback, let fallbackStatus { s += "; fell back to \(fallback): OSStatus \(fallbackStatus)" }
            s += "; active: \(active?.description ?? "none")"
            if active != nil { s += " (registered; delivery is unknown until a press arrives)" }
            if let systemConflict { s += "; a system shortcut uses the same chord: \(systemConflict)" }
            return s
        }
    }

    /// Called on the main thread with the time the Carbon handler was entered and,
    /// when sane, how long the event waited between the system stamping it and the handler (ms).
    /// Presses only; `onEvent` has both halves.
    public var onPress: ((_ handlerEntry: Double, _ eventAgeMs: Double?) -> Void)?
    /// Called on the main thread for every press and every release, in the order they arrive
    /// (after `onPress` for a press).
    public var onEvent: ((Event) -> Void)?
    /// The chord was released (unregistered, suspended or replaced): a key that was down may
    /// never report its release, so whoever tracks the key's state should forget it.
    public var onKeyStateLost: (() -> Void)?
    public private(set) var pressCount = 0
    public private(set) var registration: Registration?
    /// Why the chord asked for last is not the active one, or nil.
    public private(set) var lastFailure: String?
    private var suspendedChord: HotkeyChord?

    private var hotKeyRefs: [EventHotKeyRef] = []
    private var handlerRef: EventHandlerRef?
    private var handlerStatus: OSStatus = noErr
    /// The object the C handler forwards to. Carbon calls the handler on the main thread.
    fileprivate nonisolated(unsafe) static weak var current: HotkeyCenter?

    public init() {}

    // HotkeyStatusSource
    public var activeChord: HotkeyChord? { registration?.active }
    public var statusLine: String {
        HotkeyCenter.statusLine(active: activeChord, pressCount: pressCount, handlerStatus: handlerStatus,
                                suspended: suspendedChord != nil)
    }

    /// What is known about delivery, for the log and for anyone debugging a silent shortcut
    /// (the status menu shows `problem(display:)` instead).
    public nonisolated static func statusLine(active: HotkeyChord?, pressCount: Int, handlerStatus: Int32 = 0,
                                              suspended: Bool = false) -> String {
        if handlerStatus != 0 { return "Hotkey handler could not be installed (OSStatus \(handlerStatus)): use Show Launcher" }
        if suspended { return "Hotkey paused while a new one is recorded" }
        guard let active else { return "No hotkey registered: use Show Launcher" }
        if pressCount == 0 { return "\(active) has not arrived yet: another app may hold it" }
        return "\(active) received \(pressCount) time\(pressCount == 1 ? "" : "s")"
    }

    /// What is wrong with the shortcut, for the status menu, in plain words; nil when it is
    /// registered as asked. Status numbers are for the log (`Registration.summary`,
    /// `lastFailure`), not for a menu. That a registered chord has not been pressed yet is not
    /// a problem and says nothing.
    public func problem(display: (HotkeyChord) -> String) -> String? {
        HotkeyCenter.problem(registration: registration, handlerStatus: handlerStatus, suspended: suspendedChord != nil,
                             display: display)
    }

    public nonisolated static func problem(registration: Registration?, handlerStatus: Int32 = 0, suspended: Bool = false,
                                           display: (HotkeyChord) -> String) -> String? {
        if handlerStatus != 0 { return "The shortcut could not be set up. Use Show Launcher." }
        if suspended { return "The shortcut is paused while a new one is recorded" }
        guard let registration, let active = registration.active else {
            return "No shortcut is active. Choose one in Settings."
        }
        if active != registration.requested {
            // Another app or the system holds it; which one cannot be known from here.
            return "\(display(registration.requested)) is not available. Using \(display(active))."
        }
        if registration.systemConflict != nil {
            return "\(display(active)) is also a system shortcut and may not reach Monocle"
        }
        return nil
    }

    /// Registers `chord`, releasing whatever this object held before. If it
    /// cannot be registered, the chord that was active until now is put back
    /// (a failed change never costs the user a working hotkey); only when there
    /// was none is `fallback` tried. `lastFailure` then says what happened.
    @discardableResult
    public func register(_ chord: HotkeyChord, fallback: HotkeyChord? = .optionCommandSpace) -> Registration {
        let previous = registration?.active ?? suspendedChord
        suspendedChord = nil
        unregister()
        HotkeyCenter.current = self
        if handlerRef == nil {
            var eventTypes = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                              EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            handlerStatus = InstallEventHandler(GetEventDispatcherTarget(), hotkeyEventHandler, eventTypes.count, &eventTypes,
                                                nil, &handlerRef)
        }
        var reg = Registration(requested: chord, requestedStatus: 0, handlerStatus: handlerStatus)
        reg.requestedStatus = tryRegister(chord)
        if reg.requestedStatus == noErr {
            reg.active = chord
        } else {
            for candidate in HotkeyCenter.fallbackOrder(requested: chord, previous: previous, fallback: fallback) {
                reg.fallback = candidate
                let st = tryRegister(candidate)
                reg.fallbackStatus = st
                if st == noErr { reg.active = candidate; break }
            }
        }
        if let active = reg.active { reg.systemConflict = HotkeyCenter.systemSymbolicConflict(active) }
        registration = reg
        // Putting the same chord back (after a failed change, or after `suspend`) keeps the failure
        // that led to it on record; any other outcome replaces it.
        if !(reg.requestedStatus == noErr && chord == previous) { lastFailure = HotkeyCenter.failureLine(reg) }
        return reg
    }

    /// What is tried, in order, when the requested chord cannot be registered:
    /// the chord that was working before, then the built-in fallback.
    nonisolated static func fallbackOrder(requested: HotkeyChord, previous: HotkeyChord?, fallback: HotkeyChord?) -> [HotkeyChord] {
        var out: [HotkeyChord] = []
        for c in [previous, fallback] {
            if let c, c != requested, !out.contains(c) { out.append(c) }
        }
        return out
    }

    nonisolated static func failureLine(_ reg: Registration) -> String? {
        if reg.handlerStatus != 0 { return "the hotkey handler could not be installed (OSStatus \(reg.handlerStatus))" }
        guard reg.requestedStatus != 0 else { return nil }
        if let active = reg.active {
            return "\(reg.requested) could not be registered (OSStatus \(reg.requestedStatus)); still using \(active)"
        }
        return "\(reg.requested) could not be registered (OSStatus \(reg.requestedStatus)); no hotkey is active"
    }

    /// Releases the live hotkey until `resume()` (a recorder control is listening for a new chord).
    public func suspend() {
        guard suspendedChord == nil, let active = registration?.active else { return }
        unregister()
        suspendedChord = active
    }

    /// Puts back the chord `suspend()` released. Does nothing if a new chord was registered meanwhile.
    public func resume() {
        guard let chord = suspendedChord else { return }
        register(chord)
    }

    private func tryRegister(_ chord: HotkeyChord) -> OSStatus {
        let id = EventHotKeyID(signature: hotkeySignature, id: hotkeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(chord.keyCode, chord.modifiers, id, GetEventDispatcherTarget(), 0, &ref)
        if status == noErr, let ref { hotKeyRefs.append(ref) }
        return status
    }

    /// Releases the chord; the event handler stays installed for a later `register`.
    public func unregister() {
        let held = !hotKeyRefs.isEmpty
        for ref in hotKeyRefs { UnregisterEventHotKey(ref) }
        hotKeyRefs.removeAll()
        if registration != nil { registration?.active = nil }
        if held { onKeyStateLost?() }
    }

    /// Releases the chord and removes the event handler. Call before quitting.
    public func teardown() {
        unregister()
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
        if HotkeyCenter.current === self { HotkeyCenter.current = nil }
    }

    /// One half of a press, from the Carbon handler (and from tests). Only presses count.
    func deliver(_ event: Event) {
        if event.kind == .pressed {
            pressCount += 1
            onPress?(event.handlerEntry, event.eventAgeMs)
        }
        onEvent?(event)
    }

    /// Reads (never writes) the system's symbolic hotkey table, e.g. Spotlight's.
    private static func systemSymbolicConflict(_ chord: HotkeyChord) -> String? {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
              let list = unmanaged?.takeRetainedValue() as? [[String: Any]] else { return nil }
        for entry in list {
            guard let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let mods = entry[kHISymbolicHotKeyModifiers as String] as? Int,
                  let enabled = entry[kHISymbolicHotKeyEnabled as String] as? Bool else { continue }
            if enabled && code >= 0 && mods >= 0 && UInt32(code) == chord.keyCode && UInt32(mods) == chord.modifiers {
                return "enabled entry (code \(code), modifiers \(mods))"
            }
        }
        return nil
    }
}

/// 'MNCL': marks hot key events as this app's.
private let hotkeySignature = OSType(0x4D4E_434C)
private let hotkeyID: UInt32 = 1

private func hotkeyEventHandler(_ call: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    let entry = CACurrentMediaTime()
    guard let event else { return OSStatus(eventNotHandledErr) }
    // Only our own hot key: other code in the process could register one too.
    var id = EventHotKeyID()
    let got = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard got == noErr, id.signature == hotkeySignature, id.id == hotkeyID,
          // EventTime is seconds since system start-up, the clock CACurrentMediaTime reads.
          let hotkeyEvent = HotkeyCenter.Event.carbon(kind: GetEventKind(event), handlerEntry: entry, eventTime: GetEventTime(event))
    else { return OSStatus(eventNotHandledErr) }
    MainActor.assumeIsolated {
        HotkeyCenter.current?.deliver(hotkeyEvent)
    }
    return noErr
}
