import AppKit
import CoreText
import MonocleCore

/// What one visible row shows. The icon is a finished bitmap or nil (placeholder).
public struct RowModel: Equatable {
    /// Identity of what the row shows (item id or action id).
    public var key: String
    public var title: String
    /// The secondary text (SPEC 19), drawn dimmed, trailing and right-aligned: a file's parent
    /// folder name, an answer's expression, an engine's "Search …". Empty for most rows.
    public var subtitle: String
    /// "⌘1" ... "⌘9" for the first nine visible rows: drawn only when the theme shows shortcuts
    /// (`Theme.List.showsShortcuts`, off by default; the chords work either way). "Tab ⇥"
    /// (`RowLayout.scopeHintText`) on a row that Tab takes into a search scope and "↩" on a
    /// scope's submit row are always drawn (SPEC 16: that is how the mode is found), and so is
    /// "⌘Z" on a notice's Undo row (SPEC 24).
    public var hint: String
    public var icon: CGImage?
    public var iconIsTemplate: Bool
    /// The icon is a search engine's tile (`ItemIcon.tile`): a hairline is drawn round it, in the
    /// selection's or the background's terms, so its edge holds on a fill of its own colour.
    public var iconIsTile: Bool
    /// The row can be browsed into (a folder, an action that opens a further list): a chevron at its right end.
    public var browsable: Bool
    /// A one-line notice ("“Report.pdf” could not be moved to the Trash"), not something to run:
    /// never drawn as the selection, with its warning glyph in the theme's warning colour.
    public var isNotice: Bool
    /// One of the recent items on the empty field (SPEC 24): drawn dimmed, its title in the
    /// secondary colour and its icon at 85 %, so the empty panel stays calm. Selected, it is drawn
    /// as any row.
    public var isDimmed: Bool

    public init(key: String, title: String, subtitle: String, hint: String, icon: CGImage?, iconIsTemplate: Bool = false,
                iconIsTile: Bool = false, browsable: Bool = false, isNotice: Bool = false, isDimmed: Bool = false) {
        self.isDimmed = isDimmed
        self.key = key
        self.title = title
        self.subtitle = subtitle
        self.hint = hint
        self.icon = icon
        self.iconIsTemplate = iconIsTemplate
        self.iconIsTile = iconIsTile
        self.browsable = browsable
        self.isNotice = isNotice
    }

    /// The opacity of a dimmed row's icon.
    static let dimmedIconAlpha: CGFloat = 0.85

    /// Hints drawn whatever the theme says: they tell how to enter or run a search scope, or
    /// that Command-Z undoes what was just done.
    static func isScopeHint(_ hint: String) -> Bool {
        hint == RowLayout.scopeHintText || hint == RowLayout.returnHintText || hint == RowLayout.undoHintText
    }

    public static func == (a: RowModel, b: RowModel) -> Bool {
        a.key == b.key && a.icon === b.icon && a.hint == b.hint && a.title == b.title && a.subtitle == b.subtitle
            && a.iconIsTemplate == b.iconIsTemplate && a.iconIsTile == b.iconIsTile && a.browsable == b.browsable
            && a.isNotice == b.isNotice && a.isDimmed == b.isDimmed
    }
}

/// Turns wheel and trackpad deltas into whole rows.
public struct ScrollAccumulator: Equatable, Sendable {
    private var pending: CGFloat = 0
    public init() {}

    /// Rows to move the window by: positive scrolls toward later results.
    /// `deltaY` follows NSEvent (positive = content moves down = earlier results).
    public mutating func rows(deltaY: CGFloat, precise: Bool, rowHeight: CGFloat, ended: Bool = false) -> Int {
        defer { if ended { pending = 0 } }
        guard deltaY != 0, rowHeight > 0 else { return 0 }
        if !precise {
            // A classic wheel: every event is at least one row.
            pending = 0
            let n = max(1, Int(abs(deltaY).rounded()))
            return deltaY > 0 ? -n : n
        }
        if pending != 0 && (pending > 0) != (deltaY > 0) { pending = 0 }  // direction changed
        pending += deltaY
        let whole = (pending / rowHeight).rounded(.towardZero)
        pending -= whole * rowHeight
        return -Int(whole)
    }
}

