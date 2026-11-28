import AppKit
import XCTest
import MonocleCore
@_exported import MonocleTestSupport
@testable import MonocleUI

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let shippedThemes = packageRoot.appendingPathComponent("Themes")
let snapshotDirectory = packageRoot.appendingPathComponent("build/snapshots")

/// The folders `makeTempDir` made, deleted when the test process ends: the tests that use them
/// do not clean up one by one, and nothing may be left behind in the temporary directory.
private final class TemporaryFolders: @unchecked Sendable {
    static let shared = TemporaryFolders()
    private let lock = NSLock()
    private var urls: [URL] = []
    private init() { atexit { TemporaryFolders.shared.removeAll() } }
    func add(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
    func removeAll() {
        lock.lock(); let all = urls; urls = []; lock.unlock()
        for url in all { try? FileManager.default.removeItem(at: url) }
    }
}

func makeTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("monocle-ui-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    TemporaryFolders.shared.add(url)
    return url
}

/// Made-up names: no test or snapshot shows what is installed on this Mac.
let sampleNames = ["Safari", "Slack", "Sample Editor", "Salt Shaker", "Sandbox Tools", "Sasquatch Notes", "Saturn Viewer",
                   "Savings Planner", "Saxophone Tuner", "Scan Station", "Sea Salt", "Search Assistant", "Second Sail",
                   "Sesame", "Shared Canvas", "Signal Path", "Sketch Pad", "Solar", "Sonata", "Spectra", "Stanza",
                   "Studio Atlas", "Swallowtail", "WhatsApp", "A Very Long Application Name That Has To Be Truncated Somewhere Before The Shortcut Hint"]

/// A provider over fixed names with the real engine.
@MainActor
final class SampleProvider: Provider {
    let id: ProviderID = "sample"
    let names: [String]
    var engine: MatchEngine
    var hits: [Hit] = []
    init(names: [String] = sampleNames) {
        self.names = names
        engine = MatchEngine(config: .apps, names: names)
    }
    func item(_ name: String) -> Item {
        Item(id: ItemID(provider: id, key: name), kind: .app, title: name,
             subtitle: "/Applications/Fixtures/Some Folder/\(name).app", icon: .fileIcon(path: "/fixture/\(name).app"),
             payload: .file(URL(fileURLWithPath: "/fixture/\(name).app")))
    }
    func query(_ query: Query, into results: inout [Candidate]) {
        _ = engine.query(query.text, into: &hits)
        for h in hits { results.append(Candidate(item: item(names[h.id]), score: h.score)) }
    }
    func item(for id: ItemID) -> Item? { names.contains(id.key) ? item(id.key) : nil }
}

typealias RecordingHost = RecordingActionHost

@MainActor
final class RecordingRanker: Ranker {
    var events: [PickEvent] = []
    func learnedItemIDs(for query: Query) -> [ItemID] { [] }
    func rerank(query: Query, candidates: inout [Candidate]) {}
    func recordPick(_ event: PickEvent) { events.append(event) }
    func forget(itemID: ItemID, query: String?) {}
    func hasMemory(of itemID: ItemID, query: String) -> Bool { false }
}

/// A generated icon: a coloured rounded square whose hue depends on the name. Never a real app icon.
func syntheticIcon(_ icon: ItemIcon, _ px: Int) -> CGImage? {
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    let p = CGFloat(px)
    switch icon {
    case .none: return nil
    case .glyph(let text): return IconCache.glyphImage(text, pixels: px)   // text drawn with Core Text: nothing of this Mac shows
    case .tile(let tile): return TileDrawing.rowImage(tile, pixels: px)    // generated, as in the app
    case .fileIcon(let path):
        var h: UInt32 = 2166136261
        for b in path.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        let hue = CGFloat(h % 360) / 360
        let c = NSColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1).usingColorSpace(.sRGB)!
        ctx.setFillColor(CGColor(srgbRed: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: 1))
        ctx.addPath(CGPath(roundedRect: CGRect(x: p * 0.08, y: p * 0.08, width: p * 0.84, height: p * 0.84),
                           cornerWidth: p * 0.2, cornerHeight: p * 0.2, transform: nil))
        ctx.fillPath()
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
        ctx.fillEllipse(in: CGRect(x: p * 0.32, y: p * 0.32, width: p * 0.36, height: p * 0.36))
    case .symbol:
        // The real SF Symbol, drawn as the app draws it: symbols say nothing about this Mac, and
        // a stand-in shape would hide what the renders are reviewed for (a wrong glyph or size).
        return IconCache.systemRenderer(icon, px)
    }
    return ctx.makeImage()
}

