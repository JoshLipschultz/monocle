import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
import CalcKit
import CurrencyKit
import HandoffKit
import RunningAppsKit
import SettingsPanesKit
import SystemCommandsKit
@testable import MonocleAI
@testable import MonocleActions
@testable import MonocleApps
@testable import MonocleCalc
@testable import MonocleClipboard
@testable import MonocleCurrency
@testable import MonocleEmoji
@testable import MonocleFiles
@testable import MonocleLearning
@testable import MonocleRunningApps
@testable import MonocleSettingsPanes
@testable import MonocleSettingsUI
@testable import MonocleSystemCommands
@testable import MonocleUI
@testable import MonocleWebSearch
import MonocleSelection
import SelectionKit
@testable import MonocleProjects
@testable import MonocleShortcuts

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let shippedThemes = packageRoot.appendingPathComponent("Themes")
let snapshotDirectory = packageRoot.appendingPathComponent("build/snapshots")

/// Made-up application names (no test shows what is installed on this Mac). Enough of them
/// that a one-letter query fills the engine's top 50, as the real application list does.
let fixtureAppNames: [String] = {
    let named = ["Safari", "Slack", "Sample Editor", "Salt Shaker", "Sandbox Tools", "Saturn Viewer", "Savings Planner",
                 "Scan Station", "Search Assistant", "Sesame", "Shared Canvas", "Signal Path", "Sketch Pad", "Solar",
                 "Sonata", "Spectra", "Stanza", "Studio Atlas", "Swallowtail", "WhatsApp", "Bluebird", "Calendar",
                 "Chess", "Clockwork", "Lockbox", "Mail", "Maps", "Music", "Notes", "Photos", "Quill", "Quartz Viewer",
                 "Terminal", "TextEdit", "Xylophone"]
    let first = ["Amber", "Birch", "Cedar", "Dune", "Ember", "Fjord", "Grove", "Harbor", "Iris", "Juniper", "Kite",
                 "Lumen", "Meadow", "Nimbus", "Orchard", "Prairie", "Quarry", "Ridge"]
    let second = ["Atlas", "Board", "Canvas", "Desk", "Editor", "Folio", "Grid", "Hub", "Index", "Journal"]
    var out = named
    for a in first { for b in second { out.append("\(a) \(b)") } }   // 180 more: about the size of a real app list
    return out
}()

/// The only currency transport tests use: one scripted answer, never the network.
final class FakeRateTransport: RateTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests = 0
    let json: String
    init(json: String) { self.json = json }
    var requests: Int { lock.withLock { _requests } }
    func fetch(_ url: URL) async throws -> Data {
        lock.withLock { _requests += 1 }
        return Data(json.utf8)
    }
}

/// A running-app list that exists only in the test.
final class FakeRunningAppsSource: RunningAppsSource, @unchecked Sendable {
    let apps: [RunningApp]
    init(_ apps: [RunningApp]) { self.apps = apps }
    func runningApps() -> [RunningApp] { apps }
    func observe(_ handler: @escaping @Sendable (RunningAppEvent) -> Void) -> any RunningAppsObservation { Token() }
    struct Token: RunningAppsObservation { func cancel() {} }
}

/// Writes down what it was asked to do. Nothing is activated, hidden or quit.
final class RecordingAppControl: AppControl, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var calls: [String] { lock.withLock { _calls } }
    private func record(_ op: String, _ app: RunningApp) -> AppControlResult {
        lock.withLock { _calls.append("\(op) \(app.name)") }
        return .sent
    }
    func activate(_ app: RunningApp) -> AppControlResult { record("activate", app) }
    func hide(_ app: RunningApp) -> AppControlResult { record("hide", app) }
    func unhide(_ app: RunningApp) -> AppControlResult { record("unhide", app) }
    func terminate(_ app: RunningApp) -> AppControlResult { record("terminate", app) }
    func forceTerminate(_ app: RunningApp) -> AppControlResult { record("forceTerminate", app) }
}

