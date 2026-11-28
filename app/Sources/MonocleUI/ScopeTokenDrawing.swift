import AppKit
import CoreText
import MonocleCore

/// Drawing of the generated engine tiles (`MonogramTile`, `ItemIcon.tile`) and of the search
/// scope's token in the field (SPEC 16, DESIGN 4). Core Text and Core Graphics only, so it is
/// safe on the icon cache's queue; nothing here runs on the keystroke path (a row's tile is a
/// cached bitmap, the token is drawn once when the scope is entered).
public enum TileDrawing {
    /// The monogram on a light tile.
    public static let darkText = RGBA(r: 0x1D / 255, g: 0x1D / 255, b: 0x1F / 255)
    /// Of the icon box, the part a tile fills in a row: 28 pt in the 32 pt box (README "Engine
    /// tile in a row"), which keeps its optical size near the application icons around it.
    public static let rowFill: CGFloat = 28.0 / 32.0
    /// Corner radius over side for a tile in a row: 7 on the 28 pt tile.
    public static let rowRadiusRatio: CGFloat = 7.0 / 28.0
    /// Monogram height over tile side (DESIGN 4).
    public static let monogramRatio: CGFloat = 0.45

    /// The tile's colour: "#RRGGBB", "#RGB" or "#RRGGBBAA"; anything else is a neutral grey.
    public static func color(_ tile: MonogramTile) -> RGBA {
        var hex = tile.colorHex.trimmingCharacters(in: .whitespaces)
        if hex.count == 4, hex.hasPrefix("#") { hex = "#" + hex.dropFirst().map { "\($0)\($0)" }.joined() }
        return RGBA(hex: hex) ?? RGBA(r: 0.56, g: 0.56, b: 0.58)
    }

    /// The monogram as drawn: at most two characters (SPEC 16, DESIGN 4).
    public static func monogram(_ tile: MonogramTile) -> String { String(tile.monogram.prefix(2)) }

    /// The hairline round a tile, so its edge holds on a fill of nearly its own colour (eBay's
    /// blue on the accent selection) or on a panel as dark as it (GitHub, MDN): black at 10 % on a
    /// light background, white at 35 % on a dark one, and on a selected row a firmer white line
    /// (60 %, 1 pt): at 0.5 pt and 35 % a blue tile on the blue selection read as a hole.
    public static func edgeColor(selected: Bool, dark: Bool) -> CGColor {
        if selected { return CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.6) }
        return dark ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.35) : CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.1)
    }
    public static let edgeWidth: CGFloat = 0.5
    /// The hairline's width on a selected row.
    public static let selectedEdgeWidth: CGFloat = 1

    /// Strokes the hairline just inside a tile drawn in `rect` (y-up context, points).
    public static func drawEdge(in rect: CGRect, radius: CGFloat, color: CGColor, width w: CGFloat = edgeWidth, ctx: CGContext) {
        ctx.saveGState()
        ctx.addPath(continuousRoundedPath(rect.insetBy(dx: w / 2, dy: w / 2), radius: max(0, radius - w / 2)))
        ctx.setStrokeColor(color)
        ctx.setLineWidth(w)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Where a row's tile sits in its icon box (the same rect `rowImage` fills), and its radius.
    public static func rowTileRect(in box: CGRect) -> (rect: CGRect, radius: CGFloat) {
        let side = box.width * rowFill
        let rect = CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side)
        return (rect, side * rowRadiusRatio)
    }

    /// Draws the tile into `rect` of a y-up context: a continuous squircle in the tile's colour
    /// and the monogram in white or dark, SF Pro Rounded Semibold at 0.45 of the side (smaller if
    /// two wide letters would not fit), centred on its capitals.
    public static func draw(_ tile: MonogramTile, in rect: CGRect, radius: CGFloat, ctx: CGContext) {
        ctx.saveGState()
        ctx.addPath(continuousRoundedPath(rect, radius: radius))
        ctx.setFillColor(color(tile).cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        let text = monogram(tile)
        guard !text.isEmpty else { return }
        var size = rect.height * monogramRatio
        func line(_ size: CGFloat) -> (CTLine, CTFont) {
            let font = roundedSemibold(size)
            let colour = (tile.darkText ? darkText : RGBA(r: 1, g: 1, b: 1)).cgColor
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour,
            ]
            return (CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs)), font)
        }
        var (l, font) = line(size)
        var width = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
        let limit = rect.width * 0.78
        if width > limit, width > 0 {
            size *= limit / width
            (l, font) = line(size)
            width = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
        }
        let cap = CTFontGetCapHeight(font)
        ctx.textPosition = CGPoint(x: rect.midX - width / 2, y: rect.midY - cap / 2)
        CTLineDraw(l, ctx)
    }

    static func roundedSemibold(_ size: CGFloat) -> CTFont {
        let base = NSFont.systemFont(ofSize: size, weight: .semibold)
        if let d = base.fontDescriptor.withDesign(.rounded), let f = NSFont(descriptor: d, size: size) { return f as CTFont }
        return base as CTFont
    }

    /// A row's tile as a square bitmap of `px` pixels: the tile fills `rowFill` of it, centred,
    /// with the app-icon corner ratio. Not a template: drawn in its own colours.
    public static func rowImage(_ tile: MonogramTile, pixels px: Int) -> CGImage? {
        guard px > 0, let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                              | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let side = (CGFloat(px) * rowFill).rounded()
        let origin = ((CGFloat(px) - side) / 2).rounded()
        draw(tile, in: CGRect(x: origin, y: origin, width: side, height: side), radius: side * rowRadiusRatio, ctx: ctx)
        return ctx.makeImage()
    }
}

