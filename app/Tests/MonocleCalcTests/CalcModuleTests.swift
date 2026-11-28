import XCTest
import MonocleCore
import MonocleTestSupport
import CalcKit
@testable import MonocleCalc

@MainActor
final class CalcModuleTests: XCTestCase {
    // MARK: Registration

    /// The detector other modules ask (the web searches offer nothing under maths): true for a
    /// sum with or without an answer yet, false for ordinary text and while switched off.
    func testTheModulePublishesWhatReadsAsMaths() throws {
        let storage = TemporaryStorage.make("monocle-calc")
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                        clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        registrar.register(modules: [CalcModule.self])
        registrar.startAll(host: RecordingProviderHost(storage: storage))
        let maths = try XCTUnwrap(registrar.service(MathsDetecting.self))
        for text in ["2+2", "12*", "1e", "1e3", "50% off", "5 km", "sqrt(16", "100 usd in"] { XCTAssertTrue(maths.readsAsMaths(text), text) }
        for text in ["", "safari", "3d printer", "v2", "pi", "10 downing street", String(repeating: "1+", count: 200)] {
            XCTAssertFalse(maths.readsAsMaths(text), text)
        }
        registrar.settings.update { $0.setModuleSettings("Calc", CalcModule.Options(enabled: false)) }
        XCTAssertFalse(maths.readsAsMaths("2+2"), "switched off: nothing is the calculator's")
        registrar.settings.update { $0.setModuleSettings("Calc", CalcModule.Options(enabled: true)) }
        XCTAssertTrue(maths.readsAsMaths("2+2"))
        registrar.stopAll()
    }

