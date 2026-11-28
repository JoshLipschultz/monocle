import Foundation
import MonocleCore
import MonocleTestSupport
import SystemCommandsKit
@testable import MonocleSystemCommands

/// Records what it was asked to do and does nothing.
final class RecordingControl: SystemControl, @unchecked Sendable {
    struct Failure: Error {}
    private let lock = NSLock()
    private var _actions: [SystemAction] = []
    private var _error: (any Error)?

    var actions: [SystemAction] { lock.withLock { _actions } }
    func failNext(with error: any Error) { lock.withLock { _error = error } }

    func perform(_ action: SystemAction) async throws {
        let error: (any Error)? = lock.withLock {
            _actions.append(action)
            defer { _error = nil }
            return _error
        }
        if let error { throw error }
    }
}

/// Answers every requirement with one settable value.
final class FakeStateQuery: SystemStateQuery, @unchecked Sendable {
    private let lock = NSLock()
    private var _satisfied: Bool
    private var _calls = 0
    init(satisfied: Bool = true) { _satisfied = satisfied }
    var satisfied: Bool {
        get { lock.withLock { _satisfied } }
        set { lock.withLock { _satisfied = newValue } }
    }
    var calls: Int { lock.withLock { _calls } }
    func isSatisfied(_ requirement: SystemRequirement) async -> Bool {
        lock.withLock { _calls += 1; return _satisfied }
    }
}

/// A clock a test can move.
final class MovableClock: MonocleClock, @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date = Date(timeIntervalSince1970: 1_800_000_000)) { self.date = date }
    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

/// The module registered over fakes in a temporary storage root, started like the app starts it.
@MainActor
final class Fixture {
    let storage: StorageRoot
    let registrar: ModuleRegistrar
    let control = RecordingControl()
    let state: FakeStateQuery
    let clock = MovableClock()
    let host: RecordingProviderHost
    let service: SystemCommandsService
    let provider: SystemCommandsProvider
    let actionHost = RecordingActionHost()

    init(ejectable: Bool = true, storage: StorageRoot? = nil, start: Bool = true) async {
        self.storage = storage ?? TemporaryStorage.make("monocle-systemcommands")
        state = FakeStateQuery(satisfied: ejectable)
        registrar = ModuleRegistrar(storage: self.storage, settings: SettingsStore(storage: self.storage), clock: clock)
        service = SystemCommandsModule.register(in: registrar, control: control, stateQuery: state)
        provider = registrar.providers.first as! SystemCommandsProvider
        host = RecordingProviderHost(storage: self.storage, clock: clock)
        if start {
            registrar.startAll(host: host)
            await provider.availabilityTask?.value
        }
    }

    func remove() { TemporaryStorage.remove(storage) }

    func pipeline(with others: [any Provider] = [], systemFirst: Bool = true) -> QueryPipeline {
        let p = QueryPipeline(providers: systemFirst ? [provider] + others : others + [provider])
        for (kind, rank) in registrar.kindRanks { p.kindRank[kind] = rank }
        return p
    }

    func titles(_ text: String) -> [String] { pipeline().setQuery(text).map(\.item.title) }

    func item(_ id: SystemCommandID) -> Item {
        SystemCommandsProvider.makeItem(service.catalogue.command(id: id)!, provider: provider.id)
    }

    func defaultAction(_ id: SystemCommandID) -> Action? {
        registrar.actions.defaultAction(for: item(id), query: "", host: actionHost)
    }

    /// Runs the default action as the launcher does after any confirmation, and waits for the command to finish.
    func run(_ id: SystemCommandID) async -> ActionOutcome? {
        guard let action = defaultAction(id) else { return nil }
        let outcome = action.perform(ActionContext(item: item(id), query: "", host: actionHost))
        // The command runs in its own task; let it and what it scheduled settle.
        for _ in 0..<50 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 30_000_000)
        return outcome
    }
}
