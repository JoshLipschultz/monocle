// Off-screen renderer for Monocle's SPEC 15 ask-mode mockups, in the SPEC 19 (LaunchBar-style)
// visual language. Copied from ../launchbar-mockups (helpers, theme, item-mode panel) and extended.
// No windows, no NSApplication: every image is drawn into an NSBitmapImageRep at 2x.
//
//   swift build -c release --package-path . --scratch-path <tmp> && <tmp>/release/AskMockups out

import AppKit
import CoreText
import UniformTypeIdentifiers

// MARK: - Metrics (points). README.md copies this table.

enum M {
    static let scale: CGFloat = 2
    static let panelWidth: CGFloat = 680
    static let inset: CGFloat = 8                 // panel edge -> header / field box / row selection
    static let headerHeight: CGFloat = 56         // header band (icon mode and field mode alike)
    static let headerIcon: CGFloat = 40
    static let iconCentreX: CGFloat = 32          // shared centre line: header icon, field glyph, row icons
    static let headerNameX: CGFloat = 60          // 32 + 40/2 + 8
    static let headerNameSize: CGFloat = 22
    static let typedSize: CGFloat = 15            // small caps, right-aligned
    static let typedTrailing: CGFloat = 20        // from the panel's right edge (8 inset + 12)
    static let headerToList: CGFloat = 8          // gap holding the hairline
    static let rowHeight: CGFloat = 44
    static let rowIcon: CGFloat = 32
    static let rowIconX: CGFloat = 16             // from the panel edge
    static let titleX: CGFloat = 56               // from the panel edge
    static let titleSize: CGFloat = 15
    static let secondarySize: CGFloat = 13
    static let rowTrailing: CGFloat = 12          // text / chevron right edge inside the row
    static let chevronSize: CGFloat = 12
    static let chevronGap: CGFloat = 8            // secondary text -> chevron
    static let separatorInsetLeft: CGFloat = 56   // separators start under the titles
    static let separatorInsetRight: CGFloat = 20
    static let fieldGlyph: CGFloat = 17
    static let fieldTextX: CGFloat = 56
    static let fieldTextSize: CGFloat = 22
    static let caretWidth: CGFloat = 2
    static let caretHeight: CGFloat = 26
    static let symbolInRow: CGFloat = 16
    static let tokenHeight: CGFloat = 28
    static let tokenX: CGFloat = 16
    static let tokenTile: CGFloat = 20
    static let backdropMargin: CGFloat = 40       // mockup only: wallpaper around the panel
}

// MARK: - Theme

struct Theme {
    let name: String
    let slug: String
    let dark: Bool
    let glass: Bool
    let radius: CGFloat
    let panelFill: NSColor
    let panelBorder: NSColor
    let fieldFill: NSColor
    let text: NSColor          // header name, field text
    let title: NSColor         // row titles
    let secondary: NSColor
    let tertiary: NSColor
    let placeholder: NSColor
    let separator: NSColor
    let accent: NSColor        // selection fill
    let onAccent: NSColor
    let onAccentSecondary: NSColor
    let caret: NSColor
    let backdropTop: NSColor
    let backdropBottom: NSColor
    let headerFont: (CGFloat, NSFont.Weight) -> NSFont
    let fieldFont: (CGFloat) -> NSFont
    var innerRadius: CGFloat { max(4, radius - M.inset) }
}

func hex(_ s: String) -> NSColor {
    var v: UInt64 = 0
    let h = s.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    Scanner(string: h).scanHexInt64(&v)
    if h.count == 8 {
        return NSColor(srgbRed: CGFloat((v >> 24) & 255) / 255, green: CGFloat((v >> 16) & 255) / 255,
                       blue: CGFloat((v >> 8) & 255) / 255, alpha: CGFloat(v & 255) / 255)
    }
    return NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                   blue: CGFloat(v & 255) / 255, alpha: 1)
}

/// Resolve a dynamic system colour under a given appearance into a fixed sRGB colour.
func resolve(_ c: NSColor, dark: Bool) -> NSColor {
    var out = c
    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        out = c.usingColorSpace(.sRGB) ?? c
    }
    return out
}

func system(_ c: NSColor, _ dark: Bool) -> NSColor { resolve(c, dark: dark) }

let sysFont: (CGFloat, NSFont.Weight) -> NSFont = { NSFont.systemFont(ofSize: $0, weight: $1) }

func systemTheme(dark: Bool) -> Theme {
    // Accent pinned to blue (selectedContentBackgroundColor with the Blue accent) so the
    // renders do not depend on this Mac's accent setting.
    Theme(name: dark ? "System Dark" : "System Light", slug: dark ? "system-dark" : "system-light",
          dark: dark, glass: true, radius: 20,
          panelFill: dark ? hex("#1E1E20C7") : hex("#F7F7F9C2"),
          panelBorder: dark ? hex("#FFFFFF24") : hex("#0000001F"),
          fieldFill: dark ? hex("#FFFFFF12") : hex("#0000000A"),
          text: system(.labelColor, dark), title: system(.labelColor, dark),
          secondary: system(.secondaryLabelColor, dark), tertiary: system(.tertiaryLabelColor, dark),
          placeholder: system(.placeholderTextColor, dark), separator: system(.separatorColor, dark),
          accent: dark ? hex("#0059D1") : hex("#0064E1"),
          onAccent: .white, onAccentSecondary: hex("#FFFFFFBF"),
          caret: dark ? hex("#0A84FF") : hex("#007AFF"),
          backdropTop: dark ? hex("#1B2440") : hex("#C9D9EE"),
          backdropBottom: dark ? hex("#3A2440") : hex("#EED9CF"),
          headerFont: sysFont, fieldFont: { NSFont.systemFont(ofSize: $0) })
}

let claudeDark = Theme(
    name: "Claude Dark", slug: "claude-dark", dark: true, glass: false, radius: 16,
    panelFill: hex("#262624"), panelBorder: hex("#FAF9F514"), fieldFill: hex("#30302E"),
    text: hex("#FAF9F5"), title: hex("#F0EEE6"), secondary: hex("#B0AEA5"), tertiary: hex("#B0AEA580"),
    placeholder: hex("#B0AEA5"), separator: hex("#FAF9F514"),
    accent: hex("#D97757"), onAccent: hex("#141413"), onAccentSecondary: hex("#141413B3"),
    caret: hex("#D97757"), backdropTop: hex("#2B2A27"), backdropBottom: hex("#3D3A33"),
    headerFont: sysFont, fieldFont: { NSFont.systemFont(ofSize: $0) })

