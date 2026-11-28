import XCTest
import CalcKit

final class ArithmeticTests: XCTestCase {
    func testBasicOperatorsAndPrecedence() {
        expect([
            ("2+2", "4"), ("2 + 3 * 4", "14"), ("(2+3)*4", "20"), ("10/4", "2.5"),
            ("2^10", "1,024"), ("2^3^2", "512"), ("-2^2", "-4"), ("(-2)^2", "4"), ("2^-2", "0.25"),
            ("10 % 3", "1"), ("10 mod 3", "1"), ("-7 % 3", "-1"), ("7.5 % 2", "1.5"),
            ("7 - -2", "9"), ("--5", "5"), ("+5 + +5", "10"), ("2**3", "8"),
            ("10 - 2 - 3", "5"), ("100 / 10 / 2", "5"), ("2 * (3 + (4 - 1)) / 3", "4"),
        ])
    }

    func testAlternativeOperatorGlyphs() {
        expect([
            ("6 × 7", "42"), ("8 ÷ 2", "4"), ("5 − 3", "2"), ("5 – 3", "2"), ("2 · 3", "6"),
            ("2+2=", "4"), ("=2+2", "4"), (" = 2+2 ", "4"), ("2π", "6.283185307"), ("√16", "4"),
            ("2\u{00A0}+\u{00A0}2", "4"), ("\t2+2\t", "4"),
        ])
    }

    func testDecimalAccuracyForMoneyStyleSums() {
        expect([
            ("0.1+0.2", "0.3"), ("0.3-0.1", "0.2"), ("1.1*3", "3.3"), ("0.1*3", "0.3"),
            ("19.99*3", "59.97"), ("1234.56+7890.12", "9,124.68"), ("100*1.0825", "108.25"),
            ("0.3 % 0.1", "0"), ("4.35*100", "435"), ("1.15+2.30+3.45", "6.9"),
            ("0.7+0.1", "0.8"), ("1.005*1000", "1,005"), ("3 * 0.1 - 0.3", "0"),
            ("1e15+0.5", "1,000,000,000,000,000.5"), ("123456789.123456789*2", "246,913,578.2469136"),
        ])
        // The value itself is the nearest Double to the exact decimal, not 0.30000000000000004.
        XCTAssertEqual(en.evaluate("0.1+0.2")?.value, 0.3)
        XCTAssertEqual(en.evaluate("0.1+0.2")?.decimalValue, dec("0.3"))
        XCTAssertEqual(en.evaluate("19.99*3")?.decimalValue, dec("59.97"))
        XCTAssertEqual(en.evaluate("1234.56+7890.12")?.plain, "9124.68")
    }

    func testNoFloatNoiseInInexactResults() {
        expect([
            ("1/3", "0.3333333333"), ("2/3", "0.6666666667"), ("1/3*3", "1"), ("1/3*3-1", "0"),
            ("1/7", "0.1428571429"), ("1000000/3", "333,333.3333"), ("10/3*3", "10"),
            ("sqrt(2)^2", "2"), ("sqrt(2)^2-2", "0"), ("sin(pi)", "0"), ("cos(pi)", "-1"),
            ("tan(pi/4)", "1"), ("sin(30 deg)", "0.5"), ("2^0.5", "1.414213562"),
            ("-0.5+0.5", "0"), ("0 * -1", "0"),
        ])
        XCTAssertEqual(en.evaluate("0 * -1")?.value.sign, .plus)
    }

    /// The Double and Decimal forms of a value must not disagree where a
    /// function decides its domain: 0.1+0.2-0.3 is 0, and 0.1*3/0.3 is 1.
    func testFunctionsSeeTheExactDecimalValue() {
        expect([
            ("ln(0.1+0.2-0.3)", nil), ("(0.1+0.2-0.3)^-1", nil), ("1/(0.1+0.2-0.3)", nil),
            ("sqrt(0.3-0.1-0.2)", "0"), ("asin(0.1*3/0.3)", "1.570796327"), ("acos(0.1*3/0.3)", "0"),
            ("((0.1+0.2)*10)!", "6"), ("2^((0.1+0.2)*10)", "8"), ("log(0.1+0.2-0.3)", nil),
            ("sqrt(0.1*3 - 0.3)", "0"), ("(0.1+0.2-0.3)*1e20", "0"), ("ln(1.1*1.1/1.21)", "0"),
        ])
        XCTAssertEqual(en.evaluate("0.1+0.2-0.3")?.value, 0)
    }

