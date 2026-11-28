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
        // What real rows say (SPEC 19): an application alone, a file with its folder's name.
        ("Notes", "", "note.text"),
        ("Meeting Notes.pages", "Documents", "doc.text"),
        ("Release Notes.md", "Documents", "doc.richtext"),
    ]

    /// Looks a theme up by name. The app's catalog is MonocleUI's `ThemeStore`,
    /// which has the themes themselves; any other catalog has names only.
    static func theme(named name: String, in catalog: (any ThemeCatalog)?) -> Theme? {
        (catalog as? ThemeStore)?.find(name)
    }

    /// The width of the launcher in a theme thumbnail: narrower than the real panel, so the
    /// field and the rows are still recognisable at the size of a thumbnail.
    static let thumbnailWidth: Double = 340

    /// The launcher with two rows at a narrow width, for the theme chooser's thumbnails.
    static func thumbnail(for theme: Theme) -> CGImage? {
        var narrow = theme
        narrow.window.width = thumbnailWidth
        return image(for: narrow, rows: 2)
    }

    /// The launcher with three rows, at the theme's own width, one pixel per point.
    static func image(for theme: Theme, rows count: Int = sampleRows.count) -> CGImage? {
        let content = LauncherContentView(theme: theme, visibleRows: count, scale: 1)
        content.text = sampleQuery
        content.textDidChange()
        let rows = sampleRows.prefix(count).map { r in
            RowModel(key: r.title, title: r.title, subtitle: r.subtitle, hint: "",
                     icon: symbolMask(r.symbol, pixels: 80), iconIsTemplate: true)
        }
        content.setRows(rows, selectedSlot: 0, indicator: nil)
        // The LaunchBar header (SPEC 19), as the panel shows it with the first row selected: its
        // icon and name, and what was typed in small capitals.
        if let first = sampleRows.first {
            content.setHeader(.item(HeaderItem(icon: symbolMask(first.symbol, pixels: 80), iconIsTemplate: true,
                                               name: first.title, typed: sampleQuery)))
        }
        return content.renderImage(scale: 1)
    }

    /// An SF Symbol as an alpha mask; the row draws it in its text colour.
    static func symbolMask(_ name: String, pixels px: Int) -> CGImage? {
        IconCache.systemRenderer(.symbol(name), px)
    }
}