let georgia: (CGFloat) -> NSFont = { NSFont(name: "Georgia", size: $0) ?? .systemFont(ofSize: $0) }
let claudeLight = Theme(
    name: "Claude Light", slug: "claude-light", dark: false, glass: false, radius: 16,
    panelFill: hex("#FAF9F5"), panelBorder: hex("#14141314"), fieldFill: hex("#F0EEE6"),
    text: hex("#141413"), title: hex("#141413"), secondary: hex("#6B6A64"), tertiary: hex("#6B6A6499"),
    placeholder: hex("#6B6A64"), separator: hex("#14141314"),
    accent: hex("#D97757"), onAccent: hex("#141413"), onAccentSecondary: hex("#141413B3"),
    caret: hex("#A8502E"), backdropTop: hex("#E9E4D8"), backdropBottom: hex("#D8D2C4"),
    headerFont: { size, weight in
        // Georgia is Claude Light's brand face in the field (DESIGN 2.2); the header name is the field.
        _ = weight; return georgia(size)   // Georgia Regular: Bold reads as a book title
    },
    fieldFont: georgia)

// MARK: - Drawing helpers (flipped context, origin top-left, units = points)

/// Continuous ("squircle") rounded rect: each corner is a superellipse quadrant that starts
/// 1.528 r from the corner, matching the reach of CALayer's .continuous curve.
func squircle(_ r: CGRect, radius: CGFloat) -> NSBezierPath {
    let p = NSBezierPath()
    let e = min(radius * 1.528, min(r.width, r.height) / 2)
    let n: CGFloat = 4.6
    let steps = 24
    func corner(_ cx: CGFloat, _ cy: CGFloat, _ sx: CGFloat, _ sy: CGFloat, _ startAngle: CGFloat) {
        // centre (cx, cy) is the corner inset by e; sx/sy pick the quadrant.
        for i in 0...steps {
            let t = startAngle + CGFloat(i) / CGFloat(steps) * (.pi / 2)
            let c = cos(t), s = sin(t)
            let x = pow(abs(c), 2 / n) * (c < 0 ? -1 : 1)
            let y = pow(abs(s), 2 / n) * (s < 0 ? -1 : 1)
            let pt = CGPoint(x: cx + x * e * sx, y: cy + y * e * sy)
            if p.isEmpty { p.move(to: pt) } else { p.line(to: pt) }
        }
    }
    // Angles run clockwise in a y-down space.
    corner(r.maxX - e, r.minY + e, 1, 1, -.pi / 2)        // top-right: from top edge to right edge
    corner(r.maxX - e, r.maxY - e, 1, 1, 0)               // bottom-right
    corner(r.minX + e, r.maxY - e, 1, 1, .pi / 2)         // bottom-left
    corner(r.minX + e, r.minY + e, 1, 1, .pi)             // top-left
    p.close()
    return p
}

func capsule(_ r: CGRect) -> NSBezierPath {
    NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
}

func smallCaps(_ font: NSFont) -> NSFont {
    let features: [[NSFontDescriptor.FeatureKey: Int]] = [
        [.typeIdentifier: kLowerCaseType, .selectorIdentifier: kLowerCaseSmallCapsSelector],
        [.typeIdentifier: kUpperCaseType, .selectorIdentifier: kUpperCaseSmallCapsSelector],
    ]
    let d = font.fontDescriptor.addingAttributes([.featureSettings: features])
    return NSFont(descriptor: d, size: font.pointSize) ?? font
}

func attrs(_ font: NSFont, _ color: NSColor) -> [NSAttributedString.Key: Any] {
    [.font: font, .foregroundColor: color]
}

func width(_ s: String, _ font: NSFont) -> CGFloat {
    ceil((s as NSString).size(withAttributes: [.font: font]).width)
}

/// Truncate with an ellipsis at the end (or in the middle) to fit `maxWidth`.
func fit(_ s: String, _ font: NSFont, _ maxWidth: CGFloat, middle: Bool = false) -> String {
    if width(s, font) <= maxWidth { return s }
    var chars = Array(s)
    while chars.count > 1 {
        if middle { chars.remove(at: chars.count / 2) } else { chars.removeLast() }
        let candidate: String
        if middle {
            let h = chars.count / 2
            candidate = String(chars[..<h]) + "…" + String(chars[h...])
        } else {
            candidate = String(chars).trimmingCharacters(in: .whitespaces) + "…"
        }
        if width(candidate, font) <= maxWidth { return candidate }
    }
    return "…"
}

/// Draw a single line so its cap height is centred on `centreY`. Returns the drawn width.
@discardableResult
func drawLine(_ s: String, font: NSFont, color: NSColor, x: CGFloat, centreY: CGFloat,
              rightAligned: Bool = false) -> CGFloat {
    let w = width(s, font)
    let baseline = (centreY + font.capHeight / 2).rounded(.toNearestOrEven)
    let originX = rightAligned ? x - w : x
    // In a flipped context NSString.draw(at:) puts the top of the line box at y.
    (s as NSString).draw(at: CGPoint(x: originX, y: baseline - font.ascender), withAttributes: attrs(font, color))
    return w
}

func symbolImage(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular,
                 scale: NSImage.SymbolScale = .medium, color: NSColor) -> NSImage? {
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
        FileHandle.standardError.write("missing symbol \(name)\n".data(using: .utf8)!)
        return nil
    }
    let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight, scale: scale)
        .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
    return base.withSymbolConfiguration(cfg)
}

