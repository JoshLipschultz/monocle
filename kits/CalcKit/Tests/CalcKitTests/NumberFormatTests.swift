import XCTest
import CalcKit

final class NumberFormatTests: XCTestCase {
    func testEnglishSeparators() {
        expect([
            ("1,234.5*2", "2,469"), ("1,234,567+1", "1,234,568"), ("1,234+1", "1,235"),
            ("1,5+1", "2.5"),              // not a valid thousands group, so a decimal comma
            ("1.234,5+1", "1,235.5"),      // both present: the last one is the decimal separator
            ("1.234.567,5+0", "1,234,567.5"),
            (".5+.5", "1"), ("2.+1", "3"), ("0.50+0", "0.5"), ("007+1", "8"),
            ("1.2.3.4", nil), ("1,23,4", nil), ("1,2345,678", nil), ("1..2", nil), ("1.,2", nil),
            ("2+3,", "5"),                 // comma just typed, more digits to come
            ("0,125*2", "0.25"), ("0,5+0,5", "1"), ("0.125*2", "0.25"),   // a group of "0" is never thousands
            ("012,345+0", "12.345"),
        ])
        XCTAssertEqual(en.evaluate("1,234.5*2")?.plain, "2469")
        XCTAssertEqual(en.evaluate("1234567.25+0")?.display, "1,234,567.25")
        XCTAssertEqual(en.evaluate("1234567.25+0")?.plain, "1234567.25")
        XCTAssertEqual(en.evaluate("-1234567.25+0")?.display, "-1,234,567.25")
    }

    func testGermanSeparators() {
        expect(de, [
            ("1.234,5 * 2", "2.469"), ("0,1+0,2", "0,3"), ("1.234+1", "1.235"), ("1,234+1", "2,234"),
            ("1,234.5+1", "1.235,5"),     // the "1,234.5" form still reads as 1234.5
            ("1.5+1", "2,5"),             // not a valid thousands group, so a decimal point
            ("1/3", "0,3333333333"), ("2,5e3", "2.500"), (",5+,5", "1"), ("3,+1", "4"),
            ("max(1;2)", "2"), ("max(1,5;2)", "2"), ("max(1, 2)", "2"), ("max(1,2)", "1,2"),
            ("1000000*3", "3.000.000"), ("1.2.3", nil),
            ("0.125*2", "0,25"), ("0,125*2", "0,25"), ("0.500+1", "1,5"),
        ])
        XCTAssertEqual(de.evaluate("1.234,5 * 2")?.plain, "2469")
        XCTAssertEqual(de.evaluate("0,1+0,2")?.plain, "0,3")
        XCTAssertEqual(de.evaluate("0,1+0,2")?.value, 0.3)
    }

    func testSpaceGroupedFormat() {
        expect(fr, [
            ("1 234,5 + 1", "1\u{202F}235,5"), ("1\u{202F}234,5 + 1", "1\u{202F}235,5"),
            ("1\u{A0}234 567 + 1", "1\u{202F}234\u{202F}568"),
            ("2 + 3", "5"), ("12 34", nil), ("1 2345", nil), ("0,5 + 0,25", "0,75"),
        ])
        // In a format that does not group with spaces, a space never joins digits.
        expect([("1 234 + 1", nil)])
    }

    func testApostropheGroupedFormat() {
        expect(ch, [
            ("1'234.5 + 1", "1\u{2019}235.5"), ("1\u{2019}234\u{2019}567 + 1", "1\u{2019}234\u{2019}568"),
            ("1'23 + 1", nil),
        ])
        expect([("1'234 + 1", nil)])
    }

    func testFormatFromLocale() {
        let german = NumberFormat(locale: Locale(identifier: "de_DE"))
        XCTAssertEqual(german.decimalSeparator, ",")
        XCTAssertEqual(german.groupingSeparator, ".")
        let american = NumberFormat(locale: Locale(identifier: "en_US"))
        XCTAssertEqual(american, NumberFormat.standard)
        XCTAssertEqual(Calculator(format: german).evaluate("1.234,5 * 2")?.display, "2.469")
    }

