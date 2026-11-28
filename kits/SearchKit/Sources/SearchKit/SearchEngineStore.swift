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
    /// overwritten, so the user's file is not silently lost.
    func preserveUnreadable(_ data: Data) throws
}

extension SearchStorage {
    public func preserveUnreadable(_ data: Data) throws {}
}

/// Stores `search-engines.json` in the directory it is given. Writes are
/// atomic. It touches nothing outside that directory.
public struct FileSearchStorage: SearchStorage {
    public static let fileName = "search-engines.json"
    public static let unreadableFileName = "search-engines.unreadable.json"

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public var fileURL: URL { directory.appendingPathComponent(Self.fileName) }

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
        try data.write(to: directory.appendingPathComponent(Self.unreadableFileName), options: .atomic)
    }
}

/// Keeps the table in memory only (previews, tests).
public final class InMemorySearchStorage: SearchStorage {
    private let data: Mutex<Data?>

    public init(_ data: Data? = nil) {
        self.data = Mutex(data)
    }

    public var current: Data? { data.withLock { $0 } }
    public func load() throws -> Data? { data.withLock { $0 } }
    public func save(_ new: Data) throws { data.withLock { $0 = new } }
}

public enum SearchStoreError: Error, Equatable, Sendable {
    case validation([SearchValidationIssue])
    case unknownEngine(String)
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
public final class SearchEngineStore: Sendable {
    /// Why the stored file was not used (the table then starts from defaults
    /// and the bytes are handed to `SearchStorage.preserveUnreadable`).
    public enum LoadIssue: Error, Equatable, Sendable {
        case unreadable(String)
        case corrupt(String)
        case unsupportedVersion(Int)
    }

    struct UserState: Equatable, Sendable {
        var overrides: [SearchEngine] = []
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
    public let loadIssue: LoadIssue?

    private let storage: any SearchStorage
    private let state: Mutex<State>
    /// Serialises edits (validate + save + commit) without holding `state`
    /// during file I/O.
    private let editing = Mutex<Void>(())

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
        do {
            if let data = try storage.load() {
                do {
                    user = try Self.decode(data)
                } catch {
                    issue = error
                    try? storage.preserveUnreadable(data)
                }
            }
        } catch {
            issue = .unreadable(String(describing: error))
        }
        self.loadIssue = issue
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

    /// True for a shipped default the user has edited.
    public func isModifiedDefault(id: String) -> Bool {
        state.withLock { s in s.user.overrides.contains { $0.id == id } } && isDefault(id: id)
    }

    /// Problems that would stop `add`/`update` accepting this engine (an id
    /// already in the table is not flagged here: `update` wants it, `add`
    /// rejects it).
    public func validate(_ engine: SearchEngine) -> [SearchValidationIssue] {
        let normalized = Self.normalized(engine)
        let current = table
        let issues = SearchValidation.validate(normalized, others: current.engines, reserved: reservedKeywords)
        return issues
    }

    // MARK: Editing

    /// Adds a new engine. Throws `.validation` if it is invalid or its id or
    /// keyword is taken. Returns the engine as stored (keyword lowercased,
    /// `%s`/`{query}` rewritten to `{searchTerms}`).
    @discardableResult
    public func add(_ engine: SearchEngine) throws -> SearchEngine {
        try edit { user, table in
            let e = Self.normalized(engine)
            var issues = SearchValidation.validate(e, others: table.engines, reserved: self.reservedKeywords)
            if table.engine(id: e.id) != nil {
                issues.insert(.init(field: .id, reason: .duplicate(of: e.id)), at: 0)
            }
            guard issues.isEmpty else { throw SearchStoreError.validation(issues) }
            if self.isDefault(id: e.id) {
                // A removed default being put back under its own id.
                user.removedDefaultIDs.removeAll { $0 == e.id }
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
            let issues = SearchValidation.validate(e, others: table.engines, reserved: self.reservedKeywords)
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
    /// `table.inactiveEngineIDs` until one of them is changed.
    public func restoreDefaults(removingCustom: Bool = false) throws {
        try edit { user, _ in
            user.overrides.removeAll { o in self.defaults.contains { $0.id == o.id } }
            user.removedDefaultIDs = []
            user.fallbackIDs = nil
            if removingCustom {
                user.custom = []
                user.overrides = []
            }
        }
    }

    /// Restores one shipped default (edited or removed) to its shipped values.
    public func restoreDefault(id: String) throws {
        try edit { user, _ in
            guard self.isDefault(id: id) else { throw SearchStoreError.unknownEngine(id) }
            user.overrides.removeAll { $0.id == id }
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

    private func edit<R>(_ body: (inout UserState, SearchTable) throws -> R) throws -> R {
        try editing.withLock { _ in
            let current = state.withLock { $0 }
            var user = current.user
            let result = try body(&user, current.table)
            if user != current.user {
                try storage.save(Self.encode(user))
                let table = Self.resolve(defaults: defaults, user: user, defaultFallbackIDs: defaultFallbackIDs)
                state.withLock { $0 = State(user: user, table: table) }
            }
            return result
        }
    }

    private static func setOverride(_ e: SearchEngine, in user: inout UserState, defaults: [SearchEngine]) {
        user.overrides.removeAll { $0.id == e.id }
        if defaults.first(where: { $0.id == e.id }) != e {
            user.overrides.append(e)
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
        return e
    }

    // MARK: Resolution

    /// Shipped defaults (minus removals, with overrides applied, in shipped
    /// order), then overrides whose default no longer ships, then user-added
    /// engines. The user's engines claim their keywords first.
    static func resolve(defaults: [SearchEngine], user: UserState, defaultFallbackIDs: [String]) -> SearchTable {
        var overrides: [String: SearchEngine] = [:]
        for o in user.overrides where overrides[o.id] == nil { overrides[o.id] = o }
        // A user-added engine that shares an id with a (newer) default acts
        // as an override of it.
        for c in user.custom where overrides[c.id] == nil && defaults.contains(where: { $0.id == c.id }) {
            overrides[c.id] = c
        }
        let removed = Set(user.removedDefaultIDs)
        var engines: [SearchEngine] = []
        var priority: Set<String> = []
        var seen: Set<String> = []
        for d in defaults where !removed.contains(d.id) && !seen.contains(d.id) {
            seen.insert(d.id)
            if let o = overrides[d.id] {
                engines.append(o)
                priority.insert(o.id)
            } else {
                engines.append(d)
            }
        }
        for o in user.overrides + user.custom where !seen.contains(o.id) && !removed.contains(o.id) && !o.id.isEmpty {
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
        var overrides: [Lossy<SearchEngine>]?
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

    static func decode(_ data: Data) throws(LoadIssue) -> UserState {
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
        func engines(_ list: [Lossy<SearchEngine>]?) -> [SearchEngine] {
            var seen: Set<String> = []
            return (list ?? []).compactMap(\.value).map(normalized).filter {
                !$0.id.isEmpty && seen.insert($0.id).inserted
            }
        }
        var user = UserState()
        user.overrides = engines(file.overrides)
        user.custom = engines(file.custom)
        user.removedDefaultIDs = (file.removedDefaultIDs ?? []).compactMap(\.value).filter { !$0.isEmpty }
        user.fallbackIDs = file.fallbackIDs.map { $0.compactMap(\.value) }
        return user
    }
}
