import AppKit
import MonocleCore

/// Hosts the panel's own layers (window tint and border, the search box, a search scope's token).
final class ChromeView: NSView {
    let tint = CALayer()
    let searchBox = CALayer()
    /// The search scope's token at the left of the field; hidden outside a scope.
    let token = ScopeTokenLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for l in [tint, searchBox, token] {
            l.cornerCurve = .continuous
            l.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(), "contents": NSNull(),
                         "cornerRadius": NSNull(), "borderColor": NSNull(), "borderWidth": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(l)
        }
        token.isHidden = true
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
    // Clicks on the chrome go to nothing in particular; let the window keep its key status.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Everything the panel shows: the search box with its field, and the result
/// list under it. It has no reference to a window, so tests build one, drive it
/// and render it into a bitmap without anything appearing on screen.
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
    public private(set) var searchHeight: CGFloat = 0
    /// Called when the content wants another height (the row count changed). With
    /// no handler (tests) the view resizes itself.
    public var onPreferredHeightChange: ((CGFloat) -> Void)?

    /// The search scope whose token is in the field (SPEC 16), or nil.
    public private(set) var scopeToken: ScopeToken?
    private var tokenLayout: ScopeTokenLayout?

    private let chrome = ChromeView(frame: .zero)
    private var effect: NSVisualEffectView?
    private var glass: NSGlassEffectView?
    private var shownRows = 0

    public override var isFlipped: Bool { true }

