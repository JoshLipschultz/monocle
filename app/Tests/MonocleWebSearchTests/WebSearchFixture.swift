import XCTest
import MonocleCore
import MonocleTestSupport
import SearchKit
@testable import MonocleWebSearch

/// The module registered over an in-memory table, with made-up neighbours, a real pipeline and a
/// real action registry. Nothing is opened: actions run against `RecordingActionHost`.
@MainActor
final class WebSearchFixture {
    static let appNames = ["A Better Finder", "Amazon Music", "Google Chrome", "Web Cats", "Wikipedia Reader", "Reeder",
                           "Github Desktop", "Maps"]

    let storage: StorageRoot
    let memory: InMemorySearchStorage
    let registrar: ModuleRegistrar
    let host: RecordingProviderHost
    let actionHost = RecordingActionHost()
    let provider: WebSearchProvider
    let pipeline: QueryPipeline

    /// - Parameters:
    ///   - neighbours: registered before the module, as the applications and the calculator are.
    ///   - memory: the stored table (empty: the shipped one).
    init(neighbours: [any Provider] = [FixtureProvider(id: "apps", kind: .app, names: WebSearchFixture.appNames)],
         memory: InMemorySearchStorage = InMemorySearchStorage(), start: Bool = true) {
        storage = TemporaryStorage.make("monocle-websearch")
        self.memory = memory
        registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                    clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        for neighbour in neighbours { registrar.add(provider: neighbour) }
        provider = WebSearchModule.register(in: registrar, makeStorage: { memory })
        pipeline = registrar.makePipeline()
        host = RecordingProviderHost(storage: storage)
        if start { registrar.startAll(host: host) }
    }

    func remove() {
        registrar.stopAll()
        TemporaryStorage.remove(storage)
    }

    func rows(_ text: String) -> [Candidate] {
        pipeline.reloadKeywords()
        return pipeline.setQuery(text)
    }
    func own(_ text: String) -> [Candidate] { rows(text).filter { $0.item.id.provider == WebSearchProvider.providerID } }
    func titles(_ text: String) -> [String] { rows(text).map(\.item.title) }

    func actions(for item: Item, query: String) -> [Action] {
        registrar.actions.actions(for: item, query: query, host: actionHost)
    }
    func run(_ action: Action, on item: Item, query: String) -> ActionOutcome {
        action.perform(ActionContext(item: item, query: query, host: actionHost))
    }

    var pane: SettingsPane { registrar.settingsPanes.first { $0.id == "WebSearch" }! }
    func field(_ id: String) -> SettingsField {
        pane.fields().first { $0.id == id || ($0.id.hasPrefix("engines") && id == "engines") }!
    }
    /// The table as the settings window would hold it.
    func tableRows() -> [[String]] {
        (field("engines").get().arrayValue ?? []).map { ($0.arrayValue ?? []).map { $0.stringValue ?? "" } }
    }
    func setTable(_ rows: [[String]]) {
        field("engines").set(.array(rows.map { .array($0.map { .string($0) }) }))
    }
    /// The page's problem line, "" when it shows none (all is well).
    var status: String { pane.fields().first { $0.id == "status" }?.get().stringValue ?? "" }
}

func url(_ candidate: Candidate?) -> String? { candidate?.item.payload.url?.absoluteString }
