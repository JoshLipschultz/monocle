import Foundation

/// One change to the index. Ids are resolved through the `IndexView` delivered with the batch.
public enum EntryChange: Sendable, Hashable {
    /// A new entry. Parents are always added before their children.
    case added(EntryID)
    /// The entry is gone (already absent from the view). A removed folder is reported together
    /// with every entry that was inside it.
    case removed(EntryID)
    /// Same entry, new name and/or new parent folder (read both from the view). Entries inside
    /// a renamed folder keep their ids and are not reported: their paths change implicitly.
    case renamed(EntryID, oldName: String, oldParent: EntryID?)
    /// Modification date and/or size changed.
    case modified(EntryID)
}

/// A group of changes that were applied together.
public struct ChangeBatch: Sendable, Equatable {
    public enum Cause: Sendable, Equatable {
        /// Entries restored from the snapshot at start (all `added`).
        case snapshot
        /// A crawl or rescan of a root.
        case scan
        /// Live file-system events (including events replayed after a relaunch).
        case events
        /// A root was removed from the configuration.
        case configuration
    }
    /// Increases by one per delivered batch.
    public var sequence: UInt64
    public var cause: Cause
    /// Canonical path of the root the batch belongs to; nil for the snapshot batch.
    public var root: String?
    /// In delivery order: removals, then renames, then additions, then modifications.
    public var changes: [EntryChange]
}

/// State of one root, for an index-management screen.
public struct RootStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// Configured, nothing known yet.
        case pending
        /// A crawl or rescan is running. `fraction` is an estimate against the previous entry
        /// count (nil on a first crawl, when the total is unknown).
        case scanning(entriesSeen: Int, fraction: Double?)
        /// Indexed and up to date as far as events have been delivered.
        case idle
        /// The last scan was cancelled before it finished; entries may be missing or stale.
        case incomplete
        /// macOS refused to list the folder (EPERM from privacy protection, or EACCES).
        /// Not an error: the other roots keep working and a rescan retries.
        case accessDenied
        /// The folder does not exist (deleted, renamed, or its volume is not mounted).
        case missing
        /// The folder could not be read for another reason (`errno`).
        case failed(errno: Int32)
    }
    /// The path as configured.
    public var path: String
    /// The path with symlinks resolved; entry paths start with this.
    public var canonicalPath: String
    public var state: State
    /// Entries indexed under this root (the root folder itself not counted).
    public var entryCount: Int
    /// When the last complete scan finished, or when a restored snapshot's scan did.
    public var lastScan: Date?
    /// Subfolders that could not be read during the last scan.
    public var unreadableDirectoryCount: Int
    /// Whether a live event stream is attached.
    public var isWatching: Bool
    /// Last event id whose effects are in the index.
    public var lastEventID: UInt64?
}

/// Receives the change feed. Both methods are called on the index's private serial queue, in
/// order, never concurrently, and never after `FileIndex.stop()` has returned. Do the minimum
/// there (copy what you need, hand it to your own queue).
public protocol FileIndexConsumer: AnyObject, Sendable {
    /// `view` is the index right after the batch was applied.
    func fileIndex(_ index: FileIndex, didApply batch: ChangeBatch, view: IndexView)
    func fileIndex(_ index: FileIndex, didUpdateStatus statuses: [RootStatus])
}

extension FileIndexConsumer {
    public func fileIndex(_ index: FileIndex, didUpdateStatus statuses: [RootStatus]) {}
}

/// The file index: crawls the configured roots, keeps the entry table current from file-system
/// events, persists a snapshot, and feeds changes to a consumer.
///
/// All work happens on one private utility-QoS queue. The public methods are safe to call from
/// any thread; none of them blocks behind a running crawl except `withView`, `saveSnapshot`,
/// `waitUntilIdle` and `stop`, which say so.
///
/// An instance is single-use: `start()` once, `stop()` once.
public final class FileIndex: @unchecked Sendable {
    public struct Options: Sendable {
        /// Seconds FSEvents may hold events to coalesce them (also the rename-pairing window).
        public var eventLatency: TimeInterval = 0.15
        /// Delay between a change and the snapshot write that persists it; nil disables
        /// automatic saving (the snapshot is then written on `stop()` and `saveSnapshot()`).
        public var snapshotSaveDelay: TimeInterval? = 5
        /// Larger change sets are delivered as several consecutive batches of at most this size.
        public var maximumBatchSize = 16_384
        public init() {}
    }

