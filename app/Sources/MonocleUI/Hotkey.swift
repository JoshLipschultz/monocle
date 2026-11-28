import AppKit
import Carbon.HIToolbox
import MonocleCore

/// Global hotkey through Carbon RegisterEventHotKey. Needs no Accessibility or
/// Input Monitoring permission.
///
/// OSStatus 0 means "registered", not "delivered": the call also returns 0 when
/// another process already holds the same chord, and then which of them gets a
/// press cannot be known from here. `pressCount` is the only delivery evidence,
/// and the status menu shows it.
///
/// One object can register, change and release its chord any number of times:
/// the event handler is installed once, every registration is released before
/// the next, and the handler only reacts to this app's own hot key id.
@MainActor
public final class HotkeyCenter: HotkeyStatusSource {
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
    public var onPress: ((_ handlerEntry: Double, _ eventAgeMs: Double?) -> Void)?
    public private(set) var pressCount = 0
    public private(set) var registration: Registration?

    private var hotKeyRefs: [EventHotKeyRef] = []
    private var handlerRef: EventHandlerRef?
    private var handlerStatus: OSStatus = noErr
    /// The object the C handler forwards to. Carbon calls the handler on the main thread.
    fileprivate nonisolated(unsafe) static weak var current: HotkeyCenter?

    public init() {}

    // HotkeyStatusSource
    public var activeChord: HotkeyChord? { registration?.active }
    public var statusLine: String { HotkeyCenter.statusLine(active: activeChord, pressCount: pressCount) }

    /// What the status menu says about delivery.
    public nonisolated static func statusLine(active: HotkeyChord?, pressCount: Int) -> String {
        guard let active else { return "No hotkey registered: use Show Launcher" }
        if pressCount == 0 { return "\(active) has not arrived yet: another app may hold it" }
        return "\(active) received \(pressCount) time\(pressCount == 1 ? "" : "s")"
    }

    /// Registers `chord`, releasing whatever this object held before. If the chord
    /// cannot be registered and `fallback` is given, that is tried instead.
    @discardableResult
    public func register(_ chord: HotkeyChord, fallback: HotkeyChord? = .optionCommandSpace) -> Registration {
        unregister()
        HotkeyCenter.current = self
        if handlerRef == nil {
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            handlerStatus = InstallEventHandler(GetEventDispatcherTarget(), hotkeyEventHandler, 1, &eventType, nil, &handlerRef)
        }
        var reg = Registration(requested: chord, requestedStatus: 0, handlerStatus: handlerStatus)
        reg.requestedStatus = tryRegister(chord)
        if reg.requestedStatus == noErr {
            reg.active = chord
        } else if let fallback, fallback != chord {
            reg.fallback = fallback
            let st = tryRegister(fallback)
            reg.fallbackStatus = st
            if st == noErr { reg.active = fallback }
        }
        if let active = reg.active { reg.systemConflict = HotkeyCenter.systemSymbolicConflict(active) }
        registration = reg
        return reg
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
        for ref in hotKeyRefs { UnregisterEventHotKey(ref) }
        hotKeyRefs.removeAll()
        if registration != nil { registration?.active = nil }
    }

    /// Releases the chord and removes the event handler. Call before quitting.
    public func teardown() {
        unregister()
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
        if HotkeyCenter.current === self { HotkeyCenter.current = nil }
    }

    fileprivate func pressed(handlerEntry: Double, eventAgeMs: Double?) {
        pressCount += 1
        onPress?(handlerEntry, eventAgeMs)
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
    guard got == noErr, id.signature == hotkeySignature, id.id == hotkeyID else { return OSStatus(eventNotHandledErr) }
    // EventTime is seconds since system start-up, the clock CACurrentMediaTime reads.
    var age: Double?
    let d = (entry - GetEventTime(event)) * 1000
    if d >= 0 && d < 1000 { age = d }
    MainActor.assumeIsolated {
        HotkeyCenter.current?.pressed(handlerEntry: entry, eventAgeMs: age)
    }
    return noErr
}

/// Only one copy may run: two would both register the hotkey (the system accepts
/// that silently) and take key status from each other. A named Mach port is the
/// lock, so nothing is written to disk and it vanishes with the process. The
/// name differs from the prototype's, so the two can run side by side.
@MainActor
public enum InstanceGuard {
    public static let portName = "app.monocle.personal.instance"
    private static var port: CFMessagePort?

    public static func acquire() -> Bool {
        if port != nil { return true }
        port = CFMessagePortCreateLocal(nil, portName as CFString, nil, nil, nil)
        return port != nil
    }
}
