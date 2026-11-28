import Foundation

/// The entry point every feature module exposes. The app's composition root
/// lists every module once and calls `register`; a stub's `register` does
/// nothing, and filling the module in later needs no change outside its folder.
///
/// Registration happens once at launch, in the order of the list, before any
/// provider is started. Do not look up another module's service inside
/// `register` (it may not be registered yet): keep the registrar and look the
/// service up when it is first needed.
public protocol MonocleModule {
    static var moduleName: String { get }
    @MainActor static func register(in registrar: ModuleRegistrar)
}

/// An extra command in the status-bar menu.
public struct MenuCommand {
    public var title: String
    public var run: @MainActor () -> Void
    public init(title: String, run: @escaping @MainActor () -> Void) {
        self.title = title
        self.run = run
    }
}

/// Opens the settings window. Registered by MonocleSettingsUI; the status menu's "Settings..." calls it.
@MainActor
public protocol SettingsPresenter: AnyObject {
    func showSettings()
    func showIndexManagement()
}

public struct IndexFolderStatus: Sendable, Equatable {
    public var path: String
    public var entryCount: Int
    /// macOS refused access (the folder is skipped and shown as such).
    public var accessDenied: Bool
    public var isScanning: Bool
    public var lastScan: Date?
    public init(path: String, entryCount: Int, accessDenied: Bool = false, isScanning: Bool = false, lastScan: Date? = nil) {
        self.path = path
        self.entryCount = entryCount
        self.accessDenied = accessDenied
        self.isScanning = isScanning
        self.lastScan = lastScan
    }
}

/// Per-folder index state for the index management window. Registered by MonocleFiles.
@MainActor
public protocol IndexStatusSource: AnyObject {
    var indexFolders: [IndexFolderStatus] { get }
    func rescan()
}

/// Cached daily reference rates. Registered by MonocleCurrency, read by MonocleCalc.
@MainActor
public protocol CurrencyRateSource: AnyObject {
    /// Units of `to` per one unit of `from` (ISO 4217 codes), or nil when unknown. Never blocks: cached data only.
    func rate(from: String, to: String) -> Double?
    var ratesDate: Date? { get }
    var knownCurrencies: [String] { get }
}

/// The theme list for a settings window. Provided by the app (MonocleUI's theme store).
@MainActor
public protocol ThemeCatalog: AnyObject {
    var themeNames: [String] { get }
    /// Problems found while loading theme files, one line each.
    var themeProblems: [String] { get }
}

/// Hotkey state for a settings window. Provided by the app. To CHANGE the
/// hotkey, write `settings.hotkey` through the `SettingsStore`; the app observes it and re-registers.
@MainActor
public protocol HotkeyStatusSource: AnyObject {
    var activeChord: HotkeyChord? { get }
    /// Presses delivered to this process. 0 with an active chord means "registered, never arrived".
    var pressCount: Int { get }
    var statusLine: String { get }
}

/// Handed to every module at launch: what a module can read, and where it plugs things in.
@MainActor
public final class ModuleRegistrar {
    public let storage: StorageRoot
    public let settings: SettingsStore
    public let clock: any MonocleClock
    public let actions = ActionRegistry()

    public private(set) var providers: [any Provider] = []
    public private(set) var ranker: (any Ranker)?
    public private(set) var menuCommands: [MenuCommand] = []
    public private(set) var settingsPresenter: (any SettingsPresenter)?
    public private(set) var registeredModules: [String] = []
    private var services: [ObjectIdentifier: Any] = [:]
    private var reindexHandlers: [@MainActor () -> Void] = []

    public init(storage: StorageRoot, settings: SettingsStore, clock: any MonocleClock = SystemClock()) {
        self.storage = storage
        self.settings = settings
        self.clock = clock
    }

    /// Calls `register` on each module, in order.
    public func register(modules: [any MonocleModule.Type]) {
        for m in modules {
            m.register(in: self)
            registeredModules.append(m.moduleName)
        }
    }

    /// Adds a source of result rows. Its `start(host:)` is called by the app after all modules registered.
    public func add(provider: any Provider) {
        precondition(!providers.contains { $0.id == provider.id }, "provider id \(provider.id) registered twice")
        providers.append(provider)
    }

    /// Adds actions for some item kinds. Shorthand for `actions.register`.
    public func add(actions provider: any ActionProvider, for kinds: [ItemKind], priority: Int = 0) {
        actions.register(provider, for: kinds, priority: priority)
    }

    /// Installs the ranker (learned abbreviations and usage). Only one module may do this.
    public func setRanker(_ ranker: any Ranker) {
        precondition(self.ranker == nil, "a ranker is already registered")
        self.ranker = ranker
    }

    public func setSettingsPresenter(_ presenter: any SettingsPresenter) { settingsPresenter = presenter }

    public func add(menuCommand: MenuCommand) { menuCommands.append(menuCommand) }

    /// Runs when the user picks Reindex, after every provider's `reindex()`.
    public func onReindex(_ handler: @escaping @MainActor () -> Void) { reindexHandlers.append(handler) }

    public func reindexAll() {
        for p in providers { p.reindex() }
        for h in reindexHandlers { h() }
    }

    /// Publishes an object other modules can find by protocol, e.g.
    /// `registrar.provide(CurrencyRateSource.self, rates)`.
    public func provide<S>(_ type: S.Type, _ service: S) { services[ObjectIdentifier(type)] = service }

    /// Looks up a published service. Call this when the service is needed, not inside `register`.
    public func service<S>(_ type: S.Type) -> S? { services[ObjectIdentifier(type)] as? S }
}