    private struct Root {
        var core: CoreRoot
        var state: RootStatus.State = .pending
        var lastScan: Date?
        var scanComplete = false
        var restoredFromSnapshot = false
        var lastEventID: UInt64?
        var historyUUID: String?
        var stream: FileEventStream?
        var streamToken = 0
        var entryCount = 0
        var lastProgressNotified = 0
    }

    private let queue = DispatchQueue(label: "FileIndexKit.index", qos: .utility)
    private let queueKey = DispatchSpecificKey<ObjectIdentifier>()
    private let storage: SnapshotStorage?
    private let eventSource: FileEventSource?
    private let clock: IndexClock
    private let options: Options

    // Queue-confined state.
    private let core = IndexCore()
    private var configuration: IndexConfiguration
    private var roots: [Root] = []
    private var started = false
    private var running = false
    private var sequence: UInt64 = 0
    private var tokenCounter = 0
    private var pendingJobs = 0
    private var saveScheduled = false
    private var dirtySinceSave = false

    // Shared state.
    private let statusBox = Locked<[RootStatus]>([])
    private let consumerBox = Locked<WeakConsumer>(WeakConsumer())
    private let activeFlags = Locked<[CancellationFlag]>([])
    private let snapshotErrorBox = Locked<String?>(nil)

    private struct WeakConsumer { weak var value: FileIndexConsumer? }

    /// - Parameters:
    ///   - storage: where the snapshot is kept; nil for no persistence.
    ///   - eventSource: nil disables live updates (the index then only changes on rescans).
    public init(
        configuration: IndexConfiguration,
        storage: SnapshotStorage?,
        eventSource: FileEventSource? = FSEventsSource(),
        clock: IndexClock = SystemIndexClock(),
        options: Options = Options()
    ) {
        self.configuration = configuration
        self.storage = storage
        self.eventSource = eventSource
        self.clock = clock
        self.options = options
        queue.setSpecific(key: queueKey, value: ObjectIdentifier(self))
        statusBox.withLock { box in
            box = configuration.roots.map {
                RootStatus(path: $0.path, canonicalPath: $0.path, state: .pending, entryCount: 0, lastScan: nil,
                           unreadableDirectoryCount: 0, isWatching: false, lastEventID: nil)
            }
        }
    }

    deinit {
        for root in roots { root.stream?.stop() }
    }

    // MARK: Public API

    /// The consumer of the change feed (held weakly). Set it before `start()` to receive everything.
    public var consumer: FileIndexConsumer? {
        get { consumerBox.withLock { $0.value } }
        set { consumerBox.withLock { $0.value = newValue } }
    }

    /// Loads the snapshot (delivered as one `.snapshot` batch), then for each root either
    /// replays the events missed since the snapshot or scans, and starts watching. Returns
    /// immediately; progress is visible through `statuses` and the consumer.
    public func start() {
        queue.async { self.startOnQueue() }
    }

    /// Cancels running scans, stops watching and writes the snapshot. Blocks until the queue
    /// is quiet; no consumer callback happens after it returns. Safe to call from a consumer
    /// callback.
    public func stop() {
        cancelScans()
        onQueueSync {
            guard self.running else { self.started = true; return }
            self.running = false
            for i in self.roots.indices { self.stopStream(i) }
            if self.storage != nil, self.dirtySinceSave { self.saveSnapshotOnQueue() }
            self.publishStatus(notify: false)
        }
    }

    /// Replaces the roots and rules. Removed roots disappear from the index, new roots are
    /// crawled, roots whose effective rules changed are rescanned (unchanged entries keep
    /// their ids).
    public func setConfiguration(_ configuration: IndexConfiguration) {
        queue.async {
            self.configuration = configuration
            guard self.running else { return }
            self.applyConfiguration()
        }
    }

    /// Rescans one root (by configured or canonical path) or, with nil, all roots. The rescan
    /// reconciles against the disk: only real differences are reported, ids are preserved.
    public func rescan(root path: String? = nil) {
        queue.async {
            guard self.running else { return }
            for root in self.roots where path == nil || root.core.configuredPath == path || root.core.canonicalPath == path {
                self.enqueueScan(root.core.canonicalPath)
            }
        }
    }