/// Records the system actions it was asked for and does nothing.
final class RecordingSystemControl: SystemControl, @unchecked Sendable {
    private let lock = NSLock()
    private var _actions: [SystemAction] = []
    var actions: [SystemAction] { lock.withLock { _actions } }
    func perform(_ action: SystemAction) async throws { lock.withLock { _actions.append(action) } }
}

/// Every requirement is met (there is a disk to eject). Counts how often it was asked.
final class SatisfiedStateQuery: SystemStateQuery, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    var calls: Int { lock.withLock { _calls } }
    func isSatisfied(_ requirement: SystemRequirement) async -> Bool {
        lock.withLock { _calls += 1 }
        return true
    }
}

/// A clock the test moves by hand, shared by the registrar, the provider host and every
/// provider that keeps one, so "a while later" can be said without waiting.
final class SteppedClock: MonocleClock, @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    func now() -> Date { lock.withLock { date } }
    func advance(by seconds: TimeInterval) { lock.withLock { date += seconds } }
}

/// Counts the full re-reads of the running-app list the provider asked for, and runs them.
@MainActor
final class ResyncLog {
    private(set) var count = 0
    func run(_ work: @escaping @Sendable () -> Void) {
        count += 1
        work()
    }
}

/// The modules of the app, registered together in the order of `Sources/Monocle/Modules.swift`,
/// each over fakes: made-up applications, a made-up running-app list, a recording system
/// control, a scripted exchange-rate answer, a fixed "which assistants are installed" answer,
/// and a temporary storage root. Nothing here reads the real machine or has a side effect.
///
/// The public `register(in:)` of a module is used only where it constructs nothing live
/// (Emoji); the others go through the internal registration their own tests use.
///
/// File search and the clipboard history are **on** here, as for a user who has switched
/// everything on: the file index crawls a made-up home folder in the temporary directory
/// (`FixtureHome`), and the clipboard is a pasteboard that exists only in the test. Pass
/// `fileSearch: false` / `clipboardHistory: false` for the state of a fresh installation, in
/// which neither module may read anything.
@MainActor
final class AppHarness {
    static let now = Date(timeIntervalSince1970: TimeInterval(RateDate("2026-11-28")!.daysSinceEpoch) * 86_400 + 36_000)
    /// Hand-written, in the documented "latest rates" shape; not a captured response. 1 USD = 0.5 EUR.
    static let ratesJSON = #"{"amount":1.0,"base":"EUR","date":"2026-11-27","rates":{"USD":2.0,"GBP":0.8,"JPY":160.0,"CHF":0.9}}"#
    static let claudeApp = URL(fileURLWithPath: "/Fixtures/Applications/Claude.app", isDirectory: true)
    static let geminiApp = URL(fileURLWithPath: "/Fixtures/Applications/Gemini.app", isDirectory: true)

    /// The registration order this harness uses: the names in `allModules`, in order.
    static let moduleOrder = ["InstantSend", "Apps", "RunningApps", "Files", "Calc", "Currency", "WebSearch", "Clipboard", "Emoji",
                              "SystemCommands", "SettingsPanes", "Projects", "Shortcuts", "Actions", "AI", "InstantSendTargets", "Learning",
                              "SettingsUI"]

    let storage: StorageRoot
    let settings: SettingsStore
    let registrar: ModuleRegistrar
    let providerHost: RecordingProviderHost
    let actionHost = RecordingActionHost()
    let pipeline: QueryPipeline
    let apps: AppsProvider
    let systemControl = RecordingSystemControl()
    let appControl = RecordingAppControl()
    let transport = FakeRateTransport(json: AppHarness.ratesJSON)
    let clock = SteppedClock(AppHarness.now)
    let stateQuery = SatisfiedStateQuery()
    let resyncs = ResyncLog()
    private(set) var runningApps: RunningAppsProvider?
    private(set) var system: SystemCommandsProvider?
    private(set) var currency: CurrencyRatesService?
    /// The made-up home folder the file index crawls, and the provider over it.
    let home = FixtureHome()
    private(set) var files: FilesProvider?
    private(set) var webSearch: WebSearchProvider?
    /// The fake pasteboard and its hand-fired timer.
    let clipboardFakes = FixtureClipboard()
    private(set) var clipboard: ClipboardProvider?
    let learningScheduler = FixtureLearningScheduler()
    private(set) var learning: LearnedRanker?
    /// What the fake clipboard holds at the start, newest last.
    static let clipboardCopies = ["Meeting moved to Thursday at 10", "https://example.org/tickets/4711", "0xDEADBEEF"]
    private(set) var registered: [String] = []
    /// Instant Send over fakes (see InstantSendFixture.swift); no subject until a test makes one.
    private(set) var instantSend: InstantSend?
    /// Projects over the file index alone (no project folders are looked into).
    private(set) var projects: ProjectsProvider?
    /// Shortcuts over a fake library (empty until a test installs some) and a recording runner.
    private(set) var shortcuts: ShortcutsProvider?
    let shortcutsRunner = RecordingShortcutsRunner()

