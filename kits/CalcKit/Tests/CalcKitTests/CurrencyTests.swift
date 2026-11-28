import XCTest
import CalcKit

final class CurrencyTests: XCTestCase {
    func testSpecExamples() {
        expect([("100 usd in eur", "80.00 EUR"), ("€20 to gbp", "16.00 GBP")])
        let r = en.evaluate("100 usd in eur")!
        XCTAssertEqual(r.plain, "80.00")
        XCTAssertEqual(r.unit, "EUR")
        XCTAssertEqual(r.value, 80)
        XCTAssertEqual(r.decimalValue, 80)
    }

    func testFormsOfWritingAnAmount() {
        expect([
            ("$100 in eur", "80.00 EUR"), ("100$ in eur", "80.00 EUR"), ("usd 100 in eur", "80.00 EUR"),
            ("100 dollars in euros", "80.00 EUR"), ("100 USD to EUR", "80.00 EUR"),
            ("100 eur in jpy", "16,000 JPY"), ("1 jpy in eur", "0.00625 EUR"), ("£8 in €", "10.00 EUR"),
            ("$1,234.50 * 2", "2,469.00 USD"), ("100 usd + 50 eur in usd", "162.50 USD"),
            ("100 usd + 50 eur", "162.50 USD"), ("€(20 + 5) in gbp", "20.00 GBP"),
            ("100 eur in eur", "100.00 EUR"), ("$10 / $4", "2.5"), ("$19.99 * 3", "59.97 USD"),
            ("100 usd + 10% in eur", "88.00 EUR"), ("10 usd in eur in gbp", "6.40 GBP"),
        ])
        expect(de, [("1.000 usd in eur", "800,00 EUR"), ("€20,50 to gbp", "16,40 GBP")])
    }

    func testRoundingToMinorUnits() {
        let rates = FixedRates(base: "USD", perBase: ["EUR": dec("0.923456"), "JPY": dec("151.337"), "KWD": dec("0.30712")])
        let c = Calculator(rates: rates)
        XCTAssertEqual(c.evaluate("100 usd in eur")?.display, "92.35 EUR")
        XCTAssertEqual(c.evaluate("100 usd in jpy")?.display, "15,134 JPY")
        XCTAssertEqual(c.evaluate("100 usd in kwd")?.display, "30.712 KWD")
        // The value itself is not rounded.
        XCTAssertEqual(c.evaluate("100 usd in eur")?.decimalValue, dec("92.3456"))
        XCTAssertEqual(c.evaluate("0 usd in eur")?.display, "0.00 EUR")
        XCTAssertEqual(c.evaluate("1 eur in usd")?.display, "1.08 USD")
    }

    func testUnknownCurrencyOrMissingProviderGivesNoAnswer() {
        expect([
            ("100 chf in usd", nil), ("100 usd in km", nil), ("5 km in usd", nil),
            ("100 usd * 2 eur", nil), ("100 francs in usd", nil), ("100 usd in chf + 1", nil),
        ])
        // An unknown word in the target position is treated as a unit name
        // still being typed: the amount so far, flagged partial and trivial.
        let unknown = en.evaluate("100 usd in chf")
        XCTAssertEqual(unknown?.display, "100.00 USD")
        XCTAssertEqual(unknown?.isPartial, true)
        XCTAssertEqual(unknown?.isTrivial, true)
        let bare = Calculator()
        XCTAssertNil(bare.evaluate("100 usd in eur"))
        XCTAssertNil(bare.evaluate("100 dollars in euros"))
        // A symbol is recognised without a provider, but cannot be converted.
        XCTAssertEqual(bare.evaluate("€20")?.display, "20.00 EUR")
        XCTAssertEqual(bare.evaluate("€20 to gbp")?.display, "20.00 EUR")
        XCTAssertEqual(bare.evaluate("€20 to gbp")?.isPartial, true)
        XCTAssertNil(bare.evaluate("€20 to £"))
        XCTAssertEqual(bare.evaluate("€20 + €5")?.display, "25.00 EUR")
    }

