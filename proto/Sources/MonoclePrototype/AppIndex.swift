import AppKit

struct AppEntry: Sendable {
    let name: String
    let path: String
}

enum AppIndex {
    /// The only folders this prototype lists. Nothing under Desktop, Documents,
    /// Downloads, Pictures or Movies is touched, so no privacy prompt is raised.
    static var folders: [String] {
        [
            "/Applications", "/Applications/Utilities",
            "/System/Applications", "/System/Applications/Utilities",
            NSHomeDirectory() + "/Applications",
        ]
    }

    /// Top-level .app bundles of the allowed folders, sorted by name (id = index).
    static func scan() -> [AppEntry] {
        let fm = FileManager.default
        var seen = Set<String>()
        var out: [AppEntry] = []
        for dir in folders {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            // Dot-prefixed bundles are hidden helpers (a virtual-device manager, say), not apps to offer.
            for item in items where item.hasSuffix(".app") && !item.hasPrefix(".") {
                let path = dir + "/" + item
                guard seen.insert(path).inserted else { continue }
                var name = fm.displayName(atPath: path)
                if name.hasSuffix(".app") { name.removeLast(4) }
                out.append(AppEntry(name: name, path: path))
            }
        }
        out.sort {
            let c = $0.name.localizedCaseInsensitiveCompare($1.name)
            return c == .orderedSame ? $0.path < $1.path : c == .orderedAscending
        }
        return out
    }
}

/// CGImage is immutable; the box lets a finished bitmap cross from the render queue to the main actor.
private struct ImageBatch: @unchecked Sendable {
    var start: Int
    var images: [CGImage?]
}

/// App icons pre-rendered to bitmaps at the row's pixel size on a background queue.
/// The keystroke path only reads `images`; a row whose bitmap is not ready shows the
/// theme's placeholder.
@MainActor
final class IconCache {
    private(set) var images: [CGImage?] = []
    private(set) var pixelSize = 0
    private(set) var isComplete = false
    private(set) var lastRenderMs = 0.0
    private var generation = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Called on the main actor after each batch lands.
    var onUpdate: (() -> Void)?

    func prepare(apps: [AppEntry], pixelSize: Int) {
        guard pixelSize != self.pixelSize || images.count != apps.count else { return }
        self.pixelSize = pixelSize
        generation += 1
        isComplete = false
        images = [CGImage?](repeating: nil, count: apps.count)
        let gen = generation
        let started = nowSeconds()
        DispatchQueue.global(qos: .userInitiated).async {
            let batchSize = 24
            var start = 0
            while start < apps.count {
                let end = min(start + batchSize, apps.count)
                let batch = ImageBatch(start: start, images: apps[start..<end].map {
                    IconCache.render(path: $0.path, pixelSize: pixelSize)
                })
                DispatchQueue.main.async { self.store(batch, generation: gen) }
                start = end
            }
            DispatchQueue.main.async { self.finish(generation: gen, started: started) }
        }
    }

    private func store(_ batch: ImageBatch, generation gen: Int) {
        guard gen == generation else { return }
        for (i, img) in batch.images.enumerated() { images[batch.start + i] = img }
        onUpdate?()
    }

    private func finish(generation gen: Int, started: Double) {
        guard gen == generation else { return }
        isComplete = true
        lastRenderMs = (nowSeconds() - started) * 1000
        let w = waiters
        waiters.removeAll()
        for c in w { c.resume() }
    }

    func waitUntilComplete() async {
        if isComplete { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private nonisolated static func render(path: String, pixelSize: Int) -> CGImage? {
        // Some system apps are symlinks (Safari); the link itself would get an alias badge.
        // The link is only followed into system or application folders, never a user folder.
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let follow = resolved.hasPrefix("/System/") || resolved.hasPrefix("/Applications/")
        let icon = NSWorkspace.shared.icon(forFile: follow ? resolved : path)
        guard let ctx = CGContext(data: nil, width: pixelSize, height: pixelSize, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize)
        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}
