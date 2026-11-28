import AppKit
import CoreText
import MonocleCore

/// What one visible row shows. The icon is a finished bitmap or nil (placeholder).
public struct RowModel: Equatable {
    /// Identity of what the row shows (item id or action id).
    public var key: String
    public var title: String
    public var subtitle: String
    /// "⌘1" ... "⌘9" for the first nine visible rows; "Tab ⇥" (`RowLayout.scopeHintText`) on a
    /// row that Tab takes into a search scope.
    public var hint: String
    public var icon: CGImage?
    public var iconIsTemplate: Bool
    /// The icon is a search engine's tile (`ItemIcon.tile`): a hairline is drawn round it, in the
    /// selection's or the background's terms, so its edge holds on a fill of its own colour.
    public var iconIsTile: Bool

    public init(key: String, title: String, subtitle: String, hint: String, icon: CGImage?, iconIsTemplate: Bool = false,
                iconIsTile: Bool = false) {
        self.key = key
        self.title = title
        self.subtitle = subtitle
        self.hint = hint
        self.icon = icon
        self.iconIsTemplate = iconIsTemplate
        self.iconIsTile = iconIsTile
    }

    public static func == (a: RowModel, b: RowModel) -> Bool {
        a.key == b.key && a.icon === b.icon && a.hint == b.hint && a.title == b.title && a.subtitle == b.subtitle
            && a.iconIsTemplate == b.iconIsTemplate && a.iconIsTile == b.iconIsTile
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

/// One visible row: a CALayer whose contents are drawn with Core Text.
final class RowLayer: CALayer {
    var model: RowModel?
    var isSelectedRow = false
    var rowStyle: ThemeStyle?
    var rowLayout: RowLayout?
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
        backgroundColor = on ? rowStyle?.selectedRow : nil
        setNeedsDisplay()
    }

    /// `rect` is row-local with y down; the layer context has y up.
    private func up(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
    }

    /// Draws one line with its baseline on `baseline` (row-local, y down).
    /// Font smoothing is left at the context default: that is what an
    /// NSTextFieldCell drawing into the same context produces, pixel for pixel
    /// (the prototype turned smoothing off and its text came out a quarter thinner).
    private func drawLine(_ s: String, _ t: ThemeStyle.Text, in rect: CGRect, baseline: CGFloat, rightAligned: Bool,
                          truncation: CTLineTruncationType, ctx: CGContext) {
        guard !s.isEmpty else { return }
        let color = isSelectedRow ? t.selectedColor : t.color
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): t.font as CTFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        var width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        if width > rect.width {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: attrs))
            if let cut = CTLineCreateTruncatedLine(line, Double(rect.width), truncation, ellipsis) {
                line = cut
                width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            }
        }
        ctx.textPosition = CGPoint(x: rightAligned ? rect.maxX - width : rect.minX, y: bounds.height - baseline)
        CTLineDraw(line, ctx)
    }

    override func draw(in ctx: CGContext) {
        drawCount += 1
        guard let model, let style = rowStyle, let layout = rowLayout else { return }
        let iconRect = up(layout.icon)
        if let icon = model.icon {
            ctx.interpolationQuality = .high
            if model.iconIsTemplate {
                // A symbol: its alpha is the shape, the colour is the title's.
                ctx.saveGState()
                ctx.clip(to: iconRect, mask: icon)
                ctx.setFillColor(isSelectedRow ? style.title.selectedColor : style.title.color)
                ctx.fill(iconRect)
                ctx.restoreGState()
            } else {
                ctx.draw(icon, in: iconRect)
                if model.iconIsTile {
                    let tile = TileDrawing.rowTileRect(in: iconRect)
                    TileDrawing.drawEdge(in: tile.rect, radius: tile.radius,
                                         color: TileDrawing.edgeColor(selected: isSelectedRow, dark: style.theme.isDark), ctx: ctx)
                }
            }
        } else if let placeholder = style.iconPlaceholder {
            ctx.draw(placeholder, in: iconRect)
        }
        // A row that Tab takes into a search scope has the wider "Tab ⇥" in its hint column.
        let scoped = model.hint == RowLayout.scopeHintText
        var titleRect = layout.title, subtitleRect = layout.subtitle
        if scoped {
            titleRect.size.width = layout.scopeTextWidth
            subtitleRect.size.width = layout.scopeTextWidth
        }
        // A row with nothing to say on the second line has its title in the middle, not above a gap.
        drawLine(model.title, style.title, in: titleRect,
                 baseline: model.subtitle.isEmpty ? layout.soloTitleBaseline : layout.titleBaseline, rightAligned: false,
                 truncation: .end, ctx: ctx)
        // A path subtitle keeps both ends: the folder and the name.
        drawLine(model.subtitle, style.subtitle, in: subtitleRect, baseline: layout.subtitleBaseline,
                 rightAligned: false, truncation: .middle, ctx: ctx)
        drawLine(model.hint, style.shortcut, in: scoped ? layout.scopeHint : layout.hint, baseline: layout.hintBaseline, rightAligned: true,
                 truncation: .end, ctx: ctx)
    }
}

/// The result list: a fixed pool of row layers, one per VISIBLE row, plus a
/// slim position indicator. It never knows how many results there are; it is
/// handed the visible rows, so the cost of an update is bounded by the row
/// count on screen (9 by default) however many results the engine returned.
@MainActor
public final class ResultListView: NSView {
    private var slots: [RowLayer] = []
    private let indicatorLayer = CALayer()
    private var rows: [RowModel] = []
    private var selectedSlot: Int?
    private var style: ThemeStyle?
    private var layout: RowLayout?
    private var scale: CGFloat = 2
    private var indicator: (start: Double, length: Double)?
    private var pressedSlot: Int?
    private var scrollAccumulator = ScrollAccumulator()

    /// Mouse-up over the row that took the mouse-down. The argument is the visible slot.
    public var onClick: ((Int) -> Void)?
    /// Wheel or trackpad: rows to scroll by (positive = later results).
    public var onScroll: ((Int) -> Void)?

    public init(visibleRows: Int) {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        indicatorLayer.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
        indicatorLayer.isHidden = true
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
    public var rowHeight: CGFloat { layout?.height ?? 0 }
    /// Total row redraws so far, for tests.
    public var drawCount: Int { slots.reduce(0) { $0 + $1.drawCount } }
    public var isIndicatorVisible: Bool { !indicatorLayer.isHidden }
    public var indicatorFrame: CGRect { indicatorLayer.frame }

    public func setVisibleRows(_ n: Int) {
        let n = max(1, n)
        while slots.count > n { slots.removeLast().removeFromSuperlayer() }
        while slots.count < n {
            let l = RowLayer()
            l.isHidden = true
            l.rowStyle = style
            l.rowLayout = layout
            l.contentsScale = scale
            layer?.addSublayer(l)
            slots.append(l)
        }
        place()
    }

    public func apply(style: ThemeStyle, layout: RowLayout, scale: CGFloat) {
        self.style = style
        self.layout = layout
        self.scale = scale
        for l in slots {
            l.rowStyle = style
            l.rowLayout = layout
            l.contentsScale = scale
            l.setSelected(l.isSelectedRow)
        }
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
        placeIndicator()
    }

    private func placeIndicator() {
        guard let style, let layout, let indicator, !rows.isEmpty else {
            indicatorLayer.isHidden = true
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
