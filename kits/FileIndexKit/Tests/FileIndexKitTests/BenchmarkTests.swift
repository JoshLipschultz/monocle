import Foundation
import XCTest
@testable import FileIndexKit

/// Measurements, not assertions on speed: the numbers are printed (search the test output for
/// "[bench]") and only sanity-checked. README.md quotes a release-build run.
final class BenchmarkTests: XCTestCase {
    nonisolated(unsafe) static var tree: TempDir?
    nonisolated(unsafe) static var created = 0

    override class func setUp() {
        let t = TempDir("bench")
        let ms = measureMilliseconds { created = generateTree(at: t.path, targetEntries: 60_000) }
        // Some excluded content so the rules have work to do.
        for i in 0..<40 {
            t.file("dir-extra-\(i)/node_modules/pkg/index.js")
            t.file("dir-extra-\(i)/.git/HEAD")
            t.file("dir-extra-\(i)/Thing.app/Contents/Info.plist")
        }
        print("[bench] generated \(created) entries in \(Int(ms)) ms at \(t.path)")
        tree = t
    }

    override class func tearDown() { tree = nil }

    static var configuration: String {
        #if DEBUG
        return "debug"
        #else
        return "release"
        #endif
    }

    func testCrawlStrategies() {
        let root = Self.tree!.path
        var medians: [CrawlStrategy: Double] = [:]
        var counts: [CrawlStrategy: Int] = [:]
        for rules in [("standard rules", ExclusionRules.standard), ("no rules", ExclusionRules.none)] {
            for strategy in CrawlStrategy.allCases {
                _ = Crawler.crawl(root: root, rules: rules.1, strategy: strategy) // warm the cache
                var times: [Double] = []
                var count = 0
                for _ in 0..<7 {
                    times.append(measureMilliseconds { count = Crawler.crawl(root: root, rules: rules.1, strategy: strategy).count })
                }
                print(String(format: "[bench] crawl %@ %@ (%@): %d entries, median %.1f ms, min %.1f ms",
                             strategy.rawValue, rules.0, Self.configuration, count, median(times), times.min()!))
                if rules.0 == "standard rules" { medians[strategy] = median(times); counts[strategy] = count }
            }
        }
        XCTAssertEqual(counts[.bulk], counts[.fts])
        XCTAssertGreaterThanOrEqual(counts[.bulk] ?? 0, 60_000)
    }

    func testIndexCrawlRescanAndSnapshot() throws {
        let root = Self.tree!.path
        let storage = InMemorySnapshotStorage()
        var options = FileIndex.Options()
        options.snapshotSaveDelay = nil

        // First crawl through the whole pipeline: walk, table build, change feed.
        var crawl: [Double] = []
        var count = 0
        for _ in 0..<5 {
            let index = FileIndex(configuration: IndexConfiguration(roots: [RootConfiguration(path: root)]), storage: nil, eventSource: nil, options: options)
            let recorder = CountingConsumer()
            index.consumer = recorder
            crawl.append(measureMilliseconds { index.start(); index.waitUntilIdle() })
            count = index.statuses[0].entryCount
            XCTAssertEqual(recorder.added, count + 1)
            index.stop()
        }
        print(String(format: "[bench] FileIndex first crawl (%@): %d entries, median %.1f ms", Self.configuration, count, median(crawl)))

        let index = FileIndex(configuration: IndexConfiguration(roots: [RootConfiguration(path: root)]), storage: storage, eventSource: nil, options: options)
        index.start(); index.waitUntilIdle()
        var rescan: [Double] = []
        for _ in 0..<5 { rescan.append(measureMilliseconds { index.rescan(); index.waitUntilIdle() }) }
        print(String(format: "[bench] FileIndex rescan, nothing changed (%@): median %.1f ms", Self.configuration, median(rescan)))

        var save: [Double] = []
        for _ in 0..<7 { save.append(measureMilliseconds { index.saveSnapshot() }) }
        let bytes = storage.load()!.count
        let memory = index.withView { v in (v.nameArenaByteCount, v.idUpperBound) }
        index.stop()
        print(String(format: "[bench] snapshot encode (%@): %d bytes (%.1f bytes/entry, names %d bytes), median %.2f ms",
                     Self.configuration, bytes, Double(bytes) / Double(count + 1), memory.0, median(save)))

        // Decode from memory, and the full relaunch path from a file (read + decode + rebuild + feed).
        let data = storage.load()!
        var decode: [Double] = []
        for _ in 0..<7 { decode.append(measureMilliseconds { _ = try! SnapshotCodec.decode(data) }) }
        print(String(format: "[bench] snapshot decode + validate + rebuild lookup (%@): median %.2f ms", Self.configuration, median(decode)))

        let dir = TempDir("bench-snap")
        let disk = DirectorySnapshotStorage(directory: dir.url)
        try disk.save(data)
        var relaunch: [Double] = []
        for _ in 0..<5 {
            let source = FakeEventSource()
            // Make the stored history look current so the relaunch replays instead of scanning.
            let (table, meta) = try SnapshotCodec.decode(data)
            var m = meta
            m.roots[0].volumeUUID = source.uuid
            m.roots[0].lastEventID = source.eventID
            try disk.save(try SnapshotCodec.encode(table: table, meta: m))
            let again = FileIndex(configuration: IndexConfiguration(roots: [RootConfiguration(path: root)]), storage: disk, eventSource: source, options: options)
            let recorder = CountingConsumer()
            again.consumer = recorder
            relaunch.append(measureMilliseconds { again.start(); again.waitUntilIdle() })
            XCTAssertEqual(recorder.added, count + 1)
            XCTAssertEqual(again.statuses[0].state, .idle)
            XCTAssertEqual(again.statuses[0].entryCount, count)
            again.stop()
        }
        print(String(format: "[bench] relaunch from snapshot file, no crawl (%@): median %.2f ms", Self.configuration, median(relaunch)))
        XCTAssertGreaterThanOrEqual(count, 60_000)
    }