    public init(theme: Theme, visibleRows: Int, scale: CGFloat) {
        style = ThemeStyle(theme)
        self.scale = scale
        layout = RowLayout(style: style, width: theme.window.width - 2 * theme.window.paddingH, scale: scale)
        list = ResultListView(visibleRows: visibleRows)
        super.init(frame: NSRect(x: 0, y: 0, width: theme.window.width, height: 100))
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous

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

        addSubview(chrome)
        addSubview(placeholderLabel)
        addSubview(field)
        addSubview(list)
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
            placeholderLabel.isHidden = !newValue.isEmpty
        }
    }

    public var placeholderText: String {
        get { placeholderLabel.stringValue }
        set { placeholderLabel.stringValue = newValue }
    }

    /// Call after the field's text changed by typing.
    public func textDidChange() { placeholderLabel.isHidden = !field.stringValue.isEmpty }

    // MARK: Theme

    public func apply(theme: Theme, scale: CGFloat) {
        style = ThemeStyle(theme)
        self.scale = scale
        let w = theme.window
        layout = RowLayout(style: style, width: w.width - 2 * w.paddingH, scale: scale)
        appearance = style.appearance
        layer?.cornerRadius = w.cornerRadius

        effect?.isHidden = true
        glass?.isHidden = true
        switch style.backdrop {
        case .opaque:
            break
        case .material(let m):
            let e = effect ?? {
                let e = NSVisualEffectView(frame: bounds)
                e.blendingMode = .behindWindow
                e.state = .active  // stay vibrant while another app is active (the panel never activates us)
                addSubview(e, positioned: .below, relativeTo: chrome)
                effect = e
                return e
            }()
            e.isHidden = false
            e.material = m
            e.appearance = style.appearance
            e.maskImage = LauncherContentView.roundedMask(radius: w.cornerRadius)
        case .glass:
            // Liquid Glass (SPEC 9, "Material"). Only ever seen on screen.
            let g = glass ?? {
                let g = NSGlassEffectView(frame: bounds)
                addSubview(g, positioned: .below, relativeTo: chrome)
                glass = g
                return g
            }()
            g.isHidden = false
            g.cornerRadius = w.cornerRadius
            g.appearance = style.appearance
        }

        chrome.tint.backgroundColor = style.windowBackground
        chrome.tint.cornerRadius = w.cornerRadius
        chrome.tint.borderWidth = w.borderWidth
        chrome.tint.borderColor = style.border
        // Glass has no field box: the field area is the glass itself (DESIGN 2.6).
        chrome.searchBox.backgroundColor = style.backdrop == .glass ? nil : style.searchBackground
        chrome.searchBox.cornerRadius = theme.search.cornerRadius

        field.font = style.searchFont
        field.textColor = style.searchText
        placeholderLabel.font = style.searchFont
        placeholderLabel.textColor = style.placeholder
        placeholderLabel.isHidden = !field.stringValue.isEmpty
        styleFieldEditor()

        // Never size the field below what a label needs in this font.
        field.invalidateIntrinsicContentSize()
        let fieldHeight = ceil(max(field.intrinsicContentSize.height, style.searchLineHeight))
        searchHeight = fieldHeight + 2 * theme.search.paddingV

        applyScopeStyle()
        list.apply(style: style, layout: layout, scale: scale)
        setHeight(rows: shownRows, force: true)
    }

    /// Caret and selection colours live on the field editor, which exists only while the field
    /// is being edited. In a search scope the caret takes the engine's colour.
    public func styleFieldEditor() {
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.insertionPointColor = scopeCaret ?? style.caret
        editor.selectedTextAttributes = [.backgroundColor: style.selection]
    }

    /// The caret's colour while a scope is active: the scope's accent in this theme.
    public var scopeCaret: NSColor? { scopeAccent?.nsColor }
    /// The scope's accent in this theme (`ScopeTokenLayout.accent`), or nil outside a scope.
    public private(set) var scopeAccent: RGBA?

    // MARK: Search scope token

    /// Puts a search scope's token at the left of the field, or takes it away (nil): the token
    /// (tile, name, "›"), the field's text moved to start 8 pt after it, and the scope's accent
    /// on the field box's border (on the panel's edge in a glass theme, which has no box) and on
    /// the caret. Drawn once here, not on each keystroke. The caller sets the placeholder.
    public func setScope(_ token: ScopeToken?) {
        guard token != scopeToken else { return }
        scopeToken = token
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyScopeStyle()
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
        chrome.token.isHidden = false
        var accent = accentColour
        accent.a = ScopeTokenLayout.borderAlpha
        if !hasVisibleFieldBox {
            // No box to outline (glass, or a field drawn on the panel's own colour, as Claude
            // Code's): the accent goes on the panel's edge, so no frame appears only in the scope.
            chrome.tint.borderWidth = max(ScopeTokenLayout.borderWidth, t.window.borderWidth)
            chrome.tint.borderColor = accent.cgColor
        } else {
            chrome.searchBox.borderWidth = ScopeTokenLayout.borderWidth
            chrome.searchBox.borderColor = accent.cgColor
        }
    }

    /// Whether the field sits in a box of its own colour: not in glass, and not where the field
    /// is the panel's own colour.
    var hasVisibleFieldBox: Bool {
        let t = style.theme
        return style.backdrop != .glass && t.resolvedSearchBackground != t.resolvedWindowBackground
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
        super.setFrameSize(newSize)
        layoutChildren()
    }

    private func layoutChildren() {
        let t = style.theme
        let w = t.window
        let size = bounds.size
        chrome.frame = bounds
        effect?.frame = bounds
        glass?.frame = bounds
        chrome.tint.frame = chrome.bounds
        // The chrome view is not flipped: y grows upward there.
        let boxWidth = max(0, size.width - 2 * w.paddingH)
        chrome.searchBox.frame = CGRect(x: w.paddingH, y: size.height - w.paddingV - searchHeight,
                                        width: boxWidth, height: searchHeight)
        let fieldHeight = searchHeight - 2 * t.search.paddingV
        var fieldFrame = NSRect(x: w.paddingH + t.search.paddingH, y: w.paddingV + t.search.paddingV,
                                width: max(0, boxWidth - 2 * t.search.paddingH), height: fieldHeight)
        if let l = tokenLayout {
            // The token sits 8 pt inside the box's leading edge, centred in its height, on whole
            // device pixels; the text starts 8 pt after it.
            let box = chrome.searchBox.frame
            let h = ScopeTokenLayout.height
            let y = ((box.midY - h / 2) * scale).rounded() / scale
            chrome.token.frame = CGRect(x: box.minX + ScopeTokenLayout.inset, y: y, width: l.width, height: h)
            let textX = chrome.token.frame.maxX + ScopeTokenLayout.textGap
            fieldFrame.size.width = max(0, fieldFrame.maxX - textX)
            fieldFrame.origin.x = textX
        }
        field.frame = fieldFrame
        placeholderLabel.frame = fieldFrame
        list.frame = NSRect(x: w.paddingH, y: w.paddingV + searchHeight + t.search.spacing,
                            width: boxWidth, height: CGFloat(shownRows) * layout.height)
    }

    /// The search box in this view's (flipped) coordinates.
    public var searchBoxFrame: CGRect {
        let w = style.theme.window
        return CGRect(x: w.paddingH, y: w.paddingV, width: bounds.width - 2 * w.paddingH, height: searchHeight)
    }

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
        displayIfNeeded()
    }

    // MARK: Off-screen rendering

    /// Draws the content into a bitmap without a window: this view's own layers
    /// through Core Animation, the two text fields through their cells (a single
    /// draw each, exactly what the cell would put on screen).
    ///
    /// Not in the picture: the window shadow, the caret and text selection (they
    /// belong to the field editor, which only exists inside a window), and for
    /// material themes the system blur, replaced by the theme's nominal backdrop
    /// colour so the picture matches what the contrast figures are computed against.
    public func renderImage(scale: CGFloat? = nil) -> CGImage? {
        let s = scale ?? self.scale
        layoutChildren()
        list.flushDisplay()
        chrome.token.displayIfNeeded()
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
            ctx.setFillColor(style.theme.nominalBackdrop.cgColor)
            ctx.fill(full)
        }
        chrome.layer?.render(in: ctx)
        if let listLayer = list.layer, list.frame.height > 0 {
            ctx.saveGState()
            ctx.translateBy(x: list.frame.minX, y: size.height - list.frame.maxY)
            listLayer.render(in: ctx)
            ctx.restoreGState()
        }
        // The fields, in this view's flipped coordinates.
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