func drawCentred(_ img: NSImage, centre: CGPoint) {
    let s = img.size
    img.draw(in: CGRect(x: (centre.x - s.width / 2), y: (centre.y - s.height / 2), width: s.width, height: s.height),
             from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
}

// MARK: - Generated icons (made-up apps; no real logos)

struct AppIcon {
    let top: NSColor
    let bottom: NSColor
    let symbol: String
    let glyph: NSColor
}

/// A macOS-style app icon: the body is 80.5 % of the box (the 824/1024 grid), radius 0.2245 of the body.
func drawAppIcon(_ icon: AppIcon, in box: CGRect) {
    let body = box.width * 0.805
    let r = CGRect(x: box.midX - body / 2, y: box.midY - body / 2, width: body, height: body)
    let path = squircle(r, radius: body * 0.2245)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow()
    sh.shadowColor = NSColor.black.withAlphaComponent(0.22)
    sh.shadowBlurRadius = body * 0.04
    sh.shadowOffset = NSSize(width: 0, height: -body * 0.02)   // flipped context: negative = down
    sh.set()
    icon.top.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    NSGradient(starting: icon.top, ending: icon.bottom)!.draw(in: r, angle: 90)
    NSGraphicsContext.restoreGraphicsState()
    // hairline edge so light icons hold their shape on light panels
    NSColor.black.withAlphaComponent(0.08).setStroke()
    let edge = squircle(r.insetBy(dx: 0.25, dy: 0.25), radius: body * 0.2245)
    edge.lineWidth = 0.5
    edge.stroke()
    if let g = symbolImage(icon.symbol, size: body * 0.46, weight: .semibold, color: icon.glyph) {
        drawCentred(g, centre: CGPoint(x: r.midX, y: r.midY))
    }
}

/// An engine tile (DESIGN 4): continuous squircle in the engine colour, white SF Rounded monogram.
func drawEngineTile(_ letters: String, colour: NSColor, in r: CGRect) {
    let radius = r.width >= 32 ? 7 : 5 * r.width / 20
    colour.setFill()
    squircle(r, radius: radius).fill()
    let f = NSFont.systemFont(ofSize: r.width * 0.45, weight: .semibold)
    let rounded = f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: f.pointSize) } ?? f
    let w = width(letters, rounded)
    drawLine(letters, font: rounded, color: .white, x: r.midX - w / 2, centreY: r.midY)
}

/// Folders use the system folder icon. Documents are generated (a page with a folded corner and
/// the extension), because the system's document icons follow whichever app owns the type and can
/// carry a third-party logo.
func drawTypeIcon(_ type: UTType, in box: CGRect) {
    if type == .folder {
        let img = NSWorkspace.shared.icon(for: .folder)
        img.size = box.size
        img.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        return
    }
    let (label, colour): (String, NSColor) = {
        switch type {
        case .pdf: return ("PDF", hex("#E5483B"))
        case .commaSeparatedText: return ("CSV", hex("#2FA457"))
        case .rtf: return ("RTF", hex("#3478F6"))
        default: return ("TXT", hex("#8E8E93"))
        }
    }()
    let s = box.width / 32
    let page = CGRect(x: box.midX - 12 * s, y: box.minY + 2 * s, width: 24 * s, height: 29 * s)
    let fold = 7 * s
    let p = NSBezierPath()
    p.move(to: CGPoint(x: page.minX + 1.5 * s, y: page.minY))
    p.line(to: CGPoint(x: page.maxX - fold, y: page.minY))
    p.line(to: CGPoint(x: page.maxX, y: page.minY + fold))
    p.line(to: CGPoint(x: page.maxX, y: page.maxY - 1.5 * s))
    p.curve(to: CGPoint(x: page.maxX - 1.5 * s, y: page.maxY), controlPoint1: CGPoint(x: page.maxX, y: page.maxY),
            controlPoint2: CGPoint(x: page.maxX, y: page.maxY))
    p.line(to: CGPoint(x: page.minX + 1.5 * s, y: page.maxY))
    p.curve(to: CGPoint(x: page.minX, y: page.maxY - 1.5 * s), controlPoint1: CGPoint(x: page.minX, y: page.maxY),
            controlPoint2: CGPoint(x: page.minX, y: page.maxY))
    p.line(to: CGPoint(x: page.minX, y: page.minY + 1.5 * s))
    p.curve(to: CGPoint(x: page.minX + 1.5 * s, y: page.minY), controlPoint1: CGPoint(x: page.minX, y: page.minY),
            controlPoint2: CGPoint(x: page.minX, y: page.minY))
    p.close()
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow()
    sh.shadowColor = NSColor.black.withAlphaComponent(0.25)
    sh.shadowBlurRadius = 1.2 * s
    sh.shadowOffset = NSSize(width: 0, height: -0.5 * s)
    sh.set()
    hex("#FFFFFF").setFill()
    p.fill()
    NSGraphicsContext.restoreGraphicsState()
    hex("#00000026").setStroke()
    p.lineWidth = 0.5
    p.stroke()
    // folded corner
    let f = NSBezierPath()
    f.move(to: CGPoint(x: page.maxX - fold, y: page.minY))
    f.line(to: CGPoint(x: page.maxX - fold, y: page.minY + fold - 1 * s))
    f.curve(to: CGPoint(x: page.maxX - fold + 1 * s, y: page.minY + fold), controlPoint1: CGPoint(x: page.maxX - fold, y: page.minY + fold),
            controlPoint2: CGPoint(x: page.maxX - fold, y: page.minY + fold))
    f.line(to: CGPoint(x: page.maxX, y: page.minY + fold))
    f.close()
    hex("#E4E4E8").setFill()
    f.fill()
    hex("#00000026").setStroke()
    f.lineWidth = 0.5
    f.stroke()
    // text lines
    hex("#C7C7CC").setFill()
    for i in 0..<3 {
        let w = (i == 2 ? 9 : 14) * s
        CGRect(x: page.minX + 5 * s, y: page.minY + (9 + CGFloat(i) * 3) * s, width: w, height: 1 * s).fill()
    }
    // extension
    let lf = NSFont.systemFont(ofSize: 6.5 * s, weight: .bold)
    let lw = width(label, lf)
    drawLine(label, font: lf, color: colour, x: page.midX - lw / 2, centreY: page.maxY - 6.5 * s)
}

// MARK: - Model

enum Icon {
    case app(AppIcon)
    case type(UTType)
    case symbol(String)
    case engine(String, NSColor)
    case image(NSImage)
    case mark(Assistant)
    case none
}

struct Row {
    var icon: Icon
    var title: String
    var secondary: String? = nil
    var browsable = false
}

enum Header {
    /// LaunchBar style: big icon + name, typed text right-aligned in small caps.
    case item(icon: Icon, name: String, placeholder: Bool, typed: String)
    /// Text modes: a visible field. Optional engine token at its left.
    case field(text: String, token: (String, String, NSColor)?, glyph: String?)
}

struct Panel {
    var header: Header
    var rows: [Row] = []
    var selected: Int = 0
}

// MARK: - Panel renderer

