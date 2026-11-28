import Foundation
import Synchronization

/// One remembered search.
public struct SearchHistoryEntry: Codable, Sendable, Equatable {
    public var engineID: String
    /// The query as last typed (trimmed).
    public var query: String
    /// When it was last searched.
    public var date: Date

    public init(engineID: String, query: String, date: Date) {
        self.engineID = engineID
        self.query = query
        self.date = date
    }
}

public enum SearchHistoryError: Error, Equatable, Sendable {
    /// The stored history could not be read, or could not be understood and
    /// could not be kept aside, so writing now would destroy it.
    case storageNotLoaded
}

/// Recent searches per engine (SPEC §16 "In the mode"), kept only on this
/// Mac in the injected storage (`FileSearchStorage.history(directory:)`
/// writes `search-history.json` atomically).
///
/// - **Newest first.** Searching a query again moves it to the top with the
///   new date and spelling; queries are the same when they are equal after
///   trimming and ignoring case (`Lego` and `lego` are one entry; `café` and
///   `cafe` are two).
/// - **Bounded:** at most `maxEntriesPerEngine` per engine and `maxEntries`
///   in all; the oldest go first.
/// - **Never stores** for an engine whose history is switched off, an empty
///   query, or one over `SearchTable.maxInputBytes`. The store keeps its own
///   persisted list of switched-off engines (`isEnabled(engineID:)`), so a
///   stale `SearchEngine` value that still says "on" cannot record, and
///   `recent` lists nothing for them. Switch history off with
///   `SearchEngineStore.setHistoryEnabled(_:engineID:history:)` (or
///   `setEnabled(_:engineID:)` here), which also deletes what is stored; a
///   refused `record` deletes it too, and `prune(keeping:)` drops every
///   switched-off or removed engine and sets the list to the table's
///   switches. A refused `record` writes nothing new. Off
///   wins: an engine turned off here stays off until `setEnabled(true, …)`,
///   the three-argument `setHistoryEnabled(true, …)` or `prune(keeping:)`
///   with a table where it is on.
/// - **Failures:** a write that fails leaves the history as it was and
///   throws. Unusable stored bytes are handed to `preserveUnreadable` and the
///   history starts empty; if they cannot be kept, or the storage cannot be
///   read, every write throws `storageNotLoaded` (reads still work, empty).
///
/// One store per process; it does not re-read the storage before writing.
public final class SearchHistoryStore: Sendable {
    public let maxEntriesPerEngine: Int
    public let maxEntries: Int

    private struct Item: Sendable {
        var entry: SearchHistoryEntry
        /// Lowercased trimmed query: the de-duplication key.
        var key: String
        /// Case- and diacritic-folded query, for prefix filtering.
        var folded: [UInt8]
    }

    /// Newest first.
    private let items: Mutex<[Item]>
    /// Engines whose history is off; persisted with the entries.
    private let disabled: Mutex<Set<String>>
    private let storage: any SearchStorage
    private let blocked: Mutex<Bool>
    private let issue: Mutex<SearchEngineStore.LoadIssue?>
    /// Serialises writes (encode + save + commit).
    private let writing = Mutex<Void>(())

    public init(storage: any SearchStorage, maxEntriesPerEngine: Int = 50, maxEntries: Int = 1000) {
        self.storage = storage
        self.maxEntriesPerEngine = max(1, maxEntriesPerEngine)
        self.maxEntries = max(1, maxEntries)
        var items: [Item] = []
        var disabled: Set<String> = []
        var issue: SearchEngineStore.LoadIssue?
        var blocked = false
        do {
            if let data = try storage.load() {
                do {
                    let decoded = try Self.decode(data)
                    items = decoded.entries.map(Self.item)
                    disabled = decoded.disabled
                    if decoded.skipped > 0 { issue = .skippedRows(decoded.skipped) }
                } catch {
                    issue = error
                }
                if issue != nil {
                    do { try storage.preserveUnreadable(data) } catch { blocked = true }
                }
            }
        } catch {
            issue = .unreadable(String(describing: error))
            blocked = true
        }
        // A file written with larger bounds is trimmed to these.
        items = Self.bounded(Self.deduplicated(items), perEngine: self.maxEntriesPerEngine, total: self.maxEntries)
        items.removeAll { disabled.contains($0.entry.engineID) }
        self.items = Mutex(items)
        self.disabled = Mutex(disabled)
        self.issue = Mutex(issue)
        self.blocked = Mutex(blocked)
    }

    /// Why the stored history was not (fully) used, if so.
    public var loadIssue: SearchEngineStore.LoadIssue? { issue.withLock { $0 } }
    /// True when writes throw `SearchHistoryError.storageNotLoaded`.
    public var isWritingBlocked: Bool { blocked.withLock { $0 } }