/// The search scope's token at the left of the field: a rounded capsule tinted with the
/// engine's colour, holding the 20 pt tile, the engine's name in 13 pt Medium and a "›"
/// (DESIGN 4). Laid out and drawn once per scope entry and per theme.
public struct ScopeTokenLayout: Equatable {
    public static let height: CGFloat = 28
    public static let leftPadding: CGFloat = 4
    public static let tileSide: CGFloat = 20
    public static let tileRadius: CGFloat = 5
    public static let tileGap: CGFloat = 6
    public static let chevronGap: CGFloat = 4
    public static let rightPadding: CGFloat = 10
    /// From the field box's leading edge to the token, and from the token to the query text.
    public static let inset: CGFloat = 8
    public static let textGap: CGFloat = 8
    public static let chevron = "\u{203A}"
    /// The token's fill: the engine colour at 16 % on a light theme, 28 % on a dark one.
    public static func fillAlpha(dark: Bool) -> Double { dark ? 0.28 : 0.16 }
    /// The field border's accent while scoped: 1.5 pt, inside, the accent at 60 %.
    public static let borderWidth: CGFloat = 1.5
    public static let borderAlpha = 0.6
    /// The least contrast the accent keeps with the search box (WCAG's 3:1 for state, as the caret).
    public static let accentContrast = 3.0

    /// The scope's accent in a theme: the engine's colour, or, where that would not stand
    /// 3:1 against the search box (IMDb's yellow on a light field, MDN's near-black on a dark
    /// one), the same colour taken toward black on a light theme or white on a dark one, in
    /// tenths, until it does. It colours the caret, the field's border and the token's fill;
    /// the tile keeps the engine's own colour.
    public static func accent(_ tile: MonogramTile, on background: RGBA, dark: Bool) -> RGBA {
        let base = TileDrawing.color(tile)
        if RGBA.contrast(base, background) >= accentContrast { return base }
        let ink = dark ? RGBA(r: 1, g: 1, b: 1) : RGBA(r: 0, g: 0, b: 0)
        for step in 1...10 {
            let t = Double(step) / 10
            let mixed = RGBA(r: base.r + (ink.r - base.r) * t, g: base.g + (ink.g - base.g) * t, b: base.b + (ink.b - base.b) * t)
            if RGBA.contrast(mixed, background) >= accentContrast { return mixed }
        }
        return ink
    }

