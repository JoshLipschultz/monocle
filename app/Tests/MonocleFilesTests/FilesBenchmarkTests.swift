import XCTest
import FileIndexKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleFiles

/// The whole pipeline over a generated tree of about 60,000 entries in the temporary directory:
/// first crawl, one keystroke, a root taken out, a relaunch from the snapshot. The numbers are
/// printed (`[bench]`); what is asserted is correctness, plus one loose ceiling (the median keystroke) in a release build
/// (`swift test -c release -Xswiftc -enable-testing`), since a debug build is many times slower.
@MainActor
final class FilesBenchmarkTests: XCTestCase {
    static let words = ["report", "budget", "invoice", "summary", "notes", "draft", "photo", "holiday", "contract", "minutes",
                        "readme", "design", "proposal", "receipt", "letter", "agenda", "review", "plan", "sketch", "backup",
                        "export", "meeting", "travel", "taxes", "project", "archive", "slides", "manual", "chapter", "figure"]
    static let extensions = ["txt", "pdf", "png", "md", "docx", "xlsx", "jpg", "key", "csv", "json"]

    /// `folders` folders of `filesPerFolder` files under `root`, with names made of everyday words.
    static func generate(root: String, folders: Int, filesPerFolder: Int, seed: Int) -> Int {
        var made = 0
        let w = words, x = extensions
        for d in 0..<folders {
            let top = "\(w[(d + seed) % w.count].capitalized) \(2000 + d % 27)"
            let dir = "\(root)/\(top)/\(w[(d * 7 + seed) % w.count])-\(d)"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            made += d < 27 * w.count ? 2 : 1
            for i in 0..<filesPerFolder {
                let n = d * filesPerFolder + i
                let a = w[(n * 13 + seed) % w.count], b = w[(n / 3 + d) % w.count]
                let name: String
                switch n % 4 {
                case 0: name = "\(a)-\(b)-\(n % 97).\(x[n % x.count])"
                case 1: name = "\(a.capitalized) \(b.capitalized) \(2000 + n % 27).\(x[n % x.count])"
                case 2: name = "\(a)_\(b)_v\(n % 13).\(x[n % x.count])"
                default: name = "\(a.capitalized)\(b.capitalized)\(n % 211).\(x[n % x.count])"
                }
                let fd = open("\(dir)/\(name)", O_CREAT | O_WRONLY, 0o644)
                if fd >= 0 { close(fd); made += 1 }
            }
        }
        return made
    }

    private func milliseconds(_ ns: UInt64) -> String { String(format: "%.3f ms", Double(ns) / 1e6) }
    private func percentile(_ sorted: [UInt64], _ p: Double) -> UInt64 { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }

