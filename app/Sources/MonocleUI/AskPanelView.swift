import AppKit
import MonocleCore

// Ask mode's drawing (SPEC 15, SPEC 21, design/ask-mockups): the multi-line prompt field with the
// assistant's mark, accent caret, border and glow; the chips; the hint line; the recent prompts as
// rows. It covers the launcher's body while ask mode is on (AskMode.swift puts it there) and
// renders itself into a bitmap for tests, like LauncherContentView.

/// The metrics of the approved ask mockups (design/ask-mockups/README.md, "Metrics").
public enum AskMetrics {
    /// Each further line adds this much to the field (DESIGN 5).
    public static let lineHeight: CGFloat = 22
    /// The field grows to this many lines, then scrolls inside.
    public static let maxLines = 4
    /// The prompt's size (SPEC 21: 17 pt).
    public static let textSize: CGFloat = 17
    public static let markSize: CGFloat = 24
    public static let caretWidth: CGFloat = 2
    public static let caretHeight: CGFloat = 20
    public static let stroke: CGFloat = 1.5
    public static let glowBlur: CGFloat = 8
    public static let chipHeight: CGFloat = 24
    public static let chipGapAbove: CGFloat = 8
    public static let chipGap: CGFloat = 6
    public static let hintGapAbove: CGFloat = 4
    public static let hintBand: CGFloat = 24
    public static let hintSize: CGFloat = 12
    /// Between the prompt's right edge and the field box's.
    public static let textTrailing: CGFloat = 12

    static func borderAlpha(dark: Bool) -> Double { dark ? 0.85 : 0.75 }
    static func glowAlpha(dark: Bool) -> Double { dark ? 0.6 : 0.55 }
    static func selectionAlpha(dark: Bool) -> Double { dark ? 0.45 : 0.28 }

    /// The assistant's accent for the caret, the selection, the border and the glow: its own
    /// colour, as the approved mockups draw it (#D97757, #6F6AF8) in every theme. None of these is
    /// text, so it is not taken toward black to 3:1 as a scope token's text is (that turned Claude's
    /// clay brick-brown on System Light). Only on a field it would all but vanish into (under 2:1,
    /// no shipped theme) is it taken toward black or white as a scope's accent is.
    public static func accent(_ assistant: AskAssistant, theme: Theme) -> RGBA {
        let tile = MonogramTile(colorHex: assistant.accentHex, monogram: "")
        let raw = TileDrawing.color(tile)
        if RGBA.contrast(raw, theme.resolvedSearchBackground) >= minimumAccentContrast { return raw }
        return ScopeTokenLayout.accent(tile, on: theme.resolvedSearchBackground, dark: theme.isDark)
    }

    /// Below this contrast against the field the accent is taken toward black or white.
    public static let minimumAccentContrast = 2.0

    /// The panel's height: 8 + field + (8 + 24 with chips) + 4 + 24 + (8 + n × 44 with rows) + 8.
    public static func panelHeight(theme t: Theme, lines: Int, hasChips: Bool, rows: Int, rowHeight: CGFloat) -> CGFloat {
        var h = t.window.paddingV + fieldHeight(theme: t, lines: lines)
        if hasChips { h += chipGapAbove + chipHeight }
        h += hintGapAbove + hintBand
        if rows > 0 { h += t.search.spacing + CGFloat(rows) * rowHeight }
        return h + t.window.paddingV
    }

    /// 56 for one line, + 22 per further line, up to four (56 / 78 / 100 / 122).
    public static func fieldHeight(theme t: Theme, lines: Int) -> CGFloat {
        t.header.height + CGFloat(min(max(lines, 1), maxLines) - 1) * lineHeight
    }
}

/// The prompt's text view: a 2 pt caret, 20 pt tall and centred on the capitals, in the accent.
final class AskTextView: NSTextView {
    var caretColor: NSColor = .controlAccentColor
    /// The capitals' centre below a line fragment's top.
    var capCentre: CGFloat = 11

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        let r = NSRect(x: rect.minX, y: rect.minY + capCentre - AskMetrics.caretHeight / 2,
                       width: AskMetrics.caretWidth, height: AskMetrics.caretHeight)
        super.drawInsertionPoint(in: r, color: caretColor, turnedOn: flag)
    }

    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        var r = rect
        r.size.width += AskMetrics.caretWidth
        super.setNeedsDisplay(r, avoidAdditionalLayout: flag)
    }
}

