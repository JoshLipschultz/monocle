import XCTest
@testable import CurrencyKit

final class RateStoreTests: TempDirectoryTestCase {
    private func cacheData(_ date: String, usd: String = "1.08", fetchedOn: String? = nil) -> Data {
        RateCache.encode(.init(table: Fixtures.table(date, usd: usd), fetchedOn: fetchedOn.map(day)))
    }

    private func ok(_ date: String, usd: String = "1.08") -> Result<Data, FakeError> { .success(Fixtures.latest(date: date, usd: usd)) }

    // MARK: No cache yet

    func testNoCacheMeansUnavailableNeverACrash() {
        let store = RateStore(directory: directory, transport: FakeTransport(), clock: FakeClock(noon("2026-11-28")))
        for step in 0..<2 {
            XCTAssertNil(store.rate(from: "EUR", to: "USD"))
            XCTAssertNil(store.convert(100, from: "EUR", to: "USD"))
            XCTAssertNil(store.convert(100, from: "EUR", to: "EUR"), "no rates: even identity is unavailable")
            XCTAssertEqual(store.conversion(100, from: "EUR", to: "USD"), .unavailable(.noRates))
            XCTAssertNil(store.table)
            XCTAssertNil(store.ratesDate)
            XCTAssertFalse(store.isStale)
            XCTAssertEqual(store.status, RateStatus(source: .none, ratesDate: nil, ageInDays: nil, isStale: false, fetchedOn: nil))
            XCTAssertFalse(store.status.isAvailable)
            if step == 0 { XCTAssertFalse(store.load().isAvailable) }   // loading an empty directory changes nothing
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [], "load() creates nothing")
    }

