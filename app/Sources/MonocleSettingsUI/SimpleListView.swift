import AppKit

/// One row of a `SimpleListView`.
struct ListRow: Equatable {
    var id: String
    /// SF Symbol shown before the title, or nil.
    var symbol: String?
    var title: String
    /// Secondary text at the right edge.
    var detail: String = ""
    /// Draws a warning sign before the detail text.
    var isWarning = false
    var toolTip: String?
}

/// A bordered, scrolling, single-selection list built from plain views.
///
/// It stands in for a table view: rows are ordinary subviews, so the list draws
/// in an off-screen bitmap exactly as it does in a window, and it is small
/// enough that everything about it (selection, arrow keys, Delete) is here.
@MainActor
final class SimpleListView: NSView {
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private let emptyLabel = NSTextField(labelWithString: "")
    private(set) var rowViews: [ListRowView] = []
    let rowHeight: CGFloat
    /// Sidebar look: no border, taller rows drawn on the window background.
    let isSidebar: Bool

    private(set) var rows: [ListRow] = []
    private(set) var selectedID: String?
    var onSelectionChange: ((String?) -> Void)?
    /// Delete or Forward Delete with a row selected.
    var onDelete: ((String) -> Void)?
    var emptyText: String = "" { didSet { emptyLabel.stringValue = emptyText } }

    init(rowHeight: CGFloat = 24, isSidebar: Bool = false) {
        self.rowHeight = rowHeight
        self.isSidebar = isSidebar
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        addSubview(scroll)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.cell?.wraps = true
        addSubview(emptyLabel)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !rows.isEmpty }

    func setRows(_ new: [ListRow], selecting id: String?) {
        rows = new
        selectedID = new.contains { $0.id == id } ? id : nil
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews = new.map { row in
            let v = ListRowView(row: row, inset: isSidebar ? 0 : 4, truncatesMiddle: !isSidebar)
            v.isSelected = row.id == selectedID
            document.addSubview(v)
            return v
        }
        emptyLabel.isHidden = !new.isEmpty
        needsLayout = true
    }

    func select(_ id: String?, notify: Bool = true) {
        let valid = rows.contains { $0.id == id } ? id : nil
        guard valid != selectedID else { return }
        selectedID = valid
        for v in rowViews { v.isSelected = v.row.id == valid }
        if let i = rows.firstIndex(where: { $0.id == valid }) { rowViews[i].scrollToVisible(rowViews[i].bounds) }
        if notify { onSelectionChange?(valid) }
    }

    override func layout() {
        super.layout()
        let inner = isSidebar ? bounds : bounds.insetBy(dx: 1, dy: 1)
        scroll.frame = inner
        let pad: CGFloat = isSidebar ? 0 : 4
        let height = max(inner.height, CGFloat(rows.count) * rowHeight + 2 * pad)
        document.frame = NSRect(x: 0, y: 0, width: inner.width, height: height)
        for (i, v) in rowViews.enumerated() {
            v.frame = NSRect(x: 0, y: pad + CGFloat(i) * rowHeight, width: inner.width, height: rowHeight)
        }
        let w = max(0, bounds.width - 32)
        let h = emptyLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w, height: 200)).height ?? 17
        emptyLabel.frame = NSRect(x: 16, y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !isSidebar else { return }
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.controlBackgroundColor.setFill()
        box.fill()
        NSColor.separatorColor.setStroke()
        box.lineWidth = 1
        box.stroke()
    }

    // MARK: Mouse and keys

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = document.convert(event.locationInWindow, from: nil)
        select(rowViews.first { $0.frame.contains(p) }?.row.id)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: moveSelection(by: 1)
        case 126: moveSelection(by: -1)
        case 51, 117:
            if let id = selectedID, let onDelete { onDelete(id) } else { super.keyDown(with: event) }
        default: super.keyDown(with: event)
        }
    }

    /// Down and Up arrows: the selection stops at either end.
    func moveSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.id == selectedID }
        let next = current.map { min(max($0 + delta, 0), rows.count - 1) } ?? (delta > 0 ? 0 : rows.count - 1)
        select(rows[next].id)
    }

    override func becomeFirstResponder() -> Bool { rowViews.forEach { $0.isEmphasized = true }; return true }
    override func resignFirstResponder() -> Bool { rowViews.forEach { $0.isEmphasized = false }; return true }
}

/// A row: symbol, title (cut in the middle, so both ends of a path stay), detail at the right.
@MainActor
final class ListRowView: NSView {
    let row: ListRow
    private let inset: CGFloat
    private let icon = NSImageView()
    private let warning = NSImageView()
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    var isSelected = false { didSet { if oldValue != isSelected { restyle() } } }
    /// The list has the keyboard: the selection is drawn in the accent colour.
    var isEmphasized = false { didSet { if oldValue != isEmphasized { restyle() } } }

    init(row: ListRow, inset: CGFloat, truncatesMiddle: Bool = true) {
        self.row = row
        self.inset = inset
        super.init(frame: .zero)
        if let name = row.symbol {
            icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            icon.imageScaling = .scaleProportionallyDown
            addSubview(icon)
        }
        title.stringValue = row.title
        title.lineBreakMode = truncatesMiddle ? .byTruncatingMiddle : .byTruncatingTail
        addSubview(title)
        detail.stringValue = row.detail
        detail.alignment = .right
        detail.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        addSubview(detail)
        if row.isWarning {
            warning.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Warning")
            warning.contentTintColor = .systemYellow
            warning.imageScaling = .scaleProportionallyDown
            addSubview(warning)
        }
        toolTip = row.toolTip
        restyle()
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private func restyle() {
        let onAccent = isSelected && isEmphasized
        title.textColor = onAccent ? .alternateSelectedControlTextColor : .labelColor
        detail.textColor = onAccent ? .alternateSelectedControlTextColor : .secondaryLabelColor
        icon.contentTintColor = onAccent ? .alternateSelectedControlTextColor : .secondaryLabelColor
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        var x = inset + 8
        if row.symbol != nil {
            icon.frame = NSRect(x: x, y: ((h - 16) / 2).rounded(), width: 18, height: 16)
            x = icon.frame.maxX + 6
        }
        let right = bounds.width - inset - 8
        var detailWidth: CGFloat = 0
        if !row.detail.isEmpty {
            let needed = ceil((row.detail as NSString).size(withAttributes: [.font: detail.font as Any]).width) + 6
            detailWidth = min(needed, max(0, (right - x) * 0.65))
            let dh = ceil(detail.intrinsicContentSize.height)
            detail.frame = NSRect(x: right - detailWidth, y: ((h - dh) / 2).rounded(), width: detailWidth, height: dh)
            if row.isWarning {
                warning.frame = NSRect(x: detail.frame.minX - 18, y: ((h - 14) / 2).rounded(), width: 14, height: 14)
                detailWidth += 20
            }
        } else {
            detail.frame = .zero
        }
        let th = ceil(title.intrinsicContentSize.height)
        let gap: CGFloat = detailWidth > 0 ? 10 : 0
        title.frame = NSRect(x: x, y: ((h - th) / 2).rounded(), width: max(0, right - detailWidth - gap - x), height: th)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected else { return }
        (isEmphasized ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: 0), xRadius: 5, yRadius: 5).fill()
    }

    // Clicks belong to the list, whichever label they land on.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
