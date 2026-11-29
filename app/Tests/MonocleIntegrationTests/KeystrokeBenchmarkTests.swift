import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleFiles
@testable import MonocleLearning
@testable import MonocleProjects
@testable import MonocleShortcuts

typealias MonocleLearningRanker = LearnedRanker

/// What one keystroke of a plain application query costs in the whole pipeline with every
/// provider registered, against the same pipeline with the applications alone. Both run over
/// the same 215 made-up application names, in the same process, in alternation.
///
/// The test asserts only a loose ceiling (a debug build is several times slower than a
/// release one and the machine may be busy). The numbers it prints are the result:
///
///     swift test -c release -Xswiftc -enable-testing --filter KeystrokeBenchmarkTests
///
/// The figures of the last release run are in docs/ARCHITECTURE.md, section 11. A second
/// test does the same over a generated file index of about 60,000 entries (`FULL BENCH`).
@MainActor
final class KeystrokeBenchmarkTests: XCTestCase {
    /// Queries as they are typed, one key at a time.
    static let typed = ["safari", "chess", "term", "blue", "lock", "notes", "stu at"]

    private func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        return s.isEmpty ? 0 : s[s.count / 2]
    }

    func testKeystrokeCostWithEveryProviderRegistered() async {
        let everything = await AppHarness()
        let appsOnly = await AppHarness(only: ["Apps"])
        defer { everything.remove(); appsOnly.remove() }
        // Instant Send's explainer row and held answer answer only after a hold.
        XCTAssertEqual(everything.registrar.providers.count, 14)
        XCTAssertEqual(appsOnly.registrar.providers.count, 1)

        var keys: [String] = []
        for word in Self.typed { for n in 1...word.count { keys.append(String(word.prefix(n))) } }

        // Both see the same applications on row 0 for these texts, so the comparison is like for like.
        for key in keys where !key.hasSuffix(" ") {
            XCTAssertEqual(everything.rows(key).first { $0.item.kind == .app }?.item.id,
                           appsOnly.rows(key).first?.item.id, key)
        }

        // A debug build is some 80 times slower here (the kits are not optimised): fewer runs, same table.
        #if DEBUG
        let rounds = 30
        #else
        let rounds = 400
        #endif
        var all: [String: [Double]] = [:], apps: [String: [Double]] = [:]
        for round in 0..<(rounds + 20) {
            for key in keys {
                // Alternate which pipeline goes first, so neither always runs on a warmer cache.
                let first = round % 2 == 0
                var a = 0.0, b = 0.0
                for pass in 0..<2 {
                    let useAll = (pass == 0) == first
                    let t0 = DispatchTime.now().uptimeNanoseconds
                    if useAll { everything.pipeline.setQuery(key) } else { appsOnly.pipeline.setQuery(key) }
                    let micros = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000
                    if useAll { a = micros } else { b = micros }
                }
                if round >= 20 {          // the first rounds warm up
                    all[key, default: []].append(a)
                    apps[key, default: []].append(b)
                }
            }
        }

        var allMedians: [Double] = [], appsMedians: [Double] = []
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        print("KEYSTROKE BENCH (\(build) build, \(fixtureAppNames.count) applications, \(rounds) runs per key, microseconds, median)")
        print("KEYSTROKE BENCH  key        apps only   all providers   added   rows")
        for key in keys {
            let a = median(all[key]!), b = median(apps[key]!)
            allMedians.append(a)
            appsMedians.append(b)
            let rows = everything.rows(key).count
            print(String(format: "KEYSTROKE BENCH  %-10@ %9.1f   %13.1f   %5.1f   %4d", "\"\(key)\"" as NSString, b, a, a - b, rows))
        }
        let a = median(allMedians), b = median(appsMedians)
        let worst = zip(allMedians, appsMedians).map { $0 - $1 }.max() ?? 0
        print(String(format: "KEYSTROKE BENCH  median key: apps only %.1f, all providers %.1f, added %.1f; largest added on one key %.1f; slowest key with all providers %.1f",
                     b, a, a - b, worst, allMedians.max() ?? 0))

        // Loose ceilings only. SPEC 3 gives the engine 1 ms and the whole keystroke 4 ms; the release
        // limits below are a quarter of the first. A debug build is only checked for not hanging.
        #if DEBUG
        let slowestLimit = 50_000.0, addedLimit = 25_000.0
        #else
        let slowestLimit = 250.0, addedLimit = 125.0
        #endif
        XCTAssertLessThan(allMedians.max() ?? 0, slowestLimit, "microseconds for the slowest plain keystroke with every provider")
        XCTAssertLessThan(a - b, addedLimit, "microseconds the other providers add to a plain application keystroke")
    }

    // MARK: With a file index of real size

    nonisolated static let words = ["report", "budget", "invoice", "summary", "notes", "draft", "photo", "holiday", "contract", "minutes",
                        "readme", "design", "proposal", "receipt", "letter", "agenda", "review", "plan", "sketch", "backup",
                        "export", "meeting", "travel", "taxes", "project", "archive", "slides", "manual", "chapter", "figure"]
    nonisolated static let extensions = ["txt", "pdf", "png", "md", "docx", "xlsx", "jpg", "key", "csv", "json"]

    /// `folders` folders of `filesPerFolder` empty files under `root`, with names made of everyday
    /// words in the four shapes file names come in. Returns how many entries were made.
    /// Repositories (a folder with a ".git" in it) under `relative`, named like the generated
    /// folders, so the projects provider has rows to match.
    /// None is called "report…": the bench checks that "report" finds a file or a folder.
    static func makeRepositories(_ count: Int, under relative: String, in home: FixtureHome) {
        let w = words.filter { $0 != "report" }
        for i in 0..<count { home.file("\(relative)/\(w[(i * 5) % w.count])-repo-\(i)/.git/HEAD") }
    }

    /// A Shortcuts library of `count` entries, as a big one is (the bench's rows must not be an
    /// empty provider's). None is called "Report…".
    static func shortcutsLibrary(_ count: Int) -> [ShortcutEntry] {
        let w = words.filter { $0 != "report" }     // as for the repositories
        return (0..<count).map { i in
            ShortcutEntry(name: "\(w[i % w.count].capitalized) \(w[(i * 7 + 3) % w.count]) \(i)",
                          identifier: String(format: "00000000-0000-4000-8000-%012d", i))
        }
    }

    /// Fills the projects and shortcuts providers and checks they have rows.
    private func fillWave6Providers(_ h: AppHarness, repositories: Int, file: StaticString = #filePath, line: UInt = #line) async {
        h.shortcuts?.install(Self.shortcutsLibrary(200))
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }    // the projects' rebuild
        XCTAssertGreaterThanOrEqual(h.projects?.items.count ?? 0, repositories, "projects with rows", file: file, line: line)
        XCTAssertEqual(h.shortcuts?.shortcuts.count, 200, "shortcuts with rows", file: file, line: line)
    }

    nonisolated static func generate(root: String, folders: Int, filesPerFolder: Int, seed: Int) -> Int {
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

    private func percentile(_ sorted: [Double], _ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }

    /// One keystroke through the whole pipeline with EVERY provider registered and a file index
    /// of the size of a real home folder (about 60,000 generated entries in the temporary
    /// directory): applications, running apps, files, calculator, web searches, clipboard
    /// history, emoji, system commands, settings panes, the assistants, and the learning ranker.
    /// Typed a key at a time. Prints the median and the worst; a release build is held to
    /// SPEC 3's keystroke budget.
    func testKeystrokeCostWithEverythingAndASixtyThousandEntryFileIndex() async throws {
        #if DEBUG
        let runs = 4, build = "debug"
        #else
        let runs = 200, build = "release"
        #endif
        var made = 0
        let h = await AppHarness(makeTree: { home in
            home.folder("Documents")
            home.folder("Downloads")
            made += Self.generate(root: home.canonical + "/Documents", folders: 2_000, filesPerFolder: 20, seed: 0)
            made += Self.generate(root: home.canonical + "/Downloads", folders: 1_000, filesPerFolder: 18, seed: 5)
            Self.makeRepositories(300, under: "Documents/Code", in: home)
            return ["~/Documents", "~/Downloads"]
        })
        defer { h.remove() }
        let files = try XCTUnwrap(h.files)
        XCTAssertEqual(h.registrar.providers.count, 14)
        await fillWave6Providers(h, repositories: 300)
        XCTAssertGreaterThan(files.entryCount, 59_000)
        XCTAssertTrue(h.pipeline.ranker is MonocleLearningRanker)

        // What somebody types, a key at a time: applications, files, one and two letters (which
        // match nearly everything), a sum, a web search, a command, the clipboard, an accent.
        let typed = ["safari", "report", "budget 20", "inv", "readme", "holiday.png", "meetingnotes", "r", "re", "a", "2+2*3",
                     "w cats", "lock", "clip me", "résumé", "zqx"]
        var keys: [String] = []
        for word in typed { for n in 1...word.count { keys.append(String(word.prefix(n))) } }
        // The rows are what they should be before anything is timed.
        XCTAssertEqual(h.top("safari")?.kind, .app)
        XCTAssertTrue([.file, .folder].contains(h.top("report")?.kind ?? .app), "a file or a folder called Report")
        XCTAssertEqual(h.rows("2+2*3").map(\.item.title), ["8"])

        var all: [Double] = [], byKey: [String: [Double]] = [:], providerShare: [Double] = []
        for round in 0..<(runs + 2) {
            for key in keys {
                let t0 = DispatchTime.now().uptimeNanoseconds
                h.pipeline.setQuery(key)
                let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
                if round >= 2 {                                   // the first rounds warm up
                    all.append(ms)
                    byKey[key, default: []].append(ms)
                    providerShare.append(h.pipeline.lastProviderSeconds * 1000)
                }
            }
        }
        all.sort()
        providerShare.sort()
        let medians = byKey.mapValues { median($0) }
        let slowest = medians.max { $0.value < $1.value }!
        let slowestSamples = byKey[slowest.key]!.sorted()
        print("FULL BENCH (\(build) build): \(h.registrar.providers.count) providers and the learning ranker, " +
              "\(fixtureAppNames.count) applications, \(files.entryCount) file entries (\(made) generated), " +
              "\(h.projects?.items.count ?? 0) projects, \(h.shortcuts?.shortcuts.count ?? 0) shortcuts, " +
              "\(keys.count) keystrokes x \(runs) runs = \(all.count) samples")
        print(String(format: "FULL BENCH  whole pipeline per keystroke: median %.3f ms, p99 %.3f ms, worst %.3f ms",
                     median(all), percentile(all, 0.99), all.last ?? 0))
        print(String(format: "FULL BENCH  of which inside the providers: median %.3f ms, p99 %.3f ms",
                     median(providerShare), percentile(providerShare, 0.99)))
        print(String(format: "FULL BENCH  slowest key \"%@\": median %.3f ms, p99 %.3f ms, worst %.3f ms", slowest.key as NSString,
                     slowest.value, percentile(slowestSamples, 0.99), slowestSamples.last ?? 0))
        for key in ["s", "sa", "safari", "r", "re", "report", "b", "budget 20", "2+2*3", "w cats", "clip me", "résumé", "zqx"] {
            guard let samples = byKey[key]?.sorted() else { continue }
            print(String(format: "FULL BENCH    %-12@ median %.3f ms  p99 %.3f ms  worst %.3f ms  rows %d", "\"\(key)\"" as NSString,
                         median(samples), percentile(samples, 0.99), samples.last ?? 0, h.rows(key).count))
        }
        // Where the time goes on the slowest key: each provider asked by itself.
        var shares: [String] = []
        for provider in h.registrar.providers {
            var out: [Candidate] = []
            var times: [Double] = []
            for _ in 0..<max(runs / 4, 3) {
                out.removeAll(keepingCapacity: true)
                let t0 = DispatchTime.now().uptimeNanoseconds
                provider.query(Query(raw: slowest.key, text: slowest.key), into: &out)
                times.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
            }
            shares.append(String(format: "%@ %.3f", provider.id.rawValue, median(times)))
        }
        print("FULL BENCH  providers alone on \"\(slowest.key)\" (ms, median): " + shares.joined(separator: ", "))

        // SPEC 3: a keystroke has 4 ms at the median and 8 ms at p99 until the results are
        // committed, drawing included. The pipeline's share is held to half of each in a release
        // build; a debug build (the kits are not optimised) is only checked for not hanging.
        #if DEBUG
        XCTAssertLessThan(median(all), 500, "milliseconds per keystroke (debug build)")
        #else
        XCTAssertLessThan(median(all), 2, "milliseconds per keystroke at the median")
        XCTAssertLessThan(percentile(all, 0.99), 4, "milliseconds per keystroke at p99")
        #endif
    }

    /// Where the added time goes: each provider's own `query(_:into:)` for plain texts, asked
    /// directly (no routing, no sort). Printed; only a loose ceiling is asserted.
    func testCostOfEachProviderOnAPlainKeystroke() async {
        let h = await AppHarness(makeTree: { home in
            home.makeStandardTree(now: AppHarness.now)
            Self.makeRepositories(200, under: "Projects/Code", in: home)
            return FixtureHome.standardFolders
        })
        defer { h.remove() }
        await fillWave6Providers(h, repositories: 200)
        #if DEBUG
        let runs = 60, limit = 50_000.0
        #else
        let runs = 600, limit = 250.0
        #endif
        let keys = ["s", "sa", "saf", "safari", "stu a"]
        print("PROVIDER BENCH (microseconds per query, median of \(runs)); keys: " + keys.map { "\"\($0)\"" }.joined(separator: " "))
        for provider in h.registrar.providers {
            var cells: [String] = []
            for key in keys {
                let query = Query(raw: key, text: key)
                var out: [Candidate] = []
                out.reserveCapacity(64)
                var times: [Double] = []
                times.reserveCapacity(runs)
                for _ in 0..<runs {
                    out.removeAll(keepingCapacity: true)
                    let t0 = DispatchTime.now().uptimeNanoseconds
                    provider.query(query, into: &out)
                    times.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000)
                }
                let m = median(times)
                cells.append(String(format: "%6.2f", m))
                XCTAssertLessThan(m, limit, "\(provider.id) on \"\(key)\"")
            }
            print("PROVIDER BENCH  " + provider.id.rawValue.padding(toLength: 14, withPad: " ", startingAt: 0) + cells.joined(separator: "  "))
        }
    }
}