    func testImplicitMultiplication() {
        expect([
            ("2(3+4)", "14"), ("2pi", "6.283185307"), ("(1+2)(3+4)", "21"), ("2 sqrt 16", "8"),
            ("2 pi", "6.283185307"), ("3(2)(2)", "12"), ("1/2pi", "1.570796327"),
            ("2 3", nil), ("(1+2)3", nil),
        ])
    }

    func testScientificNotation() {
        expect([
            ("2e3", "2,000"), ("1.5e-3", "0.0015"), ("2E3+1", "2,001"), ("1e3*1e3", "1,000,000"),
            ("2e+2", "200"), ("2e−2", "0.02"),
            ("1e21", "1e21"), ("1e-10", "1e-10"), ("1.5e30*2", "3e30"), ("0.000001*0.000001", "1e-12"),
            ("1e999", nil), ("1e99999", nil), ("1e-999", "0"),
        ])
    }

    /// Digits, a glued "e" (and perhaps a sign) and then nothing: scientific notation on its way
    /// to "1e3" or "2e-3", not the number times Euler's number. There is no answer to flash.
    func testANumberWithItsExponentStillToComeHasNoAnswer() {
        expect([
            ("1e", nil), ("2e", nil), ("2E", nil), ("1.5e", nil), ("1e+", nil), ("1e-", nil), ("2.5E−", nil),
            ("=2e", nil), ("2e=", nil), ("-2e", nil), ("(1e", nil), ("sqrt(2e", nil), ("$1e", nil),
        ])
        // The number is left out, so the rest stands as it would without it.
        for (query, display) in [("2+3*1e", "5"), ("(2+3)*1e-", "5"), ("10/2 + 4e", "5")] {
            let r = en.evaluate(query)
            XCTAssertEqual(r?.display, display, query)
            XCTAssertEqual(r?.isPartial, true, query)
        }
        XCTAssertEqual(en.evaluate("3*1e")?.isTrivial, true, "3 × (something still to come) computes nothing yet")
        XCTAssertEqual(en.evaluate("3*1e")?.display, "3", "never 8.15…")
        // Everything else about e is as it was: the exponent once it has a digit, and the
        // constant wherever it is written as one.
        expect([
            ("1e3", "1,000"), ("2e3", "2,000"), ("1e-3", "0.001"), ("2e+2", "200"), ("3*1e2", "300"),
            ("2 e", "5.436563657"), ("2*e", "5.436563657"), ("2e*3", "16.30969097"), ("2e+pi", "8.578156311"),
            ("(2e)", "5.436563657"), ("2e ^ 2", "14.7781122"), ("e^2", "7.389056099"), ("2pi", "6.283185307"),
            ("e+1", "3.718281828"), ("=e", "2.718281828"),
        ])
    }

    /// "50% off" and "20% of" are on their way to "50% off 80": the percentage by itself (0.5)
    /// is not the answer coming, so nothing is shown until there is something to take it of.
    func testAPercentageOfNothingYetHasNoAnswer() {
        expect([
            ("50% off", nil), ("50% off ", nil), ("20% of", nil), ("50 % off", nil), ("100 + 20% of", nil),
            ("50% off 80", "40"), ("20% of 150", "30"), ("20% off 150", "120"), ("50%", "0.5"), ("150 - 20%", "120"),
        ])
    }

    func testConstantsAndFunctions() {
        expect([
            ("pi*2", "6.283185307"), ("e^1", "2.718281828"), ("=pi", "3.141592654"), ("=e", "2.718281828"),
            ("sqrt 16", "4"), ("sqrt(16)", "4"), ("sqrt2", "1.414213562"), ("sqrt(-1)", nil),
            ("sin(0)", "0"), ("cos 0", "1"), ("sin(90°)", "1"), ("cos(180 degrees)", "-1"),
            ("asin 1", "1.570796327"), ("acos 2", nil), ("asin(-2)", nil), ("atan 1", "0.7853981634"),
            ("tan(pi/2)", nil), ("ln(e)", "1"), ("ln 0", nil), ("ln(-1)", nil),
            ("log 1000", "3"), ("log10(100)", "2"), ("log2 8", "3"), ("log2(1024)", "10"), ("log(8, 2)", "3"),
            ("log(0)", nil), ("log(8, 1)", nil),
            ("abs(-5)", "5"), ("abs(-5.5)", "5.5"), ("round 2.5", "3"), ("round(-2.5)", "-3"),
            ("round(2.567, 2)", "2.57"), ("round(2.675, 2)", "2.68"), ("round(1234.5)", "1,235"),
            ("floor(-2.5)", "-3"), ("floor 2.9", "2"), ("ceil 2.1", "3"), ("ceil(-2.1)", "-2"),
            ("min(3, 1, 2)", "1"), ("max(4, 9, 2)", "9"), ("max(1,2)", "2"), ("min(5)", "5"),
            ("max(1,234)", "234"),       // glued commas in min/max/round/log separate arguments
            ("max(100,200,300)", "300"), ("round(2.567,2)", "2.57"), ("log(8,2)", "3"),
            ("sqrt(16) * 0.1", "0.4"), ("sqrt(4, 2)", nil), ("round(1, 2, 3)", nil),
            ("sin(cos(0))", "0.8414709848"), ("SQRT(16)", "4"), ("Sin(PI)", "0"),
        ])
    }

