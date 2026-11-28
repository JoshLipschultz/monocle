import AppKit
import Carbon.HIToolbox
import MonocleCore

/// Names for virtual key codes, for showing a chord the way the menu bar would ("⌥Space", "⌃⌘K"),
/// and the same chord as a menu item's key equivalent. Used by the hotkey recorder of the
/// settings window and by the status menu.
public enum KeyNames {
    /// Keys that are named, not typed, on every layout.
    public static let special: [Int: String] = [
        49: "Space", 36: "↩", 76: "⌤", 48: "⇥", 51: "⌫", 117: "⌦", 53: "⎋",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟", 114: "Help", 71: "⌧",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
        65: "Keypad .", 67: "Keypad *", 69: "Keypad +", 75: "Keypad /", 78: "Keypad -", 81: "Keypad =",
        82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2", 85: "Keypad 3", 86: "Keypad 4", 87: "Keypad 5", 88: "Keypad 6",
        89: "Keypad 7", 91: "Keypad 8", 92: "Keypad 9",
    ]

    /// The printable keys of the US layout.
    public static let usPrintable: [Int: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 10: "§", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K",
        41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 50: "`",
    ]

    /// The US layout whatever the keyboard is set to. Tests use this.
    public static func usANSI(_ keyCode: Int) -> String {
        special[keyCode] ?? usPrintable[keyCode] ?? "Key \(keyCode)"
    }

    /// What the key types on the current keyboard layout, falling back to the US layout.
    /// Reads the layout only; never called by a test.
    @MainActor
    public static func currentLayout(_ keyCode: Int) -> String {
        if let name = special[keyCode] { return name }
        if let typed = typedCharacter(keyCode), !typed.isEmpty { return typed.uppercased() }
        return usANSI(keyCode)
    }

    @MainActor
    private static func typedCharacter(_ keyCode: Int) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes -> OSStatus in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        let s = String(utf16CodeUnits: chars, count: length)
        return s.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value != 127 }) ? s : nil
    }

    /// "⌃⌥⇧⌘" in the order the menu bar uses, from Carbon's modifier mask.
    public static func modifierGlyphs(_ carbon: Int) -> String {
        var s = ""
        if carbon & Int(HotkeyChord.control) != 0 { s += "⌃" }
        if carbon & Int(HotkeyChord.option) != 0 { s += "⌥" }
        if carbon & Int(HotkeyChord.shift) != 0 { s += "⇧" }
        if carbon & Int(HotkeyChord.command) != 0 { s += "⌘" }
        return s
    }

    /// "⌥Space", "⌃⌘K": the chord as the menu bar would show it.
    public static func display(_ chord: HotkeyChord, keyName: (Int) -> String) -> String {
        modifierGlyphs(Int(chord.modifiers)) + keyName(Int(chord.keyCode))
    }

    /// AppKit's modifier flags for Carbon's mask.
    public static func modifierFlags(_ carbon: Int) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbon & Int(HotkeyChord.control) != 0 { flags.insert(.control) }
        if carbon & Int(HotkeyChord.option) != 0 { flags.insert(.option) }
        if carbon & Int(HotkeyChord.shift) != 0 { flags.insert(.shift) }
        if carbon & Int(HotkeyChord.command) != 0 { flags.insert(.command) }
        return flags
    }

    /// Keys a menu shows by a character of their own (NSEvent's function-key range and the
    /// control characters AppKit draws as ↩, ⇥, ⌫ and ⎋).
    static let menuSpecial: [Int: String] = {
        var out: [Int: String] = [
            49: " ", 36: "\r", 76: "\u{3}", 48: "\t", 51: "\u{8}", 117: "\u{7F}", 53: "\u{1B}",
            126: "\u{F700}", 125: "\u{F701}", 123: "\u{F702}", 124: "\u{F703}",
            115: "\u{F729}", 119: "\u{F72B}", 116: "\u{F72C}", 121: "\u{F72D}", 114: "\u{F746}",
        ]
        let functionKeys = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
        for (i, code) in functionKeys.enumerated() {
            if let scalar = Unicode.Scalar(0xF704 + UInt32(i)) { out[code] = String(Character(scalar)) }
        }
        return out
    }()

    /// The chord as a menu item's key equivalent, so the status menu shows the shortcut next to
    /// Show Launcher exactly as a menu shows any other. nil for a key a menu cannot show (the
    /// keypad): the item then has no shortcut beside it.
    public static func menuKeyEquivalent(_ chord: HotkeyChord, keyName: (Int) -> String)
        -> (key: String, modifiers: NSEvent.ModifierFlags)? {
        let code = Int(chord.keyCode)
        let flags = modifierFlags(Int(chord.modifiers))
        if let key = menuSpecial[code] { return (key, flags) }
        guard special[code] == nil else { return nil }
        let name = keyName(code)
        guard name.count == 1 else { return nil }
        return (name.lowercased(), flags)
    }
}