    /// Cancels the running scan and every queued one. Safe from any thread; the scan stops at
    /// the next directory boundary, the table stays consistent, and the affected roots are
    /// marked `.incomplete` (never persisted as fully scanned).
    public func cancelScans() {
        activeFlags.withLock { flags in for f in flags { f.cancel() } }
    }

    /// Current per-root status. Never blocks behind a scan.
    public var statuses: [RootStatus] { statusBox.withLock { $0 } }

    /// Description of the last snapshot load/save problem, if any (a bad snapshot is ignored
    /// and the roots are crawled instead).
    public var lastSnapshotError: String? { snapshotErrorBox.withLock { $0 } }

    /// Runs `body` with a consistent view of the index. Blocks while a scan is running.
    public func withView<R>(_ body: (IndexView) throws -> R) rethrows -> R {
        try onQueueSync { try body(IndexView(self.core.table)) }
    }

    /// Writes the snapshot now. Blocks while a scan is running.
    public func saveSnapshot() {
        onQueueSync { if self.started { self.saveSnapshotOnQueue() } }
    }

    /// Asks the event source to deliver held-back events now (delivery itself is asynchronous).
    public func flushEvents() {
        queue.async { for root in self.roots { root.stream?.flush() } }
    }

    /// Blocks until every queued scan has finished (does not wait for future events).
    public func waitUntilIdle() {
        while true {
            let idle = onQueueSync { self.pendingJobs == 0 }
            if idle { return }
        }
    }

    // MARK: Queue plumbing

    private func onQueueSync<R>(_ body: () throws -> R) rethrows -> R {
        if DispatchQueue.getSpecific(key: queueKey) == ObjectIdentifier(self) { return try body() }
        return try queue.sync(execute: body)
    }

    private func registerFlag() -> CancellationFlag {
        let flag = CancellationFlag()
        activeFlags.withLock { $0.append(flag) }
        return flag
    }

    private func unregisterFlag(_ flag: CancellationFlag) {
        activeFlags.withLock { flags in flags.removeAll { $0 === flag } }
    }

    private func rootIndex(_ canonicalPath: String) -> Int? {
        roots.firstIndex { $0.core.canonicalPath == canonicalPath }
    }

    // MARK: Start

    private struct ResolvedRoot {
        var configuredPath: String
        var canonicalPath: String
        var rules: CompiledRules
        var fingerprint: UInt64
    }

    private func resolveConfiguration() -> [ResolvedRoot] {
        var seen = Set<String>()
        var canonical: [(RootConfiguration, String)] = []
        for root in configuration.roots {
            var path = Crawler.canonicalPath(root.path) ?? root.path
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            guard path.hasPrefix("/"), seen.insert(path).inserted else { continue }
            canonical.append((root, path))
        }
        return canonical.map { root, path in
            let prefix = path.hasSuffix("/") ? path : path + "/"
            let nested = canonical.map(\.1).filter { $0 != path && $0.hasPrefix(prefix) }.sorted()
            let rules = configuration.rules.applying(root.overrides)
            var fingerprint = rules.fingerprint
            for n in nested { var copy = n; fingerprint = copy.withUTF8 { fnv1a($0, seed: fingerprint) } }
            return ResolvedRoot(
                configuredPath: root.path, canonicalPath: path,
                rules: CompiledRules(rules, excludedAbsolutePaths: nested), fingerprint: fingerprint)
        }
    }

