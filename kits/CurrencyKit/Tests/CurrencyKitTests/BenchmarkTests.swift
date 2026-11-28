import XCTest
@testable import CurrencyKit

/// Measurements only: the numbers are printed, and the single assertion is a
/// very loose sanity bound (100 µs per keystroke-path call, 20 ms per
/// decode or encode) that only a pathological
/// regression would trip. Debug builds are several times slower than release.
final class BenchmarkTests: XCTestCase {
    private func measureNanos(_ name: String, iterations: Int = 200_000, bound: Double = 100_000, _ body: () -> Void) -> Double {
        for _ in 0..<1_000 { body() }
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations { body() }
        let perCall = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(iterations)
        print("[CurrencyKit benchmark] \(name): \(String(format: "%.0f", perCall)) ns/call")
        XCTAssertLessThan(perCall, bound, name)
        return perCall
    }

    func testPerKeystrokeCosts() throws {
        let table = try Frankfurter.decode(utf8(Fixtures.latestEUR))
        let store = RateStore(storage: MemoryStorage(RateCache.encode(.init(table: table, fetchedOn: nil))),
                              transport: FakeTransport(), clock: FakeClock(noon("2026-11-28")))
        store.load()
        let amount = num("1234.56")
        var sink = Decimal(0)
        var hits = 0

        _ = measureNanos("RateStore.convert (upper-case codes)") { sink += store.convert(amount, from: "USD", to: "JPY") ?? 0 }
        _ = measureNanos("RateStore.convert (lower-case codes)") { sink += store.convert(amount, from: "usd", to: "jpy") ?? 0 }
        _ = measureNanos("RateStore.convert (same currency)") { sink += store.convert(amount, from: "USD", to: "USD") ?? 0 }
        _ = measureNanos("RateStore.convert (unknown code)") { sink += store.convert(amount, from: "USD", to: "XXX") ?? 0 }
        _ = measureNanos("RateStore.rate") { sink += store.rate(from: "USD", to: "JPY") ?? 0 }
        _ = measureNanos("RateStore.conversion") { if case .value = store.conversion(amount, from: "USD", to: "JPY") { hits += 1 } }
        _ = measureNanos("RateTable.convert (no lock)") { sink += table.convert(amount, from: "USD", to: "JPY") ?? 0 }
        _ = measureNanos("RateStore.status") { if store.status.isAvailable { hits += 1 } }
        _ = measureNanos("CurrencyParser.code (\"usd\")") { if CurrencyParser.code(for: "usd") != nil { hits += 1 } }
        _ = measureNanos("CurrencyParser.code (\"$\")") { if CurrencyParser.code(for: "$") != nil { hits += 1 } }
        _ = measureNanos("CurrencyParser.code (\" Dollars \")") { if CurrencyParser.code(for: " Dollars ") != nil { hits += 1 } }
        _ = measureNanos("CurrencyParser.code (\"swiss francs\")") { if CurrencyParser.code(for: "swiss francs") != nil { hits += 1 } }
        _ = measureNanos("CurrencyParser.code (miss: \"chrome\")") { if CurrencyParser.code(for: "chrome") != nil { hits += 1 } }
        _ = measureNanos("CurrencyTable.rounded") { sink += CurrencyTable.rounded(amount, code: "JPY") }
        XCTAssertGreaterThan(hits, 0)
        XCTAssertFalse(sink.isNaN)
    }

    func testOffKeystrokeCosts() throws {
        let response = utf8(Fixtures.latestEUR)
        let table = try Frankfurter.decode(response)
        let cache = RateCache.encode(.init(table: table, fetchedOn: day("2026-11-28")))
        _ = measureNanos("Frankfurter.decode (30 currencies)", iterations: 2_000, bound: 20_000_000) { _ = try? Frankfurter.decode(response) }
        _ = measureNanos("RateCache.decode (30 currencies)", iterations: 2_000, bound: 20_000_000) { _ = RateCache.decode(cache) }
        _ = measureNanos("RateCache.encode (30 currencies)", iterations: 2_000, bound: 20_000_000) { _ = RateCache.encode(.init(table: table, fetchedOn: nil)) }
    }
}