    func testEventApplicationCost() {
        let t = TempDir("bench-events")
        generateTree(at: t.path, targetEntries: 5_000)
        let source = FakeEventSource()
        var options = FileIndex.Options()
        options.snapshotSaveDelay = nil
        let index = FileIndex(configuration: IndexConfiguration(roots: [RootConfiguration(path: t.path)]), storage: nil, eventSource: source, options: options)
        index.start(); index.waitUntilIdle()
        // 1,000 new files in one directory of 1,000+, delivered as one batch.
        t.dir("inbox")
        for i in 0..<1_000 { t.file("inbox/new-\(i).txt") }
        let create = measureMilliseconds {
            source.send(t.path, (0..<1_000).map { (t.p("inbox/new-\($0).txt"), FileEventFlags.fileCreated, UInt64(0)) })
        }
        XCTAssertEqual(index.statuses[0].entryCount, 6_001)
        // 1,000 modify-only events (one lstat each), nothing actually changed.
        let modify = measureMilliseconds {
            source.send(t.path, (0..<1_000).map { (t.p("inbox/new-\($0).txt"), FileEventFlags.fileModified, UInt64(0)) })
        }
        // 10,000 events inside an excluded folder: filtered without touching the disk.
        let ignored = measureMilliseconds {
            source.send(t.path, (0..<10_000).map { (t.p("proj/.git/objects/\($0 % 256)/obj-\($0)"), FileEventFlags.fileCreated, UInt64(0)) })
        }
        index.stop()
        print(String(format: "[bench] events (%@): 1000 creates in one folder %.2f ms, 1000 modify-only %.2f ms, 10000 excluded-path events %.2f ms",
                     Self.configuration, create, modify, ignored))
    }

    func testSearchKeyCost() {
        var names: [[UInt8]] = []
        for i in 0..<60_000 {
            names.append(Array((i % 500 == 0 ? "Résumé \(i) – Übersicht.pdf" : "Report \(i) Final Draft.pdf").utf8))
        }
        var out: [UInt8] = []
        out.reserveCapacity(2_000_000)
        var times: [Double] = []
        for _ in 0..<7 {
            out.removeAll(keepingCapacity: true)
            times.append(measureMilliseconds {
                for n in names { n.withUnsafeBufferPointer { _ = SearchKey.append(nameBytes: $0, to: &out) } }
            })
        }
        print(String(format: "[bench] search key for 60000 names, 0.2%% non-ASCII (%@): median %.2f ms (%.0f ns/name)",
                     Self.configuration, median(times), median(times) * 1_000_000 / 60_000))
        XCTAssertGreaterThan(out.count, 60_000)
    }
}

final class CountingConsumer: FileIndexConsumer, @unchecked Sendable {
    private let lock = NSLock()
    private var _added = 0
    var added: Int { lock.lock(); defer { lock.unlock() }; return _added }
    func fileIndex(_ index: FileIndex, didApply batch: ChangeBatch, view: IndexView) {
        var n = 0
        for change in batch.changes { if case .added = change { n += 1 } }
        lock.lock(); _added += n; lock.unlock()
    }
}
