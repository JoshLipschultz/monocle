import XCTest
@testable import CurrencyKit

final class RateCacheTests: TempDirectoryTestCase {
    func testEncodeIsDeterministicAndRoundTrips() {
        let contents = RateCache.Contents(table: Fixtures.table("2026-11-27"), fetchedOn: day("2026-11-28"))
        let data = RateCache.encode(contents)
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       "{\"schema\":1,\"base\":\"EUR\",\"date\":\"2026-11-27\",\"fetchedOn\":\"2026-11-28\",\"rates\":{\"GBP\":\"0.8342\",\"JPY\":\"163.42\",\"USD\":\"1.08\"}}\n")
        XCTAssertEqual(RateCache.decode(data), contents)
        for _ in 0..<20 { XCTAssertEqual(RateCache.encode(contents), data) }

        let unfetched = RateCache.Contents(table: Fixtures.table("2026-11-27"), fetchedOn: nil)
        XCTAssertEqual(RateCache.decode(RateCache.encode(unfetched)), unfetched)
    }

    func testExtremeAndLongRatesRoundTripExactly() throws {
        let third = Decimal(1) / Decimal(3)
        let table = RateTable(base: "USD", date: day("2026-11-27"),
                              rates: ["AAA": third, "BBB": Decimal(sign: .plus, exponent: 30, significand: 1),
                                      "CCC": Decimal(sign: .plus, exponent: -30, significand: 1),
                                      "DDD": num("12345678901234567890.123456789012345678"),
                                      "EEE": num("0.000000000000000000000000000012345678")])!
        XCTAssertEqual(table.rates.count, 6)
        let decoded = try XCTUnwrap(RateCache.decode(RateCache.encode(.init(table: table, fetchedOn: nil))))
        XCTAssertEqual(decoded.table, table)
    }

    func testFullFixtureRoundTrips() throws {
        let table = try Frankfurter.decode(utf8(Fixtures.latestEUR))
        XCTAssertEqual(RateCache.decode(RateCache.encode(.init(table: table, fetchedOn: day("2026-11-27"))))?.table, table)
    }

    func testSchemaVersioning() {
        let body = #""base":"EUR","date":"2026-11-27","rates":{"USD":"1.08"}}"#
        XCTAssertNotNil(RateCache.decode(utf8(#"{"schema":1,"# + body)))
        for schema in ["2", "0", "-1", "1.0", "1e0", "\"1\"", "null", "99999999999999999999", "true"] {
            XCTAssertNil(RateCache.decode(utf8(#"{"schema":\#(schema),"# + body)), "schema \(schema)")
        }
        XCTAssertNil(RateCache.decode(utf8("{" + body)), "missing schema")
        XCTAssertNil(RateCache.decode(utf8(#"{"schema":1,"schema":1,"# + body)), "duplicate schema")
        // A raw API response is not a cache file.
        XCTAssertNil(RateCache.decode(utf8(Fixtures.latestEUR)))
    }

    func testCorruptFilesAreNoCache() {
        let good = String(decoding: RateCache.encode(.init(table: Fixtures.table("2026-11-27"), fetchedOn: day("2026-11-28"))), as: UTF8.self)
        for length in 0..<(good.utf8.count - 2) {
            XCTAssertNil(RateCache.decode(Data(Array(good.utf8)[0..<length])), "prefix \(length)")
        }
        for bad in [
            #"{"schema":1,"base":"EU","date":"2026-11-27","rates":{"USD":"1.08"}}"#,
            #"{"schema":1,"base":"eur","date":"2026-11-27","rates":{"USD":"1.08"}}"#,
            #"{"schema":1,"base":"EUR","date":"2026-11-31","rates":{"USD":"1.08"}}"#,
            #"{"schema":1,"base":"EUR","date":"2026-11-27","rates":{}}"#,
            #"{"schema":1,"base":"EUR","date":"2026-11-27","rates":[]}"#,
            #"{"schema":1,"base":"EUR","date":"2026-11-27"}"#,
            #"{"schema":1,"base":"EUR","date":"2026-11-27","rates":{"USD":1.08}}"#,
            #"{"schema":1,"base":"EUR","date":"2026-11-27","rates":{"USD":"1,08"}}"#,
            #"{"schema":1,"base":"EUR","date":"2026-11-27","rates":{"USD":"1.08","GBP":"-1"}}"#,
            #"{"schema":1,"base":"EUR","date":"2026-11-27","rates":{"USD":"1.08","GBP":"0"}}"#,
            #"{"schema":1,"base":"EUR","date":"2026-11-27","rates":{"USD":"1.08","gbp":"0.83"}}"#,
            #"{"schema":1,"base":"EUR","date":"2026-11-27","rates":{"USD":"1.08","USD":"2"}}"#,
            #"{"schema":1,"base":"EUR","date":"2026-11-27","rates":{"USD":"1.08","GBP":"1e-129"}}"#,
            #"{"schema":1,"base":"EUR","date":"2026-11-27","rates":{"USD":"0.00000000000000000000000000001e-100"}}"#,
            #"[{"schema":1}]"#, "", "\0\0\0\0", "not json", "{}",
        ] {
            XCTAssertNil(RateCache.decode(utf8(bad)), bad)
        }
        // A bad fetchedOn alone does not spoil the rates.
        let odd = RateCache.decode(utf8(#"{"schema":1,"base":"EUR","date":"2026-11-27","fetchedOn":"soon","rates":{"USD":"1.08"}}"#))
        XCTAssertEqual(odd?.table.rates["USD"], num("1.08"))
        XCTAssertNil(odd?.fetchedOn)
        // Unknown extra keys are tolerated (forward-compatible additions).
        XCTAssertNotNil(RateCache.decode(utf8(#"{"schema":1,"base":"EUR","date":"2026-11-27","rates":{"USD":"1.08"},"note":[1,2]}"#)))
    }

    // MARK: Real file storage, temporary directory only

    func testFileStorageRoundTripAndAtomicReplace() throws {
        let nested = directory.appendingPathComponent("a/b/Currency", isDirectory: true)
        let storage = FileRateStorage(directory: nested)
        XCTAssertEqual(storage.fileURL.lastPathComponent, "rates-v1.json")
        XCTAssertNil(storage.read(), "no file yet")

        try storage.write(utf8("first"))
        XCTAssertEqual(storage.read(), utf8("first"))
        try storage.write(utf8("second, longer than the first"))
        XCTAssertEqual(storage.read(), utf8("second, longer than the first"))
        try storage.write(utf8("3"))
        XCTAssertEqual(storage.read(), utf8("3"))

        // Nothing but the cache file is left behind (no temporary files).
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: nested.path), ["rates-v1.json"])
    }

    func testFileStorageReadIsDefensive() throws {
        let storage = FileRateStorage(directory: directory)
        // Empty file.
        try Data().write(to: storage.fileURL)
        XCTAssertNil(storage.read())
        // Oversized file.
        try Data(repeating: 0x20, count: RateCache.maxBytes + 1).write(to: storage.fileURL)
        XCTAssertNil(storage.read())
        // A directory where the file should be.
        try FileManager.default.removeItem(at: storage.fileURL)
        try FileManager.default.createDirectory(at: storage.fileURL, withIntermediateDirectories: false)
        XCTAssertNil(storage.read())
        XCTAssertThrowsError(try storage.write(utf8("x")), "cannot replace a directory with a file")
    }

    func testFileStorageWriteFailureIsReported() throws {
        // The "directory" is a regular file, so it cannot be created.
        let blocker = directory.appendingPathComponent("blocker")
        try utf8("i am a file").write(to: blocker)
        let storage = FileRateStorage(directory: blocker)
        XCTAssertNil(storage.read())
        XCTAssertThrowsError(try storage.write(utf8("x")))
        XCTAssertEqual(try Data(contentsOf: blocker), utf8("i am a file"))
    }

    func testConcurrentWritersNeverProduceATornFile() async throws {
        let storage = FileRateStorage(directory: directory)
        let a = RateCache.encode(.init(table: Fixtures.table("2026-11-26", usd: "1.07"), fetchedOn: nil))
        let b = RateCache.encode(.init(table: try Frankfurter.decode(utf8(Fixtures.latestEUR)), fetchedOn: day("2026-11-28")))
        try storage.write(a)
        await withTaskGroup(of: Bool.self) { group in
            for writer in 0..<4 {
                group.addTask {
                    for i in 0..<50 { try? storage.write((i + writer) % 2 == 0 ? a : b) }
                    return true
                }
            }
            for _ in 0..<4 {
                group.addTask {
                    var ok = true
                    for _ in 0..<200 {
                        guard let data = storage.read() else { ok = false; continue }
                        if data != a && data != b { ok = false }
                    }
                    return ok
                }
            }
            for await ok in group { XCTAssertTrue(ok, "a reader saw a missing or partial file") }
        }
    }
}