    func testMisbehavingProviderNeverProducesGarbage() {
        for answer: Decimal? in [nil, Decimal.nan, 0, -1] {
            let c = Calculator(rates: StubRates(answer: answer))
            XCTAssertNil(c.evaluate("100 usd in eur"), "rate \(String(describing: answer))")
        }
        for exponent in [-127, -120, -60, 60, 120, 127] {
            let extreme = Calculator(rates: StubRates(answer: Decimal(sign: .plus, exponent: exponent, significand: 9)))
            // 100 x 9e(exponent): a definite, finite answer every time.
            let r = extreme.evaluate("100 usd in eur")
            XCTAssertEqual(r?.display, "9e\(exponent + 2) EUR", "rate 9e\(exponent)")
            XCTAssertEqual(r?.value.isFinite, true)
        }
        // A provider that claims every three-letter word is a currency.
        let greedy = Calculator(rates: StubRates(answer: 2))
        XCTAssertEqual(greedy.evaluate("100 abc in xyz")?.display, "200.00 XYZ")
        // Units win over currency codes that spell the same word.
        XCTAssertEqual(greedy.evaluate("2 min in s")?.display, "120 s")
    }

    /// An amount that minor-unit rounding would wipe out or distort by more
    /// than 1% is shown with its real digits; ordinary amounts keep minor units.
    func testAmountsBelowMinorUnitsKeepTheirDigits() {
        expect([
            ("0.5 jpy in eur", "0.003125 EUR"), ("3 jpy in eur", "0.01875 EUR"), ("0.001 usd in jpy", "0.128 JPY"),
            ("0.004 usd * 1", "0.004 USD"), ("-0.004 usd * 1", "-0.004 USD"), ("7.5 jpy * 1", "7.5 JPY"),
            ("0.05 eur * 1", "0.05 EUR"), ("0.5 eur * 1", "0.50 EUR"), ("1 eur / 3", "0.33 EUR"),
            // Ordinary sub-unit amounts keep minor units; tiny ones get four digits, not ten.
            ("$0.40 / 3", "0.13 USD"), ("$0.25 / 3", "0.08 USD"), ("$0.02 / 3", "0.006667 USD"), ("0.01 usd / 3", "0.003333 USD"),
            ("0.055 eur * 1", "0.055 EUR"), ("1 jpy in eur", "0.00625 EUR"), ("$1e-20 * 1", "1e-20 USD"),
            ("1.005 usd * 1", "1.01 USD"), ("0 usd in eur", "0.00 EUR"), ("100 eur in jpy", "16,000 JPY"),
        ])
        let r = en.evaluate("0.5 jpy in eur")
        XCTAssertEqual(r?.plain, "0.003125")
        XCTAssertEqual(r?.value, 0.003125)
    }

    func testPoundsAsSterling() {
        expect([
            ("100 usd in pounds", "64.00 GBP"), ("100 usd in pound", "64.00 GBP"), ("£100 in pounds", "100.00 GBP"),
            ("€20 to pounds", "16.00 GBP"),
            ("2 pounds in kg", "0.90718474 kg"), ("1 kg in pounds", "2.204622622 lb"),   // still a mass elsewhere
            ("100 pounds in usd", nil),                                                    // a mass cannot become money
        ])
        // No provider, or one without GBP: no sterling (and a mass is no target for money).
        XCTAssertNil(Calculator().evaluate("€20 to pounds"))
        let noGBP = Calculator(rates: FixedRates(base: "EUR", perBase: ["USD": 2]))
        XCTAssertNil(noGBP.evaluate("100 usd in pounds"))
    }

    /// The provider is only asked about three ASCII letters, and a unit
    /// name is never offered to it as a prefix code.
    func testWhatTheProviderIsAsked() {
        let greedy = Calculator(rates: StubRates(answer: 2))
        expect(greedy, [("5 °m", nil), ("5 µk", nil), ("cup 5", nil), ("min 5", "5"), ("abc 5", "5.00 ABC")])
    }

    func testFixedRates() {
        let r = FixedRates(base: "eur", perBase: ["usd": dec("1.25"), "bad": .nan, "neg": -3, "zero": 0])
        XCTAssertTrue(r.isCurrency("EUR"))
        XCTAssertTrue(r.isCurrency("USD"))
        XCTAssertFalse(r.isCurrency("BAD"))
        XCTAssertFalse(r.isCurrency("NEG"))
        XCTAssertFalse(r.isCurrency("ZERO"))
        XCTAssertEqual(r.rate(from: "EUR", to: "USD"), dec("1.25"))
        XCTAssertEqual(r.rate(from: "USD", to: "EUR"), dec("0.8"))
        XCTAssertEqual(r.rate(from: "USD", to: "USD"), 1)
        XCTAssertNil(r.rate(from: "USD", to: "CHF"))
    }
}
