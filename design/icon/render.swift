// Monocle icon renderer.
//
//   swift design/icon/render.swift            (from anywhere; paths resolve from this file)
//
// Everything is drawn off-screen with CoreGraphics. No NSApplication, no windows.
// Each concept is described once as a list of primitives (circles, paths, gradients);
// the same description is emitted as SVG text and drawn with CoreGraphics, so the
// SVG layers and the PNG renders cannot drift apart.
//
// Writes only under design/icon/, except the .icns round-trip check, which unpacks into a
// temporary folder and deletes it.

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Paths

let scriptURL = URL(fileURLWithPath: #filePath)
let root = scriptURL.deletingLastPathComponent()
func out(_ rel: String) -> URL {
    let u = root.appendingPathComponent(rel)
    try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    return u
}

// MARK: - Scene model (SVG coordinate space: 1024 x 1024, y down)

struct RGBA { var r, g, b, a: Double
    init(_ hex: UInt32, _ a: Double = 1) {
        r = Double((hex >> 16) & 0xff) / 255; g = Double((hex >> 8) & 0xff) / 255; b = Double(hex & 0xff) / 255; self.a = a
    }
    init(gray: Double, _ a: Double = 1) { r = gray; g = gray; b = gray; self.a = a }
    var svg: String { String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())) }
    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var luminanceGray: RGBA { RGBA(gray: 0.2126 * r + 0.7152 * g + 0.0722 * b, a) }
}
struct Stop { var t: Double; var c: RGBA }
indirect enum Paint {
    case solid(RGBA)
    case linear(x1: Double, y1: Double, x2: Double, y2: Double, [Stop])
    case radial(cx: Double, cy: Double, r: Double, [Stop])
    func mapColors(_ f: (RGBA) -> RGBA) -> Paint {
        switch self {
        case .solid(let c): return .solid(f(c))
        case let .linear(a, b, c, d, s): return .linear(x1: a, y1: b, x2: c, y2: d, s.map { Stop(t: $0.t, c: f($0.c)) })
        case let .radial(a, b, r, s): return .radial(cx: a, cy: b, r: r, s.map { Stop(t: $0.t, c: f($0.c)) })
        }
    }
}
enum Seg { case M(Double, Double), L(Double, Double), C(Double, Double, Double, Double, Double, Double), Z }
enum Geo {
    case circle(cx: Double, cy: Double, r: Double)
    case rect(x: Double, y: Double, w: Double, h: Double)
    case path([Seg])
}
struct Stroke { var paint: Paint; var width: Double; var roundCap = true }
struct Element { var geo: Geo; var fill: Paint? = nil; var stroke: Stroke? = nil; var opacity = 1.0 }
struct Layer { var name: String; var elements: [Element] }

/// Arc as cubic beziers. Angles in degrees, SVG convention (0 = +x, 90 = down).
func arc(cx: Double, cy: Double, r: Double, from a0: Double, to a1: Double) -> [Seg] {
    let n = max(1, Int(ceil(abs(a1 - a0) / 90)))
    let step = (a1 - a0) / Double(n) * .pi / 180
    var t = a0 * .pi / 180
    var segs: [Seg] = [.M(cx + r * cos(t), cy + r * sin(t))]
    let k = 4.0 / 3.0 * tan(step / 4)
    for _ in 0..<n {
        let t2 = t + step
        let p0 = (cx + r * cos(t), cy + r * sin(t)), p3 = (cx + r * cos(t2), cy + r * sin(t2))
        segs.append(.C(p0.0 - k * r * sin(t), p0.1 + k * r * cos(t), p3.0 + k * r * sin(t2), p3.1 - k * r * cos(t2), p3.0, p3.1))
        t = t2
    }
    return segs
}
func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

// MARK: - Appearance

enum Appearance: String, CaseIterable { case light, dark, tinted }

// MARK: - Concept A: "Chain" — an open lens ring with a hanging bead chain

