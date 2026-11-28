import Foundation
import Synchronization

// MARK: Clock

/// Source of the current time. Injected so tests control it.
public protocol LearningClock: Sendable {
    func now() -> Date
}

/// The system wall clock.
public struct SystemLearningClock: LearningClock {
    public init() {}
    public func now() -> Date { Date() }
}

// MARK: Scheduler

/// Runs deferred work (the debounced write). Injected so tests decide when
/// it runs. Implementations must not run `work` synchronously inside
/// `schedule` unless `delay` is zero and they accept that the store calls
/// `schedule` outside its locks (it always does).
public protocol LearningScheduler: Sendable {
    func schedule(after delay: TimeInterval, _ work: @escaping @Sendable () -> Void)
}

/// Runs work on a private serial utility-QoS queue, so encoding and file I/O
/// never happen on the caller's thread.
public struct DispatchLearningScheduler: LearningScheduler {
    private let queue: DispatchQueue

    public init(label: String = "LearningKit.writer") {
        self.queue = DispatchQueue(label: label, qos: .utility)
    }

    public func schedule(after delay: TimeInterval, _ work: @escaping @Sendable () -> Void) {
        if delay <= 0 {
            queue.async(execute: work)
        } else {
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }
}

// MARK: Storage

/// Why storage could not hand back bytes.
public enum LearningStorageReadError: Error, Sendable, Equatable {
    /// The stored file is larger than the storage accepts. Treated like
    /// corrupt bytes: set aside, start empty.
    case tooLarge(bytes: Int)
    /// The bytes could not be read (permissions, I/O). The store starts empty
    /// and does not write, so a good file is never overwritten.
    case unreadable(String)
}

/// Where the store keeps its bytes.
public protocol LearningStorage: Sendable {
    /// The stored bytes, or nil when nothing has been saved yet.
    func read() throws(LearningStorageReadError) -> Data?
    /// Replaces the stored bytes atomically: after a crash either the old or
    /// the new bytes are present, never a mixture.
    func write(_ data: Data) throws
    /// Moves the current bytes out of the way (they could not be decoded) so
    /// the next write does not destroy them. A no-op when nothing is stored.
    func setAside() throws
}

/// Keeps the store in one JSON file inside a directory the host chooses
/// (for the app, a folder under Application Support; this type picks no
/// default). Set-aside copies are named `<file>.corrupt-<n>`, and only the
/// newest `keptCorruptCopies` are kept.
public struct FileLearningStorage: LearningStorage {
    public let directory: URL
    public let fileURL: URL
    /// Files larger than this are refused on read. Default 8 MB, about forty
    /// times the largest file the default bounds can produce.
    public let maxBytes: Int
    /// Set-aside copies kept. Default 3.
    public let keptCorruptCopies: Int

    public init(directory: URL, fileName: String = "learning.json",
                maxBytes: Int = 8 << 20, keptCorruptCopies: Int = 3) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent(fileName, isDirectory: false)
        self.maxBytes = max(1, maxBytes)
        self.keptCorruptCopies = max(1, keptCorruptCopies)
    }

    public func read() throws(LearningStorageReadError) -> Data? {
        let path = fileURL.path
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: path)
        } catch {
            if !FileManager.default.fileExists(atPath: path) { return nil }
            throw .unreadable(String(describing: error))
        }
        if let size = (attributes[.size] as? NSNumber)?.intValue, size > maxBytes {
            throw .tooLarge(bytes: size)
        }
        do {
            let data = try Data(contentsOf: fileURL)
            if data.count > maxBytes { throw LearningStorageReadError.tooLarge(bytes: data.count) }
            return data
        } catch let error as LearningStorageReadError {
            throw error
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw .unreadable(String(describing: error))
        }
    }

    public func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    public func setAside() throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: fileURL.path) else { return }
        let copies = corruptCopies()
        let next = (copies.last?.number ?? 0) + 1
        try manager.moveItem(at: fileURL, to: corruptURL(next))
        // Keep the newest `keptCorruptCopies`, including the one just made.
        let all = copies.map(\.number) + [next]
        for number in all.dropLast(keptCorruptCopies) {
            try? manager.removeItem(at: corruptURL(number))
        }
    }

    /// Set-aside copies currently on disk, oldest first.
    public func corruptCopies() -> [(number: Int, url: URL)] {
        let prefix = fileURL.lastPathComponent + ".corrupt-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> (Int, URL)? in
            guard name.hasPrefix(prefix), let n = Int(name.dropFirst(prefix.count)), n > 0 else { return nil }
            return (n, corruptURL(n))
        }
        .sorted { $0.0 < $1.0 }
        .map { (number: $0.0, url: $0.1) }
    }

    private func corruptURL(_ number: Int) -> URL {
        directory.appendingPathComponent(fileURL.lastPathComponent + ".corrupt-\(number)", isDirectory: false)
    }
}

/// Storage in memory, for tests, previews, or a store that should not
/// persist. Also records how many writes and set-asides happened.
public final class InMemoryLearningStorage: LearningStorage {
    private struct State {
        var data: Data?
        var setAsideData: [Data] = []
        var writeCount = 0
        var readError: LearningStorageReadError?
        var writeError: String?
    }
    private let state: Mutex<State>

    public init(data: Data? = nil) {
        state = Mutex(State(data: data))
    }

    public var data: Data? { state.withLock { $0.data } }
    public var writeCount: Int { state.withLock { $0.writeCount } }
    public var setAsideData: [Data] { state.withLock { $0.setAsideData } }

    /// Makes the next reads fail with `error` (nil to stop).
    public func failReads(with error: LearningStorageReadError?) {
        state.withLock { $0.readError = error }
    }

    /// Makes writes fail with a message (nil to stop).
    public func failWrites(_ message: String?) {
        state.withLock { $0.writeError = message }
    }

    public func read() throws(LearningStorageReadError) -> Data? {
        let (data, error) = state.withLock { ($0.data, $0.readError) }
        if let error { throw error }
        return data
    }

    public struct WriteFailure: Error, Sendable { public let message: String }

    public func write(_ data: Data) throws {
        try state.withLock { s in
            if let message = s.writeError { throw WriteFailure(message: message) }
            s.data = data
            s.writeCount += 1
        }
    }

    public func setAside() throws {
        state.withLock { s in
            if let data = s.data { s.setAsideData.append(data) }
            s.data = nil
        }
    }
}