/// The launcher's settle timer, fired by hand: no test waits for a real delay.
@MainActor
final class ManualSettleTimer {
    private var pending: [(id: Int, work: @MainActor () -> Void)] = []
    private var next = 0
    private(set) var delays: [TimeInterval] = []
    /// Timers that were set and neither fired nor called off.
    var waiting: Int { pending.count }

    func schedule(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> (@MainActor () -> Void) {
        next += 1
        let id = next
        delays.append(delay)
        pending.append((id, work))
        return { [weak self] in self?.pending.removeAll { $0.id == id } }
    }

    /// The delay has passed for every waiting timer.
    func fire() {
        let due = pending
        pending = []
        for entry in due { entry.work() }
    }
}

/// A provider that answers only through a stream, which the test feeds by hand: the shape of a
/// slow source (a network search). `query` appends nothing.
@MainActor
final class StreamOnlyProvider: Provider {
    let id: ProviderID = "slow"
    private(set) var continuations: [(text: String, continuation: AsyncStream<[Candidate]>.Continuation)] = []

    func query(_ query: Query, into results: inout [Candidate]) {}

    func queryStream(_ query: Query) -> AsyncStream<[Candidate]>? {
        guard !query.text.isEmpty else { return nil }
        let (stream, continuation) = AsyncStream<[Candidate]>.makeStream()
        continuations.append((query.text, continuation))
        return stream
    }

    func row(_ title: String) -> Candidate {
        Candidate(item: Item(id: ItemID(provider: id, key: title), kind: .webSearch, title: title, subtitle: "From the slow source",
                             icon: .symbol("folder"), payload: .file(URL(fileURLWithPath: "/fixture/slow/\(title)"))), score: 40)
    }

    /// Sends rows for the stream of the latest query for `text`.
    func send(_ titles: [String], for text: String) {
        continuations.last { $0.text == text }?.continuation.yield(titles.map(row))
    }

    func finish(_ text: String) {
        continuations.last { $0.text == text }?.continuation.finish()
    }
}

/// Open and Show in Finder, as MonocleApps provides them (the UI tests do not depend on that module).
@MainActor
func sampleActions() -> ActionRegistry {
    let registry = ActionRegistry()
    registry.register(ClosureActionProvider { item, _ in
        guard let url = item.payload.fileURL else { return [] }
        return [
            Action(id: .open, title: "Open", subtitle: item.title, icon: .symbol("arrow.up.forward.app")) { ctx in
                ctx.host.open(url); return .dismiss
            },
            Action(id: .showInFinder, title: "Show in Finder", subtitle: item.subtitle, icon: .symbol("folder")) { ctx in
                ctx.host.reveal(url); return .dismiss
            },
            Action(id: "copyPath", title: "Copy Path", subtitle: url.path, icon: .symbol("doc.on.doc")) { ctx in
                ctx.host.copyToPasteboard(url.path); return .keepOpen
            },
        ]
    }, for: [.app])
    return registry
}

@MainActor
struct Rig {
    let controller: LauncherController
    let host = RecordingHost()
    let ranker = RecordingRanker()
    let icons: IconCache
    let provider = SampleProvider()

    /// - Parameter settleDelay: how long text that finds nothing stands before "No Results" is
    ///   drawn. 0 here (the settled state is drawn at once); the tests about the delay itself
    ///   pass one and a `ManualSettleTimer`.
    init(theme: Theme, visibleRows: Int = 9, scale: CGFloat = 2, extraProviders: [any Provider] = [],
         settleDelay: TimeInterval = 0, timer: ManualSettleTimer? = nil) {
        icons = IconCache(renderer: { icon, px in syntheticIcon(icon, px) })
        let pipeline = QueryPipeline(providers: [provider] + extraProviders, ranker: ranker)
        controller = LauncherController(theme: theme, visibleRows: visibleRows, scale: scale, pipeline: pipeline,
                                        actions: sampleActions(), icons: icons, actionHost: host,
                                        clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)),
                                        settleDelay: settleDelay)
        if let timer { controller.scheduleSettle = { delay, work in timer.schedule(delay, work) } }
    }

    /// Renders every icon the sample items and actions use, and waits for them.
    func warmIcons(_ test: XCTestCase) async {
        let all = provider.names.map { provider.item($0).icon } + [.symbol("arrow.up.forward.app"), .symbol("folder"), .symbol("doc.on.doc"),
                                                                    LauncherController.noResultsIcon]
        icons.prewarm(all)
        for _ in 0..<400 where icons.cachedCount < all.count {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(icons.cachedCount, all.count, "icons did not render")
    }
}

