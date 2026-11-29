import AppKit
import MonocleCore

/// What the System themes' panel is made of (SPEC 18, "Material: both"): Liquid Glass
/// (`NSGlassEffectView`) or classic vibrancy (`NSVisualEffectView`). A Settings value,
/// `panelMaterial` (`Settings.panelMaterial`), holds the choice as "glass" or "vibrancy"; the app hands it to the panel
/// (`PanelController.panelMaterial`). It applies to themes whose `material` is "glass" (the System
/// themes); a brand theme stays opaque whatever it says, and a theme that names a vibrancy material
/// of its own keeps it.
public enum PanelMaterial: String, Sendable, Equatable, CaseIterable {
    case glass
    /// Liquid Glass's clear style: far more of the desktop shows through.
    case clearGlass
    case vibrancy

    /// Liquid Glass of either style.
    public var isGlass: Bool { self != .vibrancy }

    /// Glass, as SPEC 18 says, unless its show latency is found to miss SPEC 3 row 1.
    public static let standard = PanelMaterial.glass
    /// The vibrancy material: the classic floating-panel look, with no tint over it.
    public static let vibrancyMaterial = NSVisualEffectView.Material.popover

    /// From the typed setting (`Settings.panelMaterial`).
    public init(_ setting: PanelMaterialSetting) {
        switch setting {
        case .glass: self = .glass
        case .clearGlass: self = .clearGlass
        case .vibrancy: self = .vibrancy
        }
    }
}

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
    /// A notice's warning glyph (exclamationmark.triangle): system orange where the selection
    /// follows the accent colour, otherwise the theme's own accent (Claude's clay).
    public let warning: CGColor
    /// A failure notice's line in the header (SPEC 24): the system red, in every theme, as the
    /// system writes a refusal.
    public let failure: CGColor
    public let title: Text
    public let subtitle: Text
    public let shortcut: Text
    public let indicator: CGColor
    /// The 0.5 pt lines between rows and under the header.
    public let separator: CGColor
    /// Shown in a row until its icon bitmap is ready.
    public let iconPlaceholder: CGImage?
    public let backdrop: Backdrop
    public let material: PanelMaterial
    /// Liquid Glass's style for a glass backdrop: clear for `.clearGlass`, regular otherwise.
    public var glassStyle: NSGlassEffectView.Style { material == .clearGlass ? .clear : .regular }
    /// The dimming over clear glass that keeps text legible over a busy desktop: a light veil
    /// in the light themes, a dark one in the dark themes. Regular glass takes no tint.
    public var glassTint: NSColor? {
        guard material == .clearGlass else { return nil }
        return theme.isDark ? NSColor(white: 0, alpha: 0.28) : NSColor(white: 1, alpha: 0.32)
    }
    /// The header's item name, its placeholder name ("Monocle", "No Results") and the typed text
    /// in small capitals (SPEC 19).
    public let headerFont: NSFont
    public let headerPlaceholderFont: NSFont
    public let typedFont: NSFont
    /// The colour of the header's name: the field's text colour.
    public let headerText: CGColor
    /// What the off-screen render paints where the system blur would be. Glass: the mockups'
    /// stand-in for the glass fill (README "Glass"); vibrancy: the theme's nominal backdrop.
    public let renderBackdrop: RGBA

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

    /// The font with lower- and upper-case letters as small capitals (the header's typed text,
    /// LaunchBar's "CH").
    public static func smallCaps(_ font: NSFont) -> NSFont {
        let features: [[NSFontDescriptor.FeatureKey: Int]] = [
            [.typeIdentifier: kLowerCaseType, .selectorIdentifier: kLowerCaseSmallCapsSelector],
            [.typeIdentifier: kUpperCaseType, .selectorIdentifier: kUpperCaseSmallCapsSelector],
        ]
        let d = font.fontDescriptor.addingAttributes([.featureSettings: features])
        return NSFont(descriptor: d, size: font.pointSize) ?? font
    }

    @MainActor
    public init(_ t: Theme, material: PanelMaterial = .standard) {
        theme = t
        self.material = material
        let look = t.nsAppearance
        // Themes are repaired when loaded; the grey only shows for a theme built in code with a bad token.
        func rgba(_ token: String) -> RGBA { ThemeColor.resolve(token, appearance: look) ?? RGBA(r: 0.5, g: 0.5, b: 0.5) }
        func text(_ s: Theme.TextStyle, digitsAligned: Bool = false) -> Text {
            var f = ThemeFont.resolve(s.font, size: s.size)
            // R4: a column of "⌘1" … "⌘9" must not wobble: the system font with tabular digits.
            if digitsAligned, s.font.lowercased() == "system" { f = .monospacedDigitSystemFont(ofSize: s.size, weight: .regular) }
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
        warning = ThemeColor.isSystem(t.row.selectedBackground) ? rgba("system:systemOrangeColor").cgColor : selectedRow
        failure = rgba("system:systemRedColor").cgColor
        title = text(t.row.title)
        subtitle = text(t.row.subtitle)
        shortcut = text(t.row.shortcut, digitsAligned: true)
        indicator = rgba(t.list.indicatorColor).cgColor
        separator = rgba(t.list.separatorColor).cgColor
        iconPlaceholder = ThemeStyle.makePlaceholder(color: rgba(t.row.iconPlaceholder).cgColor)
        headerFont = ThemeFont.resolve(t.header.font, size: t.header.size)
        headerPlaceholderFont = ThemeFont.resolve(t.header.placeholderFont, size: t.header.size)
        typedFont = ThemeStyle.smallCaps(.systemFont(ofSize: t.header.typedSize, weight: .medium))
        headerText = rgba(t.search.text).cgColor
        switch t.material?.lowercased() {
        case nil: backdrop = .opaque
        case "glass": backdrop = material.isGlass ? .glass : .material(PanelMaterial.vibrancyMaterial)
        case "menu": backdrop = .material(.menu)
        case "sidebar": backdrop = .material(.sidebar)
        case "underwindowbackground": backdrop = .material(.underWindowBackground)
        case "headerview": backdrop = .material(.headerView)
        case "hudwindow": backdrop = .material(.hudWindow)
        default: backdrop = .material(.popover)
        }
        if backdrop == .glass {
            renderBackdrop = t.isDark ? RGBA(r: 0x1E / 255, g: 0x1E / 255, b: 0x20 / 255) : RGBA(r: 0xF4 / 255, g: 0xF4 / 255, b: 0xF6 / 255)
        } else {
            renderBackdrop = t.nominalBackdrop
        }
    }

    /// R8: the pending icon is a 28 pt continuous squircle (radius 6) in the 32 pt box, so it
    /// does not pass for an application.
    private static func makePlaceholder(color: CGColor) -> CGImage? {
        let px = 64
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let side = CGFloat(px) * 28 / 32
        let r = CGRect(x: (CGFloat(px) - side) / 2, y: (CGFloat(px) - side) / 2, width: side, height: side)
        ctx.addPath(continuousRoundedPath(r, radius: CGFloat(px) * 6 / 32))
        ctx.setFillColor(color)
        ctx.fillPath()
        return ctx.makeImage()
    }
}

