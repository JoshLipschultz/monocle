import AppKit
import MonocleCore
import MonocleUI

/// A small picture of the launcher in a theme, drawn off-screen by the
/// launcher's own content view (the same code that draws the real panel), with
/// made-up rows.
@MainActor
enum ThemePreview {
    /// Made-up results: the preview never shows what is on this Mac.
    static let sampleQuery = "notes"
    static let sampleRows: [(title: String, subtitle: String, symbol: String)] = [
        // What real rows say: an application's bundle path, a file's folder as "~/…".
        ("Notes", "/Applications/Notes.app", "note.text"),
        ("Meeting Notes.pages", "~/Documents", "doc.text"),
        ("Release Notes.md", "~/Documents", "doc.richtext"),
    ]

    /// Looks a theme up by name. The app's catalog is MonocleUI's `ThemeStore`,
    /// which has the themes themselves; any other catalog has names only.
    static func theme(named name: String, in catalog: (any ThemeCatalog)?) -> Theme? {
        (catalog as? ThemeStore)?.find(name)
    }

    /// The launcher with three rows, at the theme's own width, one pixel per point.
    static func image(for theme: Theme) -> CGImage? {
        let content = LauncherContentView(theme: theme, visibleRows: sampleRows.count, scale: 1)
        content.text = sampleQuery
        content.textDidChange()
        let rows = sampleRows.enumerated().map { i, r in
            RowModel(key: r.title, title: r.title, subtitle: r.subtitle, hint: "⌘\(i + 1)",
                     icon: symbolMask(r.symbol, pixels: 80), iconIsTemplate: true)
        }
        content.setRows(rows, selectedSlot: 0, indicator: nil)
        return content.renderImage(scale: 1)
    }

    /// An SF Symbol as an alpha mask; the row draws it in its text colour.
    static func symbolMask(_ name: String, pixels px: Int) -> CGImage? {
        IconCache.systemRenderer(.symbol(name), px)
    }
}
