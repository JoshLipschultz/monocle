import AppKit
import MonocleCore

/// The trailing Option of ⌥Space (SPEC 24, E: first-keystroke safety).
///
/// People press ⌥Space and start typing at once, often before the Option key has come back up.
/// With Option still down, "s" types "ß" and "e" starts a dead key, so the first letters of the
/// query come out wrong. From the hotkey's press until Option is released, or for `window` at
/// most, a key-down whose modifiers (Shift aside) are the hotkey's own, or what is left of them
/// as they come up, is read as the plain key: `charactersIgnoringModifiers`, which keeps Shift
/// (and Caps Lock is applied to it). Any modifier the hotkey does not have passes the key
/// untouched, so with ⌥Space ⌥⌘I and ⌘, still work, and with ⌥⌘Space a held ⌥⌘ plus "i" types
/// "i" rather than opening Index & Keywords. Return and Enter lose the hotkey's Option the same
/// way (Option-Return copies into a held folder, or sends a template to the other assistant).
/// After the window a held Option types its
/// characters again, so a deliberate "ß" stays possible. Only a hotkey with Option arms it:
/// Command or Control alone turn no letter into another, and ⌘Space then ⌘V must still paste.
///
/// A pure value: the panel feeds it the press, the flags changes and the key-downs with their
/// own time stamps (seconds since start-up, the timebase of `NSEvent.timestamp` and of the
/// hotkey event), so tests drive it with made-up times. Disarmed, a key-down costs one check.
public struct FirstKeyNormalizer: Equatable {
    /// How long after the hotkey's press a held Option is still taken for the hotkey's.
    public static let window: TimeInterval = 0.4

    /// What to do with a key-down.
    public enum Decision: Equatable {
        /// Dispatch it as it came.
        case pass
        /// Dispatch the same key with these characters and these flags.
        case rewrite(characters: String, modifierFlags: NSEvent.ModifierFlags)
    }

    /// When the hotkey went down, while its Option may still be held; nil when disarmed.
    public private(set) var armedAt: TimeInterval?
    /// The hotkey's modifiers other than Shift, as of the last `arm`.
    public private(set) var hotkeyModifiers: NSEvent.ModifierFlags = []

    public init() {}

    public var isArmed: Bool { armedAt != nil }

    /// The hotkey was pressed at `time` and the panel is showing. Armed only when the chord has
    /// Option and Option is still down now (`held`): a release that came before the panel was
    /// key never reaches the panel as a flags change, so it is read from the keyboard here.
    public mutating func arm(hotkeyModifiers: NSEvent.ModifierFlags, held: NSEvent.ModifierFlags, at time: TimeInterval) {
        self.hotkeyModifiers = hotkeyModifiers.intersection([.command, .option, .control])
        armedAt = self.hotkeyModifiers.contains(.option) && held.contains(.option) ? time : nil
    }

    public mutating func disarm() { armedAt = nil }

    /// A flags change reached the panel: once Option is up, the hotkey's press is over.
    public mutating func flagsChanged(_ flags: NSEvent.ModifierFlags) {
        if armedAt != nil, !flags.contains(.option) { armedAt = nil }
    }

    /// What a key-down at `time` becomes.
    public mutating func decide(modifierFlags: NSEvent.ModifierFlags, charactersIgnoringModifiers: String?,
                                at time: TimeInterval) -> Decision {
        guard let armedAt else { return .pass }
        guard time - armedAt <= FirstKeyNormalizer.window else {
            self.armedAt = nil
            return .pass
        }
        let mods = modifierFlags.intersection([.command, .option, .control])
        // A key that comes without Option shows it is up, even if its flags change never
        // reached the panel: from here on Option is the user's own.
        guard mods.contains(.option) else {
            self.armedAt = nil
            return .pass
        }
        guard mods.isSubset(of: hotkeyModifiers), var plain = charactersIgnoringModifiers,
              FirstKeyNormalizer.isPrintable(plain) || FirstKeyNormalizer.isReturn(plain) else { return .pass }
        // charactersIgnoringModifiers keeps Shift but not Caps Lock (which on a Mac capitalises
        // with Shift down as well).
        if modifierFlags.contains(.capsLock) { plain = plain.uppercased() }
        // Device-independent flags only: the left/right Option bits in the raw value would
        // otherwise still say Option to anything that reads them.
        let flags = modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(mods)
        return .rewrite(characters: plain, modifierFlags: flags)
    }

