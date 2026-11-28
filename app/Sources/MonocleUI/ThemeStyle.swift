import AppKit
import MonocleCore

/// A theme resolved to AppKit objects and text metrics. Built once per theme
/// switch (and per display scale), never on the keystroke path.
public struct ThemeStyle {
    public struct Text {
        public var font: NSFont
        public var color: CGColor
        public var selectedColor: CGColor
        /// Height of an AppKit label in this font.
        public var lineHeight: CGFloat
        /// Where an AppKit label of that height puts its first baseline, measured from its top edge.
        public var baselineFromTop: CGFloat
    }

    /// What is behind the tint layer.
    public enum Backdrop: Equatable {
        case opaque
        case material(NSVisualEffectView.Material)
        case glass
    }

    public let theme: Theme
    public let appearance: NSAppearance
    public let windowBackground: CGColor
    public let border: CGColor
    public let searchBackground: CGColor
    public let searchText: NSColor
    public let placeholder: NSColor
    public let selection: NSColor
    public let caret: NSColor
    public let searchFont: NSFont
    /// Height of the search field: a label's height in the search font.
    public let searchLineHeight: CGFloat
    public let selectedRow: CGColor
    public let title: Text
    public let subtitle: Text
    public let shortcut: Text
    public let indicator: CGColor
    /// Shown in a row until its icon bitmap is ready.
    public let iconPlaceholder: CGImage?
    public let backdrop: Backdrop

    /// The height AppKit gives a single-line label in `font`, and its first
    /// baseline from the top. The layer rows place their Core Text lines on
    /// exactly this baseline, which is what makes them sit where an NSTextField
    /// label would (the prototype centred ascent + descent and came out lower).
    @MainActor
    public static func labelMetrics(_ font: NSFont) -> (lineHeight: CGFloat, baselineFromTop: CGFloat) {
        let label = NSTextField(labelWithString: "Ag")
        label.font = font
        let size = label.fittingSize
        label.frame = NSRect(origin: .zero, size: size)
        return (ceil(size.height), label.firstBaselineOffsetFromTop)
    }

    @MainActor
    public init(_ t: Theme) {
        theme = t
        let look = t.nsAppearance
        // Themes are repaired when loaded; the grey only shows for a theme built in code with a bad token.
        func rgba(_ token: String) -> RGBA { ThemeColor.resolve(token, appearance: look) ?? RGBA(r: 0.5, g: 0.5, b: 0.5) }
        func text(_ s: Theme.TextStyle) -> Text {
            let f = ThemeFont.resolve(s.font, size: s.size)
            let m = ThemeStyle.labelMetrics(f)
            return Text(font: f, color: rgba(s.color).cgColor, selectedColor: rgba(s.selectedColor).cgColor,
                        lineHeight: m.lineHeight, baselineFromTop: m.baselineFromTop)
        }
        appearance = look
        windowBackground = rgba(t.window.background).cgColor
        border = rgba(t.window.borderColor).cgColor
        searchBackground = rgba(t.search.background).cgColor
        searchText = rgba(t.search.text).nsColor
        placeholder = rgba(t.search.placeholder).nsColor
        selection = rgba(t.search.selection).nsColor
        caret = rgba(t.search.caret).nsColor
        searchFont = ThemeFont.resolve(t.search.font, size: t.search.fontSize)
        searchLineHeight = ThemeStyle.labelMetrics(searchFont).lineHeight
        selectedRow = rgba(t.row.selectedBackground).cgColor
        title = text(t.row.title)
        subtitle = text(t.row.subtitle)
        shortcut = text(t.row.shortcut)
        indicator = rgba(t.list.indicatorColor).cgColor
        iconPlaceholder = ThemeStyle.makePlaceholder(color: rgba(t.row.iconPlaceholder).cgColor)
        switch t.material?.lowercased() {
        case nil: backdrop = .opaque
        case "glass": backdrop = .glass
        case "menu": backdrop = .material(.menu)
        case "sidebar": backdrop = .material(.sidebar)
        case "underwindowbackground": backdrop = .material(.underWindowBackground)
        case "headerview": backdrop = .material(.headerView)
        case "hudwindow": backdrop = .material(.hudWindow)
        default: backdrop = .material(.popover)
        }
    }

