import AppKit
import QuartzCore
import os

/// Borderless panels cannot become key unless they say so.
final class LauncherPanel: NSPanel {
    var keyEquivalentHandler: ((NSEvent) -> Bool)?
    /// Called just before and just after a key-down is dispatched into the panel,
    /// so the keystroke interval can start at the event instead of the text change.
    var keyDownWillDispatch: ((NSEvent) -> Void)?
    var keyDownDidDispatch: (() -> Void)?
    /// Scripted runs only: while set, the panel acts on `scriptedEvent` alone. Key
    /// presses and clicks from anywhere else (someone using the Mac while the test
    /// has the panel up) are dropped and reported, so they cannot type into the
    /// field, close the panel or end up in the timings.
    var scriptedInputOnly = false
    var scriptedEvent: NSEvent?
    var onForeignInput: ((NSEvent) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ event: NSEvent) {
        if scriptedInputOnly, event !== scriptedEvent {
            switch event.type {
            case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
                onForeignInput?(event)
                return
            case .keyUp, .flagsChanged, .leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDragged, .scrollWheel:
                return
            default:
                break
            }
        }
        guard event.type == .keyDown else { return super.sendEvent(event) }
        keyDownWillDispatch?(event)
        super.sendEvent(event)
        keyDownDidDispatch?()
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if scriptedInputOnly, event !== scriptedEvent {
            onForeignInput?(event)
            return true
        }
        if keyEquivalentHandler?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// What the focus-related state looks like at one instant. Everything here is
/// readable without Accessibility permission.
struct FocusSnapshot {
    var panelVisible: Bool
    var panelIsKey: Bool
    var fieldEditorIsFirstResponder: Bool
    var appIsActive: Bool
    var frontmostPID: pid_t
    var frontmostBundleID: String
    /// NSRunningApplication.isActive of the frontmost app, as the system reports it.
    var frontmostReportsActive: Bool
    var menuBarOwnerPID: pid_t

    var json: [String: Any] {
        [
            "panel_visible": panelVisible, "panel_is_key_window": panelIsKey,
            "field_editor_is_first_responder": fieldEditorIsFirstResponder,
            "nsapp_is_active": appIsActive, "frontmost_bundle_id": frontmostBundleID,
            "frontmost_is_monocle": frontmostPID == ProcessInfo.processInfo.processIdentifier,
            "frontmost_reports_active": frontmostReportsActive,
            "menu_bar_owner_is_monocle": menuBarOwnerPID == ProcessInfo.processInfo.processIdentifier,
        ]
    }
}

/// Owns the two pre-created panels, the search field, the active result list and
/// the keystroke pipeline. All timing probes live here.
@MainActor
final class LauncherController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    let metrics: Metrics
    let apps: [AppEntry]
    let icons: IconCache
    let frames = FrameWaiter()
    let field = NSTextField()
    /// Our own placeholder. NSTextField draws `placeholderAttributedString` on a
    /// different baseline from typed text for some fonts (Georgia in Claude Light
    /// rode about 10 pt high and was clipped), so a label that shares the field's
    /// frame and font is used instead.
    private let placeholderLabel = NSTextField(labelWithString: "Search apps")
    let root = FlippedView()

    var engine: MatchEngine
    private(set) var style: ThemeStyle
    private(set) var focusModel: FocusModel
    private(set) var listKind: ListKind
    private(set) var rows: [RowModel] = []
    private(set) var selected = 0
    private(set) var matchCount = 0
    private(set) var textChangeCount = 0

    /// The self-test keeps the panel up while other apps keep or regain key status.
    var suppressAutoHide = false
    /// Off in scripted runs so Return can never start an app.
    var launchEnabled = true
    /// Set by the self-test just before it drives the field editor.
    var insertCallStart: Double?
    /// Scripted runs: input that did not come from the script and was dropped. Only
    /// what kind of event, how old it was on arrival and the focus state are kept,
    /// never which key. A key-down here is a real key press that reached the panel.
    private(set) var foreignInput: [[String: Any]] = []
    private(set) var foreignKeyDowns = 0
    var scriptedInputOnly = false {
        didSet { for p in panels.values { p.scriptedInputOnly = scriptedInputOnly } }
    }
    /// Self-test only: show focus model (b) the way a declined NSApp.activate() leaves it.
    var simulateActivationRefusal = false
    /// Focus (b) shows that did not become key and were re-shown through the non-activating panel.
    private(set) var activationFallbacks = 0
    /// Times Monocle was found still active with no window after a dismiss and gave activation back.
    private(set) var strandedHandBacks = 0
    /// How long focus (b) waits for the activation to be granted before falling back.
    static let activationGrace = 0.1

    private let panels: [FocusModel: LauncherPanel]
    /// The panel the content is in right now: `focusModel`, except while a refused
    /// focus (b) show is being carried by the non-activating panel.
    private var hostModel: FocusModel
    /// Bumped by every show and hide, so a delayed check knows it is out of date.
    private var visitSerial = 0
    /// The key-down being dispatched: its (clamped) event time and when it reached the panel.
    private var keyOrigin: (eventTime: Double, dispatch: Double)?
    private var appliedScale: CGFloat = 0
    private var glass: NSGlassEffectView?
    private let myPID = ProcessInfo.processInfo.processIdentifier
    private let effect = NSVisualEffectView()
    private let tint = NSView()
    private let searchBox = NSView()
    private var list: ResultList
    private var layout: RowLayout
    private var hits: [Hit] = []
    private var subtitles: [String]
    private var shownRowCount = -1
    private var searchHeight: CGFloat = 0
    private var previousApp: NSRunningApplication?
    private var isHiding = false
    private static let hints = (0..<MatchEngine.topK).map { "\u{2318}\(($0 + 1) % 10)" }

    var panel: LauncherPanel { panels[hostModel]! }
    var listDiagnostics: [String: Any] { list.diagnostics }
    /// True when the active list's view is installed and sized to the rows it shows.
    var listRowsFit: Bool {
        list.view.superview === root && abs(list.view.frame.height - CGFloat(rows.count) * layout.height) < 0.5
    }
    var scale: CGFloat { panel.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    init(apps: [AppEntry], theme: Theme, focus: FocusModel, list kind: ListKind, metrics: Metrics) {
        self.apps = apps
        self.metrics = metrics
        self.icons = IconCache()
        self.engine = MatchEngine(names: apps.map(\.name))
        self.style = ThemeStyle(theme)
        self.focusModel = focus
        self.hostModel = focus
        self.listKind = kind
        self.list = makeResultList(kind)
        self.layout = RowLayout(style: style, width: theme.window.width - 2 * theme.window.paddingH, scale: 2)
        let home = NSHomeDirectory()
        self.subtitles = apps.map { $0.path.hasPrefix(home) ? "~" + $0.path.dropFirst(home.count) : $0.path }
        self.panels = [
            // (a) The previously active app stays active; the panel still becomes key.
            .nonActivating: LauncherController.makePanel(style: [.borderless, .nonactivatingPanel]),
            // (b) An ordinary panel; the app is activated around it.
            .activating: LauncherController.makePanel(style: [.borderless]),
        ]
        super.init()

        root.wantsLayer = true
        root.layer?.masksToBounds = true
        root.layer?.cornerCurve = .continuous
        effect.blendingMode = .behindWindow
        effect.state = .active  // stay vibrant while the app is not active (focus model a)
        effect.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        tint.layer?.cornerCurve = .continuous
        tint.autoresizingMask = [.width, .height]
        searchBox.wantsLayer = true
        searchBox.layer?.cornerCurve = .continuous
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        placeholderLabel.isEditable = false
        placeholderLabel.isSelectable = false
        placeholderLabel.isBezeled = false
        placeholderLabel.drawsBackground = false
        placeholderLabel.usesSingleLineMode = true
        placeholderLabel.lineBreakMode = .byTruncatingTail
        searchBox.addSubview(placeholderLabel)
        searchBox.addSubview(field)
        root.addSubview(effect)
        root.addSubview(tint)
        root.addSubview(searchBox)
        root.addSubview(list.view)
        wire(list)

        for p in panels.values {
            p.delegate = self
            p.keyEquivalentHandler = { [weak self] e in self?.handleKeyEquivalent(e) ?? false }
            p.keyDownWillDispatch = { [weak self] e in
                let now = nowSeconds()
                // NSEvent.timestamp is seconds since start-up, the clock nowSeconds() reads.
                // A stamp that is in the future or over a second old is not believed.
                let age = now - e.timestamp
                self?.keyOrigin = (age >= 0 && age < 1 ? e.timestamp : now, now)
            }
            p.keyDownDidDispatch = { [weak self] in self?.keyOrigin = nil }
            p.onForeignInput = { [weak self] e in self?.noteForeignInput(e) }
        }
        // The empty query's rows (the first ten apps) are there from the first show on.
        matchCount = engine.query("", into: &hits)
        panel.contentView = root
        frames.attach(to: root)
        icons.onUpdate = { [weak self] in self?.iconsChanged() }
        apply(theme: theme)
        positionPanel()
        // Pre-render once so the first hotkey press does not pay for first layout and text setup.
        root.layoutSubtreeIfNeeded()
        root.displayIfNeeded()
    }

    private static func makePanel(style: NSWindow.StyleMask) -> LauncherPanel {
        let p = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: 700, height: 100),
                              styleMask: style, backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false
        p.isMovable = false
        p.isReleasedWhenClosed = false
        p.animationBehavior = .none
        p.worksWhenModal = true
        return p
    }

    private func noteForeignInput(_ e: NSEvent) {
        let isKey = e.type == .keyDown
        if isKey { foreignKeyDowns += 1 }
        guard foreignInput.count < 100 else { return }
        foreignInput.append([
            "kind": isKey ? "key_down" : "mouse_down",
            "age_ms_on_arrival": ((nowSeconds() - e.timestamp) * 100_000).rounded() / 100,
            "panel_is_key_window": panel.isKeyWindow,
            "through_nonactivating_panel": panel.styleMask.contains(.nonactivatingPanel),
            "focus_model": focusModel.rawValue,
            "frontmost_bundle_id": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown",
            "frontmost_is_monocle": NSWorkspace.shared.frontmostApplication?.processIdentifier == myPID,
        ])
    }

    private func wire(_ l: ResultList) {
        l.onClick = { [weak self] i in
            guard let self else { return }
            self.setSelection(i)
            self.launchSelected()
        }
    }

    // MARK: Theme, list and focus switching

    func apply(theme: Theme) {
        style = ThemeStyle(theme)
        let w = theme.window
        for p in panels.values { p.appearance = style.appearance }
        root.layer?.cornerRadius = w.cornerRadius
        effect.isHidden = true
        glass?.isHidden = true
        switch style.backdrop {
        case .opaque:
            break
        case .material(let m):
            effect.isHidden = false
            effect.material = m
            effect.appearance = style.appearance
            effect.maskImage = LauncherController.roundedMask(radius: w.cornerRadius)
        case .glass:
            // Liquid Glass (SPEC 9, "Material"). Only ever seen on screen: the
            // in-process snapshots cannot show it.
            let g = glass ?? {
                let g = NSGlassEffectView(frame: root.bounds)
                g.autoresizingMask = [.width, .height]
                root.addSubview(g, positioned: .below, relativeTo: tint)
                glass = g
                return g
            }()
            g.isHidden = false
            g.cornerRadius = w.cornerRadius
            g.appearance = style.appearance
        }
        tint.layer?.backgroundColor = style.windowBackground.cgColor
        tint.layer?.cornerRadius = w.cornerRadius
        tint.layer?.borderWidth = w.borderWidth
        tint.layer?.borderColor = style.border.cgColor
        searchBox.layer?.backgroundColor = style.searchBackground.cgColor
        searchBox.layer?.cornerRadius = theme.search.cornerRadius
        field.font = style.searchFont
        field.textColor = style.searchText
        field.placeholderAttributedString = nil
        field.placeholderString = nil
        placeholderLabel.font = style.searchFont
        placeholderLabel.textColor = style.placeholder
        placeholderLabel.isHidden = !field.stringValue.isEmpty
        styleFieldEditor()

        appliedScale = scale
        layout = RowLayout(style: style, width: w.width - 2 * w.paddingH, scale: appliedScale)
        // Never size the field below the font's own line height.
        field.invalidateIntrinsicContentSize()
        let lineHeight = NSLayoutManager().defaultLineHeight(for: style.searchFont)
        let fieldHeight = ceil(max(field.intrinsicContentSize.height, lineHeight + 2))
        searchHeight = fieldHeight + 2 * theme.search.paddingV
        searchBox.frame = NSRect(x: w.paddingH, y: w.paddingV, width: w.width - 2 * w.paddingH, height: searchHeight)
        field.frame = NSRect(x: theme.search.paddingH, y: theme.search.paddingV,
                             width: searchBox.frame.width - 2 * theme.search.paddingH, height: fieldHeight)
        placeholderLabel.frame = field.frame
        icons.prepare(apps: apps, pixelSize: Int((theme.row.iconSize * appliedScale).rounded()))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rebuildRows()
        resize(rows: rows.count, force: true)
        list.apply(style: style, layout: layout, scale: appliedScale)
        list.update(rows: rows, selected: selected)
        CATransaction.commit()
    }

    /// The panel moved to a display with another backing scale: icons, text
    /// baselines and layer contents are all prepared per scale.
    func windowDidChangeBackingProperties(_ notification: Notification) {
        guard (notification.object as? NSPanel) === panel, scale != appliedScale else { return }
        apply(theme: style.theme)
    }

    func setList(_ kind: ListKind) {
        guard kind != listKind else { return }
        listKind = kind
        list.view.removeFromSuperview()
        list = makeResultList(kind)
        wire(list)
        root.addSubview(list.view)
        resize(rows: rows.count, force: true)
        list.apply(style: style, layout: layout, scale: scale)
        list.update(rows: rows, selected: selected)
    }

    func setFocusModel(_ model: FocusModel) {
        guard model != focusModel else { return }
        hide(handBack: true)
        focusModel = model
        moveContent(to: model)
    }

    /// Moves the content view into the other pre-created panel.
    private func moveContent(to model: FocusModel) {
        guard model != hostModel else { return }
        let old = panel
        old.makeFirstResponder(nil)  // the field editor belongs to the window it is in
        hostModel = model
        old.contentView = NSView()
        panel.setFrame(old.frame, display: false)
        panel.contentView = root
        frames.attach(to: root)
        panel.invalidateShadow()
    }

    /// Stretchable mask for the effect view, with the same continuous corners as the layers.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        // A continuous corner runs about 1.53 radii along each edge.
        let cap = ceil(radius * 1.6)
        let d = cap * 2 + 1
        let img = NSImage(size: NSSize(width: d, height: d), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setFillColor(.black)
            ctx.addPath(continuousRoundedPath(rect, radius: radius))
            ctx.fillPath()
            return true
        }
        img.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
        img.resizingMode = .stretch
        return img
    }

