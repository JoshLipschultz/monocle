import Foundation

/// Result of offering content to the history.
public enum CaptureOutcome: Sendable, Equatable {
    /// A new item was added at the top.
    case added(ClipboardItem)
    /// The same content was already present; it moved to the top (same id, pin kept).
    case movedToTop(ClipboardItem)
    case skipped(ClipboardSkipReason)

    /// The item that is now at the top, if anything was recorded.
    public var item: ClipboardItem? {
        switch self {
        case .added(let i), .movedToTop(let i): return i
        case .skipped: return nil
        }
    }
}

/// The clipboard history: an ordered, persisted list of `ClipboardItem`s.
///
/// Thread-safe. Reads used per keystroke are O(1): `items` returns the
/// current immutable array without copying elements, and never waits for
/// disk I/O (mutations are serialised by a separate writer lock; the state
/// lock that readers take is only held for in-memory assignments).
/// Mutations write the index (and any blobs) synchronously and atomically;
/// they happen on copy events and user actions, never per keystroke.
///
/// The history never observes the pasteboard itself; `ClipboardPoller` or the
/// host feeds it. Creating a history records nothing, so "off by default" is
/// simply not starting a poller.
public final class ClipboardHistory: @unchecked Sendable {
    /// Serialises mutations and blob reads; held across disk I/O.
    private let writeLock = NSLock()
    /// Guards the in-memory state; never held across disk I/O. Writers take
    /// it (inside `writeLock`) only to assign; readers take it alone.
    private let lock = NSLock()
    private let storage: ClipboardStorage
    private let clock: any ClipboardClock

    // Written under `writeLock` + `lock`; read under either.
    private var _items: [ClipboardItem] = []       // most recently copied first
    private var _configuration: ClipboardConfiguration
    private var _generation: UInt64 = 0
    private var _lastPersistenceError: String?
    private var readOnly = false                   // `writeLock` only

    /// What happened when the directory was opened.
    public var loadReport: ClipboardLoadReport { _loadReport }
    private nonisolated(unsafe) var _loadReport = ClipboardLoadReport(status: .fresh, itemCount: 0, droppedItems: 0, removedStrayFiles: 0)

    /// Opens (or creates) a history stored in `directory`.
    ///
    /// The directory is created with mode 0700 if needed (an existing one is
    /// tightened to 0700). Never throws: problems are described by `loadReport`.
    public init(directory: URL,
                configuration: ClipboardConfiguration = ClipboardConfiguration(),
                clock: any ClipboardClock = SystemClipboardClock()) {
        self.storage = ClipboardStorage(directory: directory)
        self.clock = clock
        self._configuration = configuration

        var report = ClipboardLoadReport(status: .fresh, itemCount: 0, droppedItems: 0, removedStrayFiles: 0)
        do {
            try storage.prepare()
        } catch {
            readOnly = true
            _lastPersistenceError = "\(error)"
            report.status = .storageUnavailable
            _loadReport = report
            return
        }

        var loaded: [ClipboardItem] = []
        var needsSave = false
        if let data = storage.read(storage.indexURL) {
            let decoder = JSONDecoder()
            var parsed = false
            if let header = try? decoder.decode(IndexHeader.self, from: data) {
                if header.schemaVersion > IndexFile.currentSchemaVersion {
                    // Written by a newer build: leave every file alone.
                    readOnly = true
                    report.status = .unsupportedSchema(version: header.schemaVersion)
                    _loadReport = report
                    return
                }
                if header.schemaVersion >= 1,
                   let lossy = try? decoder.decode(LossyIndex.self, from: Self.migrate(data, from: header.schemaVersion)) {
                    report.status = lossy.dropped > 0 ? .recovered : .loaded
                    report.droppedItems = lossy.dropped
                    loaded = lossy.items
                    parsed = true
                }
            }
            if !parsed {
                // Not an index at all. Nothing in it can be used, and the
                // payloads only it could reach are removed below, so no copy
                // is kept either: a copy would hold clipboard text outside
                // retention, per-item delete and (until clear-all) the user's
                // control.
                storage.remove(storage.indexURL)
                report.status = .recovered
            }
        } else if storage.exists(storage.indexURL), !storage.removeEmptyDirectory(storage.indexURL) {
            // Present but not readable right now (permissions, I/O error, or
            // a non-empty directory; an empty directory was just removed and
            // the history starts fresh). That says nothing about its contents, so
            // nothing is deleted: the stored payloads may be perfectly good.
            readOnly = true
            _lastPersistenceError = "index could not be read: \(storage.indexURL.path)"
            report.status = .indexUnreadable
            _loadReport = report
            return
        }
        // A quarantined index left by an earlier version of the kit.
        storage.remove(storage.corruptIndexURL)

        // Validate records and their blobs.
        var seen = Set<String>()
        var valid: [ClipboardItem] = []
        valid.reserveCapacity(loaded.count)
        for var item in loaded {
            guard item.isValid, seen.insert(item.id).inserted else {
                report.droppedItems += 1
                continue
            }
            var roles: [BlobRole] = []
            var lostRequired = false
            for role in Set(item.blobs) where storage.exists(storage.blobURL(id: item.id, role: role)) == false {
                if role == .text { lostRequired = true }
                needsSave = true
            }
            if lostRequired {
                report.droppedItems += 1
                continue
            }
            for role in BlobRole.allCases where item.blobs.contains(role)
                && storage.exists(storage.blobURL(id: item.id, role: role)) {
                roles.append(role)
            }
            item.blobs = roles
            if item.kind == .richText, !roles.contains(.rtf), !roles.contains(.html) { item.kind = .text }
            valid.append(item)
        }
        if report.droppedItems > 0 {
            needsSave = true
            if report.status == .loaded { report.status = .recovered }
        }
        // The stored order is the order the user saw (most recently copied
        // first). It is not re-derived from dates: the wall clock can step back.
        _items = valid
        let before = _items.count
        pruneLocked()
        if _items.count != before { needsSave = true }
        report.itemCount = _items.count
        report.removedStrayFiles = storage.removeStrayFiles(keeping: Self.blobNames(_items)).removed
        if needsSave { saveLocked() }
        _loadReport = report
    }

