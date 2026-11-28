import XCTest
import CalcKit

final class PartialInputTests: XCTestCase {
    private func check(_ q: String, _ display: String?, partial: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
        let r = en.evaluate(q)
        XCTAssertEqual(r?.display, display, "query: \(q)", file: file, line: line)
        if r != nil { XCTAssertEqual(r?.isPartial, partial, "query: \(q)", file: file, line: line) }
    }

    func testDanglingOperatorGivesValueSoFar() {
        check("2+", "2"); check("2+3*", "5"); check("2*3+", "6"); check("2^", "2"); check("2*-", "2")
        check("10/", "10"); check("2+3 -", "5"); check("5 mod", "5"); check("20% of", nil)   // a share of nothing yet: no answer
        check("2 sqrt", "2"); check("2+sqrt", "2"); check("2+sqrt(", "2"); check("2 + (", "2")
    }

    func testUnclosedParentheses() {
        check("(3*", "3"); check("(3*4", "12"); check("((2+3)*4", "20"); check("2*(3+4", "14")
        check("sqrt(16", "4"); check("max(1,", "1"); check("max(1, 5", "5"); check("round(2.567,", "3")
    }

    func testDanglingConversion() {
        check("5 km in", "5 km"); check("5 km to", "5 km"); check("2+3 km in mil", "5 km")
        check("100 usd in", "100.00 USD"); check("5 km ->", "5 km")
    }

    func testNothingCompleteGivesNothing() {
        for q in ["(", "((", "sqrt(", "-", "+", "2 +* 3", "2+3)", ")", "()", "*2", "/", "^", "!", "%",
                  "max(", "max(,", "2,,3", "sqrt", "ln", "€", "$", "in", "to", "5 +) 2", "", " ", "="] {
            XCTAssertNil(en.evaluate(q), "query: [\(q)]")
        }
    }

    func testCompleteInputIsNotPartial() {
        check("2+3", "5", partial: false); check("(3*4)", "12", partial: false)
        check("5 km in m", "5,000 m", partial: false); check("max(1,2)", "2", partial: false)
    }

    /// Typing an expression one character at a time never crashes, and the
    /// finished expression gives the expected answer.
    func testEveryPrefixOfValidExpressions() {
        let cases: [(String, String)] = [
            ("(1,234.5 + 20%) * 2 - sqrt(16)^2 / 4!", "2,962.133333"),
            ("max(3, min(10, 2pi), round(2.567, 2)) + 1e3", "1,006.283185"),
            ("5 km + 300 m in miles", "3.293267319 mi"),
            ("72 f to c", "22.22222222 °C"),
            ("100 usd + €50 in gbp", "104.00 GBP"),
            ("20% off 150 + 20% of 150", "150"),
            ("1.5 gb in mb", "1,500 MB"),
            ("-(2^-3) + log2(8) - ln(e) + sin(90°)", "2.875"),
            ("100 km/h in m/s", "27.77777778 m/s"),
            ("1 m² in sq ft", "10.76391042 ft²"),
        ]
        for calc in [en, de, fr, ch] {
            for (q, _) in cases {
                var prefix = ""
                for ch in q {
                    prefix.append(ch)
                    if let r = calc.evaluate(prefix) {
                        XCTAssertTrue(r.value.isFinite, prefix)
                        XCTAssertFalse(r.display.isEmpty, prefix)
                    }
                    _ = Calculator.looksLikeMath(prefix)
                }
            }
        }
        for (q, want) in cases {
            XCTAssertEqual(en.evaluate(q)?.display, want, q)
            XCTAssertEqual(en.evaluate(q)?.isPartial, false, q)
        }
    }
}

/// What is shown at every keystroke, pinned exactly: the display and
/// whether the host would show it (nil or trivial means no calculator row).
final class KeystrokeTests: XCTestCase {
    private enum Row { case none, hidden(String), shown(String) }

    private func type(_ steps: [(String, Row)], file: StaticString = #filePath, line: UInt = #line) {
        for (prefix, want) in steps {
            let r = en.evaluate(prefix)
            switch want {
            case .none:
                XCTAssertNil(r, "[\(prefix)] shows \(r?.display ?? "")", file: file, line: line)
            case .hidden(let display):
                XCTAssertEqual(r?.display, display, "[\(prefix)]", file: file, line: line)
                XCTAssertEqual(r?.isTrivial, true, "[\(prefix)] should be trivial", file: file, line: line)
            case .shown(let display):
                XCTAssertEqual(r?.display, display, "[\(prefix)]", file: file, line: line)
                XCTAssertEqual(r?.isTrivial, false, "[\(prefix)] should be an answer", file: file, line: line)
            }
        }
    }

    func testTypingACurrencyConversion() {
        type([
            ("1", .hidden("1")), ("10", .hidden("10")), ("100", .hidden("100")), ("100 ", .hidden("100")),
            ("100 u", .none), ("100 us", .hidden("100 µs")), ("100 usd", .hidden("100.00 USD")),
            ("100 usd ", .hidden("100.00 USD")), ("100 usd i", .none), ("100 usd in", .hidden("100.00 USD")),
            ("100 usd in ", .hidden("100.00 USD")), ("100 usd in e", .hidden("100.00 USD")),
            ("100 usd in eu", .none), ("100 usd in eur", .shown("80.00 EUR")),
        ])
    }

    func testTypingASumWithAnExponent() {
        type([
            ("2", .hidden("2")), ("2e", .none),          // the exponent is still to come: never 2 × e
            ("2e3", .hidden("2,000")), ("2e3+", .hidden("2,000")), ("2e3+1", .shown("2,001")),
        ])
    }