    /// The token's corner radius: a capsule, half its height (DESIGN 2.5: "height / 2, 14 for a
    /// 28 pt token"), whatever the field box's radius. (The parameters are kept for callers
    /// that pass the box; they no longer change the answer.)
    public static func radius(fieldRadius: CGFloat, gap: CGFloat) -> CGFloat { height / 2 }

    public var width: CGFloat
    public var radius: CGFloat

    /// The name's font, whatever face the theme uses for the field (DESIGN 2.2).
    public static var nameFont: NSFont { NSFont.systemFont(ofSize: 13, weight: .medium) }

    @MainActor
    public init(token: ScopeToken, fieldRadius: CGFloat, gap: CGFloat) {
        let font = ScopeTokenLayout.nameFont
        let name = ceil((token.title as NSString).size(withAttributes: [.font: font]).width)
        let chevron = ceil((ScopeTokenLayout.chevron as NSString).size(withAttributes: [.font: font]).width)
        width = ScopeTokenLayout.leftPadding + ScopeTokenLayout.tileSide + ScopeTokenLayout.tileGap + name
            + ScopeTokenLayout.chevronGap + chevron + ScopeTokenLayout.rightPadding
        radius = ScopeTokenLayout.radius(fieldRadius: fieldRadius, gap: gap)
    }

    /// Draws the token into a y-up context whose origin is the token's lower left, in points:
    /// fill, tile, name in `textColor`, chevron in `chevronColor`. The theme decides the colours
    /// and whether it is dark.
    public func draw(token: ScopeToken, accent: RGBA, textColor: CGColor, chevronColor: CGColor, dark: Bool, scale: CGFloat,
                     in ctx: CGContext) {
        let h = ScopeTokenLayout.height
        var fill = accent
        fill.a = ScopeTokenLayout.fillAlpha(dark: dark)
        ctx.addPath(continuousRoundedPath(CGRect(x: 0, y: 0, width: width, height: h), radius: radius))
        ctx.setFillColor(fill.cgColor)
        ctx.fillPath()
        let side = ScopeTokenLayout.tileSide
        let tileRect = CGRect(x: ScopeTokenLayout.leftPadding, y: (h - side) / 2, width: side, height: side)
        TileDrawing.draw(token.tile, in: tileRect, radius: ScopeTokenLayout.tileRadius, ctx: ctx)
        TileDrawing.drawEdge(in: tileRect, radius: ScopeTokenLayout.tileRadius,
                             color: TileDrawing.edgeColor(selected: false, dark: dark), ctx: ctx)

        let font = ScopeTokenLayout.nameFont
        func line(_ s: String, _ colour: CGColor) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font as CTFont,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour,
            ]))
        }
        // Text centred on its capitals, the way a control centres its title, on a device pixel.
        let baseline = ((h - font.capHeight) / 2 * scale).rounded() / scale
        let name = line(token.title, textColor)
        var x = tileRect.maxX + ScopeTokenLayout.tileGap
        ctx.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(name, ctx)
        x += ceil(CGFloat(CTLineGetTypographicBounds(name, nil, nil, nil))) + ScopeTokenLayout.chevronGap
        ctx.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line(ScopeTokenLayout.chevron, chevronColor), ctx)
    }
}

/// The token's layer: drawn with `draw(in:)` like the rows, so the picture on screen and the
/// off-screen render come from the same code. Redrawn only when the scope or theme changes.
final class ScopeTokenLayer: CALayer {
    struct Content {
        var token: ScopeToken
        var layout: ScopeTokenLayout
        var accent: RGBA
        var text: CGColor
        var chevron: CGColor
        var dark: Bool
    }
    var content: Content? { didSet { setNeedsDisplay() } }

    override init() {
        super.init()
        needsDisplayOnBoundsChange = true
    }
    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(in ctx: CGContext) {
        guard let c = content else { return }
        c.layout.draw(token: c.token, accent: c.accent, textColor: c.text, chevronColor: c.chevron, dark: c.dark, scale: contentsScale, in: ctx)
    }
}
