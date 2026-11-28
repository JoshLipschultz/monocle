import XCTest
@testable import ClipboardKit

/// Measurements only: numbers are printed, thresholds are deliberately loose
/// (they exist to catch an accidental O(n²), not to certify a latency budget).
final class BenchmarkTests: KitTestCase {
    func measureNanos(_ name: String, iterations: Int, _ body: () -> Void) -> Double {
        let clock = ContinuousClock()
        var best = Double.infinity
        for _ in 0..<5 {
            let d = clock.measure { for _ in 0..<iterations { body() } }
            let ns = Double(d.components.seconds) * 1e9 + Double(d.components.attoseconds) / 1e9
            best = min(best, ns / Double(iterations))
        }
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        print(String(format: "BENCH %@ [%@]: %.0f ns/op", name, build, best))
        return best
    }

    func testBenchmarks() {
        let h = makeHistory(ClipboardConfiguration(maxItems: 200))
        let paragraph = String(repeating: "The quick brown fox jumps over the lazy dog.\n", count: 6)
        for i in 0..<200 {
            _ = h.add(.text("\(i) \(paragraph)"), sourceApp: SourceApp(bundleID: "com.example.app", name: "App"))
            clock.advance(1)
        }
        XCTAssertEqual(h.count, 200)

        // Per keystroke: fetching the list.
        var sink = 0
        let read = measureNanos("items (200 items, per keystroke read)", iterations: 20_000) { sink &+= h.items.count }
        // Per keystroke: a naive scan of every title, as a host matcher would do.
        let scan = measureNanos("scan 200 titles for a substring", iterations: 200) {
            for item in h.items where item.title.utf8.contains(0x7A) { sink &+= 1 }
        }
        let pinned = measureNanos("itemsPinnedFirst (200 items)", iterations: 2_000) { sink &+= h.itemsPinnedFirst().count }
        // Per poll tick.
        let prune = measureNanos("prune, nothing to remove (per poll tick)", iterations: 20_000) { sink &+= h.prune() }
        // Per copy event.
        let megabyte = String(repeating: paragraph, count: 4000)
        let title = measureNanos("title from 1 MB text", iterations: 2_000) {
            sink &+= ClipboardTitle.make(from: megabyte, limit: 100).utf8.count
        }
        let pb = FakePasteboard()
        pb.copy(text: paragraph, extra: [(PasteboardType.rtf, Data(count: 4096))])
        let config = ClipboardConfiguration()
        let evaluate = measureNanos("capture rules on 270 B rich text", iterations: 2_000) {
            if case .capture = ClipboardCapture.evaluate(pb, sourceApp: SourceApp(bundleID: "com.example.app"), configuration: config) { sink &+= 1 }
        }
        pb.copy(text: "pw", extra: [pb.marker(PasteboardType.concealed)])
        let concealed = measureNanos("capture rules, concealed item", iterations: 20_000) {
            if case .skipped = ClipboardCapture.evaluate(pb, sourceApp: nil, configuration: config) { sink &+= 1 }
        }
        var n = 0
        let add = measureNanos("add new item incl. atomic index write (200 items)", iterations: 20) {
            n += 1
            _ = h.add(.text("fresh item \(n)"), sourceApp: nil)
        }
        let recopy = measureNanos("re-copy existing item incl. index write", iterations: 20) {
            _ = h.add(.text("fresh item 1"), sourceApp: nil)
        }
        // A large blob write must not stall a concurrent per-keystroke read.
        let bigImage = Data(count: 8_000_000)
        let bigAdd = measureNanos("add 8 MB image blob (hash + write + fsync)", iterations: 1) {
            n += 1
            var data = bigImage
            data[0] = UInt8(truncatingIfNeeded: n)
            _ = h.add(.image(data, type: PasteboardType.png), sourceApp: nil)
        }
        let worst = LockedDouble()
        let stop = LockedDouble()
        let reader = Thread {
            let c = ContinuousClock()
            while stop.value == 0 {
                let d = c.measure { _ = h.items.count }
                worst.max(Double(d.components.attoseconds) / 1e9 + Double(d.components.seconds) * 1e9)
            }
            stop.max(2)
        }
        reader.start()
        for i in 0..<5 {
            var data = bigImage
            data[1] = UInt8(i + 1)
            _ = h.add(.image(data, type: PasteboardType.png), sourceApp: nil)
        }
        stop.max(1)
        while stop.value < 2 { usleep(1000) }
        print(String(format: "BENCH worst `items` read while 8 MB blobs are being added: %.0f ns", worst.value))
        XCTAssertLessThan(bigAdd, 5_000_000_000)
        let reload = measureNanos("open history (200 items)", iterations: 5) { sink &+= self.makeHistory().count }
        let hash = measureNanos("FNV hash of 1 MB", iterations: 5) { sink &+= Int(truncatingIfNeeded: FNV.hash(megabyte.utf8, seed: 1)) }
        XCTAssertNotEqual(sink, -1)

        // Loose sanity bounds (debug build, loaded machine).
        XCTAssertLessThan(read, 100_000)
        XCTAssertLessThan(scan, 20_000_000)
        XCTAssertLessThan(pinned, 5_000_000)
        XCTAssertLessThan(prune, 1_000_000)
        XCTAssertLessThan(title, 5_000_000)
        XCTAssertLessThan(evaluate, 5_000_000)
        XCTAssertLessThan(concealed, 1_000_000)
        XCTAssertLessThan(add, 500_000_000)
        XCTAssertLessThan(recopy, 500_000_000)
        XCTAssertLessThan(reload, 2_000_000_000)
        XCTAssertLessThan(hash, 2_000_000_000)
    }
}

final class LockedDouble: @unchecked Sendable {
    private let lock = NSLock()
    private var v = 0.0
    var value: Double { lock.withLock { v } }
    func max(_ x: Double) { lock.withLock { v = Swift.max(v, x) } }
}
