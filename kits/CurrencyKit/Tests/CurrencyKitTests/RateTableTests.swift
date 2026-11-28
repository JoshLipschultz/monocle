import XCTest
@testable import CurrencyKit

final class RateTableTests: XCTestCase {
    private let table = Fixtures.table("2026-11-27")

    func testCrossRatesGoThroughTheBase() {
        XCTAssertEqual(table.rate(from: "EUR", to: "USD"), num("1.08"))
        XCTAssertEqual(table.convert(100, from: "EUR", to: "USD"), 108)
        XCTAssertEqual(table.convert(108, from: "USD", to: "EUR"), 100)
        XCTAssertEqual(table.convert(num("1.08"), from: "USD", to: "JPY"), num("163.42"))
        XCTAssertEqual(table.convert(-50, from: "EUR", to: "USD"), -54)
        XCTAssertEqual(table.convert(0, from: "USD", to: "JPY"), 0)
        let usdToGbp = table.rate(from: "USD", to: "GBP")!
        XCTAssertEqual(usdToGbp, num("0.8342") / num("1.08"))
        // Inverse rates multiply back to 1 within Decimal precision.
        let product = table.rate(from: "USD", to: "JPY")! * table.rate(from: "JPY", to: "USD")!
        XCTAssertLessThan(abs(product - 1), num("0.000000000000000000000000000001"))
    }

    func testIdentity() {
        for code in ["EUR", "USD", "JPY", "usd", "Jpy"] {
            XCTAssertEqual(table.rate(from: code, to: code.uppercased()), 1)
            for amount in [Decimal(0), 1, -1, num("0.01"), Decimal(1) / Decimal(3), num("123456789012345678901234567890.12345678"),
                           Decimal(sign: .plus, exponent: -120, significand: 1), .greatestFiniteMagnitude, .leastNonzeroMagnitude] {
                XCTAssertEqual(table.convert(amount, from: code, to: code), amount, "\(amount) \(code)")
            }
        }
        XCTAssertNil(table.convert(.nan, from: "USD", to: "USD"))
        XCTAssertNil(table.convert(1, from: "XXX", to: "XXX"))
        XCTAssertNil(table.rate(from: "XXX", to: "XXX"))
        XCTAssertNil(table.rate(from: "", to: ""))
    }

    /// Two different currencies quoted at the same rate convert 1:1.
    func testEqualRates() {
        let pegged = RateTable(base: "EUR", date: day("2026-11-27"), rates: ["AAA": 2, "BBB": 2])!
        XCTAssertEqual(pegged.rate(from: "AAA", to: "BBB"), 1)
        XCTAssertEqual(pegged.convert(Decimal(1) / Decimal(3), from: "AAA", to: "BBB"), Decimal(1) / Decimal(3))
    }

