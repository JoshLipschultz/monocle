import Foundation
import Synchronization
import XCTest
@testable import CurrencyKit

func num(_ text: String) -> Decimal { Decimal(string: text, locale: nil)! }
func day(_ text: String) -> RateDate { RateDate(text)! }
func utf8(_ text: String) -> Data { Data(text.utf8) }

/// Noon UTC on the given day.
func noon(_ text: String) -> Date { Date(timeIntervalSince1970: Double(day(text).daysSinceEpoch) * 86_400 + 43_200) }

enum Fixtures {
    /// The documented shape, with the realistic set of codes.
    static let latestEUR = """
    {"amount":1.0,"base":"EUR","date":"2026-11-27","rates":{"AUD":1.6321,"BGN":1.9558,"BRL":6.1203,"CAD":1.4712,\
    "CHF":0.9342,"CNY":7.6541,"CZK":25.214,"DKK":7.4589,"GBP":0.8342,"HKD":8.4123,"HUF":410.35,"IDR":17234.56,\
    "ILS":3.9521,"INR":91.234,"ISK":148.9,"JPY":163.42,"KRW":1512.33,"MXN":21.987,"MYR":4.8123,"NOK":11.782,\
    "NZD":1.8012,"PHP":63.512,"PLN":4.3215,"RON":4.9763,"SEK":11.432,"SGD":1.4521,"THB":37.412,"TRY":37.512,\
    "USD":1.08,"ZAR":19.632}}
    """

    static func latest(date: String, usd: String = "1.08", base: String = "EUR") -> Data {
        utf8(#"{"amount":1.0,"base":"\#(base)","date":"\#(date)","rates":{"USD":\#(usd),"JPY":163.42,"GBP":0.8342}}"#)
    }

    static func table(_ date: String, usd: String = "1.08") -> RateTable {
        RateTable(base: "EUR", date: day(date), rates: ["USD": num(usd), "JPY": num("163.42"), "GBP": num("0.8342")])!
    }
}

final class FakeClock: RateClock, Sendable {
    private let current: Mutex<Date>
    init(_ date: Date) { current = Mutex(date) }
    func now() -> Date { current.withLock { $0 } }
    func set(_ date: Date) { current.withLock { $0 = date } }
    func advance(_ seconds: TimeInterval) { current.withLock { $0 += seconds } }
}

struct FakeError: Error, Equatable { let message: String }

actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// Scripted transport: answers are consumed in order; when the script runs
/// out it throws. Never touches the network.
final class FakeTransport: RateTransport, Sendable {
    private struct State {
        var script: [Result<Data, FakeError>]
        var urls: [URL] = []
    }
    private let state: Mutex<State>
    let gate: Gate?

    init(_ script: [Result<Data, FakeError>] = [], gate: Gate? = nil) {
        state = Mutex(State(script: script))
        self.gate = gate
    }

    var urls: [URL] { state.withLock { $0.urls } }
    var callCount: Int { urls.count }
    func enqueue(_ result: Result<Data, FakeError>) { state.withLock { $0.script.append(result) } }

    func fetch(_ url: URL) async throws -> Data {
        let next: Result<Data, FakeError> = state.withLock { state in
            state.urls.append(url)
            return state.script.isEmpty ? .failure(FakeError(message: "script exhausted")) : state.script.removeFirst()
        }
        await gate?.wait()
        return try next.get()
    }
}

final class MemoryStorage: RateStorage, Sendable {
    private struct State {
        var data: Data?
        var writes = 0
        var failWrites = false
    }
    private let state: Mutex<State>
    init(_ data: Data? = nil) { state = Mutex(State(data: data)) }
    var data: Data? { state.withLock { $0.data } }
    var writes: Int { state.withLock { $0.writes } }
    func setFailWrites(_ fail: Bool) { state.withLock { $0.failWrites = fail } }
    func read() -> Data? { data }
    func write(_ data: Data) throws {
        try state.withLock { state in
            if state.failWrites { throw FakeError(message: "disk full") }
            state.data = data
            state.writes += 1
        }
    }
}

/// A fresh directory under the system temporary directory, removed on tear-down.
class TempDirectoryTestCase: XCTestCase {
    var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CurrencyKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }
}
