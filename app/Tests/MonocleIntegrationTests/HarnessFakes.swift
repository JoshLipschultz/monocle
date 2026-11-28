import Foundation
import XCTest
import MonocleCore
import MonocleTestSupport
import ClipboardKit
import FileIndexKit
import LearningKit
import SearchKit
@testable import MonocleClipboard
@testable import MonocleFiles
@testable import MonocleLearning
@testable import MonocleWebSearch

// The fakes behind the four modules that touch the user's own things: the file index (a
// made-up home folder in the temporary directory), the clipboard (a pasteboard that exists only
// here, a timer fired by hand), the web-search table (kept in memory) and learning (a save
// debounce run by hand). They live in their own file because the kits they implement share
// short names with MonocleCore (`Candidate`, `ItemKind`, `ExclusionRules`, `SystemClock`).

// MARK: Files

/// A made-up home folder in the temporary directory. Never the user's own folders.
final class FixtureHome: @unchecked Sendable {
    /// As the temporary directory spells it (through /var, a symbolic link on macOS).
    let path: String
    /// With symbolic links resolved, which is how the index spells every path under it.
    let canonical: String

    init(_ label: String = "monocle-integration-home") {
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

    /// The small tree every harness starts with: a few documents and project folders whose
    /// names are everyday words. None of them is the name of a fixture application, a command
    /// or a settings pane, so the lists the other tests spell out stay as they are.
    static let standardFolders = ["~/Documents", "~/Projects"]
    func makeStandardTree(now: Date) {
        let day = 86_400.0
        file("Documents/Budget 2026.xlsx", modified: now - 2 * day)
        file("Documents/Budget 2025.xlsx", modified: now - 300 * day)
        file("Documents/Invoice 0042.pdf", modified: now - 5 * day)
        file("Documents/Holiday Packing.txt", modified: now - 40 * day)
        file("Documents/Recipes/Pancakes.md", modified: now - 9 * day)
        file("Documents/Recipes/Ratatouille.md", modified: now - 90 * day)
        file("Documents/École de Musique.pdf", modified: now - 12 * day)
        // A name stored the way the file system may hand it over: decomposed (e + combining acute).
        file("Documents/Re\u{0301}sume\u{0301} Draft.txt", modified: now - 3 * day)
        file("Projects/Garden Shed/plan.txt", modified: now - 20 * day)
        file("Projects/Garden Shed/timber-list.csv", modified: now - 21 * day)
        file("Projects/Kitchen/floorplan.png", modified: now - 60 * day)
        folder("Projects/Zeppelin")
    }
}

/// The files module's environment over a real `FileIndex` on a fixture home, with no event
/// stream (nothing changes under a test) and no timed snapshot write.
@MainActor
func fixtureFilesEnvironment(home: FixtureHome) -> FilesEnvironment {
    var environment = FilesEnvironment(
        home: home.path, locale: Locale(identifier: "en_US"),
        makeIndex: { configuration, directory, clock in
            var options = FileIndex.Options()
            options.snapshotSaveDelay = nil
            return FileIndex(configuration: configuration, storage: DirectorySnapshotStorage(directory: directory),
                             eventSource: nil, clock: clock, options: options)
        },
        removeSnapshot: { try? DirectorySnapshotStorage(directory: $0).remove() })
    environment.sliceBudgetNanoseconds = 5_000_000        // tests wait for the whole feed anyway
    return environment
}

/// Turns file search on in a settings store, over the given folders.
@MainActor
func enableFileSearch(in store: SettingsStore, folders: [String]) {
    store.update { settings in
        settings.indexedFolders = folders
        settings.setModuleSettings(FilesModule.moduleName, FilesOptions(enabled: true))
    }
}

// MARK: Clipboard

/// A pasteboard that exists only in the test.
final class FixturePasteboard: ClipboardPasteboard, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 7
    private var contents: [(type: String, data: Data)] = []
    private var _reads = 0

    var changeCount: Int { lock.withLock { _reads += 1; return count } }
    func types() -> [String] { lock.withLock { _reads += 1; return contents.map(\.type) } }
    func data(forType type: String) -> Data? { lock.withLock { _reads += 1; return contents.first { $0.type == type }?.data } }
    func string(forType type: String) -> String? {
        lock.withLock { _reads += 1; return contents.first { $0.type == type }.map { String(decoding: $0.data, as: UTF8.self) } }
    }
    /// How often anything was read from it.
    var reads: Int { lock.withLock { _reads } }