/// `small` is the hand-tuned variant used for renders of 40 px and below:
/// heavier ring, no inner highlight detail beyond one stroke, chain reduced to a cord.
func conceptA(_ ap: Appearance, small: Bool) -> [Layer] {
    let cx = small ? 470.0 : 455, cy = small ? 450.0 : 430, r = small ? 262.0 : 245
    let w = small ? 128.0 : 72

    var bg: Paint, ringPaint: Paint, glass: RGBA, beadPaint: Paint, hi: RGBA
    switch ap {
    case .light, .tinted:
        bg = .linear(x1: 512, y1: 0, x2: 512, y2: 1024, [Stop(t: 0, c: RGBA(0xFFC65C)), Stop(t: 1, c: RGBA(0xEF5A35))])
        ringPaint = .linear(x1: 250, y1: 180, x2: 700, y2: 700, [Stop(t: 0, c: RGBA(0xFFFFFF)), Stop(t: 1, c: RGBA(0xFFEAD6))])
        glass = RGBA(0xFFFFFF, 0.20)
        beadPaint = .solid(RGBA(0xFFF3E6))
        hi = RGBA(0xFFFFFF, 0.9)
    case .dark:
        bg = .linear(x1: 512, y1: 0, x2: 512, y2: 1024, [Stop(t: 0, c: RGBA(0x40281A)), Stop(t: 1, c: RGBA(0x170E09))])
        ringPaint = .linear(x1: 250, y1: 180, x2: 700, y2: 700, [Stop(t: 0, c: RGBA(0xFFD27A)), Stop(t: 1, c: RGBA(0xF08A3E))])
        glass = RGBA(0xFFB25C, 0.14)
        beadPaint = .solid(RGBA(0xF5A24E))
        hi = RGBA(0xFFE7B8, 0.85)
    }
    if ap == .tinted {
        bg = .linear(x1: 512, y1: 0, x2: 512, y2: 1024, [Stop(t: 0, c: RGBA(0x3A3A3C)), Stop(t: 1, c: RGBA(0x1C1C1E))])
        ringPaint = .linear(x1: 250, y1: 180, x2: 700, y2: 700, [Stop(t: 0, c: RGBA(gray: 1)), Stop(t: 1, c: RGBA(gray: 0.82))])
        glass = RGBA(gray: 1, 0.10)
        beadPaint = .solid(RGBA(gray: 0.88))
        hi = RGBA(gray: 1, 0.85)
    }

    let background = Layer(name: "background", elements: [Element(geo: .rect(x: 0, y: 0, w: 1024, h: 1024), fill: bg)])

    // Eyelet sits just outside the rim, a little below the horizontal on the right.
    let ea = (small ? 4.0 : 28.0) * .pi / 180
    let er = r + w / 2 + (small ? 6 : 20)
    let ex = cx + er * cos(ea), ey = cy + er * sin(ea)
    var lens: [Element] = [
        Element(geo: .circle(cx: cx, cy: cy, r: r - w / 2), fill: .solid(glass)),
        Element(geo: .circle(cx: cx, cy: cy, r: r), stroke: Stroke(paint: ringPaint, width: w)),
    ]
    var chain: [Element] = []
    if small {
        // A single heavy cord falling from the rim to the bottom edge.
        // At icon sizes of 40 px and below the chain becomes an eyelet and one bead, so the
        // mark never reads as a letter (q, g, 9) or a magnifier handle.
        // They hang from the 3 o'clock point, away from the lower-right sector where a Q's tail sits.
        chain.append(Element(geo: .circle(cx: ex + 6, cy: ey, r: 50), fill: beadPaint))
        chain.append(Element(geo: .circle(cx: ex + 6, cy: ey + 150, r: 40), fill: beadPaint))
    } else {
        lens.append(Element(geo: .circle(cx: ex, cy: ey, r: 24), stroke: Stroke(paint: beadPaint, width: 16)))
        // Beads along a gentle hanging curve that leaves through the bottom edge.
        let p0 = (ex + 4, ey + 50), p1 = (ex + 78, ey + 260), p2 = (ex + 40, 1090.0)
        var t = 0.0
        while t <= 1.0 {
            let x = (1 - t) * (1 - t) * p0.0 + 2 * (1 - t) * t * p1.0 + t * t * p2.0
            let y = (1 - t) * (1 - t) * p0.1 + 2 * (1 - t) * t * p1.1 + t * t * p2.1
            chain.append(Element(geo: .circle(cx: x, cy: y, r: 15), fill: beadPaint))
            t += 1.0 / 11
        }
    }
    let foreground = Layer(name: "foreground", elements: lens + chain)
    // Highlight: a soft crescent inside the upper-left of the glass.
    let hr = r - w / 2 - (small ? 46 : 44)
    let highlight = Layer(name: "highlight", elements: [
        Element(geo: .path(arc(cx: cx, cy: cy, r: hr, from: 192, to: small ? 250 : 256)),
                stroke: Stroke(paint: .solid(hi), width: small ? 52 : 30)),
    ])
    return [background, foreground, highlight]
}

// MARK: - Concept B: "Glass" — a solid glass disc with a lit edge

