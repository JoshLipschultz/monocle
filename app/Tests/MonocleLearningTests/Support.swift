import Foundation
import XCTest
import LearningKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleLearning

/// A clock the test moves (usage decay, "yesterday").
final class TestClock: MonocleClock, @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date = Date(timeIntervalSince1970: 1_795_000_000)) { self.date = date }
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return date }
    func advance(days: Double) { lock.lock(); date += days * 86_400; lock.unlock() }
    func advance(seconds: Double) { lock.lock(); date += seconds; lock.unlock() }
}

/// The save debounce, run when the test says so (never a real timer).
final class ManualScheduler: LearningScheduler, @unchecked Sendable {
    private let lock = NSLock()
    private var work: [@Sendable () -> Void] = []
    func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) {
        lock.lock(); self.work.append(work); lock.unlock()
    }
    var pendingCount: Int { lock.lock(); defer { lock.unlock() }; return work.count }
    func runAll() {
        lock.lock(); let run = work; work = []; lock.unlock()
        for w in run { w() }
    }
}

/// An inline answer (a calculation or a text row), pinned above ordinary matches.
@MainActor
final class AnswerProvider: Provider {
    let id: ProviderID
    let kind: MonocleCore.ItemKind
    let trigger: String
    init(id: ProviderID, kind: MonocleCore.ItemKind, trigger: String) { self.id = id; self.kind = kind; self.trigger = trigger }
    var answer: Item { Item(id: ItemID(provider: id, key: "answer"), kind: kind, title: "4", subtitle: "2+2") }
    func query(_ query: Query, into results: inout [MonocleCore.Candidate]) {
        guard query.text == trigger else { return }
        results.append(MonocleCore.Candidate(item: answer, score: 100, pin: PinLevel.answer))
    }
    func item(for id: ItemID) -> Item? { id == answer.id ? answer : nil }
}

let fixtureApps = ["Chess", "Google Chrome", "Safari", "Calculator", "Notes"]
let fixtureFiles = ["chapter one.txt", "church notes.md", "Budget.xlsx"]

/// The module registered next to fixture providers, over a temporary storage root: what the app
/// does at launch, without the app.
@MainActor
final class Rig {
    let storage: StorageRoot
    let clock: TestClock
    let scheduler = ManualScheduler()
    let settings: SettingsStore
    let registrar: ModuleRegistrar
    let ranker: LearnedRanker
    let pipeline: QueryPipeline
    let host: RecordingActionHost

    init(storage: StorageRoot, clock: TestClock = TestClock(), providers: [any Provider]? = nil, start: Bool = true) {
        self.storage = storage
        self.clock = clock
        settings = SettingsStore(storage: storage)
        registrar = ModuleRegistrar(storage: storage, settings: settings, clock: clock)
        for p in providers ?? Rig.standardProviders() { registrar.add(provider: p) }
        ranker = LearningModule.install(in: registrar, scheduler: scheduler)
        if start { registrar.startAll(host: RecordingProviderHost(storage: storage)) }
        pipeline = registrar.makePipeline()
        host = RecordingActionHost(ranker: ranker)
    }

    static func standardProviders() -> [any Provider] {
        [FixtureProvider(id: "apps", kind: .app, config: .apps, names: fixtureApps),
         FixtureProvider(id: "files", kind: .file, config: .files, names: fixtureFiles)]
    }

    var learningFile: URL { storage.moduleDirectory("Learning").appendingPathComponent("learning.json") }

    func titles(_ query: String) -> [String] { pipeline.setQuery(query).map(\.item.title) }

    func row(_ title: String, for query: String) -> MonocleCore.Candidate? {
        pipeline.setQuery(query).first { $0.item.title == title }
    }

    /// Types `query`, moves to the row titled `title` and presses Return.
    @discardableResult
    func pick(_ title: String, for query: String, file: StaticString = #filePath, line: UInt = #line) -> Item? {
        let rows = pipeline.setQuery(query)
        guard let i = rows.firstIndex(where: { $0.item.title == title }) else {
            XCTFail("no row \(title) for \(query)", file: file, line: line)
            return nil
        }
        pipeline.recordPick(item: rows[i].item, position: i, actionID: .open, queryText: query, date: clock.now())
        return rows[i].item
    }

    /// The same providers without any ranker: the text scores alone.
    func baseline(_ title: String, for query: String) -> MonocleCore.Candidate? {
        QueryPipeline(providers: registrar.providers).setQuery(query).first { $0.item.title == title }
    }

    var pane: SettingsPane { registrar.settingsPanes.first { $0.id == "Learning" }! }
    func field(_ id: String) -> SettingsField? { pane.fields().first { $0.id == id } }
    func fieldIDs() -> [String] { pane.fields().map(\.id) }
}

func id(_ provider: String, _ key: String) -> ItemID { ItemID(provider: ProviderID(provider), key: key) }
