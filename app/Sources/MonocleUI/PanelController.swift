import AppKit
import MonocleCore

/// The window the launcher's content fades out in after the panel has given the keyboard back.
/// It never becomes key and takes no clicks.
final class FadeGhostPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Borderless panels cannot become key unless they say so.
final class LauncherPanel: NSPanel {
    /// The panel's chords (`PanelChord`). Asked first from `sendEvent` for every key-down with
    /// Command, and again from `performKeyEquivalent` if that pass is reached; true: handled.
    var keyEquivalentHandler: ((NSEvent) -> Bool)?
    /// A bare Space key-down, asked before the field sees it; true: handled (Quick Look).
    var spaceHandler: (() -> Bool)?
    /// Called just before and just after a key-down is dispatched into the panel,
    /// so the keystroke interval starts at the event instead of the text change.
    var keyDownWillDispatch: ((NSEvent) -> Void)?
    var keyDownDidDispatch: (() -> Void)?
    /// Set from the start of a hide until the launcher has reset. The panel is already ordered
    /// out then (the fade runs in another window), so this only guards a key that was already
    /// queued for it: dropped, not typed into a launcher that is going away.
    var isClosing = false
    /// Every key-down passes here first (first-keystroke safety, `PanelController.filterKeyDown`):
    /// it comes back as it was, rewritten, or nil when it is held for replay.
    var keyDownFilter: ((NSEvent) -> NSEvent?)?
    /// A modifier key went down or up while the panel was key.
    var flagsDidChange: ((NSEvent.ModifierFlags) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ original: NSEvent) {
        if original.type == .flagsChanged { flagsDidChange?(original.modifierFlags) }
        guard original.type == .keyDown else { return super.sendEvent(original) }
        if isClosing { return }
        let event: NSEvent
        if let keyDownFilter {
            guard let filtered = keyDownFilter(original) else { return }
            event = filtered
        } else {
            event = original
        }
        keyDownWillDispatch?(event)
        defer { keyDownDidDispatch?() }
        // Command chords are caught here, before the window dispatches the key: the panel does
        // not activate Monocle, and with another app active the key-equivalent pass that would
        // reach `performKeyEquivalent` is not reliably made (Command-comma did nothing). An
        // event handled here goes no further; one that is not goes on as before, and
        // `performKeyEquivalent` remains the fallback.
        if PanelChord.mayBeChord(event.modifierFlags), keyEquivalentHandler?(event) == true { return }
        // A bare Space after arrowing to a file previews it (Quick Look) instead of typing.
        if event.keyCode == 49, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           !event.isARepeat, spaceHandler?() == true { return }
        super.sendEvent(event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if keyEquivalentHandler?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// The one focus model: a pre-created, non-activating panel. The app the user
/// was in stays active; the panel becomes key and takes the keyboard. Nothing
/// here is exercised by the tests (they never create a window); see
/// docs/ARCHITECTURE.md for what that leaves unverified.
@MainActor
public final class PanelController: NSObject, NSWindowDelegate {
    public let launcher: LauncherController
    public var recorder: LatencyRecorder?
    /// Command-comma in the panel: the panel hides, then this runs (the app opens Settings).
    public var onShowSettings: (() -> Void)?
    /// Option-Command-I in the panel: the panel hides, then this runs (the app opens the Index &
    /// Keywords window).
    public var onShowIndexAndKeywords: (() -> Void)?
    /// The panel has just been ordered out, by any path (the shortcut, Escape, an action, a click
    /// elsewhere, Command-W). Instant Send (SPEC 20) drops what it picked up here.
    public var onDidHide: (() -> Void)?
    /// Internal so tests can hand synthetic key-downs to `sendEvent` without the panel on screen.
    let panel: LauncherPanel
    private var appliedScale: CGFloat = 0
    private var theme: Theme
    /// The fade on hiding; internal so tests can give it their own animator.
    let hideFade = PanelHideFade()
    /// Runs at the start of every show, before the panel is ordered front: the app looks for a
    /// newer build on disk and the What's New line here (cheap: a stat), so the first frame
    /// already has them.
    public var willShow: (() -> Void)?

    // MARK: First-keystroke safety (SPEC 24, E)

    /// The active hotkey's modifiers (the app sets them when it registers the chord): Option
    /// still held from them is not applied to the first letters typed (`FirstKeyNormalizer`).
    public var hotkeyModifiers: NSEvent.ModifierFlags = [.option]
    /// A hold of the shortcut is under way (Instant Send, SPEC 20): it decides what the panel
    /// shows, so keys typed meanwhile are not held for the field.
    public var isHolding: () -> Bool = { false }
    /// The keyboard's modifiers now. A seam for tests: `NSEvent.modifierFlags` reads the real keyboard.
    var currentModifierFlags: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    /// Internal, with the buffer below, so tests can set the state a hotkey show leaves.
    var firstKey = FirstKeyNormalizer()
    var typeAhead = TypeAheadBuffer<NSEvent>()

    public init(launcher: LauncherController, theme: Theme, recorder: LatencyRecorder?) {
        self.launcher = launcher
        self.theme = theme
        self.recorder = recorder
        panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: theme.window.width, height: 100),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.worksWhenModal = true
        panel.delegate = self
        panel.keyEquivalentHandler = { [weak self] e in self?.handleKeyEquivalent(e) ?? false }
        panel.spaceHandler = { [weak self] in self?.launcher.spacePressed() ?? false }
        panel.keyDownWillDispatch = { [weak self] e in
            let now = CACurrentMediaTime()
            // NSEvent.timestamp is seconds since start-up, the clock CACurrentMediaTime reads.
            // A stamp that is in the future or over a second old is not believed.
            let age = now - e.timestamp
            self?.launcher.keyOrigin = (age >= 0 && age < 1 ? e.timestamp : now, now)
        }
        panel.keyDownDidDispatch = { [weak self] in self?.launcher.keyOrigin = nil }
        panel.keyDownFilter = { [weak self] e in self?.filterKeyDown(e) ?? e }
        panel.flagsDidChange = { [weak self] flags in self?.firstKey.flagsChanged(flags) }

        launcher.onRequestHide = { [weak self] in self?.hide() }
        launcher.confirm = { [weak self] action, item in self?.confirm(action, item) ?? false }
        launcher.content.onPreferredHeightChange = { [weak self] h in self?.resize(height: h) }
        panel.contentView = launcher.content
        apply(theme: theme)
        positionPanel()
        // Draw once now so the first hotkey press does not pay for first layout and text setup.
        launcher.content.displayNow()
    }

    /// On screen and not on its way out: a panel that is fading counts as hidden, so the shortcut
    /// shows it again rather than hiding it twice.
    public var isVisible: Bool { panel.isVisible && !hideFade.isFading }
    private var scale: CGFloat { panel.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    // MARK: Theme and geometry

    public func apply(theme: Theme) {
        self.theme = theme
        appliedScale = scale
        panel.appearance = theme.nsAppearance
        launcher.apply(theme: PanelController.shown(theme, rowShortcuts: showsRowShortcuts), scale: appliedScale)
        resize(height: launcher.content.preferredHeight(rows: launcher.content.list.shownRowCount))
    }

    /// Draw the Command-digit hints on the rows whatever the theme says (the Settings value
    /// `showRowShortcuts`, SPEC 19: off). The theme itself is kept as it is, so a theme switch, a
    /// change of appearance or of the accent colour re-applies it with the hints still on.
    public var showsRowShortcuts = false {
        didSet { if oldValue != showsRowShortcuts { apply(theme: theme) } }
    }

    /// The theme as the panel draws it: with the hints switched on when the setting asks for them.
    static func shown(_ theme: Theme, rowShortcuts: Bool) -> Theme {
        guard rowShortcuts, !theme.list.showsShortcuts else { return theme }
        var t = theme
        t.list.showsShortcuts = true
        return t
    }

    /// The System themes' panel material, glass or vibrancy (SPEC 18; the Settings value
    /// `panelMaterial`, read with `PanelMaterial(_:)`). Brand themes are not affected.
    public var panelMaterial: PanelMaterial {
        get { launcher.panelMaterial }
        set {
            guard newValue != launcher.panelMaterial else { return }
            launcher.panelMaterial = newValue
            resize(height: launcher.content.preferredHeight(rows: launcher.content.list.shownRowCount))
        }
    }

    /// Icons, baselines and layer contents are prepared per backing scale: redo them on another display.
    public func windowDidChangeBackingProperties(_ notification: Notification) {
        guard scale != appliedScale else { return }
        apply(theme: theme)
    }

    /// Grows or shrinks the panel with its top edge fixed.
    private func resize(height h: CGFloat) {
        var f = panel.frame
        guard abs(f.height - h) > 0.01 || abs(f.width - CGFloat(theme.window.width)) > 0.01 else { return }
        let top = f.maxY
        f.size = NSSize(width: CGFloat(theme.window.width), height: h)
        f.origin.y = top - h
        panel.setFrame(f, display: false)
        panel.invalidateShadow()  // the window's shape changed
    }

    /// Centred horizontally on the screen under the pointer, top edge in the upper part.
    private func positionPanel() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let vf = screen?.visibleFrame else { return }
        let top = vf.maxY - (vf.height * 0.16).rounded()
        let f = panel.frame
        panel.setFrameOrigin(NSPoint(x: (vf.midX - f.width / 2).rounded(), y: top - f.height))
    }

    // MARK: Show and hide

    /// The hotkey handler calls this with the time it was entered.
    public func toggle(handlerEntry: Double, eventAgeMs: Double? = nil) {
        if PanelController.toggleHides(onScreen: panel.isVisible, fading: hideFade.isFading) {
            hide()
        } else {
            show(handlerEntry: handlerEntry, eventAgeMs: eventAgeMs)
        }
    }

    /// The shortcut hides a panel that is up, and shows one that is hidden or fading out: a
    /// press during the fade brings the panel straight back.
    static func toggleHides(onScreen: Bool, fading: Bool) -> Bool { onScreen && !fading }

    public func show(handlerEntry t0: Double = CACurrentMediaTime(), eventAgeMs: Double? = nil, fromHotkey: Bool = true) {
        show(handlerEntry: t0, eventAgeMs: eventAgeMs, fromHotkey: fromHotkey, modifiers: hotkeyModifiers, scope: nil)
    }

    /// What a press of a scope's own shortcut (Clipboard History) does.
    public enum ScopePress: Equatable, Sendable {
        /// The panel is hidden or fading out: show it in the scope.
        case show
        /// The panel is up showing something else: switch to the scope in place.
        case switchTo
        /// The panel is up in the scope the shortcut opened (filtered or not): hide it, as the
        /// launcher's shortcut hides the launcher.
        case hide
    }

    static func scopePress(onScreen: Bool, fading: Bool, inScope: Bool) -> ScopePress {
        guard toggleHides(onScreen: onScreen, fading: fading) else { return .show }
        return inScope ? .hide : .switchTo
    }

    /// The Clipboard History shortcut: shows the launcher in `scope` (see `ScopePress`). Its
    /// chord's modifiers, still held as the first letters are typed, are not applied to them.
    /// Not Instant Send: a press of this chord is never a hold.
    @discardableResult
    public func toggle(scope: SearchScope, handlerEntry: Double, eventAgeMs: Double? = nil,
                       modifiers: NSEvent.ModifierFlags) -> ScopePress {
        let press = PanelController.scopePress(onScreen: panel.isVisible, fading: hideFade.isFading,
                                               inScope: launcher.isPresenting(scope))
        switch press {
        case .hide: hide()
        case .switchTo:
            // As `show` does for the keyboard: the field takes the keys (ask mode's prompt may
            // have had them), and the chord's modifiers still held do not alter the first letters.
            launcher.present(scope: scope)
            if launcher.content.field.currentEditor() == nil { panel.makeFirstResponder(launcher.content.field) }
            launcher.content.styleFieldEditor()
            armFirstKeys(fromHotkey: true, modifiers: modifiers, at: handlerEntry)
            // As after a show: the history is on screen first, then the providers look again
            // (a copy made just before the press joins it as the selected first row).
            CATransaction.flush()
            launcher.launcherDidShow()
        case .show: show(handlerEntry: handlerEntry, eventAgeMs: eventAgeMs, fromHotkey: true, modifiers: modifiers, scope: scope)
        }
        return press
    }

    private func show(handlerEntry t0: Double, eventAgeMs: Double?, fromHotkey: Bool, modifiers: NSEvent.ModifierFlags,
                      scope: SearchScope?) {
        let interval = Signposts.signposter.beginInterval("HotkeyToShown")
        // Back mid-fade: the fade ends here (with its reset) instead of holding the show up.
        hideFade.finishNow(fadingWindow)
        if scope == nil { launcher.willShow() }   // kept input, or the empty state if its time is up (SPEC 24)
        willShow?()              // the app's newer-build check and What's New line, for the header
        if let scope { launcher.present(scope: scope) }   // over kept input and the idle header
        positionPanel()
        panel.orderFrontRegardless()
        panel.makeKey()
        if launcher.content.field.currentEditor() == nil { panel.makeFirstResponder(launcher.content.field) }
        launcher.content.styleFieldEditor()
        armFirstKeys(fromHotkey: fromHotkey, modifiers: modifiers, at: t0)
        let t1 = CACurrentMediaTime()
        CATransaction.flush()
        let t2 = CACurrentMediaTime()
        Signposts.signposter.endInterval("HotkeyToShown", interval)
        // Only real hotkey presses are recorded.
        if fromHotkey, let recorder {
            var ms = ["handler_to_ordered_front": (t1 - t0) * 1000, "handler_to_commit": (t2 - t0) * 1000]
            if let eventAgeMs { ms["event_to_handler"] = eventAgeMs }
            recorder.record(kind: "show", ms: ms)
        }
        // After the panel is on screen and outside the timed interval: providers refresh what
        // depends on the moment (running apps, mounted disks) in the background.
        launcher.launcherDidShow()
    }

    /// Fades the panel out (P7) and then resets the launcher, so the next show has nothing to
    /// compute and looks like the first. The reset waits for the fade: done at once, it would
    /// change the rows and the panel's height while they are still fading.
    ///
    /// The keyboard goes back to the app behind at once, not after the fade: the panel's content
    /// moves into `ghost`, a window that can never be key, which fades in its place while the
    /// panel itself is ordered out (that is what hands key focus back). Keys typed during the
    /// fade reach the app behind. When the fade ends, or a show cuts it short, the content
    /// moves back into the panel before the launcher resets.
    public func hide() {
        guard isVisible else { return }
        guard panel.isVisible, !hideFade.reduceMotion() else {
            panel.orderOut(nil)
            didHide()
            return
        }
        let content = launcher.content
        let ghost = fadeGhost()
        ghost.appearance = panel.appearance
        ghost.setFrame(panel.frame, display: false)
        panel.contentView = NSView(frame: content.frame)
        ghost.contentView = content
        ghost.alphaValue = 1
        ghost.orderFrontRegardless()
        panel.isClosing = true
        panel.orderOut(nil)
        hideFade.begin(ghost) { [weak self, weak ghost] in
            guard let self else { return }
            ghost?.orderOut(nil)
            ghost?.contentView = NSView()
            self.panel.contentView = content
            self.didHide()
        }
    }

    /// The window the hide fade runs in (see `hide`). Made the first time it is needed.
    private var ghost: FadeGhostPanel?
    private func fadeGhost() -> FadeGhostPanel {
        if let ghost { return ghost }
        let g = FadeGhostPanel(contentRect: panel.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: true)
        g.level = panel.level
        g.collectionBehavior = panel.collectionBehavior
        g.isOpaque = false
        g.backgroundColor = .clear
        g.hasShadow = true
        g.ignoresMouseEvents = true
        g.hidesOnDeactivate = false
        g.isReleasedWhenClosed = false
        g.animationBehavior = .none
        ghost = g
        return g
    }

    /// The window the fade is running in, for `show` to cut it short. Internal for tests.
    var fadingWindow: FadingWindow { ghost ?? panel }

    /// The panel is gone (ordered out, or about to show again): back to the empty state.
    private func didHide() {
        panel.isClosing = false
        firstKey.disarm()
        typeAhead.close()
        launcher.reset()
        onDidHide?()
    }

    /// After the show: the normalizer is armed for a hotkey press, and the type-ahead buffer
    /// opens only if the field is not taking keys yet, so the usual show leaves both idle.
    private func armFirstKeys(fromHotkey: Bool, modifiers: NSEvent.ModifierFlags, at time: TimeInterval) {
        if fromHotkey {
            firstKey.arm(hotkeyModifiers: modifiers, held: currentModifierFlags(), at: time)
        } else {
            firstKey.disarm()
        }
        if fieldTakesKeys { typeAhead.close() } else { typeAhead.open(at: time) }
    }

    /// The panel is key and its field is first responder: a key-down goes into the field.
    private var fieldTakesKeys: Bool {
        panel.isKeyWindow && launcher.content.field.currentEditor() != nil
    }

    /// Every key-down, before the panel's own dispatch. Held while the field is not ready (and
    /// no hold of the shortcut is deciding the panel), otherwise normalised.
    func filterKeyDown(_ event: NSEvent) -> NSEvent? {
        if typeAhead.openedAt != nil {
            if fieldTakesKeys {
                replayTypeAhead(at: event.timestamp)
            } else if !isHolding(), typeAhead.hold(event, at: event.timestamp) {
                takeKeyboardIfReady(at: event.timestamp)
                return nil
            }
        }
        return normalized(event)
    }

    /// The event with the hotkey's trailing Option taken off, if `FirstKeyNormalizer` says so.
    func normalized(_ event: NSEvent) -> NSEvent {
        guard firstKey.isArmed else { return event }
        switch firstKey.decide(modifierFlags: event.modifierFlags, charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                               at: event.timestamp) {
        case .pass:
            return event
        case .rewrite(let characters, let flags):
            guard let plain = FirstKeyNormalizer.rewritten(event, characters: characters, modifierFlags: flags) else { return event }
            recorder?.count("firstKeyRewritten")
            return plain
        }
    }

    /// Gives the field the keyboard if the panel is key, and replays what was held once it has it.
    private func takeKeyboardIfReady(at time: TimeInterval) {
        guard panel.isKeyWindow else { return }
        if launcher.content.field.currentEditor() == nil { panel.makeFirstResponder(launcher.content.field) }
        if fieldTakesKeys { replayTypeAhead(at: time) }
    }

    /// The held keys go into the field in the order they came (each through the normalizer).
    private func replayTypeAhead(at time: TimeInterval) {
        let keys = typeAhead.drain(at: time)
        guard !keys.isEmpty else { return }
        recorder?.count("typeAheadReplayed", by: keys.count)
        for key in keys { panel.sendEvent(key) }
    }

    /// The panel became key: keys held until now can go into the field.
    public func windowDidBecomeKey(_ notification: Notification) {
        guard typeAhead.openedAt != nil else { return }
        takeKeyboardIfReady(at: CACurrentMediaTime())
    }

    /// The panel lost key status: the user clicked elsewhere or another panel took the keyboard.
    public func windowDidResignKey(_ notification: Notification) {
        // A confirmation alert of our own takes key status too; the panel stays for it.
        if NSApp.modalWindow != nil { return }
        hide()
    }

    // MARK: Key equivalents

    /// An accessory app has no menu bar of its own, so the chords a menu would carry are routed
    /// here, through one table (`PanelChord`): Command-comma, Option-Command-I, Command-1 ...
    /// Command-9 for the visible rows, Command-W and Command-Q (`closesPanel`), Emoji & Symbols,
    /// the editing chords and Command-Return (ask mode). Returns false for anything else, which then reaches the field.
    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard let chord = PanelChord.chord(modifiers: event.modifierFlags, characters: ChordCharacters.of(event),
                                           offersUndo: launcher.offersUndo)
        else { return false }
        switch chord {
        case .settings:
            Log.line("panel: Command-comma, opening Settings")
            hide()
            onShowSettings?()
        case .indexAndKeywords:
            Log.line("panel: Option-Command-I, opening Index & Keywords")
            hide()
            onShowIndexAndKeywords?()
        case .commandDigit(let digit):
            launcher.handle(.commandDigit(digit))
        case .closePanel:
            hide()
        case .commandReturn:
            // ASK HOOK: ⌘Return enters ask mode, or hands the prompt over in it. A held key does
            // nothing more; when ask mode does not take it (a scope, selected text held) it goes on
            // to the field as Return.
            if event.isARepeat { return true }
            // With files held on a folder row, ⌘Return moves them there at once (SPEC 24).
            if launcher.sendSelection(modifiers: .command) { return true }
            return launcher.ask.commandReturn()
        case .commandOptionReturn:
            if event.isARepeat { return true }
            return launcher.sendSelection(modifiers: [.command, .option])
        case .quickLook:
            if event.isARepeat { return true }
            launcher.quickLookSelection()
        case .noticeUndo:
            // Once: a held Command-Z must not undo the undo's own outcome as well.
            if event.isARepeat { return true }
            launcher.undoNotice()
        case .characterPalette:
            // The Edit menu's Emoji & Symbols; what is picked goes into the search field.
            NSApp.orderFrontCharacterPalette(nil)
        case .edit(let action):
            // To the panel's own first responder (the field editor) first: with Monocle not
            // active, the nil-targeted search through the key window is the path in doubt.
            if let responder = panel.firstResponder, responder.responds(to: action),
               NSApp.sendAction(action, to: responder, from: self) { return true }
            return NSApp.sendAction(action, to: nil, from: self)
        }
        return true
    }

    /// Command-W closes the panel, as it closes any window. Command-Q closes it too and does NOT
    /// quit Monocle: the panel floats over another app whose menu bar is showing, so the chord
    /// is as likely meant for that app as for the launcher, and a launcher that quit on a slip
    /// of the hand would simply be gone until the next login. Quit Monocle is in the status
    /// menu, and Command-Q quits from the Settings window (ARCHITECTURE section 12).
    static func closesPanel(_ chord: WindowChord?) -> Bool { chord == .close || chord == .quit }

    /// Command-A/C/V/X/Z and Shift-Command-Z, whatever Caps Lock is doing.
    static func editAction(modifiers: NSEvent.ModifierFlags, characters: String?) -> Selector? {
        let mods = modifiers.intersection([.command, .option, .control, .shift])
        guard let c = characters?.lowercased() else { return nil }
        if mods == .command {
            switch c {
            case "a": return #selector(NSText.selectAll(_:))
            case "c": return #selector(NSText.copy(_:))
            case "v": return #selector(NSText.paste(_:))
            case "x": return #selector(NSText.cut(_:))
            case "z": return Selector(("undo:"))
            default: return nil
            }
        }
        if mods == [.command, .shift], c == "z" { return Selector(("redo:")) }
        return nil
    }

    /// Command-comma, the standard Settings chord (SPEC 14), whatever Caps Lock is doing.
    static func isSettingsChord(modifiers: NSEvent.ModifierFlags, characters: String?) -> Bool {
        modifiers.intersection([.command, .option, .control, .shift]) == .command && characters == ","
    }

    /// What the confirmation alert says: the action's own question, or its title with a
    /// question mark; underneath, what the action says will be lost or changed, or the item's
    /// title; the button that goes ahead, named by the action (its own title otherwise); and
    /// whether what it destroys is gone for good (`Action.losesData`: the alert is critical then).
    static func confirmationText(_ action: Action, _ item: Item)
        -> (message: String, informative: String, button: String, losesData: Bool) {
        (action.confirmationMessage ?? "\(action.title)?", action.confirmationDetail ?? item.title,
         action.confirmationButton ?? action.title, action.losesData)
    }

    /// The alert style for a confirmation: critical only where something is lost for good
    /// (Force Quit, Empty Trash, Clear Clipboard History); the ordinary style for Restart, Shut
    /// Down, Quit All and Move to Trash, as in the system's own dialogs.
    static func alertStyle(losesData: Bool) -> NSAlert.Style { losesData ? .critical : .warning }

    /// Asks before an action that says `needsConfirmation`, with the action's own
    /// question, its line about what will be lost and its button name
    /// (`confirmationText`). The alert looks like the system's own Restart and Shut
    /// Down dialogs: the default style, and an ordinary default button that goes
    /// ahead on Return. An action that says `losesData` (Force Quit, Empty Trash,
    /// Clear Clipboard History) gets the critical style instead, the caution mark
    /// the system puts on questions that cannot be taken back. No button is
    /// marked destructive either way: AppKit may guard such a button against the
    /// keyboard, and the user has already pressed Return on the action (see
    /// ARCHITECTURE section 5). An alert needs an active application, so Monocle
    /// activates for it and hands activation straight back to the application the
    /// user was in: Monocle has no window to be active for, and staying active
    /// would leave the keyboard going nowhere. After Cancel the panel is still
    /// showing and takes the keyboard again. Not exercised by any test (no alert
    /// is ever shown in one).
    private func confirm(_ action: Action, _ item: Item) -> Bool {
        let text = PanelController.confirmationText(action, item)
        let alert = NSAlert()
        alert.alertStyle = PanelController.alertStyle(losesData: text.losesData)
        alert.messageText = text.message
        alert.informativeText = text.informative
        // The first button goes ahead and Return presses it, said outright so that it does not
        // depend on what AppKit makes of the button; Escape cancels. The user has just pressed
        // Return on the action, and the alert is the second look.
        let proceed = alert.addButton(withTitle: text.button)
        proceed.keyEquivalent = "\r"
        alert.addButton(withTitle: "Cancel")
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        // A Return key still held down from choosing the action must not answer the question:
        // repeated key-downs are dropped while the alert is up, so only a fresh press confirms.
        let repeats = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { $0.isARepeat ? nil : $0 }
        let confirmed = alert.runModal() == .alertFirstButtonReturn
        if let repeats { NSEvent.removeMonitor(repeats) }
        if let previous, previous.processIdentifier != ProcessInfo.processInfo.processIdentifier { previous.activate() }
        if !confirmed, panel.isVisible { panel.makeKey() }
        return confirmed
    }
}
