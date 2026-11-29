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

/// An `ActionHost` that files for real, with FileManager, inside temporary folders the test
/// made, and records everything else as `RecordingActionHost` does. The Trash is a folder of its
/// own (`trashFolder`), never the user's: each item sent there is written down in `trashed`.
@MainActor
public final class TempDirActionHost: ActionHost {
    public let recording: RecordingActionHost
    public let trashFolder: URL
    /// The items sent to the Trash, in order: where each was.
    public var trashed: [URL] { trashLog.urls }
    private let trashLog = TrashLog()
    private let core: FilingCore

    final class TrashLog: @unchecked Sendable {
        private let lock = NSLock()
        private var _urls: [URL] = []
        var urls: [URL] { lock.lock(); defer { lock.unlock() }; return _urls }
        func add(_ url: URL) { lock.lock(); _urls.append(url); lock.unlock() }
    }

    /// - Parameters:
    ///   - backgroundCopyBytes, backgroundCopyEntries: copies above these run off the main thread.
    ///   - sameVolume: whether a move is a rename; temporary folders share a disk, so a test of
    ///     a move to another disk says no here.
    public init(trashFolder: URL, backgroundCopyBytes: Int64 = FilingCore.backgroundCopyBytes,
                backgroundCopyEntries: Int = FilingCore.backgroundCopyEntries,
                sameVolume: @escaping FilingCore.SameVolume = FilingCore.onSameVolume) {
        recording = RecordingActionHost()
        self.trashFolder = trashFolder
        try? FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        let log = trashLog
        core = FilingCore(backgroundCopyBytes: backgroundCopyBytes, backgroundCopyEntries: backgroundCopyEntries,
                          sameVolume: sameVolume) { url in
            log.add(url)
            let place = trashFolder.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: place)
            return place
        }
    }

    public var ranker: any Ranker {
        get { recording.ranker }
        set { recording.ranker = newValue }
    }
    public func open(_ url: URL) { recording.open(url) }
    public func open(_ url: URL, withApplicationAt appURL: URL) { recording.open(url, withApplicationAt: appURL) }
    public func openURL(_ url: URL) { recording.openURL(url) }
    public func reveal(_ url: URL) { recording.reveal(url) }
    public func copyToPasteboard(_ string: String) { recording.copyToPasteboard(string) }
    public func copyFile(_ url: URL) { recording.copyFile(url) }
    public func quickLook(_ url: URL) { recording.quickLook(url) }
    @discardableResult public func moveToTrash(_ url: URL) -> Bool { recording.moveToTrash(url) }
    public func isApplicationRunning(at url: URL) -> Bool { false }
    public func applications(toOpen url: URL) -> [URL] { [] }
    public func quitApplication(at url: URL) { recording.quitApplication(at: url) }
    public func hideApplication(at url: URL) { recording.hideApplication(at: url) }
    public func forceQuitApplication(at url: URL) { recording.forceQuitApplication(at: url) }
    public func showInfo(_ url: URL) { recording.showInfo(url) }

    public func filingState(of sources: [URL], in folder: URL) -> FilingState? { core.state(of: sources, in: folder) }
    public func moveItems(_ items: [FilingItem], to folder: URL,
                          progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult {
        core.move(items, to: folder, progress: progress)
    }
    public func copyItems(_ items: [FilingItem], to folder: URL,
                          progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult {
        core.copy(items, to: folder, progress: progress)
    }
    public func makeAlias(_ items: [FilingItem], in folder: URL) -> FilingResult { core.file(.alias, items, into: folder) }
    public func undoFiling(_ record: FilingRecord) -> FilingFailure? { core.undo(record) }
}
