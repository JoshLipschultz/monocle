import AppKit
import Carbon.HIToolbox
import MonocleCore

/// Names for virtual key codes, for showing a chord the way the menu bar would ("⌥Space", "⌃⌘K").
enum KeyNames {
    /// Keys that are named, not typed, on every layout.
    static let special: [Int: String] = [
        49: "Space", 36: "↩", 76: "⌤", 48: "⇥", 51: "⌫", 117: "⌦", 53: "⎋",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟", 114: "Help", 71: "⌧",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
        65: "Keypad .", 67: "Keypad *", 69: "Keypad +", 75: "Keypad /", 78: "Keypad -", 81: "Keypad =",
        82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2", 85: "Keypad 3", 86: "Keypad 4", 87: "Keypad 5", 88: "Keypad 6",
        89: "Keypad 7", 91: "Keypad 8", 92: "Keypad 9",
    ]

    /// The printable keys of the US layout.
    static let usPrintable: [Int: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 10: "§", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K",
        41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 50: "`",
    ]

    /// The US layout whatever the keyboard is set to. Tests use this.
    static func usANSI(_ keyCode: Int) -> String {
        special[keyCode] ?? usPrintable[keyCode] ?? "Key \(keyCode)"
    }

    /// What the key types on the current keyboard layout, falling back to the US layout.
    /// Reads the layout only; never called by a test.
    @MainActor
    static func currentLayout(_ keyCode: Int) -> String {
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
}

/// What a key press means to the recorder.
enum HotkeyCapture: Equatable {
    /// A usable chord.
    case chord(HotkeyChord)
    /// Escape on its own: stop recording, keep the old chord.
    case cancel
    /// A modifier key by itself: keep listening.
    case modifierOnly
    /// Not usable; the text says why, in the user's terms.
    case refused(String)
}

/// The recorder's rules, free of AppKit events so they can be tested as values.
enum HotkeyRecorderModel {
    static let escapeKeyCode = 53
    /// Command, Shift, Caps Lock, Option, Control, their right-hand twins and Fn.
    static let modifierKeyCodes: Set<Int> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

    static let needsModifierMessage = "Hold Command, Option or Control as well. A key on its own would be taken away from every app."
    static let unusableKeyMessage = "That key can’t be used in a shortcut. Try another one."

    /// Carbon's modifier mask for AppKit's flags (Caps Lock, Fn and the keypad flag are not part of a chord).
    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> Int {
        var m = 0
        if flags.contains(.command) { m |= Int(HotkeyChord.command) }
        if flags.contains(.shift) { m |= Int(HotkeyChord.shift) }
        if flags.contains(.option) { m |= Int(HotkeyChord.option) }
        if flags.contains(.control) { m |= Int(HotkeyChord.control) }
        return m
    }

    static func evaluate(keyCode: Int, modifiers flags: NSEvent.ModifierFlags) -> HotkeyCapture {
        let mods = carbonModifiers(flags)
        if modifierKeyCodes.contains(keyCode) { return .modifierOnly }
        if keyCode == escapeKeyCode && mods == 0 { return .cancel }
        switch HotkeyChord.validated(keyCode: keyCode, modifiers: mods) {
        case .success(let chord): return .chord(chord)
        case .failure(.noPrimaryModifier): return .refused(needsModifierMessage)
        case .failure(.keyCodeOutOfRange), .failure(.unknownModifierBits): return .refused(unusableKeyMessage)
        }
    }

    /// "⌃⌥⇧⌘" in the order the menu bar uses.
    static func modifierGlyphs(_ carbon: Int) -> String {
        var s = ""
        if carbon & Int(HotkeyChord.control) != 0 { s += "⌃" }
        if carbon & Int(HotkeyChord.option) != 0 { s += "⌥" }
        if carbon & Int(HotkeyChord.shift) != 0 { s += "⇧" }
        if carbon & Int(HotkeyChord.command) != 0 { s += "⌘" }
        return s
    }