func drawIcon(_ icon: Icon, box: CGRect, selected: Bool, theme: Theme) {
    switch icon {
    case .app(let a): drawAppIcon(a, in: box)
    case .mark(let a):
        let body = box.width >= 40 ? box.width * 0.805 : box.width * 0.875
        drawMark(a, in: CGRect(x: box.midX - body / 2, y: box.midY - body / 2, width: body, height: body))
    case .type(let t): drawTypeIcon(t, in: box)
    case .image(let img):
        img.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    case .engine(let l, let c):
        let body = box.width * 0.875   // 28 pt tile in a 32 box keeps optical size near app icons
        drawEngineTile(l, colour: c, in: CGRect(x: box.midX - body / 2, y: box.midY - body / 2, width: body, height: body))
    case .symbol(let name):
        let size = box.width >= 40 ? 22 : M.symbolInRow
        let colour = selected ? theme.onAccent : theme.secondary
        if let img = symbolImage(name, size: size, color: colour) {
            drawCentred(img, centre: CGPoint(x: box.midX, y: box.midY))
        }
    case .none: break
    }
}

func panelHeight(_ p: Panel) -> CGFloat {
    let headerBlock: CGFloat = M.inset + M.headerHeight
    if p.rows.isEmpty { return headerBlock + M.inset }
    return headerBlock + M.headerToList + CGFloat(p.rows.count) * M.rowHeight + M.inset
}

func drawPanel(_ p: Panel, theme t: Theme, origin: CGPoint) {
    let W = M.panelWidth
    let H = panelHeight(p)
    let frame = CGRect(x: origin.x, y: origin.y, width: W, height: H)
    let shape = squircle(frame, radius: t.radius)

    // Mockup-only stand-in for the system window shadow.
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow()
    sh.shadowColor = NSColor.black.withAlphaComponent(t.dark ? 0.55 : 0.22)
    sh.shadowBlurRadius = 28
    sh.shadowOffset = NSSize(width: 0, height: -10)
    sh.set()
    (t.glass ? t.panelFill.withAlphaComponent(1) : t.panelFill).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    if t.glass {
        // Glass stand-in: repaint the backdrop under the panel, then the translucent fill and a
        // light inner rim, so the wallpaper shows through as it does under the real material.
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSGradient(starting: t.backdropTop, ending: t.backdropBottom)!.draw(in: frame.insetBy(dx: -M.backdropMargin, dy: -M.backdropMargin), angle: -90)
        t.panelFill.setFill()
        frame.fill()
        NSGraphicsContext.restoreGraphicsState()
        let rim = squircle(frame.insetBy(dx: 1, dy: 1), radius: t.radius - 1)
        rim.lineWidth = 1
        NSColor.white.withAlphaComponent(t.dark ? 0.06 : 0.55).setStroke()
        rim.stroke()
    }
    let border = squircle(frame.insetBy(dx: 0.25, dy: 0.25), radius: t.radius)
    border.lineWidth = 0.5
    t.panelBorder.setStroke()
    border.stroke()

    let x0 = origin.x, y0 = origin.y
    let headerRect = CGRect(x: x0 + M.inset, y: y0 + M.inset, width: W - 2 * M.inset, height: M.headerHeight)

    // Header
    switch p.header {
    case .item(let icon, let name, let placeholder, let typed):
        let iconBox = CGRect(x: x0 + M.iconCentreX - M.headerIcon / 2, y: headerRect.midY - M.headerIcon / 2,
                             width: M.headerIcon, height: M.headerIcon)
        drawIcon(icon, box: iconBox, selected: false, theme: t)
        let typedFont = smallCaps(NSFont.systemFont(ofSize: M.typedSize, weight: .medium))
        var typedW: CGFloat = 0
        if !typed.isEmpty {
            typedW = drawLine(typed.lowercased(), font: typedFont, color: t.secondary,
                              x: x0 + W - M.typedTrailing, centreY: headerRect.midY, rightAligned: true)
        }
        let nameFont = t.headerFont(M.headerNameSize, placeholder ? .regular : .semibold)
        let maxW = W - M.headerNameX - M.typedTrailing - (typedW > 0 ? typedW + 16 : 0)
        drawLine(fit(name, nameFont, maxW), font: nameFont, color: placeholder ? t.placeholder : t.text,
                 x: x0 + M.headerNameX, centreY: headerRect.midY)

    case .field(let text, let token, let glyph):
        let box = headerRect
        let boxPath = squircle(box, radius: t.innerRadius)
        t.fieldFill.setFill()
        boxPath.fill()
        var textX = x0 + M.fieldTextX
        if let (name, letters, colour) = token {
            let nameFont = NSFont.systemFont(ofSize: 13, weight: .medium)
            let chev = "›"
            let nameW = width(name, nameFont)
            let chevW = width(chev, nameFont)
            let tokW = 4 + M.tokenTile + 6 + nameW + 4 + chevW + 10
            let tok = CGRect(x: x0 + M.tokenX, y: box.midY - M.tokenHeight / 2, width: tokW, height: M.tokenHeight)
            colour.withAlphaComponent(t.dark ? 0.28 : 0.16).setFill()
            capsule(tok).fill()
            drawEngineTile(letters, colour: colour,
                           in: CGRect(x: tok.minX + 4, y: tok.midY - M.tokenTile / 2, width: M.tokenTile, height: M.tokenTile))
            let nx = tok.minX + 4 + M.tokenTile + 6
            drawLine(name, font: nameFont, color: t.text, x: nx, centreY: tok.midY)
            drawLine(chev, font: nameFont, color: t.secondary, x: nx + nameW + 4, centreY: tok.midY)
            textX = tok.maxX + 8
            // Engine-coloured inside stroke on the field box.
            let stroke = squircle(box.insetBy(dx: 0.75, dy: 0.75), radius: t.innerRadius - 0.75)
            stroke.lineWidth = 1.5
            colour.withAlphaComponent(0.6).setStroke()
            stroke.stroke()
        } else if let g = glyph, let img = symbolImage(g, size: M.fieldGlyph, color: t.secondary) {
            drawCentred(img, centre: CGPoint(x: x0 + M.iconCentreX, y: box.midY))
        }
        let f = t.fieldFont(M.fieldTextSize)
        let w = drawLine(text, font: f, color: t.text, x: textX, centreY: box.midY)
        let caretColour = token?.2 ?? t.caret
        caretColour.setFill()
        CGRect(x: textX + w + 1, y: box.midY - M.caretHeight / 2, width: M.caretWidth, height: M.caretHeight).fill()
    }

    guard !p.rows.isEmpty else { return }

    // Hairline between header and list, centred in the gap, inset 8 from the panel edge each side.
    let hairY = headerRect.maxY + M.headerToList / 2
    t.separator.setFill()
    CGRect(x: x0 + M.inset, y: hairY - 0.25, width: W - 2 * M.inset, height: 0.5).fill()

    // Rows
    let listTop = headerRect.maxY + M.headerToList
    let titleFont = NSFont.systemFont(ofSize: M.titleSize)
    let secFont = NSFont.systemFont(ofSize: M.secondarySize)
    for (i, row) in p.rows.enumerated() {
        let rr = CGRect(x: x0 + M.inset, y: listTop + CGFloat(i) * M.rowHeight, width: W - 2 * M.inset, height: M.rowHeight)
        let sel = i == p.selected
        if sel {
            t.accent.setFill()
            squircle(rr, radius: t.innerRadius).fill()
        }
        // Separator under this row, unless it touches the selection or is the last row.
        if i < p.rows.count - 1 && !sel && i + 1 != p.selected {
            t.separator.setFill()
            CGRect(x: x0 + M.separatorInsetLeft, y: rr.maxY - 0.25,
                   width: W - M.separatorInsetLeft - M.separatorInsetRight, height: 0.5).fill()
        }
        let iconBox = CGRect(x: x0 + M.rowIconX, y: rr.midY - M.rowIcon / 2, width: M.rowIcon, height: M.rowIcon)
        drawIcon(row.icon, box: iconBox, selected: sel, theme: t)

        var right = rr.maxX - M.rowTrailing
        if row.browsable, let chev = symbolImage("chevron.right", size: M.chevronSize, weight: .semibold,
                                                 color: sel ? t.onAccent : t.secondary) {
            drawCentred(chev, centre: CGPoint(x: right - chev.size.width / 2, y: rr.midY))
            right -= chev.size.width + M.chevronGap
        }
        let titleW = width(row.title, titleFont)
        var titleMax = right - (x0 + M.titleX)
        if let s = row.secondary {
            // Secondary text trails, right-aligned; it gives way to the title, truncating in the middle.
            let room = max(80, right - (x0 + M.titleX) - titleW - 24)
            let shown = fit(s, secFont, room, middle: true)
            let sw = drawLine(shown, font: secFont, color: sel ? t.onAccentSecondary : t.secondary,
                              x: right, centreY: rr.midY, rightAligned: true)
            titleMax = right - sw - 24 - (x0 + M.titleX)
        }
        drawLine(fit(row.title, titleFont, titleMax), font: titleFont, color: sel ? t.onAccent : t.title,
                 x: x0 + M.titleX, centreY: rr.midY)
    }
}

