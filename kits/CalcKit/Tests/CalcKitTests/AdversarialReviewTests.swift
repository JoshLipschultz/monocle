import XCTest
import CalcKit

// Adversarial review of CalcKit. Every test in this file FAILED against the
// kit as reviewed and passes now; each one pins a single defect. Only the
// first test was changed afterwards (its comment says why); the stack
// helpers moved to Support.swift. They are ordered from the
// most to the least serious. Nothing here crashes the test run: the stack
// overflow is measured on a large-stack thread instead of being reproduced.

// MARK: - Helpers

// StackProbe and parserStackBytes(for:) now live in Support.swift (shared with StackTests).

/// Records every code the kit passes to the provider.
private final class RecordingRates: RateProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []

    func isCurrency(_ code: String) -> Bool {
        lock.lock()
        seen.append(code)
        lock.unlock()
        return false
    }

    func rate(from: String, to: String) -> Decimal? { nil }

    var codes: [String] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }
}

final class AdversarialReviewTests: XCTestCase {

    // MARK: 1. Crash: stack overflow inside the kit's own input limits

    /// The brief: "evaluates half-typed input on every keystroke without ever
    /// crashing". Every thread except the main one gets a 512 KB stack on
    /// macOS (Thread, GCD workers, the Swift concurrency pool). The parser's
    /// depth guard only counts `parseExpr` and `^`; a function applied
    /// without parentheses ("√√√…", "sqrt sqrt …", "ln ln …") recurses with
    /// no guard, and each level costs about 2.7 KB in release and 13 KB in
    /// debug.
    ///
    /// Measured on this machine: 250 "√" + "usd 5" (255 characters, inside
    /// the 256-character limit) needs 664 KB in release and 3.2 MB in debug.
    /// On a 512 KB thread that is SIGBUS: `Calculator().evaluate(String(
    /// repeating: "√", count: 200) + "2")` died with exit status 138 in a
    /// release build, and 40 "√" were enough in a debug build.
    ///
    /// The second input is inside the README's documented limit ("48 nested
    /// parentheses"): 151 KB in release, but 649 KB in a debug build, so a
    /// debug build of the app dies on 48 "(" typed off the main thread.
    ///
    /// Corrected after the fix. As written by the review this test used
    /// `XCTUnwrap(parserStackBytes(...))`, which needs the parser to reach
    /// its innermost frame ("usd 5") on both inputs. The fix is a nesting
    /// limit of 24, so both inputs are now refused before that frame exists
    /// and the probe is, correctly, never reached. The test therefore checks
    /// what the finding is about: the two inputs are refused using next to
    /// no stack, and the deepest inputs that ARE evaluated (the same two
    /// shapes at the nesting limit) fit a 512 KB stack. `StackTests` covers
    /// the heavier shapes and runs them on a real 512 KB thread.
    func testWorstCaseInputsFitTheDefaultSecondaryThreadStack() throws {
        let secondaryThreadStack = 512 * 1024
        let refused: [(String, String)] = [
            ("250 paren-less square roots", String(repeating: "√", count: 250) + "usd 5"),
            ("48 nested parentheses (the former documented limit)", String(repeating: "(", count: 48) + "usd 5"),
        ]
        for (name, query) in refused {
            XCTAssertLessThanOrEqual(query.unicodeScalars.count, 256, name)
            XCTAssertNil(en.evaluate(query), name)
            if let bytes = parserStackBytes(for: query) {
                XCTAssertLessThan(bytes, secondaryThreadStack, name)
            }
        }
        let deepest: [(String, String)] = [
            ("23 paren-less square roots", String(repeating: "√", count: 23) + "usd 5"),
            ("23 nested parentheses", String(repeating: "(", count: 23) + "usd 5"),
        ]
        for (name, query) in deepest {
            let bytes = try XCTUnwrap(parserStackBytes(for: query), "probe not reached for \(name)")
            XCTAssertLessThan(
                bytes, secondaryThreadStack,
                "\(name): the parser needs at least \(bytes / 1024) KB of stack; a 512 KB thread overflows (crash)")
        }
    }

    // MARK: 2. Wrong answer: "degrees" before a temperature unit

    /// "°" followed by a space, and the words "deg"/"degree"/"degrees", are
    /// always taken as an angle (multiply by pi/180). The temperature unit
    /// that follows is then attached to the radians, so the most natural
    /// spellings of a temperature conversion give a confident wrong answer:
    /// "20 degrees celsius in fahrenheit" shows "32.62831853 °F" (68 is
    /// right) and "72° F to C" shows "-17.07964608 °C" (22.2 is right).
    func testDegreesFollowedByTemperatureUnitIsATemperature() {
        expect([
            ("72° F to C", "22.22222222 °C"),
            ("20 degrees celsius in fahrenheit", "68 °F"),
            ("350 degrees f in c", "176.6666667 °C"),
            ("20 deg c in f", "68 °F"),
        ])
    }

