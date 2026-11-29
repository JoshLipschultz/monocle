import XCTest
import MonocleCore
import MonocleTestSupport
import CalcKit
@testable import MonocleCalc

/// `CalcService` for Instant Send (design/WAVE6.md "instant-calculate"): one answer for held text.
@MainActor
final class CalcHeldTextTests: XCTestCase {
    private func fixture(currency: String? = "EUR", rates: FakeRates? = nil) -> (CalcFixture, any CalcService) {
        let f = CalcFixture()
        if let rates { f.registrar.provide(CurrencyRateSource.self, rates) }
        // The fixture registers with en_US; the default currency is set on the provider under test here.
        let provider = CalcProvider(format: .standard, locale: Locale(identifier: "en_US"), defaultCurrency: currency) {
            [weak registrar = f.registrar] in registrar?.service(CurrencyRateSource.self)
        }
        provider.start(host: f.host)
        return (f, provider)
    }

    func testTheModulePublishesTheService() throws {
        let f = CalcFixture()
        defer { f.tearDown() }
        let service = try XCTUnwrap(f.registrar.service(CalcService.self))
        XCTAssertEqual(service.answer(forHeldText: "2+2")?.display, "4")
    }

    func testAnExpressionAndAUnitConversion() throws {
        let (f, calc) = fixture()
        defer { f.tearDown() }
        let answer = try XCTUnwrap(calc.answer(forHeldText: "  1,299 * 0.8\n"))
        XCTAssertEqual(answer.display, "1,039.2")
        XCTAssertEqual(answer.plain, "1039.2")
        XCTAssertEqual(answer.expression, "1,299 * 0.8")
        XCTAssertEqual(answer.expressionAndResult, "1,299 \u{00D7} 0.8 = 1,039.2")
        XCTAssertNil(answer.ratesNote)
        // CalcKit's unit formatter, as for a typed query ("3.106855961 mi"; the design guessed "3.11 mi").
        XCTAssertEqual(calc.answer(forHeldText: "5 km in mi")?.display, "3.106855961 mi")
    }

    func testALoneAmountIsConvertedToTheDefaultCurrencyFromCachedRates() throws {
        let rates = FakeRates()
        let (f, calc) = fixture(currency: "EUR", rates: rates)
        defer { f.tearDown() }
        let answer = try XCTUnwrap(calc.answer(forHeldText: "45 usd"))
        XCTAssertTrue(answer.display.hasSuffix("EUR"), answer.display)
        XCTAssertEqual(answer.expression, "45 usd in EUR")
        XCTAssertEqual(answer.ratesNote, nil, "the fake's rates are from the fixture clock's own moment")
    }

    func testOldRatesAreDated() throws {
        let rates = FakeRates()
        rates.ratesDate = Date(timeIntervalSince1970: 1_800_000_000 - 3 * 86_400)
        let (f, calc) = fixture(rates: rates)
        defer { f.tearDown() }
        let note = try XCTUnwrap(calc.answer(forHeldText: "100 usd in eur")?.ratesNote)
        XCTAssertTrue(note.hasPrefix("Rates from "), note)
    }

    func testWithoutRatesThereIsNoCurrencyAnswer() {
        let (f, calc) = fixture(rates: nil)
        defer { f.tearDown() }
        XCTAssertNil(calc.answer(forHeldText: "45 usd"))
        XCTAssertNil(calc.answer(forHeldText: "45 usd in eur"))
    }

    func testTextThatIsNotAnAnswer() {
        let (f, calc) = fixture(rates: FakeRates())
        defer { f.tearDown() }
        for text in ["hello world", "42", "5 km", "1e-", "", String(repeating: "1+", count: 120) + "1"] {
            XCTAssertNil(calc.answer(forHeldText: text), text)
        }
    }

    func testDatesPhoneNumbersAndALonePercentageAreNotSums() {
        let (f, calc) = fixture()
        defer { f.tearDown() }
        for text in ["2026-11-29", "555-1234", "1/2/2026", "12%", "-5"] {
            XCTAssertNil(calc.answer(forHeldText: text), text)
        }
        // One unspaced separator between numbers is read the same way: in a page "10/4" is more
        // often a date and "100-20" a range than a sum. Spaced, either is a sum.
        for text in ["10/4", "3.5/2", "100-20"] { XCTAssertNil(calc.answer(forHeldText: text), text) }
        XCTAssertEqual(calc.answer(forHeldText: "10 / 4")?.display, "2.5")
        XCTAssertEqual(calc.answer(forHeldText: "10 - 3")?.display, "7", "spaced, it is a sum")
        XCTAssertEqual(calc.answer(forHeldText: "1,299*0.8")?.display, "1,039.2")
        XCTAssertEqual(calc.answer(forHeldText: "20% of 50")?.display, "10")
    }

    func testAnAmountAlreadyInTheDefaultCurrencyIsNotAnAnswer() {
        let (f, calc) = fixture(currency: "USD", rates: FakeRates())
        defer { f.tearDown() }
        XCTAssertNil(calc.answer(forHeldText: "45 usd"))
        XCTAssertEqual(calc.answer(forHeldText: "45 eur")?.expression, "45 eur in USD")
    }

    func testSwitchedOffAnswersNothing() {
        let (f, calc) = fixture()
        defer { f.tearDown() }
        (calc as? CalcProvider)?.setEnabled(false)
        XCTAssertNil(calc.answer(forHeldText: "2+2"))
    }
}
