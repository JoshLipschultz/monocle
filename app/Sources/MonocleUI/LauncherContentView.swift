import AppKit
import MonocleCore

/// What the header at the top of the panel shows (SPEC 19).
///
/// - `item`: LaunchBar's header. The selected item's large icon and name, and what was typed,
///   right-aligned in small capitals. The real field keeps the keyboard, invisible.
/// - `field`: the text modes (a search scope with its token, maths, ask, the clipboard filter,
///   browsing a folder). The band holds the visible field instead, in the same 56 pt, so the
///   list does not move when the mode changes.
public enum LauncherHeader: Equatable {
    case item(HeaderItem)
    case field
}

/// The item header's content. Compared on every keystroke, so the layers redraw only what changed.
public struct HeaderItem: Equatable {
    public var icon: CGImage?
    public var iconIsTemplate: Bool
    public var iconIsTile: Bool
    public var name: String
    /// "Monocle" or "No Results": regular weight in the placeholder colour.
    public var isPlaceholder: Bool
    public var typed: String
    /// Instant Send (SPEC 20): an accent "Send" badge at the right end.
    public var sends: Bool
    /// An action's notice (SPEC 24): a second line under the name.
    public var notice: HeaderNotice?

    public init(icon: CGImage?, iconIsTemplate: Bool = false, iconIsTile: Bool = false, name: String,
                isPlaceholder: Bool = false, typed: String = "", sends: Bool = false, notice: HeaderNotice? = nil) {
        self.icon = icon
        self.iconIsTemplate = iconIsTemplate
        self.iconIsTile = iconIsTile
        self.name = name
        self.isPlaceholder = isPlaceholder
        self.typed = typed
        self.sends = sends
        self.notice = notice
    }

    public static func == (a: HeaderItem, b: HeaderItem) -> Bool {
        a.icon === b.icon && a.iconIsTemplate == b.iconIsTemplate && a.iconIsTile == b.iconIsTile && a.name == b.name
            && a.isPlaceholder == b.isPlaceholder && a.typed == b.typed && a.sends == b.sends && a.notice == b.notice
    }
}

/// The header's second line while an action's notice shows: what went wrong, in the system red,
/// or what was done, dimmed as a subtitle is.
public struct HeaderNotice: Equatable {
    public var message: String
    public var isFailure: Bool
    public init(message: String, isFailure: Bool) {
        self.message = message
        self.isFailure = isFailure
    }
}

/// A layer drawn by a closure, redrawn only when told (`setNeedsDisplay`): the header's parts.
final class DrawnLayer: CALayer {
    var drawer: ((CGContext, CGRect) -> Void)?
    /// Times `draw(in:)` ran, for tests.
    var drawCount = 0
    override init() {
        super.init()
        actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "contents": NSNull(),
                   "backgroundColor": NSNull(), "opacity": NSNull()]
    }
    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
    override func draw(in ctx: CGContext) {
        drawCount += 1
        drawer?(ctx, bounds)
    }
    /// With no drawer the layer shows whatever `contents` was given (a finished bitmap): nothing to draw.
    override func display() {
        guard drawer != nil else { return }
        super.display()
    }
}

/// Hosts the panel's own layers: the window tint and border, the field box, a search scope's
/// token, the field's leading glyph, the header (icon, name, typed text, send badge) and the
/// hairline between the header and the list.
final class ChromeView: NSView {
    let tint = CALayer()
    let searchBox = CALayer()
    /// The search scope's token at the left of the field; hidden outside a scope.
    let token = ScopeTokenLayer()
    let glyph = DrawnLayer()
    let headerIcon = DrawnLayer()
    let headerName = DrawnLayer()
    let headerTyped = DrawnLayer()
    /// The notice line under the name (SPEC 24); hidden while there is none.
    let headerNotice = DrawnLayer()
    let sendBadge = DrawnLayer()
    let hairline = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for l in [tint, searchBox, token, glyph, headerIcon, headerName, headerTyped, headerNotice, sendBadge, hairline] {
            l.cornerCurve = .continuous
            l.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(), "contents": NSNull(),
                         "cornerRadius": NSNull(), "borderColor": NSNull(), "borderWidth": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(l)
        }
        token.isHidden = true
        hairline.isHidden = true
        sendBadge.isHidden = true
        headerNotice.isHidden = true
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
    // Clicks on the chrome go to nothing in particular; let the window keep its key status.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var drawnLayers: [DrawnLayer] { [glyph, headerIcon, headerName, headerTyped, headerNotice, sendBadge] }
}