    static func display(_ chord: HotkeyChord, keyName: (Int) -> String) -> String {
        modifierGlyphs(Int(chord.modifiers)) + keyName(Int(chord.keyCode))
    }
}

/// The hotkey field: shows the current chord; click it (or press Space) and
/// type a new one. Escape or clicking elsewhere keeps the old chord.
///
/// While it listens the global hotkey is released through `suspend`, so the
/// chord being replaced reaches this control instead of toggling the launcher;
/// `resume` is called every time listening ends, however it ends.
@MainActor
final class HotkeyRecorderControl: NSView {
    private(set) var chord: HotkeyChord
    private(set) var isRecording = false
    /// Modifiers held so far while recording, shown as the user builds the chord.
    private var heldModifiers = 0
    var keyName: (Int) -> String
    /// Recording starts / ends: the owner suspends and resumes the global hotkey.
    var onRecordingChange: ((Bool) -> Void)?
    /// A valid chord was typed. Called before recording ends.
    var onCommit: ((HotkeyChord) -> Void)?
    /// A key was refused (the text says why), or nil when the message should clear.
    var onMessage: ((String?) -> Void)?

    static let placeholder = "Type Shortcut"
    private var keyObserver: NSObjectProtocol?

    init(chord: HotkeyChord, keyName: @escaping (Int) -> String) {
        self.chord = chord
        self.keyName = keyName
        super.init(frame: NSRect(x: 0, y: 0, width: 150, height: 24))
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        toolTip = "Click to record a new shortcut"
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: 150, height: 24) }
    override var acceptsFirstResponder: Bool { true }
    override var firstBaselineOffsetFromTop: CGFloat { 16 }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }

    /// What the control shows right now.
    var displayText: String {
        if isRecording {
            return heldModifiers == 0 ? HotkeyRecorderControl.placeholder : HotkeyRecorderModel.modifierGlyphs(heldModifiers)
        }
        return HotkeyRecorderModel.display(chord, keyName: keyName)
    }

    func setChord(_ new: HotkeyChord) {
        guard new != chord else { return }
        chord = new
        needsDisplay = true
    }

    // MARK: Recording

    func beginRecording() {
        guard !isRecording else { return }
        isRecording = true
        heldModifiers = 0
        onMessage?(nil)
        onRecordingChange?(true)
        needsDisplay = true
    }

    /// Stops listening and keeps the chord that was there.
    func cancelRecording() {
        guard isRecording else { return }
        isRecording = false
        onRecordingChange?(false)
        needsDisplay = true
    }

    /// One key press while recording. Returns true when the press was used.
    @discardableResult
    func handleKey(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard isRecording else { return false }
        switch HotkeyRecorderModel.evaluate(keyCode: keyCode, modifiers: modifiers) {
        case .chord(let new):
            chord = new
            onMessage?(nil)
            onCommit?(new)
            isRecording = false
            onRecordingChange?(false)
        case .cancel:
            onMessage?(nil)
            cancelRecording()
        case .modifierOnly:
            heldModifiers = HotkeyRecorderModel.carbonModifiers(modifiers)
        case .refused(let why):
            onMessage?(why)
        }
        needsDisplay = true
        return true
    }

    // MARK: Events

    override func mouseDown(with event: NSEvent) {
        if isRecording {
            cancelRecording()
        } else {
            window?.makeFirstResponder(self)
            beginRecording()
        }
    }

    override func keyDown(with event: NSEvent) {
        if isRecording {
            handleKey(keyCode: Int(event.keyCode), modifiers: event.modifierFlags)
        } else if event.keyCode == 49 || event.keyCode == 36 {
            beginRecording()  // Space or Return, as on a button
        } else {
            super.keyDown(with: event)
        }
    }

    /// Chords with Command arrive as key equivalents; while recording they belong to this control.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        return handleKey(keyCode: Int(event.keyCode), modifiers: event.modifierFlags)
    }

    override func flagsChanged(with event: NSEvent) {
        guard isRecording else { return super.flagsChanged(with: event) }
        heldModifiers = HotkeyRecorderModel.carbonModifiers(event.modifierFlags)
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }

    override func resignFirstResponder() -> Bool {
        cancelRecording()
        needsDisplay = true
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { cancelRecording() }
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // A window keeps its first responder when another application comes forward, so
        // `resignFirstResponder` is not enough: without this the hotkey would stay released.
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowDidResignKey() }
        }
    }

    /// The window stopped being the key window: recording ends and the old chord stays.
    func windowDidResignKey() { cancelRecording() }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.controlBackgroundColor.setFill()
        box.fill()
        if isRecording {
            NSColor.controlAccentColor.setStroke()
            box.lineWidth = 2
        } else {
            NSColor.separatorColor.setStroke()
            box.lineWidth = 1
        }
        box.stroke()
        let showsPlaceholder = isRecording && heldModifiers == 0
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: showsPlaceholder ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]
        let text = displayText as NSString
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()),
                  withAttributes: attributes)
    }
}