    private func startOnQueue() {
        guard !started else { return }
        started = true
        running = true
        let resolved = resolveConfiguration()
        var restored: [String: RootMeta] = [:]

        if let storage {
            do {
                if let data = try storage.load() {
                    let (table, meta) = try SnapshotCodec.decode(data)
                    core.table = table
                    let wanted = Set(resolved.map(\.canonicalPath))
                    var discarded: [UInt32] = []
                    for root in meta.roots {
                        if wanted.contains(root.canonicalPath) { restored[root.canonicalPath] = root }
                        else { core.table.removeSubtree(root.entryID, removed: &discarded) }
                    }
                }
            } catch {
                core.table = EntryTable()
                restored = [:]
                snapshotErrorBox.withLock { $0 = "load: \(error)" }
            }
        }

        roots = resolved.map { r in
            var root = Root(core: CoreRoot(
                configuredPath: r.configuredPath, canonicalPath: r.canonicalPath,
                pathBytes: Array(r.canonicalPath.utf8), rules: r.rules, fingerprint: r.fingerprint))
            if let meta = restored[r.canonicalPath] {
                root.core.entryID = meta.entryID
                root.core.unreadableDirectoryCount = meta.unreadableDirectoryCount
                root.restoredFromSnapshot = true
                root.scanComplete = meta.scanComplete && meta.rulesFingerprint == r.fingerprint
                root.lastScan = meta.lastScan.map { Date(timeIntervalSinceReferenceDate: $0) }
                root.lastEventID = meta.lastEventID
                root.historyUUID = meta.volumeUUID
                root.entryCount = core.table.descendantCount(of: meta.entryID)
            }
            return root
        }

        if core.table.liveCount > 0 {
            var ids: [UInt32] = []
            ids.reserveCapacity(core.table.liveCount)
            // Parents before children: roots first, then breadth-first.
            var cursor = 0
            ids.append(contentsOf: core.table.rootIDs)
            while cursor < ids.count {
                var c = core.table.firstChild[Int(ids[cursor])]
                while c != noEntry { ids.append(c); c = core.table.nextSibling[Int(c)] }
                cursor += 1
            }
            var changes = ChangeSet()
            changes.added = ids
            emit(changes, cause: .snapshot, root: nil)
        }
        publishStatus(notify: true)

        for root in roots { enqueueBringUp(root.core.canonicalPath) }
    }

    /// First contact with a root after start: replay missed events if the stored event id is
    /// still meaningful, otherwise reconcile by scanning.
    private func enqueueBringUp(_ canonicalPath: String) {
        let flag = registerFlag()
        pendingJobs += 1
        queue.async {
            defer { self.pendingJobs -= 1; self.unregisterFlag(flag) }
            guard self.running, let i = self.rootIndex(canonicalPath) else { return }
            let root = self.roots[i]
            if root.restoredFromSnapshot, root.scanComplete, let source = self.eventSource,
               let stored = root.historyUUID, let current = source.historyUUID(forPath: canonicalPath), stored == current,
               let last = root.lastEventID, last <= source.currentEventID(),
               self.startStream(i, since: last) {
                self.roots[i].state = .idle
                self.publishStatus(notify: true)
                return
            }
            self.scan(i, flag: flag)
        }
    }

    private func enqueueScan(_ canonicalPath: String) {
        let flag = registerFlag()
        pendingJobs += 1
        queue.async {
            defer { self.pendingJobs -= 1; self.unregisterFlag(flag) }
            guard self.running, let i = self.rootIndex(canonicalPath) else { return }
            self.scan(i, flag: flag)
        }
    }

    // MARK: Scanning

    private func scan(_ i: Int, flag: CancellationFlag) {
        if flag.isCancelled {
            // Cancelled before it began: nothing was touched. A root that never got its first
            // scan (or replay) is shown as incomplete; what is persisted stays truthful because
            // neither `scanComplete` nor the stored event id moved.
            if roots[i].state == .pending { roots[i].state = .incomplete; publishStatus(notify: true) }
            return
        }
        // Captured before the walk: everything up to this id is covered by the scan, and
        // anything later is replayed by the stream (applying an event twice is harmless).
        let sinceID = eventSource?.currentEventID()
        let previousCount = roots[i].entryCount
        roots[i].state = .scanning(entriesSeen: 0, fraction: previousCount > 0 ? 0 : nil)
        roots[i].lastProgressNotified = 0
        publishStatus(notify: true)

        // A root that did not exist at configuration time may resolve differently now.
        if !core.table.isLive(roots[i].core.entryID), let resolved = Crawler.canonicalPath(roots[i].core.configuredPath),
           resolved != roots[i].core.canonicalPath, rootIndex(resolved) == nil {
            stopStream(i)
            roots[i].core.canonicalPath = resolved
            roots[i].core.pathBytes = Array(resolved.utf8)
        }
        let canonicalPath = roots[i].core.canonicalPath

        var coreRoot = roots[i].core
        let (changes, outcome) = core.scanRoot(&coreRoot, cancellation: flag) { seen in
            self.reportProgress(i, seen: seen, previousCount: previousCount)
        }
        roots[i].core = coreRoot
        emit(changes, cause: .scan, root: canonicalPath)
        roots[i].entryCount = core.table.isLive(coreRoot.entryID) ? core.table.descendantCount(of: coreRoot.entryID) : 0
        roots[i].scanComplete = outcome == .complete
        switch outcome {
        case .complete:
            roots[i].state = .idle
            roots[i].lastScan = clock.now()
        case .cancelled: roots[i].state = .incomplete
        case .accessDenied: roots[i].state = .accessDenied
        case .missing: roots[i].state = .missing
        case .failed(let code): roots[i].state = .failed(errno: code)
        }
        if outcome != .cancelled, let source = eventSource {
            roots[i].lastEventID = sinceID
            roots[i].historyUUID = source.historyUUID(forPath: canonicalPath)
            if roots[i].stream == nil { _ = startStream(i, since: sinceID) }
        }
        dirtySinceSave = true
        scheduleSave()
        publishStatus(notify: true)
    }