/// The panel's content when Liquid Glass holds it: the glass view's `contentView` (P1). Flipped
/// like the content view, at its origin, so frames mean the same in both.
final class PanelBody: NSView {
    override var isFlipped: Bool { true }
}

/// Everything the panel shows: the header (or the search box with its field), and the result
/// list under it. It has no reference to a window, so tests build one, drive it and render it
/// into a bitmap without anything appearing on screen.
@MainActor
public final class LauncherContentView: NSView {
    public let field = NSTextField()
    /// Our own placeholder. NSTextField draws its built-in placeholder on a
    /// different baseline from typed text for some fonts (Georgia in Claude
    /// Light rode about 10 pt high and was clipped), so a label that shares the
    /// field's frame and font is used instead: same cell class, same frame,
    /// same font, therefore the same baseline as typed text.
    public let placeholderLabel = NSTextField(labelWithString: "")
    public let list: ResultListView

    public private(set) var style: ThemeStyle
    public private(set) var layout: RowLayout
    public private(set) var scale: CGFloat
    /// The header band's height (the field box fills it in the text modes).
    public private(set) var searchHeight: CGFloat = 0
    /// Called when the content wants another height (the row count changed). With
    /// no handler (tests) the view resizes itself.
    public var onPreferredHeightChange: ((CGFloat) -> Void)?

    /// The search scope whose token is in the field (SPEC 16), or nil.
    public private(set) var scopeToken: ScopeToken?
    private var tokenLayout: ScopeTokenLayout?

    /// What the header shows now. A content view on its own (a theme preview) shows the field and
    /// whatever text it is given; the launcher sets the header for every state it draws.
    public private(set) var header: LauncherHeader = .field
    /// The header's icon before anything is typed: Monocle's own (the app sets it; see `idleIcon`).
    public var idleIcon: CGImage? {
        didSet { if case .item(let h) = header, h.isPlaceholder { setHeaderItem(h, force: true) } }
    }
    /// The panel material for the System themes (SPEC 18). Applying it rebuilds the backdrop.
    public private(set) var material: PanelMaterial = .standard

    private let body = PanelBody(frame: .zero)
    private let chrome = ChromeView(frame: .zero)
    private var effect: NSVisualEffectView?
    private var glass: NSGlassEffectView?
    private var shownRows = 0
    private var magnifier: SymbolMask?
    private var sendGlyph: SymbolMask?

    public override var isFlipped: Bool { true }