/// Holds the panel's own layers, under the text and the rows. Clicks go through it.
final class AskChromeView: NSView {
    let tint = CALayer()
    let field = DrawnLayer()
    let mark = DrawnLayer()
    let placeholder = DrawnLayer()
    let chips = DrawnLayer()
    let hint = DrawnLayer()
    let hairline = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for l in [tint, field, mark, placeholder, chips, hint, hairline] {
            l.cornerCurve = .continuous
            l.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(), "contents": NSNull(),
                         "cornerRadius": NSNull(), "borderColor": NSNull(), "borderWidth": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(l)
        }
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var drawnLayers: [DrawnLayer] { [field, mark, placeholder, chips, hint] }
}

/// Ask mode's panel. The prompt lives in `textView` (multi-line, 17 pt); everything else is
/// drawn from the `AskSession` handed to `show`.
@MainActor
public final class AskPanelView: NSView {
    public let textView: NSTextView
    let scrollView = NSScrollView()
    let recentList: ResultListView
    private let chrome = AskChromeView(frame: .zero)

    public private(set) var style: ThemeStyle
    public private(set) var layout: RowLayout
    public private(set) var scale: CGFloat
    /// The state drawn last.
    public private(set) var session: AskSession?
    /// The accent drawn last.
    public private(set) var accent = RGBA(r: 0.85, g: 0.47, b: 0.34)
    /// The x of a chip's × was clicked.
    public var onRemoveChip: ((Int) -> Void)?
    /// A recent row was clicked or hovered (its index).
    public var onClickRecent: ((Int) -> Void)?
    public var onHoverRecent: ((Int) -> Void)?
    /// Off-screen renders draw the caret where the text view would (it belongs to the window otherwise).
    public var rendersCaret = true

    private var markImage: CGImage?
    /// The app icon drawn as the mark, or nil while the neutral tile is drawn. For tests.
    var shownMark: CGImage? { markImage }
    private var chipCloseRects: [CGRect] = []
    private var lines = 1
    private var rows = 0
    private var capCentre: CGFloat = 11
    private var drawn: Keys?
    private struct Keys: Equatable {
        var field: CGRect
        var height: CGFloat
        var accent: RGBA
        var mark: ObjectIdentifier?
        var markY: CGFloat
        var placeholder: String?
        var chips: [AskAttachment]
        var chipY: CGFloat
        var hint: String
        var hintY: CGFloat
    }

    public override var isFlipped: Bool { true }

