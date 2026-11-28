import AppKit

/// One row of a `SimpleListView`.
struct ListRow: Equatable {
    var id: String
    /// SF Symbol shown before the title, or nil.
    var symbol: String?
    /// A picture shown before the title in place of the symbol (an application's icon), or nil.
    var image: NSImage?
    var title: String
    /// Secondary text at the right edge.
    var detail: String = ""
    /// A small capsule at the right edge, after the detail text ("Scanning", "No Access").
    var badge: ListBadge?
    var toolTip: String?
}

/// A state shown as a capsule in a list row.
struct ListBadge: Equatable {
    enum Style: Equatable { case progress, warning }
    var text: String
    var style: Style
}

/// The capsule itself: tinted fill, text in the tint; white on the accent colour of a selected row.
@MainActor
final class BadgeView: NSView {
    let badge: ListBadge
    let label = NSTextField(labelWithString: "")
    var isOnAccent = false { didSet { if oldValue != isOnAccent { restyle() } } }
    static let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
    static let height: CGFloat = 16

    init(badge: ListBadge) {
        self.badge = badge
        super.init(frame: .zero)
        label.stringValue = badge.text
        label.font = BadgeView.font
        label.alignment = .center
        addSubview(label)
        restyle()
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    var tint: NSColor { badge.style == .warning ? .systemOrange : .systemBlue }

    /// The width the capsule needs for its text.
    var fittingWidth: CGFloat { ceil(label.intrinsicContentSize.width) + 12 }

    private func restyle() {
        // The tint itself is too pale to read as text on its own wash: darker on light, lighter on dark.
        // Resolved for this view's appearance, which off screen is not the current one.
        var text = NSColor.labelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let resolved = tint.usingColorSpace(.sRGB) ?? tint
            text = (dark ? resolved.highlight(withLevel: 0.35) : resolved.shadow(withLevel: 0.45)) ?? resolved
        }
        label.textColor = isOnAccent ? .alternateSelectedControlTextColor : text
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    override func layout() {
        super.layout()
        let h = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 0, y: ((bounds.height - h) / 2).rounded(.down), width: bounds.width, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        (isOnAccent ? NSColor.white.withAlphaComponent(0.25) : tint.withAlphaComponent(0.2)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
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
    private(set) var badgeView: BadgeView?
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    var isSelected = false { didSet { if oldValue != isSelected { restyle() } } }
    /// The list has the keyboard: the selection is drawn in the accent colour.
    var isEmphasized = false { didSet { if oldValue != isEmphasized { restyle() } } }

    init(row: ListRow, inset: CGFloat, truncatesMiddle: Bool = true) {
        self.row = row
        self.inset = inset
        super.init(frame: .zero)
        if let image = row.image {
            icon.image = image
            icon.imageScaling = .scaleProportionallyUpOrDown
            addSubview(icon)
        } else if let name = row.symbol {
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
        if let badge = row.badge {
            let b = BadgeView(badge: badge)
            badgeView = b
            addSubview(b)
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
        // An application's icon is a picture and keeps its colours; a symbol takes the text colour.
        icon.contentTintColor = row.image != nil ? nil : onAccent ? .alternateSelectedControlTextColor : .secondaryLabelColor
        badgeView?.isOnAccent = onAccent
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        var x = inset + 8
        if row.image != nil {
            icon.frame = NSRect(x: x, y: ((h - 18) / 2).rounded(), width: 18, height: 18)
            x = icon.frame.maxX + 6
        } else if row.symbol != nil {
            icon.frame = NSRect(x: x, y: ((h - 16) / 2).rounded(), width: 18, height: 16)
            x = icon.frame.maxX + 6
        }
        var right = bounds.width - inset - 8
        let fullRight = right
        if let badgeView {
            let w = badgeView.fittingWidth
            badgeView.frame = NSRect(x: right - w, y: ((h - BadgeView.height) / 2).rounded(), width: w, height: BadgeView.height)
            right = badgeView.frame.minX - 6
        }
        var detailWidth: CGFloat = 0
        if !row.detail.isEmpty {
            let needed = ceil((row.detail as NSString).size(withAttributes: [.font: detail.font as Any]).width) + 6
            detailWidth = min(needed, max(0, (right - x) * 0.65))
            let dh = ceil(detail.intrinsicContentSize.height)
            detail.frame = NSRect(x: right - detailWidth, y: ((h - dh) / 2).rounded(), width: detailWidth, height: dh)
        } else {
            detail.frame = .zero
        }
        // Everything right of the title: the detail text and the badge.
        detailWidth += fullRight - right
        right = fullRight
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
