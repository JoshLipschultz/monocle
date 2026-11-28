import XCTest
import CalcKit

/// Measures the per-keystroke cost. Prints figures; asserts only a very
/// loose ceiling so a pathological regression is caught without flakiness.
final class BenchmarkTests: XCTestCase {
    private func nanosPerCall(_ iterations: Int, _ body: () -> Void) -> Double {
        for _ in 0..<(iterations / 10) { body() }  // warm up
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for _ in 0..<iterations { body() }
        }
        let c = elapsed.components
        return (Double(c.seconds) * 1e9 + Double(c.attoseconds) / 1e9) / Double(iterations)
    }

    func testPerKeystrokeCost() {
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        var sink = 0
        let detector = ["safari", "google chrome", "photoshop 2024", "2+2", "5 km in miles"]
        for q in detector {
            let ns = nanosPerCall(200_000) { if Calculator.looksLikeMath(q) { sink &+= 1 } }
            print("BENCH [\(build)] looksLikeMath(\"\(q)\"): \(String(format: "%.0f", ns)) ns")
            XCTAssertLessThan(ns, 100_000)
        }
        let evaluate = ["safari", "2+2", "1,234.5 * 3 + 20%", "(1+2)*3^2/sqrt(16)", "5 km in miles",
                        "72 f to c", "100 usd in eur", "2+3*", "max(3, min(10, 2pi), round(2.567, 2)) + 1e3",
                        String(repeating: "1+1*max(2,", count: 23) + "5"]
        for q in evaluate {
            let ns = nanosPerCall(20_000) { if en.evaluate(q) != nil { sink &+= 1 } }
            print("BENCH [\(build)] evaluate(\"\(q)\"): \(String(format: "%.2f", ns / 1000)) µs")
            XCTAssertLessThan(ns, 1_000_000)  // 1 ms: a quarter of the spec's whole keystroke budget
        }
        XCTAssertGreaterThan(sink, 0)
    }
}