// MARK: - Bitmap plumbing

func render(size: CGSize, _ body: () -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * M.scale),
                               pixelsHigh: Int(size.height * M.scale), bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    let base = NSGraphicsContext(bitmapImageRep: rep)!
    let cg = base.cgContext
    // The bitmap context already maps points to pixels (rep.size is in points); only flip it.
    cg.translateBy(x: 0, y: size.height)
    cg.scaleBy(x: 1, y: -1)
    let ctx = NSGraphicsContext(cgContext: cg, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high
    body()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func save(_ rep: NSBitmapImageRep, _ path: String) {
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: path))
}

func drawBackdrop(_ r: CGRect, theme t: Theme) {
    NSGradient(starting: t.backdropTop, ending: t.backdropBottom)!.draw(in: r, angle: -90)
}

/// One state: the panel on a wallpaper stand-in.
func renderState(_ p: Panel, theme t: Theme) -> NSBitmapImageRep {
    let size = CGSize(width: M.panelWidth + 2 * M.backdropMargin, height: panelHeight(p) + 2 * M.backdropMargin)
    return render(size: size) {
        NSAppearance(named: t.dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            drawBackdrop(CGRect(origin: .zero, size: size), theme: t)
            drawPanel(p, theme: t, origin: CGPoint(x: M.backdropMargin, y: M.backdropMargin))
        }
    }
}

// MARK: - Ask mode (SPEC 15, DESIGN 5)

enum A {
    static let lineHeight: CGFloat = 22          // DESIGN 5
    static let textSize: CGFloat = 17            // DESIGN 5 (.title2)
    static let maxLines = 4
    static let firstLineCentre: CGFloat = 28     // from the field box top: same centre as the 56 pt one-line field
    static let mark: CGFloat = 24                // DESIGN 5
    static let caretHeight: CGFloat = 20         // sized for 17 pt text
    static let stroke: CGFloat = 1.5
    static let glowBlur: CGFloat = 8
    static let chipHeight: CGFloat = 24
    static let chipGapAbove: CGFloat = 8
    static let hintBand: CGFloat = 24
    static let hintGapAbove: CGFloat = 4
    static let hintSize: CGFloat = 12
    static var textWidth: CGFloat { M.panelWidth - M.inset - 12 - M.fieldTextX }   // 604
}

struct Assistant {
    let name: String
    let letter: String
    let accent: NSColor
    let top: NSColor
    let bottom: NSColor
}

let claudeAssistant = Assistant(name: "Claude", letter: "C", accent: hex("#D97757"),
                                top: hex("#E58E70"), bottom: hex("#C9603F"))
let geminiAssistant = Assistant(name: "Gemini", letter: "G", accent: hex("#6F6AF8"),
                                top: hex("#8A86FF"), bottom: hex("#5650E6"))

/// Neutral, generic app-style mark: continuous squircle in the assistant's accent, white SF Rounded
/// monogram. Deliberately not either company's logo (no starburst, no four-point sparkle).
func drawMark(_ a: Assistant, in r: CGRect) {
    let path = squircle(r, radius: r.width * 0.2245)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow()
    sh.shadowColor = NSColor.black.withAlphaComponent(0.2)
    sh.shadowBlurRadius = r.width * 0.05
    sh.shadowOffset = NSSize(width: 0, height: -r.width * 0.02)
    sh.set()
    a.bottom.setFill(); path.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    NSGradient(starting: a.top, ending: a.bottom)!.draw(in: r, angle: 90)
    NSGraphicsContext.restoreGraphicsState()
    NSColor.black.withAlphaComponent(0.1).setStroke()
    let edge = squircle(r.insetBy(dx: 0.25, dy: 0.25), radius: r.width * 0.2245)
    edge.lineWidth = 0.5; edge.stroke()
    let f = NSFont.systemFont(ofSize: r.width * 0.5, weight: .semibold)
    let rounded = f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: f.pointSize) } ?? f
    let w = width(a.letter, rounded)
    drawLine(a.letter, font: rounded, color: .white, x: r.midX - w / 2, centreY: r.midY)
}