func conceptB(_ ap: Appearance, small: Bool) -> [Layer] {
    let cx = small ? 470.0 : 468, cy = small ? 470.0 : 468, r = small ? 320.0 : 296

    var bg: Paint, disc: Paint, rim: RGBA, edge: RGBA, hi: RGBA, nub: RGBA
    switch ap {
    case .light, .tinted:
        bg = .linear(x1: 120, y1: 0, x2: 904, y2: 1024, [Stop(t: 0, c: RGBA(0xFFB54D)), Stop(t: 0.55, c: RGBA(0xF4613F)), Stop(t: 1, c: RGBA(0xC9304C))])
        disc = .radial(cx: 420, cy: 380, r: 440, [Stop(t: 0, c: RGBA(0xFFFBF4)), Stop(t: 1, c: RGBA(0xFFD3AE))])
        rim = RGBA(0xFFFFFF, 0.95); edge = RGBA(0xE57A4E); hi = RGBA(0xFFFFFF, 1); nub = RGBA(0xFFFFFF)
    case .dark:
        bg = .linear(x1: 120, y1: 0, x2: 904, y2: 1024, [Stop(t: 0, c: RGBA(0x45261A)), Stop(t: 1, c: RGBA(0x1D0C10))])
        disc = .radial(cx: 420, cy: 380, r: 440, [Stop(t: 0, c: RGBA(0xFFDDA6)), Stop(t: 1, c: RGBA(0xEE9450))])
        rim = RGBA(0xFFE6C2, 0.9); edge = RGBA(0xB8582C); hi = RGBA(0xFFF6E2, 0.95); nub = RGBA(0xFFD9A0)
    }
    if ap == .tinted {
        bg = .linear(x1: 120, y1: 0, x2: 904, y2: 1024, [Stop(t: 0, c: RGBA(0x3A3A3C)), Stop(t: 1, c: RGBA(0x1C1C1E))])
        disc = .radial(cx: 420, cy: 380, r: 440, [Stop(t: 0, c: RGBA(gray: 1)), Stop(t: 1, c: RGBA(gray: 0.78))])
        rim = RGBA(gray: 1, 0.95); edge = RGBA(gray: 0.62); hi = RGBA(gray: 1); nub = RGBA(gray: 0.95)
    }
    let background = Layer(name: "background", elements: [Element(geo: .rect(x: 0, y: 0, w: 1024, h: 1024), fill: bg)])
    // Lens-edge accent: a crescent on the lower right, the visible thickness of the glass.
    // Region of the disc outside a same-size circle shifted toward the upper left by `d`.
    let d = small ? 92.0 : 70, ua = 225.0, alpha = acos(d / (2 * r)) * 180 / .pi
    let ccx = cx + d * cos(ua * .pi / 180), ccy = cy + d * sin(ua * .pi / 180)
    var crescent = arc(cx: cx, cy: cy, r: r, from: ua + alpha, to: ua + 360 - alpha)
    crescent += arc(cx: ccx, cy: ccy, r: r, from: ua + 180 + alpha, to: ua + 180 - alpha).dropFirst()
    crescent.append(.Z)
    var fg: [Element] = [
        Element(geo: .circle(cx: cx, cy: cy, r: r), fill: disc),
        Element(geo: .path(crescent), fill: .solid(edge)),
        Element(geo: .circle(cx: cx, cy: cy, r: r), stroke: Stroke(paint: .solid(rim), width: small ? 34 : 20)),
    ]
    // Eyelet on the right of the rim, with a short cord that falls away out of the bottom edge.
    let ex = cx + r + (small ? 26 : 34), ey = cy + 6
    fg.append(Element(geo: .path([.M(ex + 4, ey + 26), .C(ex + 30, ey + 220, ex - 10, 900, ex - 120, 1100)]),
                      stroke: Stroke(paint: .solid(nub), width: small ? 52 : 18)))
    if !small {
        fg.append(Element(geo: .circle(cx: ex, cy: ey, r: 24), stroke: Stroke(paint: .solid(nub), width: 16)))
    }
    let foreground = Layer(name: "foreground", elements: fg)
    let highlight = Layer(name: "highlight", elements: [
        Element(geo: .path(arc(cx: cx, cy: cy, r: r - (small ? 80 : 72), from: 196, to: 252)),
                stroke: Stroke(paint: .solid(hi), width: small ? 58 : 40)),
    ])
    return [background, foreground, highlight]
}

struct Concept { var id: String; var title: String; var build: (Appearance, Bool) -> [Layer] }
let concepts = [
    Concept(id: "A-chain", title: "A · Chain", build: conceptA),
    Concept(id: "B-glass", title: "B · Glass", build: conceptB),
]
let preferred = "A-chain"

// MARK: - SVG backend

func svgDoc(_ layers: [Layer], size: Double = 1024, viewBox: Double = 1024) -> String {
    var defs: [String] = [], body: [String] = []
    var gid = 0
    func paint(_ p: Paint) -> String {
        switch p {
        case .solid(let c): return c.svg
        case let .linear(x1, y1, x2, y2, stops):
            gid += 1
            defs.append("<linearGradient id=\"g\(gid)\" gradientUnits=\"userSpaceOnUse\" x1=\"\(x1)\" y1=\"\(y1)\" x2=\"\(x2)\" y2=\"\(y2)\">" +
                stops.map { "<stop offset=\"\($0.t)\" stop-color=\"\($0.c.svg)\" stop-opacity=\"\($0.c.a)\"/>" }.joined() + "</linearGradient>")
            return "url(#g\(gid))"
        case let .radial(cx, cy, r, stops):
            gid += 1
            defs.append("<radialGradient id=\"g\(gid)\" gradientUnits=\"userSpaceOnUse\" cx=\"\(cx)\" cy=\"\(cy)\" r=\"\(r)\">" +
                stops.map { "<stop offset=\"\($0.t)\" stop-color=\"\($0.c.svg)\" stop-opacity=\"\($0.c.a)\"/>" }.joined() + "</radialGradient>")
            return "url(#g\(gid))"
        }
    }
    func attr(_ name: String, _ p: Paint) -> String {
        if case .solid(let c) = p { return "\(name)=\"\(c.svg)\"" + (c.a < 1 ? " \(name)-opacity=\"\(fmt(c.a))\"" : "") }
        return "\(name)=\"\(paint(p))\""
    }
    for layer in layers {
        body.append("<g id=\"\(layer.name)\">")
        for e in layer.elements {
            var a: [String] = []
            a.append(e.fill.map { attr("fill", $0) } ?? "fill=\"none\"")
            if let s = e.stroke {
                a.append(attr("stroke", s.paint)); a.append("stroke-width=\"\(fmt(s.width))\"")
                if s.roundCap { a.append("stroke-linecap=\"round\"") }
            }
            if e.opacity < 1 { a.append("opacity=\"\(fmt(e.opacity))\"") }
            let at = a.joined(separator: " ")
            switch e.geo {
            case let .circle(cx, cy, r): body.append("<circle cx=\"\(fmt(cx))\" cy=\"\(fmt(cy))\" r=\"\(fmt(r))\" \(at)/>")
            case let .rect(x, y, w, h): body.append("<rect x=\"\(fmt(x))\" y=\"\(fmt(y))\" width=\"\(fmt(w))\" height=\"\(fmt(h))\" \(at)/>")
            case .path(let segs): body.append("<path d=\"\(svgPath(segs))\" \(at)/>")
            }
        }
        body.append("</g>")
    }
    return """
    <?xml version="1.0" encoding="UTF-8"?>
    <svg xmlns="http://www.w3.org/2000/svg" width="\(fmt(size))" height="\(fmt(size))" viewBox="0 0 \(fmt(viewBox)) \(fmt(viewBox))">
    \(defs.isEmpty ? "" : "<defs>" + defs.joined() + "</defs>\n")\(body.joined(separator: "\n"))
    </svg>

    """
}
func fmt(_ v: Double) -> String {
    let s = String(format: "%.2f", v)
    var t = s
    while t.hasSuffix("0") { t.removeLast() }
    if t.hasSuffix(".") { t.removeLast() }
    return t
}
func svgPath(_ segs: [Seg]) -> String {
    segs.map {
        switch $0 {
        case let .M(x, y): return "M\(fmt(x)) \(fmt(y))"
        case let .L(x, y): return "L\(fmt(x)) \(fmt(y))"
        case let .C(a, b, c, d, e, f): return "C\(fmt(a)) \(fmt(b)) \(fmt(c)) \(fmt(d)) \(fmt(e)) \(fmt(f))"
        case .Z: return "Z"
        }
    }.joined(separator: " ")
}

