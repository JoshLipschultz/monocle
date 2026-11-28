// AdversarialReviewTests.swift
//
// Written by the adversarial reviewer, not by the kit author.
//
// State of the kit when this file was written (2026-11-28 00:18):
//   - Only Package.swift, .gitignore and three sources existed
//     (RateDate.swift, RateProvider.swift, RateTable.swift).
//   - No Tests folder, so `swift build` failed at manifest load with
//     "target 'CurrencyKitTests' has overlapping sources". Creating this
//     file is the only reason the package now builds at all.
//   - No README.md, RateStore, Transport, Frankfurter request builder or
//     decoder, currency table, text parser, cache, or fallback hook.
//
// Section A fails because the kit was not delivered. It inspects the kit's
// own folder (located from #filePath) rather than referencing the missing
// types, so this file still compiles and section B can run.
// Section B fails on real defects in the three partial sources.
// Section C passes: it records what was probed and found sound, so a later
// implementer can keep those files with some confidence.

import XCTest
@testable import CurrencyKit

private func dec(_ text: String) -> Decimal { Decimal(string: text, locale: nil)! }

private let kitRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()   // CurrencyKitTests
    .deletingLastPathComponent()   // Tests
    .deletingLastPathComponent()   // kit root

private func swiftFiles(under folder: String) -> [URL] {
    let root = kitRoot.appendingPathComponent(folder)
    guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
    var found: [URL] = []
    for case let url as URL in walker where url.pathExtension == "swift" { found.append(url) }
    return found
}

private func allSourceText() -> String {
    swiftFiles(under: "Sources")
        .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        .joined(separator: "\n")
}

private func matches(_ pattern: String, in text: String) -> Bool {
    text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
}

// MARK: - A. The kit described by the brief does not exist

final class A_DeliverableTests: XCTestCase {