    private func reportProgress(_ i: Int, seen: Int, previousCount: Int) {
        let fraction: Double? = previousCount > 0 ? min(0.99, Double(seen) / Double(previousCount)) : nil
        roots[i].state = .scanning(entriesSeen: seen, fraction: fraction)
        if seen - roots[i].lastProgressNotified >= 5_000 {
            // Tell the consumer every few thousand entries...
            roots[i].lastProgressNotified = seen
            publishStatus(notify: true)
        } else {
            // ...but keep the polled status exact at every directory.
            let state = roots[i].state
            statusBox.withLock { box in if i < box.count { box[i].state = state } }
        }
    }

    // MARK: Events

    @discardableResult
    private func startStream(_ i: Int, since: UInt64?) -> Bool {
        guard let source = eventSource else { return false }
        stopStream(i)
        tokenCounter += 1
        let token = tokenCounter
        let canonicalPath = roots[i].core.canonicalPath
        roots[i].streamToken = token
        roots[i].stream = source.makeStream(
            path: canonicalPath, sinceEventID: since, latency: options.eventLatency, queue: queue
        ) { [weak self] events in
            self?.handle(events, canonicalPath: canonicalPath, token: token)
        }
        return roots[i].stream != nil
    }

    private func stopStream(_ i: Int) {
        roots[i].stream?.stop()
        roots[i].stream = nil
        roots[i].streamToken = 0
    }

    /// Runs on the queue (the stream delivers there).
    private func handle(_ events: [FileEvent], canonicalPath: String, token: Int) {
        guard running, let i = rootIndex(canonicalPath), roots[i].streamToken == token else { return }
        let flag = registerFlag()
        defer { unregisterFlag(flag) }

        var coreRoot = roots[i].core
        let (changes, needsFullRescan, cancelled) = core.applyEvents(events, root: &coreRoot, cancellation: flag)
        roots[i].core = coreRoot
        let hadChanges = !changes.isEmpty
        emit(changes, cause: .events, root: canonicalPath)
        roots[i].entryCount += changes.added.count - changes.removed.count

        if let newest = events.last(where: { !$0.flags.contains(.historyDone) })?.id {
            roots[i].lastEventID = max(roots[i].lastEventID ?? 0, newest)
        }
        if cancelled {
            roots[i].scanComplete = false
            roots[i].state = .incomplete
        }
        if needsFullRescan {
            scan(i, flag: flag) // also resets lastEventID (covers an event-id wrap)
        } else {
            dirtySinceSave = true
            scheduleSave()
            if hadChanges || cancelled { publishStatus(notify: true) } else { publishStatus(notify: false) }
        }
    }

    // MARK: Configuration changes

