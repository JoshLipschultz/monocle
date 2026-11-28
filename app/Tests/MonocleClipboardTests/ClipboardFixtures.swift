import Foundation
import XCTest
import MonocleCore
import MonocleTestSupport
import ClipboardKit
@testable import MonocleClipboard

/// A pasteboard that exists only in the test and counts every read made of it.
final class FakePasteboard: ClipboardPasteboard, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 7
    private var contents: [(type: String, data: Data)] = []
    private var _changeCountReads = 0, _typeReads = 0, _dataReads = 0

    var changeCount: Int { lock.withLock { _changeCountReads += 1; return count } }
    func types() -> [String] { lock.withLock { _typeReads += 1; return contents.map(\.type) } }
    func data(forType type: String) -> Data? {
        lock.withLock { _dataReads += 1; return contents.first { $0.type == type }?.data }
    }
    func string(forType type: String) -> String? {
        lock.withLock { _dataReads += 1; return contents.first { $0.type == type }.map { String(decoding: $0.data, as: UTF8.self) } }
    }

    /// Replaces the contents, as a copy in some application does.
    func put(_ items: [(String, Data)]) {
        lock.withLock { count += 1; contents = items.map { (type: $0.0, data: $0.1) } }
    }
    func put(text: String, markers: [String] = []) {
        put([(PasteboardType.plainText, Data(text.utf8))] + markers.map { ($0, Data()) })
    }
    func put(files paths: [String]) {
        let plist = try! PropertyListSerialization.data(fromPropertyList: paths, format: .xml, options: 0)
        put([(PasteboardType.fileURL, Data(URL(fileURLWithPath: paths[0]).absoluteString.utf8)),
             (PasteboardType.legacyFilenames, plist)])
    }

    var changeCountReads: Int { lock.withLock { _changeCountReads } }
    var typeReads: Int { lock.withLock { _typeReads } }
    var dataReads: Int { lock.withLock { _dataReads } }
    var totalReads: Int { lock.withLock { _changeCountReads + _typeReads + _dataReads } }
}

/// A scheduler whose timers fire when the test says so.
final class ManualScheduler: ClipboardScheduler, @unchecked Sendable {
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

    /// Timers that are waiting and were not cancelled.
    var pending: Int { lock.withLock { entries.filter { !$0.isCancelled }.count } }