    func testReadmeExists() {
        let readme = kitRoot.appendingPathComponent("README.md").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: readme),
                      "README.md is required by the brief (API, example, verified / NOT verified, live endpoint marked unverified)")
    }

    func testKitShipsItsOwnTests() {
        let own = swiftFiles(under: "Tests").filter { $0.lastPathComponent != "AdversarialReviewTests.swift" }
        XCTAssertFalse(own.isEmpty, "the kit has no tests of its own; `swift test` could not even start before this file was added")
    }

    func testRateStoreExists() {
        XCTAssertTrue(matches(#"\b(final\s+class|class|struct|actor)\s+RateStore\b"#, in: allSourceText()),
                      "no RateStore: nothing loads a cached rates file, exposes date/staleness, or refreshes once per day")
    }

    func testInjectedTransportProtocolExists() {
        XCTAssertTrue(matches(#"\bprotocol\s+\w*Transport\b"#, in: allSourceText()),
                      "no Transport protocol (async fetch of URL -> Data) to inject")
    }

    func testFrankfurterRequestBuilderAndDecoderExist() {
        XCTAssertTrue(matches("frankfurter", in: allSourceText()),
                      "no Frankfurter request builder or JSON decoder anywhere in Sources")
    }

    func testCurrencyAliasTableExists() {
        let text = allSourceText()
        for alias in ["quid", "yen", "dollar", "euro", "\"€\"", "\"£\"", "\"¥\"", "\"$\""] {
            XCTAssertTrue(text.contains(alias), "currency table / text parser is missing: no entry for \(alias)")
        }
    }

    func testCacheSchemaVersioningAndFallbackHookExist() {
        let text = allSourceText()
        XCTAssertTrue(matches("schema", in: text), "no cache schema versioning")
        XCTAssertTrue(matches("fallback", in: text), "no bundled-fallback hook")
        XCTAssertTrue(matches(#"\.atomic|replaceItem"#, in: text), "no atomic cache write")
    }

    /// The partial sources already document API that was never written.
    func testDocCommentsDoNotReferenceTypesThatDoNotExist() {
        let text = allSourceText()
        for name in ["CurrencyParser", "RateStore", "CurrencyTable"] where text.contains(name) {
            XCTAssertTrue(matches(#"\b(class|struct|actor|enum|protocol)\s+"# + name + #"\b"#, in: text),
                          "doc comments point callers at `\(name)`, which is not declared anywhere")
        }
    }
}

// MARK: - B. Defects in the partial sources

final class B_PartialCodeDefectTests: XCTestCase {
    private let day = RateDate(year: 2026, month: 11, day: 27)!

    private var table: RateTable {
        RateTable(base: "EUR", date: day, rates: ["USD": dec("1.08"), "JPY": dec("163.42")])!
    }

    /// StrictDecimal scales the mantissa by 10^exponent with `Decimal *`.
    /// Foundation does not report exponent underflow there: the exponent
    /// wraps, so the literal for 1e-129 parses as 1e127. A corrupt or
    /// hostile rates file with `"USD": 0.00000000000000000000000000001e-100`
    /// would be accepted as a positive rate of 10^127.
    func testStrictDecimalExponentUnderflowDoesNotWrapToAHugeNumber() {
        for zeros in [28, 29, 40, 56] {
            let literal = "0." + String(repeating: "0", count: zeros) + "1e-100"   // 1e-(zeros + 101)
            let parsed = StrictDecimal.parse(literal)
            XCTAssertTrue(parsed == nil || parsed! < 1,
                          "1e-\(zeros + 101) parsed as \(parsed.map { "\($0)" } ?? "nil"): must be nil (or at worst 0), never a number above 1")
        }
    }

    /// Same wrap in the public per-keystroke path: `amount * t / f`.
    /// 1e-127 EUR -> USD currently returns 1.08e129 USD.
    func testConvertOfTinyAmountNeverReturnsAnAstronomicalResult() {
        for exponent in [-126, -127, -128] {
            let amount = Decimal(sign: .plus, exponent: exponent, significand: 1)
            let result = table.convert(amount, from: "EUR", to: "USD")
            XCTAssertTrue(result == nil || result! < 1,
                          "1e\(exponent) EUR -> USD returned \(result.map { "\($0)" } ?? "nil")")
        }
    }

    /// RateTable's doc says multiplying first keeps same-currency conversions
    /// exact. It does not: there is no from == to short cut, so the value goes
    /// through a lossy multiply and divide.
    func testSameCurrencyConversionReturnsTheAmountUnchanged() {
        let third = Decimal(1) / Decimal(3)
        XCTAssertEqual(table.convert(third, from: "USD", to: "USD"), third, "(1/3) USD -> USD changed the value")

        // Small-but-representable amounts are lost altogether: nil means
        // "rates unavailable" to the caller, yet both codes are known.
        let small = Decimal(sign: .plus, exponent: -120, significand: 1)
        XCTAssertEqual(table.convert(small, from: "EUR", to: "EUR"), small, "1e-120 EUR -> EUR")
        XCTAssertEqual(table.convert(small, from: "USD", to: "USD"), small, "1e-120 USD -> USD")
    }

    /// Codes are normalised to upper case while iterating a dictionary, so
    /// "usd", "Usd" and "USD" all land on one key and the survivor depends on
    /// that dictionary instance's iteration order. The same file contents can
    /// yield a different USD rate on each load.
    func testCaseCollidingCodesResolveDeterministically() {
        var outcomes = Set<String>()
        for i in 0..<300 {
            var raw: [String: Decimal] = [:]
            raw.reserveCapacity(i % 17)
            if i % 2 == 0 {
                raw["usd"] = 2; raw["USD"] = dec("1.08"); raw["Usd"] = 3
            } else {
                raw["Usd"] = 3; raw["USD"] = dec("1.08"); raw["usd"] = 2
            }
            guard let built = RateTable(base: "EUR", date: day, rates: raw), let usd = built.rates["USD"] else {
                XCTFail("table should build"); return
            }
            outcomes.insert("\(usd)")
        }
        XCTAssertEqual(outcomes.count, 1, "the same input produced different USD rates: \(outcomes.sorted())")
    }
}

// MARK: - C. Probed and found sound (these pass)

final class C_HoldsUpTests: XCTestCase {
    private let day = RateDate(year: 2026, month: 11, day: 27)!

    func testEveryDayFrom1900To9999RoundTrips() {
        var previous: RateDate?
        var bad = 0
        for n in -25_567...2_932_896 {
            let date = RateDate(utcDayOf: Date(timeIntervalSince1970: Double(n) * 86_400 + 43_200))
            if date.daysSinceEpoch != n { bad += 1 }
            if RateDate(year: date.year, month: date.month, day: date.day) != date { bad += 1 }
            if let previous, !(previous < date) { bad += 1 }
            previous = date
        }
        XCTAssertEqual(bad, 0)
        XCTAssertEqual(previous?.description, "9999-12-31")
    }

    func testDateClampingAndStrictParsing() {
        XCTAssertEqual(RateDate(utcDayOf: .distantPast).description, "1900-01-01")
        XCTAssertEqual(RateDate(utcDayOf: Date(timeIntervalSince1970: .infinity)).description, "9999-12-31")
        XCTAssertEqual(RateDate(utcDayOf: Date(timeIntervalSince1970: -.infinity)).description, "1900-01-01")
        XCTAssertEqual(RateDate(utcDayOf: Date(timeIntervalSince1970: .nan)).description, "1970-01-01")
        XCTAssertEqual(RateDate(utcDayOf: Date(timeIntervalSince1970: -1)).description, "1969-12-31")
        XCTAssertNotNil(RateDate("2024-02-29"))
        XCTAssertNotNil(RateDate("2000-02-29"))
        for bad in ["2025-02-29", "1900-02-29", "1899-12-31", "2026-11-31", "2026-00-10", "2026-11-00", "2026-1-05",
                    "2026/11/27", "2026-11-27\n", "2026-11-27T00:00:00Z", "+026-11-27", "２０２６-11-27", ""] {
            XCTAssertNil(RateDate(bad), bad.debugDescription)
        }
    }

    func testStrictDecimalGrammar() {
        XCTAssertEqual(StrictDecimal.parse("1.08"), dec("1.08"))
        XCTAssertEqual(StrictDecimal.parse("1E+2"), 100)
        XCTAssertEqual(StrictDecimal.parse("-0.0"), 0)
        for bad in ["", "-", "01", "1.", ".5", "+1", "1e", "1e+", " 1", "1 ", "1_0", "0x10", "NaN", "inf", "--1",
                    "1.2.3", "1e1e1", "1,08", "1e101", "١", String(repeating: "1", count: 65)] {
            XCTAssertNil(StrictDecimal.parse(bad), bad.debugDescription)
        }
    }

    func testTableValidationAndLookups() {
        XCTAssertNil(RateTable(base: "EU", date: day, rates: ["USD": 1]))
        XCTAssertNil(RateTable(base: "EUR", date: day, rates: ["EUR": 5]))
        XCTAssertNil(RateTable(base: "EUR", date: day, rates: ["USD": 0, "JPY": -1, "GBP": .nan, "US1": 2, "DOLLAR": 3]))
        let table = RateTable(base: "eur", date: day, rates: ["EUR": 5, "usd": dec("1.08")])!
        XCTAssertEqual(table.rates, ["EUR": 1, "USD": dec("1.08")])
        XCTAssertEqual(table.rate(from: "usd", to: "USD"), 1)
        XCTAssertEqual(table.convert(100, from: "EUR", to: "usd"), 108)
        for unknown in ["", "€", "$", "USDX", "US ", "XXX"] {
            XCTAssertNil(table.rate(from: unknown, to: "EUR"), unknown.debugDescription)
            XCTAssertNil(table.convert(1, from: "EUR", to: unknown), unknown.debugDescription)
        }
        XCTAssertNil(table.convert(.nan, from: "EUR", to: "USD"))
        XCTAssertNil(table.convert(.greatestFiniteMagnitude, from: "EUR", to: "USD"))
    }
}
