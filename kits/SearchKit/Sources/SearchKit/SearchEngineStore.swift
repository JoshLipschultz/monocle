import Foundation
import Synchronization

/// Where the engine table is persisted. The real implementation writes one
/// JSON file in an injected directory; tests use a temporary directory or an
/// in-memory fake.
public protocol SearchStorage: Sendable {
    /// The stored bytes, or nil when nothing has been saved yet.
    func load() throws -> Data?
    func save(_ data: Data) throws
    /// Called with bytes that could not be understood, before they are
    /// overwritten, so the user's file is not silently lost. Must keep the
    /// bytes somewhere or throw; when it throws the store refuses edits
    /// rather than overwrite them.
    func preserveUnreadable(_ data: Data) throws
}

public enum SearchStorageError: Error, Equatable, Sendable {
    /// The storage has no way to keep bytes aside.
    case preserveNotImplemented
}

extension SearchStorage {
    /// A storage that implements only `load` and `save` cannot keep anything,
    /// and says so: the store then blocks edits instead of overwriting bytes
    /// it could not read.
    public func preserveUnreadable(_ data: Data) throws {
        throw SearchStorageError.preserveNotImplemented
    }
}

/// Stores `search-engines.json` in the directory it is given. Writes are
/// atomic. It touches nothing outside that directory.
public struct FileSearchStorage: SearchStorage {
    public static let fileName = "search-engines.json"
    public static let unreadableFileName = "search-engines.unreadable.json"

    /// The search-history file (`SearchHistoryStore`), kept beside the table.
    public static let historyFileName = "search-history.json"
    public static let historyUnreadableFileName = "search-history.unreadable.json"

    public let directory: URL
    /// The file this storage reads and writes (default `fileName`).
    public let storedFileName: String
    /// Where unusable bytes are copied (default `unreadableFileName`).
    public let unreadableStoredFileName: String

    public init(directory: URL) {
        self.init(directory: directory, fileName: Self.fileName, unreadableFileName: Self.unreadableFileName)
    }

    /// A storage for another file in the same directory, for example
    /// `historyFileName`. Names are file names, not paths.
    public init(directory: URL, fileName: String, unreadableFileName: String) {
        self.directory = directory
        self.storedFileName = fileName
        self.unreadableStoredFileName = unreadableFileName
    }

    /// The history file in `directory`.
    public static func history(directory: URL) -> FileSearchStorage {
        FileSearchStorage(directory: directory, fileName: historyFileName, unreadableFileName: historyUnreadableFileName)
    }

    public var fileURL: URL { directory.appendingPathComponent(storedFileName) }