    func testPublicEntryPointRegistersProviderActionsAndPaneAndWritesNothing() throws {
        let storage = TemporaryStorage.make("monocle-calc")
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                        clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        registrar.register(modules: [CalcModule.self])
        XCTAssertTrue(CalcModule.isImplemented)
        XCTAssertEqual(registrar.registeredModules, ["Calc"])
        XCTAssertEqual(registrar.providers.map(\.id), ["calc"])
        XCTAssertEqual(registrar.providers[0].keywords, [ProviderKeyword(prefix: "=", requiresSpace: false, exclusive: true, title: "Calculate")])
        XCTAssertNil(registrar.ranker)
        XCTAssertTrue(registrar.menuCommands.isEmpty)
        XCTAssertEqual(registrar.settingsPanes.map(\.id), ["Calc"])
        registrar.startAll(host: RecordingProviderHost(storage: storage))
        // Whatever this Mac's number format is, 2+2 is 4 and Return copies it.
        let rows = QueryPipeline(providers: registrar.providers).setQuery("2+2")
        XCTAssertEqual(rows.map(\.item.title), ["4"])
        XCTAssertEqual(registrar.actions.defaultAction(for: rows[0].item, query: "2+2", host: RecordingActionHost())?.id, "copyResult")
        registrar.stopAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [], "the calculator stores nothing")
    }

    // MARK: The row

    func testAnswerRowShape() throws {
        let f = CalcFixture(); defer { f.tearDown() }
        let rows = f.pipeline().setQuery("1234.5 * 2")
        XCTAssertEqual(rows.count, 1)
        let c = rows[0]
        XCTAssertEqual(c.item.id, ItemID(provider: "calc", key: "answer"))
        XCTAssertEqual(c.item.kind, .calculation)
        XCTAssertEqual(c.item.title, "2,469")
        XCTAssertEqual(c.item.subtitle, "1234.5 * 2")
        XCTAssertEqual(c.item.icon, .symbol("equal.square"))
        XCTAssertEqual(c.item.payload, .text("2469"))
        XCTAssertEqual(c.pin, PinLevel.answer)
        XCTAssertEqual(f.provider.item(for: c.item.id), c.item)
        XCTAssertEqual(f.provider.candidate(for: c.item.id, query: Query(raw: "1234.5 * 2")), c)
        XCTAssertNil(f.provider.candidate(for: c.item.id, query: Query(raw: "safari")))
    }

    func testTypicalAnswers() {
        let f = CalcFixture(); defer { f.tearDown() }
        let expected: [(String, String, String)] = [
            ("2+2", "4", "4"),
            ("0.1+0.2", "0.3", "0.3"),
            ("19.99*3", "59.97", "59.97"),
            ("20% of 150", "30", "30"),
            ("150 + 20%", "180", "180"),
            ("5 km in miles", "3.106855961 mi", "3.106855961"),
            ("72 f to c", "22.22222222 °C", "22.22222222"),
            ("sqrt 16", "4", "4"),
            ("2^10", "1,024", "1024"),
            ("1,234.5 * 3 + 20%", "4,444.2", "4444.2"),
        ]
        for (typed, title, plain) in expected {
            let row = f.row(typed)
            XCTAssertEqual(row?.title, title, typed)
            XCTAssertEqual(row?.payload.text, plain, typed)
            XCTAssertEqual(row?.subtitle, typed, typed)
        }
    }

    func testSubtitleIsTheNormalisedExpression() {
        XCTAssertEqual(CalcProvider.normalised("2+2"), "2+2")
        XCTAssertEqual(CalcProvider.normalised("2  +\t 2"), "2 + 2")
        XCTAssertEqual(CalcProvider.normalised("2+2="), "2+2")
        XCTAssertEqual(CalcProvider.normalised("2+2 = "), "2+2")
        XCTAssertEqual(CalcProvider.normalised("=pi"), "pi")
        XCTAssertEqual(CalcProvider.normalised("= 5\u{00A0}km  in mi"), "5 km in mi")
        XCTAssertEqual(CalcProvider.normalised("="), "")
        let f = CalcFixture(); defer { f.tearDown() }
        XCTAssertEqual(f.row("  2  +  2 =")?.subtitle, "2 + 2")
        XCTAssertEqual(f.row("= 6 *  7")?.subtitle, "6 * 7")
    }

    func testNumberFormatIsInjected() {
        let f = CalcFixture(format: NumberFormat(decimalSeparator: ",", groupingSeparator: ".")); defer { f.tearDown() }
        let row = f.row("1234,5 * 2 + 0,25")
        XCTAssertEqual(row?.title, "2.469,25")
        XCTAssertEqual(row?.payload.text, "2469,25")
        XCTAssertEqual(CalcModule.sampleNumber(in: f.provider.format), "1.234,5")
        XCTAssertEqual(CalcModule.sampleNumber(in: .standard), "1,234.5")
    }

    // MARK: When a row shows

    func testOrdinaryTypingNeverShowsARow() {
        let f = CalcFixture(); defer { f.tearDown() }
        f.registrar.provide(CurrencyRateSource.self, FakeRates())
        let pipeline = f.pipeline()
        for word in ["safari", "v2", "pi", "e", "sqrt", "1password", "3d printer", "mp3", "photoshop 2024", "10:30",
                     "x^2", "c++", "e-mail", "pi-hole", "max 3", "7 of 9", "7zip", "192.168.1.1", "42", "5 km", "usd",
                     "100 usd", "$5", "", " ", "(", "-", "sqrt("] {
            var typed = ""
            for ch in word {
                typed.append(ch)
                XCTAssertEqual(pipeline.setQuery(typed).count, 0, "\"\(typed)\" on the way to \"\(word)\"")
            }
        }
    }

    /// Every prefix of real expressions: either no row, or a row with a real number in it. Never an error.
    func testHalfTypedInputShowsAValueOrNothing() {
        let f = CalcFixture(); defer { f.tearDown() }
        f.registrar.provide(CurrencyRateSource.self, FakeRates())
        let pipeline = f.pipeline()
        var shown = 0
        for expression in ["(12.5 + 3) * 4 / sqrt(16) - 20%", "5 km in miles", "100 usd in eur", "max(1, 2, 3) ^ 2",
                           "=sin(pi/2) + log(100)", "€20 to gbp", "1/0 + 2", "2 ** ** 3", "((((", "5 km in kilograms"] {
            var typed = ""
            for ch in expression {
                typed.append(ch)
                let rows = pipeline.setQuery(typed)
                XCTAssertLessThanOrEqual(rows.count, 1, typed)
                guard let item = rows.first?.item else { continue }
                shown += 1
                XCTAssertTrue(item.title.contains(where: \.isNumber), "\"\(typed)\" showed \"\(item.title)\"")
                let lower = item.title.lowercased()
                for bad in ["nan", "inf", "error", "invalid", "?"] {
                    XCTAssertFalse(lower.contains(bad), "\"\(typed)\" showed \"\(item.title)\"")
                }
                XCTAssertFalse(item.subtitle.isEmpty, typed)
                XCTAssertNotNil(item.payload.text, typed)
            }
        }
        XCTAssertGreaterThan(shown, 40)
        XCTAssertEqual(pipeline.setQuery("1/0").count, 0)
        XCTAssertEqual(pipeline.setQuery("sqrt(-1)").count, 0)
        XCTAssertEqual(pipeline.setQuery("5 km in kg").count, 0)
        XCTAssertEqual(pipeline.setQuery("2+3*").first?.item.title, "5", "the complete part of a half-typed sum")
    }

    /// A number, "e" and a sign is scientific notation on its way: "1e-" is not 1 times e.
    func testAHalfTypedExponentShowsNothing() {
        let f = CalcFixture(); defer { f.tearDown() }
        let pipeline = f.pipeline()
        for typed in ["1e+", "1e-", "2.5E-", "3*1e+", "1e −", "10e- ", "1.e+"] {
            XCTAssertTrue(CalcProvider.endsInHalfTypedExponent(typed), typed)
            XCTAssertEqual(pipeline.setQuery(typed).count, 0, typed)
        }
        for typed in ["1e3*2", "1e-3*2", "2+", "2e", "2pi", "e+1", "5-e", "1e+2", "safe-", "3+4", "", "+", "e-"] {
            XCTAssertFalse(CalcProvider.endsInHalfTypedExponent(typed), typed)
        }
        XCTAssertEqual(pipeline.setQuery("1e3*2").first?.item.title, "2,000")
        XCTAssertEqual(pipeline.setQuery("1e-3*2").first?.item.title, "0.002")
        XCTAssertEqual(pipeline.setQuery("e+1").count, 1, "Euler's number on its own still computes")
        // Typing 1e-3*2 one key at a time never shows 2.718…: nothing until there is a product.
        var typed = "1e"
        for ch in "-3*" {
            typed.append(ch)
            XCTAssertNotEqual(pipeline.setQuery(typed).first?.item.title, "2.718281828", typed)
        }
        // Nor does a number and a bare "e": it is an exponent on its way, not the number times e.
        for typed in ["1e", "2e", "2E", "1.5e", "=2e", "(2+3)*1e-", "3*2e"] {
            XCTAssertEqual(pipeline.setQuery(typed).count, 0, typed)
        }
        // Key by key towards 2e3+1: no row until something is computed, and never 5.436…
        XCTAssertEqual(["2", "2e", "2e3", "2e3+", "2e3+1"].map { pipeline.setQuery($0).first?.item.title }, [nil, nil, nil, nil, "2,001"])
        // The constant, written as one, still multiplies.
        XCTAssertEqual(pipeline.setQuery("2 e").first?.item.title, "5.436563657")
        XCTAssertEqual(pipeline.setQuery("2e*3").first?.item.title, "16.30969097")
        XCTAssertEqual(pipeline.setQuery("2pi").first?.item.title, "6.283185307")
    }

    /// "50% off" is on its way to "50% off 80": 0.5 is not the answer coming, so no row yet.
    func testAPercentageOfNothingYetShowsNothing() {
        let f = CalcFixture(); defer { f.tearDown() }
        let pipeline = f.pipeline()
        XCTAssertEqual(["5", "50", "50%", "50% ", "50% o", "50% of", "50% off", "50% off ", "50% off 8", "50% off 80"]
            .map { pipeline.setQuery($0).first?.item.title },
                       [nil, nil, "0.5", "0.5", nil, nil, nil, nil, "4", "40"])
        XCTAssertEqual(pipeline.setQuery("20% of").count, 0)
        XCTAssertEqual(pipeline.setQuery("20% of 150").first?.item.title, "30")
    }

    func testEqualsKeywordForcesMathsAndSilencesOtherProviders() {
        let f = CalcFixture(); defer { f.tearDown() }
        let apps = FixtureProvider(id: "apps", kind: .app, names: ["Pi Viewer", "42 Notes"])
        let pipeline = f.pipeline(with: [apps])
        XCTAssertEqual(pipeline.setQuery("pi").map(\.item.title), ["Pi Viewer"])
        XCTAssertEqual(pipeline.setQuery("=pi").map(\.item.title), ["3.141592654"])
        XCTAssertEqual(pipeline.setQuery("=pi")[0].item.subtitle, "pi")
        XCTAssertEqual(pipeline.setQuery("42").map(\.item.title), ["42 Notes"], "a bare number is not an answer")
        XCTAssertEqual(pipeline.setQuery("=42").map(\.item.title), ["42"], "after = it is")
        XCTAssertEqual(pipeline.setQuery("= 2 + 2").map(\.item.title), ["4"])
        for nothing in ["=", "= ", "=safari", "=(", "==2", "=1/0"] {
            XCTAssertEqual(pipeline.setQuery(nothing).count, 0, nothing)
        }
    }

    func testAnswerIsPinnedAboveOrdinaryMatches() {
        let f = CalcFixture(); defer { f.tearDown() }
        let apps = FixtureProvider(id: "apps", kind: .app, names: ["2+2 Trainer", "Safari", "Calculator"])
        let pipeline = f.pipeline(with: [apps])
        XCTAssertEqual(pipeline.setQuery("2+2").map(\.item.title), ["4", "2+2 Trainer"])
        XCTAssertEqual(pipeline.setQuery("saf").map(\.item.title), ["Safari"])
    }

    func testOverlongTextIsNotMaths() {
        let f = CalcFixture(); defer { f.tearDown() }
        XCTAssertNotNil(f.row(String(repeating: "1+", count: 100) + "1"))
        XCTAssertNil(f.row(String(repeating: "1+", count: 200) + "1"))
        XCTAssertNil(f.row("=" + String(repeating: "1+", count: 200) + "1"))
    }

    // MARK: Currency

    func testCurrencyDegradesSilentlyWithoutARateSource() {
        let f = CalcFixture(); defer { f.tearDown() }
        for typed in ["100 usd in eur", "€20 to gbp", "=100 usd in eur", "100 usd + 50 eur"] {
            XCTAssertNil(f.row(typed), typed)
        }
        XCTAssertEqual(f.row("100 + 50")?.title, "150", "everything else still works")
        XCTAssertEqual(f.row("5 km in m")?.title, "5,000 m")
    }

    func testCurrencyWorksOnceARateSourceIsProvidedAfterRegistration() {
        let f = CalcFixture(); defer { f.tearDown() }
        let pipeline = f.pipeline()
        XCTAssertEqual(pipeline.setQuery("100 usd in eur").count, 0)
        let rates = FakeRates()
        f.registrar.provide(CurrencyRateSource.self, rates)      // MonocleCurrency registers later, or loads later
        let row = pipeline.setQuery("100 usd in eur").first?.item
        XCTAssertEqual(row?.title, "92.35 EUR")
        // The rates are daily reference rates: the row says which day they are from (the source's date, in UTC).
        XCTAssertEqual(row?.subtitle, "100 usd in eur · Rates from Jan 15, 2027")
        XCTAssertEqual(CalcProvider.ratesNote(Date(timeIntervalSince1970: 1_800_000_000), locale: Locale(identifier: "en_GB")),
                       "Rates from 15 Jan 2027")
        // An amount that is only labelled with a currency used no rate: no date.
        XCTAssertEqual(pipeline.setQuery("$1,234.50 * 2").first?.item.subtitle, "$1,234.50 * 2")
        rates.ratesDate = nil
        XCTAssertEqual(pipeline.setQuery("100 usd in eur").first?.item.subtitle, "100 usd in eur", "no date known: none claimed")
        rates.ratesDate = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(row?.payload.text, "92.35")
        XCTAssertEqual(pipeline.setQuery("€20 to gbp").first?.item.title, "17.33 GBP")
        XCTAssertEqual(pipeline.setQuery("1000 jpy in usd").first?.item.title, "6.61 USD")
        XCTAssertEqual(pipeline.setQuery("$1,234.50 * 2").first?.item.title, "2,469.00 USD")
        // Unknown currency, or a currency the source lost: no row, no error.
        XCTAssertEqual(pipeline.setQuery("100 usd in xyz").count, 0)
        rates.perUSD["EUR"] = nil
        XCTAssertEqual(pipeline.setQuery("100 usd in eur").count, 0)
        // Rates change under the same source: the next keystroke sees them.
        rates.perUSD["EUR"] = 0.5
        XCTAssertEqual(pipeline.setQuery("100 usd in eur").first?.item.title, "50.00 EUR")
    }

    func testRateSourceIsOnlyAskedWhenTheTextCouldBeCurrency() {
        let f = CalcFixture(); defer { f.tearDown() }
        let rates = FakeRates()
        f.registrar.provide(CurrencyRateSource.self, rates)
        let pipeline = f.pipeline()
        for typed in ["safari", "2+2", "1,234.5 * 3 + 20%", "sqrt 16", "5 km in miles"] { _ = pipeline.setQuery(typed) }
        XCTAssertEqual(rates.listReads, 0)
        XCTAssertEqual(rates.rateReads, 0)
        _ = pipeline.setQuery("100 usd in eur")
        XCTAssertEqual(rates.listReads, 1, "one read of the currency list per keystroke, however many codes are typed")
        XCTAssertGreaterThanOrEqual(rates.rateReads, 1)
    }

    func testBadRatesGiveNoRow() {
        let f = CalcFixture(); defer { f.tearDown() }
        let rates = FakeRates(["USD": 1, "EUR": .nan, "GBP": 0, "JPY": -3, "CHF": .infinity])
        f.registrar.provide(CurrencyRateSource.self, rates)
        for code in ["eur", "gbp", "jpy", "chf"] {
            XCTAssertNil(f.row("100 usd in \(code)"), code)
        }
    }

    func testRateBridgeTurnsDoublesIntoTheDecimalsAPersonWouldWrite() {
        XCTAssertEqual(RateBridge.decimal(0.9235), Decimal(string: "0.9235"))
        XCTAssertEqual(RateBridge.decimal(151.34), Decimal(string: "151.34"))
        XCTAssertEqual(RateBridge.decimal(1), 1)
        XCTAssertEqual(RateBridge.decimal(0.00001234), Decimal(string: "0.00001234"))
        let bridge = RateBridge(source: FakeRates(["USD": 1, "eur": 0.9]))
        XCTAssertTrue(bridge.isCurrency("EUR"), "codes are compared in upper case")
        XCTAssertFalse(bridge.isCurrency("XYZ"))
        XCTAssertFalse(bridge.suppliedRate)
    }

    // MARK: Settings

    func testSwitchingOffRemovesRowsAndGivesTheKeywordBack() throws {
        let f = CalcFixture(); defer { f.tearDown() }
        XCTAssertNotNil(f.row("2+2"))
        let pane = try XCTUnwrap(f.registrar.settingsPanes.first)
        XCTAssertEqual(pane.title, "Calculator")
        let fields = pane.fields()
        XCTAssertEqual(fields.map(\.id), ["enabled", "format", "currency"])
        XCTAssertEqual(fields[0].get(), .bool(true))
        XCTAssertEqual(fields[1].get(), .string("1,234.5"))
        XCTAssertEqual(fields[2].get(), .string("Not available until exchange rates have been loaded."))
        f.registrar.provide(CurrencyRateSource.self, FakeRates())
        XCTAssertEqual(pane.fields()[2].get(), .string("Available for 4 currencies, at daily reference rates."))

        fields[0].set(.bool(false))
        XCTAssertEqual(f.registrar.settings.settings.moduleSettings("Calc", as: CalcModule.Options.self), CalcModule.Options(enabled: false))
        XCTAssertEqual(fields[0].get(), .bool(false))
        XCTAssertEqual(f.provider.keywords, [])
        XCTAssertEqual(f.host.keywordChanges, ["calc"])
        XCTAssertNil(f.row("2+2"))
        var rows: [Candidate] = []
        f.provider.query(Query(raw: "=2+2", text: "2+2", keyword: CalcProvider.keyword), into: &rows)
        XCTAssertTrue(rows.isEmpty)
        XCTAssertNil(f.provider.item(for: CalcProvider.answerID))

        fields[0].set(.bool(true))
        XCTAssertEqual(f.provider.keywords.map(\.prefix), ["="])
        XCTAssertEqual(f.host.keywordChanges, ["calc", "calc"])
        XCTAssertEqual(f.row("2+2")?.title, "4")
    }

    func testSavedSwitchIsReadAtStartAndBadSettingsFallBackToOn() throws {
        let off = CalcFixture(started: false); defer { off.tearDown() }
        off.host.settings.setModuleSettings("Calc", CalcModule.Options(enabled: false))
        off.registrar.startAll(host: off.host)
        XCTAssertFalse(off.provider.isEnabled)
        XCTAssertEqual(off.provider.keywords, [])

        XCTAssertEqual(try JSONDecoder().decode(CalcModule.Options.self, from: Data(#"{"enabled":"yes","precision":4}"#.utf8)), CalcModule.Options())
        XCTAssertEqual(try JSONDecoder().decode(CalcModule.Options.self, from: Data("{}".utf8)), CalcModule.Options())
        XCTAssertEqual(try JSONDecoder().decode(CalcModule.Options.self, from: Data(#"{"enabled":false}"#.utf8)), CalcModule.Options(enabled: false))
    }
}