    // MARK: Reading

    /// Every entry, newest first.
    public var entries: [SearchHistoryEntry] { items.withLock { $0.map(\.entry) } }

    /// False when history is switched off for the engine in this store.
    public func isEnabled(engineID: String) -> Bool { !disabled.withLock { $0.contains(engineID) } }

    /// The engines whose history is switched off in this store.
    public var disabledEngineIDs: Set<String> { disabled.withLock { $0 } }

    /// Recent queries for one engine, newest first, whose query starts with
    /// `prefix` (trimmed; case- and diacritic-insensitive; empty means all).
    /// Cost: one pass over the stored entries (at most `maxEntries`).
    /// Empty for an engine whose history is switched off here.
    public func recent(engineID: String, prefix: String = "", limit: Int = 8) -> [SearchHistoryEntry] {
        guard limit > 0, isEnabled(engineID: engineID) else { return [] }
        let needle = EngineDiscoveryIndex.fold(prefix.trimmingCharacters(in: .whitespacesAndNewlines))
        return items.withLock { items in
            var out: [SearchHistoryEntry] = []
            for item in items where item.entry.engineID == engineID
                && EngineDiscoveryIndex.hasPrefix(item.folded, from: 0, needle) {
                out.append(item.entry)
                if out.count == limit { break }
            }
            return out
        }
    }

    /// As `recent(engineID:prefix:limit:)`, and also empty unless `table`
    /// has the engine with history on. The mode should call this one, with
    /// the store's current table, so a switch changed by any setter hides
    /// past searches at once.
    public func recent(engineID: String, prefix: String = "", limit: Int = 8, in table: SearchTable) -> [SearchHistoryEntry] {
        guard table.engine(id: engineID)?.isHistoryEnabled == true else { return [] }
        return recent(engineID: engineID, prefix: prefix, limit: limit)
    }

    // MARK: Writing

    /// Records a search on `engine`. Returns false, storing nothing, when the
    /// engine's history is off (on the value passed in, or in this store's
    /// own list) or the query is empty or over-long. When the value says off,
    /// anything still stored for the engine (the app forgot to clear it when
    /// the switch was turned off) is deleted as well; nothing is written when
    /// there is nothing to delete.
    @discardableResult
    public func record(query: String, engine: SearchEngine, date: Date = Date()) throws -> Bool {
        guard engine.isHistoryEnabled else {
            if items.withLock({ $0.contains { $0.entry.engineID == engine.id } }) {
                try clear(engineID: engine.id)
            }
            return false
        }
        guard isEnabled(engineID: engine.id) else { return false }
        return try record(query: query, engineID: engine.id, date: date)
    }

    /// As `record(query:engine:date:)`, looking the engine up in `table`;
    /// false for an engine the table does not have.
    @discardableResult
    public func record(query: String, engineID: String, in table: SearchTable, date: Date = Date()) throws -> Bool {
        guard let engine = table.engine(id: engineID) else { return false }
        return try record(query: query, engine: engine, date: date)
    }