struct AskPanel {
    var assistant: Assistant
    var text: String
    var placeholder: String = ""
    var selection: NSRange? = nil
    var chips: [String] = []
    var hint: String
    var rows: [Row] = []
    var selected: Int = -1
}

/// Break the prompt into lines with NSLayoutManager (the same wrapping the real NSTextView does).
func wrapLines(_ text: String, font: NSFont) -> [NSRange] {
    let storage = NSTextStorage(string: text, attributes: [.font: font])
    let lm = NSLayoutManager()
    let tc = NSTextContainer(size: CGSize(width: A.textWidth, height: 10_000))
    tc.lineFragmentPadding = 0
    lm.addTextContainer(tc)
    storage.addLayoutManager(lm)
    lm.ensureLayout(for: tc)
    var out: [NSRange] = []
    lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(for: tc)) { _, _, _, glyphs, _ in
        out.append(lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
    }
    return out.isEmpty ? [NSRange(location: 0, length: 0)] : out
}

func askFieldHeight(_ p: AskPanel) -> CGFloat {
    let n = min(A.maxLines, wrapLines(p.text, font: NSFont.systemFont(ofSize: A.textSize)).count)
    return M.headerHeight + CGFloat(n - 1) * A.lineHeight
}

func askHeight(_ p: AskPanel) -> CGFloat {
    var y = M.inset + askFieldHeight(p)
    if !p.chips.isEmpty { y += A.chipGapAbove + A.chipHeight }
    y += A.hintGapAbove + A.hintBand
    if !p.rows.isEmpty { y += M.headerToList + CGFloat(p.rows.count) * M.rowHeight }
    return y + M.inset
}

func chipFill(_ t: Theme) -> NSColor {
    t.glass ? system(.quaternaryLabelColor, t.dark) : hex("#FAF9F51A")
}

func drawChip(_ name: String, x: CGFloat, y: CGFloat, theme t: Theme) -> CGFloat {
    let font = NSFont.systemFont(ofSize: 12)
    let nameW = width(name, font)
    let xmark = symbolImage("xmark", size: 8, weight: .bold, color: t.secondary)
    let xW = xmark?.size.width ?? 8
    let w = 6 + 16 + 5 + nameW + 8 + xW + 8
    let r = CGRect(x: x, y: y, width: w, height: A.chipHeight)
    chipFill(t).setFill()
    capsule(r).fill()
    // 16 pt document glyph: at this size the generated page icon turns to mush, so a symbol in the type colour.
    if let doc = symbolImage("doc.text.fill", size: 12, color: hex("#E5483B")) {
        drawCentred(doc, centre: CGPoint(x: r.minX + 6 + 8, y: r.midY))
    }
    drawLine(name, font: font, color: t.text, x: r.minX + 6 + 16 + 5, centreY: r.midY)
    if let xm = xmark { drawCentred(xm, centre: CGPoint(x: r.maxX - 8 - xW / 2, y: r.midY)) }
    return w
}

func drawRows(_ rows: [Row], selected: Int, top listTop: CGFloat, x0: CGFloat, theme t: Theme) {
    let W = M.panelWidth
    let titleFont = NSFont.systemFont(ofSize: M.titleSize)
    let secFont = NSFont.systemFont(ofSize: M.secondarySize)
    for (i, row) in rows.enumerated() {
        let rr = CGRect(x: x0 + M.inset, y: listTop + CGFloat(i) * M.rowHeight, width: W - 2 * M.inset, height: M.rowHeight)
        let sel = i == selected
        if sel { t.accent.setFill(); squircle(rr, radius: t.innerRadius).fill() }
        if i < rows.count - 1 && !sel && i + 1 != selected {
            t.separator.setFill()
            CGRect(x: x0 + M.separatorInsetLeft, y: rr.maxY - 0.25,
                   width: W - M.separatorInsetLeft - M.separatorInsetRight, height: 0.5).fill()
        }
        let iconBox = CGRect(x: x0 + M.rowIconX, y: rr.midY - M.rowIcon / 2, width: M.rowIcon, height: M.rowIcon)
        drawIcon(row.icon, box: iconBox, selected: sel, theme: t)
        let right = rr.maxX - M.rowTrailing
        var titleMax = right - (x0 + M.titleX)
        if let s = row.secondary {
            let sw = drawLine(fit(s, secFont, 200, middle: true), font: secFont,
                              color: sel ? t.onAccentSecondary : t.secondary, x: right, centreY: rr.midY, rightAligned: true)
            titleMax -= sw + 24
        }
        drawLine(fit(row.title, titleFont, titleMax), font: titleFont, color: sel ? t.onAccent : t.title,
                 x: x0 + M.titleX, centreY: rr.midY)
    }
}

