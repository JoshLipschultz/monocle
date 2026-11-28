import Foundation
import XCTest
@testable import ClipboardKit

final class FakePasteboard: ClipboardPasteboard, @unchecked Sendable {
    private let lock = NSLock()
    private var _changeCount = 0
    private var contents: [(String, Data)] = []
    private var _dataReads: [String] = []

    var changeCount: Int { lock.withLock { _changeCount } }
    /// Types whose data or string was read since the last `set`.
    var dataReads: [String] { lock.withLock { _dataReads } }

    func types() -> [String] { lock.withLock { contents.map(\.0) } }

    func data(forType type: String) -> Data? {
        lock.withLock {
            _dataReads.append(type)
            return contents.first { $0.0 == type }?.1
        }
    }

    func string(forType type: String) -> String? {
        data(forType: type).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Replaces the contents and bumps the change count, as a copy would.
    func set(_ items: [(String, Data)]) {
        lock.withLock {
            contents = items
            _changeCount += 1
            _dataReads = []
        }
    }

    func copy(text: String, extra: [(String, Data)] = []) {
        set([(PasteboardType.plainText, Data(text.utf8))] + extra)
    }

    func marker(_ type: String) -> (String, Data) { (type, Data()) }
}

final class FakeClock: ClipboardClock, @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ start: Date = Date(timeIntervalSinceReferenceDate: 800_000_000)) { date = start }
    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds) } }
}

/// Scheduler driven by hand: nothing runs until the test fires it.
final class ManualScheduler: ClipboardScheduler, @unchecked Sendable {
    final class Task: ClipboardScheduledTask, @unchecked Sendable {
        let delay: TimeInterval
        let action: @Sendable () -> Void
        private let lock = NSLock()
        private var _cancelled = false
        var cancelled: Bool { lock.withLock { _cancelled } }
        init(delay: TimeInterval, action: @escaping @Sendable () -> Void) {
            self.delay = delay
            self.action = action
        }
        func cancel() { lock.withLock { _cancelled = true } }
    }

    private let lock = NSLock()
    private var tasks: [Task] = []
    private var _scheduledDelays: [TimeInterval] = []

    func schedule(after delay: TimeInterval, _ action: @escaping @Sendable () -> Void) -> any ClipboardScheduledTask {
        let t = Task(delay: delay, action: action)
        lock.withLock {
            tasks.append(t)
            _scheduledDelays.append(delay)
        }
        return t
    }

    /// Every delay ever requested, in order.
    var scheduledDelays: [TimeInterval] { lock.withLock { _scheduledDelays } }
    /// Tasks that have not been cancelled or fired.
    var pending: [Task] { lock.withLock { tasks.filter { !$0.cancelled } } }

    /// Fires the single pending task. Returns its delay, or nil when none is pending.
    @discardableResult
    func fire() -> TimeInterval? {
        let next: Task? = lock.withLock {
            tasks.removeAll { $0.cancelled }
            return tasks.isEmpty ? nil : tasks.removeFirst()
        }
        next?.action()
        return next?.delay
    }

    /// Fires a task even though it was cancelled, to model a timer racing a cancel.
    func fireIgnoringCancellation(_ task: Task) { task.action() }
    var allTasksEver: [Task] { lock.withLock { tasks } }
}

class KitTestCase: XCTestCase {
    var root: URL!
    var dir: URL!
    var clock: FakeClock!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipboardKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        dir = root.appendingPathComponent("history", isDirectory: true)
        clock = FakeClock()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func makeHistory(_ config: ClipboardConfiguration = ClipboardConfiguration()) -> ClipboardHistory {
        ClipboardHistory(directory: dir, configuration: config, clock: clock)
    }

    func mode(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as! NSNumber).intValue
    }

    func files(in url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    var blobDir: URL { dir.appendingPathComponent("blobs") }
    var indexURL: URL { dir.appendingPathComponent("index.json") }
}

enum TestImages {
    static func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
    static func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16) }

    static func png(_ w: Int, _ h: Int, padding: Int = 32) -> Data {
        Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
             + be32(w) + be32(h) + [8, 6, 0, 0, 0] + [UInt8](repeating: 0xAB, count: padding))
    }

    static func gif(_ w: Int, _ h: Int) -> Data {
        Data(Array("GIF89a".utf8) + le16(w) + le16(h) + [0, 0, 0])
    }

    static func jpeg(_ w: Int, _ h: Int) -> Data {
        Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10] + [UInt8](repeating: 0, count: 14)
             + [0xFF, 0xDB, 0x00, 0x04, 1, 2]
             + [0xFF, 0xC0, 0x00, 0x11, 0x08] + be16(h) + be16(w) + [UInt8](repeating: 1, count: 10)
             + [0xFF, 0xD9])
    }

    static func tiff(_ w: Int, _ h: Int, little: Bool) -> Data {
        func u16(_ v: Int) -> [UInt8] { little ? le16(v) : be16(v) }
        func u32(_ v: Int) -> [UInt8] { little ? le32(v) : be32(v) }
        let header: [UInt8] = (little ? [0x49, 0x49, 0x2A, 0x00] : [0x4D, 0x4D, 0x00, 0x2A]) + u32(8)
        let e1 = u16(256) + u16(3) + u32(1) + u16(w) + [0, 0]
        let e2 = u16(257) + u16(4) + u32(1) + u32(h)
        let e3 = u16(258) + u16(3) + u32(1) + u16(8) + [0, 0]
        return Data(header + u16(3) + e1 + e2 + e3 + u32(0))
    }
}
