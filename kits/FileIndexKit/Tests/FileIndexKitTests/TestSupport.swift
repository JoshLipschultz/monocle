import Foundation
import XCTest
@testable import FileIndexKit

/// A scratch directory under the system temporary directory, removed on deinit.
final class TempDir {
    let url: URL
    /// Canonical (realpath) form, which is what FSEvents and the kit report.
    let path: String

    init(_ label: String = "t") {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileIndexKitTests-\(label)-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        path = Crawler.canonicalPath(base.path)!
        url = URL(fileURLWithPath: path)
    }

    deinit {
        // Restore permissions in case a test removed them, then delete.
        _ = chmod(path, 0o755)
        try? FileManager.default.removeItem(at: url)
    }

    func file(_ rel: String, _ contents: String = "x") {
        let u = url.appendingPathComponent(rel)
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(contents.utf8).write(to: u)
    }

    func dir(_ rel: String) {
        try! FileManager.default.createDirectory(at: url.appendingPathComponent(rel), withIntermediateDirectories: true)
    }

    func remove(_ rel: String) {
        try! FileManager.default.removeItem(at: url.appendingPathComponent(rel))
    }

    func move(_ from: String, _ to: String) {
        let rc = rename(path + "/" + from, path + "/" + to)
        precondition(rc == 0, "rename failed: \(errno)")
    }

    func p(_ rel: String) -> String { rel.isEmpty ? path : path + "/" + rel }
}

/// Generates a deterministic tree of exactly `targetEntries` entries using plain POSIX calls
/// (fast: no Foundation per file): about one directory per 25 entries, six subdirectories per
/// directory, the files spread evenly over all directories (names 14 to 30 bytes).
@discardableResult
func generateTree(at root: String, targetEntries: Int, entriesPerDirectory: Int = 25, fanout: Int = 6) -> Int {
    let directoryTarget = max(0, targetEntries / entriesPerDirectory)
    var directories = [root]
    var head = 0
    var created = 0
    while created < directoryTarget, head < directories.count {
        let parent = directories[head]; head += 1
        for d in 0..<fanout where created < directoryTarget {
            let sub = "\(parent)/folder-\(created)-\(d)"
            if mkdir(sub, 0o755) == 0 { created += 1; directories.append(sub) }
        }
    }
    var serial = 0
    let extensions = ["txt", "md", "swift", "pdf", "png", "json"]
    while created < targetEntries {
        let dir = directories[serial % directories.count]
        let name = serial % 4 == 0 ? "Report \(serial) final draft.\(extensions[serial % 6])" : "file-\(serial).\(extensions[serial % 6])"
        let fd = open("\(dir)/\(name)", O_CREAT | O_WRONLY, 0o644)
        serial += 1
        guard fd >= 0 else { continue }
        if serial % 3 == 0 { _ = "abc".withCString { write(fd, $0, 3) } }
        close(fd)
        created += 1
    }
    return created
}

func median(_ xs: [Double]) -> Double {
    let s = xs.sorted()
    return s.isEmpty ? 0 : s[s.count / 2]
}

func measureMilliseconds(_ body: () -> Void) -> Double {
    let t0 = DispatchTime.now().uptimeNanoseconds
    body()
    return Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
}

extension CrawlResult {
    /// path (relative to the crawled folder) -> (kind, size, mtime ns)
    func asDictionary() -> [String: (EntryKind, UInt64, Int64)] {
        var out: [String: (EntryKind, UInt64, Int64)] = [:]
        let prefix = rootPath.utf8.count + 1
        for i in 0..<count {
            let full = path(of: i)
            out[String(full.utf8.dropFirst(prefix))!] = (kind(of: i), size(of: i), mtimes[i])
        }
        return out
    }
    var relativePaths: Set<String> { Set(asDictionary().keys) }
}

// MARK: - Fakes

final class FakeClock: IndexClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = start }
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return current }
    func advance(_ seconds: TimeInterval) { lock.lock(); current += seconds; lock.unlock() }
}