    /// The whole amount range, on ordinary and extreme tables, in every
    /// direction: a result is either nil or equal (to double precision) to
    /// amount * to / from. A wrapped exponent would be off by ~250 orders of
    /// magnitude.
    func testNoConversionEverReturnsAWrappedResult() {
        func double(_ value: Decimal) -> Double { NSDecimalNumber(decimal: value).doubleValue }
        let third = Decimal(1) / Decimal(3)
        let extreme = RateTable(base: "EUR", date: day("2026-11-27"), rates: [
            "BIG": Decimal(sign: .plus, exponent: 30, significand: 1),
            "TNY": Decimal(sign: .plus, exponent: -30, significand: 1),
            "LNG": third * Decimal(sign: .plus, exponent: -29, significand: 1),          // 38 digits just above 1e-30
            "WID": num("9.9999999999999999999999999999999999999") * Decimal(sign: .plus, exponent: 29, significand: 1),
            "USD": num("1.08"), "JPY": num("163.42"),
        ])!
        XCTAssertEqual(extreme.rates.count, 7, "all extreme rates are inside the accepted bound")
        let significands = [Decimal(1), num("9.99999999999999999999999999999999999999"), num("1234567"), third]
        var checked = 0, answered = 0
        for table in [self.table, extreme] {
            let codes = table.rates.keys.sorted()
            for exponent in -128...127 {
                for significand in significands {
                    let amount = Decimal(sign: .plus, exponent: exponent, significand: significand)
                    guard !amount.isNaN, amount.exponent == exponent + significand.exponent else { continue }
                    for from in codes {
                        for to in codes where to != from {
                            checked += 1
                            guard let result = table.convert(amount, from: from, to: to) else {
                                // Nil is allowed only where the true result is near the edge of Decimal's range.
                                let log = Foundation.log10(double(amount) * double(table.rates[to]!) / double(table.rates[from]!))
                                if log > -85 && log < 125 {
                                    XCTFail("\(amount) \(from)->\(to) is representable (1e\(log)) but was refused")
                                }
                                continue
                            }
                            answered += 1
                            let expected = double(amount) * double(table.rates[to]!) / double(table.rates[from]!)
                            let got = double(result)
                            XCTAssertFalse(result.isNaN)
                            if expected == 0 || expected.isInfinite {
                                XCTFail("\(amount) \(from)->\(to): outside double range yet answered \(result)")
                            } else if abs(got / expected - 1) > 1e-9 {
                                XCTFail("\(amount) \(from)->\(to) returned \(result), expected about \(expected)")
                            }
                            XCTAssertEqual(table.convert(-amount, from: from, to: to), -result)
                        }
                    }
                }
            }
        }
        print("[CurrencyKit] wrap sweep: \(checked) conversions checked, \(answered) answered")
        XCTAssertGreaterThan(answered, 40_000)
        XCTAssertNil(table.convert(.greatestFiniteMagnitude, from: "EUR", to: "USD"))
        XCTAssertNil(table.convert(.leastNonzeroMagnitude, from: "JPY", to: "EUR"))
        XCTAssertNil(table.convert(.nan, from: "EUR", to: "USD"))
        // The two Foundation defects this guards against, pinned as concrete cases.
        let e37 = Decimal(sign: .plus, exponent: 37, significand: 1)
        let fromE37 = table.convert(e37, from: "JPY", to: "EUR")!                        // not e37 / 100
        XCTAssertLessThan(abs(fromE37 - e37 / 16342 * 100), Decimal(sign: .plus, exponent: 5, significand: 1))
        XCTAssertEqual(table.convert(Decimal(sign: .plus, exponent: -126, significand: 1), from: "EUR", to: "USD"),
                       Decimal(sign: .plus, exponent: -128, significand: 108))            // not 1.08e129
        // Exactness of everyday values is unchanged.
        XCTAssertEqual(table.convert(num("19.99"), from: "EUR", to: "USD"), num("21.5892"))
        XCTAssertEqual(table.convert(num("21.5892"), from: "USD", to: "EUR"), num("19.99"))
    }

    /// Precision: for everyday magnitudes the answer agrees with the exact
    /// rational result to better than 30 significant digits
    /// (result * from-rate == amount * to-rate within 1e-30 relative).
    func testPrecisionIsBetterThanThirtyDigits() {
        let tolerance = Decimal(sign: .plus, exponent: -30, significand: 1)
        let codes = table.rates.keys.sorted()
        for amount in [Decimal(1), 3, 7, num("19.99"), num("0.01"), num("123456789.87"), Decimal(1) / Decimal(3),
                       Decimal(2) / Decimal(7) * 1000, num("-42.5")] {
            for from in codes {
                for to in codes {
                    let result = table.convert(amount, from: from, to: to)!
                    let lhs = result * table.rates[from]!, rhs = amount * table.rates[to]!
                    XCTAssertLessThanOrEqual(abs(lhs - rhs), abs(rhs) * tolerance, "\(amount) \(from)->\(to): \(result)")
                }
            }
        }
    }