/// Row geometry for the single-line rows of SPEC 19. Rects are row-local with y growing downward.
///
///     |8| [icon 32] |8| Title 15 …………………………  |24|  secondary 13 |8| › |12|
///
/// The secondary text (a file's folder, an answer's expression, an engine's "Search …") trails,
/// right-aligned; a browsable row ends in a chevron. Hints ("⌘1", "Tab ⇥", "↩") are drawn only
/// when the theme asks for them (`Theme.List.showsShortcuts`), right-aligned at the same edge.
public struct RowLayout: Equatable {
    /// The hint of a row that Tab takes into a search scope, in place of its Command-digit.
    public static let scopeHintText = "Tab \u{21E5}"
    /// The hint of a search scope's submit row ("Search eBay for “lego”", SPEC 16): Return
    /// runs it, whatever is selected around it. Command-1 still runs it too; the rows under it
    /// keep their own Command-digits, so a hint always names the chord that runs its row.
    public static let returnHintText = "\u{21A9}"
    /// The hint of a notice's Undo row (SPEC 24): Command-Z runs it, a chord found nowhere else.
    public static let undoHintText = "\u{2318}Z"
    /// From the row's right edge to the last thing in it (text, chevron or hint) (R2).
    public static let trailingInset: CGFloat = 12
    /// The least room between the title and whatever trails it.
    public static let titleToTrailingGap: CGFloat = 24
    /// From the secondary text to the chevron, and from the text to a hint (R3).
    public static let chevronGap: CGFloat = 8
    public static let textToHintGap: CGFloat = 12
    /// The chevron of a browsable row: `chevron.right`, 12 pt Semibold.
    public static let chevronPointSize: CGFloat = 12
    /// The secondary text keeps at least this much before the title takes the rest.
    public static let minimumSecondaryWidth: CGFloat = 80

