import AppKit
import SwiftUI
import CoreText

/// What one row shows. The icon is a finished bitmap or nil (placeholder).
struct RowModel: Equatable {
    var app: Int
    var title: String
    var subtitle: String
    var hint: String
    var icon: CGImage?

    static func == (a: RowModel, b: RowModel) -> Bool {
        a.app == b.app && a.icon === b.icon && a.hint == b.hint
    }
}

/// The seam between the panel and a result-list implementation.
/// The controller calls `update` or `select`, then `layoutSubtreeIfNeeded`, then
/// `flushDisplay`, then `displayIfNeeded`, all inside one CATransaction, so the
/// three implementations are timed to the same end point.
@MainActor
protocol ResultList: AnyObject {
    var view: NSView { get }
    var onClick: ((Int) -> Void)? { get set }
    func apply(style: ThemeStyle, layout: RowLayout, scale: CGFloat)
    /// Replace the rows. The view's frame has already been sized to rows.count rows.
    func update(rows: [RowModel], selected: Int)
    func select(_ index: Int, previous: Int)
    /// Force any drawing that would otherwise wait for the next display pass.
    func flushDisplay()
    /// Implementation-specific facts for the self-test report.
    var diagnostics: [String: Any] { get }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The continuous-curvature rounded rectangle native panels use (CALayer's
/// `.continuous` corner curve), as a path for masks and clips.
func continuousRoundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

@MainActor
func makeResultList(_ kind: ListKind) -> ResultList {
    switch kind {
    case .table: return TableResultList()
    case .swiftui: return SwiftUIResultList()
    case .layers: return LayerResultList()
    }
}

// MARK: - (a) View-based NSTableView with a fixed pool of row views

private final class IconView: NSView {
    var image: CGImage? {
        didSet { if image !== oldValue { needsDisplay = true } }
    }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.contents = image
        layer?.contentsGravity = .resizeAspect
    }
}

private final class RowCellView: NSView {
    private let iconView = IconView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private var shown: RowModel?
    private var shownSelected: Bool?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        iconView.wantsLayer = true
        layer?.cornerCurve = .continuous
        for l in [titleLabel, subtitleLabel, hintLabel] {
            // A path subtitle keeps both ends: the folder and the app name.
            l.lineBreakMode = l === subtitleLabel ? .byTruncatingMiddle : .byTruncatingTail
            l.maximumNumberOfLines = 1
            l.allowsDefaultTighteningForTruncation = false
            addSubview(l)
        }
        hintLabel.alignment = .right
        addSubview(iconView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func apply(style: ThemeStyle, layout: RowLayout, scale: CGFloat) {
        layer?.cornerRadius = layout.cornerRadius
        iconView.frame = layout.icon
        titleLabel.font = style.title.font
        subtitleLabel.font = style.subtitle.font
        hintLabel.font = style.shortcut.font
        // NSTextField cells pad their text by 2 pt on each side; widen so the glyphs
        // land where the other two implementations draw them. Vertically the label is
        // placed so its own first baseline sits on the shared baseline.
        func place(_ label: NSTextField, _ rect: CGRect, _ baseline: CGFloat) {
            let y = ((baseline - label.firstBaselineOffsetFromTop) * scale).rounded() / scale
            label.frame = CGRect(x: rect.minX - 2, y: y, width: rect.width + 4,
                                 height: max(rect.height, ceil(label.intrinsicContentSize.height)))
        }
        place(titleLabel, layout.title, layout.titleBaseline)
        place(subtitleLabel, layout.subtitle, layout.subtitleBaseline)
        place(hintLabel, layout.hint, layout.hintBaseline)
        shown = nil
        shownSelected = nil
    }

    func configure(_ row: RowModel, selected: Bool, style: ThemeStyle) {
        if shown != row {
            if shown?.app != row.app {
                titleLabel.stringValue = row.title
                subtitleLabel.stringValue = row.subtitle
            }
            hintLabel.stringValue = row.hint
            iconView.image = row.icon ?? style.iconPlaceholder
            shown = row
        }
        if shownSelected != selected {
            shownSelected = selected
            layer?.backgroundColor = selected ? style.selectedRow.cgColor : nil
            titleLabel.textColor = selected ? style.title.selectedColor : style.title.color
            subtitleLabel.textColor = selected ? style.subtitle.selectedColor : style.subtitle.color
            hintLabel.textColor = selected ? style.shortcut.selectedColor : style.shortcut.color
        }
    }
}

@MainActor
final class TableResultList: NSObject, ResultList, NSTableViewDataSource, NSTableViewDelegate {
    private let container = FlippedView()
    private let table = NSTableView()
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
    /// The reused row pool: one cell view per slot, created once, reconfigured in place.
    private let cells: [RowCellView] = (0..<MatchEngine.topK).map { _ in RowCellView() }
    private var rows: [RowModel] = []
    private var selected = 0
    private var style: ThemeStyle?
    private var reloads = 0
    private var inPlaceUpdates = 0