// MARK: - CoreGraphics backend

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
func makeContext(_ px: Int) -> CGContext {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    return c
}
func cgPath(_ g: Geo) -> CGPath {
    let p = CGMutablePath()
    switch g {
    case let .circle(cx, cy, r): p.addEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
    case let .rect(x, y, w, h): p.addRect(CGRect(x: x, y: y, width: w, height: h))
    case .path(let segs):
        for s in segs {
            switch s {
            case let .M(x, y): p.move(to: CGPoint(x: x, y: y))
            case let .L(x, y): p.addLine(to: CGPoint(x: x, y: y))
            case let .C(a, b, c, d, e, f): p.addCurve(to: CGPoint(x: e, y: f), control1: CGPoint(x: a, y: b), control2: CGPoint(x: c, y: d))
            case .Z: p.closeSubpath()
            }
        }
    }
    return p
}
func fillPath(_ ctx: CGContext, _ path: CGPath, _ paint: Paint) {
    switch paint {
    case .solid(let c): ctx.addPath(path); ctx.setFillColor(c.cg); ctx.fillPath()
    case let .linear(x1, y1, x2, y2, stops):
        ctx.saveGState(); ctx.addPath(path); ctx.clip()
        let g = CGGradient(colorsSpace: srgb, colors: stops.map { $0.c.cg } as CFArray, locations: stops.map { CGFloat($0.t) })!
        ctx.drawLinearGradient(g, start: CGPoint(x: x1, y: y1), end: CGPoint(x: x2, y: y2), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    case let .radial(cx, cy, r, stops):
        ctx.saveGState(); ctx.addPath(path); ctx.clip()
        let g = CGGradient(colorsSpace: srgb, colors: stops.map { $0.c.cg } as CFArray, locations: stops.map { CGFloat($0.t) })!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: cx, y: cy), startRadius: 0, endCenter: CGPoint(x: cx, y: cy), endRadius: r, options: [.drawsAfterEndLocation])
        ctx.restoreGState()
    }
}
/// Draws layers in SVG space onto ctx, whose CTM must already map the 1024 space (y down).
func draw(_ layers: [Layer], in ctx: CGContext) {
    for l in layers {
        for e in l.elements {
            ctx.saveGState()
            ctx.setAlpha(e.opacity)
            let path = cgPath(e.geo)
            if let f = e.fill { fillPath(ctx, path, f) }
            if let s = e.stroke {
                let sp = path.copy(strokingWithWidth: s.width, lineCap: s.roundCap ? .round : .butt, lineJoin: .round, miterLimit: 10)
                fillPath(ctx, sp, s.paint)
            }
            ctx.restoreGState()
        }
    }
}
/// Maps SVG 1024 space into a rect (in pixels, CG origin bottom-left) with y flipped.
func mapSpace(_ ctx: CGContext, px: Int, rect: CGRect) {
    ctx.translateBy(x: 0, y: CGFloat(px)); ctx.scaleBy(x: 1, y: -1)        // y down, origin top-left
    ctx.translateBy(x: rect.minX, y: rect.minY); ctx.scaleBy(x: rect.width / 1024, y: rect.height / 1024)
}
func savePNG(_ img: CGImage, _ url: URL) {
    let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil); precondition(CGImageDestinationFinalize(d), "write failed \(url.path)")
}