    private static func makePlaceholder(color: CGColor) -> CGImage? {
        let px = 64
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let r = CGRect(x: 6, y: 6, width: px - 12, height: px - 12)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.setFillColor(color)
        ctx.fillPath()
        return ctx.makeImage()
    }
}

/// Row geometry. Rects are row-local with y growing downward.
public struct RowLayout: Equatable {
    /// The hint of a row that Tab takes into a search scope, in place of its Command-digit.
    public static let scopeHintText = "Tab \u{21E5}"
    /// The hint of a search scope's submit row ("Search eBay for “lego”", SPEC 16): Return
    /// runs it, whatever is selected around it. Command-1 still runs it too; the rows under it
    /// keep their own Command-digits, so a hint always names the chord that runs its row.
    public static let returnHintText = "\u{21A9}"

    public var width: CGFloat
    public var height: CGFloat
    public var cornerRadius: CGFloat
    public var icon: CGRect
    public var title: CGRect
    public var subtitle: CGRect
    public var hint: CGRect
    /// The hint column of a row that enters a search scope on Tab ("Tab ⇥", SPEC 16): wider
    /// than a Command-digit, so that row's title and subtitle end earlier.
    public var scopeHint: CGRect
    /// The title and subtitle width in such a row.
    public var scopeTextWidth: CGFloat
    /// Text baselines, row-local with y down, on a whole device pixel.
    public var titleBaseline: CGFloat
    public var subtitleBaseline: CGFloat
    public var hintBaseline: CGFloat
    /// The title's baseline in a row that has no second line: the title alone, centred in the row.
    public var soloTitleBaseline: CGFloat

    public init(style: ThemeStyle, width: CGFloat, scale: CGFloat) {
        let r = style.theme.row
        self.width = width
        height = r.height
        cornerRadius = r.cornerRadius
        func px(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        icon = CGRect(x: r.paddingH, y: px((r.height - r.iconSize) / 2), width: r.iconSize, height: r.iconSize)
        // The Command glyph is drawn in the shortcut font; themes use a system font there so it matches the digit.
        let hintWidth = ceil(("\u{2318}8" as NSString).size(withAttributes: [.font: style.shortcut.font]).width) + 4
        hint = CGRect(x: width - r.paddingH - 4 - hintWidth, y: px((r.height - style.shortcut.lineHeight) / 2),
                      width: hintWidth, height: style.shortcut.lineHeight)
        let tabWidth = ceil((RowLayout.scopeHintText as NSString).size(withAttributes: [.font: style.shortcut.font]).width) + 4
        scopeHint = CGRect(x: hint.maxX - tabWidth, y: hint.minY, width: tabWidth, height: hint.height)
        let textX = icon.maxX + r.iconPadding
        let block = style.title.lineHeight + r.textSpacing + style.subtitle.lineHeight
        let top = px((r.height - block) / 2)
        let textWidth = max(10, hint.minX - 12 - textX)
        scopeTextWidth = max(10, min(textWidth, scopeHint.minX - 12 - textX))
        title = CGRect(x: textX, y: top, width: textWidth, height: style.title.lineHeight)
        subtitle = CGRect(x: textX, y: top + style.title.lineHeight + r.textSpacing,
                          width: textWidth, height: style.subtitle.lineHeight)
        // A label occupying each rect would have its baseline here.
        titleBaseline = px(title.minY + style.title.baselineFromTop)
        subtitleBaseline = px(subtitle.minY + style.subtitle.baselineFromTop)
        hintBaseline = px(hint.minY + style.shortcut.baselineFromTop)
        soloTitleBaseline = px((r.height - style.title.lineHeight) / 2 + style.title.baselineFromTop)
    }
}

/// The continuous-curvature rounded rectangle native panels use, as a path for masks and clips.
public func continuousRoundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    let r = min(radius, min(rect.width, rect.height) / 2)
    guard r > 0 else { return CGPath(rect: rect, transform: nil) }
    return NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).cgPath
}