    public init(style: ThemeStyle, layout: RowLayout, scale: CGFloat) {
        self.style = style
        self.layout = layout
        self.scale = scale
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 604, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        let tv = AskTextView(frame: NSRect(x: 0, y: 0, width: 604, height: 22), textContainer: container)
        textView = tv
        recentList = ResultListView(visibleRows: 1)
        super.init(frame: NSRect(x: 0, y: 0, width: style.theme.window.width, height: 100))
        wantsLayer = true
        autoresizingMask = [.width, .height]

        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = NSSize(width: 0, height: AskMetrics.lineHeight)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        // The prompt is handed over verbatim: no smart quotes, dashes or replacements.
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.focusRingType = .none
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.focusRingType = .none
        scrollView.documentView = tv

        addSubview(chrome)
        addSubview(scrollView)
        addSubview(recentList)
        recentList.onClick = { [weak self] slot in self?.onClickRecent?(slot) }
        recentList.onHover = { [weak self] slot in self?.onHoverRecent?(slot) }
        apply(style: style, layout: layout, scale: scale)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Style

    private var textFont: NSFont { NSFont.systemFont(ofSize: AskMetrics.textSize) }

    private var textAttributes: [NSAttributedString.Key: Any] {
        let para = NSMutableParagraphStyle()
        para.minimumLineHeight = AskMetrics.lineHeight
        para.maximumLineHeight = AskMetrics.lineHeight
        return [.font: textFont, .foregroundColor: style.searchText, .paragraphStyle: para]
    }

    public func apply(style: ThemeStyle, layout: RowLayout, scale: CGFloat) {
        self.style = style
        self.layout = layout
        self.scale = scale
        appearance = style.appearance
        let t = style.theme
        let w = t.window
        chrome.tint.backgroundColor = style.backdrop == .opaque ? style.windowBackground : nil
        chrome.tint.cornerRadius = w.cornerRadius
        chrome.tint.borderWidth = w.borderWidth
        chrome.tint.borderColor = style.border
        chrome.hairline.backgroundColor = style.separator
        for l in chrome.drawnLayers { l.contentsScale = scale }
        let attrs = textAttributes
        textView.typingAttributes = attrs
        textView.defaultParagraphStyle = attrs[.paragraphStyle] as? NSParagraphStyle
        textView.font = textFont
        textView.textColor = style.searchText
        if let storage = textView.textStorage, storage.length > 0 {
            storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
        }
        textView.textContainer?.size = NSSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude)
        capCentre = AskPanelView.capCentre(attributes: attrs, font: textFont)
        (textView as? AskTextView)?.capCentre = capCentre
        recentList.apply(style: style, layout: layout, scale: scale)
        drawn = nil
        if let session { show(session, mark: markImage) }
    }