    /// Hook for future schema upgrades; version 1 is the only one so far.
    private static func migrate(_ data: Data, from version: Int) -> Data { data }

    private static func blobNames(_ items: [ClipboardItem]) -> Set<String> {
        var names = Set<String>()
        for item in items {
            for role in item.blobs { names.insert("\(item.id).\(role.rawValue)") }
        }
        return names
    }

    // MARK: Reading (cheap; safe per keystroke)

    /// All items, most recently copied first. O(1): returns the stored array.
    public var items: [ClipboardItem] {
        lock.lock(); defer { lock.unlock() }
        return _items
    }

    /// Pinned items first (each group most recent first). O(n), one allocation.
    public func itemsPinnedFirst() -> [ClipboardItem] {
        let all = items
        var out: [ClipboardItem] = []
        out.reserveCapacity(all.count)
        for i in all where i.isPinned { out.append(i) }
        for i in all where !i.isPinned { out.append(i) }
        return out
    }

    /// Increases on every change to the list; compare to know when to refresh.
    public var generation: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return _generation
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return _items.count
    }

    /// O(n) lookup by id.
    public func item(id: String) -> ClipboardItem? {
        lock.lock(); defer { lock.unlock() }
        return _items.first { $0.id == id }
    }

    /// Description of the most recent failed disk operation (a write, or a
    /// delete during `clearAll`), nil after a successful one.
    public var lastPersistenceError: String? {
        lock.lock(); defer { lock.unlock() }
        return _lastPersistenceError
    }

    public var configuration: ClipboardConfiguration {
        lock.lock(); defer { lock.unlock() }
        return _configuration
    }

    /// Replaces the configuration and applies the new retention limits at once.
    public func updateConfiguration(_ configuration: ClipboardConfiguration) {
        writeLock.lock(); defer { writeLock.unlock() }
        lock.withLock { _configuration = configuration }
        if pruneLocked() > 0 { changedLocked() }
    }

    // MARK: Capturing

    /// Applies the capture rules to `pasteboard` and records the content if allowed.
    ///
    /// The content is recorded only if `pasteboard.changeCount` is the same
    /// before the type check and after the last data read, so the rules are
    /// never applied to one copy and the data taken from the next. If the
    /// pasteboard changes during the read, the new contents are evaluated
    /// from scratch (up to three attempts, then `.skipped(.pasteboardChanged)`).
    /// `sourceApp` is applied to whichever contents are finally read; a host
    /// that needs the app re-sampled per copy should use `ClipboardPoller`.
    @discardableResult
    public func capture(from pasteboard: some ClipboardPasteboard, sourceApp: SourceApp?) -> CaptureOutcome {
        capture(from: pasteboard, sourceApp: sourceApp, stillWanted: { true }).outcome
            ?? .skipped(.pasteboardChanged)
    }

    /// As above, for the poller. `stillWanted` is asked before each read and
    /// again just before storing; when it says no, nothing is stored.
    /// With `expectedChangeCount`, only the contents with exactly that change
    /// count are considered and there is no retry: `sourceApp` was sampled
    /// for that copy, and a later copy may come from a different (possibly
    /// excluded) app, so it must not be judged or stored under this one.
    /// Returns the outcome together with the change count it belongs to, or
    /// (nil, nil) when nothing was decided.
    func capture(from pasteboard: some ClipboardPasteboard, sourceApp: SourceApp?,
                 expectedChangeCount: Int? = nil,
                 stillWanted: () -> Bool) -> (outcome: CaptureOutcome?, changeCount: Int?) {
        let config = configuration
        for _ in 0..<(expectedChangeCount == nil ? 3 : 1) {
            guard stillWanted() else { return (nil, nil) }
            let before = pasteboard.changeCount
            if let expected = expectedChangeCount, before != expected { return (nil, nil) }
            let decision = ClipboardCapture.evaluate(pasteboard, sourceApp: sourceApp, configuration: config)
            guard pasteboard.changeCount == before else { continue }
            guard stillWanted() else { return (nil, nil) }
            switch decision {
            case .skipped(let reason): return (.skipped(reason), before)
            case .capture(let content): return (add(content, sourceApp: sourceApp), before)
            }
        }
        return (nil, nil)
    }

    /// Records already-extracted content, bypassing the pasteboard rules: the
    /// marker types and the size caps (`maxTextBytes`, `maxFileListBytes`,
    /// image caps) are the caller's business here. The exclusion list is
    /// still honoured. Re-adding existing content moves it to the top,
    /// keeping its id and pin.
    ///
    /// Content that could not be loaded back is refused rather than stored:
    /// blank text (`.empty`), and relative or otherwise unusable file paths or
    /// an inconsistent `CapturedContent` (`.unsupported`).
    @discardableResult
    public func add(_ content: CapturedContent, sourceApp: SourceApp?) -> CaptureOutcome {
        writeLock.lock(); defer { writeLock.unlock() }
        if readOnly { return .skipped(.storageUnavailable) }
        if let app = sourceApp, ClipboardCapture.isExcluded(bundleID: app.bundleID, configuration: _configuration) {
            return .skipped(.excludedApp)
        }
        let config = _configuration
        let now = clock.now()
        let inlineBytes = max(1, config.inlineTextBytes)

        // Build the record.
        var blobs: [(BlobRole, Data)] = []
        var searchText = ""
        var truncated = false
        var kind = content.kind
        var title: String
        switch content.kind {
        case .text, .richText:
            guard let text = content.text, !text.isEmpty else { return .skipped(.empty) }
            title = ClipboardTitle.make(from: text, limit: config.titleLength)
            // Nothing visible (only whitespace or invisible characters).
            guard !title.isEmpty else { return .skipped(.empty) }
            if text.utf8.count > max(0, config.inlineTextBytes) {
                searchText = Self.prefix(of: text, maxBytes: inlineBytes)
                truncated = true
                blobs.append((.text, Data(text.utf8)))
            } else {
                searchText = text
            }
            if let rtf = content.rtf { blobs.append((.rtf, rtf)) }
            if let html = content.html { blobs.append((.html, html)) }
            kind = (content.rtf != nil || content.html != nil) ? .richText : .text
        case .files:
            guard !content.filePaths.isEmpty else { return .skipped(.empty) }
            // The paths are the payload (`filePaths`); `searchText` is only a
            // bounded prefix of them, so a long list is not stored twice.
            for path in content.filePaths {
                let separator = searchText.isEmpty ? 0 : 1
                if searchText.utf8.count + separator + path.utf8.count > inlineBytes {
                    let room = inlineBytes - searchText.utf8.count - separator
                    let part = room > 0 ? Self.prefix(of: path, maxBytes: room) : ""
                    if !part.isEmpty {
                        if separator == 1 { searchText.append("\n") }
                        searchText.append(part)
                    }
                    truncated = true
                    break
                }
                if separator == 1 { searchText.append("\n") }
                searchText.append(path)
            }
            title = Self.fileTitle(content.filePaths, limit: config.titleLength)
            if title.isEmpty { title = content.filePaths.count == 1 ? "1 file" : "\(content.filePaths.count) files" }
        case .image:
            guard let info = content.image else { return .skipped(.empty) }
            title = Self.imageTitle(info)
            if let data = content.imageData { blobs.append((.image, data)) }
        }

        // De-duplicate: same kind class, same hash and length, and (when both
        // texts are held in full) the same text.
        let existingIndex = _items.firstIndex { other in
            other.contentHash == content.contentHash && other.byteCount == content.byteCount
                && Self.kindClass(other.kind) == Self.kindClass(kind)
                && (truncated || other.isTextTruncated || other.searchText == searchText)
        }

        var item: ClipboardItem
        let oldRoles: [BlobRole]
        if let idx = existingIndex {
            item = _items[idx]
            oldRoles = item.blobs
        } else {
            item = ClipboardItem(
                id: UUID().uuidString, kind: kind, title: title, date: now, firstCopied: now,
                copyCount: 0, isPinned: false, sourceApp: sourceApp, byteCount: content.byteCount,
                searchText: searchText, isTextTruncated: truncated, filePaths: content.filePaths,
                image: content.image, blobs: [], contentHash: content.contentHash)
            oldRoles = []
        }
        // A re-copy replaces the stored representations with the latest
        // ones, except that an image blob already held is not thrown away.
        let newRoles = blobs.map(\.0)
        let keptImage = oldRoles.contains(.image) && !newRoles.contains(.image)
        item.blobs = newRoles + (keptImage ? [.image] : [])
        item.kind = kind
        item.title = title
        item.date = now
        if item.copyCount < Int.max { item.copyCount += 1 }   // a damaged index may hold any value
        item.searchText = searchText
        item.isTextTruncated = truncated
        if sourceApp != nil || existingIndex == nil { item.sourceApp = sourceApp }
        if content.image != nil { item.image = content.image }

        // The loader drops records that fail `isValid`; never create one.
        guard item.isValid else { return .skipped(.unsupported) }

        // Write blobs before the index refers to them.
        do {
            for (role, data) in blobs {
                try storage.writeAtomically(data, to: storage.blobURL(id: item.id, role: role))
            }
        } catch {
            lock.withLock { _lastPersistenceError = "\(error)" }
            if existingIndex == nil { storage.removeBlobs(of: item) }
            return .skipped(.storageUnavailable)
        }
        for role in oldRoles where !item.blobs.contains(role) {
            storage.remove(storage.blobURL(id: item.id, role: role))
        }

        var updated = _items
        if let idx = existingIndex { updated.remove(at: idx) }
        updated.insert(item, at: 0)
        lock.withLock { _items = updated }
        pruneLocked()
        changedLocked()
        return existingIndex == nil ? .added(item) : .movedToTop(item)
    }

    // MARK: Editing

    /// Pins or unpins an item. Pinned items are exempt from retention.
    /// Returns false when the id is unknown.
    @discardableResult
    public func setPinned(_ pinned: Bool, id: String) -> Bool {
        writeLock.lock(); defer { writeLock.unlock() }
        guard !readOnly, let idx = _items.firstIndex(where: { $0.id == id }) else { return false }
        guard _items[idx].isPinned != pinned else { return true }
        lock.withLock { _items[idx].isPinned = pinned }
        pruneLocked()   // an unpinned item may now be over a limit
        changedLocked()
        return true
    }

    /// Deletes one item and its blobs. Returns false when the id is unknown.
    @discardableResult
    public func delete(id: String) -> Bool {
        writeLock.lock(); defer { writeLock.unlock() }
        guard !readOnly, let idx = _items.firstIndex(where: { $0.id == id }) else { return false }
        let item = lock.withLock { _items.remove(at: idx) }
        changedLocked()
        storage.removeBlobs(of: item)
        return true
    }

    /// Deletes every item (optionally keeping pinned ones) and all their blobs.
    ///
    /// If the history was read-only because of a newer-schema or unreadable
    /// index, this also deletes that index and makes the history writable again.
    ///
    /// Returns false, and sets `lastPersistenceError`, when something could
    /// not be deleted from disk (for example the directory has become
    /// read-only). The in-memory list is cleared regardless; if the index
    /// file cannot be deleted, it is overwritten in place with an empty index
    /// when that is still possible, so the cleared items do not come back at
    /// the next launch. Show the error to the user: a failed clear is a
    /// privacy problem, not a cosmetic one.
    @discardableResult
    public func clearAll(keepPinned: Bool = false) -> Bool {
        writeLock.lock(); defer { writeLock.unlock() }
        let wasReadOnly = readOnly
        if readOnly {
            do {
                try storage.prepare()
            } catch {
                lock.withLock { _lastPersistenceError = "\(error)" }
                return false
            }
            readOnly = false
        }
        let remaining = keepPinned ? _items.filter(\.isPinned) : []
        lock.withLock { _items = remaining }
        var failure = storage.remove(storage.corruptIndexURL)
        if let f = storage.removeStrayFiles(keeping: Self.blobNames(remaining)).failure, failure == nil { failure = f }
        if remaining.isEmpty {
            // Leave no index at all rather than an empty one.
            if let f = storage.remove(storage.indexURL) {
                failure = f
                let empty = try? JSONEncoder().encode(IndexFile(schemaVersion: IndexFile.currentSchemaVersion, items: []))
                if let empty, storage.overwriteInPlace(storage.indexURL, with: empty) {
                    failure = f + " (its contents were erased in place instead)"
                } else if wasReadOnly {
                    // Still cannot be replaced: stay read-only as before.
                    readOnly = true
                }
            }
            lock.withLock { _generation &+= 1 }
        } else {
            let saved = saveLocked()
            lock.withLock { _generation &+= 1 }
            if !saved { failure = lock.withLock { _lastPersistenceError } ?? failure }
        }
        // After the save, which resets the error on success.
        lock.withLock { _lastPersistenceError = failure }
        return failure == nil
    }

    /// Applies retention now (the poller calls this on every tick, so items
    /// age out without a new copy). Returns the number of items removed.
    /// O(n) with no allocation when nothing is removed.
    @discardableResult
    public func prune() -> Int {
        writeLock.lock(); defer { writeLock.unlock() }
        guard !readOnly else { return 0 }
        let removed = pruneLocked()
        if removed > 0 { changedLocked() }
        return removed
    }

    // MARK: Restoring

    /// The full plain text of a text item (reads the blob for long text).
    public func fullText(for id: String) -> String? {
        writeLock.lock(); defer { writeLock.unlock() }
        guard let item = _items.first(where: { $0.id == id }) else { return nil }
        return fullTextLocked(item)
    }

    /// What to put back on the pasteboard to restore an item, most specific
    /// representation last. Empty when the id is unknown or the item is an
    /// image whose bytes were not stored.
    ///
    /// Reads blob files and waits for any mutation in progress; call it when
    /// the user picks an item, not per keystroke.
    public func pasteboardRepresentations(for id: String) -> [PasteboardRepresentation] {
        writeLock.lock(); defer { writeLock.unlock() }
        guard let item = _items.first(where: { $0.id == id }) else { return [] }
        var out: [PasteboardRepresentation] = []
        switch item.kind {
        case .text, .richText:
            guard let text = fullTextLocked(item) else { return [] }
            out.append(.init(type: PasteboardType.plainText, data: Data(text.utf8)))
            for (role, type) in [(BlobRole.rtf, PasteboardType.rtf), (.html, PasteboardType.html)]
            where item.blobs.contains(role) {
                if let d = storage.read(storage.blobURL(id: item.id, role: role)) {
                    out.append(.init(type: type, data: d))
                }
            }
        case .files:
            guard let first = item.filePaths.first else { return [] }
            out.append(.init(type: PasteboardType.plainText,
                             data: Data(item.filePaths.joined(separator: "\n").utf8)))
            if let plist = try? PropertyListSerialization.data(
                fromPropertyList: item.filePaths, format: .xml, options: 0) {
                out.append(.init(type: PasteboardType.legacyFilenames, data: plist))
            }
            out.append(.init(type: PasteboardType.fileURL,
                             data: Data(URL(fileURLWithPath: first).absoluteString.utf8)))
        case .image:
            guard item.blobs.contains(.image), let info = item.image,
                  let d = storage.read(storage.blobURL(id: item.id, role: .image)) else { return [] }
            out.append(.init(type: info.type, data: d))
        }
        return out
    }

    // MARK: Internals (call with `writeLock` held and `lock` not held)

    private func fullTextLocked(_ item: ClipboardItem) -> String? {
        guard item.kind == .text || item.kind == .richText else { return nil }
        if !item.isTextTruncated { return item.searchText }
        guard let d = storage.read(storage.blobURL(id: item.id, role: .text)) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    /// Removes unpinned items past the age limit, then the oldest unpinned
    /// items beyond the count limit. Does not save.
    @discardableResult
    private func pruneLocked() -> Int {
        let config = _configuration
        let now = clock.now()
        let limit = max(0, config.maxItems)
        var unpinned = 0
        var needsWork = false
        for item in _items where !item.isPinned {
            unpinned += 1
            if unpinned > limit { needsWork = true; break }
            if let age = config.maxAge, now.timeIntervalSince(item.date) > age { needsWork = true; break }
        }
        guard needsWork else { return 0 }
        var kept: [ClipboardItem] = []
        kept.reserveCapacity(_items.count)
        var removed: [ClipboardItem] = []
        unpinned = 0
        for item in _items {
            if item.isPinned { kept.append(item); continue }
            let expired = config.maxAge.map { now.timeIntervalSince(item.date) > $0 } ?? false
            if expired || unpinned >= limit {
                removed.append(item)
            } else {
                unpinned += 1
                kept.append(item)
            }
        }
        lock.withLock { _items = kept }
        for item in removed { storage.removeBlobs(of: item) }
        return removed.count
    }

    private func changedLocked() {
        saveLocked()
        lock.withLock { _generation &+= 1 }
    }

    @discardableResult
    private func saveLocked() -> Bool {
        guard !readOnly else { return false }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(IndexFile(schemaVersion: IndexFile.currentSchemaVersion, items: _items))
            try storage.writeAtomically(data, to: storage.indexURL)
            lock.withLock { _lastPersistenceError = nil }
            return true
        } catch {
            lock.withLock { _lastPersistenceError = "\(error)" }
            return false
        }
    }

    private static func kindClass(_ kind: ClipboardKind) -> Int {
        switch kind {
        case .text, .richText: return 0
        case .files: return 1
        case .image: return 2
        }
    }

    /// Longest prefix of `text` that fits in `maxBytes` UTF-8 bytes without
    /// splitting a character. When even the first character does not fit (one
    /// huge grapheme cluster), falls back to cutting between its scalars, and
    /// returns "" only when the first scalar alone is too large.
    /// Cost: O(maxBytes).
    static func prefix(of text: String, maxBytes: Int) -> String {
        var bytes = 0
        var end = text.startIndex
        for idx in text.indices {
            let next = text.index(after: idx)
            let size = text[idx..<next].utf8.count
            if bytes + size > maxBytes { break }
            bytes += size
            end = next
        }
        if end == text.startIndex, let first = text.first {
            var out = String.UnicodeScalarView()
            var used = 0
            for scalar in first.unicodeScalars {
                let size = UTF8.width(scalar)
                if used + size > maxBytes { break }
                out.append(scalar)
                used += size
            }
            return String(out)
        }
        return String(text[..<end])
    }

    static func fileTitle(_ paths: [String], limit: Int) -> String {
        let first = (paths[0] as NSString).lastPathComponent
        let name = first.isEmpty ? paths[0] : first
        let raw = paths.count == 1 ? name : "\(name) and \(paths.count - 1) more"
        return ClipboardTitle.make(from: raw, limit: limit)
    }

    static func imageTitle(_ info: ClipboardImageInfo) -> String {
        if let w = info.pixelWidth, let h = info.pixelHeight {
            return "\(info.formatName) image \(w)×\(h)"
        }
        return "\(info.formatName) image"
    }
}