/// Event source driven by the test: events are delivered synchronously on the index queue.
final class FakeEventSource: FileEventSource, @unchecked Sendable {
    final class Stream: FileEventStream, @unchecked Sendable {
        let path: String
        let since: UInt64?
        let queue: DispatchQueue
        let handler: @Sendable ([FileEvent]) -> Void
        private let lock = NSLock()
        private var _stopped = false
        var stopped: Bool { lock.lock(); defer { lock.unlock() }; return _stopped }
        init(path: String, since: UInt64?, queue: DispatchQueue, handler: @escaping @Sendable ([FileEvent]) -> Void) {
            self.path = path; self.since = since; self.queue = queue; self.handler = handler
        }
        func flush() {}
        func stop() { lock.lock(); _stopped = true; lock.unlock() }
    }

    private let lock = NSLock()
    private var _eventID: UInt64 = 1_000
    private var _uuid: String? = "FAKE-UUID-1"
    private var _streams: [Stream] = []

    var eventID: UInt64 {
        get { lock.lock(); defer { lock.unlock() }; return _eventID }
        set { lock.lock(); _eventID = newValue; lock.unlock() }
    }
    var uuid: String? {
        get { lock.lock(); defer { lock.unlock() }; return _uuid }
        set { lock.lock(); _uuid = newValue; lock.unlock() }
    }
    var streams: [Stream] { lock.lock(); defer { lock.unlock() }; return _streams }

    func currentEventID() -> UInt64 { eventID }
    func historyUUID(forPath path: String) -> String? { uuid }
    func makeStream(path: String, sinceEventID: UInt64?, latency: TimeInterval, queue: DispatchQueue,
                    handler: @escaping @Sendable ([FileEvent]) -> Void) -> FileEventStream? {
        let s = Stream(path: path, since: sinceEventID, queue: queue, handler: handler)
        lock.lock(); _streams.append(s); lock.unlock()
        return s
    }

    func liveStream(for root: String) -> Stream? { streams.last { $0.path == root && !$0.stopped } }

    /// Delivers events for `root` and returns once they have been applied.
    func send(_ root: String, _ events: [(String, FileEventFlags, UInt64)], file: StaticString = #filePath, line: UInt = #line) {
        guard let stream = liveStream(for: root) else { XCTFail("no live stream for \(root)", file: file, line: line); return }
        var out: [FileEvent] = []
        for (path, flags, inode) in events {
            eventID += 1
            out.append(FileEvent(path: path, flags: flags, id: eventID, fileID: inode))
        }
        let batch = out
        stream.queue.sync { stream.handler(batch) }
    }
}

func inode(_ path: String) -> UInt64 {
    var st = stat()
    return lstat(path, &st) == 0 ? UInt64(st.st_ino) : 0
}

/// Records the feed and keeps a mirror built only from the changes, which every batch is
/// checked against: this is what a real consumer (the search engine) would hold.
final class Recorder: FileIndexConsumer, @unchecked Sendable {
    private let lock = NSLock()
    private var _batches: [ChangeBatch] = []
    private var _statusUpdates: [[RootStatus]] = []
    private var _mirror: [EntryID: String] = [:]      // id -> name
    private var _problems: [String] = []
    private var _callbacksAfterStop = 0
    var onStatus: (@Sendable ([RootStatus]) -> Void)?
    var onBatch: (@Sendable (ChangeBatch) -> Void)?
    private var _stopped = false

    func markStopped() { lock.lock(); _stopped = true; lock.unlock() }
    var callbacksAfterStop: Int { lock.lock(); defer { lock.unlock() }; return _callbacksAfterStop }
    var batches: [ChangeBatch] { lock.lock(); defer { lock.unlock() }; return _batches }
    var statusUpdates: [[RootStatus]] { lock.lock(); defer { lock.unlock() }; return _statusUpdates }
    var problems: [String] { lock.lock(); defer { lock.unlock() }; return _problems }
    var mirrorCount: Int { lock.lock(); defer { lock.unlock() }; return _mirror.count }
    func clear() { lock.lock(); _batches.removeAll(); lock.unlock() }
    var changes: [EntryChange] { batches.flatMap(\.changes) }
    /// Everything except `.modified` (a folder's modification date changes whenever its
    /// contents do, which is accurate but incidental to most assertions).
    var structuralChanges: [EntryChange] {
        changes.filter { if case .modified = $0 { return false } else { return true } }
    }

