import XCTest
import MonocleCore
import MonocleTestSupport

/// What one keystroke of a plain application query costs in the whole pipeline with every
/// provider registered, against the same pipeline with the applications alone. Both run over
/// the same 215 made-up application names, in the same process, in alternation.
///
/// The test asserts only a loose ceiling (a debug build is several times slower than a
/// release one and the machine may be busy). The numbers it prints are the result:
///
///     swift test -c release -Xswiftc -enable-testing --filter KeystrokeBenchmarkTests
///
/// The figures of the last release run are in docs/ARCHITECTURE.md, section 11.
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
        XCTAssertEqual(everything.registrar.providers.count, 7)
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

    /// Where the added time goes: each provider's own `query(_:into:)` for plain texts, asked
    /// directly (no routing, no sort). Printed; only a loose ceiling is asserted.
    func testCostOfEachProviderOnAPlainKeystroke() async {
        let h = await AppHarness()
        defer { h.remove() }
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
