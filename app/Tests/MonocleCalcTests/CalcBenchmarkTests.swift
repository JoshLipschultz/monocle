import XCTest
import MonocleCore
import MonocleTestSupport
import CalcKit
@testable import MonocleCalc

/// What one keystroke costs in this provider. Prints the figures quoted in `CalcProvider`'s
/// documentation (run with `-c release` for those) and asserts only a loose ceiling that a
/// debug build on a busy machine still meets.
@MainActor
final class CalcBenchmarkTests: XCTestCase {
    private func medianNanoseconds(batches: Int = 200, perBatch: Int = 100, _ body: () -> Void) -> Double {
        for _ in 0..<perBatch { body() }
        var samples: [Double] = []
        samples.reserveCapacity(batches)
        for _ in 0..<batches {
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<perBatch { body() }
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / Double(perBatch))
        }
        samples.sort()
        return samples[samples.count / 2]
    }

    func testPerKeystrokeCost() {
        let f = CalcFixture(); defer { f.tearDown() }
        var table: [String: Double] = ["USD": 1]
        for a in "ABCDEFGHIJKLM".unicodeScalars { for b in "NOPQRSTUVWXYZ".unicodeScalars { table["\(a)\(b)X"] = 1.5 } }
        table["EUR"] = 0.9235
        XCTAssertEqual(table.count, 171)
        f.registrar.provide(CurrencyRateSource.self, FakeRates(table))

        var rows: [Candidate] = []
        rows.reserveCapacity(4)
        let cases: [(String, Int)] = [("safari", 0), ("2+2", 1), ("1,234.5 * 3 + 20%", 1), ("5 km in miles", 1), ("100 usd in eur", 1)]
        var report = "MonocleCalc per keystroke (provider.query, median):"
        for (typed, expected) in cases {
            let query = Query(raw: typed)
            rows.removeAll(keepingCapacity: true)
            f.provider.query(query, into: &rows)
            XCTAssertEqual(rows.count, expected, typed)
            let ns = medianNanoseconds {
                rows.removeAll(keepingCapacity: true)
                f.provider.query(query, into: &rows)
            }
            report += String(format: "\n  %@ %.2f µs", "\"\(typed)\"".padding(toLength: 22, withPad: " ", startingAt: 0), ns / 1000)
            XCTAssertLessThan(ns, 1_000_000, "\(typed): a keystroke in the calculator must stay far under a millisecond")
        }

        // The whole keystroke through the pipeline, typing a conversion one character at a time.
        let pipeline = f.pipeline()
        let typed = "100 usd in eur"
        let ns = medianNanoseconds(batches: 100, perBatch: 10) {
            var text = ""
            for ch in typed { text.append(ch); _ = pipeline.setQuery(text) }
        } / Double(typed.count)
        report += String(format: "\n  %@ %.2f µs per key", "pipeline, typing it".padding(toLength: 22, withPad: " ", startingAt: 0), ns / 1000)
        XCTAssertLessThan(ns, 1_000_000)
        print(report)
    }
}