/// Full-bleed layer render (Icon Composer source): no mask, no margin, no shadow.
func renderLayers(_ layers: [Layer], px: Int = 1024) -> CGImage {
    let ctx = makeContext(px)
    mapSpace(ctx, px: px, rect: CGRect(x: 0, y: 0, width: px, height: px))
    draw(layers, in: ctx)
    return ctx.makeImage()!
}

// macOS grid, measured from this Mac's stock icons (Clock.app at 1024):
// body 824 x 824 at a 100 px margin, corner radius ~185 (near-circular continuous corner),
// soft shadow extending ~6 px above, ~18 px to the sides and ~30 px below.
let gridBody = 824.0 / 1024, gridMargin = 100.0 / 1024, gridRadius = 185.4 / 1024

func squirclePath(_ r: CGRect, radius: CGFloat) -> CGPath {
    // A plain circular corner of radius 185.4/1024 matches the measured stock corner profile
    // within about 3 px at every row (see README), so no continuous-corner approximation is used.
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Composed legacy icon (.icns / asset catalog): artwork masked to the macOS shape,
/// inset by the standard margin, with a baked edge light and drop shadow.
func renderComposed(_ c: Concept, _ ap: Appearance, px: Int) -> CGImage {
    let small = px <= 40
    let layers = c.build(ap, small)
    let ctx = makeContext(px)
    let s = Double(px)
    // Snap the body to whole pixels at small sizes so the edges stay crisp.
    var m = s * gridMargin, b = s * gridBody
    if px <= 64 { m = (s * gridMargin).rounded(); b = s - 2 * m }
    let body = CGRect(x: m, y: m, width: b, height: b)        // CG space, origin bottom-left (symmetric anyway)
    let shape = squirclePath(body, radius: s * gridRadius)

    // Shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 12 / 1024), blur: max(1, s * 26 / 1024),
                  color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: px <= 32 ? 0.22 : 0.32))
    ctx.addPath(shape); ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()

    // Artwork
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    ctx.saveGState()
    // The full-bleed canvas maps onto the body.
    ctx.translateBy(x: 0, y: s); ctx.scaleBy(x: 1, y: -1)
    ctx.translateBy(x: m, y: m); ctx.scaleBy(x: b / 1024, y: b / 1024)
    draw(layers, in: ctx)
    ctx.restoreGState()
    // Baked edge light: a hairline inner stroke, brighter at the top (stands in for the system glass edge).
    if px >= 64 {
        let g = CGGradient(colorsSpace: srgb, colors: [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: ap == .light ? 0.45 : 0.22),
                                                      CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0)] as CFArray, locations: [0, 0.6])!
        ctx.saveGState()
        let edge = shape.copy(strokingWithWidth: max(1, s * 5 / 1024), lineCap: .butt, lineJoin: .round, miterLimit: 10)
        ctx.addPath(edge); ctx.clip()
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: m + b), end: CGPoint(x: 0, y: m), options: [])
        ctx.restoreGState()
    }
    ctx.restoreGState()
    return ctx.makeImage()!
}

// MARK: - Menu-bar glyph (18 x 18 pt, template: black + alpha only)

func menuBarLayers() -> [Layer] {
    // Authored in an 18-unit space: a lens ring (1.6 pt stroke) with a lens highlight, an
    // short chain of three beads hanging from the rim. Separate beads, not a
    // continuous stroke, so it never reads as a magnifier handle or the letter q.
    // Bounding box is about 1.8...16.4 pt on both axes, so the mark sits centred in the bar.
    // Bead centres sit on half-points so they stay separate dots at @1x.
    let cx = 7.8, cy = 7.9, r = 5.2, w = 1.6
    let ink = Paint.solid(RGBA(0x000000))
    return [Layer(name: "glyph", elements: [
        Element(geo: .circle(cx: cx, cy: cy, r: r), stroke: Stroke(paint: ink, width: w)),
        Element(geo: .path(arc(cx: cx, cy: cy, r: r - 2.3, from: 198, to: 252)), stroke: Stroke(paint: ink, width: 1.2)),
        Element(geo: .circle(cx: 14.5, cy: 10.5, r: 0.95), fill: ink),
        Element(geo: .circle(cx: 15.5, cy: 13.0, r: 0.9), fill: ink),
        Element(geo: .circle(cx: 15.5, cy: 15.5, r: 0.9), fill: ink),
    ])]
}
func renderMenuBar(px: Int) -> CGImage {
    let ctx = makeContext(px)
    let s = CGFloat(px) / 18
    ctx.translateBy(x: 0, y: CGFloat(px)); ctx.scaleBy(x: s, y: -s)
    draw(menuBarLayers(), in: ctx)
    return ctx.makeImage()!
}
func writeMenuBarPDF(_ url: URL) {
    var box = CGRect(x: 0, y: 0, width: 18, height: 18)
    let pdf = CGContext(url as CFURL, mediaBox: &box, nil)!
    pdf.beginPDFPage(nil)
    pdf.translateBy(x: 0, y: 18); pdf.scaleBy(x: 1, y: -1)
    draw(menuBarLayers(), in: pdf)
    pdf.endPDFPage(); pdf.closePDF()
}
func assertTemplate(_ img: CGImage) {
    let ctx = makeContext(img.width)
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    let p = ctx.data!.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * img.height)
    for y in 0..<img.height { for x in 0..<img.width {
        let o = y * ctx.bytesPerRow + x * 4
        precondition(p[o] == 0 && p[o + 1] == 0 && p[o + 2] == 0, "menu-bar glyph has non-black pixel at \(x),\(y)")
    }}
}