/// Pixels of a rendered CGImage, top row first, RGBA.
struct Bitmap {
    let width: Int, height: Int
    private let data: [UInt8]

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        buffer.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        data = buffer
    }

    func pixel(_ x: Int, _ y: Int) -> RGBA {
        let i = (y * width + x) * 4
        return RGBA(r: Double(data[i]) / 255, g: Double(data[i + 1]) / 255, b: Double(data[i + 2]) / 255, a: Double(data[i + 3]) / 255)
    }

    /// Bounding box (pixels, top-left origin) and count of pixels inside `rect` that differ from `background` by more than `threshold`.
    func ink(in rect: CGRect, background: RGBA, threshold: Double = 0.25) -> (box: CGRect, count: Int, sum: Double) {
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, count = 0, sum = 0.0
        let x0 = max(0, Int(rect.minX)), x1 = min(width, Int(rect.maxX)), y0 = max(0, Int(rect.minY)), y1 = min(height, Int(rect.maxY))
        guard x0 < x1, y0 < y1 else { return (.null, 0, 0) }
        for y in y0..<y1 {
            for x in x0..<x1 {
                let p = pixel(x, y)
                let d = max(abs(p.r - background.r), abs(p.g - background.g), abs(p.b - background.b))
                sum += d
                if d > threshold {
                    count += 1
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        if count == 0 { return (.null, 0, sum) }
        return (CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1), count, sum)
    }
}

extension Bitmap {
    /// Like `ink`, but on the alpha channel: for text drawn on a transparent background, whatever its colour.
    func alphaInk(in rect: CGRect, threshold: Double = 0.2) -> (box: CGRect, count: Int, sum: Double) {
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, count = 0, sum = 0.0
        let x0 = max(0, Int(rect.minX)), x1 = min(width, Int(rect.maxX)), y0 = max(0, Int(rect.minY)), y1 = min(height, Int(rect.maxY))
        guard x0 < x1, y0 < y1 else { return (.null, 0, 0) }
        for y in y0..<y1 {
            for x in x0..<x1 {
                let a = pixel(x, y).a
                sum += a
                if a > threshold {
                    count += 1
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        if count == 0 { return (.null, 0, sum) }
        return (CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1), count, sum)
    }
}

func writeSnapshot(_ image: CGImage, _ name: String) throws {
    try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
    let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    try data.write(to: snapshotDirectory.appendingPathComponent(name))
}

extension LauncherController {
    /// The name the item header shows, or nil while the header is the field.
    var headerName: String? {
        if case .item(let h) = content.header { return h.name }
        return nil
    }
}

/// Stand-ins for the installed assistants' own icons in ask-mode renders, for the two fixture
/// bundles only (`/Fixtures/Applications/Claude.app` and `Gemini.app`); nil for any other icon.
/// Each is drawn the way a real macOS app icon is laid out: a full canvas whose body is 824/1024
/// of it, so the panel's body scaling (AskPanelView: the body is the 24 pt mark) is exercised. The
/// body is a squircle in the approved mockups' gradient (clay #E58E70 → #C9603F, blue-violet
/// #8A86FF → #5650E6) with a white monogram: not either company's logo, and nothing of this Mac.
func askFixtureIcon(_ icon: ItemIcon, _ px: Int) -> CGImage? {
    guard case .fileIcon(let path) = icon else { return nil }
    let top: String, bottom: String, letter: String
    switch path {
    case "/Fixtures/Applications/Claude.app": (top, bottom, letter) = ("#E58E70", "#C9603F", "C")
    case "/Fixtures/Applications/Gemini.app": (top, bottom, letter) = ("#8A86FF", "#5650E6", "G")
    default: return nil
    }
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
          let a = RGBA(hex: top), let b = RGBA(hex: bottom),
          let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [a.cgColor, b.cgColor] as CFArray,
                                    locations: [0, 1]) else { return nil }
    let p = CGFloat(px)
    let side = p * 824 / 1024
    let body = CGRect(x: (p - side) / 2, y: (p - side) / 2, width: side, height: side)
    ctx.saveGState()
    ctx.addPath(continuousRoundedPath(body, radius: side * 0.2245))
    ctx.clip()
    ctx.drawLinearGradient(gradient, start: CGPoint(x: body.midX, y: body.maxY), end: CGPoint(x: body.midX, y: body.minY), options: [])
    ctx.restoreGState()
    var font = NSFont.systemFont(ofSize: side * 0.5, weight: .semibold)
    if let rounded = font.fontDescriptor.withDesign(.rounded), let f = NSFont(descriptor: rounded, size: side * 0.5) { font = f }
    let line = TextLine(letter, font: font, color: CGColor(gray: 1, alpha: 1))
    line.draw(x: body.midX - line.width / 2, baseline: body.midY - font.capHeight / 2, in: ctx)
    return ctx.makeImage()
}
