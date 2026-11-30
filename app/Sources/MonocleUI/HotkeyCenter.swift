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
///
/// **A second chord: Clipboard History.** The same center holds a second hot key id
/// (`registerClipboard`), so one Carbon handler serves both and neither can take the other's
/// delivery. Its presses go to `onClipboardPress` only: never `onPress`, `onEvent` or
/// `pressCount`, which feed Instant Send's hold detection and the status line, and its releases
/// are ignored (it is a plain press). It has no fallback chord, is refused when it is the
/// launcher's active chord, and survives the launcher chord's `register` and `unregister`.
/// `suspend` and `resume` pause and restore both, so either recorder hears either chord.
///
/// Carbon is reached through `HotkeyBackend`; tests pass a fake and never register a real chord.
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
        /// Refused without trying: it is the launcher's own chord (the Clipboard History chord only).
        public var sameAsLauncher = false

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

    private var hotKeyRefs: [AnyObject] = []
    private var handlerInstalled = false
    private var handlerStatus: OSStatus = noErr
    private let backend: any HotkeyBackend
    /// The object the C handler forwards to. Carbon calls the handler on the main thread.
    fileprivate nonisolated(unsafe) static weak var current: HotkeyCenter?

    /// Hot key ids: the launcher's chord and the Clipboard History chord.
    nonisolated static let launcherID: UInt32 = 1
    nonisolated static let clipboardID: UInt32 = 2

    // The Clipboard History chord.
    /// Called on the main thread for each press of the Clipboard History chord (releases are not reported).
    public var onClipboardPress: ((Event) -> Void)?
    public private(set) var clipboardPressCount = 0
    public private(set) var clipboardRegistration: Registration?
    private var clipboardRefs: [AnyObject] = []
    private var suspendedClipboardChord: HotkeyChord?
    /// The status a Clipboard History chord that is the launcher's own gets (Carbon's eventHotKeyExistsErr).
    public nonisolated static let sameAsLauncherStatus: Int32 = -9878

    public init(backend: any HotkeyBackend = CarbonHotkeyBackend()) {
        self.backend = backend
    }

    // HotkeyStatusSource
    public var activeChord: HotkeyChord? { registration?.active }
    public var clipboardHotkeyChord: HotkeyChord? { clipboardRegistration?.active ?? suspendedClipboardChord }
    public var clipboardHotkeyProblem: String? {
        HotkeyCenter.clipboardProblem(registration: clipboardRegistration, suspended: suspendedClipboardChord != nil) {
            KeyNames.display($0, keyName: KeyNames.currentLayout)
        }
    }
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
        installHandlerIfNeeded()
        // The launcher's chord wins over the Clipboard History one (a hand-edited file can name
        // the same chord twice): that one is released and says why.
        if let taken = clipboardRegistration, taken.active == chord {
            releaseClipboardRefs()
            var refused = Registration(requested: chord, requestedStatus: HotkeyCenter.sameAsLauncherStatus, handlerStatus: handlerStatus)
            refused.sameAsLauncher = true
            clipboardRegistration = refused
        }
        var reg = Registration(requested: chord, requestedStatus: 0, handlerStatus: handlerStatus)
        reg.requestedStatus = tryRegister(chord)
        if reg.requestedStatus == noErr {
            reg.active = chord
        } else {
            let clipboard = clipboardRegistration?.active ?? suspendedClipboardChord
            for candidate in HotkeyCenter.fallbackOrder(requested: chord, previous: previous, fallback: fallback)
            where candidate != clipboard {
                reg.fallback = candidate
                let st = tryRegister(candidate)
                reg.fallbackStatus = st
                if st == noErr { reg.active = candidate; break }
            }
        }
        if let active = reg.active { reg.systemConflict = backend.systemConflict(active) }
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

    /// Releases the live hotkeys (the launcher's and Clipboard History's) until `resume()`: a
    /// recorder control is listening for a new chord.
    public func suspend() {
        if suspendedClipboardChord == nil, let active = clipboardRegistration?.active {
            releaseClipboardRefs()
            suspendedClipboardChord = active
        }
        guard suspendedChord == nil, let active = registration?.active else { return }
        unregister()
        suspendedChord = active
    }

    /// Puts back the chords `suspend()` released. Does nothing for a chord registered anew meanwhile.
    public func resume() {
        if let chord = suspendedChord { register(chord) }
        if let chord = suspendedClipboardChord { registerClipboard(chord) }
    }

    private func installHandlerIfNeeded() {
        HotkeyCenter.current = self
        guard !handlerInstalled else { return }
        handlerStatus = backend.installHandler()
        handlerInstalled = handlerStatus == noErr
    }

    private func tryRegister(_ chord: HotkeyChord, id: UInt32 = HotkeyCenter.launcherID) -> OSStatus {
        let (status, token) = backend.register(chord, id: id)
        if status == noErr, let token {
            if id == HotkeyCenter.clipboardID { clipboardRefs.append(token) } else { hotKeyRefs.append(token) }
        }
        return status
    }

    /// Releases the launcher's chord; the event handler stays installed for a later `register`.
    /// The Clipboard History chord is left as it is.
    public func unregister() {
        let held = !hotKeyRefs.isEmpty
        for ref in hotKeyRefs { backend.unregister(ref) }
        hotKeyRefs.removeAll()
        if registration != nil { registration?.active = nil }
        if held { onKeyStateLost?() }
    }

    // MARK: The Clipboard History chord

    /// Registers the Clipboard History chord, or releases it for nil. No fallback: a chord that
    /// cannot be registered leaves the one that was working before, if any (a failed change
    /// never costs a working shortcut), or none. Refused, and nothing registered, when it is the
    /// launcher's chord (active, or paused while a recorder listens).
    @discardableResult
    public func registerClipboard(_ chord: HotkeyChord?) -> Registration? {
        let old = clipboardRegistration
        let previous = old?.active ?? suspendedClipboardChord
        suspendedClipboardChord = nil
        releaseClipboardRefs()
        guard let chord else {
            clipboardRegistration = nil
            return nil
        }
        installHandlerIfNeeded()
        var reg = Registration(requested: chord, requestedStatus: 0, handlerStatus: handlerStatus)
        let launcher = registration?.active ?? suspendedChord
        if chord == launcher {
            reg.requestedStatus = HotkeyCenter.sameAsLauncherStatus
            reg.sameAsLauncher = true
        } else {
            reg.requestedStatus = tryRegister(chord, id: HotkeyCenter.clipboardID)
            if reg.requestedStatus == noErr {
                reg.active = chord
            } else if let previous, previous != chord, previous != launcher {
                reg.fallback = previous
                let st = tryRegister(previous, id: HotkeyCenter.clipboardID)
                reg.fallbackStatus = st
                if st == noErr { reg.active = previous }
            }
        }
        if let active = reg.active { reg.systemConflict = backend.systemConflict(active) }
        // Putting the same chord back after a failed change keeps that failure on record.
        if var old, old.requested != chord, previous == chord, reg.active == chord {
            old.active = chord
            reg = old
        }
        clipboardRegistration = reg
        return reg
    }

    /// The Clipboard History chord to register: the setting's while the history is on, else none.
    public nonisolated static func wantedClipboardChord(setting: HotkeyChord?, historyEnabled: Bool) -> HotkeyChord? {
        historyEnabled ? setting : nil
    }

    /// Brings the Clipboard History chord in line with `wanted` (`wantedClipboardChord`), for
    /// every settings change: Carbon is called only when the chord asked for changes. A chord
    /// that failed is not tried again until it is asked for anew; one refused for being the
    /// launcher's is checked again, since the launcher's chord may have moved. Returns whether
    /// anything changed, so the settings page can be told. A chord that failed while an older
    /// one kept working is tried again when asked for again (a hand edit back to it).
    @discardableResult
    public func syncClipboard(_ wanted: HotkeyChord?) -> Bool {
        guard let wanted else {
            guard clipboardRegistration != nil || suspendedClipboardChord != nil else { return false }
            registerClipboard(nil)
            return true
        }
        // Paused while a recorder listens: the same chord comes back with `resume`.
        if suspendedClipboardChord == wanted { return false }
        if suspendedClipboardChord == nil, let r = clipboardRegistration, !r.sameAsLauncher,
           r.active == wanted || (r.active == nil && r.requested == wanted) {
            return false
        }
        if suspendedClipboardChord == nil, let r = clipboardRegistration, r.sameAsLauncher, r.requested == wanted,
           wanted == (registration?.active ?? suspendedChord) {
            return false
        }
        registerClipboard(wanted)
        return true
    }

    private func releaseClipboardRefs() {
        for ref in clipboardRefs { backend.unregister(ref) }
        clipboardRefs.removeAll()
        if clipboardRegistration != nil { clipboardRegistration?.active = nil }
    }

    /// What is wrong with the Clipboard History chord, in plain words, for its settings field; nil
    /// when it is registered as asked, off, or paused while a recorder listens.
    public nonisolated static func clipboardProblem(registration: Registration?, suspended: Bool = false,
                                                    display: (HotkeyChord) -> String) -> String? {
        guard !suspended, let registration else { return nil }
        let asked = display(registration.requested)
        if registration.handlerStatus != 0 { return "The shortcut could not be set up." }
        if registration.sameAsLauncher { return "\(asked) opens the launcher. Choose another shortcut." }
        guard let active = registration.active else {
            return "\(asked) is in use by another app or by macOS. Choose another shortcut."
        }
        if active != registration.requested {
            return "\(asked) is in use by another app or by macOS. Clipboard History still opens with \(display(active))."
        }
        if registration.systemConflict != nil { return "\(display(active)) is also a system shortcut and may not reach Monocle." }
        return nil
    }

    /// Releases both chords and removes the event handler. Call before quitting.
    public func teardown() {
        unregister()
        releaseClipboardRefs()
        if handlerInstalled { backend.removeHandler() }
        handlerInstalled = false
        if HotkeyCenter.current === self { HotkeyCenter.current = nil }
    }

    /// One half of a press of the launcher's chord, from the Carbon handler (and from tests). Only presses count.
    func deliver(_ event: Event) {
        if event.kind == .pressed {
            pressCount += 1
            onPress?(event.handlerEntry, event.eventAgeMs)
        }
        onEvent?(event)
    }

    /// One half of a press of either chord, by hot key id. The Clipboard History chord reports
    /// its presses only, and only to `onClipboardPress`.
    func deliver(_ event: Event, hotKeyID: UInt32) {
        guard hotKeyID == HotkeyCenter.clipboardID else { return deliver(event) }
        guard event.kind == .pressed, clipboardRegistration?.active != nil else { return }
        clipboardPressCount += 1
        onClipboardPress?(event)
    }

    /// Reads (never writes) the system's symbolic hotkey table, e.g. Spotlight's.
    nonisolated static func systemSymbolicConflict(_ chord: HotkeyChord) -> String? {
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

/// Where chords are registered. `CarbonHotkeyBackend` in the app; tests pass a fake, so no test
/// registers a real global hotkey.
@MainActor
public protocol HotkeyBackend: AnyObject {
    /// Installs the one event handler for Monocle's hot key ids. OSStatus.
    func installHandler() -> Int32
    /// Registers `chord` under hot key `id`: the status, and a token for `unregister` when it is 0.
    func register(_ chord: HotkeyChord, id: UInt32) -> (status: Int32, token: AnyObject?)
    func unregister(_ token: AnyObject)
    func removeHandler()
    /// An enabled system shortcut with the same chord, if the system lists one.
    func systemConflict(_ chord: HotkeyChord) -> String?
}

/// Carbon's RegisterEventHotKey.
@MainActor
public final class CarbonHotkeyBackend: HotkeyBackend {
    private final class Token {
        let ref: EventHotKeyRef
        init(_ ref: EventHotKeyRef) { self.ref = ref }
    }
    private var handlerRef: EventHandlerRef?

    public init() {}

    public func installHandler() -> Int32 {
        guard handlerRef == nil else { return noErr }
        var eventTypes = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                          EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        return InstallEventHandler(GetEventDispatcherTarget(), hotkeyEventHandler, eventTypes.count, &eventTypes, nil, &handlerRef)
    }

    public func register(_ chord: HotkeyChord, id: UInt32) -> (status: Int32, token: AnyObject?) {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(chord.keyCode, chord.modifiers, EventHotKeyID(signature: hotkeySignature, id: id),
                                         GetEventDispatcherTarget(), 0, &ref)
        guard status == noErr, let ref else { return (status, nil) }
        return (status, Token(ref))
    }

    public func unregister(_ token: AnyObject) {
        if let token = token as? Token { UnregisterEventHotKey(token.ref) }
    }

    public func removeHandler() {
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
    }

    public func systemConflict(_ chord: HotkeyChord) -> String? { HotkeyCenter.systemSymbolicConflict(chord) }
}

/// 'MNCL': marks hot key events as this app's.
private let hotkeySignature = OSType(0x4D4E_434C)

private func hotkeyEventHandler(_ call: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    let entry = CACurrentMediaTime()
    guard let event else { return OSStatus(eventNotHandledErr) }
    // Only our own hot key: other code in the process could register one too.
    var id = EventHotKeyID()
    let got = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard got == noErr, id.signature == hotkeySignature, id.id == HotkeyCenter.launcherID || id.id == HotkeyCenter.clipboardID,
          // EventTime is seconds since system start-up, the clock CACurrentMediaTime reads.
          let hotkeyEvent = HotkeyCenter.Event.carbon(kind: GetEventKind(event), handlerEntry: entry, eventTime: GetEventTime(event))
    else { return OSStatus(eventNotHandledErr) }
    MainActor.assumeIsolated {
        HotkeyCenter.current?.deliver(hotkeyEvent, hotKeyID: id.id)
    }
    return noErr
}