    func testTypingAFunctionWithGroupedDigits() {
        type([
            ("sqrt", .none), ("sqrt(", .none), ("sqrt(1", .shown("1")), ("sqrt(1,", .shown("1")),
            ("sqrt(1,0", .shown("1")), ("sqrt(1,00", .shown("1")), ("sqrt(1,000", .shown("31.6227766")),
            ("sqrt(1,000,", .shown("31.6227766")), ("sqrt(1,000,0", .none), ("sqrt(1,000,00", .none),
            ("sqrt(1,000,000", .shown("1,000")), ("sqrt(1,000,000)", .shown("1,000")),
        ])
    }

    func testTypingATemperature() {
        type([
            ("72", .hidden("72")), ("72° F", .hidden("72 °F")), ("72° F ", .hidden("72 °F")), ("72° F t", .none),
            ("72° F to", .hidden("72 °F")), ("72° F to C", .shown("22.22222222 °C")),
        ])
    }

    /// Ordinary searches that pass through maths-looking prefixes never
    /// produce a row the host would show.
    func testOrdinaryWordsNeverShowAnAnswerWhileTyped() {
        for whole in ["e-mail", "pi-hole", "max 3", "round 2", "floor 2", "abs 2", "min 5", "ceil 7", "7 of 9",
                      "e+", "e -", "pi -", "safari", "v2", "max(3)", "max payne 3"] {
            var prefix = ""
            for ch in whole {
                prefix.append(ch)
                let r = en.evaluate(prefix)
                XCTAssertTrue(r == nil || r?.isTrivial == true, "[\(prefix)] shows \(r?.display ?? "") as an answer")
            }
        }
    }

    func testConstantsAreAnswersOnlyWhenSomethingIsDoneWithThem() {
        for q in ["e-", "pi-", "e+", "-pi", "(pi)", "abs(pi)", "max(e)"] {
            XCTAssertEqual(en.evaluate(q)?.isTrivial, true, q)
        }
        for q in ["=pi", "=e", "= pi", "=e-", "2pi", "pi*2", "e^2", "sin pi", "pi/2", "-pi/2", "pi+e", "pi!"] {
            XCTAssertEqual(en.evaluate(q)?.isTrivial, false, q)
        }
        // A function that hands its typed argument straight back computed nothing.
        for q in ["max 3", "max(3)", "min(5)", "round 2", "floor(2)", "ceil 7", "abs 2", "abs(5 km)", "max(1,"] {
            XCTAssertEqual(en.evaluate(q)?.isTrivial, true, q)
        }
        // Other functions computed something even when the value is unchanged.
        for q in ["abs(-2)", "round 2.5", "max(1, 3)", "sqrt 4", "floor 2.5", "max(1+2)", "abs(2+0)", "ln 1",
                  "sin(0)", "sin 0", "sqrt(1)", "sqrt 1", "sqrt(0)", "tan 0", "atan 0", "asin(0)", "log2 2"] {
            XCTAssertEqual(en.evaluate(q)?.isTrivial, false, q)
        }
    }
}

final class DetectorTests: XCTestCase {
    func testMathsQueries() {
        for q in ["2+2", "5km in mi", "sqrt 2", "5 km in miles", "€20 to gbp", "100 usd in eur", "20% of 150",
                  "(1+2)*3", "-5+2", ".5*2", "2pi", "pi*2", "e^2", "sin pi", "√16", "$100", "1,234.5",
                  "72 f to c", "1.5 gb in mb", "5!", "2e3", "=pi", "= 2", "=sqrt(", "3 hours in minutes",
                  "log2 8", "max(1,2)", "2+", "(3*", "usd 100 in eur", "5 fl oz in ml", "1 m² in ft²", "42"] {
            XCTAssertTrue(Calculator.looksLikeMath(q), q)
        }
    }

    func testOrdinarySearchesAreNotMaths() {
        for q in ["safari", "v2", "", " ", "pi", "e", "sqrt", "sin", "min", "in", "to", "google chrome",
                  "1password", "3d printer", "mp3", "h264", "4k video", "2do", "photoshop 2024", "5 star",
                  "notes", "terminal", "xcode", "max", "log", "résumé 2", "v2.0", "file_2", "10:30",
                  "a+b", "x^2", "foo(1)", "c++", "#1", "@2", "2 & 3", "2 | 3", "[1]", "{1}", "1 < 2",
                  "~/Documents/2", "report-2024.pdf", "e2e tests", "pizza 2", "km", "usd", "(", "-", "*2",
                  "日本語 2", "😀 2+2", "2\n+2", "x", "sinx 2", "abcd 5", "=", "= "] {
            XCTAssertFalse(Calculator.looksLikeMath(q), q)
            XCTAssertNil(en.evaluate(q), q)
        }
    }

    func testDetectorIsOnlyAGate() {
        // These pass the cheap check but have no answer; evaluate decides.
        for q in ["2 3", "1.2.3.4", "7zip", "5 red", "abc 5", "2 +* 3", "5/0", "192.168.1.1", "2+3)"] {
            XCTAssertTrue(Calculator.looksLikeMath(q), q)
            XCTAssertNil(en.evaluate(q), q)
        }
        // Whatever evaluate answers, the detector agreed first.
        for q in ["2+2", "5 km in mi", "=pi", "sqrt 2", "€20 to gbp", "2+"] {
            XCTAssertNotNil(en.evaluate(q), q)
            XCTAssertTrue(Calculator.looksLikeMath(q), q)
        }
    }
}
