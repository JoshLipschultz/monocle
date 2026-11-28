import AppKit

/// Metrics shared by every tab, so the label column and margins line up from tab to tab.
enum PaneMetrics {
    /// Content width of the settings window; only the height changes between tabs.
    static let width: CGFloat = 640
    static let margin: CGFloat = 20
    /// Width of the right-aligned label column of the built-in tabs.
    static let labelColumn: CGFloat = 150
    static let columnSpacing: CGFloat = 8
    static let rowSpacing: CGFloat = 10
    /// Width left for controls next to the label column.
    static var controlColumn: CGFloat { width - 2 * margin - labelColumn - columnSpacing }
}

/// Calls a closure from a control's target/action. The owner keeps it alive.
@MainActor
final class ActionTrampoline: NSObject {
    private let handler: (NSControl) -> Void
    init(_ handler: @escaping (NSControl) -> Void) { self.handler = handler }
    @objc func fire(_ sender: Any?) {
        if let control = sender as? NSControl { handler(control) }
    }
}

/// A view whose origin is the top-left corner (scroll view documents, stacked rows).
class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The two-column form every tab is made of: labels right-aligned in the first
/// column, controls left-aligned in the second, text on a shared baseline.
@MainActor
final class Form {
    let grid = NSGridView(numberOfColumns: 2, rows: 0)
    let labelWidth: CGFloat
    let controlWidth: CGFloat
    /// Labels of the first column, in row order (tests check that their right edges agree).
    private(set) var labels: [NSTextField] = []
    private var trampolines: [ActionTrampoline] = []

    init(labelWidth: CGFloat = PaneMetrics.labelColumn, controlWidth: CGFloat = PaneMetrics.controlColumn) {
        self.labelWidth = labelWidth
        self.controlWidth = controlWidth
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.columnSpacing = PaneMetrics.columnSpacing
        grid.rowSpacing = PaneMetrics.rowSpacing
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = labelWidth
        grid.column(at: 1).xPlacement = .leading
        grid.column(at: 1).width = controlWidth
    }