    /// Thousands separators inside function parentheses. One-argument
    /// functions read a comma as they would anywhere else. min/max/round/log
    /// read glued commas as argument separators unless the list is spaced
    /// (", " or ";"), in which case "," + exactly three digits is grouping.
    func testThousandsSeparatorsInsideFunctions() {
        expect([
            ("sqrt(1,000,000)", "1,000"), ("abs(-1,500)", "1,500"), ("floor(12,345.67)", "12,345"),
            ("ceil(1,234.5)", "1,235"), ("ln(1,000)", "6.907755279"), ("log10(1,000)", "3"), ("log2(1,024)", "10"),
            ("sin(1,000 * 0)", "0"), ("sqrt(1,5)", "1.224744871"),          // lenient decimal comma, as outside
            ("min(1,000, 2,000)", "1,000"), ("max(1,234, 5,678)", "5,678"), ("max(1,234.5, 2)", "1,234.5"),
            ("round(1,234.567, 2)", "1,234.57"), ("log(1,000, 10)", "3"), ("max(1,000; 2)", "1,000"),
            ("min(1,000,000, 2)", "2"), ("max(1,234,567, 1)", "1,234,567"),
            // Not valid groups, so still separators even in a spaced list.
            ("max(1,2, 3)", "3"), ("max(12,34, 5)", "34"), ("max(0,500, 3)", "500"), ("max(1234,567, 2)", "1,234"),
            ("max(1,2345, 3)", "2,345"), ("max(1.5,200, 3)", "200"),
            // Nested lists are judged one by one.
            ("max(1,000, min(2,3))", "1,000"), ("max(min(1,000, 2,000),3)", "1,000"),
            ("sqrt(max(1,000,000, 4))", "1,000"),
        ])
        // The kit can read its own display back inside a function.
        XCTAssertEqual(en.evaluate("abs(" + (en.evaluate("1234.5*1000")?.display ?? "") + ")")?.display, "1,234,500")
        // Comma-decimal formats are unchanged: ";" or ", " separates.
        expect(de, [
            ("sqrt(1.000.000)", "1.000"), ("sqrt(2,25)", "1,5"), ("max(1.000, 2.000)", "2.000"),
            ("round(1.234,567; 2)", "1.234,57"), ("max(1,5;2)", "2"),
        ])
    }

    func testParenlessFunctions() {
        expect([
            ("sin 2pi", "0"), ("cos 2pi", "1"), ("cos 2 pi", "1"), ("sqrt 2pi", "2.506628275"), ("sin -2pi", "0"),
            ("sin 2 * pi", "2.856642116"),     // an explicit operator ends the operand
            ("2 sqrt 16", "8"), ("sqrt 16 + 9", "13"), ("sqrt 4 e", "3.297442541"), ("sin pi", "0"),
            ("sqrt 2 * 3", "4.242640687"), ("sin pi 2", nil),
            ("log20", "1.301029996"), ("log25", "1.397940009"), ("log100", "2"), ("log16", "1.204119983"),
            ("log2 8", "3"), ("log2(8)", "3"), ("log10 100", "2"), ("log10(100)", "2"), ("log28", "1.447158031"),
            ("log102", "2.008600172"), ("log2", nil), ("log10", nil), ("5 m25", nil), ("1 m2 in ft2", "10.76391042 ft²"),
        ])
    }

    func testOfNeedsAShare() {
        expect([
            ("20% of 150", "30"), ("1/2 of 30", "15"), ("0.5 of 30", "15"),
            ("7 of 9", nil), ("2 of 3", nil), ("1 of 1", nil),
        ])
    }

    func testRemainderLimits() {
        expect([
            ("1e20 mod 7", "2"), ("1e30 mod 7", "1"), ("2^60 mod 7", "1"), ("sqrt(2) mod 1", "0.4142135624"),
            ("123456789012345678901234567890 mod 1000", "890"), ("-7.5 mod 2", "-1.5"),
            // The quotient would need digits the kit does not hold: no answer, not a wrong one.
            ("1e39 mod 7", nil), ("1e40 mod 7", nil), ("1e39 % 7", nil), ("2^130 mod 10", nil),
            ("1e70 mod 7", nil), ("pi*1e17 mod 7", nil),
        ])
    }

