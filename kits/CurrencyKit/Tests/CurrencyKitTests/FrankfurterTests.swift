import XCTest
@testable import CurrencyKit

final class FrankfurterRequestTests: XCTestCase {
    func testDefaultURL() {
        XCTAssertEqual(Frankfurter.latestRatesURL(base: "EUR")?.absoluteString,
                       "https://api.frankfurter.dev/v1/latest?base=EUR")
        XCTAssertEqual(Frankfurter.latestRatesURL(base: "usd")?.absoluteString,
                       "https://api.frankfurter.dev/v1/latest?base=USD")
    }

    func testConfigurableEndpoint() {
        let endpoint = Frankfurter.Endpoint(latestURL: "https://rates.example/latest?x=1&from=ZZZ#frag", baseParameter: "from")
        XCTAssertEqual(Frankfurter.latestRatesURL(base: "GBP", endpoint: endpoint)?.absoluteString,
                       "https://rates.example/latest?x=1&from=GBP")
    }

    func testRejectsBadInput() {
        for base in ["", "EU", "EURO", "E R", "€", "U$D", "12A"] {
            XCTAssertNil(Frankfurter.latestRatesURL(base: base), base.debugDescription)
        }
        for url in ["http://api.frankfurter.dev/v1/latest", "file:///tmp/latest", "ftp://x/latest", "", "not a url",
                    "https://", "/v1/latest"] {
            XCTAssertNil(Frankfurter.latestRatesURL(base: "EUR", endpoint: .init(latestURL: url)), url.debugDescription)
        }
        XCTAssertNil(Frankfurter.latestRatesURL(base: "EUR", endpoint: .init(baseParameter: "")))
    }

    func testRealTransportRefusesNonHTTPSBeforeAnyIO() async {
        XCTAssertNoThrow(try URLSessionRateTransport.validate(URL(string: "https://api.frankfurter.dev/v1/latest")!))
        for text in ["http://example.invalid/latest", "file:///nonexistent/CurrencyKit/latest", "data:text/plain,hi"] {
            do {
                _ = try await URLSessionRateTransport().fetch(URL(string: text)!)
                XCTFail("fetched \(text)")
            } catch {
                XCTAssertEqual(error as? RateTransportError, .unsupportedURL, text)
            }
        }
    }
}

final class FrankfurterDecoderTests: XCTestCase {
    private func decode(_ json: String, expectedBase: String? = nil) -> Result<RateTable, Frankfurter.DecodeError> {
        do { return .success(try Frankfurter.decode(utf8(json), expectedBase: expectedBase)) } catch { return .failure(error) }
    }

    private func assertFails(_ json: String, _ expected: Frankfurter.DecodeError, expectedBase: String? = nil,
                             file: StaticString = #filePath, line: UInt = #line) {
        switch decode(json, expectedBase: expectedBase) {
        case let .success(table): XCTFail("decoded \(table.rates) from \(json.prefix(80))", file: file, line: line)
        case let .failure(error): XCTAssertEqual(error, expected, String(json.prefix(80)), file: file, line: line)
        }
    }

    func testDocumentedShape() throws {
        let table = try Frankfurter.decode(utf8(Fixtures.latestEUR), expectedBase: "EUR")
        XCTAssertEqual(table.base, "EUR")
        XCTAssertEqual(table.date, day("2026-11-27"))
        XCTAssertEqual(table.rates.count, 31)   // 30 quoted + the base
        XCTAssertEqual(table.rates["EUR"], 1)
        XCTAssertEqual(table.rates["USD"], num("1.08"))
        XCTAssertEqual(table.rates["IDR"], num("17234.56"))
        XCTAssertEqual(table.convert(100, from: "EUR", to: "USD"), 108)
    }

    /// Every rate must equal its decimal text exactly: nothing goes through Double.
    func testNumbersAreExactDecimals() throws {
        let json = #"{"base":"EUR","date":"2026-11-27","rates":{"AAA":0.1,"BBB":0.30000000000000004,"CCC":1.0835,"DDD":123456789.123456789,"EEE":1e2,"FFF":2.5E-3,"GGG":1}}"#
        let table = try Frankfurter.decode(utf8(json))
        XCTAssertEqual(table.rates["AAA"], num("0.1"))
        XCTAssertEqual(table.rates["BBB"], num("0.30000000000000004"))
        XCTAssertEqual(table.rates["CCC"], num("1.0835"))
        XCTAssertEqual(table.rates["DDD"], num("123456789.123456789"))
        XCTAssertEqual(table.rates["EEE"], 100)
        XCTAssertEqual(table.rates["FFF"], num("0.0025"))
        XCTAssertEqual(table.rates["GGG"], 1)
    }