    var view: NSView { container }
    var onClick: ((Int) -> Void)?
    var diagnostics: [String: Any] { ["table_reloads": reloads, "table_in_place_updates": inPlaceUpdates] }

    override init() {
        super.init()
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.focusRingType = .none
        table.refusesFirstResponder = true
        table.allowsColumnResizing = false
        table.allowsEmptySelection = true
        table.usesAutomaticRowHeights = false
        table.gridStyleMask = []
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        container.wantsLayer = true
        container.addSubview(table)
    }

    func apply(style: ThemeStyle, layout: RowLayout, scale: CGFloat) {
        self.style = style
        table.rowHeight = layout.height
        column.width = layout.width
        for c in cells { c.apply(style: style, layout: layout, scale: scale) }
        table.frame = container.bounds
        table.reloadData()
    }

    func update(rows: [RowModel], selected: Int) {
        let countChanged = rows.count != self.rows.count
        self.rows = rows
        self.selected = selected
        guard let style else { return }
        if countChanged {
            // Row count changed: the table has to re-tile. The pooled views are handed
            // back from viewFor:, so nothing is allocated.
            table.frame = container.bounds
            table.reloadData()
            reloads += 1
        } else {
            for i in rows.indices { cells[i].configure(rows[i], selected: i == selected, style: style) }
            inPlaceUpdates += 1
        }
    }

    func select(_ index: Int, previous: Int) {
        selected = index
        guard let style else { return }
        if rows.indices.contains(previous) { cells[previous].configure(rows[previous], selected: false, style: style) }
        if rows.indices.contains(index) { cells[index].configure(rows[index], selected: true, style: style) }
    }

    func flushDisplay() {}

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let style else { return nil }
        let cell = cells[row]
        cell.configure(rows[row], selected: row == selected, style: style)
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    @objc private func clicked() {
        if table.clickedRow >= 0 { onClick?(table.clickedRow) }
    }
}

// MARK: - (b) SwiftUI hosted in NSHostingView

@MainActor
@Observable
final class SwiftUIListModel {
    var rows: [RowModel] = []
    var selected = 0
    var style: ThemeStyle?
    var layout: RowLayout?
    var scale: CGFloat = 2
    @ObservationIgnored var onClick: ((Int) -> Void)?
    /// Bumped on every mutation; `renderedGeneration` is what the last body evaluation saw.
    @ObservationIgnored var generation = 0
    @ObservationIgnored var renderedGeneration = -1
}

private struct SwiftUIRow: View {
    let row: RowModel
    let selected: Bool
    let style: ThemeStyle
    let layout: RowLayout
    let scale: CGFloat

