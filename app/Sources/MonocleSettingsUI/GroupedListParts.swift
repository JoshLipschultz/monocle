import AppKit
import SwiftUI
import MonocleCore
import MonocleUI

// The pieces the three pages of the Index & Keywords window share: lists drawn as rows of a
// grouped form section (System Settings' own lists: Login Items, Users), with column titles, a
// selection, and the + / − bar along the bottom edge of the section (DESIGN 6.4).
//
// Why rows and not SwiftUI `Table` or `List`: both are table views that only make their rows
// inside a window, so an off-screen picture of the page showed an empty table. Rows in the
// section draw anywhere and look like the system's grouped lists.

/// One row of a list in a settings page: a folder, an application.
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
    enum Style: Equatable { case progress, warning, neutral }
    var text: String
    var style: Style
}

/// Column widths shared by the header and the rows of a list, so they line up.
enum ListColumns {
    static let keyword: CGFloat = 112
    static let defaultKeyword: CGFloat = 88
    static let check: CGFloat = 20
    static let trailingButton: CGFloat = 20
    static let tile: CGFloat = 20
    /// Where a rounded-border field's text starts inside it: read-only values line up with it.
    static let fieldTextInset: CGFloat = 6
}

/// The tile of an engine, drawn by the launcher's own code so it is the same picture.
enum TileImage {
    static func image(_ tile: MonogramTile, side: CGFloat = ListColumns.tile, radius: CGFloat? = nil) -> NSImage {
        let r = radius ?? (side * 0.25).rounded()
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            TileDrawing.draw(tile, in: rect, radius: r, ctx: ctx)
            return true
        }
    }
}

/// Titles above the columns of a list, in the system's small secondary text.
struct ColumnTitles<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 8) { content }
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}

/// How far a row's selection reaches past its content. A row of a form section has the form's
/// own row padding round it, which the selection fills, as System Settings draws it.
enum SelectionOutset {
    static let formRow = EdgeInsets(top: 5, leading: 6, bottom: 5, trailing: 6)
}

/// The geometry of a list whose rows are packed one under the other with a separator between
/// them, inside a section (the Search Engines table), so the highlight and the separators agree
/// as in NSTableView's inset style: the highlight fills its row between the two separators and
/// never covers one; the two touching it are hidden (`showsSeparator`).
enum PackedListMetrics {
    /// How far the highlight reaches past the rows' content on each side: the room the list's
    /// scroll view adds round the rows. The separators stay within the content, so they end
    /// where the section's own separators do.
    static let sideOutset: CGFloat = 6
    /// A separator's thickness, between two rows.
    static let separatorHeight: CGFloat = 1
    /// Nothing above or below: a row's height is exactly what lies between its separators.
    static let selectionOutset = EdgeInsets(top: 0, leading: sideOutset, bottom: 0, trailing: sideOutset)

    /// The height of `count` rows of `rowHeight` with their separators.
    static func height(rows count: Int, rowHeight: CGFloat) -> CGFloat {
        CGFloat(count) * rowHeight + CGFloat(max(0, count - 1)) * separatorHeight
    }

    /// Whether the separator above row `index` is drawn while row `selected` is selected. As
    /// NSTableRowView does, the two that touch the highlight are not: a line ending against the
    /// rounded selection would cut into its corners.
    static func showsSeparator(before index: Int, selected: Int?) -> Bool {
        guard let selected else { return true }
        return index != selected && index != selected + 1
    }
}

/// A list row that can be selected by a click (and opened by a double click). The selection
/// is the system's: the accent colour, white text, while the window is key.
struct SelectableRow<Content: View>: View {
    var isSelected: Bool
    /// How far the selection reaches past the content (`SelectionOutset`, `PackedListMetrics`).
    var outset: EdgeInsets = SelectionOutset.formRow
    var select: () -> Void
    var open: (() -> Void)?
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .foregroundStyle(isSelected ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
            .background {
                if isSelected {
                    // The system's selection, inset within the section's box as System Settings draws it.
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .selectedContentBackgroundColor))
                        .padding(EdgeInsets(top: -outset.top, leading: -outset.leading,
                                            bottom: -outset.bottom, trailing: -outset.trailing))
                }
            }
            // The single click selects at once (not after the double-click interval).
            .simultaneousGesture(TapGesture().onEnded { select() })
            .onTapGesture(count: 2) { open?() }
    }
}

/// The + and − buttons on the bottom edge of a list section, with room for trailing buttons.
struct PlusMinusBar<Trailing: View>: View {
    var addHelp: String
    var removeHelp: String
    var canRemove: Bool
    var add: () -> Void
    var remove: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            Button(action: add) { Image(systemName: "plus").frame(width: 22, height: 20) }
                .help(addHelp)
                .accessibilityLabel(addHelp)
            Divider().frame(height: 14)
            Button(action: remove) { Image(systemName: "minus").frame(width: 22, height: 20) }
                .help(removeHelp)
                .accessibilityLabel(removeHelp)
                .disabled(!canRemove)
            Spacer(minLength: 8)
            trailing
        }
        .buttonStyle(.borderless)
    }
}

/// A state in a capsule ("Scanning", "No Access"), as in the old folder list.
struct StateBadge: View {
    var badge: ListBadge
    var body: some View {
        let tint: Color = switch badge.style {
        case .warning: .orange
        case .progress: .blue
        case .neutral: .secondary
        }
        Text(badge.text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(tint.opacity(0.16)))
    }
}

/// A sentence that says why something was refused: red, small, under the thing it is about.
struct ProblemText: View {
    var message: String
    var body: some View {
        Text(message)
            .font(.footnote)
            .foregroundStyle(Color(nsColor: .systemRed))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The mark in a field's row whose value is refused: the system's red warning triangle.
struct ProblemMark: View {
    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(Color(nsColor: .systemRed))
            .imageScale(.small)
            .accessibilityLabel("Problem")
    }
}

/// Text for a section footer: small, secondary, a full sentence.
struct FooterText: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A hairline round a tile, so a tile keeps its shape on a fill of its own colour (eBay's blue
/// on the selection) or one as dark as it (GitHub, MDN in dark mode). The launcher's rule
/// (`TileDrawing.edgeColor`): white at 35 % when selected or dark, black at 10 % when light.
struct TileEdge: View {
    var radius: CGFloat
    var selected = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(Color(cgColor: TileDrawing.edgeColor(selected: selected, dark: scheme == .dark)),
                          lineWidth: selected ? TileDrawing.selectedEdgeWidth : TileDrawing.edgeWidth)
    }
}

/// The next selection when an arrow key moves through `ids`: the first row when nothing is
/// selected, and no further than either end.
func movedSelection(_ current: String?, by step: Int, in ids: [String]) -> String? {
    guard !ids.isEmpty else { return nil }
    guard let current, let i = ids.firstIndex(of: current) else { return step < 0 ? ids.last : ids.first }
    return ids[min(max(i + step, 0), ids.count - 1)]
}
