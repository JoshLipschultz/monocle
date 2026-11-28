import XCTest
import MonocleCore
import MonocleTestSupport
import CalcKit
@testable import MonocleCalc

/// Made-up rates: units of each currency per one USD. Counts how often it is asked.
@MainActor
final class FakeRates: CurrencyRateSource {
    var perUSD: [String: Double]
    var ratesDate: Date? = Date(timeIntervalSince1970: 1_800_000_000)
    private(set) var listReads = 0
    private(set) var rateReads = 0

    init(_ perUSD: [String: Double] = ["USD": 1, "EUR": 0.9235, "GBP": 0.8, "JPY": 151.34]) { self.perUSD = perUSD }

    var knownCurrencies: [String] {
        listReads += 1
        return perUSD.keys.sorted()
    }
    func rate(from: String, to: String) -> Double? {
        rateReads += 1
        guard let f = perUSD[from], let t = perUSD[to] else { return nil }
        return t / f
    }
}

@MainActor
struct CalcFixture {
    let storage: StorageRoot
    let registrar: ModuleRegistrar
    let host: RecordingProviderHost
    let provider: CalcProvider

    /// The module registered and started the way the app does it, with a fixed number format.
    init(format: NumberFormat = .standard, started: Bool = true) {
        storage = TemporaryStorage.make("monocle-calc")
        registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                    clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        CalcModule.register(in: registrar, format: format, locale: Locale(identifier: "en_US"))
        host = RecordingProviderHost(storage: storage, settings: registrar.settings.settings)
        provider = registrar.providers.compactMap { $0 as? CalcProvider }[0]
        if started { registrar.startAll(host: host) }
    }

    func tearDown() { TemporaryStorage.remove(storage) }

    func pipeline(with others: [any Provider] = []) -> QueryPipeline {
        QueryPipeline(providers: others + registrar.providers)
    }

    /// The answer row for a field text, routed as the app routes it, or nil.
    func row(_ raw: String) -> Item? {
        pipeline().setQuery(raw).first { $0.item.kind == .calculation }?.item
    }
}