    func testIndianGrouping() {
        let format = NumberFormat(locale: Locale(identifier: "en_IN"))
        XCTAssertTrue(format.usesIndianGrouping)
        XCTAssertTrue(NumberFormat(locale: Locale(identifier: "hi_IN")).usesIndianGrouping)
        XCTAssertFalse(NumberFormat(locale: Locale(identifier: "en_GB")).usesIndianGrouping)
        let india = Calculator(format: format)
        expect(india, [
            ("12,34,567.5 + 0", "12,34,567.5"), ("1,23,456 + 0", "1,23,456"), ("1,00,00,000 * 1", "1,00,00,000"),
            ("1,234,567 + 0", "12,34,567"),            // the western form is still read
            ("12,345 + 1", "12,346"), ("1234567 * 10", "1,23,45,670"), ("999 + 1", "1,000"),
            ("123,45,678 + 0", nil), ("1,23,45 + 0", nil), ("12,3,456 + 0", nil),
        ])
        XCTAssertEqual(india.evaluate("12,34,567.5 + 0")?.value, 1_234_567.5)
        XCTAssertEqual(india.evaluate("12,34,567.5 + 0")?.plain, "1234567.5")
        // What it displays, it reads back.
        XCTAssertEqual(india.evaluate("24,69,135.782 + 0")?.display, "24,69,135.782")
        // Outside such a format, two-digit groups are not thousands separators.
        expect([("12,34,567 + 0", nil), ("1,23,456 + 0", nil)])
    }

    /// A locale whose separators are neither "." nor "," falls back to the
    /// standard format, so the display is always something that reads back.
    func testLocalesWithOtherSeparatorsFallBack() {
        for id in ["ar_SA", "ar_EG", "fa_IR"] {
            XCTAssertEqual(NumberFormat(locale: Locale(identifier: id)), NumberFormat.standard, id)
        }
        for id in ["en_US", "de_DE", "fr_FR", "de_CH", "sv_SE", "ru_RU", "pl_PL", "pt_BR", "es_ES", "en_IN", "hi_IN", "ar_SA"] {
            let calc = Calculator(format: NumberFormat(locale: Locale(identifier: id)))
            let shown = calc.evaluate("1234567.891 * 2")?.display
            XCTAssertNotNil(shown, id)
            XCTAssertEqual(calc.evaluate((shown ?? "") + " + 0")?.display, shown, "\(id) cannot read back its own display")
        }
    }

    func testFormatSanitising() {
        // An unusable decimal separator falls back to "."; a grouping separator
        // equal to the decimal separator is dropped.
        let odd = NumberFormat(decimalSeparator: "x", groupingSeparator: ".")
        XCTAssertEqual(odd.decimalSeparator, ".")
        XCTAssertEqual(odd.groupingSeparator, "")
        XCTAssertEqual(Calculator(format: odd).evaluate("1000*1000")?.display, "1000000")
        let none = Calculator(format: NumberFormat(decimalSeparator: ".", groupingSeparator: ""))
        XCTAssertEqual(none.evaluate("1234.5*2")?.display, "2469")
    }

    func testDisplayAndPlainShapes() {
        let r = en.evaluate("5 km in m")!
        XCTAssertEqual(r.display, "5,000 m")
        XCTAssertEqual(r.plain, "5000")
        XCTAssertEqual(r.unit, "m")
        XCTAssertEqual(r.value, 5000)
        XCTAssertFalse(r.isPartial)
        XCTAssertFalse(r.isTrivial)
        let n = en.evaluate("2+2")!
        XCTAssertNil(n.unit)
        XCTAssertEqual(n.decimalValue, 4)
        // Irrational results have no decimal form.
        XCTAssertNil(en.evaluate("sqrt 2")!.decimalValue)
    }
}