    // MARK: 3. Thousands separators stop working inside function parentheses

    /// The brief requires "1,234.5"-style thousands separators. Inside any
    /// function's parentheses every comma becomes an argument separator, even
    /// for functions that take exactly one argument, where no other reading
    /// exists. So these complete, ordinary queries give no answer at all,
    /// while "sqrt((1,000,000))" (extra parentheses) works.
    func testThousandsSeparatorsInsideSingleArgumentFunctions() {
        expect([
            ("sqrt(1,000,000)", "1,000"),
            ("abs(-1,500)", "1,500"),
            ("floor(12,345.67)", "12,345"),
            ("ln(1,000)", "6.907755279"),
            ("round(1,234.567, 2)", "1,234.57"),   // three "arguments" is invalid, so 1,234.567 is the only reading
        ])
    }

    /// For min/max the same rule gives a silent wrong answer rather than
    /// none: "min(1,000, 2,000)" shows 0 and "max(1,234, 5,678)" shows 678.
    /// The README documents "max(1,234) is 234", but here the user's own
    /// spacing ("," + three digits versus ", ") says which commas group.
    func testMinMaxWithGroupedArguments() {
        expect([
            ("min(1,000, 2,000)", "1,000"),
            ("max(1,234, 5,678)", "5,678"),
        ])
    }

    // MARK: 4. Ordinary typing shows an answer although nothing was computed

    /// The brief: the detector exists so that non-maths queries never show
    /// an answer. The README lists "pi" and "e" as not maths, yet one more
    /// keystroke ("e-" on the way to "e-mail", "pi-" on the way to
    /// "pi-hole") returns the constant with isTrivial == false, so the host
    /// shows "2.718281828". By the README's own definition of isTrivial
    /// ("nothing was computed", as for "2+") these must be trivial or nil.
    func testConstantWithDanglingOperatorIsNotAnAnswer() {
        for query in ["e-", "pi-", "e+", "e -"] {
            let r = en.evaluate(query)
            XCTAssertTrue(r == nil || r?.isTrivial == true,
                          "[\(query)] shows \(r?.display ?? "") as a real answer")
        }
    }

    /// "max 3", "round 2", "floor 2", "abs 2" return the number that was
    /// typed with isTrivial == false. README: isTrivial means "the answer is
    /// just the number or quantity typed". A search for something called
    /// "round 2" or "max 3" gets a calculator row saying "2" or "3".
    func testIdentityFunctionOfATypedNumberIsTrivial() {
        for query in ["max 3", "round 2", "floor 2", "abs 2", "min 5", "ceil 7"] {
            let r = en.evaluate(query)
            XCTAssertTrue(r == nil || r?.isTrivial == true,
                          "[\(query)] shows \(r?.display ?? "") as a real answer")
        }
    }

    // MARK: 5. Currency: a non-zero conversion is displayed and copied as zero

    /// Minor-unit rounding is applied whatever the size of the amount, so a
    /// small conversion is shown as nothing: 0.5 JPY is 0.003125 EUR but the
    /// row says "0.00 EUR" and `plain` (what gets copied) is "0.00";
    /// 0.001 USD is 0.128 JPY but shows "0 JPY". "1 jpy in eur" shows 0.01
    /// for 0.00625, a 60% error. Amounts below one minor unit need more
    /// digits, not fewer.
    func testNonZeroCurrencyAmountIsNeverShownAsZero() throws {
        for query in ["0.5 jpy in eur", "0.001 usd in jpy", "0.004 usd * 1"] {
            let r = try XCTUnwrap(en.evaluate(query), query)
            XCTAssertNotEqual(r.value, 0, query)
            XCTAssertNotEqual(Double(r.plain), 0, "[\(query)] value \(r.value) is copied as \(r.plain) and shown as \(r.display)")
        }
    }

    // MARK: 6. Fractions in front of a unit give no answer

    /// A unit binds tighter than "/", so "1/2 cup" is 1 ÷ (2 cup), which the
    /// kit refuses. The everyday recipe and workshop spellings therefore
    /// show nothing, although "0.5 cup in ml" and "(1/2) cup in ml" work.
    func testFractionBeforeAUnit() {
        expect([
            ("1/2 cup in ml", "118.29411825 mL"),
            ("1/4 lb in g", "113.3980925 g"),
            ("3/4 in in mm", "19.05 mm"),
        ])
    }

    // MARK: 7. A function without parentheses ignores the implicit product

    /// "sin 2pi" is evaluated as sin(2) × pi = 2.856642116 and "cos 2pi" as
    /// cos(2) × pi = -1.307363845. The README advertises both paren-less
    /// functions ("sqrt 2", "sin pi") and implicit multiplication ("2pi");
    /// together they give an answer no one means.
    func testParenlessFunctionAppliesToImplicitProduct() {
        expect([("sin 2pi", "0"), ("cos 2pi", "1")])
    }

    // MARK: 8. The "cancellation noise" sweep erases real results

