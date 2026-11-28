import Foundation
import Synchronization

// Everything with a side effect sits behind one of these protocols, so tests
// use fakes and temporary directories.

/// Source of the current time.
public protocol LearningClock: Sendable {
    func now() -> Date
}

/// The wall clock.
public struct SystemClock: LearningClock {
    public init() {}
    public func now() -> Date { Date() }
}

/// Result of reading the stored file.
public enum StorageReadResult: Sendable, Equatable {
    case absent
    case data(Data)
    /// The file exists but is larger than the limit; it was not read.
    case tooLarge
}

/// Where the learning file lives.
public protocol LearningStorage: Sendable {
    /// Reads the stored file, refusing (without reading) one over `maxBytes`.
    func read(maxBytes: Int) throws -> StorageReadResult
    /// Replaces the stored file atomically (readers see old or new, never half).
    func write(_ data: Data) throws
    /// Moves the stored file aside so a fresh one can be written. `tag` names
    /// why, e.g. "corrupt" or "v2". Earlier copies are kept (``DirectoryStorage``
    /// keeps the newest ``DirectoryStorage/quarantineCopies`` per tag), so a
    /// second failure never destroys the first one, which may hold the history.
    func quarantine(tag: String) throws
    /// Deletes every moved-aside copy (called by `resetAll`, since the copies
    /// hold the user's typed queries).
    func discardQuarantined() throws
}

/// Stores `learning.json` in an injected directory (created on first write).
/// Writes go to a temporary file in the same directory and are renamed over
/// the old one (`Data.write(options: .atomic)`).
public struct DirectoryStorage: LearningStorage {
    public let directory: URL
    public let fileName: String

    public init(directory: URL, fileName: String = "learning.json") {
        self.directory = directory
        self.fileName = fileName
    }

    public var fileURL: URL { directory.appendingPathComponent(fileName, isDirectory: false) }

    public func read(maxBytes: Int) throws -> StorageReadResult {
        let fm = FileManager.default
        let path = fileURL.path
        guard fm.fileExists(atPath: path) else { return .absent }
        let attrs = try fm.attributesOfItem(atPath: path)
        if let size = (attrs[.size] as? NSNumber)?.intValue, size > maxBytes { return .tooLarge }
        return .data(try Data(contentsOf: fileURL))
    }

    public func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    /// Moved-aside copies kept per tag: `learning.<tag>.json` (newest),
    /// `learning.<tag>.1.json`, `learning.<tag>.2.json` (oldest). Rotated like
    /// log files; a fourth quarantine with the same tag deletes the oldest.
    /// Default 3: enough to survive repeated failures without growing for ever.
    public static let quarantineCopies = 3

    private var baseName: String { (fileName as NSString).deletingPathExtension }

    private func quarantineURL(tag: String, generation: Int) -> URL {
        let suffix = generation == 0 ? "" : ".\(generation)"
        return directory.appendingPathComponent("\(baseName).\(tag)\(suffix).json")
    }

    public func quarantine(tag: String) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return }
        let safe = String(tag.unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) }.prefix(16))
        let tag = safe.isEmpty ? "bad" : safe
        let last = Self.quarantineCopies - 1
        let oldest = quarantineURL(tag: tag, generation: last)
        if fm.fileExists(atPath: oldest.path) { try fm.removeItem(at: oldest) }
        if last > 0 {
            for g in stride(from: last - 1, through: 0, by: -1) {
                let from = quarantineURL(tag: tag, generation: g)
                if fm.fileExists(atPath: from.path) {
                    try fm.moveItem(at: from, to: quarantineURL(tag: tag, generation: g + 1))
                }
            }
        }
        try fm.moveItem(at: fileURL, to: quarantineURL(tag: tag, generation: 0))
    }

    /// Removes files named `<base>.<alphanumeric tag>[.<digits>].json` (and
    /// nothing else) from the directory.
    public func discardQuarantined() throws {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        let prefix = baseName + "."
        for name in names where name != fileName && name.hasPrefix(prefix) && name.hasSuffix(".json") {
            let middle = name.dropFirst(prefix.count).dropLast(".json".count)
            let parts = middle.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count),
                  !parts[0].isEmpty, parts[0].count <= 16,
                  parts[0].unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }),
                  parts.count == 1 || (!parts[1].isEmpty && parts[1].allSatisfy(\.isASCII) && parts[1].allSatisfy(\.isNumber))
            else { continue }
            try fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}

/// Runs work later (the save debounce).
public protocol LearningScheduler: Sendable {
    func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void)
}

/// Runs work on a private serial utility queue.
public struct DispatchScheduler: LearningScheduler {
    let queue: DispatchQueue
    public init(queue: DispatchQueue = DispatchQueue(label: "LearningKit.save", qos: .utility)) {
        self.queue = queue
    }
    public func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + max(0, seconds), execute: work)
    }
}
