import AppKit
import MonocleCore

/// CGImage is immutable; the box lets finished bitmaps cross from the render queue to the main actor.
private struct RenderedBatch: @unchecked Sendable {
    /// Icon, pixel size, bitmap, and whether the bitmap is a one-colour shape (a glyph that is not a colour emoji).
    var results: [(ItemIcon, Int, CGImage?, Bool)]
}

/// Icon bitmaps, pre-rendered off the main thread and cached by icon (which
/// for files is the path) and pixel size. `image(for:)` is the only call on
/// the keystroke path and it never renders or touches the disk: it returns what
/// is cached, or nil after queueing the icon, and the row shows the theme's
/// placeholder until `onUpdate` fires.
@MainActor
public final class IconCache {
    public typealias Renderer = @Sendable (_ icon: ItemIcon, _ pixelSize: Int) -> CGImage?

    private struct Key: Hashable {
        var icon: ItemIcon
        var px: Int
    }

    public static let maxEntries = 4000
    private let renderer: Renderer
    private let queue: DispatchQueue
    private var cache: [Key: CGImage] = [:]
    private var failed = Set<Key>()
    /// Glyph icons whose bitmap came out as a one-colour shape ("⌘", "→"): drawn as a mask in
    /// the row's text colour, like a symbol. Colour emoji are not in here.
    private var monochromeGlyphs = Set<ItemIcon>()
    private var inFlight = Set<Key>()
    private var insertionOrder: [Key] = []
    /// Misses of this turn of the main queue, sent to the render queue together.
    private var queuedMisses: [Key] = []
    private var missFlushScheduled = false
    private var updateScheduled = false
    public private(set) var pixelSize: Int
    /// The header's larger icon (SPEC 19: 40 pt), cached beside the row size; 0 until set.
    public private(set) var headerPixelSize = 0
    /// Called on the main actor after icons have landed: once per turn of the
    /// main queue however many arrived, so one keystroke's icons cost one redraw.
    public var onUpdate: (() -> Void)?

    public init(pixelSize: Int = 80, renderer: @escaping Renderer = IconCache.systemRenderer,
                queue: DispatchQueue = DispatchQueue(label: "app.monocle.personal.icons", qos: .userInitiated)) {
        self.pixelSize = pixelSize
        self.renderer = renderer
        self.queue = queue
    }

    public var cachedCount: Int { cache.count }
    public var pendingCount: Int { inFlight.count }

    /// The row icon size changed (theme or display scale): icons at other sizes are dropped
    /// and the ones that were cached are rendered again at the new size.
    public func setPixelSize(_ px: Int) {
        guard px != pixelSize, px > 0 else { return }
        let known = Array(Set(cache.keys.map(\.icon)))
        pixelSize = px
        cache.removeAll()
        monochromeGlyphs.removeAll()
        failed.removeAll()
        insertionOrder.removeAll()
        prewarm(known)
    }

    /// The header icon size changed (theme or display scale). Header bitmaps at other sizes go.
    public func setHeaderPixelSize(_ px: Int) {
        guard px != headerPixelSize, px >= 0 else { return }
        let old = headerPixelSize
        headerPixelSize = px
        guard old != pixelSize else { return }
        for key in cache.keys where key.px == old { cache[key] = nil }
        insertionOrder.removeAll { $0.px == old }
    }

    /// The icon at the header's size, cached, or nil. Like `image(for:)` it never renders: a miss is
    /// queued, and meanwhile the row-size bitmap is returned when there is one (scaled up for a
    /// frame rather than an empty header).
    public func headerImage(for icon: ItemIcon) -> CGImage? {
        if case .none = icon { return nil }
        guard headerPixelSize > 0, headerPixelSize != pixelSize else { return image(for: icon) }
        let key = Key(icon: icon, px: headerPixelSize)
        if let hit = cache[key] { return hit }
        queueMiss(key)
        return cache[Key(icon: icon, px: pixelSize)]
    }

    /// Cached bitmap or nil. Never renders; a miss is noted at once (it counts
    /// in `pendingCount`) and all the misses of one pass over the visible rows
    /// go to the render queue as ONE request on the next turn of the main queue.
    public func image(for icon: ItemIcon) -> CGImage? {
        if case .none = icon { return nil }
        let key = Key(icon: icon, px: pixelSize)
        if let hit = cache[key] { return hit }
        queueMiss(key)
        return nil
    }

    private func queueMiss(_ key: Key) {
        if !failed.contains(key), inFlight.insert(key).inserted {
            queuedMisses.append(key)
            if !missFlushScheduled {
                missFlushScheduled = true
                DispatchQueue.main.async { MainActor.assumeIsolated { self.flushMisses() } }
            }
        }
    }

    /// Render these at the header's size now, in the background.
    public func prewarmHeader(_ icons: [ItemIcon]) {
        guard headerPixelSize > 0 else { return }
        var keys: [Key] = []
        for icon in icons {
            if case .none = icon { continue }
            let key = Key(icon: icon, px: headerPixelSize)
            if cache[key] == nil && !failed.contains(key) { keys.append(key) }
        }
        request(keys)
    }

    /// Whether the icon's bitmap is a mask to be filled with the row's text colour: every
    /// SF Symbol, and a glyph that is a plain character. A colour emoji and a Finder icon are
    /// drawn as they are. For a glyph the answer is known once its bitmap is cached, which is
    /// also when there is first something to draw.
    public func isTemplate(_ icon: ItemIcon) -> Bool {
        switch icon {
        case .symbol: return true
        case .glyph: return monochromeGlyphs.contains(icon)
        case .none, .fileIcon, .tile: return false
        }
    }

