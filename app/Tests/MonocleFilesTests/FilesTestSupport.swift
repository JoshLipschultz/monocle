import XCTest
import FileIndexKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleFiles

/// A made-up home folder in the temporary directory. Never the user's own folders.
struct TempHome {
    /// As the temporary directory spells it (through /var, a symbolic link on macOS).
    let path: String
    /// With symbolic links resolved, which is how the index spells every path under it.
    let canonical: String

    init(_ label: String = "monocle-files") {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        path = url.path
        canonical = Crawler.canonicalPath(url.path) ?? url.path
    }

    func remove() { try? FileManager.default.removeItem(atPath: path) }

    @discardableResult
    func folder(_ relative: String) -> String {
        let p = canonical + "/" + relative
        try? FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        return p
    }

    @discardableResult
    func file(_ relative: String, modified: Date? = nil) -> String {
        let p = canonical + "/" + relative
        try? FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: p, contents: Data("x".utf8))
        if let modified { try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: p) }
        return p
    }
}

func inode(_ path: String) -> UInt64 {
    var st = stat()
    return lstat(path, &st) == 0 ? UInt64(st.st_ino) : 0
}

/// An event source the test drives: events are handed to the index on its own queue, and
/// `send` returns once the index has applied them.
final class FakeEventSource: FileEventSource, @unchecked Sendable {
    final class Stream: FileEventStream, @unchecked Sendable {
        let path: String
        let queue: DispatchQueue
        let handler: @Sendable ([FileEvent]) -> Void
        private let lock = NSLock()
        private var _stopped = false
        var stopped: Bool { lock.lock(); defer { lock.unlock() }; return _stopped }
        init(path: String, queue: DispatchQueue, handler: @escaping @Sendable ([FileEvent]) -> Void) {
            self.path = path; self.queue = queue; self.handler = handler
        }
        func flush() {}
        func stop() { lock.lock(); _stopped = true; lock.unlock() }
    }

    private let lock = NSLock()
    private var _eventID: UInt64 = 1_000
    private var _streams: [Stream] = []

    var streams: [Stream] { lock.lock(); defer { lock.unlock() }; return _streams }
    func currentEventID() -> UInt64 { lock.lock(); defer { lock.unlock() }; return _eventID }
    func historyUUID(forPath path: String) -> String? { "FAKE-HISTORY" }
    func makeStream(path: String, sinceEventID: UInt64?, latency: TimeInterval, queue: DispatchQueue,
                    handler: @escaping @Sendable ([FileEvent]) -> Void) -> FileEventStream? {
        let s = Stream(path: path, queue: queue, handler: handler)
        lock.lock(); _streams.append(s); lock.unlock()
        return s
    }

    /// Delivers events to the live stream of the root that contains each path.
    func send(_ events: [(path: String, flags: FileEventFlags)], file: StaticString = #filePath, line: UInt = #line) {
        guard let first = events.first,
              let stream = streams.last(where: { !$0.stopped && (first.path == $0.path || first.path.hasPrefix($0.path + "/")) }) else {
            XCTFail("no live stream for the event", file: file, line: line)
            return
        }
        var out: [FileEvent] = []
        lock.lock()
        for e in events {
            _eventID += 1
            out.append(FileEvent(path: e.path, flags: e.flags, id: _eventID, fileID: inode(e.path)))
        }
        lock.unlock()
        let batch = out
        stream.queue.sync { stream.handler(batch) }
    }
}

/// Stands in for the index and writes down what was asked of it. It reads nothing.
final class RecordingBackend: FileIndexBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var calls: [String] { lock.lock(); defer { lock.unlock() }; return _calls }
    private func note(_ s: String) { lock.lock(); _calls.append(s); lock.unlock() }

    var consumer: FileIndexConsumer?
    func start() { note("start") }
    func stop() { note("stop") }
    func setConfiguration(_ configuration: IndexConfiguration) { note("configure:" + configuration.roots.map(\.path).joined(separator: ",")) }
    func rescan(root path: String?) { note("rescan") }
    func flushEvents() { note("flush") }
    func waitUntilIdle() {}
}

/// Counts every request to make an index or delete a snapshot.
@MainActor
final class RecordingFactory {
    private(set) var configurations: [IndexConfiguration] = []
    private(set) var directories: [URL] = []
    private(set) var backends: [RecordingBackend] = []
    let removed = RemovedLog()

    final class RemovedLog: @unchecked Sendable {
        private let lock = NSLock()
        private var _urls: [URL] = []
        var urls: [URL] { lock.lock(); defer { lock.unlock() }; return _urls }
        func add(_ url: URL) { lock.lock(); _urls.append(url); lock.unlock() }
    }

