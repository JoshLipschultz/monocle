import XCTest
@testable import CurrencyKit

final class CurrencyParserTests: XCTestCase {
    func testBriefExamples() {
        let expected: [String: String] = [
            "$": "USD", "usd": "USD", "dollar": "USD", "dollars": "USD",
            "€": "EUR", "eur": "EUR", "euro": "EUR", "euros": "EUR",
            "£": "GBP", "gbp": "GBP", "quid": "GBP",
            "¥": "JPY", "jpy": "JPY", "yen": "JPY",
        ]
        for (text, code) in expected { XCTAssertEqual(CurrencyParser.code(for: text), code, text) }
    }

    func testCaseWhitespaceAndPlurals() {
        let expected: [String: String] = [
            "USD": "USD", "Usd": "USD", "uSd": "USD", " usd ": "USD", "\tEUR\n": "EUR", "Dollars": "USD",
            "EUROS": "EUR", "Pounds": "GBP", "pound sterling": "GBP", "British Pounds": "GBP", "Swiss Francs": "CHF",
            "swiss   franc": "CHF", " new  zealand\tdollars ": "NZD", "bucks": "USD", "US$": "USD", "us dollars": "USD",
            "A$": "AUD", "au$": "AUD", "C$": "CAD", "HK$": "HKD", "NZ$": "NZD", "R$": "BRL", "zł": "PLN", "ZŁ": "PLN",
            "Kč": "CZK", "₹": "INR", "rupees": "INR", "₩": "KRW", "won": "KRW", "yuan": "CNY", "RMB": "CNY",
            "元": "CNY", "円": "JPY", "cn¥": "CNY", "kronor": "SEK", "Danish Kroner": "DKK", "norwegian krone": "NOK",
            "chf": "CHF", "francs": "CHF", "pesos": "MXN", "rand": "ZAR", "baht": "THB", "₺": "TRY", "₪": "ILS",
            "shekels": "ILS", "roubles": "RUB", "rubles": "RUB", "reais": "BRL", "forint": "HUF", "złoty": "PLN",
        ]
        for (text, code) in expected { XCTAssertEqual(CurrencyParser.code(for: text), code, text.debugDescription) }
    }

    func testRejectsJunk() {
        for text in ["", " ", "\n", "kr", "krone", "xyz", "the", "cat", "us", "usdd", "usd1", "100 usd", "usd 100",
                     "$$", "$ $", "€uro", "dollar!", "do llar", "u s d", "ＵＳＤ", "💵", "USD\u{0}", "null",
                     String(repeating: "dollar ", count: 50), String(repeating: "$", count: 41),
                     String(repeating: " ", count: 5000) + "usd"] {
            XCTAssertNil(CurrencyParser.code(for: text), text.prefix(30).debugDescription)
        }
    }

    func testEveryCodeNameAndAliasResolvesToItsOwnCurrency() {
        XCTAssertEqual(CurrencyTable.aliasIndex.conflicts, [], "an alias is claimed by two currencies")
        XCTAssertGreaterThanOrEqual(CurrencyTable.all.count, 40)
        XCTAssertEqual(Set(CurrencyTable.all.map(\.code)).count, CurrencyTable.all.count)
        for info in CurrencyTable.all {
            XCTAssertEqual(info.code.utf8.count, 3)
            XCTAssertEqual(info.code, info.code.uppercased())
            XCTAssertFalse(info.name.isEmpty)
            XCTAssertFalse(info.symbol.isEmpty)
            XCTAssertTrue((0...3).contains(info.minorUnits))
            XCTAssertEqual(CurrencyParser.code(for: info.code), info.code)
            XCTAssertEqual(CurrencyParser.code(for: info.code.lowercased()), info.code)
            XCTAssertEqual(CurrencyParser.code(for: info.name), info.code, info.name)
            for alias in info.aliases {
                XCTAssertEqual(alias, alias.lowercased(), "aliases are stored lower case")
                XCTAssertEqual(CurrencyParser.code(for: alias), info.code, alias)
                XCTAssertEqual(CurrencyParser.code(for: "  " + alias.uppercased() + " "), info.code, alias)
            }
        }
    }

    /// Every currency in the realistic fixture has a table entry.
    func testCoversTheReferenceRateSet() throws {
        let table = try Frankfurter.decode(utf8(Fixtures.latestEUR))
        for code in table.rates.keys { XCTAssertNotNil(CurrencyTable.info(for: code), code) }
    }

    func testInfoLookup() {
        XCTAssertEqual(CurrencyTable.info(for: "USD")?.symbol, "$")
        XCTAssertEqual(CurrencyTable.info(for: "eur")?.symbol, "€")
        XCTAssertEqual(CurrencyTable.info(for: "gbp")?.name, "pound sterling")
        XCTAssertEqual(CurrencyTable.info(for: "JPY")?.minorUnits, 0)
        for unknown in ["", "XXX", "US", "dollar", "$"] { XCTAssertNil(CurrencyTable.info(for: unknown), unknown) }
    }

    func testRounding() {
        XCTAssertEqual(CurrencyTable.rounded(num("108.005"), code: "USD"), num("108.01"))
        XCTAssertEqual(CurrencyTable.rounded(num("108.004"), code: "usd"), num("108"))
        XCTAssertEqual(CurrencyTable.rounded(num("-108.005"), code: "USD"), num("-108.01"))
        XCTAssertEqual(CurrencyTable.rounded(num("16342.5"), code: "JPY"), 16343)
        XCTAssertEqual(CurrencyTable.rounded(num("1.999"), code: "XXX"), 2)
        XCTAssertEqual(CurrencyTable.rounded(0, code: "EUR"), 0)
        XCTAssertTrue(CurrencyTable.rounded(.nan, code: "EUR").isNaN)
        XCTAssertEqual(CurrencyTable.rounded(Decimal(1) / Decimal(3), code: "EUR"), num("0.33"))
    }
}