    private func flushMisses() {
        missFlushScheduled = false
        let keys = queuedMisses
        queuedMisses.removeAll(keepingCapacity: true)
        render(keys)
    }

    /// Render these now, in the background (new index entries, a theme switch).
    public func prewarm(_ icons: [ItemIcon]) {
        var keys: [Key] = []
        for icon in icons {
            if case .none = icon { continue }
            let key = Key(icon: icon, px: pixelSize)
            if cache[key] == nil && !failed.contains(key) { keys.append(key) }
        }
        request(keys)
    }

    private func request(_ keys: [Key]) {
        render(keys.filter { inFlight.insert($0).inserted })
    }

    /// `fresh` are already marked in flight.
    private func render(_ fresh: [Key]) {
        guard !fresh.isEmpty else { return }
        let renderer = self.renderer
        queue.async {
            let batchSize = 16
            var start = 0
            while start < fresh.count {
                let end = min(start + batchSize, fresh.count)
                let batch = RenderedBatch(results: fresh[start..<end].map { key in
                    let image = renderer(key.icon, key.px)
                    var monochrome = false
                    if case .glyph = key.icon, let image { monochrome = IconCache.isOneColour(image) }
                    return (key.icon, key.px, image, monochrome)
                })
                DispatchQueue.main.async { MainActor.assumeIsolated { self.store(batch) } }
                start = end
            }
        }
    }

    private func store(_ batch: RenderedBatch) {
        var changed = false
        for (icon, px, image, monochrome) in batch.results {
            let key = Key(icon: icon, px: px)
            inFlight.remove(key)
            guard px == pixelSize || px == headerPixelSize else { continue }  // rendered for a size that is no longer shown
            if let image {
                cache[key] = image
                if monochrome { monochromeGlyphs.insert(icon) }
                insertionOrder.append(key)
                changed = true
            } else {
                failed.insert(key)
            }
        }
        if insertionOrder.count > IconCache.maxEntries {
            for key in insertionOrder.prefix(insertionOrder.count - IconCache.maxEntries) { cache[key] = nil }
            insertionOrder.removeFirst(insertionOrder.count - IconCache.maxEntries)
        }
        if changed, !updateScheduled {
            updateScheduled = true
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.updateScheduled = false
                    self.onUpdate?()
                }
            }
        }
    }

    /// True when every visible pixel of the bitmap is black or grey: a plain character drawn in
    /// black, as opposed to a colour emoji. Such a bitmap is used as a mask.
    nonisolated static func isOneColour(_ image: CGImage) -> Bool {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return false }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return false }
        var inked = 0
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 24 {
            inked += 1
            // Premultiplied black is 0 in every channel; allow a little for rounding.
            if max(pixels[i], pixels[i + 1], pixels[i + 2]) > 40 { return false }
        }
        return inked > 0
    }

    /// The bitmap of a glyph icon: one line of text centred in a square, in black; a colour
    /// emoji keeps its colours. Drawn with Core Text, so it is safe on any queue.
    nonisolated public static func glyphImage(_ text: String, pixels px: Int) -> CGImage? {
        guard !text.isEmpty, px > 0,
              let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let side = CGFloat(px)
        var fontSize = side * 0.78
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black]))
        var bounds = CTLineGetImageBounds(line, ctx)
        // A wide glyph or a short sequence of them is scaled down to fit.
        let limit = side * 0.94
        if bounds.width > limit || bounds.height > limit, bounds.width > 0, bounds.height > 0 {
            fontSize *= min(limit / bounds.width, limit / bounds.height)
            line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black]))
            bounds = CTLineGetImageBounds(line, ctx)
        }
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        ctx.textPosition = CGPoint(x: (side - bounds.width) / 2 - bounds.minX, y: (side - bounds.height) / 2 - bounds.minY)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }

    /// Finder icons, SF Symbols and glyphs. Symbols come back as an alpha mask (drawn in the row's text colour).
    public nonisolated static let systemRenderer: Renderer = { icon, px in
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: px, height: px)
        let image: NSImage
        var target = rect
        switch icon {
        case .none:
            return nil
        case .glyph(let text):
            return IconCache.glyphImage(text, pixels: px)
        case .tile(let tile):
            return TileDrawing.rowImage(tile, pixels: px)
        case .fileIcon(let path):
            // Some system apps are symlinks; the link itself would get an alias badge. The link is
            // only followed into system or application folders, never into a user folder.
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            let follow = resolved.hasPrefix("/System/") || resolved.hasPrefix("/Applications/")
            image = NSWorkspace.shared.icon(forFile: follow ? resolved : path)
        case .symbol(let name):
            // DESIGN 2.3: 16 pt in the 32 pt box, Regular, Medium scale.
            let config = NSImage.SymbolConfiguration(pointSize: CGFloat(px) * 0.5, weight: .regular, scale: .medium)
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { return nil }
            image = symbol
            // Centred at its own size, never fitted (R5): every symbol at the same point size.
            let s = symbol.size
            target = CGRect(x: ((CGFloat(px) - s.width) / 2).rounded(), y: ((CGFloat(px) - s.height) / 2).rounded(),
                            width: s.width, height: s.height)
        }
        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}

public extension ItemIcon {
    /// Symbols are drawn as a mask in the row's text colour. A glyph may be one too (a plain
    /// character) or not (a colour emoji): that is known only once it is drawn, so ask
    /// `IconCache.isTemplate(_:)` for an icon that may be a glyph.
    var isTemplate: Bool { if case .symbol = self { return true } else { return false } }
    /// A search engine's generated tile (drawn with a hairline edge in rows).
    var isTile: Bool { if case .tile = self { return true } else { return false } }
}