    func environment(home: String) -> FilesEnvironment {
        let removed = self.removed
        return FilesEnvironment(
            home: home, locale: Locale(identifier: "en_US"),
            makeIndex: { [unowned self] configuration, directory, _ in
                self.configurations.append(configuration)
                self.directories.append(directory)
                let backend = RecordingBackend()
                self.backends.append(backend)
                return backend
            },
            removeSnapshot: { removed.add($0) })
    }
}

/// A provider over a real `FileIndex` on a temporary home folder.
@MainActor
final class FilesFixture {
    let home: TempHome
    let storage: StorageRoot
    let store: SettingsStore
    let host: RecordingProviderHost
    let events: FakeEventSource?
    private(set) var provider: FilesProvider
    private let useRealEvents: Bool
    private let budget: UInt64
    private let countDelay: DispatchTimeInterval

    /// - Parameter events: `.fake` (the test sends events), `.real` (FSEvents on the temporary folder) or `.none`.
    enum Events { case fake, real, none }

    init(home: TempHome = TempHome(), storage: StorageRoot? = nil, folders: [String] = ["~/Documents"], events: Events = .fake,
         enabled: Bool = true, sliceBudgetNanoseconds: UInt64 = 500_000, exclusionCountDelay: DispatchTimeInterval = .milliseconds(0)) {
        self.home = home
        self.storage = storage ?? TemporaryStorage.make("monocle-files-storage")
        store = SettingsStore(storage: self.storage)
        store.update { settings in
            settings.indexedFolders = folders
            settings.setModuleSettings(FilesModule.moduleName, FilesOptions(enabled: enabled))
        }
        host = RecordingProviderHost(storage: self.storage)
        self.events = events == .fake ? FakeEventSource() : nil
        useRealEvents = events == .real
        budget = sliceBudgetNanoseconds
        countDelay = exclusionCountDelay
        provider = FilesFixture.makeProvider(store: store, storage: self.storage, home: home, fake: self.events,
                                             real: useRealEvents, budget: budget, countDelay: countDelay)
    }

    private static func makeProvider(store: SettingsStore, storage: StorageRoot, home: TempHome, fake: FakeEventSource?,
                                     real: Bool, budget: UInt64, countDelay: DispatchTimeInterval) -> FilesProvider {
        var environment = FilesEnvironment(
            home: home.path, locale: Locale(identifier: "en_US"),
            makeIndex: { configuration, directory, clock in
                var options = FileIndex.Options()
                options.eventLatency = 0.05
                options.snapshotSaveDelay = nil
                let source: FileEventSource? = fake ?? (real ? FSEventsSource() : nil)
                return FileIndex(configuration: configuration, storage: DirectorySnapshotStorage(directory: directory),
                                 eventSource: source, clock: clock, options: options)
            },
            removeSnapshot: { try? DirectorySnapshotStorage(directory: $0).remove() })
        environment.sliceBudgetNanoseconds = budget
        environment.exclusionCountDelay = countDelay
        return FilesProvider(settings: store, storage: storage, clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)),
                             environment: environment)
    }

    func start() async {
        provider.start(host: host)
        await provider.settle()
    }

    /// Quits and comes back: a new provider over the same storage and settings.
    func relaunch() async {
        quit()
        await launch()
    }

    func quit() { provider.stop() }

    func launch() async {
        provider = FilesFixture.makeProvider(store: store, storage: storage, home: home, fake: events, real: useRealEvents, budget: budget,
                                             countDelay: countDelay)
        await start()
    }

    func cleanUp() {
        provider.stop()
        home.remove()
        TemporaryStorage.remove(storage)
    }

    /// Tells the index, through the fake event source, that something happened at these paths.
    func send(_ events: [(path: String, flags: FileEventFlags)], file: StaticString = #filePath, line: UInt = #line) async {
        self.events?.send(events, file: file, line: line)
        await provider.settle()
    }

    func titles(_ text: String) -> [String] {
        var rows: [Candidate] = []
        provider.query(Query(raw: text), into: &rows)
        return rows.map(\.item.title)
    }

    func rows(_ text: String) -> [Candidate] {
        var rows: [Candidate] = []
        provider.query(Query(raw: text), into: &rows)
        return rows
    }

    /// Polls until `condition` holds; for real FSEvents, whose delivery time is not ours.
    func eventually(timeout: TimeInterval = 30, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            await provider.settle()
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }
}