/// A one-colour symbol drawn once per theme and scale as an alpha mask (the row chevron).
struct SymbolMask {
    var image: CGImage
    /// Its size in points.
    var size: CGSize

    /// `name` at `pointSize` and `weight`, as a mask with the symbol's own bounds, at `scale`.
    static func make(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, scale: CGFloat) -> SymbolMask? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight, scale: .medium)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        else { return nil }
        let size = symbol.size
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                                    | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        symbol.draw(in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage() else { return nil }
        return SymbolMask(image: image, size: CGSize(width: CGFloat(w) / scale, height: CGFloat(h) / scale))
    }

    /// Fills the mask with `color`, centred on `centre` (y-up context, points), on whole device pixels.
    func draw(centredOn centre: CGPoint, color: CGColor, scale: CGFloat, in ctx: CGContext) {
        let x = ((centre.x - size.width / 2) * scale).rounded() / scale
        let y = ((centre.y - size.height / 2) * scale).rounded() / scale
        let rect = CGRect(x: x, y: y, width: size.width, height: size.height)
        ctx.saveGState()
        ctx.clip(to: rect, mask: image)
        ctx.setFillColor(color)
        ctx.fill(rect)
        ctx.restoreGState()
    }
}

/// One line of text set with Core Text, measured once and drawn where it fits.
struct TextLine {
    var line: CTLine
    var width: CGFloat
    let attributes: [NSAttributedString.Key: Any]

    init(_ s: String, font: NSFont, color: CGColor) {
        attributes = [
            NSAttributedString.Key(kCTFontAttributeName as String): font as CTFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attributes))
        width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// Cut to `maxWidth` with an ellipsis (at the end or in the middle) if it is wider.
    mutating func fit(_ maxWidth: CGFloat, _ truncation: CTLineTruncationType) {
        guard width > maxWidth else { return }
        let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: attributes))
        if let cut = CTLineCreateTruncatedLine(line, Double(max(0, maxWidth)), truncation, ellipsis) {
            line = cut
            width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        }
    }

    /// Draws with the baseline at `baseline` (y-up context) and the left edge at `x`.
    func draw(x: CGFloat, baseline: CGFloat, in ctx: CGContext) {
        ctx.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, ctx)
    }
}

/// One visible row: a CALayer whose contents are drawn with Core Text.
final class RowLayer: CALayer {
    var model: RowModel?
    var isSelectedRow = false
    var rowStyle: ThemeStyle?
    var rowLayout: RowLayout?
    /// The chevron of a browsable row, made once per theme and scale by the list.
    var chevron: SymbolMask?
    /// Times `draw(in:)` ran, for tests.
    var drawCount = 0