    /// Pins the grid to the top-left of `view` inside the standard margins.
    func install(in view: NSView, margin: CGFloat = PaneMetrics.margin, top: CGFloat? = nil) {
        view.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: view.topAnchor, constant: top ?? margin),
            grid.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: margin),
        ])
    }

    /// Keeps a closure as the action of `control`.
    func onAction(_ control: NSControl, _ handler: @escaping (NSControl) -> Void) {
        let t = ActionTrampoline(handler)
        trampolines.append(t)
        control.target = t
        control.action = #selector(ActionTrampoline.fire(_:))
    }

    static func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.alignment = .right
        l.setContentCompressionResistancePriority(.required, for: .horizontal)
        return l
    }

    /// Small secondary text that wraps within `width`.
    static func note(_ text: String, width: CGFloat) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        l.textColor = .secondaryLabelColor
        l.isSelectable = false
        l.preferredMaxLayoutWidth = width
        l.translatesAutoresizingMaskIntoConstraints = false
        l.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return l
    }

    /// Body text that wraps within `width`.
    static func text(_ text: String, width: CGFloat) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.isSelectable = false
        l.preferredMaxLayoutWidth = width
        l.translatesAutoresizingMaskIntoConstraints = false
        l.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return l
    }

    /// "Label:" and a control on one baseline. An empty label leaves the first column blank.
    @discardableResult
    func row(_ label: String, _ control: NSView, top: Bool = false, labelOffset: CGFloat = 3) -> NSGridRow {
        let first: NSView
        if label.isEmpty {
            first = NSGridCell.emptyContentView
        } else {
            let l = Form.label(label.hasSuffix(":") ? label : label + ":")
            if l.intrinsicContentSize.width > labelWidth {
                // A label too long for the column wraps instead of pushing the controls out of line.
                l.lineBreakMode = .byWordWrapping
                l.maximumNumberOfLines = 3
                l.cell?.wraps = true
                l.preferredMaxLayoutWidth = labelWidth
                l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                l.translatesAutoresizingMaskIntoConstraints = false
                l.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
            }
            labels.append(l)
            first = l
        }
        let r = grid.addRow(with: [first, control])
        if top {
            // A tall control (a list, a picture): the label sits at its top edge.
            r.rowAlignment = .none
            r.yPlacement = .top
            if first !== NSGridCell.emptyContentView {
                // Lowered a little, so the label reads as the caption of the control's first line.
                r.cell(at: 0).yPlacement = .none
                r.cell(at: 0).customPlacementConstraints = [first.topAnchor.constraint(equalTo: control.topAnchor, constant: labelOffset)]
            }
        }
        return r
    }

    /// Small explanatory text under the control of the previous row.
    @discardableResult
    func note(_ text: String) -> NSTextField {
        let n = Form.note(text, width: controlWidth)
        noteRow(n)
        return n
    }

    /// Any view tucked under the previous row's control, closer than a normal row.
    @discardableResult
    func noteRow(_ view: NSView) -> NSGridRow {
        if grid.numberOfRows > 0 { grid.row(at: grid.numberOfRows - 1).bottomPadding = -4 }
        let r = grid.addRow(with: [NSGridCell.emptyContentView, view])
        r.rowAlignment = .none
        r.yPlacement = .top
        return r
    }

    /// A control too wide for the control column (a table with several columns): its label on a
    /// line of its own, then the control across both columns, both starting at the left margin.
    @discardableResult
    func wideRow(_ label: String, _ control: NSView) -> NSGridRow {
        if !label.isEmpty {
            let l = NSTextField(labelWithString: label.hasSuffix(":") ? String(label.dropLast()) : label)
            let caption = grid.addRow(with: [l, NSGridCell.emptyContentView])
            caption.mergeCells(in: NSRange(location: 0, length: 2))
            caption.cell(at: 0).xPlacement = .leading
            caption.bottomPadding = -4
        }
        let r = grid.addRow(with: [control, NSGridCell.emptyContentView])
        r.mergeCells(in: NSRange(location: 0, length: 2))
        r.rowAlignment = .none
        r.yPlacement = .top
        r.cell(at: 0).xPlacement = .leading
        return r
    }

    /// The width of both columns and the space between them.
    var fullWidth: CGFloat { labelWidth + PaneMetrics.columnSpacing + controlWidth }

    /// A hairline across both columns, with extra room above and below.
    func separator() {
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        let r = grid.addRow(with: [line, NSGridCell.emptyContentView])
        r.mergeCells(in: NSRange(location: 0, length: 2))
        r.rowAlignment = .none
        r.cell(at: 0).xPlacement = .fill
        r.topPadding = 6
        r.bottomPadding = 6
        line.widthAnchor.constraint(equalToConstant: labelWidth + PaneMetrics.columnSpacing + controlWidth).isActive = true
    }

    /// The height a tab needs for this form, margins included.
    func fittingHeight(top: CGFloat = PaneMetrics.margin, bottom: CGFloat = PaneMetrics.margin) -> CGFloat {
        grid.superview?.layoutSubtreeIfNeeded()
        return ceil(grid.fittingSize.height) + top + bottom
    }

    /// A bold heading across both columns.
    func heading(_ text: String) {
        let l = NSTextField(labelWithString: text)
        l.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let r = grid.addRow(with: [l, NSGridCell.emptyContentView])
        r.mergeCells(in: NSRange(location: 0, length: 2))
        r.cell(at: 0).xPlacement = .leading
    }
}

/// A horizontal run of views on one baseline.
@MainActor
func hstack(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = .horizontal
    s.alignment = .firstBaseline
    s.spacing = spacing
    return s
}

/// A root view for a tab: fixed size, top-left origin.
@MainActor
func makePaneRoot(height: CGFloat, width: CGFloat = PaneMetrics.width) -> NSView {
    FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: height))
}