    public var width: CGFloat
    public var height: CGFloat
    public var cornerRadius: CGFloat
    public var icon: CGRect
    /// The title's column when nothing trails it: from after the icon to the trailing inset.
    public var title: CGRect
    /// The hint column, sized for the widest hint there is ("Tab ⇥"), right edge at the inset.
    public var hint: CGRect
    /// Where the separators between rows start and end (row-local x): under the titles, and
    /// 12 short of the right edge (README: x = 56 to W − 20 in the panel).
    public var separatorStart: CGFloat
    public var separatorEnd: CGFloat
    /// Baselines (row-local, y down, on a whole device pixel), each line's cap height centred on
    /// the row's middle (README "Text centring").
    public var titleBaseline: CGFloat
    public var secondaryBaseline: CGFloat
    public var hintBaseline: CGFloat
    /// The right edge of the trailing content.
    public var trailingEdge: CGFloat { width - RowLayout.trailingInset }

    public init(style: ThemeStyle, width: CGFloat, scale: CGFloat) {
        let r = style.theme.row
        self.width = width
        height = r.height
        cornerRadius = r.cornerRadius
        func px(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        icon = CGRect(x: r.paddingH, y: px((r.height - r.iconSize) / 2), width: r.iconSize, height: r.iconSize)
        let textX = icon.maxX + r.iconPadding
        let trailing = width - RowLayout.trailingInset
        title = CGRect(x: textX, y: 0, width: max(10, trailing - textX), height: r.height)
        let hintWidth = ceil((RowLayout.scopeHintText as NSString).size(withAttributes: [.font: style.shortcut.font]).width)
        hint = CGRect(x: trailing - hintWidth, y: 0, width: hintWidth, height: r.height)
        separatorStart = textX
        separatorEnd = trailing
        func baseline(_ font: NSFont) -> CGFloat { px(r.height / 2 + font.capHeight / 2) }
        titleBaseline = baseline(style.title.font)
        secondaryBaseline = baseline(style.subtitle.font)
        hintBaseline = baseline(style.shortcut.font)
    }
}

/// The continuous-curvature rounded rectangle native panels use (`cornerCurve = .continuous`),
/// as a path for masks, clips and fills (R7): each corner is a superellipse quadrant (n = 4.6)
/// that reaches 1.528 × r along each edge, the reach of Core Animation's continuous corner.
///
/// A radius of half the short side or more asks for a capsule (the scope token, the Send badge):
/// that has circular ends, as every system capsule does. The superellipse's 1.528 × r reach is
/// cut to half the side there and leaves near-square ends.
public func continuousRoundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    let short = min(rect.width, rect.height)
    if radius >= short / 2, short > 0 {
        return CGPath(roundedRect: rect, cornerWidth: short / 2, cornerHeight: short / 2, transform: nil)
    }
    let r = min(radius, short / 2)
    guard r > 0 else { return CGPath(rect: rect, transform: nil) }
    let e = min(r * 1.528, min(rect.width, rect.height) / 2)
    let n: CGFloat = 4.6
    let steps = 16
    let path = CGMutablePath()
    // Corner centres inset by `e`; angles sweep each quadrant in turn (y-up or y-down alike: the shape is symmetric).
    let corners: [(CGFloat, CGFloat, CGFloat)] = [
        (rect.maxX - e, rect.maxY - e, 0), (rect.minX + e, rect.maxY - e, .pi / 2),
        (rect.minX + e, rect.minY + e, .pi), (rect.maxX - e, rect.minY + e, 3 * .pi / 2),
    ]
    for (cx, cy, start) in corners {
        for i in 0...steps {
            let t = start + CGFloat(i) / CGFloat(steps) * (.pi / 2)
            let c = cos(t), s = sin(t)
            let x = pow(abs(c), 2 / n) * (c < 0 ? -1 : 1)
            let y = pow(abs(s), 2 / n) * (s < 0 ? -1 : 1)
            let p = CGPoint(x: cx + x * e, y: cy + y * e)
            if path.isEmpty { path.move(to: p) } else { path.addLine(to: p) }
        }
    }
    path.closeSubpath()
    return path
}