    override init() {
        super.init()
        needsDisplayOnBoundsChange = true
        cornerCurve = .continuous
        actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull(),
                   "backgroundColor": NSNull(), "cornerRadius": NSNull()]
    }
    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The selection fill is the layer's own background (continuous corners); the
    /// text colours change with it, so the contents are redrawn as well.
    func setSelected(_ on: Bool) {
        isSelectedRow = on
        cornerRadius = rowLayout?.cornerRadius ?? 0
        // A notice is the only row of its list and always "selected"; it is not drawn so, as
        // nothing on it runs (it would read as a button Return presses).
        backgroundColor = on && !(model?.isNotice ?? false) ? rowStyle?.selectedRow : nil
        setNeedsDisplay()
    }

    /// `rect` is row-local with y down; the layer context has y up.
    private func up(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
    }

    /// Font smoothing is left at the context default: that is what an NSTextFieldCell drawing
    /// into the same context produces, pixel for pixel (the prototype turned smoothing off and its
    /// text came out a quarter thinner).
    override func draw(in ctx: CGContext) {
        drawCount += 1
        guard let model, let style = rowStyle, let layout = rowLayout else { return }
        let sel = isSelectedRow && !model.isNotice
        let dimmed = model.isDimmed && !sel
        let iconRect = up(layout.icon)
        if let icon = model.icon {
            ctx.saveGState()
            defer { ctx.restoreGState() }
            if dimmed { ctx.setAlpha(RowModel.dimmedIconAlpha) }
            ctx.interpolationQuality = .high
            if model.iconIsTemplate {
                // A symbol: its alpha is the shape; secondary strength, so a line glyph does not
                // outweigh an application icon (R6, DESIGN 2.3).
                ctx.saveGState()
                ctx.clip(to: iconRect, mask: icon)
                ctx.setFillColor(model.isNotice ? style.warning : sel ? style.title.selectedColor : style.subtitle.color)
                ctx.fill(iconRect)
                ctx.restoreGState()
            } else {
                ctx.draw(icon, in: iconRect)
                if model.iconIsTile {
                    let tile = TileDrawing.rowTileRect(in: iconRect)
                    TileDrawing.drawEdge(in: tile.rect, radius: tile.radius,
                                         color: TileDrawing.edgeColor(selected: sel, dark: style.theme.isDark),
                                         width: sel ? TileDrawing.selectedEdgeWidth : TileDrawing.edgeWidth, ctx: ctx)
                }
            }
        } else if let placeholder = style.iconPlaceholder {
            ctx.draw(placeholder, in: iconRect)
        }

        // Trailing content, right to left: chevron, hint, secondary text. The title takes the rest.
        let y = bounds.height
        var right = layout.trailingEdge
        if model.browsable, let chevron {
            chevron.draw(centredOn: CGPoint(x: right - chevron.size.width / 2, y: y / 2),
                         color: sel ? style.title.selectedColor : style.subtitle.color, scale: contentsScale, in: ctx)
            right -= chevron.size.width + RowLayout.chevronGap
        }
        if !model.hint.isEmpty, style.theme.list.showsShortcuts || RowModel.isScopeHint(model.hint) {
            let hint = TextLine(model.hint, font: style.shortcut.font, color: sel ? style.shortcut.selectedColor : style.shortcut.color)
            hint.draw(x: right - hint.width, baseline: y - layout.hintBaseline, in: ctx)
            right -= hint.width + RowLayout.textToHintGap
        }
        var title = TextLine(model.title, font: style.title.font,
                             color: sel ? style.title.selectedColor : dimmed ? style.subtitle.color : style.title.color)
        let titleX = layout.title.minX
        var titleMax = right - titleX
        if !model.subtitle.isEmpty {
            // The secondary text gives way to the title, down to a minimum, and keeps both ends.
            var secondary = TextLine(model.subtitle, font: style.subtitle.font,
                                     color: sel ? style.subtitle.selectedColor : style.subtitle.color)
            let room = max(RowLayout.minimumSecondaryWidth, right - titleX - title.width - RowLayout.titleToTrailingGap)
            secondary.fit(room, .middle)
            secondary.draw(x: right - secondary.width, baseline: y - layout.secondaryBaseline, in: ctx)
            titleMax = right - secondary.width - RowLayout.titleToTrailingGap - titleX
        }
        title.fit(titleMax, .end)
        title.draw(x: titleX, baseline: y - layout.titleBaseline, in: ctx)
    }
}

/// The result list: a fixed pool of row layers, one per VISIBLE row, plus a
/// slim position indicator. It never knows how many results there are; it is
/// handed the visible rows, so the cost of an update is bounded by the row
/// count on screen (9 by default) however many results the engine returned.
@MainActor
public final class ResultListView: NSView {
    private var slots: [RowLayer] = []
    /// The thin inset lines between rows (SPEC 19), one under each slot but the last.
    private var separators: [CALayer] = []
    private let indicatorLayer = CALayer()
    private var rows: [RowModel] = []
    private var selectedSlot: Int?
    private var style: ThemeStyle?
    private var layout: RowLayout?
    private var scale: CGFloat = 2
    private var indicator: (start: Double, length: Double)?
    private var pressedSlot: Int?
    private var scrollAccumulator = ScrollAccumulator()
    private var chevron: SymbolMask?
    private var hoverArea: NSTrackingArea?
    /// Where the pointer last was, in window coordinates: only a real move selects a row.
    private var lastPointer: NSPoint?
    /// The thumb is showing: it was revealed by a scroll and has not faded yet.
    private var indicatorRevealed = false
    private var cancelIndicatorFade: (@MainActor () -> Void)?