    func put(text: String) {
        lock.withLock { count += 1; contents = [(type: PasteboardType.plainText, data: Data(text.utf8))] }
    }
    func put(files paths: [String]) {
        let plist = (try? PropertyListSerialization.data(fromPropertyList: paths, format: .xml, options: 0)) ?? Data()
        lock.withLock {
            count += 1
            contents = [(type: PasteboardType.fileURL, data: Data(URL(fileURLWithPath: paths[0]).absoluteString.utf8)),
                        (type: PasteboardType.legacyFilenames, data: plist)]
        }
    }
}

/// A scheduler whose timers fire when the test says so.
final class FixtureClipboardScheduler: ClipboardScheduler, @unchecked Sendable {
    private final class Entry: ClipboardScheduledTask, @unchecked Sendable {
        let action: @Sendable () -> Void
        private let lock = NSLock()
        private var cancelled = false
        init(_ action: @escaping @Sendable () -> Void) { self.action = action }
        func cancel() { lock.withLock { cancelled = true } }
        var isCancelled: Bool { lock.withLock { cancelled } }
    }
    private let lock = NSLock()
    private var entries: [Entry] = []

    func schedule(after delay: TimeInterval, _ action: @escaping @Sendable () -> Void) -> any ClipboardScheduledTask {
        let entry = Entry(action)
        lock.withLock { entries.append(entry) }
        return entry
    }

    /// One tick: every waiting timer fires once (and may schedule the next).
    func fire() {
        let due = lock.withLock { () -> [Entry] in defer { entries = [] }; return entries }
        for entry in due where !entry.isCancelled { entry.action() }
    }
}

/// Counts how often a factory ran: zero while the clipboard history is off.
final class FactoryCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

/// The clipboard module's seams, all fakes.
final class FixtureClipboard: @unchecked Sendable {
    static let browser = SourceApp(bundleID: "fixture.browser", name: "Fixture Browser")
    let pasteboard = FixturePasteboard()
    let scheduler = FixtureClipboardScheduler()
    let pasteboardsMade = FactoryCounter()

    var environment: ClipboardEnvironment {
        let pasteboard = self.pasteboard, scheduler = self.scheduler, made = pasteboardsMade
        return ClipboardEnvironment(makePasteboard: { made.bump(); return pasteboard },
                                    makeScheduler: { scheduler },
                                    sourceApp: { FixtureClipboard.browser })
    }

    /// Some application copies text; the poller's next tick sees it.
    func copy(_ text: String) {
        pasteboard.put(text: text)
        scheduler.fire()
    }

    func copy(files paths: [String]) {
        pasteboard.put(files: paths)
        scheduler.fire()
    }
}

@MainActor
func enableClipboardHistory(in store: SettingsStore) {
    ClipboardOptions.change(in: store) { $0.enabled = true }
}

// MARK: Learning

/// The save debounce, run when the test says so (never a real timer).
final class FixtureLearningScheduler: LearningScheduler, @unchecked Sendable {
    private let lock = NSLock()
    private var work: [@Sendable () -> Void] = []
    func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) {
        lock.withLock { self.work.append(work) }
    }
    var pendingCount: Int { lock.withLock { work.count } }
    func runAll() {
        let run = lock.withLock { () -> [@Sendable () -> Void] in defer { work = [] }; return work }
        for w in run { w() }
    }
}

// MARK: Registration

/// The four modules over their fakes, each through the internal registration its own tests use.
@MainActor
enum FixtureRegistration {
    static func files(in registrar: ModuleRegistrar, home: FixtureHome) -> FilesProvider {
        FilesModule.install(in: registrar, environment: fixtureFilesEnvironment(home: home))
    }

    static func webSearch(in registrar: ModuleRegistrar) -> WebSearchProvider {
        WebSearchModule.register(in: registrar, makeStorage: { InMemorySearchStorage() })
    }

    static func clipboard(in registrar: ModuleRegistrar, fakes: FixtureClipboard) -> ClipboardProvider {
        ClipboardModule.register(in: registrar, environment: fakes.environment)
    }

    static func learning(in registrar: ModuleRegistrar, scheduler: FixtureLearningScheduler) -> LearnedRanker {
        LearningModule.install(in: registrar, scheduler: scheduler)
    }
}