    /// Any Double difference smaller than 1e-12 of the larger operand is
    /// forced to exactly 0. Real Double noise is about 1e-16, so genuine
    /// small differences disappear: 1 - cos(0.000001) is 5e-13 and
    /// 1e14 + sqrt(2) - 1e14 is about 1.41, and both show "0".
    func testSweepDoesNotEraseRealDifferences() throws {
        let small = try XCTUnwrap(en.evaluate("1 - cos(0.000001)"))
        XCTAssertEqual(small.value, 5e-13, accuracy: 1e-14, "shown as \(small.display)")
        let large = try XCTUnwrap(en.evaluate("1e14 + sqrt(2) - 1e14"))
        XCTAssertEqual(large.value, 2.0.squareRoot(), accuracy: 0.02, "shown as \(large.display)")
    }

    // MARK: 9. Remainder larger than the divisor

    /// The decimal remainder is x - y * trunc(x / y) with a 38-digit
    /// quotient. Once the quotient has more integer digits than that, the
    /// result is garbage that is still flagged as an exact decimal:
    /// "1e39 mod 7" shows 20 and "1e40 mod 7" shows 200 (6 and 4 are right).
    func testRemainderIsSmallerThanTheDivisor() {
        for query in ["1e39 mod 7", "1e40 mod 7", "1e39 % 7"] {
            guard let r = en.evaluate(query) else { continue }   // no answer would be acceptable
            XCTAssertTrue(r.value >= 0 && r.value < 7, "[\(query)] shows \(r.display)")
        }
    }

    // MARK: 10. Small inexact decimals lose their digits

    /// Inexact decimal results are rounded to 25 places before display, so
    /// their significant digits fall away as they get smaller: 1/3e18 shows
    /// "3.333333e-19" (7 digits, and `value` is 3.333333e-19 although the
    /// README calls `value` "the unrounded number"); "1 ns in yr" shows 9.
    func testSmallInexactDecimalsKeepTenDigits() throws {
        expect([("1/3e18", "3.333333333e-19")])
        let r = try XCTUnwrap(en.evaluate("1/3e18"))
        XCTAssertEqual(r.value, 1.0 / 3e18, accuracy: 1e-30)
    }

    // MARK: 11. Float noise in the subnormal range

    /// README: "no float noise". For subnormal values the mantissa is
    /// computed as value / 10^exponent with a subnormal (inexact) power of
    /// ten, so 7.1e-319 is shown as "7.100098814e-319" and `plain` no longer
    /// parses back to `value`.
    func testSubnormalValuesShowNoFloatNoise() {
        expect([("71e-320+0", "7.1e-319"), ("1275e-324*1", "1.275e-321")])
    }

    // MARK: 12. Glued digits after "log"

    /// "log16" is log10(16) and "log100" is 2, but "log20" gives no answer
    /// (read as log2 of 0) and "log25" is log2(5) = 2.32. The README offers
    /// "sqrt2" as the glued form, so "log20" should be log 20.
    func testGluedLogArgument() {
        expect([("log20", "1.301029996")])
    }

    // MARK: 13. "pounds" is never a currency

    /// "quid" and "sterling" are currency names but "pounds" is only ever
    /// the mass unit, even when the other side of the conversion is money,
    /// where mass is impossible. "100 usd in pounds" gives no answer.
    func testPoundsAfterACurrencyIsSterling() {
        expect([("100 usd in pounds", "64.00 GBP")])
    }

    // MARK: 14. Locale-aware grouping: Indian digit groups

    /// The brief asks for locale-aware forms. `NumberFormat(locale:)` for
    /// en_IN / hi_IN yields "," grouping, but the reader only accepts groups
    /// of three, so the number exactly as that locale writes it
    /// ("12,34,567.5") is rejected.
    func testIndianGroupingIsReadable() {
        let india = Calculator(format: NumberFormat(locale: Locale(identifier: "en_IN")))
        XCTAssertEqual(india.evaluate("12,34,567.5 + 0")?.value, 1_234_567.5)
    }

    // MARK: 15. The provider is asked about things that are not ISO codes

    /// `RateProvider.isCurrency` is documented as receiving "an upper-case
    /// ISO 4217 code such as EUR". The parser decides "could be a code" by
    /// UTF-8 length == 3, so "°m" and "µk" (three bytes each) reach the
    /// provider as "°M" and "ΜK" (Greek capital mu). A permissive provider
    /// then turns "5 °m" into a currency amount "5.00 °M".
    func testProviderOnlySeesThreeLetterCodes() {
        let rates = RecordingRates()
        let calc = Calculator(rates: rates)
        for query in ["5 °m", "5 µk", "5 °x in eur"] { _ = calc.evaluate(query) }
        for code in rates.codes {
            let isISOShape = code.unicodeScalars.count == 3
                && code.unicodeScalars.allSatisfy { $0.value >= 0x41 && $0.value <= 0x5A }
            XCTAssertTrue(isISOShape, "provider was asked about [\(code)]")
        }
    }
}