    /// How long the thumb stays after the list last scrolled, as an overlay scroller's does.
    public static let indicatorLinger: TimeInterval = 0.8
    /// How long it takes to fade out.
    public static let indicatorFadeDuration: TimeInterval = 0.25
    /// Runs `work` on the main actor after a delay and returns a way to call it off. The app's is
    /// a main-queue timer; a test passes its own and fires it by hand.
    public var scheduleIndicatorFade: (TimeInterval, @escaping @MainActor () -> Void) -> (@MainActor () -> Void) = { delay, work in
        let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }
    /// System Settings > Accessibility > Display > Reduce motion: the thumb then goes without a fade.
    public var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Mouse-up over the row that took the mouse-down. The argument is the visible slot.
    public var onClick: ((Int) -> Void)?
    /// The pointer moved onto a row (R9, DESIGN 2.4: hover moves the selection, as in
    /// Spotlight). Only a real mouse move counts: a scroll or a keystroke that changes the row
    /// under a still pointer does not. The argument is the visible slot.
    public var onHover: ((Int) -> Void)?
    /// Wheel or trackpad: rows to scroll by (positive = later results).
    public var onScroll: ((Int) -> Void)?

    public init(visibleRows: Int) {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        indicatorLayer.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(),
                                  "opacity": NSNull()]
        indicatorLayer.isHidden = true
        indicatorLayer.opacity = 0
        indicatorLayer.zPosition = 1
        layer?.addSublayer(indicatorLayer)
        setVisibleRows(visibleRows)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    public var visibleRows: Int { slots.count }
    public var shownRowCount: Int { rows.count }
    /// The rows as drawn: title and hint, for tests.
    public var shownRows: [(title: String, hint: String)] { rows.map { ($0.title, $0.hint) } }
    /// The rows as drawn, whole, for tests.
    var shownModels: [RowModel] { rows }
    /// The slot drawn as selected, nil for none (the recent items before a row is picked), for tests.
    var shownSelectedSlot: Int? { selectedSlot }
    public var rowHeight: CGFloat { layout?.height ?? 0 }
    /// Total row redraws so far, for tests.
    public var drawCount: Int { slots.reduce(0) { $0 + $1.drawCount } }
    /// There are more results than rows, so there is a thumb to show (while scrolling).
    public var hasIndicator: Bool { !indicatorLayer.isHidden }
    /// The thumb is on screen now: only while scrolling and for a moment after, never at rest.
    public var isIndicatorVisible: Bool { hasIndicator && indicatorRevealed }
    public var indicatorFrame: CGRect { indicatorLayer.frame }
    /// The separators drawn, as the slot each one is under, for tests.
    public var shownSeparators: [Int] { separators.indices.filter { !separators[$0].isHidden } }
    /// The secondary text and chevron of each row as drawn, for tests.
    public var shownDetails: [(subtitle: String, browsable: Bool)] { rows.map { ($0.subtitle, $0.browsable) } }

    public func setVisibleRows(_ n: Int) {
        let n = max(1, n)
        while slots.count > n { slots.removeLast().removeFromSuperlayer() }
        while slots.count < n {
            let l = RowLayer()
            l.isHidden = true
            l.rowStyle = style
            l.rowLayout = layout
            l.chevron = chevron
            l.contentsScale = scale
            layer?.addSublayer(l)
            slots.append(l)
        }
        while separators.count > n { separators.removeLast().removeFromSuperlayer() }
        while separators.count < n {
            let s = CALayer()
            s.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
            s.isHidden = true
            s.zPosition = 0.5
            s.backgroundColor = style?.separator
            layer?.addSublayer(s)
            separators.append(s)
        }
        place()
    }