    func testSixtyThousandEntriesEndToEnd() async throws {
        #if DEBUG
        let runs = 5, build = "debug"
        #else
        let runs = 200, build = "release"
        #endif
        let home = TempHome("monocle-files-bench")
        home.folder("Documents")
        home.folder("Downloads")
        let t0 = DispatchTime.now().uptimeNanoseconds
        _ = FilesBenchmarkTests.generate(root: home.canonical + "/Documents", folders: 2_000, filesPerFolder: 20, seed: 0)
        _ = FilesBenchmarkTests.generate(root: home.canonical + "/Downloads", folders: 1_000, filesPerFolder: 18, seed: 5)
        print("[bench] build: \(build); tree generated in \(milliseconds(DispatchTime.now().uptimeNanoseconds - t0))")

        let f = FilesFixture(home: home, folders: ["~/Documents", "~/Downloads"], events: .fake)
        defer { f.cleanUp() }

        // First launch: crawl, then the feed applied on the main actor in slices.
        var t = DispatchTime.now().uptimeNanoseconds
        await f.start()
        let crawl = DispatchTime.now().uptimeNanoseconds - t
        let entries = f.provider.entryCount
        var stats = f.provider.applyStats
        XCTAssertGreaterThan(entries, 59_000)
        XCTAssertEqual(stats.operations, entries)
        print("[bench] entries: \(entries)")
        print("[bench] first crawl until queryable: \(milliseconds(crawl)); applied in \(stats.slices) slices, " +
              "\(milliseconds(stats.totalNanoseconds)) of main-thread time in all, longest slice \(milliseconds(stats.longestSliceNanoseconds))")

        // One keystroke: the files next to 215 applications, typed a letter at a time.
        let apps = FixtureProvider(id: "apps", kind: .app, names: (0..<215).map { "\(FilesBenchmarkTests.words[$0 % 30].capitalized) App \($0)" })
        let pipeline = QueryPipeline(providers: [apps, f.provider])
        let texts = ["report", "budget 20", "inv", "readme", "photo", "holiday.png", "a", "r", "zqx", "meetingnotes"]
        var all: [UInt64] = [], engineOnly: [UInt64] = []
        var worst: (text: String, p99: UInt64) = ("", 0)
        for text in texts {
            for end in 1...text.count {
                let typed = String(text.prefix(end))
                var samples: [UInt64] = []
                for _ in 0..<runs {
                    let s = DispatchTime.now().uptimeNanoseconds
                    _ = pipeline.setQuery(typed)
                    samples.append(DispatchTime.now().uptimeNanoseconds - s)
                    let e = DispatchTime.now().uptimeNanoseconds
                    _ = f.provider.matchCount(typed)
                    engineOnly.append(DispatchTime.now().uptimeNanoseconds - e)
                }
                samples.sort()
                all.append(contentsOf: samples)
                let p99 = percentile(samples, 0.99)
                if p99 > worst.p99 { worst = (typed, p99) }
            }
        }
        all.sort()
        engineOnly.sort()
        print("[bench] keystroke, whole pipeline (\(all.count) samples): median \(milliseconds(percentile(all, 0.5))), " +
              "p99 \(milliseconds(percentile(all, 0.99))), max \(milliseconds(all[all.count - 1])); slowest key \"\(worst.text)\" p99 \(milliseconds(worst.p99))")
        print("[bench] keystroke, engine alone: median \(milliseconds(percentile(engineOnly, 0.5))), p99 \(milliseconds(percentile(engineOnly, 0.99)))")
        for typed in ["r", "re", "report"] {
            var samples: [UInt64] = []
            for _ in 0..<runs {
                let s = DispatchTime.now().uptimeNanoseconds
                _ = pipeline.setQuery(typed)
                samples.append(DispatchTime.now().uptimeNanoseconds - s)
            }
            samples.sort()
            print("[bench]   \"\(typed)\": median \(milliseconds(percentile(samples, 0.5))), p99 \(milliseconds(percentile(samples, 0.99)))")
        }
        XCTAssertEqual(pipeline.setQuery("report").count, 50)
        XCTAssertEqual(pipeline.setQuery("report").first?.item.kind, .app)
        XCTAssertTrue(pipeline.setQuery("holiday.png").contains { $0.item.kind == .file })
        #if !DEBUG
        XCTAssertLessThan(percentile(all, 0.5), 2_000_000, "the median keystroke is over the 2 ms engine budget")
        #endif

        // A burst of live changes: 1,000 new files in one folder, one batch.
        let burst = home.canonical + "/Documents/Burst"
        try FileManager.default.createDirectory(atPath: burst, withIntermediateDirectories: true)
        for i in 0..<1_000 { close(open("\(burst)/arrival-\(i).txt", O_CREAT | O_WRONLY, 0o644)) }
        f.provider.resetApplyStats()
        t = DispatchTime.now().uptimeNanoseconds
        await f.send([(burst, [.itemCreated, .itemIsDir])])
        stats = f.provider.applyStats
        XCTAssertEqual(f.rows("arrival").count, 50)
        print("[bench] 1,000 files created at once: in the results after \(milliseconds(DispatchTime.now().uptimeNanoseconds - t)); " +
              "\(stats.slices) slices, longest \(milliseconds(stats.longestSliceNanoseconds))")

        // A folder taken out of the settings: two thirds of the index removed, which also makes
        // the engine rewrite its name arena once (the one step a slice cannot be cut inside).
        f.provider.resetApplyStats()
        t = DispatchTime.now().uptimeNanoseconds
        f.store.update { $0.indexedFolders = ["~/Downloads"] }
        await f.provider.settle()
        stats = f.provider.applyStats
        XCTAssertLessThan(f.provider.entryCount, entries - 40_000)
        XCTAssertEqual(f.rows("arrival").count, 0)
        print("[bench] folder removed (\(stats.operations) removals): \(milliseconds(DispatchTime.now().uptimeNanoseconds - t)); " +
              "\(stats.slices) slices, \(milliseconds(stats.totalNanoseconds)) in all, longest \(milliseconds(stats.longestSliceNanoseconds))")
        f.store.update { $0.indexedFolders = ["~/Downloads", "~/Documents"] }
        await f.provider.settle()
        XCTAssertEqual(f.provider.entryCount, entries + 1_001)

        // Quit and relaunch: the snapshot instead of a crawl.
        t = DispatchTime.now().uptimeNanoseconds
        f.quit()
        print("[bench] quit (stop the index, write the snapshot): \(milliseconds(DispatchTime.now().uptimeNanoseconds - t))")
        t = DispatchTime.now().uptimeNanoseconds
        await f.launch()
        let relaunch = DispatchTime.now().uptimeNanoseconds - t
        stats = f.provider.applyStats
        XCTAssertEqual(f.provider.entryCount, entries + 1_001)
        XCTAssertEqual(stats.snapshotOperations, entries + 1_001, "everything came from the snapshot")
        XCTAssertEqual(f.rows("report").count, 50)
        print("[bench] relaunch from the snapshot until queryable: \(milliseconds(relaunch)); " +
              "\(stats.slices) slices, \(milliseconds(stats.totalNanoseconds)) of main-thread time in all, longest slice \(milliseconds(stats.longestSliceNanoseconds))")
    }
}