    /// Only rounding noise is swept to zero; small real differences stay.
    func testCancellation() throws {
        expect([
            ("sqrt(2)^2-2", "0"), ("sqrt(3)^2 - 3", "0"), ("pi - 3.141592653589793", "0"), ("1/3*3-1", "0"),
            ("2/3-1/3-1/3", "0"), ("0.1+0.2-0.3", "0"), ("1/3 - 0.3333333333", "3.333333333e-11"),
            ("1 - cos(0.000001)", "5.000444503e-13"), ("e^(1e-13) - 1", "9.992007222e-14"),
        ])
        let large = try XCTUnwrap(en.evaluate("1e14 + sqrt(2) - 1e14"))
        XCTAssertEqual(large.value, 2.0.squareRoot(), accuracy: 0.02)
    }

    func testSmallAndSubnormalValues() throws {
        expect([
            ("1/3e18", "3.333333333e-19"), ("1/3e30", "3.333333333e-31"), ("1e-30/3", "3.333333333e-31"),
            ("1 ns in yr", "3.168873851e-17 yr"), ("71e-320+0", "7.1e-319"), ("-71e-320+0", "-7.1e-319"),
            ("1275e-324*1", "1.275e-321"), ("1291e-320*1", "1.291e-317"), ("1e-310*1", "1e-310"),
            ("5e-324*1", "5e-324"), ("1.7e308*1", "1.7e308"), ("2^-200", "6.223015278e-61"),
        ])
        // plain reads back as the value, even in the subnormal range.
        for q in ["71e-320+0", "1275e-324*1", "1/3e18", "5e-324*1"] {
            let r = try XCTUnwrap(en.evaluate(q), q)
            let back = try XCTUnwrap(Double(r.plain), q)
            XCTAssertEqual(back, r.value, accuracy: abs(r.value) * 1e-9, q)
        }
        XCTAssertEqual(en.evaluate("1/3e18")?.value ?? 0, 1.0 / 3e18, accuracy: 1e-30)
    }

    func testFactorial() {
        expect([
            ("5!", "120"), ("0!", "1"), ("1!", "1"), ("3!!", "720"), ("5!+1", "121"), ("2*3!", "12"),
            ("20!", "2,432,902,008,176,640,000"), ("25!", "1.551121004e25"),
            ("170!", "7.257415615e306"), ("171!", nil), ("(-1)!", nil), ("2.5!", "3.32335097"),
            ("1000000!", nil),
        ])
        XCTAssertEqual(en.evaluate("25!")?.decimalValue, dec("15511210043330985984000000"))
    }

    func testPercentForms() {
        expect([
            ("20% of 150", "30"), ("150 + 20%", "180"), ("150 - 20%", "120"), ("20% off 150", "120"),
            ("20%of150", "30"), ("15% of 80", "12"), ("7.5% of 200", "15"), ("100 + 10% + 10%", "121"),
            ("50% * 200", "100"), ("200 * 50%", "100"), ("20%", "0.2"), ("20% + 5%", "0.25"),
            ("19.99 + 8.25%", "21.639175"), ("(100 + 50) - 10%", "135"),
            ("10 % 3", "1"), ("10%3", "1"),          // followed by an operand: modulo
            ("5 off 150", nil),
        ])
    }

    func testDivisionByZeroAndOverflowGiveNoAnswer() {
        expect([
            ("5/0", nil), ("5/0.0", nil), ("5 % 0", nil), ("5/(2-2)", nil), ("0^-1", nil),
            ("9^9^9", nil), ("170!*170!", nil), ("10^400", nil), ("0^0", "1"), ("5/0.5", "10"),
            ("(-8)^(1/3)", nil),
        ])
    }

    func testLargeAndSmallMagnitudes() {
        expect([
            ("10^15", "1,000,000,000,000,000"), ("2^64", "18,446,744,073,709,551,616"), ("10^21", "1e21"),
            ("1/1000000000", "0.000000001"), ("1e-50*1e-50*1e-50", "1e-150"),
            ("99999999999999999999999999999999999999*99999999999999999999999999999999999999", "1e76"),
            ("2^200", "1.606938044e60"), ("2^-200", "6.223015278e-61"),
            ("-1e30", "-1e30"), ("12345678901234567890", "12,345,678,901,234,567,890"),
        ])
    }
}