    public func load() throws -> Data? {
        do {
            return try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    public func save(_ data: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    public func preserveUnreadable(_ data: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(unreadableStoredFileName), options: .atomic)
    }
}

/// Keeps the table in memory only (previews, tests).
public final class InMemorySearchStorage: SearchStorage {
    private let data: Mutex<Data?>

    public init(_ data: Data? = nil) {
        self.data = Mutex(data)
    }

    private let kept = Mutex<Data?>(nil)

    public var current: Data? { data.withLock { $0 } }
    /// The last bytes handed to `preserveUnreadable`, if any.
    public var preserved: Data? { kept.withLock { $0 } }
    public func load() throws -> Data? { data.withLock { $0 } }
    public func save(_ new: Data) throws { data.withLock { $0 = new } }
    public func preserveUnreadable(_ data: Data) throws { kept.withLock { $0 = data } }
}

public enum SearchStoreError: Error, Equatable, Sendable {
    case validation([SearchValidationIssue])
    case unknownEngine(String)
    /// The stored file could not be read, or could not be understood and
    /// could not be copied aside, so saving now would destroy it. Edits are
    /// refused until the app builds a new store once the file is readable,
    /// or calls `overwriteUnreadableStorage()`.
    case storageNotLoaded
}

/// The user-editable engine table: shipped defaults plus the user's changes.
///
/// Only the user's *changes* are stored (edited defaults, removed defaults,
/// added engines, fallback order), never a copy of the default table. So when
/// a new build ships a different default table, untouched defaults follow it
/// and the user's edits, removals and additions still apply.
///
/// Edits validate, persist, then commit; a failed save leaves the table as it
/// was. Reading `table` is a brief lock and a copy of an immutable snapshot:
/// take it when the table changes, not per keystroke.
///
/// Every edit first re-reads the storage (one extra `load()`; edits are rare).
/// If the bytes are not the ones this store last read or wrote (another store
/// on the same storage, or a hand edit of the file), that newer state is
/// adopted first and the edit is applied on top of it, so the other writer's
/// changes are kept. `reloadIfChanged()` does the same without an edit. This
/// is check-then-write, not a lock: two processes saving in the same instant
/// can still lose one write.
public final class SearchEngineStore: Sendable {
    /// What went wrong reading the stored file.
    ///
    /// - `unreadable`: the storage threw; nothing was read. The table starts
    ///   from defaults and edits throw `SearchStoreError.storageNotLoaded`.
    /// - `corrupt` / `unsupportedVersion`: the bytes were not usable. The
    ///   table starts from defaults and the bytes are handed to
    ///   `SearchStorage.preserveUnreadable` before anything overwrites them.
    /// - `skippedRows(n)`: the file was used, but `n` rows in it could not be
    ///   decoded and were left out; the original bytes are preserved the
    ///   same way.
    ///
    /// If `preserveUnreadable` itself fails (including a storage that does
    /// not implement it), edits are refused as for `unreadable` (see
    /// `isEditingBlocked`).
    public enum LoadIssue: Error, Equatable, Sendable {
        case unreadable(String)
        case corrupt(String)
        case unsupportedVersion(Int)
        case skippedRows(Int)
    }

    /// A user's edit of a shipped default, with the shipped values it was
    /// made against. Fields the user left alone (`engine.x == base.x`) follow
    /// later default-table updates; fields they changed keep their value.
    struct Override: Equatable, Sendable, Codable {
        var engine: SearchEngine
        var base: SearchEngine?

        var id: String { engine.id }

        init(engine: SearchEngine, base: SearchEngine?) {
            self.engine = engine
            self.base = base
        }

        private enum CodingKeys: String, CodingKey { case base }

        // Stored as the engine's own fields plus an optional "base" object.
        init(from decoder: Decoder) throws {
            engine = try SearchEngine(from: decoder)
            base = try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(SearchEngine.self, forKey: .base)
        }

        func encode(to encoder: Encoder) throws {
            try engine.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(base, forKey: .base)
        }

        /// The engine to show given today's shipped default.
        ///
        /// With no `base` (the flat v1 shape, or a user-added engine whose id
        /// a default now ships) every field is the user's, except the tile
        /// parts that format could not hold: an empty `colorHex`, `monogram`
        /// or `symbolName` takes the shipped value.
        func merged(onto current: SearchEngine) -> SearchEngine {
            guard let base else {
                var e = engine
                if e.colorHex == nil { e.colorHex = current.colorHex }
                if e.monogram == nil { e.monogram = current.monogram }
                if e.symbolName == nil { e.symbolName = current.symbolName }
                return e
            }
            var e = engine
            if engine.keyword == base.keyword { e.keyword = current.keyword }
            if engine.name == base.name { e.name = current.name }
            if engine.urlTemplate == base.urlTemplate { e.urlTemplate = current.urlTemplate }
            if engine.suggestionsTemplate == base.suggestionsTemplate { e.suggestionsTemplate = current.suggestionsTemplate }
            if engine.iconHint == base.iconHint { e.iconHint = current.iconHint }
            if engine.colorHex == base.colorHex { e.colorHex = current.colorHex }
            if engine.monogram == base.monogram { e.monogram = current.monogram }
            if engine.symbolName == base.symbolName { e.symbolName = current.symbolName }
            if engine.suggestionsEnabled == base.suggestionsEnabled { e.suggestionsEnabled = current.suggestionsEnabled }
            if engine.historyEnabled == base.historyEnabled { e.historyEnabled = current.historyEnabled }
            return e
        }
    }

    struct UserState: Equatable, Sendable {
        var overrides: [Override] = []
        var removedDefaultIDs: [String] = []
        var custom: [SearchEngine] = []
        var fallbackIDs: [String]? = nil
    }

    private struct State: Sendable {
        var user: UserState
        var table: SearchTable
    }

    public let defaults: [SearchEngine]
    public let defaultFallbackIDs: [String]
    public let reservedKeywords: Set<String>
    /// The problem met the last time the stored bytes were read: at init, or
    /// later when an edit or `reloadIfChanged()` found the storage changed.
    public var loadIssue: LoadIssue? { issue.withLock { $0 } }

    private let issue: Mutex<LoadIssue?>
    /// The bytes last read from or written to the storage (nil: nothing
    /// stored). Only touched while holding `editing`.
    private let seen: Mutex<Data?>
    private let storage: any SearchStorage
    private let state: Mutex<State>
    /// Serialises edits (validate + save + commit) without holding `state`
    /// during file I/O.
    private let editing = Mutex<Void>(())
    /// True while saving would destroy bytes that were never read or kept.
    private let blocked: Mutex<Bool>

    public init(
        storage: any SearchStorage,
        defaults: [SearchEngine] = DefaultEngines.all,
        defaultFallbackIDs: [String] = DefaultEngines.defaultFallbackIDs,
        reservedKeywords: Set<String> = SearchValidation.defaultReservedKeywords
    ) {
        self.storage = storage
        self.defaults = defaults
        self.defaultFallbackIDs = defaultFallbackIDs
        self.reservedKeywords = reservedKeywords

        var user = UserState()
        var issue: LoadIssue?
        var blocked = false
        var seen: Data?
        do {
            if let data = try storage.load() {
                seen = data
                do {
                    let decoded = try Self.decode(data)
                    user = decoded.user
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
        self.issue = Mutex(issue)
        self.seen = Mutex(seen)
        self.blocked = Mutex(blocked)
        self.state = Mutex(State(
            user: user,
            table: Self.resolve(defaults: defaults, user: user, defaultFallbackIDs: defaultFallbackIDs)))
    }

    // MARK: Reading

    /// The current table, precompiled for `results(for:)`.
    public var table: SearchTable { state.withLock { $0.table } }

    /// Convenience for one-off use; the keystroke path should hold a `table`.
    public func results(for input: String) -> [SearchResult] { table.results(for: input) }

    public func isDefault(id: String) -> Bool { defaults.contains { $0.id == id } }

    /// True for a shipped default whose current values differ from the
    /// shipped ones.
    public func isModifiedDefault(id: String) -> Bool {
        guard let shipped = defaults.first(where: { $0.id == id }), let now = table.engine(id: id) else {
            return false
        }
        return now != shipped
    }

    /// True when edits throw `SearchStoreError.storageNotLoaded` (see
    /// `LoadIssue`).
    public var isEditingBlocked: Bool { blocked.withLock { $0 } }

    /// Accepts the loss of a stored file that could not be read or kept:
    /// writes the current table over it and allows edits again. Only call
    /// this on the user's say-so.
    public func overwriteUnreadableStorage() throws {
        try editing.withLock { _ in
            let user = state.withLock { $0.user }
            let data = try Self.encode(user)
            try storage.save(data)
            seen.withLock { $0 = data }
            blocked.withLock { $0 = false }
        }
    }

    /// Re-reads the storage and, if it no longer holds the bytes this store
    /// last read or wrote, adopts what is there (see the type's notes).
    /// Returns true when the table changed. Call it when the app has reason
    /// to think the file was edited (for example when Settings opens); every
    /// edit does it anyway.
    @discardableResult
    public func reloadIfChanged() throws -> Bool {
        try editing.withLock { _ in
            if blocked.withLock({ $0 }) { throw SearchStoreError.storageNotLoaded }
            return try adoptForeignChanges()
        }
    }

    /// Must be called holding `editing`. Throws, changing nothing, when the
    /// storage cannot be read, or holds bytes that are not usable and cannot
    /// be kept aside: in both cases saving now would destroy them.
    private func adoptForeignChanges() throws -> Bool {
        let onDisk = try storage.load()
        if onDisk == seen.withLock({ $0 }) { return false }
        guard let onDisk else {
            // The file was removed. Nothing to lose: keep the table in memory;
            // the next save writes it again.
            seen.withLock { $0 = nil }
            return false
        }
        var adopted: UserState?
        var problem: LoadIssue?
        do {
            let decoded = try Self.decode(onDisk)
            adopted = decoded.user
            if decoded.skipped > 0 { problem = .skippedRows(decoded.skipped) }
        } catch {
            problem = error
        }
        if problem != nil {
            // As at init: unusable bytes are kept aside before anything can
            // overwrite them. Corrupt or newer-version bytes are not adopted;
            // the table in memory stays and the next save replaces them.
            do { try storage.preserveUnreadable(onDisk) } catch { throw SearchStoreError.storageNotLoaded }
        }
        issue.withLock { $0 = problem }
        seen.withLock { $0 = onDisk }
        guard let adopted, adopted != state.withLock({ $0.user }) else { return false }
        let table = Self.resolve(defaults: defaults, user: adopted, defaultFallbackIDs: defaultFallbackIDs)
        state.withLock { $0 = State(user: adopted, table: table) }
        return true
    }

    /// Problems that would stop `add`/`update` accepting this engine (an id
    /// already in the table is not flagged here: `update` wants it, `add`
    /// rejects it).
    public func validate(_ engine: SearchEngine) -> [SearchValidationIssue] {
        SearchValidation.validate(Self.normalized(engine), others: Self.rivals(in: table), reserved: reservedKeywords)
    }

    /// The engines a keyword can clash with: those that actually own their
    /// keyword. A shadowed engine (a restored or newly shipped default whose
    /// keyword the user's engine already holds) must not block edits to the
    /// engine shadowing it.
    private static func rivals(in table: SearchTable) -> [SearchEngine] {
        table.engines.filter { !table.inactiveEngineIDs.contains($0.id) }
    }

    // MARK: Editing

    /// Adds a new engine. Throws `.validation` if it is invalid or its id or
    /// keyword is taken. Returns the engine as stored (keyword lowercased,
    /// `%s`/`{query}` rewritten to `{searchTerms}`).
    @discardableResult
    public func add(_ engine: SearchEngine) throws -> SearchEngine {
        try edit { user, table in
            let e = Self.normalized(engine)
            var issues = SearchValidation.validate(e, others: Self.rivals(in: table), reserved: self.reservedKeywords)
            if table.engine(id: e.id) != nil {
                issues.insert(.init(field: .id, reason: .duplicate(of: e.id)), at: 0)
            }
            guard issues.isEmpty else { throw SearchStoreError.validation(issues) }
            // The id may be on the removed list: a removed default being put
            // back under its own id, or a stale removal of a default that no
            // longer ships. Either way it is wanted again.
            user.removedDefaultIDs.removeAll { $0 == e.id }
            if self.isDefault(id: e.id) {
                Self.setOverride(e, in: &user, defaults: self.defaults)
            } else {
                user.custom.append(e)
            }
            return e
        }
    }

    /// Replaces the engine with the same id. Editing a shipped default records
    /// an override; setting it back to the shipped values removes the override.
    @discardableResult
    public func update(_ engine: SearchEngine) throws -> SearchEngine {
        try edit { user, table in
            let e = Self.normalized(engine)
            guard table.engine(id: e.id) != nil else { throw SearchStoreError.unknownEngine(e.id) }
            let issues = SearchValidation.validate(e, others: Self.rivals(in: table), reserved: self.reservedKeywords)
            guard issues.isEmpty else { throw SearchStoreError.validation(issues) }
            if let i = user.custom.firstIndex(where: { $0.id == e.id }) {
                user.custom[i] = e
            } else {
                Self.setOverride(e, in: &user, defaults: self.defaults)
            }
            return e
        }
    }

    /// Removes an engine. A shipped default is remembered as removed, so it
    /// stays gone across default-table updates until restored.
    public func remove(id: String) throws {
        try edit { user, table in
            guard table.engine(id: id) != nil else { throw SearchStoreError.unknownEngine(id) }
            user.custom.removeAll { $0.id == id }
            user.overrides.removeAll { $0.id == id }
            if self.isDefault(id: id), !user.removedDefaultIDs.contains(id) {
                user.removedDefaultIDs.append(id)
            }
            user.fallbackIDs?.removeAll { $0 == id }
        }
    }

    /// Puts every shipped default back to its shipped values and restores the
    /// default fallback list. User-added engines are kept unless
    /// `removingCustom` is true; a kept engine holds on to its keyword, so a
    /// restored default with the same keyword shows up in
    /// `table.inactiveEngineIDs` until one of them is changed. A user-added
    /// engine that has the *id* of a shipped default stands in for that
    /// default, so it is dropped like any other edit of one.
    public func restoreDefaults(removingCustom: Bool = false) throws {
        try edit { user, _ in
            user.overrides.removeAll { o in self.defaults.contains { $0.id == o.id } }
            user.custom.removeAll { c in self.defaults.contains { $0.id == c.id } }
            user.removedDefaultIDs = []
            user.fallbackIDs = nil
            if removingCustom {
                user.custom = []
                user.overrides = []
            }
        }
    }

    /// Restores one shipped default (edited, removed, or replaced by a
    /// user-added engine with the same id) to its shipped values.
    public func restoreDefault(id: String) throws {
        try edit { user, _ in
            guard self.isDefault(id: id) else { throw SearchStoreError.unknownEngine(id) }
            user.overrides.removeAll { $0.id == id }
            user.custom.removeAll { $0.id == id }
            user.removedDefaultIDs.removeAll { $0 == id }
        }
    }

    /// Sets the "Search X for …" list, in order. Every id must exist.
    public func setFallbackIDs(_ ids: [String]) throws {
        try edit { user, table in
            var unique: [String] = []
            for id in ids {
                guard table.engine(id: id) != nil else { throw SearchStoreError.unknownEngine(id) }
                if !unique.contains(id) { unique.append(id) }
            }
            user.fallbackIDs = unique
        }
    }

    /// Validation is the caller's job; see `update` and the settings setters.
    func edit<R>(_ body: (inout UserState, SearchTable) throws -> R) throws -> R {
        try editing.withLock { _ in
            if blocked.withLock({ $0 }) { throw SearchStoreError.storageNotLoaded }
            // Changes written by someone else since the last read or save
            // come first; the edit is then validated and applied on top.
            _ = try adoptForeignChanges()
            let current = state.withLock { $0 }
            var user = current.user
            let result = try body(&user, current.table)
            if user != current.user {
                let data = try Self.encode(user)
                try storage.save(data)
                seen.withLock { $0 = data }
                let table = Self.resolve(defaults: defaults, user: user, defaultFallbackIDs: defaultFallbackIDs)
                state.withLock { $0 = State(user: user, table: table) }
            }
            return result
        }
    }

    static func setOverride(_ e: SearchEngine, in user: inout UserState, defaults: [SearchEngine]) {
        user.overrides.removeAll { $0.id == e.id }
        let shipped = defaults.first(where: { $0.id == e.id })
        if shipped != e {
            user.overrides.append(Override(engine: e, base: shipped))
        }
    }

    static func normalized(_ engine: SearchEngine) -> SearchEngine {
        var e = engine
        e.keyword = SearchValidation.normalizedKeyword(e.keyword)
        e.name = e.name.trimmingCharacters(in: .whitespacesAndNewlines)
        e.urlTemplate = SearchTemplate.canonicalize(e.urlTemplate)
        if let s = e.suggestionsTemplate {
            let c = SearchTemplate.canonicalize(s)
            e.suggestionsTemplate = c.isEmpty ? nil : c
        }
        if let hint = e.iconHint?.trimmingCharacters(in: .whitespacesAndNewlines) {
            e.iconHint = hint.isEmpty ? nil : hint
        }
        // Presentation: an unusable value becomes nil (derived), never an error.
        e.colorHex = e.colorHex.flatMap { EngineTileColor(hex: $0)?.hex }
        e.monogram = e.monogram.flatMap(EnginePresentation.normalizedMonogram)
        if let symbol = e.symbolName?.trimmingCharacters(in: .whitespacesAndNewlines) {
            e.symbolName = symbol.isEmpty ? nil : symbol
        }
        return e
    }

    // MARK: Resolution

    /// Shipped defaults (minus removals, with overrides merged field by
    /// field, in shipped order), then overrides whose default no longer ships
    /// (kept whole), then user-added engines. The user's engines claim their
    /// keywords first.
    static func resolve(defaults: [SearchEngine], user: UserState, defaultFallbackIDs: [String]) -> SearchTable {
        var overrides: [String: Override] = [:]
        for o in user.overrides where overrides[o.id] == nil { overrides[o.id] = o }
        // A user-added engine that shares an id with a (newer) default acts
        // as an override of it.
        for c in user.custom where overrides[c.id] == nil && defaults.contains(where: { $0.id == c.id }) {
            overrides[c.id] = Override(engine: c, base: nil)
        }
        let removed = Set(user.removedDefaultIDs)
        var engines: [SearchEngine] = []
        var priority: Set<String> = []
        var seen: Set<String> = []
        for d in defaults where !removed.contains(d.id) && !seen.contains(d.id) {
            seen.insert(d.id)
            if let o = overrides[d.id] {
                let merged = o.merged(onto: d)
                engines.append(merged)
                // A keyword the user chose beats one a default acquires later.
                if merged.keyword != d.keyword || o.base == nil { priority.insert(o.id) }
            } else {
                engines.append(d)
            }
        }
        for o in user.overrides.map(\.engine) + user.custom where !seen.contains(o.id) && !removed.contains(o.id) && !o.id.isEmpty {
            seen.insert(o.id)
            engines.append(o)
            priority.insert(o.id)
        }
        return SearchTable(
            engines: engines,
            fallbackIDs: user.fallbackIDs ?? defaultFallbackIDs,
            keywordPriority: priority)
    }

    // MARK: Coding

    static let formatVersion = 1

    private struct File: Codable {
        var version: Int
        var defaultsVersion: Int?
        var overrides: [Lossy<Override>]?
        var removedDefaultIDs: [Lossy<String>]?
        var custom: [Lossy<SearchEngine>]?
        var fallbackIDs: [Lossy<String>]?
    }

    /// Decodes an array element, or nil if that one element is malformed, so
    /// one bad row does not discard the rest of the user's table.
    private struct Lossy<T: Codable>: Codable {
        var value: T?
        init(_ value: T) { self.value = value }
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
        func encode(to encoder: Encoder) throws { try value?.encode(to: encoder) }
    }

    private struct VersionProbe: Decodable { var version: Int }

    static func encode(_ user: UserState) throws -> Data {
        let file = File(
            version: formatVersion,
            defaultsVersion: DefaultEngines.version,
            overrides: user.overrides.map(Lossy.init),
            removedDefaultIDs: user.removedDefaultIDs.map(Lossy.init),
            custom: user.custom.map(Lossy.init),
            fallbackIDs: user.fallbackIDs?.map(Lossy.init))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(file)
    }

    /// `skipped` counts rows that could not be decoded or were unusable
    /// (empty or repeated id) and were left out.
    static func decode(_ data: Data) throws(LoadIssue) -> (user: UserState, skipped: Int) {
        let decoder = JSONDecoder()
        let probe: VersionProbe
        do { probe = try decoder.decode(VersionProbe.self, from: data) } catch {
            throw .corrupt("not a SearchKit engine file")
        }
        guard probe.version >= 1, probe.version <= formatVersion else {
            throw .unsupportedVersion(probe.version)
        }
        let file: File
        do { file = try decoder.decode(File.self, from: data) } catch {
            throw .corrupt(String(describing: error))
        }
        var skipped = 0
        func kept<T>(_ list: [Lossy<T>]?) -> [T] {
            let values = (list ?? []).compactMap(\.value)
            skipped += (list?.count ?? 0) - values.count
            return values
        }
        var user = UserState()
        var seen: Set<String> = []
        for o in kept(file.overrides) {
            let e = normalized(o.engine)
            guard !e.id.isEmpty, seen.insert(e.id).inserted else { skipped += 1; continue }
            user.overrides.append(Override(engine: e, base: o.base.map(normalized)))
        }
        seen = []
        for c in kept(file.custom) {
            let e = normalized(c)
            guard !e.id.isEmpty, seen.insert(e.id).inserted else { skipped += 1; continue }
            user.custom.append(e)
        }
        user.removedDefaultIDs = kept(file.removedDefaultIDs).filter { !$0.isEmpty }
        if file.fallbackIDs != nil { user.fallbackIDs = kept(file.fallbackIDs) }
        return (user, skipped)
    }
}