    func fileIndex(_ index: FileIndex, didApply batch: ChangeBatch, view: IndexView) {
        lock.lock()
        if _stopped { _callbacksAfterStop += 1 }
        if let last = _batches.last, batch.sequence != last.sequence + 1, !_batches.isEmpty {
            _problems.append("sequence gap \(last.sequence) -> \(batch.sequence)")
        }
        _batches.append(batch)
        for change in batch.changes {
            switch change {
            case .added(let id):
                if _mirror[id] != nil { _problems.append("added existing \(id)") }
                guard let name = view.name(of: id) else { _mirror[id] = "?"; continue } // added then removed in a later chunk
                if let parent = view.parent(of: id), _mirror[parent] == nil { _problems.append("child \(name) added before parent") }
                _mirror[id] = name
            case .removed(let id):
                if _mirror.removeValue(forKey: id) == nil { _problems.append("removed unknown \(id)") }
            case .renamed(let id, let oldName, _):
                if _mirror[id] != oldName { _problems.append("rename of \(id): mirror has \(_mirror[id] ?? "nil"), feed says \(oldName)") }
                _mirror[id] = view.name(of: id) ?? "?"
            case .modified(let id):
                if _mirror[id] == nil { _problems.append("modified unknown \(id)") }
            }
        }
        // After a complete (unchunked) batch the mirror must equal the view.
        if batch.changes.count < 16_384 {
            if _mirror.count != view.count { _problems.append("mirror \(_mirror.count) != view \(view.count) after seq \(batch.sequence)") }
            else {
                view.forEachEntry { id in
                    if _mirror[id] != view.name(of: id) { _problems.append("mirror name mismatch for \(id)") }
                }
            }
        }
        let hook = onBatch
        lock.unlock()
        hook?(batch)
    }

    func fileIndex(_ index: FileIndex, didUpdateStatus statuses: [RootStatus]) {
        lock.lock()
        if _stopped { _callbacksAfterStop += 1 }
        _statusUpdates.append(statuses)
        let hook = onStatus
        lock.unlock()
        hook?(statuses)
    }
}

extension FileIndex {
    /// All indexed paths relative to `root` (the root itself excluded).
    func relativePaths(under root: String) -> Set<String> {
        withView { view in
            var out = Set<String>()
            view.forEachEntry { id in
                guard !view.isRoot(id), let path = view.path(of: id), path.hasPrefix(root + "/") else { return }
                out.insert(String(path.dropFirst(root.count + 1)))
            }
            return out
        }
    }

    func id(_ path: String) -> EntryID? { withView { $0.entryID(forPath: path) } }
    func record(_ path: String) -> EntryRecord? { withView { v in v.entryID(forPath: path).flatMap { v.record(of: $0) } } }
}

/// Polls until `condition` holds; generous default because FSEvents delivery is asynchronous.
func waitFor(_ what: String, timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        usleep(20_000)
    }
    XCTFail("timed out waiting for \(what)", file: file, line: line)
}

extension FileEventFlags {
    static let fileCreated: FileEventFlags = [.itemCreated, .itemIsFile]
    static let fileRemoved: FileEventFlags = [.itemRemoved, .itemIsFile]
    static let fileModified: FileEventFlags = [.itemModified, .itemIsFile]
    static let fileRenamed: FileEventFlags = [.itemRenamed, .itemIsFile]
    static let dirCreated: FileEventFlags = [.itemCreated, .itemIsDir]
    static let dirRemoved: FileEventFlags = [.itemRemoved, .itemIsDir]
    static let dirRenamed: FileEventFlags = [.itemRenamed, .itemIsDir]
}