    public init(theme: Theme, visibleRows: Int, scale: CGFloat, material: PanelMaterial = .standard) {
        style = ThemeStyle(theme, material: material)
        self.material = material
        self.scale = scale
        layout = RowLayout(style: style, width: theme.window.width - 2 * theme.window.paddingH, scale: scale)
        list = ResultListView(visibleRows: visibleRows)
        super.init(frame: NSRect(x: 0, y: 0, width: theme.window.width, height: 100))
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        body.wantsLayer = true

        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        // Not usesSingleLineMode: that mode places text by the system font's metrics, which
        // drew Georgia and Menlo about 13 pt too high (above the field's own frame). A
        // non-wrapping, scrolling cell is single-line all the same and uses the font's own baseline.
        field.usesSingleLineMode = false
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.lineBreakMode = .byClipping
        field.placeholderString = nil
        placeholderLabel.isEditable = false
        placeholderLabel.isSelectable = false
        placeholderLabel.isBezeled = false
        placeholderLabel.drawsBackground = false
        placeholderLabel.usesSingleLineMode = false
        placeholderLabel.cell?.wraps = false
        placeholderLabel.cell?.isScrollable = true
        placeholderLabel.lineBreakMode = .byClipping
        placeholderLabel.stringValue = "Search"

        body.addSubview(chrome)
        body.addSubview(placeholderLabel)
        body.addSubview(field)
        body.addSubview(list)
        addSubview(body)
        apply(theme: theme, scale: scale)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Text

    public var text: String {
        get { field.stringValue }
        set {
            field.stringValue = newValue
            if let editor = field.currentEditor() {
                editor.selectedRange = NSRange(location: (newValue as NSString).length, length: 0)
            }
            updatePlaceholderVisibility()
        }
    }

    /// Selects everything in the field, so the next key replaces it (kept input on show, a
    /// recalled text). Without a field editor yet, the field selects all of it when it becomes
    /// first responder, as an NSTextField does.
    public func selectAllText() {
        if let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: 0, length: (field.stringValue as NSString).length)
        } else {
            field.selectText(nil)
        }
    }

    public var placeholderText: String {
        get { placeholderLabel.stringValue }
        set { placeholderLabel.stringValue = newValue }
    }

    /// Call after the field's text changed by typing.
    public func textDidChange() { updatePlaceholderVisibility() }

    /// The field editor is composing text (an input method's marked text): the header shows the
    /// field so the composition can be seen.
    public var hasMarkedText: Bool { (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false }

    private func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !field.stringValue.isEmpty || !isFieldShown
    }

    // MARK: Theme

    public func apply(theme: Theme, scale: CGFloat) {
        apply(theme: theme, scale: scale, material: material)
    }

    /// The material choice for the System themes; brand themes are not affected.
    public func setMaterial(_ material: PanelMaterial) {
        guard material != self.material else { return }
        apply(theme: style.theme, scale: scale, material: material)
    }

    public func apply(theme: Theme, scale: CGFloat, material: PanelMaterial) {
        style = ThemeStyle(theme, material: material)
        self.material = material
        self.scale = scale
        let w = theme.window
        layout = RowLayout(style: style, width: w.width - 2 * w.paddingH, scale: scale)
        appearance = style.appearance
        layer?.cornerRadius = w.cornerRadius
        installBackdrop()

        // The glass and the vibrancy are seen through: no tint over them (DESIGN 2.6).
        chrome.tint.backgroundColor = style.backdrop == .opaque ? style.windowBackground : nil
        chrome.tint.cornerRadius = w.cornerRadius
        chrome.tint.borderWidth = w.borderWidth
        chrome.tint.borderColor = style.border
        chrome.searchBox.backgroundColor = style.searchBackground
        chrome.searchBox.cornerRadius = theme.search.cornerRadius
        chrome.hairline.backgroundColor = style.separator
        for l in chrome.drawnLayers { l.contentsScale = scale }

        field.font = style.searchFont
        field.textColor = style.searchText
        placeholderLabel.font = style.searchFont
        placeholderLabel.textColor = style.placeholder
        styleFieldEditor()

        searchHeight = theme.header.height
        magnifier = SymbolMask.make("magnifyingglass", pointSize: 17, weight: .regular, scale: scale)
        sendGlyph = SymbolMask.make("paperplane.fill", pointSize: 11, weight: .semibold, scale: scale)
        let magnifier = self.magnifier, secondary = style.subtitle.color
        chrome.glyph.drawer = { ctx, b in
            magnifier?.draw(centredOn: CGPoint(x: b.midX, y: b.midY), color: secondary, scale: scale, in: ctx)
        }
        chrome.glyph.setNeedsDisplay()

        applyScopeStyle()
        list.apply(style: style, layout: layout, scale: scale)
        applyHeader(force: true)
        setHeight(rows: shownRows, force: true)
    }

    /// Opaque: nothing behind the chrome. Vibrancy: an `NSVisualEffectView` under the body. Glass:
    /// an `NSGlassEffectView` whose `contentView` is the body, the one placement the glass header
    /// guarantees (P1), with no tint colour.
    private func installBackdrop() {
        switch style.backdrop {
        case .glass:
            effect?.removeFromSuperview()
            let g = glass ?? NSGlassEffectView(frame: bounds)
            glass = g
            if g.superview !== self { addSubview(g) }
            if g.contentView !== body {
                body.removeFromSuperview()
                g.contentView = body
            }
            g.style = style.glassStyle
            g.tintColor = style.glassTint
            g.cornerRadius = style.theme.window.cornerRadius
            g.appearance = style.appearance
        case .material(let m):
            if let g = glass, g.contentView === body { g.contentView = nil }
            glass?.removeFromSuperview()
            let e = effect ?? {
                let e = NSVisualEffectView(frame: bounds)
                e.blendingMode = .behindWindow
                e.state = .active  // stay vibrant while another app is active (the panel never activates us)
                return e
            }()
            effect = e
            if e.superview !== self { addSubview(e, positioned: .below, relativeTo: nil) }
            if body.superview !== self { body.removeFromSuperview(); addSubview(body) }
            e.material = m
            e.appearance = style.appearance
            e.maskImage = LauncherContentView.roundedMask(radius: style.theme.window.cornerRadius)
        case .opaque:
            if let g = glass, g.contentView === body { g.contentView = nil }
            glass?.removeFromSuperview()
            effect?.removeFromSuperview()
            if body.superview !== self { body.removeFromSuperview(); addSubview(body) }
        }
    }

    /// Caret and selection colours live on the field editor, which exists only while the field
    /// is being edited. The window's field editor is shared, so this runs whenever the field
    /// takes the keyboard again (show, leaving ask mode, a scope coming or going).
    public func styleFieldEditor() {
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.insertionPointColor = caretColor
        editor.selectedTextAttributes = [.backgroundColor: style.selection]
    }

    /// The caret's colour: the accent. That is the theme's caret (the system accent in the System
    /// themes, a brand theme's own accent), or in a search scope the engine's colour.
    public var caretColor: NSColor { scopeCaret ?? style.caret }
    /// The caret's colour while a scope is active: the scope's accent in this theme.
    public var scopeCaret: NSColor? { scopeAccent?.nsColor }
    /// The scope's accent in this theme (`ScopeTokenLayout.accent`), or nil outside a scope.
    public private(set) var scopeAccent: RGBA?

    // MARK: Header

    /// Whether the header shows the visible field (the text modes).
    public var isFieldShown: Bool { header == .field }

    /// Shows the header for this state. Cheap when nothing changed; when only the typed text
    /// changed, only that layer is redrawn.
    public func setHeader(_ new: LauncherHeader) {
        guard new != header else { return }
        let wasField = isFieldShown
        header = new
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch new {
        case .field:
            applyHeader(force: wasField == false)
        case .item(let item):
            if wasField { applyHeader(force: true) } else { setHeaderItem(item, force: false) }
        }
        CATransaction.commit()
    }

    /// Shows or hides the parts of each header mode, and lays them out.
    private func applyHeader(force: Bool) {
        let fieldShown = isFieldShown
        // The field keeps the keyboard in both modes: invisible, never hidden (a hidden view
        // gives up first responder). Its caret and marked text go with its alpha.
        field.alphaValue = fieldShown ? 1 : 0
        updatePlaceholderVisibility()
        chrome.searchBox.isHidden = !fieldShown
        chrome.glyph.isHidden = !fieldShown || scopeToken != nil
        chrome.token.isHidden = !fieldShown || scopeToken == nil
        for l in [chrome.headerIcon, chrome.headerName, chrome.headerTyped] { l.isHidden = fieldShown }
        if case .item(let item) = header {
            setHeaderItem(item, force: force)
        } else {
            chrome.sendBadge.isHidden = true
            chrome.headerNotice.isHidden = true
        }
        layoutChildren()
    }

    /// The header's band in this view's (flipped) coordinates.
    private var headerBand: CGRect {
        let w = style.theme.window
        return CGRect(x: w.paddingH, y: w.paddingV, width: bounds.width - 2 * w.paddingH, height: searchHeight)
    }

    /// The x of the shared centre line of the header icon, the field glyph and the row icons (32).
    private var iconCentreX: CGFloat {
        let t = style.theme
        return t.window.paddingH + t.row.paddingH + t.row.iconSize / 2
    }

    /// What each header layer was last drawn from: a layer is redrawn only when its own key changes
    /// (moving a layer, as a change of the panel's height does, is free).
    private struct HeaderKeys: Equatable {
        var icon: ObjectIdentifier?
        var iconIsTemplate = false
        var iconIsTile = false
        var name = ""
        var nameIsPlaceholder = false
        /// The name's drawn width, and whether it had to be cut.
        var nameWidth: CGFloat = 0
        var nameCut = false
        var typed = ""
        var badgeWidth: CGFloat = 0
        var notice: HeaderNotice?
    }
    private var drawnKeys: HeaderKeys?

    /// Lays out and draws the item header. Each part is redrawn only when its own content changed.
    private func setHeaderItem(_ item: HeaderItem, force: Bool) {
        if force { drawnKeys = nil }
        let t = style.theme
        let s = scale
        func px(_ v: CGFloat) -> CGFloat { (v * s).rounded() / s }
        let height = bounds.height
        let band = headerBand
        // y-up conversions for the chrome's layers.
        func up(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height) }
        let trailing = bounds.width - t.window.paddingH - RowLayout.trailingInset
        let style = self.style
        var keys = HeaderKeys()

        // Icon.
        let iconSide = t.header.iconSize
        let iconRect = CGRect(x: px(iconCentreX - iconSide / 2), y: px(band.midY - iconSide / 2), width: iconSide, height: iconSide)
        chrome.headerIcon.frame = up(iconRect)
        var icon = item.isPlaceholder && item.icon == nil && item.name != LauncherController.noResultsTitle ? idleIcon : item.icon
        // An item whose icon is not drawn yet shows the rows' pending squircle, not a hole.
        if icon == nil, !item.isPlaceholder, !item.name.isEmpty { icon = style.iconPlaceholder }
        let iconIsTemplate = item.iconIsTemplate, iconIsTile = item.iconIsTile
        keys.icon = icon.map { ObjectIdentifier($0) }
        keys.iconIsTemplate = iconIsTemplate
        keys.iconIsTile = iconIsTile
        // Every kind of picture is DRAWN into the layer, as the rows draw theirs. A bitmap set as the
        // layer's contents came out upside down under the chrome's flipped geometry (the idle
        // Monocle icon hung from the top); drawing goes through the context's own transform.
        // Arrowing redraws one 40 pt bitmap, a few microseconds.
        if keys.icon != drawnKeys?.icon || iconIsTemplate != drawnKeys?.iconIsTemplate || iconIsTile != drawnKeys?.iconIsTile {
            chrome.headerIcon.drawer = { ctx, b in
                guard let icon else { return }
                ctx.interpolationQuality = .high
                if iconIsTemplate {
                    ctx.saveGState()
                    ctx.clip(to: b, mask: icon)
                    ctx.setFillColor(style.subtitle.color)
                    ctx.fill(b)
                    ctx.restoreGState()
                } else {
                    ctx.draw(icon, in: b)
                    if iconIsTile {
                        let tile = TileDrawing.rowTileRect(in: b)
                        TileDrawing.drawEdge(in: tile.rect, radius: tile.radius,
                                             color: TileDrawing.edgeColor(selected: false, dark: style.theme.isDark), ctx: ctx)
                    }
                }
            }
            chrome.headerIcon.setNeedsDisplay()
        }

        // Send badge (Instant Send, SPEC 20): an accent capsule at the right end.
        var right = trailing
        chrome.sendBadge.isHidden = !item.sends
        if item.sends {
            let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            let label = TextLine(LauncherContentView.sendBadgeText, font: font, color: style.title.selectedColor)
            let glyph = sendGlyph
            let badgeH: CGFloat = 22
            let glyphW = glyph?.size.width ?? 0
            let badgeW = ceil(8 + glyphW + 4 + label.width + 10)
            let badge = CGRect(x: px(right - badgeW), y: px(band.midY - badgeH / 2), width: badgeW, height: badgeH)
            chrome.sendBadge.frame = up(badge)
            keys.badgeWidth = badgeW
            if badgeW != drawnKeys?.badgeWidth {
                let fill = style.selectedRow, ink = style.title.selectedColor
                chrome.sendBadge.drawer = { ctx, b in
                    ctx.addPath(continuousRoundedPath(b, radius: b.height / 2))
                    ctx.setFillColor(fill)
                    ctx.fillPath()
                    glyph?.draw(centredOn: CGPoint(x: 8 + glyphW / 2, y: b.midY), color: ink, scale: s, in: ctx)
                    let baseline = ((b.midY - font.capHeight / 2) * s).rounded() / s
                    label.draw(x: 8 + glyphW + 4, baseline: baseline, in: ctx)
                }
                chrome.sendBadge.setNeedsDisplay()
            }
            right = badge.minX - RowLayout.textToHintGap
        }

        // Typed text, small capitals, right-aligned in a layer of fixed width (its most), so a
        // keystroke refills the same backing store. A long text keeps its end (what was typed last)
        // and leaves the name most of the room.
        let typedFont = style.typedFont
        let typedRoom = max(60, ((right - iconRect.maxX) / 3).rounded())
        var typed = TextLine(item.typed, font: typedFont, color: style.subtitle.color)
        typed.fit(typedRoom, .start)
        let typedWidth = item.typed.isEmpty ? 0 : ceil(typed.width)
        chrome.headerTyped.frame = up(CGRect(x: right - typedRoom, y: band.minY, width: typedRoom, height: band.height))
        keys.typed = item.typed
        if keys.typed != drawnKeys?.typed {
            chrome.headerTyped.drawer = { ctx, b in
                let baseline = ((b.midY - typedFont.capHeight / 2) * s).rounded() / s
                typed.draw(x: b.maxX - typed.width, baseline: baseline, in: ctx)
            }
            chrome.headerTyped.setNeedsDisplay()
        }

        // Name: from the icon's edge + 8 to the typed text less 16 (README "Header"). Laid out again
        // only when it changed or no longer fits; the typed text growing beside it moves nothing.
        let nameX = iconRect.maxX + 8
        let nameMax = max(0, (typedWidth > 0 ? right - typedWidth - 16 : right) - nameX)
        // A notice line (SPEC 24) sits under the name, and the name moves up to make room: the
        // two lines are centred on the icon together, as a list row's title and subtitle are.
        let noticeShift: CGFloat = item.notice == nil ? 0 : LauncherContentView.noticeNameShift
        chrome.headerNotice.isHidden = item.notice == nil
        if let notice = item.notice {
            let font = LauncherContentView.noticeFont
            let color = notice.isFailure ? style.failure : style.subtitle.color
            var line = TextLine(notice.message, font: font, color: color)
            line.fit(max(0, right - nameX), .end)
            let lineH = ceil(font.ascender - font.descender) + 2
            chrome.headerNotice.frame = up(CGRect(x: nameX, y: px(band.midY + noticeShift - 2), width: max(0, right - nameX),
                                                  height: lineH))
            keys.notice = notice
            if notice != drawnKeys?.notice {
                chrome.headerNotice.drawer = { ctx, b in
                    let baseline = ((b.maxY - 1 - font.ascender) * s).rounded() / s
                    line.draw(x: 0, baseline: baseline, in: ctx)
                }
                chrome.headerNotice.setNeedsDisplay()
            }
        }
        if let drawn = drawnKeys, drawn.name == item.name, drawn.nameIsPlaceholder == item.isPlaceholder, !drawn.nameCut,
           drawn.nameWidth <= nameMax {
            keys.name = drawn.name
            keys.nameIsPlaceholder = drawn.nameIsPlaceholder
            keys.nameWidth = drawn.nameWidth
        } else {
            let font = item.isPlaceholder ? style.headerPlaceholderFont : style.headerFont
            let color = item.isPlaceholder ? style.placeholder.cgColor : style.headerText
            var name = TextLine(item.name, font: font, color: color)
            let full = name.width
            name.fit(nameMax, .end)
            keys.name = item.name
            keys.nameIsPlaceholder = item.isPlaceholder
            keys.nameWidth = name.width
            keys.nameCut = name.width < full
            chrome.headerName.drawer = { ctx, b in
                let baseline = ((b.midY - font.capHeight / 2) * s).rounded() / s
                name.draw(x: 0, baseline: baseline, in: ctx)
            }
            chrome.headerName.setNeedsDisplay()
        }
        // As wide as the name as drawn: a small backing store to fill on each new selection.
        chrome.headerName.frame = up(CGRect(x: nameX, y: band.minY - noticeShift, width: ceil(keys.nameWidth) + 2,
                                            height: band.height))
        drawnKeys = keys
    }

    /// How far the name moves up while a notice line shows under it.
    static let noticeNameShift: CGFloat = 9
    /// The notice line's font: the size of a row's subtitle, so it reads as the name's second line.
    static let noticeFont = NSFont.systemFont(ofSize: 13)

    /// The Instant Send badge's word.
    public static let sendBadgeText = "Send"

    // MARK: Search scope token

    /// Puts a search scope's token at the left of the field, or takes it away (nil): the token
    /// (tile, name, "›"), the field's text moved to start 8 pt after it, and the scope's accent
    /// on the field box's border (on the panel's edge where the field has no box of its own) and
    /// on the caret. Drawn once here, not on each keystroke. The caller sets the placeholder.
    public func setScope(_ token: ScopeToken?) {
        guard token != scopeToken else { return }
        scopeToken = token
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyScopeStyle()
        chrome.glyph.isHidden = !isFieldShown || scopeToken != nil
        chrome.token.isHidden = !isFieldShown || scopeToken == nil
        layoutChildren()
        CATransaction.commit()
        styleFieldEditor()
    }

    private func applyScopeStyle() {
        let t = style.theme
        chrome.tint.borderWidth = t.window.borderWidth
        chrome.tint.borderColor = style.border
        chrome.searchBox.borderWidth = 0
        guard let token = scopeToken else {
            tokenLayout = nil
            scopeAccent = nil
            chrome.token.content = nil
            chrome.token.isHidden = true
            return
        }
        let l = ScopeTokenLayout(token: token, fieldRadius: t.search.cornerRadius, gap: ScopeTokenLayout.inset)
        tokenLayout = l
        chrome.token.contentsScale = scale
        // The name in the theme's primary text colour (a row title's), the chevron in its secondary one.
        let accentColour = ScopeTokenLayout.accent(token.tile, on: t.resolvedSearchBackground, dark: t.isDark)
        scopeAccent = accentColour
        chrome.token.content = .init(token: token, layout: l, accent: accentColour, text: style.title.color, chevron: style.subtitle.color,
                                     dark: t.isDark)
        chrome.token.isHidden = !isFieldShown
        var accent = accentColour
        accent.a = ScopeTokenLayout.borderAlpha
        if !hasVisibleFieldBox {
            // No box to outline (a field drawn on the panel's own colour, as Claude Code's): the
            // accent goes on the panel's edge, so no frame appears only in the scope.
            chrome.tint.borderWidth = max(ScopeTokenLayout.borderWidth, t.window.borderWidth)
            chrome.tint.borderColor = accent.cgColor
        } else {
            chrome.searchBox.borderWidth = ScopeTokenLayout.borderWidth
            chrome.searchBox.borderColor = accent.cgColor
        }
    }

    /// Whether the field sits in a box of its own colour: not where the field is the panel's own
    /// colour. (Glass keeps the box in the text modes: the field must be visible, README.)
    var hasVisibleFieldBox: Bool {
        let t = style.theme
        return t.resolvedSearchBackground != t.resolvedWindowBackground
    }

    /// The token in this view's (flipped) coordinates, or nil outside a scope. For tests.
    public var scopeTokenFrame: CGRect? {
        guard !chrome.token.isHidden else { return nil }
        let f = chrome.token.frame
        return CGRect(x: f.minX, y: bounds.height - f.maxY, width: f.width, height: f.height)
    }

    /// Stretchable mask for the effect view, with rounded corners matching the layers.
    private static func roundedMask(radius: CGFloat) -> NSImage {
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

    // MARK: Geometry

    /// 8 + 56 with no rows; 8 + 56 + 8 + n × 44 + 8 with n (README "Panel").
    public func preferredHeight(rows n: Int) -> CGFloat {
        let t = style.theme
        return t.window.paddingV * 2 + searchHeight + (n > 0 ? t.search.spacing + CGFloat(n) * layout.height : 0)
    }

    private func setHeight(rows n: Int, force: Bool = false) {
        guard force || n != shownRows else { return }
        shownRows = n
        let size = NSSize(width: style.theme.window.width, height: preferredHeight(rows: n))
        if let onPreferredHeightChange, window != nil {
            onPreferredHeightChange(size.height)
            if frame.size != size { setFrameSize(size) }
        } else {
            setFrameSize(size)
        }
        layoutChildren()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        layoutChildren()
        // The header's layers are placed from the bottom (the chrome is not flipped): place them again.
        if changed, case .item(let item) = header { setHeaderItem(item, force: false) }
    }

    private func layoutChildren() {
        let t = style.theme
        let w = t.window
        let size = bounds.size
        body.frame = bounds
        glass?.frame = bounds
        effect?.frame = bounds
        chrome.frame = body.bounds
        chrome.tint.frame = chrome.bounds
        func up(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height) }
        let band = headerBand
        chrome.searchBox.frame = up(band)
        let glyphSide: CGFloat = 24
        chrome.glyph.frame = up(CGRect(x: iconCentreX - glyphSide / 2, y: band.midY - glyphSide / 2, width: glyphSide, height: glyphSide))

        // The field's text starts on the row titles' edge (x = 56) and its capitals are centred
        // in the band, on a whole device pixel.
        let textX = w.paddingH + t.row.paddingH + t.row.iconSize + t.row.iconPadding
        let metrics = (height: style.searchLineHeight, baseline: fieldBaselineFromTop)
        let baseline = ((band.midY + style.searchFont.capHeight / 2) * scale).rounded() / scale
        var fieldFrame = NSRect(x: textX, y: baseline - metrics.baseline, width: max(0, band.maxX - RowLayout.trailingInset - textX),
                                height: metrics.height)
        if let l = tokenLayout {
            // The token sits 8 pt inside the box's leading edge, centred in its height, on whole
            // device pixels; the text starts 8 pt after it.
            let h = ScopeTokenLayout.height
            let y = ((band.midY - h / 2) * scale).rounded() / scale
            let tokenRect = CGRect(x: band.minX + ScopeTokenLayout.inset, y: y, width: l.width, height: h)
            chrome.token.frame = up(tokenRect)
            let x = tokenRect.maxX + ScopeTokenLayout.textGap
            fieldFrame.size.width = max(0, fieldFrame.maxX - x)
            fieldFrame.origin.x = x
        }
        field.frame = fieldFrame
        placeholderLabel.frame = fieldFrame

        let listTop = w.paddingV + searchHeight + t.search.spacing
        list.frame = NSRect(x: w.paddingH, y: listTop, width: max(0, size.width - 2 * w.paddingH), height: CGFloat(shownRows) * layout.height)
        // The hairline between the header and the list, centred in the gap, only while there are rows (P4).
        let line: CGFloat = 0.5
        let lineY = ((band.maxY + t.search.spacing / 2 - line / 2) * scale).rounded() / scale
        chrome.hairline.frame = up(CGRect(x: w.paddingH, y: lineY, width: max(0, size.width - 2 * w.paddingH), height: line))
        chrome.hairline.isHidden = shownRows == 0
    }

    /// Where an AppKit label in the search font puts its baseline from its top.
    private var fieldBaselineFromTop: CGFloat {
        if let cached = fieldBaselineCache, cached.font == style.searchFont { return cached.value }
        let value = ThemeStyle.labelMetrics(style.searchFont).baselineFromTop
        fieldBaselineCache = (style.searchFont, value)
        return value
    }
    private var fieldBaselineCache: (font: NSFont, value: CGFloat)?

    /// The field box (the header band) in this view's (flipped) coordinates.
    public var searchBoxFrame: CGRect { headerBand }

    // MARK: Rows

    /// Shows the visible rows and resizes to fit them, top edge fixed.
    public func setRows(_ rows: [RowModel], selectedSlot: Int?, indicator: (start: Double, length: Double)?) {
        setHeight(rows: min(rows.count, list.visibleRows))
        list.update(rows: rows, selectedSlot: selectedSlot, indicator: indicator)
    }

    public func setVisibleRows(_ n: Int) { list.setVisibleRows(n) }

    /// Layout and drawing now, inside the caller's transaction, so the keystroke interval covers them.
    public func displayNow() {
        layoutSubtreeIfNeeded()
        list.flushDisplay()
        chrome.token.displayIfNeeded()
        for l in chrome.drawnLayers where !l.isHidden { l.displayIfNeeded() }
        displayIfNeeded()
    }

    /// Header redraws so far (icon, name, typed text, badge), for tests.
    var headerDrawCount: (icon: Int, name: Int, typed: Int) {
        (chrome.headerIcon.drawCount, chrome.headerName.drawCount, chrome.headerTyped.drawCount)
    }

    /// The notice line under the header's name is showing (SPEC 24), for tests.
    var isHeaderNoticeShown: Bool { !chrome.headerNotice.isHidden }

    // MARK: Off-screen rendering

    /// Draws the content into a bitmap without a window: this view's own layers
    /// through Core Animation, the two text fields through their cells (a single
    /// draw each, exactly what the cell would put on screen).
    ///
    /// Not in the picture: the window shadow, the caret and text selection (they
    /// belong to the field editor, which only exists inside a window), and for
    /// glass and vibrancy the system material, replaced by a flat stand-in colour
    /// (`ThemeStyle.renderBackdrop`).
    public func renderImage(scale: CGFloat? = nil) -> CGImage? {
        let s = scale ?? self.scale
        if let ask = subviews.lazy.compactMap({ $0 as? AskPanelView }).first(where: { !$0.isHidden }) { return ask.renderImage(scale: s) }  // ASK HOOK
        layoutChildren()
        list.flushDisplay()
        chrome.token.displayIfNeeded()
        for l in chrome.drawnLayers where !l.isHidden { l.displayIfNeeded() }
        let size = bounds.size
        guard size.width > 0, size.height > 0,
              let ctx = CGContext(data: nil, width: Int((size.width * s).rounded()), height: Int((size.height * s).rounded()),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: s, y: s)
        let full = CGRect(origin: .zero, size: size)
        ctx.addPath(continuousRoundedPath(full, radius: style.theme.window.cornerRadius))
        ctx.clip()
        if style.backdrop != .opaque {
            ctx.setFillColor(style.renderBackdrop.cgColor)
            ctx.fill(full)
        }
        chrome.layer?.render(in: ctx)
        if let listLayer = list.layer, list.frame.height > 0 {
            ctx.saveGState()
            ctx.translateBy(x: list.frame.minX, y: size.height - list.frame.maxY)
            listLayer.render(in: ctx)
            ctx.restoreGState()
        }
        // The fields, in this view's flipped coordinates, only where the header shows them.
        guard isFieldShown else { return ctx.makeImage() }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        let gc = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        // A cell draws in its control's own coordinates and clips to the control's bounds,
        // so each field is drawn with the origin moved to its frame.
        func drawCell(of control: NSTextField) {
            guard let cell = control.cell else { return }
            ctx.saveGState()
            ctx.translateBy(x: control.frame.minX, y: control.frame.minY)
            cell.draw(withFrame: control.bounds, in: control)
            ctx.restoreGState()
        }
        style.appearance.performAsCurrentDrawingAppearance {
            if !placeholderLabel.isHidden { drawCell(of: placeholderLabel) }
            if !field.stringValue.isEmpty { drawCell(of: field) }
        }
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
        return ctx.makeImage()
    }

    public func renderPNG(scale: CGFloat? = nil) -> Data? {
        guard let image = renderImage(scale: scale) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
