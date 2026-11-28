import AppKit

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
              let chord = WindowChord.chord(modifiers: event.modifierFlags, characters: event.charactersIgnoringModifiers)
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