    public func apply(style: ThemeStyle, layout: RowLayout, scale: CGFloat) {
        self.style = style
        self.layout = layout
        self.scale = scale
        chevron = SymbolMask.make("chevron.right", pointSize: RowLayout.chevronPointSize, weight: .semibold, scale: scale)
        for l in slots {
            l.rowStyle = style
            l.rowLayout = layout
            l.chevron = chevron
            l.contentsScale = scale
            l.setSelected(l.isSelectedRow)
        }
        for s in separators { s.backgroundColor = style.separator }
        indicatorLayer.backgroundColor = style.indicator
        indicatorLayer.cornerRadius = CGFloat(style.theme.list.indicatorWidth) / 2
        place()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }

    /// The view is not flipped: slot 0 is the top row.
    private func place() {
        guard let layout else { return }
        let h = bounds.height, w = bounds.width
        for (i, l) in slots.enumerated() {
            l.frame = CGRect(x: 0, y: h - CGFloat(i + 1) * layout.height, width: w, height: layout.height)
        }
        // A hairline (0.5 pt) on the boundary under each slot, on whole device pixels.
        let line = 0.5
        for (i, s) in separators.enumerated() {
            let y = ((h - CGFloat(i + 1) * layout.height - line / 2) * scale).rounded() / scale
            s.frame = CGRect(x: layout.separatorStart, y: y, width: max(0, layout.separatorEnd - layout.separatorStart), height: line)
        }
        placeSeparators()
        placeIndicator()
    }

    /// Between rows, but not on either side of the selected row and not after the last row (README "Separators").
    private func placeSeparators() {
        for (i, s) in separators.enumerated() {
            let shown = i + 1 < rows.count && i != selectedSlot && i + 1 != selectedSlot
            if s.isHidden == shown { s.isHidden = !shown }
        }
    }

    private func placeIndicator() {
        guard let style, let layout, let indicator, !rows.isEmpty else {
            indicatorLayer.isHidden = true
            if indicatorRevealed { concealIndicator() }
            return
        }
        let track = CGFloat(rows.count) * layout.height - 8
        let width = CGFloat(style.theme.list.indicatorWidth)
        let length = max(16, (track * indicator.length).rounded())
        let offset = ((track - length) * (indicator.length >= 1 ? 0 : indicator.start / (1 - indicator.length))).rounded()
        // In the window's padding to the right of the rows when it fits there, so the thumb never
        // sits on the selected row's fill; otherwise just inside the right edge.
        let gutter = CGFloat(style.theme.window.paddingH) - CGFloat(style.theme.window.borderWidth)
        let x = gutter >= width + 3 ? bounds.width + ((gutter - width) / 2).rounded(.down) : bounds.width - width - 2
        indicatorLayer.frame = CGRect(x: x, y: bounds.height - 4 - offset - length, width: width, height: length)
        indicatorLayer.isHidden = false
    }

    /// The list scrolled (the wheel, or the selection carried the window off the first page): the
    /// thumb shows, and fades `indicatorLinger` after the last scroll, like a macOS overlay
    /// scroller. A list at rest, or one just replaced by new results, shows none. Nothing happens
    /// when everything fits.
    public func revealIndicator() {
        guard hasIndicator else { return }
        cancelIndicatorFade?()
        indicatorLayer.removeAnimation(forKey: "fade")
        if !indicatorRevealed {
            indicatorRevealed = true
            indicatorLayer.opacity = 1
        }
        cancelIndicatorFade = scheduleIndicatorFade(Self.indicatorLinger) { [weak self] in self?.fadeIndicator() }
    }

    /// The thumb goes at once, with no fade (the panel was hidden; the list has nothing to scroll).
    public func concealIndicator() {
        cancelIndicatorFade?()
        cancelIndicatorFade = nil
        indicatorLayer.removeAnimation(forKey: "fade")
        indicatorRevealed = false
        indicatorLayer.opacity = 0
    }

