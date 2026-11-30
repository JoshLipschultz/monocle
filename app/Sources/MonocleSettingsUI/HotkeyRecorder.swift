import AppKit
import Carbon.HIToolbox
import MonocleCore
import MonocleUI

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

    static let needsModifierMessage = "Add ⌘, ⌥ or ⌃ to the shortcut."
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
    static func modifierGlyphs(_ carbon: Int) -> String { KeyNames.modifierGlyphs(carbon) }

    static func display(_ chord: HotkeyChord, keyName: (Int) -> String) -> String {
        KeyNames.display(chord, keyName: keyName)
    }
}

/// The hotkey field (DESIGN 6.4): a rounded field about 120 pt wide that shows the current
/// chord. Click it (or press Space) and type a new one; Escape or clicking elsewhere keeps the
/// old chord. While another chord than the default is set, an `xmark.circle.fill` button inside
/// the trailing edge puts the default back. With no default (`clearsTo` nil, the Clipboard
/// History shortcut) the button leaves no shortcut, and the field reads "Record Shortcut".
/// `refuse` turns a chord down with a sentence (the other Monocle shortcut's chord); recording
/// goes on.
///
/// While it listens the global hotkey is released through `suspend`, so the
/// chord being replaced reaches this control instead of toggling the launcher;
/// `resume` is called every time listening ends, however it ends.
@MainActor
final class HotkeyRecorderControl: NSView {
    static let size = NSSize(width: 120, height: 22)
    static let defaultChord = HotkeyChord.optionSpace

    private(set) var chord: HotkeyChord?
    /// What the clear button puts back: the default chord, or nil for none.
    let clearsTo: HotkeyChord?
    private(set) var isRecording = false
    /// Modifiers held so far while recording, shown as the user builds the chord.
    private var heldModifiers = 0
    var keyName: (Int) -> String
    /// Recording starts / ends: the owner suspends and resumes the global hotkey.
    var onRecordingChange: ((Bool) -> Void)?
    /// A valid chord was typed (or the clear button put the default back). Called before recording ends.
    var onCommit: ((HotkeyChord) -> Void)?
    /// The clear button left no shortcut (only when `clearsTo` is nil).
    var onClear: (() -> Void)?
    /// Why a typed chord cannot be used, or nil to take it.
    var refuse: ((HotkeyChord) -> String?)?
    /// A key was refused (the text says why), or nil when the message should clear.
    var onMessage: ((String?) -> Void)?

    static let placeholder = "Type Shortcut"
    static let nonePlaceholder = "Record Shortcut"
    private var keyObserver: NSObjectProtocol?

    init(chord: HotkeyChord?, clearsTo: HotkeyChord? = HotkeyRecorderControl.defaultChord, keyName: @escaping (Int) -> String) {
        self.chord = chord
        self.clearsTo = clearsTo
        self.keyName = keyName
        super.init(frame: NSRect(origin: .zero, size: HotkeyRecorderControl.size))
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        toolTip = "Click to record a new shortcut"
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { HotkeyRecorderControl.size }
    override var acceptsFirstResponder: Bool { true }
    override var firstBaselineOffsetFromTop: CGFloat { 15 }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }

    /// What the control shows right now.
    var displayText: String {
        if isRecording {
            return heldModifiers == 0 ? HotkeyRecorderControl.placeholder : HotkeyRecorderModel.modifierGlyphs(heldModifiers)
        }
        guard let chord else { return HotkeyRecorderControl.nonePlaceholder }
        return HotkeyRecorderModel.display(chord, keyName: keyName)
    }

    /// The clear button shows while a chord other than the default is set and nothing is being recorded.
    var showsClearButton: Bool { !isRecording && chord != clearsTo }

    /// Where the clear button is drawn and clicked.
    var clearButtonRect: NSRect {
        let side: CGFloat = 14
        return NSRect(x: bounds.maxX - side - 5, y: ((bounds.height - side) / 2).rounded(), width: side, height: side)
    }

    func setChord(_ new: HotkeyChord?) {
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

    /// The clear button: the default chord again, or none.
    func clear() {
        cancelRecording()
        guard chord != clearsTo else { return }
        chord = clearsTo
        onMessage?(nil)
        if let chord { onCommit?(chord) } else { onClear?() }
        needsDisplay = true
    }

    /// One key press while recording. Returns true when the press was used.
    @discardableResult
    func handleKey(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard isRecording else { return false }
        switch HotkeyRecorderModel.evaluate(keyCode: keyCode, modifiers: modifiers) {
        case .chord(let new):
            if let why = refuse?(new) {
                onMessage?(why)
                break
            }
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
        let point = convert(event.locationInWindow, from: nil)
        if showsClearButton, clearButtonRect.insetBy(dx: -3, dy: -3).contains(point) {
            clear()
        } else if isRecording {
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

    /// The chord as it is drawn: glyphs, a thin space, then the key ("⌥ Space").
    var drawnText: String {
        let text = displayText
        guard !isRecording, let split = text.firstIndex(where: { !"⌃⌥⇧⌘".contains($0) }), split != text.startIndex else { return text }
        return String(text[..<split]) + "\u{2009}" + String(text[split...])
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.controlBackgroundColor.setFill()
        box.fill()
        if isRecording {
            NSColor.controlAccentColor.setStroke()
            box.lineWidth = 2
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5.5, yRadius: 5.5).stroke()
        } else {
            NSColor.separatorColor.setStroke()
            box.lineWidth = 1
            box.stroke()
        }
        let showsPlaceholder = isRecording ? heldModifiers == 0 : chord == nil
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: showsPlaceholder ? NSColor.placeholderTextColor : NSColor.labelColor,
        ]
        let text = drawnText as NSString
        let size = text.size(withAttributes: attributes)
        // Centred in the room the clear button leaves.
        let room = showsClearButton ? clearButtonRect.minX - 4 : bounds.width
        text.draw(at: NSPoint(x: max(6, ((room - size.width) / 2).rounded()), y: ((bounds.height - size.height) / 2).rounded()),
                  withAttributes: attributes)
        if showsClearButton,
           let mark = NSImage(systemSymbolName: "xmark.circle.fill",
                               accessibilityDescription: clearsTo == nil ? "Remove Shortcut" : "Use Default Shortcut")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular).applying(.init(paletteColors: [.tertiaryLabelColor]))) {
            mark.draw(in: clearButtonRect)
        }
    }
}