    func testInitPerformsNoIO() {
        let missing = directory.appendingPathComponent("never-created", isDirectory: true)
        let transport = FakeTransport()
        let store = RateStore(directory: missing, transport: transport, fallback: { XCTFail("fallback called before load()"); return nil })
        XCTAssertNil(store.convert(1, from: "EUR", to: "USD"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        XCTAssertEqual(transport.callCount, 0)
    }

    // MARK: Loading

    func testLoadsCacheFromInjectedDirectory() throws {
        try FileRateStorage(directory: directory).write(cacheData("2026-11-27", fetchedOn: "2026-11-27"))
        let store = RateStore(directory: directory, transport: FakeTransport(), clock: FakeClock(noon("2026-11-28")))
        let status = store.load()
        XCTAssertEqual(status, RateStatus(source: .cache, ratesDate: day("2026-11-27"), ageInDays: 1, isStale: false,
                                          fetchedOn: day("2026-11-27")))
        XCTAssertEqual(store.convert(100, from: "EUR", to: "USD"), 108)
        XCTAssertEqual(store.convert(100, from: "eur", to: "usd"), 108)
        XCTAssertEqual(store.convert(108, from: "USD", to: "EUR"), 100)
        XCTAssertEqual(store.rate(from: "EUR", to: "JPY"), num("163.42"))
        XCTAssertEqual(store.rate(from: "USD", to: "USD"), 1)
        XCTAssertEqual(store.conversion(100, from: "EUR", to: "USD"), .value(108, ratesDate: day("2026-11-27")))
        XCTAssertEqual(store.conversion(1, from: "XXX", to: "USD"), .unavailable(.unknownCurrency("XXX")))
        XCTAssertEqual(store.conversion(1, from: "USD", to: "$"), .unavailable(.unknownCurrency("$")))
        XCTAssertEqual(store.conversion(.nan, from: "USD", to: "EUR"), .unavailable(.outOfRange))
        XCTAssertEqual(store.conversion(.greatestFiniteMagnitude, from: "EUR", to: "JPY"), .unavailable(.outOfRange))
        XCTAssertEqual(store.ratesDate, day("2026-11-27"))
        XCTAssertEqual(store.table?.rates.count, 4)
    }

    func testCorruptOrForeignCacheIsIgnoredAndLeftInPlace() throws {
        let storage = FileRateStorage(directory: directory)
        let samples: [Data] = [
            utf8("garbage"), Data([0xFF, 0x00, 0xFE]), utf8(#"{"schema":2,"base":"EUR","date":"2026-11-27","rates":{"USD":"1.08"}}"#),
            cacheData("2026-11-27").dropLast(5), utf8(Fixtures.latestEUR),
        ]
        for sample in samples {
            try sample.write(to: storage.fileURL)
            let store = RateStore(directory: directory, transport: FakeTransport(), clock: FakeClock(noon("2026-11-28")))
            XCTAssertFalse(store.load().isAvailable)
            XCTAssertNil(store.convert(1, from: "EUR", to: "USD"))
            XCTAssertEqual(try Data(contentsOf: storage.fileURL), sample, "an unreadable cache is not deleted or rewritten by load()")
        }
    }

    func testFallbackHook() throws {
        let clock = FakeClock(noon("2026-11-28"))
        // Only a fallback.
        let onlyFallback = RateStore(directory: directory, transport: FakeTransport(), clock: clock,
                                     fallback: { Fixtures.table("2026-01-02", usd: "1.03") })
        XCTAssertNil(onlyFallback.convert(1, from: "EUR", to: "USD"), "fallback is not consulted before load()")
        let status = onlyFallback.load()
        XCTAssertEqual(status.source, .fallback)
        XCTAssertEqual(status.ratesDate, day("2026-01-02"))
        XCTAssertEqual(status.ageInDays, 330)
        XCTAssertTrue(status.isStale)
        XCTAssertNil(status.fetchedOn)
        XCTAssertEqual(onlyFallback.convert(100, from: "EUR", to: "USD"), 103)

        // Cache newer than fallback: cache wins.
        try FileRateStorage(directory: directory).write(cacheData("2026-11-27"))
        let newerCache = RateStore(directory: directory, transport: FakeTransport(), clock: clock,
                                   fallback: { Fixtures.table("2026-01-02", usd: "1.03") })
        XCTAssertEqual(newerCache.load().source, .cache)
        XCTAssertEqual(newerCache.convert(100, from: "EUR", to: "USD"), 108)

        // Same date: cache wins.
        let tie = RateStore(directory: directory, transport: FakeTransport(), clock: clock,
                            fallback: { Fixtures.table("2026-11-27", usd: "9") })
        XCTAssertEqual(tie.load().source, .cache)
        XCTAssertEqual(tie.rate(from: "EUR", to: "USD"), num("1.08"))

        // Fallback newer than cache (app updated, cache ancient): fallback wins, fetchedOn is still remembered.
        try FileRateStorage(directory: directory).write(cacheData("2025-06-02", fetchedOn: "2025-06-03"))
        let newerFallback = RateStore(directory: directory, transport: FakeTransport(), clock: clock,
                                      fallback: { Fixtures.table("2026-01-02", usd: "1.03") })
        let loaded = newerFallback.load()
        XCTAssertEqual(loaded.source, .fallback)
        XCTAssertEqual(loaded.fetchedOn, day("2025-06-03"))

        // A fallback built from bundled JSON through the decoder, and one that yields nothing.
        let fromJSON = RateStore(storage: MemoryStorage(), transport: FakeTransport(), clock: clock,
                                 fallback: { try? Frankfurter.decode(utf8(Fixtures.latestEUR)) })
        XCTAssertEqual(fromJSON.load().source, .fallback)
        let broken = RateStore(storage: MemoryStorage(), transport: FakeTransport(), clock: clock,
                               fallback: { try? Frankfurter.decode(utf8("{}")) })
        XCTAssertEqual(broken.load().source, RateSource.none)
    }

    func testLoadNeverReplacesNewerRatesInMemory() async {
        let storage = MemoryStorage(cacheData("2026-11-20", usd: "1.01"))
        let store = RateStore(storage: storage, transport: FakeTransport([ok("2026-11-27")]), clock: FakeClock(noon("2026-11-28")))
        let outcome = await store.refreshIfNeeded()
        XCTAssertEqual(outcome, .refreshed(ratesDate: day("2026-11-27"), changed: true, persisted: true))
        // Simulate another process putting an older file back.
        try? storage.write(cacheData("2026-11-20", usd: "1.01"))
        XCTAssertEqual(store.load().source, .network)
        XCTAssertEqual(store.rate(from: "EUR", to: "USD"), num("1.08"))
    }

    // MARK: Staleness

    func testAgeAndStaleness() throws {
        try FileRateStorage(directory: directory).write(cacheData("2026-11-27"))   // a Friday
        let clock = FakeClock(noon("2026-11-27"))
        let store = RateStore(directory: directory, transport: FakeTransport(), clock: clock)
        store.load()
        let expectations: [(String, Int, Bool)] = [
            ("2026-11-27", 0, false), ("2026-11-28", 1, false), ("2026-11-30", 3, false), ("2026-12-01", 4, false),
            ("2026-12-02", 5, true), ("2027-11-27", 365, true),
            ("2026-11-20", 0, false),   // clock behind the rates: age clamps to 0
        ]
        for (today, age, stale) in expectations {
            clock.set(noon(today))
            XCTAssertEqual(store.status.ageInDays, age, today)
            XCTAssertEqual(store.isStale, stale, today)
        }
        // UTC day boundaries, not local ones.
        clock.set(Date(timeIntervalSince1970: Double(day("2026-11-28").daysSinceEpoch) * 86_400 - 1))
        XCTAssertEqual(store.status.ageInDays, 0)
        clock.advance(1)
        XCTAssertEqual(store.status.ageInDays, 1)

        let strict = RateStore(directory: directory, transport: FakeTransport(), clock: FakeClock(noon("2026-11-28")),
                               configuration: .init(staleAfterDays: 0))
        XCTAssertTrue(strict.load().isStale)
    }

    // MARK: Refresh

    func testRefreshFetchesDecodesPersistsAndIsOncePerDay() async throws {
        let clock = FakeClock(noon("2026-11-28"))
        let transport = FakeTransport([ok("2026-11-27"), ok("2026-11-30", usd: "1.09")])
        let store = RateStore(directory: directory, transport: transport, clock: clock)
        store.load()

        let first = await store.refreshIfNeeded()
        XCTAssertEqual(first, .refreshed(ratesDate: day("2026-11-27"), changed: true, persisted: true))
        XCTAssertEqual(transport.urls.map(\.absoluteString), ["https://api.frankfurter.dev/v1/latest?base=EUR"])
        XCTAssertEqual(store.convert(100, from: "EUR", to: "USD"), 108)
        XCTAssertEqual(store.status, RateStatus(source: .network, ratesDate: day("2026-11-27"), ageInDays: 1, isStale: false,
                                                fetchedOn: day("2026-11-28")))

        // Same UTC day: no more fetches, however often it is asked.
        for seconds: TimeInterval in [0, 1, 3_600, 21_600, 43_199] {
            clock.set(noon("2026-11-28") + seconds)
            let again = await store.refreshIfNeeded()
            XCTAssertEqual(again, .notDue)
        }
        XCTAssertEqual(transport.callCount, 1)

        // A new process on the same day reads fetchedOn from the cache and does not fetch either.
        let relaunchTransport = FakeTransport([ok("2026-11-27")])
        let relaunched = RateStore(directory: directory, transport: relaunchTransport, clock: clock)
        XCTAssertEqual(relaunched.load().source, .cache)
        XCTAssertEqual(relaunched.convert(100, from: "EUR", to: "USD"), 108)
        let relaunchOutcome = await relaunched.refreshIfNeeded()
        XCTAssertEqual(relaunchOutcome, .notDue)
        XCTAssertEqual(relaunchTransport.callCount, 0)

        // Next UTC day: exactly one fetch, which brings a newer table.
        clock.set(noon("2026-11-29"))
        let nextDay = await store.refreshIfNeeded()
        XCTAssertEqual(nextDay, .refreshed(ratesDate: day("2026-11-30"), changed: true, persisted: true))
        let nextDayAgain = await store.refreshIfNeeded()
        XCTAssertEqual(nextDayAgain, .notDue)
        XCTAssertEqual(transport.callCount, 2)
        XCTAssertEqual(store.convert(100, from: "EUR", to: "USD"), 109)

        // The day after, the service answers with an older table: fetched once, but the newer table is kept.
        clock.set(noon("2026-11-30"))
        transport.enqueue(ok("2026-11-27"))
        let monday = await store.refreshIfNeeded()
        XCTAssertEqual(monday, .refreshed(ratesDate: day("2026-11-30"), changed: false, persisted: true))
        XCTAssertEqual(store.convert(100, from: "EUR", to: "USD"), 109)
        let mondayAgain = await store.refreshIfNeeded()
        XCTAssertEqual(mondayAgain, .notDue)
        XCTAssertEqual(transport.callCount, 3)

        // The file on disk is the newest table with the latest fetch day.
        let onDisk = try XCTUnwrap(FileRateStorage(directory: directory).read().flatMap(RateCache.decode))
        XCTAssertEqual(onDisk, .init(table: Fixtures.table("2026-11-30", usd: "1.09"), fetchedOn: day("2026-11-30")))
    }

    func testUnchangedTableOnAWeekendStillCountsAsTodaysFetch() async {
        let clock = FakeClock(noon("2026-11-28"))
        let transport = FakeTransport([ok("2026-11-27"), ok("2026-11-27"), ok("2026-11-27")])
        let storage = MemoryStorage()
        let store = RateStore(storage: storage, transport: transport, clock: clock)
        let saturday = await store.refreshIfNeeded()
        XCTAssertEqual(saturday, .refreshed(ratesDate: day("2026-11-27"), changed: true, persisted: true))
        clock.set(noon("2026-11-29"))
        for _ in 0..<5 { await store.refreshIfNeeded() }
        XCTAssertEqual(transport.callCount, 2, "one fetch per day although the rates' date did not move")
        let last = await store.refreshIfNeeded()
        XCTAssertEqual(last, .notDue)
        XCTAssertEqual(storage.writes, 2)
        XCTAssertEqual(storage.data.flatMap(RateCache.decode)?.fetchedOn, day("2026-11-29"))
    }

    func testFailuresKeepOldRatesAndAreThrottledButDoNotUseUpTheDay() async {
        let clock = FakeClock(noon("2026-11-28"))
        let storage = MemoryStorage(cacheData("2026-11-26", usd: "1.05", fetchedOn: "2026-11-26"))
        let transport = FakeTransport([
            .failure(FakeError(message: "offline")),
            .success(utf8("<html>503</html>")),
            .success(utf8(#"{"amount":1.0,"base":"EUR","date":"2026-11-27","rates":{}}"#)),
            .success(Fixtures.latest(date: "2026-11-27", base: "USD")),
            .success(Fixtures.latest(date: "2026-12-25")),
            ok("2026-11-27"),
        ])
        let store = RateStore(storage: storage, transport: transport, clock: clock, configuration: .init(retryInterval: 600))
        store.load()
        let before = storage.data

        let expected: [RefreshFailure] = [
            .transport(String(describing: FakeError(message: "offline"))),
            .decoding(.notJSON),
            .decoding(.noUsableRates),
            .decoding(.baseMismatch(expected: "EUR", actual: "USD")),
            .implausibleDate(day("2026-12-25")),
        ]
        for (index, failure) in expected.enumerated() {
            let outcome = await store.refreshIfNeeded()
            XCTAssertEqual(outcome, .failed(failure), "attempt \(index)")
            // Old rates still answer; nothing was written.
            XCTAssertEqual(store.convert(100, from: "EUR", to: "USD"), 105)
            XCTAssertEqual(store.status.source, .cache)
            XCTAssertEqual(storage.data, before)
            // Inside the retry interval: no fetch.
            clock.advance(599)
            let throttled = await store.refreshIfNeeded()
            XCTAssertEqual(throttled, .throttled)
            XCTAssertEqual(transport.callCount, index + 1)
            clock.advance(1)
        }
        // After the interval, same day: the attempt is allowed and succeeds.
        let success = await store.refreshIfNeeded()
        XCTAssertEqual(success, .refreshed(ratesDate: day("2026-11-27"), changed: true, persisted: true))
        XCTAssertEqual(store.convert(100, from: "EUR", to: "USD"), 108)
        XCTAssertEqual(transport.callCount, 6)
    }

    func testForceIgnoresDailyLimitAndThrottle() async {
        let clock = FakeClock(noon("2026-11-28"))
        let transport = FakeTransport([ok("2026-11-27"), ok("2026-11-27", usd: "1.10"), .failure(FakeError(message: "x")), ok("2026-11-27", usd: "1.11")])
        let store = RateStore(storage: MemoryStorage(), transport: transport, clock: clock)
        _ = await store.refreshIfNeeded()
        let forced = await store.refresh(force: true)
        XCTAssertEqual(forced, .refreshed(ratesDate: day("2026-11-27"), changed: true, persisted: true))
        XCTAssertEqual(store.rate(from: "EUR", to: "USD"), num("1.10"), "a same-date correction replaces the table")
        let failed = await store.refresh(force: true)
        XCTAssertEqual(failed, .failed(.transport(String(describing: FakeError(message: "x")))))
        let forcedAgain = await store.refresh(force: true)
        XCTAssertEqual(forcedAgain, .refreshed(ratesDate: day("2026-11-27"), changed: true, persisted: true))
        XCTAssertEqual(transport.callCount, 4)
        XCTAssertEqual(store.rate(from: "EUR", to: "USD"), num("1.11"))
    }

    func testClockMovingBackwards() async {
        let clock = FakeClock(noon("2026-11-28"))
        let transport = FakeTransport([ok("2026-11-27"), ok("2026-11-27"), .failure(FakeError(message: "x")), ok("2026-11-27")])
        let store = RateStore(storage: MemoryStorage(), transport: transport, clock: clock)
        _ = await store.refreshIfNeeded()
        // The clock jumps back two days: the recorded fetch day is "in the future".
        clock.set(noon("2026-11-26"))
        let back = await store.refreshIfNeeded()
        // The fetched table is dated one day after the clock's today, which is still plausible.
        XCTAssertEqual(back, .refreshed(ratesDate: day("2026-11-27"), changed: false, persisted: true))
        let backAgain = await store.refreshIfNeeded()
        XCTAssertEqual(backAgain, .notDue)
        XCTAssertEqual(store.status.ageInDays, 0)
        // A failure, then the clock jumps back before the failure: not throttled forever.
        clock.set(noon("2026-11-27"))
        let failed = await store.refreshIfNeeded()
        XCTAssertEqual(failed, .failed(.transport(String(describing: FakeError(message: "x")))))
        clock.advance(-7_200)
        let afterJump = await store.refreshIfNeeded()
        XCTAssertEqual(afterJump, .refreshed(ratesDate: day("2026-11-27"), changed: false, persisted: true))
        XCTAssertEqual(transport.callCount, 4)
    }

    func testCacheWriteFailureStillUsesNewRates() async {
        let storage = MemoryStorage()
        storage.setFailWrites(true)
        let clock = FakeClock(noon("2026-11-28"))
        let store = RateStore(storage: storage, transport: FakeTransport([ok("2026-11-27")]), clock: clock)
        let outcome = await store.refreshIfNeeded()
        XCTAssertEqual(outcome, .refreshed(ratesDate: day("2026-11-27"), changed: true, persisted: false))
        XCTAssertEqual(store.convert(100, from: "EUR", to: "USD"), 108)
        XCTAssertNil(storage.data)
        let again = await store.refreshIfNeeded()
        XCTAssertEqual(again, .notDue, "the day's fetch is used up even though the write failed")
    }

    func testBadEndpointFailsWithoutCallingTheTransport() async {
        let transport = FakeTransport([ok("2026-11-27")])
        for configuration in [RateStore.Configuration(base: "EURO"), .init(endpoint: .init(latestURL: "http://insecure.example/latest")),
                              .init(endpoint: .init(latestURL: ""))] {
            let store = RateStore(storage: MemoryStorage(), transport: transport, clock: FakeClock(noon("2026-11-28")),
                                  configuration: configuration)
            let outcome = await store.refreshIfNeeded()
            XCTAssertEqual(outcome, .failed(.badEndpoint))
        }
        XCTAssertEqual(transport.callCount, 0)
    }

    func testCustomBaseAndEndpoint() async {
        let transport = FakeTransport([.success(Fixtures.latest(date: "2026-11-27", usd: "1.25", base: "GBP"))])
        let store = RateStore(storage: MemoryStorage(), transport: transport, clock: FakeClock(noon("2026-11-28")),
                              configuration: .init(base: "gbp", endpoint: .init(latestURL: "https://rates.example/api/latest", baseParameter: "from")))
        let outcome = await store.refreshIfNeeded()
        XCTAssertEqual(outcome, .refreshed(ratesDate: day("2026-11-27"), changed: true, persisted: true))
        XCTAssertEqual(transport.urls.map(\.absoluteString), ["https://rates.example/api/latest?from=GBP"])
        XCTAssertEqual(store.table?.base, "GBP")
        XCTAssertEqual(store.convert(4, from: "GBP", to: "USD"), 5)
    }

    func testConcurrentRefreshesShareOneFetchAndConversionsNeverBlock() async {
        let gate = Gate()
        let transport = FakeTransport([ok("2026-11-27"), ok("2026-11-27"), ok("2026-11-27")], gate: gate)
        let store = RateStore(storage: MemoryStorage(cacheData("2026-11-20", usd: "1.01")), transport: transport,
                              clock: FakeClock(noon("2026-11-28")))
        store.load()
        let outcomes = await withTaskGroup(of: RefreshOutcome.self, returning: [RefreshOutcome].self) { group in
            for _ in 0..<20 { group.addTask { await store.refreshIfNeeded() } }
            // While the fetch is parked at the gate, the keystroke path keeps answering from the old table.
            for _ in 0..<200 where transport.callCount == 0 { try? await Task.sleep(nanoseconds: 1_000_000) }
            XCTAssertEqual(transport.callCount, 1)
            XCTAssertEqual(store.convert(100, from: "EUR", to: "USD"), 101)
            XCTAssertEqual(store.status.source, .cache)
            try? await Task.sleep(nanoseconds: 20_000_000)
            await gate.open()
            var all: [RefreshOutcome] = []
            for await outcome in group { all.append(outcome) }
            return all
        }
        XCTAssertEqual(transport.callCount, 1, "twenty concurrent callers, one request")
        let refreshed = RefreshOutcome.refreshed(ratesDate: day("2026-11-27"), changed: true, persisted: true)
        XCTAssertTrue(outcomes.allSatisfy { $0 == refreshed || $0 == .notDue }, "\(outcomes)")
        XCTAssertTrue(outcomes.contains(refreshed))
        XCTAssertEqual(store.convert(100, from: "EUR", to: "USD"), 108)
    }

    func testReadersAndRefreshersFromManyThreads() async {
        let clock = FakeClock(noon("2026-11-28"))
        let transport = FakeTransport((0..<40).map { ok("2026-11-27", usd: $0 % 2 == 0 ? "1.08" : "1.10") })
        let store = RateStore(storage: MemoryStorage(cacheData("2026-11-26")), transport: transport, clock: clock)
        store.load()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<5_000 {
                        let value = store.convert(100, from: "EUR", to: "USD")
                        XCTAssertTrue(value == 108 || value == 110)
                        _ = store.status
                    }
                }
            }
            for _ in 0..<4 {
                group.addTask {
                    for _ in 0..<10 { _ = await store.refresh(force: true); _ = store.load() }
                }
            }
        }
        XCTAssertLessThanOrEqual(transport.callCount, 40)
    }

    func testRateProviderConformanceForACalculator() throws {
        try FileRateStorage(directory: directory).write(cacheData("2026-11-27"))
        let store = RateStore(directory: directory, transport: FakeTransport(), clock: FakeClock(noon("2026-11-28")))
        store.load()
        let provider: any RateProvider = store
        // "20 quid in $" as a calculator would evaluate it.
        let from = try XCTUnwrap(CurrencyParser.code(for: "quid"))
        let to = try XCTUnwrap(CurrencyParser.code(for: "$"))
        let rate = try XCTUnwrap(provider.rate(from: from, to: to))
        XCTAssertEqual(CurrencyTable.rounded(20 * rate, code: to), num("25.89"))
        XCTAssertEqual(CurrencyTable.rounded(try XCTUnwrap(store.convert(20, from: from, to: to)), code: to), num("25.89"))
        XCTAssertNil(provider.rate(from: "XXX", to: to))
        let tableProvider: any RateProvider = Fixtures.table("2026-11-27")
        XCTAssertEqual(tableProvider.rate(from: "EUR", to: "USD"), num("1.08"))
    }
}
