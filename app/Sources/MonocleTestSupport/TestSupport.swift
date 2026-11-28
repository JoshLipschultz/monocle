import Foundation
import MonocleCore

// Doubles and fixtures for the test targets of every module. This target is a
// dependency of test targets only: the executable does not link it, and it
// does not import XCTest. Side effects of actions are recorded by
// `RecordingActionHost`, which lives in MonocleCore.

/// A clock that says what it is told (usage decay, timestamps).
public struct FixedClock: MonocleClock {
    public var date: Date
    public init(date: Date) { self.date = date }
    public func now() -> Date { date }
}

/// A storage root in a fresh temporary folder. Never the real Application Support folder.
public enum TemporaryStorage {
    /// Creates `<tmp>/<label>-<uuid>/` and returns it as a storage root.
    public static func make(_ label: String = "monocle-test") -> StorageRoot {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return StorageRoot(url: url)
    }

    /// Deletes the folder. Call it in `defer` or `tearDown`.
    public static func remove(_ storage: StorageRoot) {
        try? FileManager.default.removeItem(at: storage.url)
    }
}

/// A `ProviderHost` that writes down what a provider asked of it. Pass it to
/// `provider.start(host:)` and assert on `indexChanges`, `keywordChanges` and `prewarmed`.
@MainActor
public final class RecordingProviderHost: ProviderHost {
    public let storage: StorageRoot
    public var settings: Settings
    public var clock: any MonocleClock
    public private(set) var indexChanges: [ProviderID] = []
    public private(set) var keywordChanges: [ProviderID] = []
    public private(set) var prewarmed: [ItemIcon] = []
    /// Called after each `indexDidChange`, for tests that wait on a background scan.
    public var onIndexChange: ((ProviderID) -> Void)?
    /// Called after each `keywordsDidChange`: a test that owns a pipeline reloads its keywords
    /// here, as the app does.
    public var onKeywordsChange: ((ProviderID) -> Void)?

    public init(storage: StorageRoot, settings: Settings = Settings(),
                clock: any MonocleClock = FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000))) {
        self.storage = storage
        self.settings = settings
        self.clock = clock
    }

    public func indexDidChange(_ id: ProviderID) {
        indexChanges.append(id)
        onIndexChange?(id)
    }
    public func keywordsDidChange(_ id: ProviderID) {
        keywordChanges.append(id)
        onKeywordsChange?(id)
    }
    public func prewarmIcons(_ icons: [ItemIcon]) { prewarmed.append(contentsOf: icons) }
}

/// A provider over a fixed list of made-up names, using the real engine: the
/// shape of an index-backed provider (apps, files). Ids are "provider:name".
/// Use it to put neighbours next to the provider under test in a `QueryPipeline`.
@MainActor
public final class FixtureProvider: Provider {
    public let id: ProviderID
    public let kind: ItemKind
    public private(set) var names: [String]
    public var keywords: [ProviderKeyword] = []
    /// Every query this provider was asked, in order.
    public private(set) var queries: [Query] = []
    private var engine: MatchEngine
    private var hits: [Hit] = []

    public init(id: ProviderID, kind: ItemKind, config: ScoringConfig = .apps, names: [String], priorities: [UInt16] = []) {
        self.id = id
        self.kind = kind
        self.names = names
        engine = MatchEngine(config: config, names: names, priorities: priorities)
    }

    public func makeItem(_ name: String) -> Item {
        Item(id: ItemID(provider: id, key: name), kind: kind, title: name, subtitle: "/fixture/\(name)",
             payload: .file(URL(fileURLWithPath: "/fixture/\(name)")))
    }

    public func query(_ query: Query, into results: inout [Candidate]) {
        queries.append(query)
        _ = engine.query(query.text, into: &hits)
        for h in hits {
            results.append(Candidate(item: makeItem(names[h.id]), score: h.score,
                                     tieBreak: TieBreak.value(provider: engine.priority(of: h.id) ?? 0)))
        }
    }

    public func item(for id: ItemID) -> Item? {
        guard id.provider == self.id, names.contains(id.key) else { return nil }
        return makeItem(id.key)
    }

    public func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard id.provider == self.id, let slot = names.firstIndex(of: id.key),
              let score = engine.score(query.text, slot: slot) else { return nil }
        return Candidate(item: makeItem(id.key), score: score, tieBreak: TieBreak.value(provider: engine.priority(of: slot) ?? 0))
    }
}