func drawAskPanel(_ p: AskPanel, theme t: Theme, origin: CGPoint) {
    let W = M.panelWidth
    let H = askHeight(p)
    let frame = CGRect(x: origin.x, y: origin.y, width: W, height: H)
    let shape = squircle(frame, radius: t.radius)
    let acc = p.assistant.accent

    // Panel body: identical to the copied item/field renderer (stand-in shadow, glass, border).
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow()
    sh.shadowColor = NSColor.black.withAlphaComponent(t.dark ? 0.55 : 0.22)
    sh.shadowBlurRadius = 28
    sh.shadowOffset = NSSize(width: 0, height: -10)
    sh.set()
    (t.glass ? t.panelFill.withAlphaComponent(1) : t.panelFill).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    if t.glass {
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSGradient(starting: t.backdropTop, ending: t.backdropBottom)!.draw(in: frame.insetBy(dx: -M.backdropMargin, dy: -M.backdropMargin), angle: -90)
        t.panelFill.setFill(); frame.fill()
        NSGraphicsContext.restoreGraphicsState()
        let rim = squircle(frame.insetBy(dx: 1, dy: 1), radius: t.radius - 1)
        rim.lineWidth = 1
        NSColor.white.withAlphaComponent(t.dark ? 0.06 : 0.55).setStroke()
        rim.stroke()
    }
    let border = squircle(frame.insetBy(dx: 0.25, dy: 0.25), radius: t.radius)
    border.lineWidth = 0.5
    t.panelBorder.setStroke(); border.stroke()

    let x0 = origin.x, y0 = origin.y
    let fh = askFieldHeight(p)
    let box = CGRect(x: x0 + M.inset, y: y0 + M.inset, width: W - 2 * M.inset, height: fh)
    let boxPath = squircle(box, radius: t.innerRadius)

    // Outer glow, clipped to outside the box so it never muddies the field.
    NSGraphicsContext.saveGraphicsState()
    let outside = NSBezierPath(rect: frame.insetBy(dx: -40, dy: -40))
    outside.append(boxPath); outside.windingRule = .evenOdd
    outside.addClip()
    let glow = NSShadow()
    glow.shadowColor = acc.withAlphaComponent(t.dark ? 0.6 : 0.55)
    glow.shadowBlurRadius = A.glowBlur
    glow.shadowOffset = .zero
    glow.set()
    acc.setFill(); boxPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    t.fieldFill.setFill()
    if t.glass {
        // The glow fill above leaks under a translucent field; repaint the panel first.
        NSGraphicsContext.saveGraphicsState(); boxPath.addClip()
        NSGradient(starting: t.backdropTop, ending: t.backdropBottom)!.draw(in: frame.insetBy(dx: -M.backdropMargin, dy: -M.backdropMargin), angle: -90)
        t.panelFill.setFill(); frame.fill()
        NSGraphicsContext.restoreGraphicsState()
        t.fieldFill.setFill()
    }
    boxPath.fill()
    let stroke = squircle(box.insetBy(dx: A.stroke / 2, dy: A.stroke / 2), radius: t.innerRadius - A.stroke / 2)
    stroke.lineWidth = A.stroke
    acc.withAlphaComponent(t.dark ? 0.85 : 0.75).setStroke(); stroke.stroke()

    // Mark, pinned to the first line.
    let firstY = box.minY + A.firstLineCentre
    drawMark(p.assistant, in: CGRect(x: x0 + M.iconCentreX - A.mark / 2, y: firstY - A.mark / 2, width: A.mark, height: A.mark))

    // Prompt text.
    let font = NSFont.systemFont(ofSize: A.textSize)
    let textX = x0 + M.fieldTextX
    let ns = p.text as NSString
    var caret = CGPoint(x: textX - 2, y: firstY)   // empty field: caret just before the placeholder
    if p.text.isEmpty {
        drawLine(p.placeholder, font: font, color: t.placeholder, x: textX, centreY: firstY)
    } else {
        let lines = Array(wrapLines(p.text, font: font).prefix(A.maxLines))
        for (i, lr) in lines.enumerated() {
            let cy = firstY + CGFloat(i) * A.lineHeight
            if let sel = p.selection, let inter = sel.intersection(lr), inter.length > 0 {
                let pre = ns.substring(with: NSRange(location: lr.location, length: inter.location - lr.location))
                let sx = textX + width(pre, font)
                let sw = width(ns.substring(with: inter), font)
                acc.withAlphaComponent(t.dark ? 0.45 : 0.28).setFill()
                CGRect(x: sx, y: cy - A.lineHeight / 2, width: sw, height: A.lineHeight).fill()
            }
            let lineText = ns.substring(with: lr).trimmingCharacters(in: .newlines)
            let w = drawLine(lineText, font: font, color: t.text, x: textX, centreY: cy)
            caret = CGPoint(x: textX + w + 1, y: cy)
        }
    }
    if p.selection == nil {
        acc.setFill()
        CGRect(x: caret.x, y: caret.y - A.caretHeight / 2, width: M.caretWidth, height: A.caretHeight).fill()
    }

    // Strip under the field: chips, then the hint.
    var y = box.maxY
    if !p.chips.isEmpty {
        y += A.chipGapAbove
        var cx = textX
        for c in p.chips { cx += drawChip(c, x: cx, y: y, theme: t) + 6 }
        y += A.chipHeight
    }
    y += A.hintGapAbove
    let hintFont = NSFont.systemFont(ofSize: A.hintSize)
    drawLine(fit(p.hint, hintFont, W - M.fieldTextX - 20), font: hintFont, color: t.secondary, x: textX, centreY: y + A.hintBand / 2)
    y += A.hintBand

    guard !p.rows.isEmpty else { return }
    t.separator.setFill()
    CGRect(x: x0 + M.inset, y: y + M.headerToList / 2 - 0.25, width: W - 2 * M.inset, height: 0.5).fill()
    drawRows(p.rows, selected: p.selected, top: y + M.headerToList, x0: x0, theme: t)
}

func renderAsk(_ p: AskPanel, theme t: Theme) -> NSBitmapImageRep {
    let size = CGSize(width: M.panelWidth + 2 * M.backdropMargin, height: askHeight(p) + 2 * M.backdropMargin)
    return render(size: size) {
        NSAppearance(named: t.dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            drawBackdrop(CGRect(origin: .zero, size: size), theme: t)
            drawAskPanel(p, theme: t, origin: CGPoint(x: M.backdropMargin, y: M.backdropMargin))
        }
    }
}

/// Two end states side by side, with the switch key between them.
func renderPair(_ a: AskPanel, _ b: AskPanel, theme t: Theme, label: String) -> NSBitmapImageRep {
    let gap: CGFloat = 64
    let h = max(askHeight(a), askHeight(b))
    let size = CGSize(width: 2 * M.panelWidth + gap + 2 * M.backdropMargin, height: h + 2 * M.backdropMargin)
    return render(size: size) {
        NSAppearance(named: t.dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            drawBackdrop(CGRect(origin: .zero, size: size), theme: t)
            drawAskPanel(a, theme: t, origin: CGPoint(x: M.backdropMargin, y: M.backdropMargin))
            drawAskPanel(b, theme: t, origin: CGPoint(x: M.backdropMargin + M.panelWidth + gap, y: M.backdropMargin))
            let cx = M.backdropMargin + M.panelWidth + gap / 2
            let ink = t.dark ? hex("#FFFFFFCC") : hex("#000000B3")
            if let arrows = symbolImage("arrow.left.arrow.right", size: 15, weight: .medium, color: ink) {
                drawCentred(arrows, centre: CGPoint(x: cx, y: M.backdropMargin + 28 - 8))
            }
            let f = NSFont.systemFont(ofSize: 11, weight: .medium)
            drawLine(label, font: f, color: ink, x: cx - width(label, f) / 2, centreY: M.backdropMargin + 28 + 10)
        }
    }
}

// MARK: - Content

let longPrompt = "why is the sky blue? Explain Rayleigh scattering the way you would to a curious twelve-year-old, then tell me why sunsets turn red and orange, and why the sky on Mars looks butterscotch by day but blue at sunset. Keep it under two hundred words and end with one experiment I can try at home."
let shortPrompt = "why is the sky blue?"

func hintFor(_ a: Assistant) -> String {
    a.name == "Claude"
        ? "Return opens Claude with this filled in · ⌥Return switches to Gemini"
        : "Return opens a new Gemini chat with this on the clipboard · ⌥Return switches to Claude"
}