    private func record(query: String, engineID: String, date: Date) throws -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !engineID.isEmpty, trimmed.utf8.count <= SearchTable.maxInputBytes else { return false }
        let item = Self.item(SearchHistoryEntry(engineID: engineID, query: trimmed, date: date))
        var stored = false
        try change { items, disabled in
            // Checked again under the write lock: a concurrent switch-off wins.
            guard !disabled.contains(engineID) else { return }
            stored = true
            items.removeAll { $0.entry.engineID == engineID && $0.key == item.key }
            items.insert(item, at: 0)
            items = Self.bounded(items, perEngine: self.maxEntriesPerEngine, total: self.maxEntries)
        }
        return stored
    }

    /// Forgets one query (matched as for de-duplication).
    public func delete(engineID: String, query: String) throws {
        let key = Self.key(query)
        try change { items, _ in items.removeAll { $0.entry.engineID == engineID && $0.key == key } }
    }

    /// Forgets every search on one engine.
    public func clear(engineID: String) throws {
        try change { items, _ in items.removeAll { $0.entry.engineID == engineID } }
    }

    /// Switches history on or off for one engine in this store (persisted).
    /// Turning it off deletes the engine's stored searches in the same write.
    public func setEnabled(_ enabled: Bool, engineID: String) throws {
        try change { items, disabled in
            if enabled {
                disabled.remove(engineID)
            } else {
                disabled.insert(engineID)
                items.removeAll { $0.entry.engineID == engineID }
            }
        }
    }

    /// Forgets everything ("Clear Search History").
    public func clearAll() throws {
        try change { items, _ in items.removeAll() }
    }

    /// Drops the history of engines that are not in `table` or whose history
    /// is switched off, and sets this store's own off list to the table's
    /// switched-off engines (so a switch changed by any setter, or by
    /// `update`, reaches it). Call it after every engine table change, with the
    /// store's real table: a placeholder (defaults only) or the table of a
    /// store that could not load its file (`loadIssue != nil`) would delete
    /// the history of every engine the user added.
    public func prune(keeping table: SearchTable) throws {
        try change { items, disabled in
            disabled = Set(table.engines.filter { !$0.isHistoryEnabled }.map(\.id))
            items.removeAll { table.engine(id: $0.entry.engineID)?.isHistoryEnabled != true }
        }
    }

    /// Accepts the loss of stored history that could not be read or kept:
    /// writes the current (empty) history over it. Only on the user's say-so.
    public func overwriteUnreadableStorage() throws {
        try writing.withLock { _ in
            let current = items.withLock { $0 }
            try storage.save(Self.encode(current.map(\.entry), disabled: disabled.withLock { $0 }))
            blocked.withLock { $0 = false }
        }
    }

    /// Saves first, commits after: a failed save changes nothing. No write
    /// at all when nothing changed.
    private func change(_ body: (inout [Item], inout Set<String>) -> Void) throws {
        try writing.withLock { _ in
            if blocked.withLock({ $0 }) { throw SearchHistoryError.storageNotLoaded }
            let before = items.withLock { $0 }
            let disabledBefore = disabled.withLock { $0 }
            var after = before
            var disabledAfter = disabledBefore
            body(&after, &disabledAfter)
            guard after.map(\.entry) != before.map(\.entry) || disabledAfter != disabledBefore else { return }
            try storage.save(Self.encode(after.map(\.entry), disabled: disabledAfter))
            items.withLock { $0 = after }
            disabled.withLock { $0 = disabledAfter }
        }
    }

    // MARK: Helpers

    private static func key(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func item(_ entry: SearchHistoryEntry) -> Item {
        Item(entry: entry, key: key(entry.query), folded: EngineDiscoveryIndex.fold(entry.query))
    }

    private static func deduplicated(_ items: [Item]) -> [Item] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0.entry.engineID + "\u{0}" + $0.key).inserted }
    }

    private static func bounded(_ items: [Item], perEngine: Int, total: Int) -> [Item] {
        var counts: [String: Int] = [:]
        var out: [Item] = []
        out.reserveCapacity(min(items.count, total))
        for item in items {
            let n = counts[item.entry.engineID, default: 0]
            guard n < perEngine else { continue }
            counts[item.entry.engineID] = n + 1
            out.append(item)
            if out.count == total { break }
        }
        return out
    }

    // MARK: Coding

    static let formatVersion = 1

    private struct File: Codable {
        var version: Int
        var entries: [Lossy]
        /// Engines with history off (sorted). Absent in files written before
        /// it existed; older readers ignore it.
        var disabledEngineIDs: [String]?
    }

    private struct Lossy: Codable {
        var value: SearchHistoryEntry?
        init(_ value: SearchHistoryEntry) { self.value = value }
        init(from decoder: Decoder) throws { value = try? SearchHistoryEntry(from: decoder) }
        func encode(to encoder: Encoder) throws { try value?.encode(to: encoder) }
    }

    private struct VersionProbe: Decodable { var version: Int }

    static func encode(_ entries: [SearchHistoryEntry], disabled: Set<String> = []) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(File(
            version: formatVersion, entries: entries.map(Lossy.init),
            disabledEngineIDs: disabled.isEmpty ? nil : disabled.sorted()))
    }

    static func decode(_ data: Data) throws(SearchEngineStore.LoadIssue) -> (entries: [SearchHistoryEntry], disabled: Set<String>, skipped: Int) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let probe: VersionProbe
        do { probe = try decoder.decode(VersionProbe.self, from: data) } catch {
            throw .corrupt("not a SearchKit history file")
        }
        guard probe.version >= 1, probe.version <= formatVersion else { throw .unsupportedVersion(probe.version) }
        let file: File
        do { file = try decoder.decode(File.self, from: data) } catch {
            throw .corrupt(String(describing: error))
        }
        var skipped = 0
        var entries: [SearchHistoryEntry] = []
        for row in file.entries {
            guard var e = row.value else { skipped += 1; continue }
            e.query = e.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !e.engineID.isEmpty, !e.query.isEmpty, e.query.utf8.count <= SearchTable.maxInputBytes else {
                skipped += 1; continue
            }
            entries.append(e)
        }
        let disabled = Set((file.disabledEngineIDs ?? []).filter { !$0.isEmpty })
        return (entries, disabled, skipped)
    }
}
