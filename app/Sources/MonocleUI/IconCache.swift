import AppKit
import MonocleCore

/// CGImage is immutable; the box lets finished bitmaps cross from the render queue to the main actor.
private struct RenderedBatch: @unchecked Sendable {
    var results: [(ItemIcon, Int, CGImage?)]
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
    private var inFlight = Set<Key>()
    private var insertionOrder: [Key] = []
    /// Misses of this turn of the main queue, sent to the render queue together.
    private var queuedMisses: [Key] = []
    private var missFlushScheduled = false
    private var updateScheduled = false
    public private(set) var pixelSize: Int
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
        failed.removeAll()
        insertionOrder.removeAll()
        prewarm(known)
    }

    /// Cached bitmap or nil. Never renders; a miss is noted at once (it counts
    /// in `pendingCount`) and all the misses of one pass over the visible rows
    /// go to the render queue as ONE request on the next turn of the main queue.
    public func image(for icon: ItemIcon) -> CGImage? {
        if case .none = icon { return nil }
        let key = Key(icon: icon, px: pixelSize)
        if let hit = cache[key] { return hit }
        if !failed.contains(key), inFlight.insert(key).inserted {
            queuedMisses.append(key)
            if !missFlushScheduled {
                missFlushScheduled = true
                DispatchQueue.main.async { MainActor.assumeIsolated { self.flushMisses() } }
            }
        }
        return nil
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
                let batch = RenderedBatch(results: fresh[start..<end].map { ($0.icon, $0.px, renderer($0.icon, $0.px)) })
                DispatchQueue.main.async { MainActor.assumeIsolated { self.store(batch) } }
                start = end
            }
        }
    }

    private func store(_ batch: RenderedBatch) {
        var changed = false
        for (icon, px, image) in batch.results {
            let key = Key(icon: icon, px: px)
            inFlight.remove(key)
            guard px == pixelSize else { continue }  // rendered for a size that is no longer shown
            if let image {
                cache[key] = image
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

    /// Finder icons and SF Symbols. Symbols come back as an alpha mask (drawn in the row's text colour).
    public static let systemRenderer: Renderer = { icon, px in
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
        case .fileIcon(let path):
            // Some system apps are symlinks; the link itself would get an alias badge. The link is
            // only followed into system or application folders, never into a user folder.
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            let follow = resolved.hasPrefix("/System/") || resolved.hasPrefix("/Applications/")
            image = NSWorkspace.shared.icon(forFile: follow ? resolved : path)
        case .symbol(let name):
            let config = NSImage.SymbolConfiguration(pointSize: CGFloat(px) * 0.55, weight: .regular)
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { return nil }
            image = symbol
            let s = symbol.size
            let fit = min(1, CGFloat(px) * 0.8 / max(s.width, s.height, 1))
            target = CGRect(x: (CGFloat(px) - s.width * fit) / 2, y: (CGFloat(px) - s.height * fit) / 2,
                            width: s.width * fit, height: s.height * fit)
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
    /// Symbols are drawn as a mask in the row's text colour.
    var isTemplate: Bool { if case .symbol = self { return true } else { return false } }
}
