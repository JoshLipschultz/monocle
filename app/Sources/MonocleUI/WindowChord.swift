import AppKit
import Carbon.HIToolbox

/// The characters a Command chord is looked up by, as a menu would: on a non-Latin layout
/// (Russian, Greek, Hebrew) `charactersIgnoringModifiers` is the layout's own letter ("б" on the
/// comma key), so the key is translated through the Latin layout macOS keeps for shortcuts
/// (the current ASCII-capable input source). Only for a key-down that carries Command and whose
/// own characters are not ASCII; everything else is passed through unchanged.
public enum ChordCharacters {
    @MainActor
    public static func of(_ event: NSEvent) -> String? {
        let plain = event.charactersIgnoringModifiers
        guard event.modifierFlags.contains(.command), let plain, !plain.isEmpty, !isASCII(plain),
              !plain.unicodeScalars.contains(where: { (0xF700...0xF8FF).contains($0.value) })   // arrows, function keys
        else { return plain }
        if let latin = latin(keyCode: event.keyCode) { return latin }
        if let typed = event.characters, !typed.isEmpty, isASCII(typed) { return typed }
        return plain
    }

    static func isASCII(_ s: String) -> Bool { s.unicodeScalars.allSatisfy(\.isASCII) }

    /// What the key types, unmodified, on the ASCII-capable keyboard layout; nil when it types
    /// nothing printable there.
    @MainActor
    static func latin(keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes -> OSStatus in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return OSStatus(paramErr) }
            return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        let s = String(utf16CodeUnits: chars, count: length)
        guard isASCII(s), s.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else { return nil }
        return s
    }
}

/// What a Command chord means in one of Monocle's own windows. Monocle is a menu-bar app with
/// no main menu, so the chords a menu would provide (File > Close, the Edit menu, Quit) are
/// recognised here, as values, and carried out by `ChordWindow` and by the launcher panel.
public enum WindowChord: Equatable {
    case close, minimize, quit
    /// Control-Command-Space: the Edit menu's Emoji & Symbols.
    case characterPalette
    case edit(Selector)

    /// Whatever Caps Lock and the keypad flag are doing: only the four chord modifiers count.
    public static func chord(modifiers: NSEvent.ModifierFlags, characters: String?) -> WindowChord? {
        let mods = modifiers.intersection([.command, .option, .control, .shift])
        guard let c = characters?.lowercased() else { return nil }
        if mods == [.command, .shift], c == "z" { return .edit(Selector(("redo:"))) }
        if mods == [.command, .control], c == " " { return .characterPalette }
        guard mods == .command else { return nil }
        switch c {
        case "w": return .close
        case "m": return .minimize
        case "q": return .quit
        case "a": return .edit(#selector(NSText.selectAll(_:)))
        case "c": return .edit(#selector(NSText.copy(_:)))
        case "v": return .edit(#selector(NSText.paste(_:)))
        case "x": return .edit(#selector(NSText.cut(_:)))
        case "z": return .edit(Selector(("undo:")))
        default: return nil
        }
    }
}

/// An ordinary window of the app (Settings, the timing summary): Command-W closes it,
/// Command-M minimises it, Command-Q quits Monocle, and the editing chords and Emoji & Symbols
/// reach its text, although there is no menu bar to carry them.
@MainActor
open class ChordWindow: NSWindow {
    open override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The views first: the hotkey recorder takes every chord while it is listening.
        if super.performKeyEquivalent(with: event) { return true }
        guard event.type == .keyDown,
              let chord = WindowChord.chord(modifiers: event.modifierFlags, characters: ChordCharacters.of(event))
        else { return false }
        switch chord {
        case .close: performClose(nil)
        case .minimize: performMiniaturize(nil)
        case .quit: NSApp.terminate(nil)
        case .characterPalette: NSApp.orderFrontCharacterPalette(nil)
        case .edit(let action): return NSApp.sendAction(action, to: nil, from: self)
        }
        return true
    }
}

/// What a key-down means in the launcher panel when it carries a chord the panel itself acts
/// on. One table, a pure function of the event's modifiers and characters, used on both paths
/// a chord can take: `LauncherPanel.sendEvent` (tried first, for every key-down with Command,
/// because in a non-activating panel over another app the window's key-equivalent pass is not
/// reliably reached) and `performKeyEquivalent` (kept as the fallback).
public enum PanelChord: Equatable {
    /// Command-comma: hide the panel and open Settings (SPEC 14).
    case settings
    /// Option-Command-I: hide the panel and open the Index & Keywords window (SPEC 16, 18).
    case indexAndKeywords
    /// Command-1 ... Command-9: the visible row in that slot.
    case commandDigit(Int)
    /// Command-W and Command-Q close the panel (Command-Q does not quit; ARCHITECTURE 12).
    case closePanel
    /// Control-Command-Space: Emoji & Symbols, typing into the search field.
    case characterPalette
    /// Command-A/C/V/X/Z and Shift-Command-Z, sent to the field editor.
    case edit(Selector)
    /// Command-Return (or Command-Enter): ask mode (SPEC 15) enters with the typed text, or hands
    /// the prompt over in it (`AskMode.commandReturn`).
    case commandReturn
    /// Option-Command-Return: with files held, make an alias in the selected folder at once
    /// (`LauncherController.sendSelection(modifiers:)`, SPEC 24).
    case commandOptionReturn
    /// Command-Y: Quick Look on the selected file, as in Finder.
    case quickLook
    /// Command-Z while a success notice offers its Undo (SPEC 24): runs it. At any other time
    /// Command-Z is the field's own undo (`edit`).
    case noticeUndo

    /// The chord a key-down means, or nil for anything else (which then goes on to the field).
    /// Only Command, Option, Control and Shift count, so Caps Lock and the keypad flag do not
    /// get in the way; letters are compared without regard to case. `offersUndo`: a notice's
    /// Undo is on offer now (`LauncherController.offersUndo`), so Command-Z is its.
    public static func chord(modifiers: NSEvent.ModifierFlags, characters: String?, offersUndo: Bool = false) -> PanelChord? {
        let mods = modifiers.intersection([.command, .option, .control, .shift])
        guard mods.contains(.command), let chars = characters, !chars.isEmpty else { return nil }
        if mods == .command, chars == "," { return .settings }
        if mods == [.command, .option], chars.lowercased() == "i" { return .indexAndKeywords }
        if mods == .command, chars.count == 1, let digit = Int(chars), (1...9).contains(digit) { return .commandDigit(digit) }
        if AskMode.isCommandReturn(modifiers: mods, characters: chars) { return .commandReturn }
        if mods == [.command, .option], chars == "\r" || chars == "\u{3}" { return .commandOptionReturn }
        if mods == .command, chars.lowercased() == "y" { return .quickLook }
        switch WindowChord.chord(modifiers: modifiers, characters: chars) {
        case .close?, .quit?: return .closePanel
        case .characterPalette?: return .characterPalette
        case .edit(let selector)?:
            return offersUndo && selector == undoSelector ? .noticeUndo : .edit(selector)
        case .minimize?, nil: return nil
        }
    }

    static let undoSelector = Selector(("undo:"))

    /// Worth looking up before the window's own dispatch: the key-down carries Command.
    public static func mayBeChord(_ modifiers: NSEvent.ModifierFlags) -> Bool { modifiers.contains(.command) }
}
