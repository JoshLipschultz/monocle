import Foundation
import Synchronization
@testable import EmojiKit

/// A clock the test moves by hand.
final class FakeClock: EmojiClock {
    private let time: Mutex<Date>
    init(_ start: Date = Date(timeIntervalSinceReferenceDate: 800_000_000)) { time = Mutex(start) }
    func now() -> Date { time.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { time.withLock { $0 = $0.addingTimeInterval(seconds) } }
    func advance(days: Double) { advance(days * 86_400) }
}

/// Storage that always fails, to check that searching survives it.
struct FailingStorage: EmojiStorage {
    struct Failure: Error {}
    func load() throws -> Data? { throw Failure() }
    func save(_ data: Data) throws { throw Failure() }
}

/// A fresh directory under the system temporary directory, removed afterwards.
func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("EmojiKitTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url) }
    return try body(url)
}

extension EmojiIndex {
    func top(_ query: String, _ limit: Int = 10) -> [String] {
        search(query, limit: limit).map { entries[$0.index].string }
    }
    func first(_ query: String) -> String? { top(query, 1).first }
}