    /// Placed by its first baseline on the shared baseline (overlays do not take
    /// part in sizing, so the row stays exactly layout.height tall).
    private func label(_ s: String, _ t: ThemeStyle.Text, _ r: CGRect, baseline: CGFloat,
                       _ alignment: Alignment, _ truncation: Text.TruncationMode) -> some View {
        Text(s)
            .font(Font(t.font as CTFont))
            .foregroundStyle(Color(nsColor: selected ? t.selectedColor : t.color))
            .lineLimit(1)
            .truncationMode(truncation)
            .frame(width: r.width, alignment: alignment)
            .alignmentGuide(.top) { d in d[.firstTextBaseline] - baseline }
            .alignmentGuide(.leading) { _ in -r.minX }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: layout.cornerRadius, style: .continuous)
            .fill(selected ? Color(nsColor: style.selectedRow) : Color.clear)
            .frame(width: layout.width, height: layout.height)
            .overlay(alignment: .topLeading) {
                if let icon = row.icon ?? style.iconPlaceholder {
                    Image(decorative: icon, scale: scale)
                        .resizable()
                        .frame(width: layout.icon.width, height: layout.icon.height)
                        .offset(x: layout.icon.minX, y: layout.icon.minY)
                }
            }
            .overlay(alignment: .topLeading) {
                label(row.title, style.title, layout.title, baseline: layout.titleBaseline, .leading, .tail)
            }
            .overlay(alignment: .topLeading) {
                // A path subtitle keeps both ends: the folder and the app name.
                label(row.subtitle, style.subtitle, layout.subtitle, baseline: layout.subtitleBaseline, .leading, .middle)
            }
            .overlay(alignment: .topLeading) {
                label(row.hint, style.shortcut, layout.hint, baseline: layout.hintBaseline, .trailing, .tail)
            }
            .contentShape(Rectangle())
    }
}

private struct SwiftUIListRoot: View {
    let model: SwiftUIListModel