// MARK: - Preview sheets

func drawText(_ ctx: CGContext, _ s: String, x: CGFloat, y: CGFloat, size: CGFloat, color: NSColor) {
    let attr = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: color])
    let line = CTLineCreateWithAttributedString(attr)
    ctx.saveGState(); ctx.textPosition = CGPoint(x: x, y: y); CTLineDraw(line, ctx); ctx.restoreGState()
}
/// Draws img at its own pixel size (true size) or scaled with nearest-neighbour.
func blit(_ ctx: CGContext, _ img: CGImage, x: CGFloat, y: CGFloat, scale: CGFloat = 1, nearest: Bool = false) {
    ctx.saveGState(); ctx.interpolationQuality = nearest ? .none : .high
    ctx.draw(img, in: CGRect(x: x, y: y, width: CGFloat(img.width) * scale, height: CGFloat(img.height) * scale))
    ctx.restoreGState()
}

func previewSheet(_ c: Concept) -> CGImage {
    let W = 1280, H = 1060
    let sheet = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let light = CGColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1), dark = CGColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 1)
    sheet.setFillColor(light); sheet.fill(CGRect(x: 0, y: 0, width: W, height: H))
    sheet.setFillColor(dark); sheet.fill(CGRect(x: W / 2, y: 0, width: W / 2, height: 470))
    drawText(sheet, "Monocle — concept \(c.title)", x: 40, y: CGFloat(H) - 50, size: 26, color: .black)
    // Row 1: the three appearances at 1024, shown at 360
    for (i, ap) in Appearance.allCases.enumerated() {
        let img = renderComposed(c, ap, px: 1024)
        blit(sheet, img, x: CGFloat(40 + i * 410), y: 560, scale: 360.0 / 1024)
        drawText(sheet, ap.rawValue + " (1024, shown 360)", x: CGFloat(60 + i * 410), y: 540, size: 15, color: .darkGray)
    }
    // Row 2: true sizes on light (left half) and dark (right half)
    for (half, ap) in [(0, Appearance.light), (1, Appearance.dark)] {
        var x = CGFloat(40 + half * 640)
        for px in [128, 64, 32, 16] {
            let img = renderComposed(c, ap, px: px)
            blit(sheet, img, x: x, y: 330)
            x += CGFloat(px) + 26
        }
        // 8x nearest-neighbour blow-ups of 32 and 16
        let i32 = renderComposed(c, ap, px: 32), i16 = renderComposed(c, ap, px: 16)
        blit(sheet, i32, x: CGFloat(40 + half * 640), y: 40, scale: 8, nearest: true)
        blit(sheet, i16, x: CGFloat(330 + half * 640), y: 40, scale: 8, nearest: true)
        drawText(sheet, "true size 128 / 64 / 32 / 16  ·  32 px and 16 px at 8x", x: CGFloat(40 + half * 640), y: 300, size: 13,
                 color: half == 0 ? .darkGray : .lightGray)
    }
    return sheet.makeImage()!
}