    static let runningApps: [RunningApp] = [
        RunningApp(pid: 101, bundleID: "fixture.safari", name: "Safari",
                   bundleURL: URL(fileURLWithPath: "/Fixtures/Applications/Safari.app"), isActive: true,
                   launchDate: Date(timeIntervalSince1970: 1_800_000_000)),
        RunningApp(pid: 102, bundleID: "fixture.slack", name: "Slack",
                   bundleURL: URL(fileURLWithPath: "/Fixtures/Applications/Slack.app"),
                   launchDate: Date(timeIntervalSince1970: 1_800_000_100)),
        RunningApp(pid: 103, bundleID: "fixture.notes", name: "Notes",
                   bundleURL: URL(fileURLWithPath: "/Fixtures/Applications/Notes.app"), isHidden: true,
                   launchDate: Date(timeIntervalSince1970: 1_800_000_200)),
    ]

    /// - Parameter only: when set, just these modules are registered (for the apps-only baseline).
    /// - Parameter fileSearch: file search is switched on, over `FixtureHome`'s standard tree
    ///   (or over what `makeTree` creates under the home folder; it returns the folders to index).
    /// - Parameter clipboardHistory: the clipboard history is switched on and holds `clipboardCopies`.
    init(only: Set<String>? = nil, appNames: [String] = fixtureAppNames, fileSearch: Bool = true,
         clipboardHistory: Bool = true, makeTree: ((FixtureHome) -> [String])? = nil) async {
        storage = TemporaryStorage.make("monocle-integration")
        settings = SettingsStore(storage: storage)
        if fileSearch, only?.contains("Files") ?? true {
            let folders: [String]
            if let makeTree { folders = makeTree(home) } else {
                home.makeStandardTree(now: AppHarness.now)
                folders = FixtureHome.standardFolders
            }
            enableFileSearch(in: settings, folders: folders)
        }
        if clipboardHistory, only?.contains("Clipboard") ?? true { enableClipboardHistory(in: settings) }
        registrar = ModuleRegistrar(storage: storage, settings: settings, clock: clock)
        providerHost = RecordingProviderHost(storage: storage, clock: clock)

        // Applications: the real provider and its actions, over made-up records (no folder is listed).
        apps = AppsProvider(folders: [], allowList: [], watchFolders: false)

        for name in AppHarness.moduleOrder where only?.contains(name) ?? true {
            switch name {
            case "InstantSend": instantSend = InstantSendFixture.register(in: registrar)
            case "InstantSendTargets": InstantSendTargetsModule.register(in: registrar)
            case "Apps":
                registrar.add(provider: apps)
                registrar.add(actions: AppActions(), for: [.app])
            case "RunningApps":
                let source = FakeRunningAppsSource(AppHarness.runningApps), control = appControl, resyncs = self.resyncs
                runningApps = RunningAppsModule.register(
                    in: registrar, launcherBundleID: "app.monocle.personal",
                    scheduleResync: { work in resyncs.run(work) },
                    makeModel: { RunningAppsModel(source: source, control: control, configuration: $0) })
            case "Files": files = FixtureRegistration.files(in: registrar, home: home)
            case "Calc":
                CalcModule.register(in: registrar, format: NumberFormat(locale: Locale(identifier: "en_US")),
                                    locale: Locale(identifier: "en_US"))
            case "Currency":
                currency = CurrencyModule.install(in: registrar, transport: transport, timerInterval: nil,
                                                  locale: Locale(identifier: "en_US"))
            case "WebSearch": webSearch = FixtureRegistration.webSearch(in: registrar)
            case "Clipboard": clipboard = FixtureRegistration.clipboard(in: registrar, fakes: clipboardFakes)
            case "Emoji": EmojiModule.register(in: registrar)
            case "SystemCommands":
                SystemCommandsModule.register(in: registrar, control: systemControl, stateQuery: stateQuery)
                system = registrar.providers.last as? SystemCommandsProvider
            case "SettingsPanes": SettingsPanesModule.register(in: registrar, scanner: nil)
            case "Projects": projects = FixtureRegistration.projects(in: registrar, home: home)
            case "Shortcuts": shortcuts = FixtureRegistration.shortcuts(in: registrar, runner: shortcutsRunner)
            case "Actions":
                // The made-up home folder, as the file index spells it; Terminal "exists".
                ActionsModule.register(in: registrar, home: home.canonical, exists: { $0 == ActionsModule.Options.defaultTerminal })
            case "AI":
                AIModule.register(in: registrar, resolver: FixedAppResolver([
                    HandoffApp.claude.bundleIdentifier: AppHarness.claudeApp,
                    HandoffApp.gemini.bundleIdentifier: AppHarness.geminiApp,
                ]))
            case "Learning": learning = FixtureRegistration.learning(in: registrar, scheduler: learningScheduler)
            case "SettingsUI":
                // The settings window registers only its presenter, which builds a window when asked.
                // The tests draw its tabs from the registrar's panes instead (see SnapshotTests).
                break
            default: preconditionFailure("unknown module \(name)")
            }
            registered.append(name)
        }

        pipeline = registrar.makePipeline()
        // As in the app: actions reach the ranker in use through the host (Forget Learned Pick).
        actionHost.ranker = pipeline.ranker
        // As in the app: a keyword change re-reads the keyword table (file search declares "~/"
        // and "/" only once it is on; the web-search table can be edited).
        providerHost.onIndexChange = { [weak pipeline] _ in pipeline?.reloadKeywords() }
        providerHost.onKeywordsChange = { [weak pipeline] _ in pipeline?.reloadKeywords() }
        registrar.startAll(host: providerHost)
        // The apps provider's start asks for a background listing (of no folders); `stop` discards
        // its answer, and the made-up records are applied here instead.
        apps.stop()
        apps.apply(appNames.map { AppRecord(path: "/Fixtures/Applications/\($0).app", name: $0) })
        // Let what the modules scheduled at start settle: the rates load and fetch, the availability check.
        _ = await currency?.lastScheduledRefresh?.value
        await system?.availabilityTask?.value
        // The file index crawls the made-up home folder on its own queue and hands the rows over.
        await files?.settle()
        await projects?.scanTask?.value
        await shortcuts?.refreshTask?.value
        // What was on the clipboard before the history was switched on is never recorded; these
        // are copies made afterwards. (The shared clock is not moved: other tests count on a
        // harness that has only just started.)
        if clipboard != nil, ClipboardOptions.read(settings.settings).enabled {
            for text in AppHarness.clipboardCopies { clipboardFakes.copy(text) }
        }
        pipeline.reloadKeywords()
    }

    func remove() {
        registrar.stopAll()
        TemporaryStorage.remove(storage)
        home.remove()
    }

    /// Waits until the file index has applied everything it has found.
    func settleFiles() async { await files?.settle() }

    @discardableResult
    func rows(_ text: String) -> [Candidate] { pipeline.setQuery(text) }
    func titles(_ text: String) -> [String] { rows(text).map(\.item.title) }
    func kinds(_ text: String) -> [ItemKind] { rows(text).map(\.item.kind) }
    func top(_ text: String) -> Item? { rows(text).first?.item }

    func actions(for item: Item, query: String = "") -> [MonocleCore.Action] {
        registrar.actions.actions(for: item, query: query, host: actionHost)
    }
}