    func testAmountIsOptionalAndScalesRates() throws {
        let noAmount = try Frankfurter.decode(utf8(#"{"base":"EUR","date":"2026-11-27","rates":{"USD":1.08}}"#))
        XCTAssertEqual(noAmount.rates["USD"], num("1.08"))
        let ten = try Frankfurter.decode(utf8(#"{"amount":10,"base":"EUR","date":"2026-11-27","rates":{"USD":10.8,"JPY":1634.2}}"#))
        XCTAssertEqual(ten.rates["USD"], num("1.08"))
        XCTAssertEqual(ten.rates["JPY"], num("163.42"))
        let integerOne = try Frankfurter.decode(utf8(#"{"amount":1,"base":"EUR","date":"2026-11-27","rates":{"USD":1.08}}"#))
        XCTAssertEqual(integerOne.rates["USD"], num("1.08"))
        for bad in ["0", "-1", "\"1\"", "null", "true", "[1]", "1e-99", "1e99"] {
            assertFails(#"{"amount":\#(bad),"base":"EUR","date":"2026-11-27","rates":{"USD":1.08}}"#, .invalidField("amount"))
        }
    }

    func testBaseHandling() throws {
        // Base echoed inside rates is overridden with exactly 1.
        let echoed = try Frankfurter.decode(utf8(#"{"base":"EUR","date":"2026-11-27","rates":{"EUR":7,"USD":1.08}}"#))
        XCTAssertEqual(echoed.rates["EUR"], 1)
        // Lower-case base and codes are normalised.
        let lower = try Frankfurter.decode(utf8(#"{"base":"eur","date":"2026-11-27","rates":{"usd":1.08}}"#), expectedBase: "EUR")
        XCTAssertEqual(lower.base, "EUR")
        XCTAssertEqual(lower.rates["USD"], num("1.08"))
        assertFails(String(decoding: Fixtures.latest(date: "2026-11-27", base: "USD"), as: UTF8.self),
                    .baseMismatch(expected: "EUR", actual: "USD"), expectedBase: "eur")
        for bad in ["\"EU\"", "\"EURO\"", "\"€\"", "\"\"", "1", "null", "[\"EUR\"]"] {
            assertFails(#"{"base":\#(bad),"date":"2026-11-27","rates":{"USD":1.08}}"#, .invalidField("base"))
        }
        assertFails(#"{"date":"2026-11-27","rates":{"USD":1.08}}"#, .invalidField("base"))
    }

    func testDateHandling() {
        for bad in ["\"2026-13-01\"", "\"2025-02-29\"", "\"27/11/2026\"", "\"2026-11-27T16:00:00Z\"", "\"\"",
                    "20261127", "null", "\"yesterday\""] {
            assertFails(#"{"base":"EUR","date":\#(bad),"rates":{"USD":1.08}}"#, .invalidField("date"))
        }
        assertFails(#"{"base":"EUR","rates":{"USD":1.08}}"#, .invalidField("date"))
    }

    func testRatesStructure() {
        assertFails(#"{"base":"EUR","date":"2026-11-27"}"#, .invalidField("rates"))
        for bad in ["null", "[]", "\"USD\"", "1.08", "[{\"USD\":1.08}]"] {
            assertFails(#"{"base":"EUR","date":"2026-11-27","rates":\#(bad)}"#, .invalidField("rates"))
        }
        assertFails(#"{"base":"EUR","date":"2026-11-27","rates":{}}"#, .noUsableRates)
        assertFails(#"{"base":"EUR","date":"2026-11-27","rates":{"EUR":1}}"#, .noUsableRates)
    }

    /// Partial responses: bad entries are dropped, good ones survive.
    func testBadEntriesAreDroppedIndividually() throws {
        let json = """
        {"base":"EUR","date":"2026-11-27","rates":{"USD":1.08,"GBP":"0.83","JPY":null,"CHF":-0.93,"SEK":0,\
        "NOK":true,"DKK":[7.4],"PLN":{"v":4.3},"US":1,"DOLLAR":2,"U$D":3,"":4,"€€€":5,"CAD":1e-40,"AUD":1e40,\
        "NZD":0.00000000000000000000000000001e-100,"HKD":8.4123}}
        """
        let table = try Frankfurter.decode(utf8(json))
        XCTAssertEqual(table.rates, ["EUR": 1, "USD": num("1.08"), "HKD": num("8.4123")])
        assertFails(#"{"base":"EUR","date":"2026-11-27","rates":{"GBP":"0.83","JPY":null,"CHF":-1}}"#, .noUsableRates)
    }

    func testDuplicateKeysRejectTheResponse() {
        assertFails(#"{"base":"EUR","base":"USD","date":"2026-11-27","rates":{"USD":1.08}}"#, .duplicateKey("base"))
        assertFails(#"{"base":"EUR","date":"2026-11-27","rates":{"USD":1.08},"rates":{"USD":2}}"#, .duplicateKey("rates"))
        assertFails(#"{"base":"EUR","date":"2026-11-27","rates":{"USD":1.08,"USD":2}}"#, .duplicateKey("USD"))
        assertFails(#"{"base":"EUR","date":"2026-11-27","rates":{"USD":1.08,"usd":2}}"#, .duplicateKey("USD"))
        // A dropped duplicate still counts: the document is ambiguous.
        assertFails(#"{"base":"EUR","date":"2026-11-27","rates":{"USD":"x","USD":2}}"#, .duplicateKey("USD"))
    }

    func testExtraKeysWhitespaceAndEscapesAreTolerated() throws {
        let json = "\u{FEFF} {\n\t\"motd\" : {\"msg\":\"hi \\\"there\\\" \\u00e9 \\ud83d\\ude00\",\"list\":[1,2,[3]]},\r\n \"base\" : \"E\\u0055R\" , \"date\":\"2026-11-27\", \"rates\" : { \"USD\" : 1.08 } , \"ok\":true,\"n\":null }\n"
        let table = try Frankfurter.decode(utf8(json))
        XCTAssertEqual(table.base, "EUR")
        XCTAssertEqual(table.rates["USD"], num("1.08"))
    }

    func testMalformedJSON() {
        let good = Fixtures.latestEUR
        // Every proper prefix of a valid document is rejected (truncation).
        for length in stride(from: 0, to: good.utf8.count, by: 7) {
            let prefix = String(decoding: Array(good.utf8)[0..<length], as: UTF8.self)
            assertFails(prefix, .notJSON)
        }
        for bad in ["", " ", "{", "}", "{]", "{\"base\":}", "{\"base\":\"EUR\",}", "{'base':'EUR'}", "{base:\"EUR\"}",
                    "{\"a\":1}{\"b\":2}", "{\"a\":1} x", "{\"a\":01}", "{\"a\":1.}", "{\"a\":.5}", "{\"a\":+1}",
                    "{\"a\":-}", "{\"a\":1e}", "{\"a\":NaN}", "{\"a\":Infinity}", "{\"a\":tru}", "{\"a\":nul}",
                    "{\"a\":\"\\x\"}", "{\"a\":\"\\u12\"}", "{\"a\":\"\\ud83d\"}", "{\"a\":\"\\ude00\"}",
                    "{\"a\":\"line\nbreak\"}", "{\"a\":\"unterminated}", "<html><body>503</body></html>",
                    "// comment\n{}", "{\"a\":1,,\"b\":2}", "{\"a\" 1}", "[1,]", "[1 2]"] {
            assertFails(bad, .notJSON)
        }
        for notObject in ["[]", "[{\"base\":\"EUR\"}]", "\"EUR\"", "1.08", "null", "true"] {
            assertFails(notObject, .notAnObject)
        }
    }

    func testInvalidUTF8AndBinaryInput() {
        XCTAssertThrowsError(try Frankfurter.decode(Data([0xFF, 0xFE, 0x00, 0x7B])))
        XCTAssertThrowsError(try Frankfurter.decode(Data([0x7B, 0x22, 0xC3, 0x28, 0x22, 0x3A, 0x31, 0x7D])))   // {"\xC3(":1}
        XCTAssertThrowsError(try Frankfurter.decode(Data(repeating: 0, count: 512)))
        XCTAssertThrowsError(try Frankfurter.decode(Data()))
    }

    func testSizeAndDepthBounds() {
        let padding = String(repeating: " ", count: MiniJSON.maxBytes)
        assertFails(#"{"base":"EUR","date":"2026-11-27","rates":{"USD":1.08}}"# + padding, .notJSON)
        let deep = String(repeating: "[", count: 50_000) + String(repeating: "]", count: 50_000)
        assertFails(#"{"x":\#(deep),"base":"EUR","date":"2026-11-27","rates":{"USD":1.08}}"#, .notJSON)
        let shallow = String(repeating: "[", count: MiniJSON.maxDepth - 1) + String(repeating: "]", count: MiniJSON.maxDepth - 1)
        XCTAssertNoThrow(try Frankfurter.decode(utf8(#"{"x":\#(shallow),"base":"EUR","date":"2026-11-27","rates":{"USD":1.08}}"#)))
    }

    func testManyCurrenciesAndLongNumbers() throws {
        var entries: [String] = []
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        for a in letters { for b in letters.prefix(10) { entries.append("\"Q\(a)\(b)\":1.5") } }
        let table = try Frankfurter.decode(utf8(#"{"base":"EUR","date":"2026-11-27","rates":{\#(entries.joined(separator: ","))}}"#))
        XCTAssertEqual(table.rates.count, 261)
        // A number literal over 64 bytes is dropped, not truncated.
        let long = "1." + String(repeating: "3", count: 70)
        let result = try Frankfurter.decode(utf8(#"{"base":"EUR","date":"2026-11-27","rates":{"USD":\#(long),"GBP":0.83}}"#))
        XCTAssertEqual(result.rates, ["EUR": 1, "GBP": num("0.83")])
    }
}