    private func styleFieldEditor() {
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.insertionPointColor = style.caret
        editor.selectedTextAttributes = [.backgroundColor: style.selection]
    }

    // MARK: Geometry

    private func panelHeight(rows n: Int) -> CGFloat {
        let t = style.theme
        return t.window.paddingV * 2 + searchHeight + (n > 0 ? t.search.spacing + CGFloat(n) * layout.height : 0)
    }

    /// Grows or shrinks the panel to the row count with its top edge fixed.
    private func resize(rows n: Int, force: Bool = false) {
        guard force || n != shownRowCount else { return }
        shownRowCount = n
        let t = style.theme
        let h = panelHeight(rows: n)
        var f = panel.frame
        let top = f.maxY
        f.size = NSSize(width: t.window.width, height: h)
        f.origin.y = top - h
        panel.setFrame(f, display: false)
        panel.invalidateShadow()  // the window's shape changed
        list.view.frame = NSRect(x: t.window.paddingH, y: t.window.paddingV + searchHeight + t.search.spacing,
                                 width: layout.width, height: CGFloat(n) * layout.height)
    }

    /// Centred horizontally on the screen under the pointer, top edge in the upper third.
    private func positionPanel() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let vf = screen?.visibleFrame else { return }
        let top = vf.maxY - (vf.height * 0.16).rounded()
        let f = panel.frame
        panel.setFrameOrigin(NSPoint(x: (vf.midX - f.width / 2).rounded(), y: top - f.height))
    }

    // MARK: Show / hide

    func focusSnapshot() -> FocusSnapshot {
        let front = NSWorkspace.shared.frontmostApplication
        let editor = field.currentEditor()
        return FocusSnapshot(
            panelVisible: panel.isVisible, panelIsKey: panel.isKeyWindow,
            fieldEditorIsFirstResponder: editor != nil && panel.firstResponder === editor,
            appIsActive: NSApp.isActive,
            frontmostPID: front?.processIdentifier ?? -1,
            frontmostBundleID: front?.bundleIdentifier ?? "unknown",
            frontmostReportsActive: front?.isActive ?? false,
            menuBarOwnerPID: NSWorkspace.shared.menuBarOwningApplication?.processIdentifier ?? -1)
    }

    /// The hotkey handler and the self-test both call this.
    func toggle(handlerEntry t0: Double) {
        if panel.isVisible { hide(handBack: true) } else { show(handlerEntry: t0) }
    }

    func show(handlerEntry t0: Double) {
        let interval = signposter.beginInterval("HotkeyToFirstFrame")
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPID {
            previousApp = front
        }
        visitSerial += 1
        positionPanel()
        let p = panel
        switch focusModel {
        case .nonActivating:
            p.orderFrontRegardless()
            p.makeKey()
        case .activating:
            if simulateActivationRefusal {
                p.orderFrontRegardless()  // on screen, app not active, panel not key
            } else {
                NSApp.activate()
                p.makeKeyAndOrderFront(nil)
            }
            verifyActivation(serial: visitSerial)
        }
        if field.currentEditor() == nil { p.makeFirstResponder(field) }
        styleFieldEditor()
        let t1 = nowSeconds()
        CATransaction.flush()
        let t2 = nowSeconds()
        metrics.record("show.handler_to_ordered_front", from: t0, to: t1)
        metrics.record("show.handler_to_ca_flush", from: t0, to: t2)
        signposter.emitEvent("PanelOrderedFront")
        let metrics = self.metrics
        let frameSlot = metrics.slot("show.handler_to_first_frame_callback")
        frames.onNextFrame { info in
            signposter.endInterval("HotkeyToFirstFrame", interval)
            guard let info else { return }
            metrics.record(slot: frameSlot, from: t0, to: info.callback)
        }
    }

    /// Focus (b): activation is a request the system may decline, and then the panel
    /// is on screen without being key, typing goes to the other app and nothing ever
    /// dismisses it. Check once the grace period is over and, if the panel is not
    /// key in an active app, carry this show with the non-activating panel instead.
    private func verifyActivation(serial: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + LauncherController.activationGrace) { [weak self] in
            guard let self, serial == self.visitSerial, self.focusModel == .activating,
                  self.hostModel == .activating, self.panel.isVisible else { return }
            if self.panel.isKeyWindow && NSApp.isActive { return }
            self.activationFallbacks += 1
            logLine("focus b: the panel was not key \(Int(LauncherController.activationGrace * 1000)) ms after the show "
                + "(activation not granted); showing it through the non-activating panel instead")
            self.panel.orderOut(nil)
            self.moveContent(to: .nonActivating)
            self.panel.orderFrontRegardless()
            self.panel.makeKey()
            self.panel.makeFirstResponder(self.field)
            self.styleFieldEditor()
        }
    }

    /// What the workspace says, not NSApp.isActive: that flag also reads true while
    /// the non-activating panel is key and another app is frontmost.
    private var monocleIsTheActiveApp: Bool {
        NSRunningApplication.current.isActive
            || NSWorkspace.shared.frontmostApplication?.processIdentifier == myPID
    }

    private func handActivationBack() {
        if let prev = previousApp, !prev.isTerminated {
            NSApp.yieldActivation(to: prev)
            prev.activate(options: [])
        } else {
            NSApp.deactivate()
        }
    }

    /// Focus (b): after a dismiss, Monocle must not be left as the active app with
    /// no window (keys would go nowhere). Covers a dismiss that did not hand back
    /// (lost key status, a launch that brought nothing forward) and a hand-back the
    /// system did not carry out.
    private func scheduleStrandedCheck(after delay: Double) {
        let serial = visitSerial
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, serial == self.visitSerial, !self.panel.isVisible else { return }
            if RunLoop.current.currentMode == .eventTracking {
                // Our own status menu is open; giving activation away would close it.
                self.scheduleStrandedCheck(after: 0.3)
                return
            }
            guard self.monocleIsTheActiveApp else { return }
            self.strandedHandBacks += 1
            logLine("focus b: Monocle was still the active app with no window after the panel closed; handing activation back")
            self.handActivationBack()
        }
    }

    /// `strandedCheckAfter`: when to check (focus b) that Monocle is not left active
    /// with no window; nil when the caller schedules that itself.
    func hide(handBack: Bool, strandedCheckAfter delay: Double? = 0.3) {
        guard panel.isVisible, !isHiding else { return }
        isHiding = true
        defer { isHiding = false }
        let t0 = nowSeconds()
        visitSerial += 1
        panel.orderOut(nil)
        if hostModel != focusModel { moveContent(to: focusModel) }
        if focusModel == .activating {
            if handBack { handActivationBack() }
            if let delay { scheduleStrandedCheck(after: delay) }
        }
        if !field.stringValue.isEmpty {
            // Reset now so the next show has nothing to compute.
            field.stringValue = ""
            runQuery("", record: false)
        } else if selected != 0 {
            setSelection(0, record: false)
        }
        metrics.record("hide.total", from: t0, to: nowSeconds())
    }

    /// The panel lost key status: the user clicked elsewhere or another panel took the keyboard.
    func dismissForLostKey() {
        hide(handBack: false)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !suppressAutoHide, (notification.object as? NSPanel) === panel else { return }
        dismissForLostKey()
    }

    // MARK: Keystroke pipeline

    func controlTextDidChange(_ obj: Notification) {
        let t = nowSeconds()
        // The keystroke starts at the key-down event when there is one (real presses
        // and the self-test's in-process events), else at the scripted insert call.
        var origin = t
        if let key = keyOrigin {
            metrics.record("key.event_to_dispatch", from: key.eventTime, to: key.dispatch)
            metrics.record("key.dispatch_to_text_change", from: key.dispatch, to: t)
            origin = key.eventTime
        } else if let start = insertCallStart {
            origin = start
        }
        insertCallStart = nil
        metrics.record("key.input_to_text_change", from: origin, to: t)
        runQuery(field.stringValue, record: true, t0: t, origin: origin)
    }

    private func rebuildRows() {
        rows.removeAll(keepingCapacity: true)
        let images = icons.images
        for (slot, hit) in hits.enumerated() {
            rows.append(RowModel(app: hit.id, title: apps[hit.id].name, subtitle: subtitles[hit.id],
                                 hint: LauncherController.hints[slot],
                                 icon: hit.id < images.count ? images[hit.id] : nil))
        }
    }

    /// Text change -> engine -> rows -> layout/display -> CATransaction commit and flush.
    /// Everything runs synchronously on the main thread inside this call. `origin`
    /// is when the input that caused the change arrived (key-down event or insert call).
    func runQuery(_ text: String, record: Bool, t0: Double = nowSeconds(), origin: Double? = nil) {
        placeholderLabel.isHidden = !text.isEmpty
        let wasEnabled = metrics.enabled
        metrics.enabled = wasEnabled && record
        defer { metrics.enabled = wasEnabled }
        textChangeCount += 1
        let keystroke = signposter.beginInterval("Keystroke")

        let engineInterval = signposter.beginInterval("Engine")
        matchCount = engine.query(text, into: &hits)
        signposter.endInterval("Engine", engineInterval)
        let t1 = nowSeconds()

        let rowInterval = signposter.beginInterval("RowUpdate")
        rebuildRows()
        selected = 0
        let metrics = self.metrics
        let completionSlot = metrics.slot("key.to_ca_completion")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock {
            let t = nowSeconds()
            MainActor.assumeIsolated { metrics.record(slot: completionSlot, from: t0, to: t) }
        }
        resize(rows: rows.count)
        list.update(rows: rows, selected: 0)
        signposter.endInterval("RowUpdate", rowInterval)
        let t2 = nowSeconds()

        let displayInterval = signposter.beginInterval("LayoutAndDisplay")
        root.layoutSubtreeIfNeeded()
        list.flushDisplay()
        root.displayIfNeeded()
        signposter.endInterval("LayoutAndDisplay", displayInterval)
        let t3 = nowSeconds()
        CATransaction.commit()
        CATransaction.flush()
        let t4 = nowSeconds()
        signposter.endInterval("Keystroke", keystroke)

        let n = text.utf8.count
        metrics.record("key.engine", from: t0, to: t1)
        metrics.record(n == 0 ? "key.engine.len0" : n == 1 ? "key.engine.len1" : n == 2 ? "key.engine.len2" : "key.engine.len3plus",
                       from: t0, to: t1)
        metrics.record("key.row_update", from: t1, to: t2)
        metrics.record("key.layout_display", from: t2, to: t3)
        metrics.record("key.to_rows_updated", from: t0, to: t2)
        metrics.record("key.to_display_done", from: t0, to: t3)
        metrics.record("key.to_ca_flush", from: t0, to: t4)
        if let origin { metrics.record("key.input_to_ca_flush", from: origin, to: t4) }
    }

    func setSelection(_ index: Int, record: Bool = true) {
        guard rows.indices.contains(index), index != selected else { return }
        let t0 = nowSeconds()
        let interval = signposter.beginInterval("SelectionMove")
        let previous = selected
        selected = index
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        list.select(index, previous: previous)
        let t1 = nowSeconds()
        root.layoutSubtreeIfNeeded()
        list.flushDisplay()
        root.displayIfNeeded()
        let t2 = nowSeconds()
        CATransaction.commit()
        CATransaction.flush()
        let t3 = nowSeconds()
        signposter.endInterval("SelectionMove", interval)
        guard record else { return }
        metrics.record("select.row_update", from: t0, to: t1)
        metrics.record("select.to_display_done", from: t0, to: t2)
        metrics.record("select.to_ca_flush", from: t0, to: t3)
    }

    private func moveSelection(_ delta: Int) {
        guard !rows.isEmpty else { return }
        setSelection((selected + delta + rows.count) % rows.count)
    }

    private func iconsChanged() {
        let images = icons.images
        guard rows.contains(where: { images.indices.contains($0.app) && $0.icon !== images[$0.app] }) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rebuildRows()
        list.update(rows: rows, selected: selected)
        CATransaction.commit()
    }

    // MARK: Keys and actions

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)): moveSelection(-1)
        case #selector(NSResponder.moveDown(_:)): moveSelection(1)
        case #selector(NSResponder.insertNewline(_:)): launchSelected()
        case #selector(NSResponder.cancelOperation(_:)): hide(handBack: true)
        // Tab is reserved for the action list (SPEC 4). Left to the field it would
        // select the whole query, and the next character would replace it.
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): break
        default: return false
        }
        return true
    }

    /// An accessory app has no Edit menu, so the usual editing chords are routed here,
    /// together with Command-1 ... Command-0 for the row hints.
    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        // Only the four chord modifiers count: Caps Lock, the numeric-pad and function bits do not.
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
              let chars = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if let digit = Int(chars), (0...9).contains(digit) {
            let index = (digit + 9) % 10
            guard rows.indices.contains(index) else { return true }
            setSelection(index)
            launchSelected()
            return true
        }
        let action: Selector? = switch chars {
        case "a": #selector(NSText.selectAll(_:))
        case "c": #selector(NSText.copy(_:))
        case "v": #selector(NSText.paste(_:))
        case "x": #selector(NSText.cut(_:))
        default: nil
        }
        guard let action else { return false }
        return NSApp.sendAction(action, to: nil, from: self)
    }

    func launchSelected() {
        guard rows.indices.contains(selected), apps.indices.contains(rows[selected].app) else { return }
        let app = apps[rows[selected].app]
        guard launchEnabled else {
            // Scripted runs: nothing comes forward, which is also how a failed launch looks.
            hide(handBack: false)
            return
        }
        hide(handBack: false, strandedCheckAfter: nil)
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path),
                                           configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            let failure = error?.localizedDescription
            DispatchQueue.main.async {
                if let failure { logLine("launch failed for \(app.path): \(failure)") }
                // If the app came forward Monocle is no longer active and the check does
                // nothing; after a failure, or a launch that never comes forward, it
                // gives activation back to the app the user was in.
                self?.scheduleStrandedCheck(after: failure == nil ? 1.0 : 0)
            }
        }
    }

    // MARK: Hooks for the self-test and snapshots

    /// Types through the field editor, the object real key events end up in.
    /// Returns false when there is no field editor (the caller falls back).
    func typeThroughFieldEditor(_ text: String) -> Bool {
        guard let editor = field.currentEditor() as? NSTextView else { return false }
        insertCallStart = nowSeconds()
        editor.insertText(text, replacementRange: editor.selectedRange())
        return true
    }

    func backspaceThroughFieldEditor() -> Bool {
        guard let editor = field.currentEditor() as? NSTextView else { return false }
        insertCallStart = nowSeconds()
        editor.deleteBackward(nil)
        return true
    }

    /// Sends an in-process key-down through the panel's sendEvent, the entry point
    /// AppKit uses for real key presses: keyDown, key-binding interpretation and
    /// the input context all run. The event is never posted to the system, so the
    /// window server's routing is not involved. Returns false if it could not be built.
    func typeThroughKeyEvent(characters: String, keyCode: UInt16) -> Bool {
        guard panel.isKeyWindow,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: nowSeconds(),
                                           windowNumber: panel.windowNumber, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
        else { return false }
        panel.scriptedEvent = event
        panel.sendEvent(event)
        panel.scriptedEvent = nil
        return true
    }

    /// Builds a Command-key event and offers it as a key equivalent, as AppKit does.
    func commandKeyForTest(_ characters: String, keyCode: UInt16, extraFlags: NSEvent.ModifierFlags) -> Bool {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: extraFlags.union(.command),
                                           timestamp: nowSeconds(), windowNumber: panel.windowNumber, context: nil,
                                           characters: characters, charactersIgnoringModifiers: characters,
                                           isARepeat: false, keyCode: keyCode) else { return false }
        panel.scriptedEvent = event
        defer { panel.scriptedEvent = nil }
        return panel.performKeyEquivalent(with: event)
    }

    /// Arrow keys arrive as doCommand(by:) on the field editor; this takes the same route.
    func commandThroughFieldEditor(_ selector: Selector) -> Bool {
        guard let editor = field.currentEditor() as? NSTextView else {
            return control(field, textView: NSTextView(), doCommandBy: selector)
        }
        editor.doCommand(by: selector)
        return true
    }

    /// Sets the text as if typed, caret at the end (snapshots).
    func setTextForSnapshot(_ text: String) {
        field.stringValue = text
        if let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }
        runQuery(text, record: false)
    }

    /// Snapshot-only states.
    func setRowsForSnapshot(_ custom: [RowModel]) {
        rows = custom
        selected = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        resize(rows: rows.count)
        list.update(rows: rows, selected: 0)
        CATransaction.commit()
    }

    func stripIconsForSnapshot() {
        setRowsForSnapshot(rows.map { RowModel(app: $0.app, title: $0.title, subtitle: $0.subtitle, hint: $0.hint, icon: nil) })
    }

    func selectAllTextForSnapshot() {
        field.currentEditor()?.selectAll(nil)
    }

    /// Fallback when the field has no editor: same handler, minus the text system.
    func setTextDirectly(_ text: String) {
        let t = nowSeconds()
        field.stringValue = text
        runQuery(text, record: true, t0: t, origin: t)
    }

    /// Renders the panel's layer tree into a bitmap in-process (no screen capture).
    /// Window-server effects are not in it: no shadow, and for material themes the
    /// blur is replaced by the theme's nominal backdrop colour (the effect view is
    /// hidden while rendering, so that colour is the only thing under the tint and
    /// the picture matches what CONTRAST.md was computed against).
    func renderPNG() -> Data? {
        root.layoutSubtreeIfNeeded()
        list.flushDisplay()
        root.displayIfNeeded()
        CATransaction.flush()
        let size = root.bounds.size
        let s = scale
        guard let layer = root.layer,
              let ctx = CGContext(data: nil, width: Int(size.width * s), height: Int(size.height * s),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // The root view is flipped, so its layer tree renders y-down; turn it upright.
        ctx.translateBy(x: 0, y: size.height * s)
        ctx.scaleBy(x: s, y: -s)
        let bounds = CGRect(origin: .zero, size: size)
        ctx.addPath(continuousRoundedPath(bounds, radius: style.theme.window.cornerRadius))
        ctx.clip()
        let backdropViews: [NSView] = [effect] + (glass.map { [$0] } ?? [])
        let wasHidden = backdropViews.map(\.isHidden)
        if style.backdrop != .opaque {
            ctx.setFillColor(style.theme.nominalBackdrop.cgColor)
            ctx.fill(bounds)
            for v in backdropViews { v.isHidden = true }
        }
        layer.render(in: ctx)
        for (v, hidden) in zip(backdropViews, wasHidden) { v.isHidden = hidden }
        guard let image = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// The list view's layer tree as it stands right now, as raw pixels. The
    /// self-test compares this straight after a timed update with the same tree a
    /// few frames later: equal means nothing was still waiting to be drawn.
    func listPixels() -> Data? {
        let size = list.view.bounds.size
        guard size.width > 0, size.height > 0, let layer = list.view.layer,
              let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return nil }
        layer.render(in: ctx)
        return Data(bytes: data, count: ctx.bytesPerRow * ctx.height)
    }
}