    private func applyConfiguration() {
        let resolved = resolveConfiguration()
        let wanted = Set(resolved.map(\.canonicalPath))
        for i in roots.indices.reversed() where !wanted.contains(roots[i].core.canonicalPath) {
            stopStream(i)
            var coreRoot = roots[i].core
            let changes = core.dropRoot(&coreRoot)
            emit(changes, cause: .configuration, root: roots[i].core.canonicalPath)
            roots.remove(at: i)
        }
        var reordered: [Root] = []
        var toScan: [String] = []
        for r in resolved {
            if let i = rootIndex(r.canonicalPath) {
                var root = roots[i]
                root.core.configuredPath = r.configuredPath
                if root.core.fingerprint != r.fingerprint {
                    root.core.rules = r.rules
                    root.core.fingerprint = r.fingerprint
                    root.scanComplete = false
                    toScan.append(r.canonicalPath)
                }
                reordered.append(root)
            } else {
                reordered.append(Root(core: CoreRoot(
                    configuredPath: r.configuredPath, canonicalPath: r.canonicalPath,
                    pathBytes: Array(r.canonicalPath.utf8), rules: r.rules, fingerprint: r.fingerprint)))
                toScan.append(r.canonicalPath)
            }
        }
        roots = reordered
        dirtySinceSave = true
        publishStatus(notify: true)
        for path in toScan { enqueueScan(path) }
        scheduleSave()
    }

    // MARK: Feed and status

    private func emit(_ changes: ChangeSet, cause: ChangeBatch.Cause, root: String?) {
        guard !changes.isEmpty else { return }
        guard let consumer = consumerBox.withLock({ $0.value }) else { return }
        var list: [EntryChange] = []
        list.reserveCapacity(changes.removed.count + changes.renamed.count + changes.added.count + changes.modified.count)
        for id in changes.removed { list.append(.removed(EntryID(id))) }
        for r in changes.renamed {
            list.append(.renamed(EntryID(r.id), oldName: r.oldName, oldParent: r.oldParent == noEntry ? nil : EntryID(r.oldParent)))
        }
        for id in changes.added { list.append(.added(EntryID(id))) }
        // An entry modified and then removed in the same pass is only reported as removed.
        for id in changes.modified where core.table.isLive(id) { list.append(.modified(EntryID(id))) }
        let view = IndexView(core.table)
        let limit = max(1, options.maximumBatchSize)
        var start = 0
        while start < list.count {
            let end = min(list.count, start + limit)
            sequence += 1
            let slice = start == 0 && end == list.count ? list : Array(list[start..<end])
            consumer.fileIndex(self, didApply: ChangeBatch(sequence: sequence, cause: cause, root: root, changes: slice), view: view)
            start = end
        }
    }

    private func publishStatus(notify: Bool) {
        let snapshot = roots.map { root in
            RootStatus(
                path: root.core.configuredPath, canonicalPath: root.core.canonicalPath, state: root.state,
                entryCount: root.entryCount, lastScan: root.lastScan,
                unreadableDirectoryCount: root.core.unreadableDirectoryCount,
                isWatching: root.stream != nil, lastEventID: root.lastEventID)
        }
        let changed = statusBox.withLock { box -> Bool in
            if box == snapshot { return false }
            box = snapshot
            return true
        }
        if notify, changed, running, let consumer = consumerBox.withLock({ $0.value }) {
            consumer.fileIndex(self, didUpdateStatus: snapshot)
        }
    }

    // MARK: Snapshot

    private func scheduleSave() {
        guard storage != nil, let delay = options.snapshotSaveDelay, !saveScheduled else { return }
        saveScheduled = true
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            if self.running, self.dirtySinceSave { self.saveSnapshotOnQueue() }
        }
    }

    private func saveSnapshotOnQueue() {
        guard let storage else { return }
        if core.table.wastedNameBytes > 4096, core.table.wastedNameBytes > core.table.names.count / 4 {
            core.table.compactNames()
        }
        let meta = SnapshotMeta(
            savedAt: clock.now().timeIntervalSince1970,
            roots: roots.compactMap { root in
                guard core.table.isLive(root.core.entryID) else { return nil }
                return RootMeta(
                    configuredPath: root.core.configuredPath, canonicalPath: root.core.canonicalPath,
                    entryID: root.core.entryID, rulesFingerprint: root.core.fingerprint,
                    scanComplete: root.scanComplete, lastScan: root.lastScan?.timeIntervalSinceReferenceDate,
                    lastEventID: root.lastEventID, volumeUUID: root.historyUUID,
                    unreadableDirectoryCount: root.core.unreadableDirectoryCount)
            })
        do {
            try storage.save(try SnapshotCodec.encode(table: core.table, meta: meta))
            dirtySinceSave = false
            snapshotErrorBox.withLock { $0 = nil }
        } catch {
            snapshotErrorBox.withLock { $0 = "save: \(error)" }
        }
    }
}