    // MARK: Failure shake (SPEC 24)

    static let shakeKey = "shake"
    /// Two cycles of about 6 pt over a quarter of a second: the refusal a password field gives,
    /// felt more than watched.
    static let shakeDuration: CFTimeInterval = 0.25
    static let shakeOffsets: [CGFloat] = [0, -6, 6, -6, 6, 0]

    /// Shakes the row in `slot` side to side once, as a failed action's answer. Nothing with
    /// Reduce Motion: the notice's red line says it alone.
    public func shake(slot: Int) {
        guard slots.indices.contains(slot), !reduceMotion() else { return }
        let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shake.values = Self.shakeOffsets
        shake.duration = Self.shakeDuration
        shake.isAdditive = true
        shake.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        slots[slot].add(shake, forKey: Self.shakeKey)
    }

    /// The shake running on the row in `slot`, if any. For tests.
    public func shakeAnimation(slot: Int) -> CAKeyframeAnimation? {
        guard slots.indices.contains(slot) else { return nil }
        return slots[slot].animation(forKey: Self.shakeKey) as? CAKeyframeAnimation
    }

    private func fadeIndicator() {
        cancelIndicatorFade = nil
        guard indicatorRevealed else { return }
        indicatorRevealed = false
        indicatorLayer.opacity = 0
        guard !reduceMotion() else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = Self.indicatorFadeDuration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        indicatorLayer.add(fade, forKey: "fade")
    }

    /// Shows these rows (the visible window of the results). Only slots whose
    /// content or selection changed are redrawn.
    public func update(rows: [RowModel], selectedSlot: Int?, indicator: (start: Double, length: Double)?) {
        self.rows = Array(rows.prefix(slots.count))
        self.selectedSlot = selectedSlot
        self.indicator = indicator
        for (i, l) in slots.enumerated() {
            if i < self.rows.count {
                let sel = i == selectedSlot
                if l.model != self.rows[i] || l.isSelectedRow != sel || l.isHidden {
                    l.model = self.rows[i]
                    l.setSelected(sel)
                    l.isHidden = false
                }
            } else if !l.isHidden {
                l.isHidden = true
                l.model = nil
            }
        }
        placeSeparators()
        placeIndicator()
    }

    /// Draws whatever is pending now, inside the caller's transaction.
    public func flushDisplay() {
        for l in slots where !l.isHidden { l.displayIfNeeded() }
    }

    // MARK: Mouse

    func slot(at point: CGPoint) -> Int? {
        guard let layout, bounds.contains(point) else { return nil }
        let i = Int((bounds.height - point.y) / layout.height)
        return rows.indices.contains(i) ? i : nil
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    public override func mouseMoved(with event: NSEvent) {
        let location = event.locationInWindow
        defer { lastPointer = location }
        // The first event after the panel appears only says where the pointer is.
        guard let last = lastPointer, last != location,
              let slot = slot(at: convert(location, from: nil)), slot != selectedSlot else { return }
        onHover?(slot)
    }

    public override func mouseExited(with event: NSEvent) { lastPointer = nil }

    /// The panel was hidden: the next move is again only where the pointer is.
    public func forgetPointer() { lastPointer = nil }

    public override func mouseDown(with event: NSEvent) {
        pressedSlot = slot(at: convert(event.locationInWindow, from: nil))
    }

    /// Acts on release over the row that took the press, like a button.
    public override func mouseUp(with event: NSEvent) {
        defer { pressedSlot = nil }
        guard let slot = pressedSlot, self.slot(at: convert(event.locationInWindow, from: nil)) == slot else { return }
        onClick?(slot)
    }

    public override func scrollWheel(with event: NSEvent) {
        let ended = event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .ended
        let rows = scrollAccumulator.rows(deltaY: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                          rowHeight: rowHeight, ended: ended)
        if rows != 0 { onScroll?(rows) }
    }
}
