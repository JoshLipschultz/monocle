// Draws Monocle's application icon and writes Assets/AppIcon.icns (through iconutil).
//
//   swift scripts/make_icon.swift [output-dir]
//
// A monocle on a dark, warm squircle: a brass rim, a glass with a soft reflection, and a short
// chain of beads. Drawn with Core Graphics at every size of the macOS icon set (16 to 1024
// pixels), so nothing is scaled from a bitmap. Run by hand when the drawing changes; the .icns
// is checked in and copied by make_app.sh. It never launches anything but iconutil.
import AppKit
import Foundation

let outputDirectory = CommandLine.arguments.count > 1 ? CommandLine.arguments[1]
    : URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Assets").path

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// The icon on a 1024-unit canvas (y up), scaled to `pixels`.
func draw(pixels: Int) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(pixels) / 1024
    ctx.scaleBy(x: s, y: s)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // The squircle of the macOS grid: 824 units with a continuous-looking corner, a drop shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.35))
    ctx.addPath(tilePath)
    ctx.setFillColor(color(0x1C1B19))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let background = CGGradient(colorsSpace: space, colors: [color(0x3A3732), color(0x191816)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // A faint clay glow behind the lens.
    let glow = CGGradient(colorsSpace: space, colors: [color(0xD97757, 0.28), color(0xD97757, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 470, y: 560), startRadius: 0,
                           endCenter: CGPoint(x: 470, y: 560), endRadius: 420, options: [])
    ctx.restoreGState()

    let center = CGPoint(x: 462, y: 566)
    let radius: CGFloat = 238
    let rimWidth: CGFloat = 46

    // The chain: beads from the rim's lower right towards the tile's lower right corner.
    let start = CGPoint(x: center.x + (radius + rimWidth * 0.3) * cos(-.pi / 4), y: center.y + (radius + rimWidth * 0.3) * sin(-.pi / 4))
    let chain = CGMutablePath()
    chain.move(to: start)
    chain.addCurve(to: CGPoint(x: 800, y: 196), control1: CGPoint(x: start.x + 90, y: start.y - 40),
                   control2: CGPoint(x: 700, y: 170))
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 6, color: color(0x000000, 0.4))
    ctx.addPath(chain)
    ctx.setLineCap(.round)
    ctx.setLineWidth(22)
    ctx.setLineDash(phase: 0, lengths: [0.1, 38])
    ctx.setStrokeColor(color(0xC9974A))
    ctx.strokePath()
    ctx.restoreGState()
    // The clip at the chain's end.
    ctx.setFillColor(color(0xE2B565))
    ctx.fillEllipse(in: CGRect(x: 800 - 26, y: 196 - 26, width: 52, height: 52))
    ctx.setFillColor(color(0x1C1B19))
    ctx.fillEllipse(in: CGRect(x: 800 - 11, y: 196 - 11, width: 22, height: 22))

    // The glass: a cool, slightly tinted disc with a reflection in its upper left.
    let lens = CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
    ctx.saveGState()
    ctx.addEllipse(in: lens)
    ctx.clip()
    let glass = CGGradient(colorsSpace: space, colors: [color(0xF4F1EA, 0.30), color(0x9FB3C8, 0.16), color(0x1C1B19, 0.10)] as CFArray,
                           locations: [0, 0.55, 1])!
    ctx.drawRadialGradient(glass, startCenter: CGPoint(x: center.x - 70, y: center.y + 80), startRadius: 0,
                           endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
    let shine = CGMutablePath()
    shine.addArc(center: center, radius: radius * 0.78, startAngle: .pi * 0.58, endAngle: .pi * 0.92, clockwise: false)
    ctx.addPath(shine)
    ctx.setLineCap(.round)
    ctx.setLineWidth(30)
    ctx.setStrokeColor(color(0xFFFFFF, 0.55))
    ctx.strokePath()
    ctx.restoreGState()

    // The brass rim, lit from the top left, with a thin inner edge.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 14, color: color(0x000000, 0.45))
    ctx.addEllipse(in: lens.insetBy(dx: -rimWidth / 2, dy: -rimWidth / 2))
    ctx.addEllipse(in: lens.insetBy(dx: rimWidth / 2, dy: rimWidth / 2))
    ctx.setFillColor(color(0xB8863B))
    ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addEllipse(in: lens.insetBy(dx: -rimWidth / 2, dy: -rimWidth / 2))
    ctx.addEllipse(in: lens.insetBy(dx: rimWidth / 2, dy: rimWidth / 2))
    ctx.clip(using: .evenOdd)
    let brass = CGGradient(colorsSpace: space, colors: [color(0xF6D894), color(0xD4A251), color(0x8C5F25)] as CFArray,
                           locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(brass, start: CGPoint(x: center.x - radius, y: center.y + radius),
                           end: CGPoint(x: center.x + radius, y: center.y - radius), options: [])
    ctx.restoreGState()
    ctx.addEllipse(in: lens.insetBy(dx: rimWidth / 2, dy: rimWidth / 2))
    ctx.setLineWidth(3)
    ctx.setStrokeColor(color(0x5E3F17, 0.8))
    ctx.strokePath()

    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: url)
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Monocle-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: iconset) }
for points in [16, 32, 128, 256, 512] {
    try writePNG(draw(pixels: points), to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try writePNG(draw(pixels: points * 2), to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
try fm.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)
try writePNG(draw(pixels: 1024), to: URL(fileURLWithPath: outputDirectory).appendingPathComponent("AppIcon-1024.png"))
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", URL(fileURLWithPath: outputDirectory).appendingPathComponent("AppIcon.icns").path]
try task.run()
task.waitUntilExit()
guard task.terminationStatus == 0 else { fatalError("iconutil failed") }
print("wrote \(outputDirectory)/AppIcon.icns and AppIcon-1024.png")
