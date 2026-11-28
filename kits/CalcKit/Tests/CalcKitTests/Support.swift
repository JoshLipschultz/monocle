import XCTest
import CalcKit

func dec(_ s: String) -> Decimal { Decimal(string: s)! }

let testRates = FixedRates(base: "EUR", perBase: ["USD": dec("1.25"), "GBP": dec("0.8"), "JPY": 160])

let en = Calculator(rates: testRates)
let de = Calculator(format: NumberFormat(decimalSeparator: ",", groupingSeparator: "."), rates: testRates)
let fr = Calculator(format: NumberFormat(decimalSeparator: ",", groupingSeparator: "\u{202F}"), rates: testRates)
let ch = Calculator(format: NumberFormat(decimalSeparator: ".", groupingSeparator: "\u{2019}"), rates: testRates)

/// Asserts the display string of each query; nil means "no answer".
func expect(_ cases: [(String, String?)], file: StaticString = #filePath, line: UInt = #line) {
    expect(en, cases, file: file, line: line)
}

func expect(_ calc: Calculator, _ cases: [(String, String?)], file: StaticString = #filePath, line: UInt = #line) {
    for (query, want) in cases {
        XCTAssertEqual(calc.evaluate(query)?.display, want, "query: \(query)", file: file, line: line)
    }
}

/// A rate provider that answers with whatever it is told to, however wrong.
struct StubRates: RateProvider {
    var answer: Decimal?
    func isCurrency(_ code: String) -> Bool { true }
    func rate(from: String, to: String) -> Decimal? { answer }
}

/// Deterministic generator so fuzz failures reproduce.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - Stack measurement (written by the adversarial review, shared here)

/// A rate provider that records how deep the stack is when the parser asks
/// it about a currency code. The parser calls `isCurrency` from its innermost
/// frame when it meets "usd 5", so this is a lower bound on the stack the
/// parser needs for the query.
final class StackProbe: RateProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var lowest: UInt = .max

    func isCurrency(_ code: String) -> Bool {
        var marker: UInt8 = 0
        let address = withUnsafeMutablePointer(to: &marker) { UInt(bitPattern: $0) }
        lock.lock()
        lowest = min(lowest, address)
        lock.unlock()
        return true
    }

    func rate(from: String, to: String) -> Decimal? { 1 }

    var deepest: UInt {
        lock.lock()
        defer { lock.unlock() }
        return lowest
    }
}

final class ResultBox: @unchecked Sendable {
    var bytes: Int?
}

/// Stack bytes between the thread's entry frame and the parser's innermost
/// frame while evaluating `query`, measured on a 64 MB thread so that the
/// measurement itself cannot overflow. Nil when the probe was never reached.
func parserStackBytes(for query: String) -> Int? {
    let probe = StackProbe()
    let box = ResultBox()
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        var top: UInt8 = 0
        let topAddress = withUnsafeMutablePointer(to: &top) { UInt(bitPattern: $0) }
        _ = Calculator(rates: probe).evaluate(query)
        let deepest = probe.deepest
        if deepest != .max, deepest <= topAddress { box.bytes = Int(topAddress - deepest) }
        done.signal()
    }
    thread.stackSize = 64 << 20
    thread.start()
    done.wait()
    return box.bytes
}