    var body: some View {
        let rows = model.rows
        let selected = model.selected
        model.renderedGeneration = model.generation
        return VStack(alignment: .leading, spacing: 0) {
            if let style = model.style, let layout = model.layout {
                // Identity by slot, not by app: a slot's views are reused as results
                // change, the SwiftUI counterpart of the table's row pool.
                ForEach(0..<rows.count, id: \.self) { i in
                    SwiftUIRow(row: rows[i], selected: i == selected, style: style, layout: layout, scale: model.scale)
                        .onTapGesture { model.onClick?(i) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .transaction { $0.animation = nil }
        .ignoresSafeArea()
    }
}

@MainActor
final class SwiftUIResultList: ResultList {
    private let model = SwiftUIListModel()
    private let hosting: NSHostingView<SwiftUIListRoot>
    private var updates = 0
    private var pendingCheck = false
    private var bodyEvaluatedBeforeFlushReturned = 0

    var view: NSView { hosting }
    var onClick: ((Int) -> Void)? {
        get { model.onClick }
        set { model.onClick = newValue }
    }
    var diagnostics: [String: Any] {
        // If SwiftUI deferred its update past the forced layout/display pass, the
        // timed interval would end before the rows really changed. This counts it.
        ["swiftui_changes": updates, "swiftui_body_evaluated_inside_timed_pass": bodyEvaluatedBeforeFlushReturned]
    }

    init() {
        hosting = NSHostingView(rootView: SwiftUIListRoot(model: model))
        hosting.sizingOptions = []
    }

    func apply(style: ThemeStyle, layout: RowLayout, scale: CGFloat) {
        model.style = style
        model.layout = layout
        model.scale = scale
        model.generation += 1
    }

    func update(rows: [RowModel], selected: Int) {
        // Observation does not notify for an equal value, so an unchanged result
        // list is (correctly) no work at all; only real changes are counted.
        if rows != model.rows || selected != model.selected { noteChange() }
        model.rows = rows
        model.selected = selected
    }

    func select(_ index: Int, previous: Int) {
        if index != model.selected { noteChange() }
        model.selected = index
    }

    private func noteChange() {
        model.generation += 1
        updates += 1
        pendingCheck = true
    }

    func flushDisplay() {
        hosting.layoutSubtreeIfNeeded()
        guard pendingCheck else { return }
        pendingCheck = false
        if model.renderedGeneration == model.generation { bodyEvaluatedBeforeFlushReturned += 1 }
    }
}

// MARK: - (c) Custom drawing: one CALayer per row, text drawn with Core Text

private final class RowLayer: CALayer {
    var model: RowModel?
    var isSelectedRow = false
    var rowStyle: ThemeStyle?
    var rowLayout: RowLayout?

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
        backgroundColor = on ? rowStyle?.selectedRow.cgColor : nil
        setNeedsDisplay()
    }

    /// `rect` is row-local with y down; the layer context has y up.
    private func up(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
    }

    /// Draws one line with its baseline on `baseline` (row-local, y down).
    private func drawLine(_ s: String, _ t: ThemeStyle.Text, in rect: CGRect, baseline: CGFloat, rightAligned: Bool,
                          truncation: CTLineTruncationType, ctx: CGContext) {
        let color = (isSelectedRow ? t.selectedColor : t.color).cgColor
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
        guard let model, let style = rowStyle, let layout = rowLayout else { return }
        if let icon = model.icon ?? style.iconPlaceholder {
            ctx.interpolationQuality = .high
            ctx.draw(icon, in: up(layout.icon))
        }
        // Font smoothing is left at the context default; turning it off drew strokes
        // about a quarter thinner than the other lists. (Forcing it on changes nothing
        // here: measured, the ink count is the same as SwiftUI's either way.)
        drawLine(model.title, style.title, in: layout.title, baseline: layout.titleBaseline, rightAligned: false,
                 truncation: .end, ctx: ctx)
        // A path subtitle keeps both ends: the folder and the app name.
        drawLine(model.subtitle, style.subtitle, in: layout.subtitle, baseline: layout.subtitleBaseline,
                 rightAligned: false, truncation: .middle, ctx: ctx)
        drawLine(model.hint, style.shortcut, in: layout.hint, baseline: layout.hintBaseline, rightAligned: true,
                 truncation: .end, ctx: ctx)
    }
}

/// Acts on mouse-up over the row that took the mouse-down, like the table's
/// action and SwiftUI's tap.
private final class LayerListView: NSView {
    var rowAt: ((CGPoint) -> Int?)?
    var onClick: ((Int) -> Void)?
    private var pressedRow: Int?

    override func mouseDown(with event: NSEvent) {
        pressedRow = rowAt?(convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        defer { pressedRow = nil }
        guard let row = pressedRow, rowAt?(convert(event.locationInWindow, from: nil)) == row else { return }
        onClick?(row)
    }
}

@MainActor
final class LayerResultList: ResultList {
    private let host = LayerListView()
    private let rowLayers: [RowLayer] = (0..<MatchEngine.topK).map { _ in RowLayer() }
    private var rows: [RowModel] = []
    private var selected = 0
    private var rowHeight: CGFloat = 50
    private var redraws = 0

    var view: NSView { host }
    var onClick: ((Int) -> Void)?
    var diagnostics: [String: Any] { ["layer_row_redraws": redraws] }

    init() {
        host.wantsLayer = true
        host.layerContentsRedrawPolicy = .never
        for l in rowLayers {
            l.isHidden = true
            host.layer?.addSublayer(l)
        }
        host.rowAt = { [weak self] p in
            guard let self, self.host.bounds.contains(p) else { return nil }
            let i = Int((self.host.bounds.height - p.y) / self.rowHeight)
            return self.rows.indices.contains(i) ? i : nil
        }
        host.onClick = { [weak self] i in self?.onClick?(i) }
    }

    func apply(style: ThemeStyle, layout: RowLayout, scale: CGFloat) {
        rowHeight = layout.height
        for l in rowLayers {
            l.rowStyle = style
            l.rowLayout = layout
            l.contentsScale = scale
            l.setSelected(l.isSelectedRow)
        }
        place()
    }

    /// The host view is not flipped: slot 0 is the top row.
    private func place() {
        let h = host.bounds.height
        let w = host.bounds.width
        for (i, l) in rowLayers.enumerated() {
            l.frame = CGRect(x: 0, y: h - CGFloat(i + 1) * rowHeight, width: w, height: rowHeight)
        }
    }

    func update(rows: [RowModel], selected: Int) {
        if rows.count != self.rows.count { place() }
        self.rows = rows
        self.selected = selected
        for (i, l) in rowLayers.enumerated() {
            if i < rows.count {
                let sel = i == selected
                if l.model != rows[i] || l.isSelectedRow != sel || l.isHidden {
                    l.model = rows[i]
                    l.setSelected(sel)
                    l.isHidden = false
                    redraws += 1
                }
            } else if !l.isHidden {
                l.isHidden = true
            }
        }
    }

    func select(_ index: Int, previous: Int) {
        selected = index
        for i in [previous, index] where rows.indices.contains(i) {
            rowLayers[i].setSelected(i == index)
            redraws += 1
        }
    }

    func flushDisplay() {
        for l in rowLayers where !l.isHidden { l.displayIfNeeded() }
    }
}