    /// Return and Enter. Option-Return means something of its own (copy into a held folder row,
    /// a prompt template to the other assistant), so a Return that comes with the hotkey's Option
    /// still down is the plain Return the user meant, as a letter is.
    static func isReturn(_ s: String) -> Bool { s == "\r" || s == "\u{3}" }

    /// Text a key types, as opposed to arrows, Tab, Delete and the function keys (control
    /// characters and AppKit's private-use function-key range), which keep their Option.
    static func isPrintable(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        return s.unicodeScalars.allSatisfy { u in
            !(u.value < 0x20 || u.value == 0x7F || (0xF700...0xF8FF).contains(u.value))
        }
    }

    /// Carbon's modifier mask (`HotkeyChord.modifiers`) as AppKit's flags.
    public static func flags(carbon mask: UInt32) -> NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if mask & HotkeyChord.command != 0 { f.insert(.command) }
        if mask & HotkeyChord.option != 0 { f.insert(.option) }
        if mask & HotkeyChord.control != 0 { f.insert(.control) }
        if mask & HotkeyChord.shift != 0 { f.insert(.shift) }
        return f
    }

    /// The key-down with the decision applied: same key code, time stamp, window and repeat
    /// flag (so the keystroke's timing stays honest), the plain characters, and no Option. Nil
    /// if AppKit refuses to make it, in which case the original goes on.
    static func rewritten(_ event: NSEvent, characters: String, modifierFlags: NSEvent.ModifierFlags) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: modifierFlags,
                         timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: event.isARepeat, keyCode: event.keyCode)
    }
}

/// Keys that reach the panel before its field can take them (SPEC 24, E: type-ahead).
///
/// The panel is pre-created and becomes key in the hotkey handler, so the field is usually
/// first responder before any key arrives. If it is not yet (a responder change still pending),
/// up to `capacity` key-downs are held from the show for `window`, and replayed in order once
/// the field is ready. Held longer than that, they are dropped: the user has gone on in another
/// app. Generic over the event so tests use plain values.
public struct TypeAheadBuffer<Event> {
    public static var capacity: Int { 16 }
    /// How long after the show held keys are still replayed.
    public static var window: TimeInterval { 0.2 }

    /// When the panel was shown; nil once the field took the keyboard or the window passed.
    public private(set) var openedAt: TimeInterval?
    public private(set) var held: [Event] = []

    public init() {}

    /// The panel was shown at `time`.
    public mutating func open(at time: TimeInterval) {
        openedAt = time
        held = []
    }

    /// Ends collecting without replay (the panel hid).
    public mutating func close() {
        openedAt = nil
        held = []
    }

    /// A key-down arrived at `time` while the field was not ready. True: it is held for replay.
    /// False: the window has passed or the buffer is full, and it goes on as it would have.
    public mutating func hold(_ event: Event, at time: TimeInterval) -> Bool {
        guard let openedAt else { return false }
        guard time - openedAt <= TypeAheadBuffer.window else {
            close()
            return false
        }
        guard held.count < TypeAheadBuffer.capacity else { return false }
        held.append(event)
        return true
    }

    /// The field is ready at `time`: the held keys, oldest first, to replay; none once the
    /// window has passed. Collecting ends either way.
    public mutating func drain(at time: TimeInterval) -> [Event] {
        defer { close() }
        guard let openedAt, time - openedAt <= TypeAheadBuffer.window else { return [] }
        return held
    }
}
