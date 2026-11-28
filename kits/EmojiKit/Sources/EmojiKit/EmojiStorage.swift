import Foundation
import Synchronization

/// The time source for usage tracking. Injected so tests control time.
public protocol EmojiClock: Sendable {
    func now() -> Date
}

/// The real clock.
public struct SystemEmojiClock: EmojiClock {
    public init() {}
    public func now() -> Date { Date() }
}

/// Where the usage file lives. Injected so tests use memory or a temporary
/// directory and the host decides the real location.
public protocol EmojiStorage: Sendable {
    /// The stored bytes, or nil if nothing has been saved yet.
    func load() throws -> Data?
    func save(_ data: Data) throws
}

/// Stores the usage file as `<directory>/<fileName>`, written atomically.
/// The directory is created on first save. Nothing else is touched.
public struct FileEmojiStorage: EmojiStorage {
    public let fileURL: URL

    public init(directory: URL, fileName: String = "emoji-usage.json") {
        self.fileURL = directory.appendingPathComponent(fileName, isDirectory: false)
    }

    public func load() throws -> Data? {
        do {
            return try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    public func save(_ data: Data) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
}

/// Keeps the usage data in memory only: for tests, or a host that wants no
/// history on disk.
public final class InMemoryEmojiStorage: EmojiStorage {
    private let data: Mutex<Data?>
    public init(_ initial: Data? = nil) { data = Mutex(initial) }
    public func load() throws -> Data? { data.withLock { $0 } }
    public func save(_ newValue: Data) throws { data.withLock { $0 = newValue } }
}
