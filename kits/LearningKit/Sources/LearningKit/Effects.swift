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
    /// Moves the stored file aside (kept for inspection, never deleted) so a
    /// fresh one can be written. `tag` names why, e.g. "corrupt" or "v2".
    func quarantine(tag: String) throws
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

    public func quarantine(tag: String) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return }
        let base = (fileName as NSString).deletingPathExtension
        let safeTag = String(tag.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.prefix(16))
        let target = directory.appendingPathComponent("\(base).\(safeTag.isEmpty ? "bad" : safeTag).json")
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }  // keep only the latest
        try fm.moveItem(at: fileURL, to: target)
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