    /// One tick: every waiting timer fires once (and may schedule the next).
    func fire() {
        let due = lock.withLock { () -> [Entry] in defer { entries = [] }; return entries }
        for entry in due where !entry.isCancelled { entry.action() }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

final class AppBox: @unchecked Sendable {
    private let lock = NSLock()
    private var app: SourceApp?
    func set(_ app: SourceApp?) { lock.withLock { self.app = app } }
    var value: SourceApp? { lock.withLock { app } }
}

final class MovableClock: MonocleClock, @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

/// An action host that behaves like the app's for the two clipboard writes: the write lands on
/// the (fake) pasteboard. Everything else is recorded by the `RecordingActionHost` inside.
@MainActor
final class WritingActionHost: ActionHost {
    let recorder = RecordingActionHost()
    let pasteboard: FakePasteboard
    init(pasteboard: FakePasteboard) { self.pasteboard = pasteboard }
    var ranker: any Ranker { recorder.ranker }

    func copyToPasteboard(_ string: String) { recorder.copyToPasteboard(string); pasteboard.put(text: string) }
    func copyFile(_ url: URL) { recorder.copyFile(url); pasteboard.put(files: [url.path]) }
    func open(_ url: URL) { recorder.open(url) }
    func open(_ url: URL, withApplicationAt appURL: URL) { recorder.open(url, withApplicationAt: appURL) }
    func openURL(_ url: URL) { recorder.openURL(url) }
    func reveal(_ url: URL) { recorder.reveal(url) }
    func quickLook(_ url: URL) { recorder.quickLook(url) }
    @discardableResult func moveToTrash(_ url: URL) -> Bool { recorder.moveToTrash(url) }
    func isApplicationRunning(at url: URL) -> Bool { false }
    func applications(toOpen url: URL) -> [URL] { [] }
    func quitApplication(at url: URL) { recorder.quitApplication(at: url) }
    func hideApplication(at url: URL) { recorder.hideApplication(at: url) }
    func forceQuitApplication(at url: URL) { recorder.forceQuitApplication(at: url) }
    func showInfo(_ url: URL) { recorder.showInfo(url) }
}

/// The module registered over fakes in a temporary storage root, the way the app registers it.
@MainActor
final class Fixture {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)
    static let safari = SourceApp(bundleID: "fixture.browser", name: "Fixture Browser")
    static let notes = SourceApp(bundleID: "fixture.notes", name: "Fixture Notes")

    let storage: StorageRoot
    let settings: SettingsStore
    let clock = MovableClock(Fixture.start)
    let registrar: ModuleRegistrar
    let pasteboard = FakePasteboard()
    let scheduler = ManualScheduler()
    let pasteboardsMade = Counter()
    let schedulersMade = Counter()
    let sourceAppAsked = Counter()
    let frontmost = AppBox()
    let providerHost: RecordingProviderHost
    let actionHost = RecordingActionHost()
    let provider: ClipboardProvider
    let pipeline: QueryPipeline

    init(storage: StorageRoot = TemporaryStorage.make("monocle-clipboard"), started: Bool = true) {
        self.storage = storage
        settings = SettingsStore(storage: storage)
        registrar = ModuleRegistrar(storage: storage, settings: settings, clock: clock)
        providerHost = RecordingProviderHost(storage: storage, clock: clock)
        frontmost.set(Fixture.safari)
        let pasteboard = self.pasteboard, scheduler = self.scheduler
        let pasteboardsMade = self.pasteboardsMade, schedulersMade = self.schedulersMade
        let sourceAppAsked = self.sourceAppAsked, frontmost = self.frontmost
        provider = ClipboardModule.register(in: registrar, environment: ClipboardEnvironment(
            makePasteboard: { pasteboardsMade.bump(); return pasteboard },
            makeScheduler: { schedulersMade.bump(); return scheduler },
            sourceApp: { sourceAppAsked.bump(); return frontmost.value }))
        pipeline = registrar.makePipeline()
        if started { registrar.startAll(host: providerHost) }
    }

    func remove() {
        registrar.stopAll()
        TemporaryStorage.remove(storage)
    }

    var directory: URL { storage.moduleDirectory("Clipboard") }

    func turnOn() { ClipboardOptions.change(in: settings) { $0.enabled = true } }
    func turnOff() { ClipboardOptions.change(in: settings) { $0.enabled = false } }

    /// Some application copies text; the poller's next tick sees it.
    func copy(_ text: String, from app: SourceApp? = Fixture.safari, markers: [String] = [], after seconds: TimeInterval = 60) {
        clock.advance(seconds)
        frontmost.set(app)
        pasteboard.put(text: text, markers: markers)
        scheduler.fire()
    }

    func copy(files: [String], from app: SourceApp? = Fixture.notes, after seconds: TimeInterval = 60) {
        clock.advance(seconds)
        frontmost.set(app)
        pasteboard.put(files: files)
        scheduler.fire()
    }

    @discardableResult
    func rows(_ text: String) -> [Candidate] { pipeline.setQuery(text) }
    func titles(_ text: String) -> [String] { rows(text).map(\.item.title) }
    func row(_ title: String, in text: String = "clip ") throws -> Item {
        try XCTUnwrap(rows(text).first { $0.item.title == title }?.item, "no row titled \(title) for \(text)")
    }

    func actions(for item: Item, query: String = "clip ", host: (any ActionHost)? = nil) -> [MonocleCore.Action] {
        registrar.actions.actions(for: item, query: query, host: host ?? actionHost)
    }

    func run(_ id: ActionID, on item: Item, query: String = "clip ", host: (any ActionHost)? = nil) throws -> ActionOutcome {
        let host = host ?? actionHost
        let action = try XCTUnwrap(actions(for: item, query: query, host: host).first { $0.id == id }, "no action \(id)")
        return action.perform(ActionContext(item: item, query: query, host: host))
    }

    func pane() throws -> [SettingsField] {
        try XCTUnwrap(registrar.settingsPanes.first { $0.id == "Clipboard" }).fields()
    }
    func field(_ id: String) throws -> SettingsField { try XCTUnwrap(pane().first { $0.id == id }, "no field \(id)") }

    func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue & 0o777
    }
}