    /// Full-precision small rates (38 digits) are kept, not dropped.
    func testLongSmallRatesAreKept() throws {
        let perYen = Decimal(1) / Decimal(163)
        let perRupiah = Decimal(1) / Decimal(17_234)
        let built = try XCTUnwrap(RateTable(base: "JPY", date: day("2026-11-27"), rates: ["EUR": perYen, "IDR": Decimal(1) / perRupiah, "XAU": perRupiah / 1000]))
        XCTAssertEqual(built.rates.count, 4)
        XCTAssertEqual(built.rates["EUR"], perYen)
        let scaled = try Frankfurter.decode(utf8(#"{"amount":3,"base":"IDR","date":"2026-11-27","rates":{"EUR":0.00017408,"USD":0.0001881}}"#))
        XCTAssertEqual(scaled.rates["EUR"], num("0.00017408") / 3)
        XCTAssertEqual(scaled.rates.count, 3)
        XCTAssertNotNil(scaled.convert(1_000_000, from: "IDR", to: "EUR"))
        XCTAssertEqual(RateCache.decode(RateCache.encode(.init(table: scaled, fetchedOn: nil)))?.table, scaled)
    }

    func testAbsurdRatesAreDropped() {
        let big = Decimal(sign: .plus, exponent: 31, significand: 1)
        let small = Decimal(sign: .plus, exponent: -31, significand: 1)
        let manyPlaces = Decimal(sign: .plus, exponent: -70, significand: num("12345678901234567890123456789012345671"))   // 1.2e-33
        let built = RateTable(base: "EUR", date: day("2026-11-27"),
                              rates: ["AAA": big, "BBB": small, "CCC": manyPlaces, "DDD": .greatestFiniteMagnitude,
                                      "EEE": .leastNonzeroMagnitude, "USD": num("1.08"),
                                      "FFF": Decimal(sign: .plus, exponent: 30, significand: 1),
                                      "GGG": Decimal(sign: .plus, exponent: -30, significand: 1)])!
        XCTAssertEqual(Set(built.rates.keys), ["EUR", "USD", "FFF", "GGG"])
        // The extremes that are kept still convert sanely.
        XCTAssertEqual(built.convert(1, from: "GGG", to: "FFF"), Decimal(sign: .plus, exponent: 60, significand: 1))
        XCTAssertEqual(built.convert(1, from: "FFF", to: "GGG"), Decimal(sign: .plus, exponent: -60, significand: 1))
    }

    func testCaseCollisionRule() {
        let d = day("2026-11-27")
        XCTAssertEqual(RateTable(base: "EUR", date: d, rates: ["usd": 2, "USD": num("1.08"), "Usd": 3])?.rates["USD"], num("1.08"))
        // No upper-case spelling: the spelling that sorts first ("Usd" < "uSd" < "usd") wins.
        for _ in 0..<50 {
            XCTAssertEqual(RateTable(base: "EUR", date: d, rates: ["usd": 2, "Usd": 3, "uSd": 4])?.rates["USD"], 3)
        }
        // An unusable upper-case entry does not block a usable lower-case one.
        XCTAssertEqual(RateTable(base: "EUR", date: d, rates: ["USD": 0, "usd": 2])?.rates["USD"], 2)
    }

    func testStrictDecimalRange() {
        XCTAssertEqual(StrictDecimal.parse("1e100"), Decimal(sign: .plus, exponent: 100, significand: 1))
        XCTAssertEqual(StrictDecimal.parse("1e-100"), Decimal(sign: .plus, exponent: -100, significand: 1))
        XCTAssertEqual(StrictDecimal.parse("-2.5e-3"), num("-0.0025"))
        XCTAssertEqual(StrictDecimal.parse("0e100"), 0)
        XCTAssertEqual(StrictDecimal.parse("0.000e-100"), 0)
        XCTAssertEqual(StrictDecimal.parse("12345678901234567890123456789e99")!,
                       Decimal(sign: .plus, exponent: 99, significand: num("12345678901234567890123456789")))
        // Underflow and overflow of the scaled exponent are nil, never wrapped.
        for literal in ["0.00000000000000000000000000001e-100", "0.000000000000000000000000000000000000001e-100",
                        "1" + String(repeating: "0", count: 40) + "e100", "123456789012345678901234567890e100"] {
            if let parsed = StrictDecimal.parse(literal) {
                // Accept only a correctly scaled value.
                XCTAssertFalse(parsed.isNaN)
                XCTAssertTrue(literal.hasPrefix("0.") ? parsed < 1 : parsed > Decimal(sign: .plus, exponent: 100, significand: 1), literal)
            }
        }
        XCTAssertNil(StrictDecimal.parse("0.00000000000000000000000000001e-100"))
    }
}