func menuBarPreview() -> CGImage {
    let W = 760, H = 460
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    func tinted(_ img: CGImage, _ color: CGColor) -> CGImage {
        let c = makeContext(img.width)
        c.clip(to: CGRect(x: 0, y: 0, width: img.width, height: img.height), mask: img)
        c.setFillColor(color); c.fill(CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return c.makeImage()!
    }
    let g3 = renderMenuBar(px: 54), g2 = renderMenuBar(px: 36), g1 = renderMenuBar(px: 18)
    // Reference circle (1.5 pt stroke, 14.5 pt across) at @2x, to compare weight and size.
    let ref = makeContext(36); ref.scaleBy(x: 2, y: 2)
    ref.setStrokeColor(CGColor(gray: 0, alpha: 1)); ref.setLineWidth(1.5); ref.strokeEllipse(in: CGRect(x: 1.75, y: 1.75, width: 14.5, height: 14.5))
    let refImg = ref.makeImage()!
    let rows: [(CGColor, CGColor)] = [(CGColor(srgbRed: 0.93, green: 0.93, blue: 0.94, alpha: 1), CGColor(gray: 0, alpha: 0.85)),
                                     (CGColor(srgbRed: 0.16, green: 0.16, blue: 0.17, alpha: 1), CGColor(gray: 1, alpha: 0.9))]
    for (row, (bar, ink)) in rows.enumerated() {
        // Menu-bar strip: 48 px tall = 24 pt at @2x. Glyph @2x, reference circle, glyph @1x.
        let y = CGFloat(360 - row * 64)
        ctx.setFillColor(bar); ctx.fill(CGRect(x: 0, y: y, width: CGFloat(W), height: 48))
        blit(ctx, tinted(g2, ink), x: 40, y: y + 6)
        blit(ctx, tinted(refImg, ink), x: 100, y: y + 6)
        blit(ctx, tinted(g1, ink), x: 160, y: y + 15)
        // Blow-ups: @1x at 8x and @2x at 4x, nearest-neighbour, @3x at 2x.
        let bx = CGFloat(40 + row * 360)
        ctx.setFillColor(bar); ctx.fill(CGRect(x: bx - 10, y: 20, width: 340, height: 164))
        blit(ctx, tinted(g1, ink), x: bx, y: 30, scale: 8, nearest: true)
        blit(ctx, tinted(g2, ink), x: bx + 150, y: 30, scale: 4, nearest: true)
    }
    _ = g3
    drawText(ctx, "Menu-bar glyph on light and dark bars: @2x, 1.5 pt reference circle, @1x", x: 40, y: 425, size: 15, color: .black)
    drawText(ctx, "@1x at 8x and @2x at 4x (nearest neighbour)", x: 40, y: 196, size: 13, color: .darkGray)
    return ctx.makeImage()!
}

// MARK: - SVG check: load each SVG back with AppKit and compare against the CG render

func rasterizeSVG(_ url: URL, px: Int) -> CGImage? {
    guard let img = NSImage(contentsOf: url) else { return nil }
    let ctx = makeContext(px)
    let g = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = g
    img.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()
}
func meanDiff(_ a: CGImage, _ b: CGImage) -> Double {
    func bytes(_ i: CGImage) -> [UInt8] {
        let c = makeContext(i.width); c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
        return Array(UnsafeBufferPointer(start: c.data!.bindMemory(to: UInt8.self, capacity: c.bytesPerRow * i.height), count: c.bytesPerRow * i.height))
    }
    let x = bytes(a), y = bytes(b)
    var s = 0.0
    for i in 0..<min(x.count, y.count) { s += abs(Double(x[i]) - Double(y[i])) }
    return s / Double(x.count) / 255
}

// MARK: - Main

var svgReport: [String] = []
for c in concepts {
    let dir = "concepts/\(c.id)"
    for ap in Appearance.allCases {
        let layers = c.build(ap, false)
        for l in layers {
            let svgURL = out("\(dir)/layers/\(ap.rawValue)/\(l.name).svg")
            try! svgDoc([l]).write(to: svgURL, atomically: true, encoding: .utf8)
            let png = renderLayers([l])
            savePNG(png, out("\(dir)/layers/\(ap.rawValue)/\(l.name)_1024.png"))
            if let back = rasterizeSVG(svgURL, px: 256) {
                let d = meanDiff(back, renderLayers([l], px: 256))
                svgReport.append(String(format: "%@ %@/%@.svg  mean diff vs CG %.4f", c.id, ap.rawValue, l.name, d))
            } else { svgReport.append("\(c.id) \(ap.rawValue)/\(l.name).svg  NOT LOADABLE by NSImage") }
        }
        // Full-bleed composite of all layers (what Icon Composer gets before system effects)
        savePNG(renderLayers(layers), out("\(dir)/layers/\(ap.rawValue)/all-layers_1024.png"))
        // Composed legacy icon with mask, margin and shadow
        savePNG(renderComposed(c, ap, px: 1024), out("\(dir)/icon_\(ap.rawValue)_1024.png"))
    }
    for px in [128, 32, 16] { savePNG(renderComposed(c, .light, px: px), out("\(dir)/icon_light_\(px).png")) }
    savePNG(previewSheet(c), out("\(dir)/preview.png"))
}

// Menu bar
for (px, suffix) in [(18, ""), (36, "@2x"), (54, "@3x")] {
    let img = renderMenuBar(px: px); assertTemplate(img)
    savePNG(img, out("menubar/MonocleTemplate\(suffix).png"))
}
try! svgDoc(menuBarLayers(), size: 18, viewBox: 18).write(to: out("menubar/MonocleTemplate.svg"), atomically: true, encoding: .utf8)
writeMenuBarPDF(out("menubar/MonocleTemplate.pdf"))
savePNG(menuBarPreview(), out("menubar/preview.png"))

// App icon set for the preferred concept (light appearance; legacy formats carry one appearance)
let pc = concepts.first { $0.id == preferred }!
let iconset = out("dist/Monocle.iconset/x").deletingLastPathComponent()
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
let appiconset = out("dist/AppIcon.appiconset/x").deletingLastPathComponent()
try? FileManager.default.removeItem(at: appiconset)
try! FileManager.default.createDirectory(at: appiconset, withIntermediateDirectories: true)
var images: [[String: String]] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        let img = renderComposed(pc, .light, px: pt * scale)
        savePNG(img, iconset.appendingPathComponent(name))
        savePNG(img, appiconset.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(pt)x\(pt)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: appiconset.appendingPathComponent("Contents.json"))

// Icon Composer bundle (layers as SVG). Top-level keys follow Xcode 27.1's own template;
// group/layer keys come from the Icon Composer frameworks' key names and are unverified.
let iconDir = out("dist/Monocle.icon/Assets/x").deletingLastPathComponent().deletingLastPathComponent()
try? FileManager.default.removeItem(at: iconDir)
try! FileManager.default.createDirectory(at: iconDir.appendingPathComponent("Assets"), withIntermediateDirectories: true)
let lightLayers = pc.build(.light, false)
for l in lightLayers where l.name != "background" {
    try! svgDoc([l]).write(to: iconDir.appendingPathComponent("Assets/\(l.name).svg"), atomically: true, encoding: .utf8)
}
for l in pc.build(.dark, false) where l.name != "background" {
    try! svgDoc([l]).write(to: iconDir.appendingPathComponent("Assets/\(l.name)-dark.svg"), atomically: true, encoding: .utf8)
}
let iconJSON = """
{
  "fill" : {
    "linear-gradient" : [
      "extended-srgb:1.00000,0.77647,0.36078,1.00000",
      "extended-srgb:0.93725,0.35294,0.20784,1.00000"
    ]
  },
  "fill-specializations" : [
    {
      "appearance" : "dark",
      "value" : {
        "linear-gradient" : [
          "extended-srgb:0.25098,0.15686,0.10196,1.00000",
          "extended-srgb:0.09020,0.05490,0.03529,1.00000"
        ]
      }
    }
  ],
  "groups" : [
    {
      "layers" : [
        {
          "image-name" : "highlight.svg",
          "image-name-specializations" : [ { "appearance" : "dark", "value" : "highlight-dark.svg" } ],
          "name" : "highlight"
        },
        {
          "image-name" : "foreground.svg",
          "image-name-specializations" : [ { "appearance" : "dark", "value" : "foreground-dark.svg" } ],
          "name" : "foreground"
        }
      ],
      "shadow" : { "kind" : "neutral", "opacity" : 0.5 },
      "translucency" : { "enabled" : true, "value" : 0.4 }
    }
  ],
  "supported-platforms" : {
    "squares" : [
      "macOS"
    ]
  }
}

"""
try! iconJSON.write(to: iconDir.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)

// .icns via iconutil (a command-line tool; it opens no windows)
let icns = out("dist/Monocle.icns")
try? FileManager.default.removeItem(at: icns)
let iu = Process()
iu.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iu.arguments = ["-c", "icns", "-o", icns.path, iconset.path]
try! iu.run(); iu.waitUntilExit()
precondition(iu.terminationStatus == 0, "iconutil failed")

// Round-trip: unpack the .icns and confirm all ten representations survived.
let rt = FileManager.default.temporaryDirectory.appendingPathComponent("monocle-icns-\(getpid()).iconset")
let iu2 = Process()
iu2.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iu2.arguments = ["-c", "iconset", "-o", rt.path, icns.path]
try! iu2.run(); iu2.waitUntilExit()
let reps = (try? FileManager.default.contentsOfDirectory(atPath: rt.path).filter { $0.hasSuffix(".png") }.count) ?? 0
try? FileManager.default.removeItem(at: rt)
precondition(iu2.terminationStatus == 0 && reps == 10, "icns round-trip found \(reps) representations, expected 10")
svgReport.append("Monocle.icns round-trip: \(reps) representations")

// Menu-bar vector checks: the PDF and the SVG, rasterised at 36 px, against the CG render.
let glyph36 = renderMenuBar(px: 36)
if let doc = CGPDFDocument(out("menubar/MonocleTemplate.pdf") as CFURL), let page = doc.page(at: 1) {
    let c = makeContext(36); c.scaleBy(x: 2, y: 2); c.drawPDFPage(page)
    svgReport.append(String(format: "MonocleTemplate.pdf  mean diff vs CG %.4f", meanDiff(c.makeImage()!, glyph36)))
}
if let back = rasterizeSVG(out("menubar/MonocleTemplate.svg"), px: 36) {
    svgReport.append(String(format: "MonocleTemplate.svg  mean diff vs CG %.4f", meanDiff(back, glyph36)))
} else { svgReport.append("MonocleTemplate.svg NOT LOADABLE by NSImage") }

// Contact sheets of the files on disk (mid-grey backdrop so white-on-transparent layers show).
func contactSheet(_ files: [URL], tile: Int, cols: Int, nearestBelow: Int = 0) -> CGImage {
    let rows = (files.count + cols - 1) / cols, pad = 16
    let W = cols * (tile + pad) + pad, H = rows * (tile + pad) + pad
    let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.52, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
    for (i, f) in files.enumerated() {
        guard let src = CGImageSourceCreateWithURL(f as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
        let x = pad + (i % cols) * (tile + pad), y = H - (i / cols + 1) * (tile + pad)
        let scale = CGFloat(tile) / CGFloat(max(img.width, img.height))
        blit(c, img, x: CGFloat(x), y: CGFloat(y), scale: scale, nearest: img.width < nearestBelow)
    }
    return c.makeImage()!
}
var layerFiles: [URL] = []
for c in concepts { for ap in Appearance.allCases { for n in ["background", "foreground", "highlight", "all-layers"] {
    layerFiles.append(out("concepts/\(c.id)/layers/\(ap.rawValue)/\(n)_1024.png")) } } }
savePNG(contactSheet(layerFiles, tile: 200, cols: 8), out("checks/layers.png"))
let iconsetFiles = [16, 32, 128, 256, 512].flatMap { pt in ["", "@2x"].map { iconset.appendingPathComponent("icon_\(pt)x\(pt)\($0).png") } }
savePNG(contactSheet(iconsetFiles, tile: 128, cols: 5, nearestBelow: 128), out("checks/iconset.png"))
savePNG(contactSheet(["", "@2x", "@3x"].map { out("menubar/MonocleTemplate\($0).png") }, tile: 216, cols: 3, nearestBelow: 216), out("checks/menubar-pngs.png"))

print(svgReport.joined(separator: "\n"))
print("rendered into \(root.path)")