enum Item {
    case item(Panel)
    case ask(AskPanel)
    case pair(AskPanel, AskPanel, String)
}

func askStates() -> [(String, String, Item)] {
    let rayleigh = (longPrompt as NSString).range(of: "Rayleigh scattering")
    return [
        ("1-entering", "Typed text: “Ask Claude” / “Ask Gemini” rows. ⌘Return or Tab enters ask mode", .item(Panel(
            header: .item(icon: .mark(claudeAssistant), name: "Ask Claude", placeholder: false, typed: shortPrompt),
            rows: [
                Row(icon: .mark(claudeAssistant), title: "Ask Claude", secondary: "⌘↩", browsable: true),
                Row(icon: .mark(geminiAssistant), title: "Ask Gemini", browsable: true),
                Row(icon: .symbol("magnifyingglass"), title: "Search the Web for “why is the sky blue?”"),
            ],
            selected: 0))),
        ("2-ask-claude", "Ask mode, Claude: field grown to 4 lines, clay caret and border glow",
         .ask(AskPanel(assistant: claudeAssistant, text: longPrompt, hint: hintFor(claudeAssistant)))),
        ("3-ask-gemini", "Ask mode, Gemini: blue-violet accent, text selection",
         .ask(AskPanel(assistant: geminiAssistant, text: longPrompt, selection: rayleigh, hint: hintFor(geminiAssistant)))),
        ("4-attachment", "A file attached as a chip under the field",
         .ask(AskPanel(assistant: claudeAssistant, text: "Summarise the findings and list the three biggest risks",
                       chips: ["Report.pdf"], hint: hintFor(claudeAssistant)))),
        ("5-recent", "Empty prompt: recent prompts as rows",
         .ask(AskPanel(assistant: claudeAssistant, text: "", placeholder: "Ask Claude",
                       hint: "Type a prompt, or pick a recent one · ⌥Return switches to Gemini",
                       rows: [
                        Row(icon: .symbol("clock.arrow.circlepath"), title: "why is the sky blue?"),
                        Row(icon: .symbol("clock.arrow.circlepath"), title: "Rewrite this paragraph so it reads more plainly"),
                        Row(icon: .symbol("clock.arrow.circlepath"), title: "What changed in Swift 6.2 concurrency?"),
                        Row(icon: .symbol("clock.arrow.circlepath"), title: "Plan a three-day trip to Lisbon in March"),
                       ], selected: 0))),
        ("6-switch", "Switching assistant (⌥Return): both end states",
         .pair(AskPanel(assistant: claudeAssistant, text: shortPrompt, hint: hintFor(claudeAssistant)),
               AskPanel(assistant: geminiAssistant, text: shortPrompt, hint: hintFor(geminiAssistant)), "⌥Return")),
    ]
}

// MARK: - Contact sheet (masonry; items wider than a column go full width at the bottom)

func contactSheet(_ items: [(String, NSBitmapImageRep)], theme t: Theme) -> NSBitmapImageRep {
    let cols = 2
    let gutter: CGFloat = 24, top: CGFloat = 64, captionH: CGFloat = 28
    let cellW = M.panelWidth + 2 * M.backdropMargin
    let W = CGFloat(cols) * cellW + CGFloat(cols + 1) * gutter
    var colY = [CGFloat](repeating: top, count: cols)
    var placed: [(Int, CGPoint)] = []
    var wide: [Int] = []
    for (i, item) in items.enumerated() {
        if item.1.size.width > cellW { wide.append(i); continue }
        let c = colY[0] <= colY[1] ? 0 : 1
        placed.append((i, CGPoint(x: gutter + CGFloat(c) * (cellW + gutter), y: colY[c])))
        colY[c] += captionH + item.1.size.height + gutter
    }
    var y = colY.max()!
    for i in wide {
        placed.append((i, CGPoint(x: (W - items[i].1.size.width) / 2, y: y)))
        y += captionH + items[i].1.size.height + gutter
    }
    let H = y
    let bg = t.dark ? hex("#141414") : hex("#F2F2F2")
    let ink = t.dark ? hex("#FFFFFFD9") : hex("#000000D9")
    let ink2 = t.dark ? hex("#FFFFFF80") : hex("#00000080")
    return render(size: CGSize(width: W, height: H)) {
        bg.setFill(); CGRect(x: 0, y: 0, width: W, height: H).fill()
        drawLine("Monocle — SPEC 15 ask mode — \(t.name)", font: .systemFont(ofSize: 20, weight: .semibold),
                 color: ink, x: gutter, centreY: 32)
        drawLine("Off-screen mockup at 2x. Wallpaper, glass and shadow are stand-ins. Assistant marks are generic.",
                 font: .systemFont(ofSize: 13), color: ink2, x: W - gutter, centreY: 32, rightAligned: true)
        for (i, o) in placed {
            drawLine(items[i].0, font: .systemFont(ofSize: 13, weight: .medium), color: ink2, x: o.x, centreY: o.y + 12)
            let rep = items[i].1
            rep.draw(in: CGRect(x: o.x, y: o.y + captionH, width: rep.size.width, height: rep.size.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

// MARK: - Main

let args = CommandLine.arguments
let outDir = args.count > 1 ? args[1] : FileManager.default.currentDirectoryPath + "/out"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

for (slug, _, item) in askStates() {
    if case .ask(let p) = item {
        let n = wrapLines(p.text, font: NSFont.systemFont(ofSize: A.textSize)).count
        print("\(slug): \(n) line(s), field \(askFieldHeight(p)) pt, panel \(askHeight(p)) pt")
    }
}

let themes = [systemTheme(dark: false), systemTheme(dark: true), claudeDark]
for t in themes {
    var sheetItems: [(String, NSBitmapImageRep)] = []
    for (slug, caption, item) in askStates() {
        let rep: NSBitmapImageRep
        switch item {
        case .item(let p): rep = renderState(p, theme: t)
        case .ask(let p): rep = renderAsk(p, theme: t)
        case .pair(let a, let b, let l): rep = renderPair(a, b, theme: t, label: l)
        }
        save(rep, "\(outDir)/\(t.slug)-\(slug).png")
        sheetItems.append(("\(slug.prefix(1)). \(caption)", rep))
    }
    save(contactSheet(sheetItems, theme: t), "\(outDir)/sheet-\(t.slug).png")
    print("wrote \(outDir)/sheet-\(t.slug).png")
}