    /// Where the capitals' centre sits below a line fragment's top, for this font and line height.
    static func capCentre(attributes: [NSAttributedString.Key: Any], font: NSFont) -> CGFloat {
        let storage = NSTextStorage(string: "X", attributes: attributes)
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: NSSize(width: 1000, height: 1000))
        tc.lineFragmentPadding = 0
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
        lm.ensureLayout(for: tc)
        let baseline = lm.location(forGlyphAt: 0).y
        return baseline - font.capHeight / 2
    }

    // MARK: Geometry (flipped, points)

    private var theme: Theme { style.theme }
    private func px(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }

    /// x = 56: the row titles' edge.
    var textX: CGFloat { theme.window.paddingH + theme.row.paddingH + theme.row.iconSize + theme.row.iconPadding }
    /// 604 in the shipped themes.
    var textWidth: CGFloat { max(40, theme.window.width - theme.window.paddingH - AskMetrics.textTrailing - textX) }
    /// x = 32: the centre line of the header icon and the row icons.
    var iconCentreX: CGFloat { theme.window.paddingH + theme.row.paddingH + theme.row.iconSize / 2 }

    /// The field box.
    public var fieldBox: CGRect {
        let w = theme.window
        return CGRect(x: w.paddingH, y: w.paddingV, width: w.width - 2 * w.paddingH,
                      height: AskMetrics.fieldHeight(theme: theme, lines: lines))
    }
    /// The first line's centre: 28 below the box top, where the one-line field centres its text.
    var firstLineCentre: CGFloat { fieldBox.minY + theme.header.height / 2 }

    /// The prompt's line count as wrapped now (at least 1; a trailing line break counts).
    public var lineCount: Int {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return 1 }
        lm.ensureLayout(for: tc)
        var n = 0
        lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(for: tc)) { _, _, _, _, _ in n += 1 }
        if lm.extraLineFragmentTextContainer != nil { n += 1 }
        return max(1, n)
    }

    /// The height the panel needs for what `show` drew last.
    public var preferredHeight: CGFloat {
        AskMetrics.panelHeight(theme: theme, lines: lines, hasChips: !(session?.attachments.isEmpty ?? true), rows: rows,
                               rowHeight: layout.height)
    }

    // MARK: Text

    /// Forgets everything shown (ask mode ended; the panel is kept for the next time): the prompt,
    /// the session and its chips, the recent rows, and the layers that drew their words.
    public func clear() {
        textView.textStorage?.setAttributedString(NSAttributedString(string: "", attributes: textAttributes))
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        session = nil
        markImage = nil
        chipCloseRects = []
        rows = 0
        lines = 1
        if recentList.shownRowCount > 0 { recentList.update(rows: [], selectedSlot: nil, indicator: nil) }
        recentList.isHidden = true
        for l in [chrome.chips, chrome.hint, chrome.placeholder] {
            l.drawer = nil
            l.contents = nil
        }
        drawn = nil
    }

    /// Replaces the prompt (entering ask mode, picking a recent prompt), caret at the end.
    public func setPrompt(_ text: String) {
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: textAttributes))
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
    }

    // MARK: Drawing

    /// Draws `session`, with `mark` as the assistant's icon (nil: the neutral tile). Returns the
    /// height the panel needs. Each layer is redrawn only when what it shows changed.
    @discardableResult
    public func show(_ session: AskSession, mark: CGImage?, recentIcon: CGImage? = nil) -> CGFloat {
        self.session = session
        markImage = mark
        lines = lineCount
        rows = session.shownRecents.count
        accent = AskMetrics.accent(session.assistant, theme: theme)
        let dark = theme.isDark
        if let tv = textView as? AskTextView { tv.caretColor = accent.nsColor }
        textView.insertionPointColor = accent.nsColor
        var sel = accent
        sel.a = AskMetrics.selectionAlpha(dark: dark)
        textView.selectedTextAttributes = [.backgroundColor: sel.nsColor]

        if rows > 0 {
            let symbolIcon = ItemIcon.symbol(AskMode.recentSymbol)
            let models = session.shownRecents.enumerated().map { i, text in
                RowModel(key: "ask.recent.\(i):" + text, title: AskSession.oneLine(text), subtitle: "", hint: "",
                         icon: recentIcon, iconIsTemplate: recentIcon != nil || symbolIcon.isTemplateSymbol)
            }
            if recentList.visibleRows != rows { recentList.setVisibleRows(rows) }
            recentList.update(rows: models, selectedSlot: session.selectedRecent, indicator: nil)
        } else if recentList.shownRowCount > 0 {
            recentList.update(rows: [], selectedSlot: nil, indicator: nil)
        }
        recentList.isHidden = rows == 0
        layoutPanel()
        return preferredHeight
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutPanel()
    }

    private func layoutPanel() {
        guard let session else { return }
        let t = theme
        let size = bounds.size
        func up(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        chrome.frame = bounds
        chrome.tint.frame = chrome.bounds

        let box = fieldBox
        let centre = firstLineCentre
        let scale = self.scale
        let dark = t.isDark
        let accent = self.accent
        var keys = Keys(field: box, height: size.height, accent: accent, mark: markImage.map { ObjectIdentifier($0) }, markY: centre,
                        placeholder: AskSession.isBlank(textView.string) && textView.string.isEmpty ? session.placeholder : nil,
                        chips: session.attachments, chipY: 0, hint: session.hint, hintY: 0)

        // Field: glow outside the box, the theme's field fill, the accent border inside. The layer
        // is the box plus the glow's margin, placed like the other layers, and draws the box centred
        // in itself: what it draws does not depend on whether the context it is handed is flipped
        // (on screen it was, and a full-panel drawing put the box 28 pt low, over the hint).
        let glowMargin = AskMetrics.glowBlur * 2
        chrome.field.frame = up(box.insetBy(dx: -glowMargin, dy: -glowMargin))
        if keys.field != drawn?.field || keys.height != drawn?.height || keys.accent != drawn?.accent {
            let fill = style.searchBackground
            let radius = CGFloat(t.search.cornerRadius)
            chrome.field.drawer = { ctx, b in
                let boxUp = b.insetBy(dx: glowMargin, dy: glowMargin)
                let path = continuousRoundedPath(boxUp, radius: radius)
                ctx.saveGState()
                ctx.addRect(b.insetBy(dx: -40, dy: -40))
                ctx.addPath(path)
                ctx.clip(using: .evenOdd)
                var glow = accent
                glow.a = AskMetrics.glowAlpha(dark: dark)
                ctx.setShadow(offset: .zero, blur: AskMetrics.glowBlur * scale / 2, color: glow.cgColor)  // as NSShadow draws blur 8 in the mockups
                ctx.setFillColor(accent.cgColor)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()
                ctx.setFillColor(fill)
                ctx.addPath(path)
                ctx.fillPath()
                var border = accent
                border.a = AskMetrics.borderAlpha(dark: dark)
                let inset = AskMetrics.stroke / 2
                ctx.addPath(continuousRoundedPath(boxUp.insetBy(dx: inset, dy: inset), radius: max(0, radius - inset)))
                ctx.setStrokeColor(border.cgColor)
                ctx.setLineWidth(AskMetrics.stroke)
                ctx.strokePath()
            }
            chrome.field.setNeedsDisplay()
        }

        // Mark: the assistant's own app icon, 24 pt, centred on x = 32 and on the first line.
        // The layer holds the whole icon box; an app icon's body (824/1024 of it) is the 24 pt mark.
        let side = (AskMetrics.markSize * 1024 / 824).rounded()
        let markRect = CGRect(x: px(iconCentreX - side / 2), y: px(centre - side / 2), width: side, height: side)
        chrome.mark.frame = up(markRect)
        if keys.mark != drawn?.mark || keys.accent != drawn?.accent || drawn == nil {
            let image = markImage
            // The neutral tile still says which assistant: its glyph and a faint fill take the accent.
            let tileFill = AskPanelView.neutralTileFill(accent: accent, dark: dark)
            let glyph = SymbolMask.make("text.bubble", pointSize: 12, weight: .medium, scale: scale)
            let ink = accent.cgColor
            chrome.mark.drawer = { ctx, b in
                ctx.interpolationQuality = .high
                if let image {
                    ctx.draw(image, in: b)
                } else {
                    // Not installed: a neutral tile, not a made-up logo.
                    let m = AskMetrics.markSize
                    let tile = CGRect(x: b.midX - m / 2, y: b.midY - m / 2, width: m, height: m).insetBy(dx: 1, dy: 1)
                    ctx.addPath(continuousRoundedPath(tile, radius: tile.width * 0.2245))
                    ctx.setFillColor(tileFill)
                    ctx.fillPath()
                    glyph?.draw(centredOn: CGPoint(x: b.midX, y: b.midY), color: ink, scale: scale, in: ctx)
                }
            }
            chrome.mark.setNeedsDisplay()
        }

        // The prompt: from x = 56, wrapping at 604, the first line's capitals centred 28 below the box top.
        let baseline = px(centre + textFont.capHeight / 2)
        let fragmentTop = baseline - (capCentre + textFont.capHeight / 2)
        let shown = CGFloat(min(lines, AskMetrics.maxLines)) * AskMetrics.lineHeight
        scrollView.frame = NSRect(x: textX, y: fragmentTop, width: textWidth, height: shown)
        textView.frame.size.width = textWidth

        // Placeholder ("Ask Claude") on the same baseline while the field is empty.
        chrome.placeholder.isHidden = keys.placeholder == nil
        chrome.placeholder.frame = up(CGRect(x: textX, y: fragmentTop, width: textWidth, height: AskMetrics.lineHeight))
        if let text = keys.placeholder, text != drawn?.placeholder || chrome.placeholder.drawer == nil {
            let line = TextLine(text, font: textFont, color: style.placeholder.cgColor)
            let fromTop = capCentre + textFont.capHeight / 2
            chrome.placeholder.drawer = { ctx, b in line.draw(x: 0, baseline: b.height - fromTop, in: ctx) }
            chrome.placeholder.setNeedsDisplay()
        }

        // Chips: 8 below the field, from x = 56.
        var y = box.maxY
        chipCloseRects = []
        if !session.attachments.isEmpty {
            y += AskMetrics.chipGapAbove
            keys.chipY = y
            let layout = AskPanelView.chipLayout(session.attachments, x: textX, maxX: box.maxX)
            chipCloseRects = layout.map { CGRect(x: $0.close.minX - 4, y: y + $0.close.minY - 4, width: $0.close.width + 8,
                                                 height: $0.close.height + 8) }
            chrome.chips.frame = up(CGRect(x: 0, y: y, width: size.width, height: AskMetrics.chipHeight))
            if keys.chips != drawn?.chips || keys.chipY != drawn?.chipY {
                let fill = AskPanelView.chipFill(style)
                let nameColor = style.title.color, xColor = style.subtitle.color
                let font = NSFont.systemFont(ofSize: 12)
                let xmark = SymbolMask.make("xmark", pointSize: 8, weight: .bold, scale: scale)
                let icons = session.attachments.map { a -> (SymbolMask?, CGColor) in
                    let kind = AskPanelView.chipSymbol(for: a)
                    return (SymbolMask.make(kind.name, pointSize: 12, weight: .regular, scale: scale), kind.color ?? xColor)
                }
                chrome.chips.drawer = { ctx, b in
                    for (i, chip) in layout.enumerated() {
                        let r = CGRect(x: chip.frame.minX, y: b.height - chip.frame.maxY, width: chip.frame.width, height: chip.frame.height)
                        ctx.addPath(continuousRoundedPath(r, radius: r.height / 2))
                        ctx.setFillColor(fill)
                        ctx.fillPath()
                        icons[i].0?.draw(centredOn: CGPoint(x: r.minX + 6 + 8, y: r.midY), color: icons[i].1, scale: scale, in: ctx)
                        var name = TextLine(chip.name, font: font, color: nameColor)
                        name.fit(AskPanelView.chipNameMax, .middle)
                        let base = ((r.midY - font.capHeight / 2) * scale).rounded() / scale
                        name.draw(x: r.minX + 6 + 16 + 5, baseline: base, in: ctx)
                        xmark?.draw(centredOn: CGPoint(x: r.maxX - 8 - (xmark?.size.width ?? 8) / 2, y: r.midY), color: xColor,
                                    scale: scale, in: ctx)
                    }
                }
                chrome.chips.setNeedsDisplay()
            }
            y += AskMetrics.chipHeight
        }
        chrome.chips.isHidden = session.attachments.isEmpty

        // Hint: 4 below, a 24 pt band, 12 pt secondary at x = 56.
        y += AskMetrics.hintGapAbove
        keys.hintY = y
        chrome.hint.frame = up(CGRect(x: textX, y: y, width: max(0, size.width - textX - 20), height: AskMetrics.hintBand))
        if keys.hint != drawn?.hint || keys.hintY != drawn?.hintY || drawn == nil {
            let font = NSFont.systemFont(ofSize: AskMetrics.hintSize)
            var line = TextLine(keys.hint, font: font, color: style.subtitle.color)
            line.fit(max(0, size.width - textX - 20), .end)
            chrome.hint.drawer = { ctx, b in
                let base = ((b.midY - font.capHeight / 2) * scale).rounded() / scale
                line.draw(x: 0, baseline: base, in: ctx)
            }
            chrome.hint.setNeedsDisplay()
        }
        y += AskMetrics.hintBand

        // Recent prompts: an 8 pt gap with a hairline centred in it, then 44 pt rows.
        let w = t.window
        chrome.hairline.isHidden = rows == 0
        if rows > 0 {
            let lineY = px(y + t.search.spacing / 2 - 0.25)
            chrome.hairline.frame = up(CGRect(x: w.paddingH, y: lineY, width: size.width - 2 * w.paddingH, height: 0.5))
            recentList.frame = NSRect(x: w.paddingH, y: y + t.search.spacing, width: size.width - 2 * w.paddingH,
                                      height: CGFloat(rows) * layout.height)
        }
        drawn = keys
        CATransaction.commit()
    }

    /// Layout and drawing now (the keystroke path), inside the caller's transaction.
    public func displayNow() {
        layoutSubtreeIfNeeded()
        recentList.flushDisplay()
        for l in chrome.drawnLayers where !l.isHidden { l.displayIfNeeded() }
    }

    // MARK: Chips

    struct ChipLayout {
        var name: String
        /// In the chip row's own coordinates (flipped: y from the row's top).
        var frame: CGRect
        var close: CGRect
    }

    /// Capsules from `x`: 6, a 16 pt icon slot, 5, the name (12 pt), 8, the 8 pt ×, 8; 6 between
    /// chips. A name too long for the row is cut in the middle.
    static func chipLayout(_ attachments: [AskAttachment], x: CGFloat, maxX: CGFloat) -> [ChipLayout] {
        let font = NSFont.systemFont(ofSize: 12)
        var out: [ChipLayout] = []
        var cx = x
        for a in attachments {
            var name = TextLine(a.name, font: font, color: CGColor(gray: 0, alpha: 1))
            name.fit(chipNameMax, .middle)
            let xW: CGFloat = 8
            let w = ceil(6 + 16 + 5 + name.width + 8 + xW + 8)
            guard cx + w <= maxX || out.isEmpty else { break }     // chips that do not fit are not drawn
            let frame = CGRect(x: cx, y: 0, width: w, height: AskMetrics.chipHeight)
            let close = CGRect(x: frame.maxX - 8 - xW, y: frame.midY - xW / 2, width: xW, height: xW)
            out.append(ChipLayout(name: a.name, frame: frame, close: close))
            cx = frame.maxX + AskMetrics.chipGap
        }
        return out
    }

    /// A chip's name is cut in the middle past this width.
    static let chipNameMax: CGFloat = 220

    /// The chip's icon: a symbol in the type's colour (the generated page icon is mush at 16 pt).
    static func chipSymbol(for a: AskAttachment) -> (name: String, color: CGColor?) {
        if a.isFolder { return ("folder.fill", RGBA(hex: "#4A9FF5")?.cgColor) }
        switch a.url.pathExtension.lowercased() {
        case "pdf": return ("doc.text.fill", RGBA(hex: "#E5483B")?.cgColor)
        case "png", "jpg", "jpeg", "heic", "gif", "tif", "tiff", "webp": return ("photo.fill", RGBA(hex: "#34A853")?.cgColor)
        default: return ("doc.fill", nil)
        }
    }

    /// `quaternaryLabelColor` on glass and vibrancy; a faint ink on opaque themes (Claude Dark: #FAF9F51A).
    static func chipFill(_ style: ThemeStyle) -> CGColor {
        if style.backdrop != .opaque {
            var c = CGColor(gray: 0.5, alpha: 0.1)
            style.appearance.performAsCurrentDrawingAppearance { c = NSColor.quaternaryLabelColor.cgColor }
            return c
        }
        return style.theme.isDark ? CGColor(srgbRed: 0xFA / 255, green: 0xF9 / 255, blue: 0xF5 / 255, alpha: 0x1A / 255)
            : CGColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x13 / 255, alpha: 0.07)
    }

    /// The tile behind the neutral mark: the accent at 16 % (dark) or 12 % (light).
    static func neutralTileFill(accent: RGBA, dark: Bool) -> CGColor {
        var fill = accent
        fill.a = dark ? 0.16 : 0.12
        return fill.cgColor
    }

    // MARK: Clicks

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return super.hitTest(point) }
        let local = convert(point, from: superview)
        if chipCloseRects.contains(where: { $0.contains(local) }) { return self }
        return super.hitTest(point)
    }

    public override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let i = chipCloseRects.firstIndex(where: { $0.contains(p) }) {
            onRemoveChip?(i)
            return
        }
        window?.makeFirstResponder(textView)
    }

    /// The × of each chip, in this view's (flipped) coordinates. For tests.
    public var chipCloseFrames: [CGRect] { chipCloseRects }

    // MARK: Off-screen rendering

    /// The caret's rectangle (2 × 20, centred on the capitals) at the insertion point, in this
    /// view's coordinates.
    var caretFrame: CGRect? {
        guard let lm = textView.layoutManager, let tc = textView.textContainer, let storage = textView.textStorage else { return nil }
        let range = textView.selectedRange()
        guard range.length == 0 else { return nil }
        lm.ensureLayout(for: tc)
        let index = min(range.location, storage.length)
        var x: CGFloat = 0
        var fragment = CGRect(x: 0, y: 0, width: textWidth, height: AskMetrics.lineHeight)
        if storage.length == 0 {
            x = -2      // before the placeholder, as in the mockups
        } else if index >= storage.length {
            if lm.extraLineFragmentTextContainer != nil {
                fragment = lm.extraLineFragmentRect
                x = 0
            } else {
                let glyph = lm.glyphIndexForCharacter(at: storage.length - 1)
                fragment = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                x = lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).maxX + 1
            }
        } else {
            let glyph = lm.glyphIndexForCharacter(at: index)
            fragment = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            x = fragment.minX + lm.location(forGlyphAt: glyph).x
        }
        let origin = textOriginInPanel
        return CGRect(x: origin.x + x, y: origin.y + fragment.minY + capCentre - AskMetrics.caretHeight / 2,
                      width: AskMetrics.caretWidth, height: AskMetrics.caretHeight)
    }

    /// The text container's origin in this view, after the field's own scrolling.
    private var textOriginInPanel: CGPoint {
        let scrolled = scrollView.contentView.bounds.origin
        return CGPoint(x: scrollView.frame.minX - scrolled.x, y: scrollView.frame.minY - scrolled.y)
    }

    /// Draws the panel into a bitmap without a window: the chrome's layers through Core
    /// Animation, the rows, and the prompt through its layout manager, with the selection and the
    /// caret drawn as the text view draws them. Glass and vibrancy get the flat stand-in colour.
    public func renderImage(scale s: CGFloat? = nil) -> CGImage? {
        let s = s ?? scale
        layoutPanel()
        recentList.flushDisplay()
        for l in chrome.drawnLayers where !l.isHidden { l.displayIfNeeded() }
        let size = bounds.size
        guard size.width > 0, size.height > 0,
              let ctx = CGContext(data: nil, width: Int((size.width * s).rounded()), height: Int((size.height * s).rounded()),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: s, y: s)
        let full = CGRect(origin: .zero, size: size)
        ctx.addPath(continuousRoundedPath(full, radius: theme.window.cornerRadius))
        ctx.clip()
        if style.backdrop != .opaque {
            ctx.setFillColor(style.renderBackdrop.cgColor)
            ctx.fill(full)
        }
        chrome.layer?.render(in: ctx)
        if !recentList.isHidden, let listLayer = recentList.layer, recentList.frame.height > 0 {
            ctx.saveGState()
            ctx.translateBy(x: recentList.frame.minX, y: size.height - recentList.frame.maxY)
            listLayer.render(in: ctx)
            ctx.restoreGState()
        }
        // The prompt, in flipped coordinates, clipped to the field's visible lines.
        ctx.saveGState()
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        let gc = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        ctx.clip(to: scrollView.frame.insetBy(dx: -4, dy: 0))
        let origin = textOriginInPanel
        if let lm = textView.layoutManager, let tc = textView.textContainer {
            let glyphs = lm.glyphRange(for: tc)
            let selection = textView.selectedRange()
            if selection.length > 0 {
                var fill = accent
                fill.a = AskMetrics.selectionAlpha(dark: theme.isDark)
                ctx.setFillColor(fill.cgColor)
                let selGlyphs = lm.glyphRange(forCharacterRange: selection, actualCharacterRange: nil)
                lm.enumerateEnclosingRects(forGlyphRange: selGlyphs, withinSelectedGlyphRange: selGlyphs, in: tc) { rect, _ in
                    ctx.fill(rect.offsetBy(dx: origin.x, dy: origin.y))
                }
            }
            style.appearance.performAsCurrentDrawingAppearance {
                lm.drawGlyphs(forGlyphRange: glyphs, at: origin)
            }
        }
        if rendersCaret, let caret = caretFrame {
            ctx.setFillColor(accent.cgColor)
            ctx.fill(caret)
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

private extension ItemIcon {
    var isTemplateSymbol: Bool { if case .symbol = self { return true } else { return false } }
}
